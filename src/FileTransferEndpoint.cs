using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;
using System.Threading;

namespace Clipman
{
    internal sealed class FileTransferCompletedEventArgs : EventArgs
    {
        public FileTransferSessionResult Result { get; private set; }
        public string PeerAddress { get; private set; }

        public FileTransferCompletedEventArgs(FileTransferSessionResult result, string peerAddress)
        {
            Result = result;
            PeerAddress = peerAddress ?? string.Empty;
        }
    }

    internal sealed class FileTransferPairedEventArgs : EventArgs
    {
        public string DeviceId { get; private set; }
        public string Name { get; private set; }
        public string CertificatePin { get; private set; }

        public FileTransferPairedEventArgs(string deviceId, string name, string certificatePin)
        {
            DeviceId = deviceId;
            Name = name;
            CertificatePin = certificatePin;
        }
    }

    /// <summary>A clip announced by another device, or a pull that finished on this device.</summary>
    internal sealed class FileTransferClipAnnouncedEventArgs : EventArgs
    {
        public FileTransferClipRecord Record { get; private set; }
        public string PeerAddress { get; private set; }

        public FileTransferClipAnnouncedEventArgs(FileTransferClipRecord record, string peerAddress)
        {
            Record = record;
            PeerAddress = peerAddress ?? string.Empty;
        }
    }

    /// <summary>
    /// The LAN listener. It refuses unknown devices at the TLS handshake unless a pairing window is
    /// open, and it never lets two inbound sessions exceed a small cap so a misbehaving device cannot
    /// exhaust this one.
    /// </summary>
    internal sealed class FileTransferEndpoint : IDisposable
    {
        private const int MaximumGlobalInboundConnections = 16;
        private const int MaximumInboundConnectionsPerIp = 4;
        private const int MaximumPairRequestsPerWindow = 3;
        private const int PreAuthTimeoutMilliseconds = 10000;
        private static readonly TimeSpan PairRequestWindow = TimeSpan.FromSeconds(60);
        private static readonly TimeSpan PairDeclineCooldown = TimeSpan.FromMinutes(5);

        private readonly object sync = new object();
        private readonly FileTransferIdentity identity;
        private readonly FileTransferTrustStore trust;
        private readonly FileTransferCache cache;
        private readonly FileTransferLimits limits;
        private readonly Func<bool> acceptIncoming;
        private readonly Action<string, Exception> log;
        private readonly List<SslStream> sessions = new List<SslStream>();
        private readonly Dictionary<string, int> inboundByIp = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, List<DateTime>> pairRequestsByKey = new Dictionary<string, List<DateTime>>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, DateTime> pairDeclineCooldowns = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);

        private TcpListener listener;
        private Thread acceptThread;
        private volatile bool running;
        private string pairingCode;
        private DateTime pairingUntilUtc;
        private int pairingAttempts;
        private int activeGlobalConnections;
        private int activePairedSessions;
        private int activeUnpairedSessions;
        private int pairRequestActive;

        public int Port { get; private set; }
        public int MaximumInboundSessions { get; set; }
        public int MaximumUnpairedInboundSessions { get; set; }

        /// <summary>
        /// Asked when an unknown device requests pairing. Without it, unknown devices are refused
        /// during the TLS handshake exactly as before; with it, the request is shown to the user.
        /// </summary>
        public Func<FileTransferPairRequest, bool> PairRequestApprover { get; set; }

        /// <summary>
        /// Direct send: shows an offer and collects the answer. Required for both paired and unpaired
        /// senders, because a direct send always asks (ADR-002).
        /// </summary>
        public IFileTransferOfferApprover OfferApprover { get; set; }

        /// <summary>
        /// True when the user allowed unpaired devices to offer files. The offer still asks every
        /// time; this only controls whether an unknown device reaches the dialog at all (ADR-007).
        /// </summary>
        public Func<bool> AllowUnpairedOffers { get; set; }

        /// <summary>Pending offers and the per-device rate limit (ADR-009).</summary>
        public FileTransferOfferQueue OfferQueue { get; private set; }

        /// <summary>
        /// The unfinished-part ledger. It tells the dialog whether this transfer can resume and lets
        /// the receiver reuse the same landing folder instead of reserving a new name (ADR-010).
        /// </summary>
        public FileTransferPendingPartsStore PendingParts { get; set; }

        /// <summary>"This session only" grants for unpaired devices; memory only (ADR-007).</summary>
        public FileTransferSessionGrant SessionGrants { get; private set; }

