using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Clipman
{
    /// <summary>A manifest plus the local files it was built from.</summary>
    internal sealed class FileTransferSourceSet
    {
        private readonly Dictionary<int, string> paths = new Dictionary<int, string>();

        public FileTransferManifest Manifest { get; private set; }

        public FileTransferSourceSet(FileTransferManifest manifest)
        {
            if (manifest == null) throw new ArgumentNullException("manifest");
            Manifest = manifest;
        }

        public void Add(int entryIndex, string path)
        {
            if (!string.IsNullOrEmpty(path)) paths[entryIndex] = path;
        }

        public string PathFor(int entryIndex)
        {
            string path;
            return paths.TryGetValue(entryIndex, out path) ? path : null;
        }

        public int Count
        {
            get { return paths.Count; }
        }

        public static FileTransferSourceSet FromScan(FileTransferScanResult scan)
        {
            if (scan == null || scan.Manifest == null) throw new ArgumentException("A scanned selection is required.", "scan");
            var set = new FileTransferSourceSet(scan.Manifest);
            for (var index = 0; index < scan.Manifest.Entries.Count; index++)
            {
                var entry = scan.Manifest.Entries[index];
                if (entry.IsDirectory) continue;
                string path;
                if (scan.SourcePaths.TryGetValue(entry.RelativePath, out path))
                {
                    set.Add(index, path);
                }
            }
            return set;
        }
    }

    internal sealed class FileTransferProgress
    {
        public long BytesTransferred;
        public long TotalBytes;
        public int EntriesCompleted;
        public int TotalEntries;
        public string CurrentEntry;
        public string PeerName;
        public string Direction;

        public FileTransferProgress()
        {
            CurrentEntry = string.Empty;
            PeerName = string.Empty;
            Direction = string.Empty;
        }
    }

    internal sealed class FileTransferSessionResult
    {
        public bool Succeeded;
        public bool Cancelled;
        public string Reason;
        public string Message;
        public FileTransferTaskState State;
        public FileTransferManifest Manifest;
        public List<string> PublishPaths;
        public FileTransferReceiver Receiver;
        public string PeerDeviceId;
        public string PeerName;
        public string TlsVersion;
        public long PeakBytesPerSecond;
        /// <summary>Direct send: where the files landed, and whether the folder should open once done.</summary>
        public string DestinationPath;
        public bool OpenFolderWhenDone;
        public long BytesTransferred;
        /// <summary>"clipboard" or "direct"; a direct result never reaches the clipboard (ADR-006).</summary>
        public string Delivery;
        /// <summary>Direct send: the offer's transfer id, used as the key of the pending-part ledger.</summary>
        public string TransferId;
        /// <summary>Direct send: the part files that survived a failed or cancelled session.</summary>
        public List<string> PendingParts;
        /// <summary>Clipboard sequence number captured before the transfer started (ADR-0006).</summary>
        public uint ClipboardToken;

        public FileTransferSessionResult()
        {
            Reason = string.Empty;
            Message = string.Empty;
            State = FileTransferTaskState.Created;
            PublishPaths = new List<string>();
            PeerDeviceId = string.Empty;
            PeerName = string.Empty;
            TlsVersion = string.Empty;
            DestinationPath = string.Empty;
            Delivery = FileTransferStates.DeliveryClipboard;
            TransferId = string.Empty;
            PendingParts = new List<string>();
        }
    }

    internal sealed class FileTransferHello
    {
        /// <summary>"file-transfer/1" or "file-transfer/2"; drives which handler owns the socket.</summary>
        public string Protocol;
        public string Mode;
        public string DeviceId;
        public string DeviceName;
        public string TransferId;
        public string EphemeralKey;
        /// <summary>The sending device's listening port, so the other side can call back later.</summary>
        public int ListenPort;
        /// <summary>Capability names a file-transfer/3 greeting announces (empty for v1 and v2).</summary>
        public List<string> Capabilities;
        /// <summary>
        /// The sender's relay public point when it is pairing. Relay keys are exchanged during pairing
        /// so a relayed clip never depends on a certificate key being exportable (ADR-0005).
        /// </summary>
        public string RelayPublicKey;

        public FileTransferHello()
        {
            Protocol = FileTransferProtocol.ProtocolId;
            Mode = "transfer";
            DeviceId = string.Empty;
            DeviceName = string.Empty;
            TransferId = string.Empty;
            EphemeralKey = string.Empty;
            Capabilities = new List<string>();
        }

        public bool HasCapability(string name)
        {
            for (var index = 0; index < Capabilities.Count; index++)
            {
                if (string.Equals(Capabilities[index], name, StringComparison.Ordinal)) return true;
            }
            return false;
        }

        public string ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["protocol"] = string.IsNullOrEmpty(Protocol) ? FileTransferProtocol.ProtocolId : Protocol;
            map["mode"] = Mode;
            map["device_id"] = DeviceId;
            map["device_name"] = DeviceName;
            map["transfer_id"] = TransferId;
            if (!string.IsNullOrEmpty(EphemeralKey)) map["eph"] = EphemeralKey;
            if (!string.IsNullOrEmpty(RelayPublicKey)) map["relay_pub"] = RelayPublicKey;
            if (ListenPort > 0) map["listen_port"] = ListenPort;
            if (Capabilities != null && Capabilities.Count > 0)
            {
                var caps = new List<object>(Capabilities.Count);
                for (var index = 0; index < Capabilities.Count; index++) caps.Add(Capabilities[index]);
                map["caps"] = caps;
            }
            return FileTransferJson.Write(map);
        }

        public static FileTransferHello FromJson(string json, out string error)
        {
            error = string.Empty;
            FileTransferHello hello;
            var accepted = TryParse(json, false, out hello, out error);
            return accepted ? hello : null;
        }

        /// <summary>
        /// Parses a greeting and keeps the protocol it named. <paramref name="allowV2"/> also admits
        /// the newer protocols; the v1-only send path leaves it false, so an old receiver still refuses
        /// file-transfer/2 and /3 cleanly.
        /// </summary>
        public static bool TryParse(string json, bool allowV2, out FileTransferHello hello, out string error)
        {
            hello = null;
            error = string.Empty;
            try
            {
                var source = FileTransferJson.ParseObject(json);
                var protocol = FileTransferJson.GetString(source, "protocol", string.Empty);
                var known = string.Equals(protocol, FileTransferProtocol.ProtocolId, StringComparison.Ordinal) ||
                            (allowV2 && (string.Equals(protocol, FileTransferProtocol.ProtocolIdV2, StringComparison.Ordinal) ||
                                         string.Equals(protocol, FileTransferProtocol.ProtocolIdV3, StringComparison.Ordinal)));
                if (!known)
                {
                    error = "unsupported_protocol";
                    return false;
                }
                var parsed = new FileTransferHello();
                parsed.Protocol = protocol;
                parsed.Mode = FileTransferJson.GetString(source, "mode", "transfer");
                parsed.DeviceId = FileTransferJson.GetString(source, "device_id", string.Empty);
                parsed.DeviceName = FileTransferJson.GetString(source, "device_name", string.Empty);
                parsed.TransferId = FileTransferJson.GetString(source, "transfer_id", string.Empty);
                parsed.EphemeralKey = FileTransferJson.GetString(source, "eph", string.Empty);
                parsed.RelayPublicKey = FileTransferJson.GetString(source, "relay_pub", string.Empty);
                parsed.ListenPort = FileTransferJson.GetInt(source, "listen_port", 0);
                var caps = FileTransferJson.GetArray(source, "caps");
                for (var index = 0; index < caps.Count; index++)
                {
                    var capability = caps[index] as string;
                    if (!string.IsNullOrEmpty(capability)) parsed.Capabilities.Add(capability);
                }
                hello = parsed;
                return true;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return false;
            }
        }
    }

    internal static class FileTransferSession
    {
        public const int DefaultTimeoutMilliseconds = 30000;

        public static FileTransferSessionResult Send(FileTransferIdentity identity, FileTransferTrustStore trust,
            FileTransferPairedDevice peer, FileTransferSourceSet source, FileTransferLimits limits,
            Func<bool> cancelled, Action<FileTransferProgress> progress)
        {
            var result = new FileTransferSessionResult();
            var manifest = source.Manifest;
            result.Manifest = manifest;
            result.PeerDeviceId = peer == null ? string.Empty : peer.DeviceId;
            result.PeerName = peer == null ? string.Empty : peer.Name;
            result.State = FileTransferTaskState.Created;
            if (identity == null || peer == null || string.IsNullOrEmpty(peer.Address) || peer.Port <= 0)
            {
                result.Reason = "peer_unavailable";
                result.Message = "No paired device was available to receive the selection.";
                result.State = FileTransferTaskState.Failed;
                return result;
            }

            TcpClient client = null;
            SslStream ssl = null;
            try
            {
                client = Connect(peer.Address, peer.Port, DefaultTimeoutMilliseconds);
                ssl = OpenTls(client, identity, peer);
                result.TlsVersion = FileTransferTls.DescribeNegotiated(ssl);

                var hello = new FileTransferHello
                {
                    Mode = "transfer",
                    DeviceId = identity.DeviceId,
                    DeviceName = identity.Name,
                    TransferId = manifest.TransferId
                };
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.Hello, hello.ToJson());

                var ack = ReadControl(ssl, FileTransferFrames.HelloAck, result);
                if (ack == null) return result;
                if (!FileTransferJson.GetBool(ack, "ok", false))
                {
                    result.Reason = FileTransferJson.GetString(ack, "reason", "hello_rejected");
                    result.Message = FileTransferJson.GetString(ack, "message", "The other device refused the connection.");
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }
                var ackId = FileTransferJson.GetString(ack, "device_id", string.Empty);
                if (!string.IsNullOrEmpty(ackId) && !string.Equals(ackId, peer.DeviceId, StringComparison.OrdinalIgnoreCase))
                {
                    result.Reason = "device_mismatch";
                    result.Message = "The device that answered is not the paired device Paxclip expected.";
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }
                var peerName = FileTransferJson.GetString(ack, "device_name", peer.Name);
                if (!string.IsNullOrEmpty(peerName)) result.PeerName = peerName;

                result.State = FileTransferTaskState.ManifestSent;
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.Manifest, manifest.ToJson());
                var accept = ReadControl(ssl, FileTransferFrames.ManifestResult, result);
                if (accept == null) return result;
                if (!FileTransferJson.GetBool(accept, "accepted", false))
                {
                    result.Reason = FileTransferJson.GetString(accept, "reason", "manifest_rejected");
                    result.Message = FileTransferJson.GetString(accept, "message", "The other device refused this selection.");
                    return result;
                }
                result.State = FileTransferTaskState.Accepted;

                var received = ReadReceivedMap(accept, manifest);
                var transferred = BytesAlreadyReceived(manifest, received);
                var started = DateTime.UtcNow;
                var report = new FileTransferProgress
                {
                    BytesTransferred = transferred,
                    TotalBytes = manifest.TotalBytes,
                    TotalEntries = manifest.Entries.Count,
                    PeerName = result.PeerName,
                    Direction = FileTransferTaskRecord.DirectionSend
                };

                for (var index = 0; index < manifest.Entries.Count; index++)
                {
                    if (cancelled != null && cancelled())
                    {
                        TrySendCancel(ssl);
                        result.Cancelled = true;
                        result.Reason = "cancelled";
                        result.Message = "The transfer was cancelled.";
                        result.State = FileTransferTaskState.Cancelled;
                        return result;
                    }
                    var entry = manifest.Entries[index];
                    if (entry.IsDirectory) continue;
                    report.CurrentEntry = entry.RelativePath;
                    var path = source.PathFor(index);
                    if (string.IsNullOrEmpty(path))
                    {
                        result.Reason = "source_missing";
                        result.Message = "A source file disappeared before it could be sent.";
                        result.State = FileTransferTaskState.Failed;
                        return result;
                    }

                    var chunkCount = manifest.ChunkCount(entry);
                    using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read,
                        FileTransferHashing.BufferBytes, FileOptions.SequentialScan))
                    {
                        if (stream.Length != entry.Size)
                        {
                            result.Reason = "source_changed";
                            result.Message = "A source file changed after it was scanned, so the transfer was stopped.";
                            result.State = FileTransferTaskState.Failed;
                            return result;
                        }
                        var buffer = new byte[manifest.ChunkSize];
                        for (var chunk = 0; chunk < chunkCount; chunk++)
                        {
                            List<int> already;
                            if (received.TryGetValue(index, out already) && already.Contains(chunk)) continue;
                            if (cancelled != null && cancelled())
                            {
                                TrySendCancel(ssl);
                                result.Cancelled = true;
                                result.Reason = "cancelled";
                                result.Message = "The transfer was cancelled.";
                                result.State = FileTransferTaskState.Cancelled;
                                return result;
                            }

                            var length = (int)manifest.ChunkLength(entry, chunk);
                            var offset = (long)chunk * manifest.ChunkSize;
                            stream.Seek(offset, SeekOrigin.Begin);
                            var read = 0;
                            while (read < length)
                            {
                                var count = stream.Read(buffer, read, length - read);
                                if (count <= 0) throw new EndOfStreamException("A source file ended early.");
                                read += count;
                            }
                            var digest = FileTransferHashing.HashBytes(buffer, 0, length);
                            FileTransferFrames.WriteChunk(ssl, index, chunk, digest, buffer, length);
                            var reply = ReadControl(ssl, FileTransferFrames.ChunkResult, result);
                            if (reply == null) return result;
                            if (!FileTransferJson.GetBool(reply, "ok", false))
                            {
                                result.Reason = FileTransferJson.GetString(reply, "reason", "chunk_rejected");
                                result.Message = FileTransferJson.GetString(reply, "message", "The other device rejected a file chunk.");
                                result.State = FileTransferTaskState.Failed;
                                return result;
                            }
                            transferred += length;
                            report.BytesTransferred = transferred;
                            // Reported per chunk so a large file still shows movement and a cancel
                            // request is noticed between chunks rather than after a whole file.
                            var seconds = Math.Max(0.001, (DateTime.UtcNow - started).TotalSeconds);
                            result.PeakBytesPerSecond = Math.Max(result.PeakBytesPerSecond, (long)(transferred / seconds));
                            Report(progress, report);
                        }
                    }

                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.EntryComplete, EntryCompleteJson(index, true, string.Empty, string.Empty));
                    var done = ReadControl(ssl, FileTransferFrames.EntryComplete, result);
                    if (done == null) return result;
                    if (!FileTransferJson.GetBool(done, "ok", false))
                    {
                        result.Reason = FileTransferJson.GetString(done, "reason", "entry_rejected");
                        result.Message = FileTransferJson.GetString(done, "message", "A sent file failed its check on the other device.");
                        result.State = FileTransferTaskState.Failed;
                        return result;
                    }
                    report.EntriesCompleted++;
                    Report(progress, report);
                }

                if (!WaitForFinalState(ssl, result)) return result;
                Report(progress, report);
                result.Succeeded = true;
                result.State = FileTransferTaskState.Completed;
                result.Reason = string.Empty;
                result.Message = string.Empty;
                return result;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is SocketException || ex is System.Security.Authentication.AuthenticationException ||
                      ex is System.Security.Cryptography.CryptographicException || ex is InvalidDataException ||
                      ex is EndOfStreamException || ex is UnauthorizedAccessException ||
                      ex is ObjectDisposedException || ex is ArgumentException))
                {
                    throw;
                }
                result.Reason = "connection_failed";
                result.Message = "The transfer could not finish: " + ex.Message;
                result.State = FileTransferTaskState.Failed;
                return result;
            }
            finally
            {
                if (ssl != null) try { ssl.Dispose(); } catch { }
                if (client != null) try { client.Close(); } catch { }
            }
        }

        internal static void Report(Action<FileTransferProgress> progress, FileTransferProgress value)
        {
            if (progress == null) return;
            try
            {
                progress(value);
            }
            catch
            {
                // A progress handler must never fail a transfer.
            }
        }

        internal static IDictionary<string, object> ReadControl(Stream stream, byte expectedType, FileTransferSessionResult result)
        {
            while (true)
            {
                var frame = FileTransferFrames.Read(stream);
                if (frame == null)
                {
                    result.Reason = "peer_closed";
                    result.Message = "The other device closed the connection before the transfer finished.";
                    result.State = FileTransferTaskState.Failed;
                    return null;
                }
                if (frame.Type == FileTransferFrames.Ping)
                {
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                    continue;
                }
                if (frame.Type == FileTransferFrames.Pong) continue;
                if (frame.Type == FileTransferFrames.ErrorFrame)
                {
                    var error = FileTransferJson.ParseObject(frame.PayloadText);
                    result.Reason = FileTransferJson.GetString(error, "reason", "peer_error");
                    result.Message = FileTransferJson.GetString(error, "message", "The other device reported a problem.");
                    result.State = FileTransferTaskState.Failed;
                    return null;
                }
                if (frame.Type == FileTransferFrames.Cancel)
                {
                    result.Cancelled = true;
                    result.Reason = "cancelled_by_peer";
                    result.Message = "The other device cancelled the transfer.";
                    result.State = FileTransferTaskState.Cancelled;
                    return null;
                }
                if (frame.Type == FileTransferFrames.TaskStateUpdate && expectedType != FileTransferFrames.TaskStateUpdate)
                {
                    // Informational state updates may arrive between replies; remember them and keep
                    // waiting for the reply this step needs.
                    var update = FileTransferJson.ParseObject(frame.PayloadText);
                    var announced = FileTransferJson.GetString(update, "state", string.Empty);
                    FileTransferTaskState state;
                    if (FileTransferStates.TryParse(announced, out state)) result.State = state;
                    continue;
                }
                if (frame.Type != expectedType)
                {
                    result.Reason = "unexpected_frame";
                    result.Message = "The other device sent a message this version did not expect.";
                    result.State = FileTransferTaskState.Failed;
                    return null;
                }
                return FileTransferJson.ParseObject(frame.PayloadText);
            }
        }

        private static bool WaitForFinalState(SslStream stream, FileTransferSessionResult result)
        {
            while (true)
            {
                var frame = FileTransferFrames.Read(stream);
                if (frame == null)
                {
                    result.Reason = "peer_closed";
                    result.Message = "The other device closed the connection before confirming the transfer.";
                    result.State = FileTransferTaskState.Failed;
                    return false;
                }
                if (frame.Type == FileTransferFrames.Ping)
                {
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                    continue;
                }
                if (frame.Type == FileTransferFrames.ErrorFrame || frame.Type == FileTransferFrames.Cancel)
                {
                    var control = ReadControlFrame(frame, result);
                    return control != null && false;
                }
                if (frame.Type != FileTransferFrames.TaskStateUpdate)
                {
                    result.Reason = "unexpected_frame";
                    result.Message = "The other device sent a message this version did not expect.";
                    result.State = FileTransferTaskState.Failed;
                    return false;
                }
                var update = FileTransferJson.ParseObject(frame.PayloadText);
                var stateText = FileTransferJson.GetString(update, "state", string.Empty);
                FileTransferTaskState state;
                if (!FileTransferStates.TryParse(stateText, out state)) continue;
                result.State = state;
                if (state == FileTransferTaskState.Completed || state == FileTransferTaskState.ClipboardReady)
                {
                    return true;
                }
                if (state == FileTransferTaskState.Failed)
                {
                    result.Reason = FileTransferJson.GetString(update, "reason", "not_completed");
                    result.Message = FileTransferJson.GetString(update, "message", "The other device could not finish the transfer.");
                    return false;
                }
                if (state == FileTransferTaskState.Cancelled)
                {
                    result.Cancelled = true;
                    result.Reason = "cancelled_by_peer";
                    result.Message = "The other device cancelled the transfer.";
                    return false;
                }
                if (state == FileTransferTaskState.Expired)
                {
                    result.Reason = "expired";
                    result.Message = "The transfer expired before it finished.";
                    return false;
                }
                // VERIFYING and similar: keep waiting.
            }
        }

        private static IDictionary<string, object> ReadControlFrame(FileTransferFrame frame, FileTransferSessionResult result)
        {
            return FileTransferJson.ParseObject(frame.PayloadText);
        }

        internal static string EntryCompleteJson(int index, bool ok, string reason, string message)
        {
            var map = FileTransferJson.NewObject();
            map["entry"] = index;
            map["ok"] = ok;
            if (!string.IsNullOrEmpty(reason)) map["reason"] = reason;
            if (!string.IsNullOrEmpty(message)) map["message"] = message;
            return FileTransferJson.Write(map);
        }

        internal static void WriteError(Stream stream, string reason, string message)
        {
            var map = FileTransferJson.NewObject();
            map["reason"] = reason;
            map["message"] = message;
            try
            {
                FileTransferFrames.WriteJson(stream, FileTransferFrames.ErrorFrame, FileTransferJson.Write(map));
            }
            catch
            {
            }
        }

        internal static void WriteState(Stream stream, string transferId, FileTransferTaskState state, long bytes, string reason, string message)
        {
            var map = FileTransferJson.NewObject();
            map["transfer_id"] = transferId;
            map["state"] = FileTransferStates.ToWire(state);
            map["bytes_received"] = bytes;
            if (!string.IsNullOrEmpty(reason)) map["reason"] = reason;
            if (!string.IsNullOrEmpty(message)) map["message"] = message;
            FileTransferFrames.WriteJson(stream, FileTransferFrames.TaskStateUpdate, FileTransferJson.Write(map));
        }

        private static void TrySendCancel(Stream stream)
        {
            try
            {
                FileTransferFrames.WriteJson(stream, FileTransferFrames.Cancel, "{}");
            }
            catch
            {
            }
        }

        internal static TcpClient Connect(string address, int port, int timeoutMilliseconds)
        {
            if (string.IsNullOrWhiteSpace(address)) throw new ArgumentException("An address is required.", "address");
            if (port <= 0 || port > 65535) throw new ArgumentException("A usable port is required.", "port");
            var client = new TcpClient { ReceiveTimeout = timeoutMilliseconds, SendTimeout = timeoutMilliseconds, NoDelay = true };
            try
            {
                var async = client.BeginConnect(IPAddress.Parse(StripBrackets(address)), port, null, null);
                if (!async.AsyncWaitHandle.WaitOne(timeoutMilliseconds))
                {
                    throw new IOException("The connection timed out.");
                }
                client.EndConnect(async);
                return client;
            }
            catch
            {
                client.Close();
                throw;
            }
        }

        private static string StripBrackets(string address)
        {
            var value = address.Trim();
            if (value.StartsWith("[", StringComparison.Ordinal) && value.EndsWith("]", StringComparison.Ordinal))
            {
                return value.Substring(1, value.Length - 2);
            }
            return value;
        }

        private static SslStream OpenTls(TcpClient client, FileTransferIdentity identity, FileTransferPairedDevice peer)
        {
            var stream = new SslStream(client.GetStream(), false, delegate(object sender, X509Certificate certificate,
                X509Chain chain, SslPolicyErrors errors)
            {
                var pin = FileTransferIdentity.PinOf(certificate == null ? null : new X509Certificate2(certificate));
                return !string.IsNullOrEmpty(pin) &&
                       string.Equals(pin, peer.CertificatePin, StringComparison.OrdinalIgnoreCase);
            });
            var certificates = new X509CertificateCollection();
            certificates.Add(identity.Certificate);
            stream.AuthenticateAsClient(peer.Address, certificates, FileTransferTls.Protocols(), false);
            return stream;
        }

        /// <summary>
        /// Opens TLS to a peer and reports the certificate pin actually presented. The direct-send path
        /// needs that pin to enforce ADR-011 (the greeting's device id must derive from it), which the
        /// paired-device send path does not because it already pins inside the handshake.
        /// </summary>
        internal static SslStream OpenTlsCapturing(TcpClient client, FileTransferIdentity identity,
            string expectedPin, out string observedPin)
        {
            var captured = string.Empty;
            var stream = new SslStream(client.GetStream(), false, delegate(object sender, X509Certificate certificate,
                X509Chain chain, SslPolicyErrors errors)
            {
                var pin = FileTransferIdentity.PinOf(certificate == null ? null : new X509Certificate2(certificate));
                captured = pin;
                if (string.IsNullOrEmpty(pin)) return false;
                if (string.IsNullOrEmpty(expectedPin)) return true; // first contact: pin for this session only
                return string.Equals(pin, expectedPin, StringComparison.OrdinalIgnoreCase);
            });
            var certificates = new X509CertificateCollection();
            certificates.Add(identity.Certificate);
            stream.AuthenticateAsClient("paxclip.local", certificates, FileTransferTls.Protocols(), false);
            observedPin = captured;
            return stream;
        }

        internal static SslStream AcceptTls(TcpClient client, FileTransferIdentity identity,
            Func<X509Certificate2, bool> peerFilter)
        {
            var stream = new SslStream(client.GetStream(), false, delegate(object sender, X509Certificate certificate,
                X509Chain chain, SslPolicyErrors errors)
            {
                if (certificate == null) return false;
                using (var peer = new X509Certificate2(certificate))
                {
                    return peerFilter(peer);
                }
            });
            stream.AuthenticateAsServer(identity.Certificate, true, FileTransferTls.Protocols(), false);
            return stream;
        }

        internal static Dictionary<int, List<int>> ReadReceivedMap(IDictionary<string, object> source, FileTransferManifest manifest)
        {
            var result = new Dictionary<int, List<int>>();
            object value;
            if (source == null || !source.TryGetValue("received", out value) || value == null) return result;
            var items = value as List<object>;
            if (items == null) return result;
            for (var index = 0; index < items.Count; index++)
            {
                var item = items[index] as IDictionary<string, object>;
                if (item == null) continue;
                var entry = FileTransferJson.GetInt(item, "entry", -1);
                if (entry < 0 || entry >= manifest.Entries.Count) continue;
                var chunks = new List<int>();
                var values = FileTransferJson.GetArray(item, "chunks");
                for (var chunk = 0; chunk < values.Count; chunk++)
                {
                    if (values[chunk] is long) chunks.Add((int)(long)values[chunk]);
                }
                result[entry] = chunks;
            }
            return result;
        }

        internal static long BytesAlreadyReceived(FileTransferManifest manifest, Dictionary<int, List<int>> received)
        {
            var total = 0L;
            foreach (var pair in received)
            {
                if (pair.Key < 0 || pair.Key >= manifest.Entries.Count) continue;
                var entry = manifest.Entries[pair.Key];
                for (var index = 0; index < pair.Value.Count; index++)
                {
                    total += manifest.ChunkLength(entry, pair.Value[index]);
                }
            }
            return total;
        }
    }
}