        /// <summary>Announced clips this device received (metadata only until the user downloads).</summary>
        public FileTransferClipStore Inbox { get; set; }

        /// <summary>Announced clips this device is still offering, with the local files behind them.</summary>
        public FileTransferClipStore Outbox { get; set; }

        /// <summary>Cut receipt journal: sources are only moved to the Recycle Bin through it (ADR-0009).</summary>
        public FileTransferCutJournal CutJournal { get; set; }

        /// <summary>
        /// Reads the clipboard sequence number before a transfer starts, so a file that arrives while
        /// the user copied something else is cached instead of replacing it (ADR-0006).
        /// </summary>
        public Func<uint> CaptureClipboardToken { get; set; }

        public event EventHandler<FileTransferCompletedEventArgs> Completed;
        public event EventHandler<FileTransferPairedEventArgs> Paired;
        public event EventHandler<FileTransferPairedDevice> DeviceSeen;
        public event EventHandler<FileTransferClipAnnouncedEventArgs> ClipAnnounced;

        public FileTransferEndpoint(FileTransferIdentity identity, FileTransferTrustStore trust,
            FileTransferCache cache, FileTransferLimits limits, Func<bool> acceptIncoming,
            Action<string, Exception> log)
        {
            if (identity == null) throw new ArgumentNullException("identity");
            if (trust == null) throw new ArgumentNullException("trust");
            if (cache == null) throw new ArgumentNullException("cache");
            this.identity = identity;
            this.trust = trust;
            this.cache = cache;
            this.limits = limits ?? FileTransferLimits.Default();
            this.acceptIncoming = acceptIncoming;
            this.log = log;
            MaximumInboundSessions = 2;
            MaximumUnpairedInboundSessions = 2;
            pairingCode = string.Empty;
            pairingUntilUtc = DateTime.MinValue;
            OfferQueue = new FileTransferOfferQueue();
            SessionGrants = new FileTransferSessionGrant();
        }

        public bool IsRunning
        {
            get { return running; }
        }

        public bool PairingOpen
        {
            get
            {
                lock (sync)
                {
                    return pairingCode.Length > 0 && DateTime.UtcNow < pairingUntilUtc;
                }
            }
        }

        public void Start(IPAddress bindAddress, int port)
        {
            lock (sync)
            {
                if (running) return;
                listener = new TcpListener(bindAddress ?? IPAddress.Any, port);
                listener.Start();
                Port = ((IPEndPoint)listener.LocalEndpoint).Port;
                running = true;
                acceptThread = new Thread(AcceptLoop) { IsBackground = true, Name = "Paxclip file transfer listener" };
                acceptThread.Start();
            }
        }

        public void Stop()
        {
            Thread thread;
            lock (sync)
            {
                if (!running) return;
                running = false;
                try
                {
                    if (listener != null) listener.Stop();
                }
                catch (Exception ex)
                {
                    if (!(ex is SocketException || ex is InvalidOperationException)) throw;
                }
                listener = null;
                thread = acceptThread;
                acceptThread = null;
                foreach (var session in sessions.ToArray())
                {
                    try { session.Dispose(); } catch { }
                }
                sessions.Clear();
            }
            if (thread != null && thread != Thread.CurrentThread)
            {
                try { thread.Join(2000); } catch { }
            }
        }

        /// <summary>Opens a 60 second pairing window and returns the code to show the user.</summary>
        public string BeginPairing()
        {
            return BeginPairingFor(TimeSpan.FromSeconds(FileTransferPairingSession.PairingWindowSeconds));
        }

        internal string BeginPairingFor(TimeSpan window)
        {
            lock (sync)
            {
                pairingCode = FileTransferPairing.NewCode();
                var length = window <= TimeSpan.Zero ? TimeSpan.FromSeconds(FileTransferPairingSession.PairingWindowSeconds) : window;
                pairingUntilUtc = DateTime.UtcNow.Add(length);
                pairingAttempts = 0;
                return pairingCode;
            }
        }

        public void EndPairing()
        {
            lock (sync)
            {
                pairingCode = string.Empty;
                pairingUntilUtc = DateTime.MinValue;
                pairingAttempts = 0;
            }
        }

        public int PairingAttemptsRemaining
        {
            get
            {
                lock (sync)
                {
                    return Math.Max(0, FileTransferPairingSession.MaximumAttempts - pairingAttempts);
                }
            }
        }

        private bool PeerAllowed(X509Certificate2 peer)
        {
            var pin = FileTransferIdentity.PinOf(peer);
            if (pin.Length != 64) return false;
            if (trust.IsTrusted(pin)) return true;
            // An unknown device may only get as far as asking to pair; the greeting decides whether
            // anything else is allowed, and the user still has to approve the request.
            if (PairRequestApprover != null) return true;
            lock (sync)
            {
                return pairingCode.Length > 0 && DateTime.UtcNow < pairingUntilUtc;
            }
        }

        private void AcceptLoop()
        {
            while (running)
            {
                TcpClient client;
                try
                {
                    client = listener.AcceptTcpClient();
                }
                catch (Exception ex)
                {
                    if (!running) return;
                    if (!(ex is SocketException || ex is ObjectDisposedException || ex is InvalidOperationException)) throw;
                    if (log != null) log("Paxclip file transfer listener stopped accepting connections.", ex);
                    continue;
                }

                ThreadPool.QueueUserWorkItem(delegate(object state) { Handle((TcpClient)state); }, client);
            }
        }

        private void Handle(TcpClient client)
        {
            var peerAddress = string.Empty;
            var ipSlotHeld = false;
            var globalSlotHeld = false;
            var pairedSlotHeld = false;
            var unpairedSlotHeld = false;
            SslStream ssl = null;
            var trustedToken = 0u;
            try
            {
                client.NoDelay = true;
                client.ReceiveTimeout = PreAuthTimeoutMilliseconds;
                client.SendTimeout = PreAuthTimeoutMilliseconds;
                var remote = client.Client.RemoteEndPoint as IPEndPoint;
                if (remote == null || !LocalNetworkPolicy.IsAllowedAddress(remote.Address))
                {
                    client.Close();
                    return;
                }
                peerAddress = remote.Address.ToString();

                if (Interlocked.Increment(ref activeGlobalConnections) > MaximumGlobalInboundConnections)
                {
                    Interlocked.Decrement(ref activeGlobalConnections);
                    client.Close();
                    return;
                }
                globalSlotHeld = true;

                lock (sync)
                {
                    int ipCount;
                    inboundByIp.TryGetValue(peerAddress, out ipCount);
                    if (ipCount >= MaximumInboundConnectionsPerIp)
                    {
                        client.Close();
                        return;
                    }
                    inboundByIp[peerAddress] = ipCount + 1;
                    ipSlotHeld = true;
                }

                try
                {
                    ssl = FileTransferSession.AcceptTls(client, identity, PeerAllowed);
                }
                catch (Exception ex)
                {
                    if (!(ex is System.Security.Authentication.AuthenticationException ||
                          ex is IOException || ex is SocketException ||
                          ex is System.Security.Cryptography.CryptographicException)) throw;
                    if (log != null) log("Paxclip refused a file-transfer connection from " + peerAddress + ".", ex);
                    return;
                }

                var peerCertificate = ssl.RemoteCertificate == null ? null : new X509Certificate2(ssl.RemoteCertificate);
                if (peerCertificate == null) return;
                var peerPin = FileTransferIdentity.PinOf(peerCertificate);
                var isPairedPeer = trust.IsTrusted(peerPin);

                // Isolate paired and unpaired session pools so unknown LAN hosts cannot starve paired devices.
                if (isPairedPeer)
                {
                    if (Interlocked.Increment(ref activePairedSessions) > MaximumInboundSessions)
                    {
                        Interlocked.Decrement(ref activePairedSessions);
                        return;
                    }
                    pairedSlotHeld = true;
                }
                else
                {
                    if (Interlocked.Increment(ref activeUnpairedSessions) > MaximumUnpairedInboundSessions)
                    {
                        Interlocked.Decrement(ref activeUnpairedSessions);
                        return;
                    }
                    unpairedSlotHeld = true;
                }

                client.ReceiveTimeout = FileTransferSession.DefaultTimeoutMilliseconds;
                client.SendTimeout = FileTransferSession.DefaultTimeoutMilliseconds;

                lock (sync)
                {
                    sessions.Add(ssl);
                }

                var frame = FileTransferFrames.Read(ssl);
                if (frame == null || frame.Type != FileTransferFrames.Hello)
                {
                    FileTransferSession.WriteError(ssl, "hello_missing", "The connecting device did not identify itself.");
                    return;
                }
                string helloError;
                FileTransferHello hello;
                if (!FileTransferHello.TryParse(frame.PayloadText, true, out hello, out helloError))
                {
                    FileTransferSession.WriteError(ssl, "hello_invalid", "The connecting device sent an unusable greeting.");
                    return;
                }

                if (string.Equals(hello.Protocol, FileTransferProtocol.ProtocolIdV2, StringComparison.Ordinal))
                {
                    HandleOffer(ssl, hello, peerPin, peerAddress);
                    return;
                }

                if (string.Equals(hello.Protocol, FileTransferProtocol.ProtocolIdV3, StringComparison.Ordinal))
                {
                    HandleV3(ssl, hello, peerPin, peerAddress);
                    return;
                }

                if (string.Equals(hello.Mode, "pair", StringComparison.Ordinal))
                {
                    HandlePairing(ssl, hello, peerCertificate, peerPin, peerAddress);
                    return;
                }

                if (string.Equals(hello.Mode, "pair_request", StringComparison.Ordinal))
                {
                    HandlePairRequest(ssl, hello, peerCertificate, peerPin, peerAddress);
                    return;
                }

                var paired = trust.FindByPin(peerPin);
                if (paired == null)
                {
                    var refusal = FileTransferJson.NewObject();
                    refusal["ok"] = false;
                    refusal["reason"] = "pair_required";
                    refusal["message"] = Localization.T("This device is not paired with Paxclip here. Pair it in File transfer settings first.");
                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, FileTransferJson.Write(refusal));
                    return;
                }

                if (acceptIncoming != null && !acceptIncoming())
                {
                    var refused = FileTransferJson.NewObject();
                    refused["ok"] = false;
                    refused["reason"] = "receive_disabled";
                    refused["message"] = "This device is not accepting files automatically. Turn on automatic receive in File transfer settings.";
                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, FileTransferJson.Write(refused));
                    return;
                }

                var ack = FileTransferJson.NewObject();
                ack["protocol"] = FileTransferProtocol.ProtocolId;
                ack["mode"] = "transfer";
                ack["ok"] = true;
                ack["device_id"] = identity.DeviceId;
                ack["device_name"] = identity.Name;
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, FileTransferJson.Write(ack));

                // The greeting carries the sender's listening port; our own port must never be stored
                // as the peer's, or a later reconnect would call back into this machine.
                if (hello.ListenPort > 0) trust.NoteAddress(paired.DeviceId, peerAddress, hello.ListenPort);
                var seen = DeviceSeen;
                if (seen != null) seen(this, paired.Clone());

                // The token is taken before any byte moves: if the clipboard changes while the files
                // arrive, the receiver keeps them in the cache and leaves the clipboard alone.
                if (CaptureClipboardToken != null)
                {
                    try { trustedToken = CaptureClipboardToken(); } catch { trustedToken = 0; }
                }
                var result = FileTransferReceiverSession.Receive(ssl, hello, identity, trust, cache, limits, null, null);
                result.ClipboardToken = trustedToken;
                if (result.Succeeded)
                {
                    var handler = Completed;
                    if (handler != null)
                    {
                        try
                        {
                            handler(this, new FileTransferCompletedEventArgs(result, peerAddress));
                        }
                        catch (Exception ex)
                        {
                            if (log != null) log("Paxclip could not announce a received file transfer.", ex);
                        }
                    }
                }
                else if (log != null && result.State != FileTransferTaskState.Cancelled)
                {
                    log("Paxclip did not receive a file transfer: " + result.Message, null);
                }
            }
            catch (Exception ex)
            {
                if (log != null) log("Paxclip's file-transfer listener hit an unexpected error.", ex);
            }
            finally
            {
                lock (sync)
                {
                    if (ssl != null) sessions.Remove(ssl);
                    if (ipSlotHeld)
                    {
                        int ipCount;
                        if (inboundByIp.TryGetValue(peerAddress, out ipCount))
                        {
                            if (ipCount <= 1) inboundByIp.Remove(peerAddress);
                            else inboundByIp[peerAddress] = ipCount - 1;
                        }
                    }
                }
                if (ssl != null) try { ssl.Dispose(); } catch { }
                try { client.Close(); } catch { }
                if (pairedSlotHeld) Interlocked.Decrement(ref activePairedSessions);
                if (unpairedSlotHeld) Interlocked.Decrement(ref activeUnpairedSessions);
                if (globalSlotHeld) Interlocked.Decrement(ref activeGlobalConnections);
            }
        }

        /// <summary>
        /// A file-transfer/3 session: either an announcement of a clip's metadata, or a download of
        /// one this device announced earlier. Both require a paired device, and neither moves bytes
        /// the user did not ask for.
        /// </summary>
        private void HandleV3(SslStream ssl, FileTransferHello hello, string peerPin, string peerAddress)
        {
            var paired = trust.FindByPin(peerPin);
            if (paired == null)
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck,
                    RefusalJson("pair_required",
                        Localization.T("This device is not paired with Paxclip here. Pair it in File transfer settings first.")));
                return;
            }
            if (hello.ListenPort > 0) trust.NoteAddress(paired.DeviceId, peerAddress, hello.ListenPort);

            if (string.Equals(hello.Mode, FileTransferPullServer.ModePull, StringComparison.Ordinal))
            {
                // The requester waits for the greeting acknowledgement before it asks for any chunk.
                var pullAck = FileTransferJson.NewObject();
                pullAck["protocol"] = FileTransferProtocol.ProtocolIdV3;
                pullAck["mode"] = FileTransferPullServer.ModePull;
                pullAck["ok"] = true;
                pullAck["device_id"] = identity.DeviceId;
                pullAck["device_name"] = identity.Name;
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, FileTransferJson.Write(pullAck));

                var pulled = FileTransferPullServer.Serve(ssl, hello, Outbox, CutJournal, log);
                var served = ClipAnnounced;
                if (pulled.Succeeded && served != null)
                {
                    try
                    {
                        var servedClip = Outbox == null ? null : Outbox.Find(hello.TransferId);
                        if (servedClip != null) served(this, new FileTransferClipAnnouncedEventArgs(servedClip, peerAddress));
                    }
                    catch (Exception ex)
                    {
                        if (log != null) log("Paxclip could not announce that a clip was downloaded.", ex);
                    }
                }
                return;
            }

            if (!string.Equals(hello.Mode, FileTransferClipAnnouncer.ModeClipMeta, StringComparison.Ordinal))
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck,
                    RefusalJson("mode_not_supported", Localization.T("This device only accepts clip announcements over file-transfer/3.")));
                return;
            }

            if (acceptIncoming != null && !acceptIncoming())
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck,
                    RefusalJson("receive_disabled",
                        "This device is not accepting files automatically. Turn on automatic receive in File transfer settings."));
                return;
            }

            var ackMap = FileTransferJson.NewObject();
            ackMap["protocol"] = FileTransferProtocol.ProtocolIdV3;
            ackMap["mode"] = FileTransferClipAnnouncer.ModeClipMeta;
            ackMap["ok"] = true;
            ackMap["device_id"] = identity.DeviceId;
            ackMap["device_name"] = identity.Name;
            FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, FileTransferJson.Write(ackMap));

            var frame = FileTransferFrames.Read(ssl);
            if (frame == null || frame.Type != FileTransferFrames.FileClipMeta)
            {
                FileTransferSession.WriteError(ssl, "clip_meta_missing", "The other device did not describe the clip.");
                return;
            }
            string error;
            var meta = FileTransferClipMeta.FromJson(frame.PayloadText, out error);
            if (meta == null)
            {
                AnswerClip(ssl, false, string.Empty, error, "The clip announcement could not be read.", false);
                return;
            }
            string reason;
            string message;
            if (!meta.TryValidate(limits, FileTransferProtocol.NowUnixMs(), out reason, out message))
            {
                AnswerClip(ssl, false, meta.ClipId, reason, message, false);
                return;
            }
            if (!string.IsNullOrEmpty(meta.SourceDeviceId) &&
                !string.Equals(meta.SourceDeviceId, hello.DeviceId, StringComparison.OrdinalIgnoreCase))
            {
                AnswerClip(ssl, false, meta.ClipId, "device_mismatch",
                    "The clip was announced by a device other than the one connected.", false);
                return;
            }

            var store = Inbox;
            if (store == null)
            {
                AnswerClip(ssl, false, meta.ClipId, "clipboard_unavailable",
                    Localization.T("This device cannot store the announcement right now."), false);
                return;
            }
            var existing = store.Find(meta.ClipId);
            if (existing != null &&
                (string.Equals(existing.State, FileTransferClipRecord.StateCached, StringComparison.Ordinal) ||
                 string.Equals(existing.State, FileTransferClipRecord.StateWaitingDownload, StringComparison.Ordinal)))
            {
                AnswerClip(ssl, true, meta.ClipId, string.Empty, string.Empty, true);
                return;
            }

            var announced = FileTransferClipStore.FromMeta(meta, hello.DeviceName,
                FileTransferClipRecord.StateWaitingDownload);
            store.Upsert(announced);
            try
            {
                store.Save();
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not save an announced clip.", ex);
            }
            AnswerClip(ssl, true, meta.ClipId, string.Empty, string.Empty, false);

            var handler = ClipAnnounced;
            if (handler != null)
            {
                try
                {
                    handler(this, new FileTransferClipAnnouncedEventArgs(store.Find(meta.ClipId), peerAddress));
                }
                catch (Exception ex)
                {
                    if (log != null) log("Paxclip could not announce a received clip.", ex);
                }
            }
        }

        private static void AnswerClip(SslStream ssl, bool accepted, string clipId, string reason, string message,
            bool alreadyCached)
        {
            var map = FileTransferJson.NewObject();
            map["protocol"] = FileTransferProtocol.ProtocolIdV3;
            map["clip_id"] = clipId ?? string.Empty;
            map["accepted"] = accepted;
            map["already_cached"] = alreadyCached;
            if (!string.IsNullOrEmpty(reason)) map["reason"] = reason;
            if (!string.IsNullOrEmpty(message)) map["message"] = message;
            try
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.FileClipMetaAck, FileTransferJson.Write(map));
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is ObjectDisposedException)) throw;
            }
        }

        /// <summary>
        /// A direct-send offer. The three PeerAllowed branches live here: paired devices always reach
        /// the dialog, unpaired devices reach it only when the user allowed that, everyone else is
        /// refused at the handshake so nothing on disk is touched (ADR-007).
        /// </summary>
        private void HandleOffer(SslStream ssl, FileTransferHello hello, string peerPin, string peerAddress)
        {
            if (!string.Equals(hello.Mode, FileTransferProtocol.ModeOffer, StringComparison.Ordinal))
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck,
                    RefusalJson("mode_not_supported", Localization.T("This device only accepts offers over file-transfer/2.")));
                return;
            }
            if (OfferApprover == null)
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck,
                    RefusalJson("receive_disabled", Localization.T("This device is not accepting direct sends.")));
                return;
            }

            var paired = trust.FindByPin(peerPin);
            var allowUnpaired = AllowUnpairedOffers != null && AllowUnpairedOffers();
            if (paired == null && !allowUnpaired)
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck,
                    RefusalJson("pair_required",
                        Localization.T("This device only accepts direct sends from paired devices. Allow unknown devices in File transfer settings, or pair first.")));
                return;
            }

            // ADR-011: the greeting must declare the exact identity its certificate backs.
            var derivedDeviceId = FileTransferIdentity.DeviceIdFor(peerPin);
            if (string.IsNullOrEmpty(hello.DeviceId) ||
                !string.Equals(derivedDeviceId, hello.DeviceId, StringComparison.OrdinalIgnoreCase))
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck,
                    RefusalJson("device_id_mismatch", Localization.T("The device claimed an identity its certificate does not back.")));
                if (log != null) log("Paxclip refused a direct-send greeting whose device id did not match its certificate.", null);
                return;
            }

            string queueReason;
            string queueMessage;
            if (!OfferQueue.TryBegin(derivedDeviceId, FileTransferProtocol.NowUnixMs(), out queueReason, out queueMessage))
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, RefusalJson(queueReason, queueMessage));
                return;
            }

            try
            {
                var result = FileTransferOfferReceiver.Receive(ssl, hello, identity, OfferApprover, PendingParts, FileTransferLimits.V2(),
                    peerPin, peerAddress, paired != null, null, null);

                if (result.Succeeded)
                {
                    // An unpaired device that was allowed this once gets a session-only grant; its
                    // certificate pin is never written to paired-devices.json.
                    if (paired == null) SessionGrants.Grant(peerPin, FileTransferProtocol.NowUnixMs(),
                        FileTransferProtocol.OfferTtlMilliseconds);
                    else if (hello.ListenPort > 0) trust.NoteAddress(paired.DeviceId, peerAddress, hello.ListenPort);
                }

                var handler = Completed;
                if (handler != null)
                {
                    try
                    {
                        handler(this, new FileTransferCompletedEventArgs(result, peerAddress));
                    }
                    catch (Exception ex)
                    {
                        if (log != null) log("Paxclip could not announce a direct-send result.", ex);
                    }
                }
                else if (!result.Succeeded && log != null && result.State != FileTransferTaskState.Cancelled &&
                         result.State != FileTransferTaskState.Declined)
                {
                    log("Paxclip did not receive a direct send: " + result.Message, null);
                }
            }
            finally
            {
                OfferQueue.End();
            }
        }

        private static string RefusalJson(string reason, string message)
        {
            var refusal = FileTransferJson.NewObject();
            refusal["ok"] = false;
            refusal["reason"] = reason ?? string.Empty;
            refusal["message"] = message ?? string.Empty;
            refusal["capabilities"] = new List<object>(FileTransferProtocol.Capabilities());
            return FileTransferJson.Write(refusal);
        }

        private void HandlePairing(SslStream ssl, FileTransferHello hello, X509Certificate2 peerCertificate,
            string peerPin, string peerAddress)
        {
            string code;
            bool open;
            lock (sync)
            {
                open = pairingCode.Length > 0 && DateTime.UtcNow < pairingUntilUtc &&
                    pairingAttempts < FileTransferPairingSession.MaximumAttempts;
                code = pairingCode;
                if (!open)
                {
                    pairingCode = string.Empty;
                    pairingUntilUtc = DateTime.MinValue;
                    pairingAttempts = 0;
                }
            }
            if (!open)
            {
                var refusal = FileTransferJson.NewObject();
                refusal["ok"] = false;
                refusal["reason"] = "pairing_closed";
                refusal["message"] = Localization.T("Start pairing on this device first, then enter the code it shows.");
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, FileTransferJson.Write(refusal));
                return;
            }

            var result = FileTransferPairingSession.Accept(ssl, hello, identity, code, peerCertificate);
            if (!result.Succeeded)
            {
                lock (sync)
                {
                    pairingAttempts++;
                    if (pairingAttempts >= FileTransferPairingSession.MaximumAttempts)
                    {
                        pairingCode = string.Empty;
                        pairingUntilUtc = DateTime.MinValue;
                    }
                }
                var refusal = FileTransferJson.NewObject();
                refusal["ok"] = false;
                refusal["reason"] = result.Reason;
                refusal["message"] = result.Message;
                try
                {
                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.PairResult, FileTransferJson.Write(refusal));
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is ObjectDisposedException)) throw;
                }
                if (log != null) log("Paxclip refused a pairing attempt from " + peerAddress + ": " + result.Message, null);
                return;
            }

            trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, peerAddress, result.PeerPort);
            lock (sync)
            {
                pairingCode = string.Empty;
                pairingUntilUtc = DateTime.MinValue;
                pairingAttempts = 0;
            }
            var handler = Paired;
            if (handler != null)
            {
                try
                {
                    handler(this, new FileTransferPairedEventArgs(result.DeviceId, result.DeviceName, result.CertificatePin));
                }
                catch (Exception ex)
                {
                    if (log != null) log("Paxclip could not announce a new paired device.", ex);
                }
            }
        }

        /// <summary>
        /// A device found on the network asks to pair. The user here approves or declines; nothing is
        /// typed on either side. Only one prompt is open at a time so two requests cannot stack up.
        /// </summary>
        private void HandlePairRequest(SslStream ssl, FileTransferHello hello, X509Certificate2 peerCertificate,
            string peerPin, string peerAddress)
        {
            var known = trust.FindByPin(peerPin);
            if (known != null)
            {
                if (hello.ListenPort > 0) trust.NoteAddress(known.DeviceId, peerAddress, hello.ListenPort);
                var ack = FileTransferJson.NewObject();
                ack["protocol"] = FileTransferProtocol.ProtocolId;
                ack["mode"] = "pair_request";
                ack["ok"] = true;
                ack["already_paired"] = true;
                ack["device_id"] = identity.DeviceId;
                ack["device_name"] = identity.Name;
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, FileTransferJson.Write(ack));
                return;
            }

            var approver = PairRequestApprover;
            if (approver == null)
            {
                RefusePairRequest(ssl, "pairing_unavailable",
                    "This device is not accepting pairing requests right now.");
                return;
            }
            if (!TryAdmitPairRequest(peerPin, peerAddress))
            {
                RefusePairRequest(ssl, "pairing_rate_limited",
                    "Too many pairing requests from this device recently. Please wait and try again later.");
                return;
            }

            if (Interlocked.CompareExchange(ref pairRequestActive, 1, 0) != 0)
            {
                RefusePairRequest(ssl, "pairing_busy",
                    "Another pairing request is already waiting on this device. Try again in a moment.");
                return;
            }
            try
            {
                var result = FileTransferPairingSession.AcceptRequest(ssl, hello, identity, peerCertificate,
                    peerAddress, approver);
                if (!result.Succeeded)
                {
                    if (string.Equals(result.Reason, "pairing_declined", StringComparison.Ordinal))
                    {
                        RecordPairDecline(peerPin, peerAddress);
                    }
                    if (log != null)
                    {
                        log("Paxclip did not pair with " + peerAddress + ": " + result.Message, null);
                    }
                    return;
                }

                trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, peerAddress, result.PeerPort);
                var handler = Paired;
                if (handler != null)
                {
                    try
                    {
                        handler(this, new FileTransferPairedEventArgs(result.DeviceId, result.DeviceName,
                            result.CertificatePin));
                    }
                    catch (Exception ex)
                    {
                        if (log != null) log("Paxclip could not announce a new paired device.", ex);
                    }
                }
            }
            finally
            {
                Interlocked.Exchange(ref pairRequestActive, 0);
            }
        }

        private bool TryAdmitPairRequest(string peerPin, string peerAddress)
        {
            var now = DateTime.UtcNow;
            var ipKey = "ip:" + (peerAddress ?? string.Empty);
            var pinKey = "pin:" + (peerPin ?? string.Empty);
            lock (sync)
            {
                PrunePairThrottleLocked(now);
                DateTime cooldownUntil;
                if ((pairDeclineCooldowns.TryGetValue(pinKey, out cooldownUntil) && now < cooldownUntil) ||
                    (pairDeclineCooldowns.TryGetValue(ipKey, out cooldownUntil) && now < cooldownUntil))
                {
                    return false;
                }
                if (!CanRecordPairAttemptLocked(pinKey, now) || !CanRecordPairAttemptLocked(ipKey, now))
                {
                    return false;
                }
                AddPairAttemptLocked(pinKey, now);
                AddPairAttemptLocked(ipKey, now);
                return true;
            }
        }

        private void RecordPairDecline(string peerPin, string peerAddress)
        {
            var expires = DateTime.UtcNow.Add(PairDeclineCooldown);
            lock (sync)
            {
                if (!string.IsNullOrEmpty(peerPin)) pairDeclineCooldowns["pin:" + peerPin] = expires;
                if (!string.IsNullOrEmpty(peerAddress)) pairDeclineCooldowns["ip:" + peerAddress] = expires;
            }
        }

        private bool CanRecordPairAttemptLocked(string key, DateTime now)
        {
            List<DateTime> attempts;
            if (!pairRequestsByKey.TryGetValue(key, out attempts)) return true;
            attempts.RemoveAll(t => now - t > PairRequestWindow);
            return attempts.Count < MaximumPairRequestsPerWindow;
        }

        private void AddPairAttemptLocked(string key, DateTime now)
        {
            List<DateTime> attempts;
            if (!pairRequestsByKey.TryGetValue(key, out attempts))
            {
                attempts = new List<DateTime>();
                pairRequestsByKey[key] = attempts;
            }
            attempts.Add(now);
        }

        private void PrunePairThrottleLocked(DateTime now)
        {
            var expiredCooldowns = new List<string>();
            foreach (var pair in pairDeclineCooldowns)
            {
                if (now >= pair.Value) expiredCooldowns.Add(pair.Key);
            }
            foreach (var key in expiredCooldowns) pairDeclineCooldowns.Remove(key);

            var expiredAttempts = new List<string>();
            foreach (var pair in pairRequestsByKey)
            {
                pair.Value.RemoveAll(t => now - t > PairRequestWindow);
                if (pair.Value.Count == 0) expiredAttempts.Add(pair.Key);
            }
            foreach (var key in expiredAttempts) pairRequestsByKey.Remove(key);
        }

        private static void RefusePairRequest(SslStream ssl, string reason, string message)
        {
            var refusal = FileTransferJson.NewObject();
            refusal["ok"] = false;
            refusal["reason"] = reason;
            refusal["message"] = message;
            try
            {
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.HelloAck, FileTransferJson.Write(refusal));
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is ObjectDisposedException)) throw;
            }
        }

        public void Dispose()
        {
            Stop();
        }
    }
}