using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Text;
using System.Threading;

namespace Clipman
{
    internal sealed class FileTransferActivity
    {
        public string TransferId;
        public string Direction;
        public string PeerName;
        public string State;
        public string CurrentEntry;
        public string Summary;
        public string ErrorMessage;
        public long BytesTransferred;
        public long TotalBytes;
        public long BytesPerSecond;
        public int EntriesCompleted;
        public int TotalEntries;
        public DateTime StartedUtc;
        public DateTime UpdatedUtc;
        /// <summary>"clipboard" for the automatic sync, "direct" for a save-to-folder send (ADR-006).</summary>
        public string Delivery;

        public FileTransferActivity()
        {
            TransferId = string.Empty;
            Direction = FileTransferTaskRecord.DirectionSend;
            PeerName = string.Empty;
            State = FileTransferStates.Created;
            CurrentEntry = string.Empty;
            Summary = string.Empty;
            ErrorMessage = string.Empty;
            StartedUtc = DateTime.UtcNow;
            UpdatedUtc = StartedUtc;
            Delivery = FileTransferStates.DeliveryClipboard;
        }

        public bool IsFinished
        {
            get
            {
                return State == FileTransferStates.Completed ||
                       State == FileTransferStates.ClipboardReady ||
                       State == FileTransferStates.Failed ||
                       State == FileTransferStates.Cancelled ||
                       State == FileTransferStates.Expired ||
                       State == FileTransferStates.Declined;
            }
        }

        public string StateLabel
        {
            get
            {
                switch ((State ?? string.Empty).ToUpperInvariant())
                {
                    case FileTransferStates.Created: return Localization.T("Waiting");
                    case FileTransferStates.ManifestSent: return Localization.T("Contacting device");
                    case FileTransferStates.Accepted: return Localization.T("Accepted");
                    case FileTransferStates.Transferring: return Localization.T("Transferring");
                    case FileTransferStates.Verifying: return Localization.T("Checking files");
                    case FileTransferStates.Completed: return Localization.T("Completed");
                    case FileTransferStates.ClipboardReady: return Localization.T("On the clipboard");
                    case FileTransferStates.Failed: return Localization.T("Failed");
                    case FileTransferStates.Cancelled: return Localization.T("Cancelled");
                    case FileTransferStates.Paused: return Localization.T("Interrupted");
                    case FileTransferStates.Expired: return Localization.T("Expired");
                    case FileTransferStates.WaitingDownload: return Localization.T("Waiting for download");
                    case FileTransferStates.Cleaned: return Localization.T("Cleared from cache");
                    case FileTransferStates.Offered: return Localization.T("Waiting for the other device");
                    case FileTransferStates.Declined: return Localization.T("Declined");
                    default: return State ?? string.Empty;
                }
            }
        }
    }

    /// <summary>One queued send: either a set of paths from a file manager, or plain clipboard text.</summary>
    internal sealed class FileTransferJob
    {
        public string TransferId;
        public List<string> Paths;
        public string Text;
        /// <summary>"auto_cache" or "on_demand" for a file selection (see FileTransferClipMeta).</summary>
        public string Mode;
        /// <summary>Items the pre-transfer filter refused, with the reason each one was refused.</summary>
        public List<FileTransferFilteredItem> Filtered;
        /// <summary>Set for a direct send: the device the user picked in the save dialog.</summary>
        public string DirectDeviceId;
        /// <summary>The clipboard operation was Cut; only the on-demand path carries it (ADR-0009).</summary>
        public bool IsCut;

        public FileTransferJob()
        {
            Mode = FileTransferClipMeta.ModeAutoCache;
            Filtered = new List<FileTransferFilteredItem>();
        }

        public bool IsText
        {
            get { return Text != null; }
        }

        public bool IsDirect
        {
            get { return !string.IsNullOrEmpty(DirectDeviceId); }
        }
    }

    /// <summary>One path the filter refused, and the frozen reason code for it.</summary>
    internal sealed class FileTransferFilteredItem
    {
        public string Name;
        public string Reason;

        public FileTransferFilteredItem()
        {
            Name = string.Empty;
            Reason = string.Empty;
        }
    }

    /// <summary>
    /// Wires the clipboard, the LAN endpoint and the cache together. Copying files queues a transfer
    /// to the paired device; receiving publishes the verified files to the clipboard. Everything is
    /// opt-in and inert while <see cref="AppSettings.FileTransferEnabled"/> is off.
    /// </summary>
    internal sealed partial class FileTransferService : IDisposable
    {
        private readonly object sync = new object();
        private readonly AppSettings settings;
        private readonly string dataDirectory;
        private readonly Func<IList<string>, bool> publishClipboard;
        private readonly Action<string, Exception> log;
        private readonly Func<string> deviceNameProvider;
        private readonly Dictionary<string, FileTransferActivity> activities = new Dictionary<string, FileTransferActivity>(StringComparer.Ordinal);
        private readonly Queue<FileTransferJob> pending = new Queue<FileTransferJob>();
        private readonly Timer maintenanceTimer;

        private FileTransferIdentity identity;
        private FileTransferTrustStore trust;
        private FileTransferCache cache;
        private FileTransferHistoryStore history;
        private FileTransferPendingPartsStore pendingParts;
        private FileTransferClipStore outbox;
        private FileTransferClipStore inbox;
        private FileTransferCutJournal cutJournal;
        private FileTransferEndpoint endpoint;
        private FileTransferDiscovery discovery;
        private readonly FileTransferClipboardGuard clipboardGuard = new FileTransferClipboardGuard();
        private Thread worker;
        private bool stopping;
        private int runningSends;
        private List<string> lastPublishedPaths = new List<string>();
        private DateTime lastPublishedUtc = DateTime.MinValue;
        private string lastPublishedText = string.Empty;
        private DateTime lastPublishedTextUtc = DateTime.MinValue;

        public string LastError { get; private set; }
        public bool Running { get; private set; }

        /// <summary>Publishes received clipboard text. Supplied by the application once the UI exists.</summary>
        public Func<string, bool> PublishTextClipboard { get; set; }

        /// <summary>
        /// Called on a background thread when another device asks to pair. The application shows the
        /// prompt on its UI thread and returns the user's answer.
        /// </summary>
        public Func<FileTransferPairRequest, bool> PairRequestApprover { get; set; }

        /// <summary>
        /// Called on a background thread when a device offers files. The application shows the save
        /// dialog on its UI thread and returns the chosen folder (ADR-002).
        /// </summary>
        public IFileTransferOfferApprover OfferApprover { get; set; }

        /// <summary>
        /// True when unpaired devices may offer files. Read live from the settings so toggling the
        /// option takes effect without restarting the listener.
        /// </summary>
        public Func<bool> AllowUnpairedOffers { get; set; }

        /// <summary>
        /// Opens the folder a direct send landed in. Called once, after a completed transfer, and only
        /// when the user pressed "Save and open folder".
        /// </summary>
        public Action<string> OpenReceivedFolder { get; set; }

        public event EventHandler Changed;

        public FileTransferService(AppSettings settings, string dataDirectory,
            Func<IList<string>, bool> publishClipboard, Action<string, Exception> logBuilder, Func<string> deviceNameProvider)
        {
            if (settings == null) throw new ArgumentNullException("settings");
            this.settings = settings;
            this.dataDirectory = dataDirectory;
            this.publishClipboard = publishClipboard;
            this.log = logBuilder;
            this.deviceNameProvider = deviceNameProvider;
            LastError = string.Empty;
            maintenanceTimer = new Timer(delegate { Maintain(); }, null, 600000, 600000);
        }

        public bool Enabled
        {
            get { return settings.FileTransferEnabled; }
        }

        public int ListenPort
        {
            get
            {
                var local = endpoint;
                return local == null ? 0 : local.Port;
            }
        }

        public bool PairingOpen
        {
            get
            {
                var local = endpoint;
                return local != null && local.PairingOpen;
            }
        }

        public string LocalDeviceId
        {
            get
            {
                var local = identity;
                return local == null ? string.Empty : local.DeviceId;
            }
        }

        public string LocalDeviceName
        {
            get
            {
                var local = identity;
                return local == null ? (deviceNameProvider == null ? string.Empty : deviceNameProvider()) : local.Name;
            }
        }

        /// <summary>Starts or stops the listener to match the current settings.</summary>
        public void ApplySettings()
        {
            lock (sync)
            {
                if (!settings.FileTransferEnabled)
                {
                    StopLocked();
                    OnChanged();
                    return;
                }
                try
                {
                    EnsureInfrastructureLocked();
                    if (endpoint == null)
                    {
                        var limits = LimitsFor(settings);
                        var local = new FileTransferEndpoint(identity, trust, cache, limits,
                            delegate { return settings.FileTransferAutoReceive; }, log);
                        local.Completed += EndpointCompleted;
                        local.Paired += EndpointPaired;
                        local.PairRequestApprover = ApprovePairRequest;
                        local.OfferApprover = OfferApprover;
                        local.AllowUnpairedOffers = delegate { return settings.FileTransferAllowUnpairedOffers; };
                        local.PendingParts = PendingStore();
                        AttachEndpointState(local);
                        StartEndpointLocked(local);
                        endpoint = local;
                        Running = true;
                        LastError = string.Empty;
                    }
                    if (settings.FileTransferDiscoveryEnabled) EnsureDiscoveryLocked();
                    else StopDiscoveryLocked();
                    cache.MaximumBytes = settings.FileTransferCacheMaxBytes;
                    cache.Retention = TimeSpan.FromHours(Math.Max(1, settings.FileTransferRetentionHours));
                    EnsureWorkerLocked();
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is System.Net.Sockets.SocketException ||
                          ex is System.Security.Cryptography.CryptographicException || ex is InvalidOperationException))
                    {
                        throw;
                    }
                    Running = false;
                    LastError = Localization.T("File transfer could not start: ") + ex.Message;
                    if (log != null) log("Paxclip could not start the file-transfer listener.", ex);
                }
                OnChanged();
            }
        }

        /// <summary>
        /// Direct send: quote first, then let the other person decide where the files go. Nothing is
        /// transferred until they press Save, and the file bytes never touch this device's cache.
        /// </summary>
        public FileTransferActivity QueueDirectSend(IList<string> paths, string deviceId)
        {
            if (paths == null || paths.Count == 0) return null;
            var copy = paths.Where(path => !string.IsNullOrWhiteSpace(path)).Select(path => path.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            if (copy.Count == 0) return null;
            if (string.IsNullOrEmpty(deviceId))
            {
                LastError = "Choose the device to send to.";
                OnChanged();
                return null;
            }

            var activity = new FileTransferActivity();
            activity.TransferId = FileTransferManifest.NewTransferId();
            activity.Delivery = FileTransferStates.DeliveryDirect;
            activity.State = FileTransferStates.Created;
            activity.TotalEntries = copy.Count;
            lock (sync) activities[activity.TransferId] = activity;

            lock (sync)
            {
                pending.Enqueue(new FileTransferJob
                {
                    TransferId = activity.TransferId,
                    Paths = copy,
                    DirectDeviceId = deviceId
                });
                Monitor.PulseAll(sync);
                EnsureWorkerLocked();
            }
            OnChanged();
            return activity;
        }

        private void ExecuteDirectSend(FileTransferJob job)
        {
            var localIdentity = identity;
            var activity = ActivityFor(job.TransferId);
            if (activity == null) return;

            FileTransferPairedDevice target = null;
            foreach (var candidate in Devices())
            {
                if (string.Equals(candidate.DeviceId, job.DirectDeviceId, StringComparison.OrdinalIgnoreCase))
                {
                    target = candidate;
                    break;
                }
            }

            if (localIdentity == null || target == null)
            {
                LastError = "That device is no longer paired. Pair it again in File transfer settings.";
                activity.State = FileTransferStates.Failed;
                activity.ErrorMessage = LastError;
                RecordHistory(activity, target == null ? new List<FileTransferPairedDevice>() : new List<FileTransferPairedDevice> { target });
                OnChanged();
                return;
            }

            activity.PeerName = target.Name;

            string reason;
            string message;
            // The quote may spill its entry table to a temp directory (ADR-003), so the plan owns a
            // resource and the finally below releases it on every exit path.
            var plan = FileTransferStreamScanner.Plan(job.Paths, FileTransferLimits.V2(),
                FileTransferProtocol.DefaultChunkSize, FileTransferProtocol.NowUnixMs(), out reason, out message);
            if (plan == null)
            {
                activity.State = FileTransferStates.Failed;
                activity.ErrorMessage = message;
                activity.Summary = message;
                LastError = message;
                RecordHistory(activity, new List<FileTransferPairedDevice> { target });
                OnChanged();
                return;
            }

            activity.TotalBytes = plan.TotalBytes();
            activity.TotalEntries = plan.Entries.Count;
            activity.Summary = plan.Offer.RootName + " · " + plan.FileCount() + " file(s)";
            activity.CurrentEntry = plan.Offer.RootName;
            activity.State = FileTransferStates.Offered;
            activity.UpdatedUtc = DateTime.UtcNow;
            OnChanged();

            var report = new Action<FileTransferProgress>(delegate(FileTransferProgress progress)
            {
                lock (sync)
                {
                    activity.BytesTransferred = progress.BytesTransferred;
                    if (progress.TotalBytes > 0) activity.TotalBytes = progress.TotalBytes;
                    activity.EntriesCompleted = progress.EntriesCompleted;
                    if (!string.IsNullOrEmpty(progress.CurrentEntry)) activity.CurrentEntry = progress.CurrentEntry;
                    activity.UpdatedUtc = DateTime.UtcNow;
                    if (progress.BytesTransferred > 0 && activity.StartedUtc != default(DateTime))
                    {
                        var seconds = Math.Max(0.001, (DateTime.UtcNow - activity.StartedUtc).TotalSeconds);
                        activity.BytesPerSecond = (long)(progress.BytesTransferred / seconds);
                    }
                }
            });

            System.Net.Sockets.TcpClient client = null;
            System.Net.Security.SslStream ssl = null;
            try
            {
                client = FileTransferSession.Connect(target.Address, target.Port, FileTransferSession.DefaultTimeoutMilliseconds);
                string observedPin;
                ssl = FileTransferSession.OpenTlsCapturing(client, localIdentity, target.CertificatePin, out observedPin);
                var result = FileTransferOfferSender.Send(ssl, localIdentity, plan, target.DeviceId, observedPin,
                    target.Address, report, null);

                activity.State = FileTransferStates.ToWire(result.State);
                if (!result.Succeeded)
                {
                    activity.ErrorMessage = result.Message;
                }
                else
                {
                    activity.BytesTransferred = plan.TotalBytes();
                    activity.State = FileTransferStates.Completed;
                    LastError = string.Empty;
                    trust.NoteAddress(target.DeviceId, target.Address, target.Port);
                }
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is System.Net.Sockets.SocketException ||
                      ex is System.Security.Authentication.AuthenticationException ||
                      ex is System.Security.Cryptography.CryptographicException || ex is InvalidDataException ||
                      ex is EndOfStreamException || ex is UnauthorizedAccessException ||
                      ex is ObjectDisposedException || ex is ArgumentException))
                {
                    throw;
                }
                activity.State = FileTransferStates.Failed;
                activity.ErrorMessage = Localization.T("The direct send could not finish: ") + ex.Message;
                LastError = activity.ErrorMessage;
            }
            finally
            {
                if (ssl != null) try { ssl.Dispose(); } catch { }
                if (client != null) try { client.Close(); } catch { }
                // A spilled plan leaves a temp table behind; the session that read it is over.
                if (plan != null) try { plan.Dispose(); } catch { }
            }
            activity.UpdatedUtc = DateTime.UtcNow;
            RecordHistory(activity, new List<FileTransferPairedDevice> { target });
            OnChanged();
        }

        /// <summary>
        /// Called for every captured file event. Only deliberate copies are sent, and an echo of the
        /// paths Paxclip itself just published is ignored.
        /// </summary>
public void QueueClipboardCopy(IList<string> paths, string operation)
        {
            if (!settings.FileTransferEnabled) return;
            if (paths == null || paths.Count == 0) return;
            var isCut = IsCutOperation(operation);
            if (!IsCopyOperation(operation) && !isCut) return;
            if (IsOwnClipboardWrite(paths)) return;

            var copy = paths.Where(path => !string.IsNullOrWhiteSpace(path)).Select(path => path.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            if (copy.Count == 0) return;

            // The pre-transfer filter runs before anything is queued, so a folder, a link, a hidden
            // file or a key file never even becomes a transfer. What survives is classified into
            // "cache it now" or "announce it and wait to be asked" (ADR section 3.6).
            var rules = FileTransferFilterRules.FromSettings(settings);
            var kept = new List<string>();
            var requests = new List<FileTransferFilterRequest>();
            var filtered = new List<FileTransferFilteredItem>();
            foreach (var path in copy)
            {
                var request = BuildFilterRequest(path, string.Empty);
                var decision = FileTransferFilter.Evaluate(request, rules);
                if (decision.Skipped)
                {
                    filtered.Add(new FileTransferFilteredItem { Name = request.Name, Reason = decision.Reason });
                    continue;
                }
                kept.Add(path);
                requests.Add(request);
            }
            if (kept.Count == 0)
            {
                LastError = DescribeFiltered(filtered);
                OnChanged();
                return;
            }

            var targets = TargetDevices();
            if (targets.Count == 0)
            {
                LastError = Localization.T("No paired device is available yet. Pair a device in File transfer settings.");
                OnChanged();
                return;
            }

            var mode = FileTransferFilter.ModeForSelection(requests, rules);
            if (isCut && !string.Equals(mode, FileTransferClipMeta.ModeOnDemand, StringComparison.Ordinal))
            {
                // Cut semantics cover the v3 metadata-first path only; small automatic copies stay
                // copy-only so the source files are never touched by a push.
                LastError = Localization.T("Cut is only shared for files that need an on-demand download. The source files stay on this device.");
                OnChanged();
                return;
            }
            lock (sync)
            {
                pending.Enqueue(new FileTransferJob
                {
                    TransferId = FileTransferManifest.NewTransferId(),
                    Paths = kept,
                    Mode = mode,
                    Filtered = filtered,
                    IsCut = isCut
                });
                Monitor.PulseAll(sync);
                EnsureWorkerLocked();
            }
            OnChanged();
        }

        /// <summary>Reads the attributes the filter needs without following a link or opening the file.</summary>
        public static FileTransferFilterRequest BuildFilterRequest(string path, string application)
        {
            var request = new FileTransferFilterRequest
            {
                Path = (path ?? string.Empty).Trim(),
                SourceApplication = application ?? string.Empty
            };
            try
            {
                var attributes = File.GetAttributes(request.Path);
                request.IsDirectory = (attributes & FileAttributes.Directory) != 0;
                request.IsReparsePoint = (attributes & FileAttributes.ReparsePoint) != 0;
                request.IsDevice = (attributes & FileAttributes.Device) != 0;
                request.IsHidden = (attributes & FileAttributes.Hidden) != 0;
                request.IsSystem = (attributes & FileAttributes.System) != 0;
                request.Size = request.IsDirectory ? 0 : new FileInfo(request.Path).Length;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException ||
                      ex is NotSupportedException || ex is System.Security.SecurityException))
                {
                    throw;
                }
                request.Size = 0;
            }
            return request;
        }

        /// <summary>A sentence for the status bar that names why nothing was sent.</summary>
        public static string DescribeFiltered(IList<FileTransferFilteredItem> filtered)
        {
            if (filtered == null || filtered.Count == 0) return string.Empty;
            var reason = filtered[0].Reason;
            if (reason == FileTransferFilter.ReasonFolder)
            {
                return Localization.T("Folders are not sent automatically. Use Send to device to transfer a folder.");
            }
            if (reason == FileTransferFilter.ReasonExtension)
            {
                return Localization.T("This selection looks like private key material, so it stays on this device.");
            }
            if (reason == FileTransferFilter.ReasonHidden || reason == FileTransferFilter.ReasonSystem)
            {
                return Localization.T("Hidden and system files are not sent automatically.");
            }
            if (reason == FileTransferFilter.ReasonExcludedDirectory)
            {
                return Localization.T("This selection is in a folder you excluded from file transfer.");
            }
            if (reason == FileTransferFilter.ReasonSourceApplication)
            {
                return Localization.T("Copies from this application are ignored by your settings.");
            }
            if (reason == FileTransferFilter.ReasonReparse || reason == FileTransferFilter.ReasonSpecial)
            {
                return Localization.T("Links and special files are not sent automatically.");
            }
            return Localization.T("Nothing in this selection can be sent automatically.");
        }
        /// <summary>
        /// Called for every captured text event, so plain text reaches the paired device the same way
        /// copied files do. Turned off with <see cref="AppSettings.FileTransferSyncText"/>.
        /// </summary>
        public void QueueTextCopy(string text)
        {
            if (!settings.FileTransferEnabled) return;
            if (!settings.FileTransferSyncText) return;
            if (string.IsNullOrEmpty(text)) return;
            if (IsOwnTextWrite(text)) return;

            var limits = LimitsFor(settings);
            var bytes = Encoding.UTF8.GetByteCount(text);
            if (limits.MaximumFileBytes > 0 && bytes > limits.MaximumFileBytes)
            {
                LastError = Localization.T("This text is too large to share with another device.");
                OnChanged();
                return;
            }

            var targets = TargetDevices();
            if (targets.Count == 0)
            {
                LastError = Localization.T("No paired device is available yet. Pair a device in File transfer settings.");
                OnChanged();
                return;
            }

            lock (sync)
            {
                pending.Enqueue(new FileTransferJob
                {
                    TransferId = FileTransferManifest.NewTransferId(),
                    Text = text
                });
                Monitor.PulseAll(sync);
                EnsureWorkerLocked();
            }
            OnChanged();
        }

        /// <summary>True while the text on the clipboard is the one this device just published.</summary>
        public bool IsOwnTextWrite(string text)
        {
            if (string.IsNullOrEmpty(text)) return false;
            lock (sync)
            {
                if ((DateTime.UtcNow - lastPublishedTextUtc).TotalSeconds > 10) return false;
                return string.Equals(lastPublishedText, text, StringComparison.Ordinal);
            }
        }

        public static bool IsCopyOperation(string operation)
        {
            var value = (operation ?? string.Empty).Trim();
            if (value.Length == 0) return true;
            if (value.IndexOf("Move", StringComparison.OrdinalIgnoreCase) >= 0) return false;
            return value.IndexOf("Copy", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        public static bool IsCutOperation(string operation)
        {
            var value = (operation ?? string.Empty).Trim();
            if (value.Length == 0) return false;
            if (value.IndexOf("Cut", StringComparison.OrdinalIgnoreCase) >= 0) return true;
            // "Copy or Move" is ambiguous and stays on this device, exactly like IsCopyOperation.
            if (value.IndexOf("Copy", StringComparison.OrdinalIgnoreCase) >= 0) return false;
            return value.IndexOf("Move", StringComparison.OrdinalIgnoreCase) >= 0;
        }

        public bool IsOwnClipboardWrite(IList<string> paths)
        {
            if (paths == null || paths.Count == 0) return false;
            lock (sync)
            {
                if ((DateTime.UtcNow - lastPublishedUtc).TotalSeconds > 10) return false;
                if (lastPublishedPaths.Count != paths.Count) return false;
                var expected = new HashSet<string>(lastPublishedPaths, StringComparer.OrdinalIgnoreCase);
                foreach (var path in paths)
                {
                    if (!expected.Contains((path ?? string.Empty).Trim())) return false;
                }
                return true;
            }
        }

        public List<FileTransferDiscoveredPeer> DiscoveredPeers()
        {
            var local = discovery;
            return local == null ? new List<FileTransferDiscoveredPeer>() : local.Peers();
        }

        /// <summary>
        /// Copies an address found by discovery into the trust store so a paired device becomes
        /// reachable without the user re-entering it after a network change.
        /// </summary>
        private void DiscoveryChanged(object sender, EventArgs args)
        {
            var local = discovery;
            var store = trust;
            if (local == null || store == null) return;
            var found = local.Peers();
            var known = store.Snapshot();
            var updated = false;
            foreach (var peer in found)
            {
                foreach (var device in known)
                {
                    if (!string.Equals(device.DeviceId, peer.DeviceId, StringComparison.OrdinalIgnoreCase)) continue;
                    if (string.Equals(device.Address, peer.Address, StringComparison.Ordinal) && device.Port == peer.Port) continue;
                    store.NoteAddress(device.DeviceId, peer.Address, peer.Port);
                    updated = true;
                }
            }
            if (updated) OnChanged();
        }

        public List<FileTransferPairedDevice> Devices()
        {
            return trust == null ? new List<FileTransferPairedDevice>() : trust.Snapshot();
        }

        private FileTransferActivity ActivityFor(string transferId)
        {
            lock (sync)
            {
                FileTransferActivity activity;
                return activities.TryGetValue(transferId ?? string.Empty, out activity) ? activity : null;
            }
        }

        public void RemoveDevice(string deviceId)
        {
            if (trust == null || string.IsNullOrEmpty(deviceId)) return;
            trust.Remove(deviceId);
            OnChanged();
        }

        public void SetPreferred(string deviceId)
        {
            if (trust == null || string.IsNullOrEmpty(deviceId)) return;
            trust.SetPreferred(deviceId);
            OnChanged();
        }

        private void ProtectReceivedPaths(IList<string> paths)
        {
            var local = cache;
            if (local == null || paths == null || paths.Count == 0) return;
            local.ProtectAll(paths, DateTime.UtcNow.AddHours(Math.Max(1, settings.FileTransferRetentionHours)));
        }

        private void RecordReceivedHistory(FileTransferActivity activity)
        {
            var store = history;
            if (store == null || activity == null) return;
            var entry = new FileTransferHistoryEntry();
            entry.Id = activity.TransferId;
            entry.Direction = FileTransferTaskRecord.DirectionReceive;
            entry.PeerName = activity.PeerName;
            entry.Summary = string.IsNullOrEmpty(activity.Summary) ? activity.CurrentEntry : activity.Summary;
            entry.FileCount = activity.EntriesCompleted;
            entry.TotalBytes = activity.TotalBytes;
            entry.State = activity.State;
            entry.ErrorMessage = activity.ErrorMessage;
            entry.StartedUtc = activity.StartedUtc;
            entry.FinishedUtc = DateTime.UtcNow;
            try
            {
                store.Add(entry);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not save a received-clip history record.", ex);
            }
        }

        /// <summary>
        /// Another device announced a clip. It is kept as metadata only until the user downloads it,
        /// so the history can show "waiting for download" without any bytes on disk yet.
        /// </summary>
        private void EndpointClipAnnounced(object sender, FileTransferClipAnnouncedEventArgs args)
        {
            var record = args == null ? null : args.Record;
            if (record == null) return;
            var activity = new FileTransferActivity
            {
                TransferId = record.ClipId,
                Direction = FileTransferTaskRecord.DirectionReceive,
                PeerName = record.SourceDeviceName,
                State = FileTransferStates.WaitingDownload,
                TotalBytes = record.TotalBytes,
                TotalEntries = record.TotalFiles,
                CurrentEntry = record.ClipId,
                Summary = Localization.T("{0} file(s) waiting for download", record.TotalFiles)
            };
            lock (sync) activities[record.ClipId] = activity;
            RecordReceivedHistory(activity);
            OnChanged();
        }

        /// <summary>Announced and cached clips this device knows about.</summary>
        public List<FileTransferClipRecord> ClipRecords()
        {
            var store = inbox;
            return store == null ? new List<FileTransferClipRecord>() : store.Snapshot();
        }

        /// <summary>
        /// Downloads an announced clip and keeps it in the cache. <paramref name="publish"/> puts the
        /// verified files on the clipboard afterwards, which is what an explicit download means.
        /// </summary>
        public FileTransferPullResult PullClip(string clipId, bool publish)
        {
            var result = new FileTransferPullResult();
            var store = inbox;
            var record = store == null ? null : store.Find(clipId);
            if (record == null)
            {
                result.Reason = "clip_unknown";
                result.Message = Localization.T("That clip is no longer in the list.");
                return result;
            }
            var meta = record.Meta();
            if (meta == null)
            {
                result.Reason = "clip_unreadable";
                result.Message = Localization.T("The stored description of that clip could not be read.");
                return result;
            }
            var localIdentity = identity;
            if (localIdentity == null)
            {
                result.Reason = "not_enabled";
                result.Message = Localization.T("Turn on cross-device file clipboard before downloading.");
                return result;
            }
            FileTransferPairedDevice target = null;
            foreach (var device in DevicesWithLiveAddresses())
            {
                if (string.Equals(device.DeviceId, record.SourceDeviceId, StringComparison.OrdinalIgnoreCase))
                {
                    target = device;
                    break;
                }
            }
            if (target == null)
            {
                result.Reason = "peer_unavailable";
                result.Message = Localization.T("The device that offered this clip is no longer paired.");
                return result;
            }

            var activity = new FileTransferActivity
            {
                TransferId = record.ClipId,
                Direction = FileTransferTaskRecord.DirectionReceive,
                PeerName = record.SourceDeviceName,
                State = FileTransferStates.Transferring,
                TotalBytes = record.TotalBytes,
                TotalEntries = record.TotalFiles,
                Summary = meta.Files.Count > 0 ? meta.Files[0].RelativeName : string.Empty
            };
            lock (sync) activities[record.ClipId] = activity;

            record.State = FileTransferClipRecord.StateTransferring;
            store.Save();
            OnChanged();

            var report = new Action<FileTransferProgress>(delegate(FileTransferProgress progress)
            {
                lock (sync)
                {
                    activity.BytesTransferred = progress.BytesTransferred;
                    if (!string.IsNullOrEmpty(progress.CurrentEntry)) activity.CurrentEntry = progress.CurrentEntry;
                    activity.EntriesCompleted = progress.EntriesCompleted;
                    activity.UpdatedUtc = DateTime.UtcNow;
                }
            });

            var limits = LimitsFor(settings);
            var cacheLocal = cache;
            if (cacheLocal == null)
            {
                result.Reason = "cache_unavailable";
                result.Message = Localization.T("The file cache is not available yet.");
                return result;
            }
            result = FileTransferPullClient.Pull(localIdentity, target, meta, cacheLocal, limits, null, report);

            if (result.Succeeded)
            {
                record.State = FileTransferClipRecord.StateCached;
                record.CachedPaths = new List<string>(result.CachedPaths);
                record.ErrorMessage = string.Empty;
                activity.State = FileTransferStates.Completed;
                activity.BytesTransferred = result.BytesReceived;
                activity.Summary = meta.Files.Count + " file(s)";
                LastError = string.Empty;
                if (publish) PublishPathsForRecord(record);
            }
            else
            {
                record.State = FileTransferClipRecord.StateFailed;
                record.ErrorMessage = result.Message;
                activity.State = result.Cancelled ? FileTransferStates.Cancelled : FileTransferStates.Failed;
                activity.ErrorMessage = result.Message;
                if (!string.IsNullOrEmpty(result.Message)) LastError = result.Message;
            }
            record.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
            try
            {
                store.Save();
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not save the download state of a clip.", ex);
            }
            activity.UpdatedUtc = DateTime.UtcNow;
            RecordReceivedHistory(activity);
            OnChanged();
            return result;
        }

        /// <summary>
        /// Copies a clip that is already cached onto the clipboard. This is an explicit command from
        /// the user, so it never waits for the Clipboard Guard.
        /// </summary>
        public bool PublishCachedClip(string clipId)
        {
            var store = inbox;
            var record = store == null ? null : store.Find(clipId);
            if (record == null) return false;
            return PublishPathsForRecord(record);
        }

        private bool PublishPathsForRecord(FileTransferClipRecord record)
        {
            if (record == null || publishClipboard == null) return false;
            var paths = new List<string>();
            foreach (var path in record.CachedPaths ?? new List<string>())
            {
                if (File.Exists(path) || Directory.Exists(path)) paths.Add(path);
            }
            if (paths.Count == 0) return false;
            var published = false;
            for (var attempt = 0; attempt < 3 && !published; attempt++)
            {
                try
                {
                    published = publishClipboard(paths);
                }
                catch (Exception ex)
                {
                    if (log != null) log("Paxclip could not put cached files on the clipboard.", ex);
                    published = false;
                }
                if (!published) Thread.Sleep(200);
            }
            if (!published)
            {
                LastError = Localization.T("The files were kept in the cache, but another program was holding the clipboard.");
                OnChanged();
                return false;
            }
            clipboardGuard.NotePublished();
            ProtectReceivedPaths(paths);
            lock (sync)
            {
                lastPublishedPaths = new List<string>(paths);
                lastPublishedUtc = DateTime.UtcNow;
            }
            var localCache = cache;
            if (localCache != null)
            {
                var folder = localCache.TaskFolder(record.ClipId);
                var task = FileTransferTaskStore.Load(folder);
                if (task != null)
                {
                    task.State = FileTransferStates.ClipboardReady;
                    task.PublishPaths = new List<string>(paths);
                    try
                    {
                        FileTransferTaskStore.Save(folder, task);
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    }
                }
            }
            OnChanged();
            return true;
        }

        /// <summary>Deletes the cached bytes of a clip and records that only its metadata is left.</summary>
        public bool RemoveCachedClip(string clipId)
        {
            var store = inbox;
            var record = store == null ? null : store.Find(clipId);
            if (record == null) return false;
            var localCache = cache;
            if (localCache != null)
            {
                var folder = localCache.TaskFolder(clipId);
                try
                {
                    if (Directory.Exists(folder)) Directory.Delete(folder, true);
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    LastError = Localization.T("Paxclip could not delete the cached files: ") + ex.Message;
                    OnChanged();
                    return false;
                }
            }
            if (localCache != null) localCache.Blobs.ReleaseClip(clipId);
            record.State = FileTransferClipRecord.StateCleaned;
            record.CachedPaths = new List<string>();
            record.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
            try
            {
                store.Save();
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
            }
            OnChanged();
            return true;
        }

        /// <summary>
        /// Starts the listener so a device can be paired even while automatic file transfer is
        /// off. This endpoint never accepts files while the feature is off, because the acceptance
        /// callback also checks FileTransferEnabled. Discovery starts here too, whatever the
        /// setting says, because the pairing dialog only works by listing nearby devices; the
        /// preferences page reconciles both again when the dialog closes. Calling it again is
        /// harmless.
        /// </summary>
        public bool EnsureRunningForPairing()
        {
            lock (sync)
            {
                if (endpoint != null)
                {
                    EnsureDiscoveryLocked();
                    return true;
                }
                try
                {
                    EnsureInfrastructureLocked();
                    var local = new FileTransferEndpoint(identity, trust, cache, LimitsFor(settings),
                        delegate { return settings.FileTransferEnabled && settings.FileTransferAutoReceive; },
                        log);
                    local.Completed += EndpointCompleted;
                    local.Paired += EndpointPaired;
                    local.PairRequestApprover = ApprovePairRequest;
                        local.OfferApprover = OfferApprover;
                        local.AllowUnpairedOffers = delegate { return settings.FileTransferAllowUnpairedOffers; };
                        local.PendingParts = PendingStore();
                    AttachEndpointState(local);
                    StartEndpointLocked(local);
                    endpoint = local;
                    Running = true;
                    LastError = string.Empty;
                    EnsureDiscoveryLocked();
                    OnChanged();
                    return true;
                }
                catch (Exception ex)
                {
                    Running = false;
                    LastError = Localization.T("File transfer could not start: ") + ex.Message;
                    if (log != null) log("Paxclip could not start the file-transfer listener for pairing.", ex);
                    OnChanged();
                    return false;
                }
            }
        }

        public string BeginPairing()
        {
            var local = endpoint;
            if (local == null)
            {
                LastError = Localization.T("Turn on cross-device file clipboard before pairing.");
                OnChanged();
                return string.Empty;
            }
            var code = local.BeginPairing();
            OnChanged();
            return code;
        }

        public void EndPairing()
        {
            var local = endpoint;
            if (local != null) local.EndPairing();
            OnChanged();
        }

        public FileTransferPairingResult PairWith(string address, int port, string code)
        {
            var localIdentity = identity;
            if (localIdentity == null)
            {
                var missing = new FileTransferPairingResult
                {
                    Reason = "not_enabled",
                    Message = Localization.T("Turn on cross-device file clipboard before pairing.")
                };
                return missing;
            }
            System.Net.IPAddress resolvedAddress;
            string policyError;
            if (!LocalNetworkPolicy.TryResolveAllowedHost(address, out resolvedAddress, out policyError))
            {
                return new FileTransferPairingResult
                {
                    Reason = "local_network_required",
                    Message = policyError
                };
            }
            var result = FileTransferPairingSession.Initiate(localIdentity, resolvedAddress.ToString(), port, code, log);
            if (result.Succeeded && trust != null)
            {
                trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, resolvedAddress.ToString(), port);
                OnChanged();
            }
            return result;
        }

        /// <summary>
        /// Asks a device found on the network to pair. The other person approves the prompt there;
        /// <paramref name="status"/> is called with "prompting" once the request is waiting for them.
        /// </summary>
        public FileTransferPairingResult PairWithAddress(string address, int port, string expectedDeviceId,
            Action<string> status)
        {
            var localIdentity = identity;
            if (localIdentity == null)
            {
                var missing = new FileTransferPairingResult
                {
                    Reason = "not_enabled",
                    Message = Localization.T("Turn on cross-device file clipboard before pairing.")
                };
                return missing;
            }

            System.Net.IPAddress resolvedAddress;
            string policyError;
            if (!LocalNetworkPolicy.TryResolveAllowedHost(address, out resolvedAddress, out policyError))
            {
                return new FileTransferPairingResult
                {
                    Reason = "local_network_required",
                    Message = policyError
                };
            }

            var store = trust;
            var expectedPin = string.Empty;
            if (store != null && !string.IsNullOrEmpty(expectedDeviceId))
            {
                var known = store.FindById(expectedDeviceId);
                if (known != null) expectedPin = known.CertificatePin;
            }

            var result = FileTransferPairingSession.Request(localIdentity, resolvedAddress.ToString(), port, expectedDeviceId,
                expectedPin, ListenPort, status, log);
            if (result.Succeeded && store != null)
            {
                store.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, resolvedAddress.ToString(),
                    result.PeerPort > 0 ? result.PeerPort : port);
                OnChanged();
            }
            return result;
        }

        private bool ApprovePairRequest(FileTransferPairRequest request)
        {
            var approver = PairRequestApprover;
            return approver != null && approver(request);
        }

        public List<FileTransferActivity> Activities(int maximum)
        {
            lock (sync)
            {
                var items = activities.Values.ToList();
                items.Sort(delegate(FileTransferActivity left, FileTransferActivity right)
                {
                    return right.UpdatedUtc.CompareTo(left.UpdatedUtc);
                });
                return maximum > 0 && items.Count > maximum ? items.GetRange(0, maximum) : items;
            }
        }

        public List<FileTransferHistoryEntry> RecentTransfers(int maximum)
        {
            return history == null ? new List<FileTransferHistoryEntry>() : history.Recent(maximum);
        }

        public long CacheBytes()
        {
            var local = cache;
            return local == null ? 0 : local.TotalBytes();
        }

        public int ClearCache()
        {
            var local = cache;
            if (local == null) return 0;
            if (endpoint == null || !settings.FileTransferEnabled) return 0;
            var removed = local.ClearFinished(new HashSet<string>(ActiveTransferIds(), StringComparer.Ordinal));
            OnChanged();
            return removed;
        }

        public int ClearHistory()
        {
            return history == null ? 0 : history.Clear();
        }

        public static FileTransferLimits LimitsFor(AppSettings settings)
        {
            // Chunk size stays at the protocol default; a receiver may always lower it.
            return FileTransferLimits.Default();
        }

        /// <summary>
        /// The port to listen on. A paired device reaches this machine through its saved address, so
        /// the port has to survive a restart; deriving it from the device id keeps it stable without
        /// writing settings. A busy port falls back to a system-assigned one.
        /// </summary>
        private int PreferredListenPort()
        {
            if (settings.FileTransferListenPort > 0) return settings.FileTransferListenPort;
            if (identity == null || string.IsNullOrEmpty(identity.DeviceId)) return 0;
            var hash = 0;
            var id = identity.DeviceId;
            for (var index = 0; index < id.Length; index++)
            {
                hash = (hash * 31 + id[index]) & 0x7FFFFFFF;
            }
            return 33000 + (hash % 2000);
        }

        private void StartEndpointLocked(FileTransferEndpoint endpoint)
        {
            var preferred = PreferredListenPort();
            if (preferred <= 0)
            {
                endpoint.Start(IPAddress.Any, 0);
                return;
            }
            try
            {
                endpoint.Start(IPAddress.Any, preferred);
            }
            catch (System.Net.Sockets.SocketException ex)
            {
                if (log != null)
                {
                    log("Paxclip could not bind its stable listening port " + preferred +
                        "; falling back to a system-assigned port.", ex);
                }
                endpoint.Start(IPAddress.Any, 0);
            }
        }

        private void EnsureInfrastructureLocked()
        {
            if (identity == null)
            {
                identity = FileTransferIdentity.LoadOrCreate(Path.Combine(dataDirectory, "Identity"),
                    deviceNameProvider == null ? Environment.MachineName : deviceNameProvider());
            }
            if (trust == null) trust = new FileTransferTrustStore(dataDirectory);
            if (cache == null)
            {
                cache = new FileTransferCache(string.IsNullOrWhiteSpace(settings.FileTransferCacheDirectory)
                        ? Path.Combine(dataDirectory, "FileTransferCache")
                        : settings.FileTransferCacheDirectory,
                    settings.FileTransferCacheMaxBytes,
                    TimeSpan.FromHours(Math.Max(1, settings.FileTransferRetentionHours)));
            }
            if (history == null) history = new FileTransferHistoryStore(dataDirectory);
            if (outbox == null) outbox = new FileTransferClipStore(Path.Combine(dataDirectory, "file-clips-outgoing.json"), true);
            if (inbox == null) inbox = new FileTransferClipStore(Path.Combine(dataDirectory, "file-clips.json"), false);
            if (cutJournal == null) cutJournal = new FileTransferCutJournal(Path.Combine(dataDirectory, "file-cut-journal.json"));
        }

        /// <summary>
        /// Gives an endpoint the announcement ledgers and the clipboard probe it needs. Both are
        /// created by <see cref="EnsureInfrastructureLocked"/>, which every caller runs first.
        /// </summary>
        private void AttachEndpointState(FileTransferEndpoint local)
        {
            local.Outbox = outbox;
            local.Inbox = inbox;
            local.CutJournal = cutJournal;
            local.CaptureClipboardToken = delegate { return FileTransferClipboardGuard.CaptureToken(); };
            local.ClipAnnounced += EndpointClipAnnounced;
        }

        private void EnsureWorkerLocked()
        {
            if (worker != null) return;
            stopping = false;
            worker = new Thread(WorkerLoop) { IsBackground = true, Name = "Paxclip file transfer sender" };
            worker.Start();
        }

        private void StopLocked()
        {
            stopping = true;
            StopDiscoveryLocked();
            if (endpoint != null)
            {
                try { endpoint.Dispose(); } catch { }
                endpoint = null;
            }
            Monitor.PulseAll(sync);
            worker = null;
            runningSends = 0;
            Running = false;
            pending.Clear();
        }

        private void EnsureDiscoveryLocked()
        {
            if (discovery != null || endpoint == null || identity == null) return;
            var local = new FileTransferDiscovery(log);
            local.Changed += DiscoveryChanged;
            local.Start(endpoint.Port, identity.DeviceId, identity.Name, identity.CertificatePin);
            discovery = local;
            if (!local.Running && log != null && !string.IsNullOrEmpty(local.LastError))
            {
                log(local.LastError, null);
            }
        }

        private void StopDiscoveryLocked()
        {
            if (discovery == null) return;
            try
            {
                discovery.Changed -= DiscoveryChanged;
                discovery.Dispose();
            }
            catch { }
            discovery = null;
        }

        private void WorkerLoop()
        {
            while (true)
            {
                FileTransferJob next;
                lock (sync)
                {
                    if (stopping) return;
                    while (!stopping && (pending.Count == 0 || runningSends >= Math.Max(1, settings.FileTransferMaxConcurrentTransfers)))
                    {
                        Monitor.Wait(sync, 1000);
                        if (stopping) return;
                    }
                    next = pending.Dequeue();
                    runningSends++;
                }
                ThreadPool.QueueUserWorkItem(delegate(object state)
                {
                    var job = (FileTransferJob)state;
                    try
                    {
                        if (job.IsDirect) ExecuteDirectSend(job);
                else ExecuteSend(job);
                    }
                    catch (Exception ex)
                    {
                        if (log != null) log("Paxclip file transfer failed unexpectedly.", ex);
                        LastError = Localization.T("A file transfer failed unexpectedly: ") + ex.Message;
                    }
                    finally
                    {
                        lock (sync)
                        {
                            runningSends--;
                            Monitor.PulseAll(sync);
                        }
                        OnChanged();
                    }
                }, next);
            }
        }

        /// <summary>
        /// Fills in a missing or stale address from discovery. Pairing by code does not exchange
        /// listening ports, so a device paired that way becomes reachable through discovery.
        /// </summary>
        private List<FileTransferPairedDevice> DevicesWithLiveAddresses()
        {
            var devices = Devices();
            var local = discovery;
            if (local == null) return devices;
            foreach (var device in devices)
            {
                if (!string.IsNullOrEmpty(device.Address) && device.Port > 0) continue;
                var found = local.FindByDeviceId(device.DeviceId);
                if (found != null && found.Address.Length > 0 && found.Port > 0)
                {
                    device.Address = found.Address;
                    device.Port = found.Port;
                    if (trust != null) trust.NoteAddress(device.DeviceId, found.Address, found.Port);
                }
            }
            return devices;
        }

        private List<FileTransferPairedDevice> TargetDevices()
        {
            var devices = DevicesWithLiveAddresses();
            var all = devices.Where(device => !string.IsNullOrEmpty(device.Address) && device.Port > 0).ToList();
            if (all.Count == 0) return all;
            if (settings.FileTransferBroadcastToAll) return all;
            var preferred = all.FirstOrDefault(device => device.Preferred);
            if (preferred != null) return new List<FileTransferPairedDevice> { preferred };
            return new List<FileTransferPairedDevice> { all[0] };
        }

        /// <summary>
        /// Text travels as a one-file transfer of a temporary UTF-8 file, so the checksum, resume and
        /// cache code stay exactly the same. The manifest marks it as text, and the receiver puts the
        /// content on the clipboard instead of leaving a file behind.
        /// </summary>
        private void ExecuteSend(FileTransferJob job)
        {
            string temporaryPath = null;
            try
            {
                var paths = job.Paths;
                if (job.IsText)
                {
                    temporaryPath = Path.Combine(Path.GetTempPath(), "clipvault-text-" + job.TransferId + ".txt");
                    File.WriteAllText(temporaryPath, job.Text, new UTF8Encoding(false));
                    paths = new List<string> { temporaryPath };
                }
                if (paths == null || paths.Count == 0) return;
                ExecuteSendCore(job, paths, job.IsText, job.Text);
            }
            finally
            {
                if (temporaryPath != null)
                {
                    try { File.Delete(temporaryPath); } catch { }
                }
            }
        }

        private void ExecuteSendCore(FileTransferJob job, List<string> paths, bool isText, string text)
        {
            var transferId = job.TransferId;
            var localIdentity = identity;
            var targets = TargetDevices();
            var activity = new FileTransferActivity
            {
                TransferId = transferId,
                Direction = FileTransferTaskRecord.DirectionSend,
                PeerName = targets.Count == 1 ? targets[0].Name : targets.Count + " devices",
                State = FileTransferStates.Created,
                TotalEntries = paths.Count
            };
            lock (sync) activities[transferId] = activity;

            if (targets.Count == 0)
            {
                LastError = Localization.T("No paired device is reachable. Pair a device in File transfer settings.");
                activity.State = FileTransferStates.Failed;
                activity.ErrorMessage = LastError;
                RecordHistory(activity, targets);
                return;
            }

            // On-demand clips are announced before anything is read, so a large file is never hashed
            // until somebody actually asks for it (ADR-0004).
            if (!isText && string.Equals(job.Mode, FileTransferClipMeta.ModeOnDemand, StringComparison.Ordinal))
            {
                AnnounceClip(job, activity, paths, targets);
                return;
            }

            var options = new FileTransferScanner.ScanOptions
            {
                Limits = LimitsFor(settings),
                SourceDeviceId = localIdentity == null ? string.Empty : localIdentity.DeviceId,
                SourceDeviceName = localIdentity == null ? string.Empty : localIdentity.Name,
                LifetimeMilliseconds = Math.Max(1, settings.FileTransferRetentionHours) * 60L * 60L * 1000L,
                ChunkSize = FileTransferProtocol.DefaultChunkSize
            };
            var scan = FileTransferScanner.Scan(paths, options);
            if (!scan.Succeeded)
            {
                LastError = scan.ErrorMessage;
                activity.State = FileTransferStates.Failed;
                activity.ErrorMessage = scan.ErrorMessage;
                RecordHistory(activity, targets);
                return;
            }
            var manifest = scan.Manifest;
            manifest.TransferId = transferId;
            if (isText)
            {
                manifest.Payload = FileTransferProtocol.PayloadText;
                manifest.RootName = "Clipboard-text.txt";
            }
            activity.TotalBytes = manifest.TotalBytes;
            activity.TotalEntries = manifest.Entries.Count;
            activity.Summary = isText ? DescribeText(text) : manifest.DescribeSummary();
            activity.CurrentEntry = manifest.RootName;
            if (scan.Skipped.Count > 0)
            {
                activity.ErrorMessage = Localization.T("{0} item(s) were skipped, such as links or special files.", scan.Skipped.Count);
            }
            if (job.Filtered != null && job.Filtered.Count > 0)
            {
                activity.ErrorMessage = DescribeFiltered(job.Filtered);
            }

            var source = FileTransferSourceSet.FromScan(scan);
            var report = new Action<FileTransferProgress>(delegate(FileTransferProgress progress)
            {
                lock (sync)
                {
                    activity.BytesTransferred = progress.BytesTransferred;
                    activity.TotalBytes = progress.TotalBytes;
                    activity.EntriesCompleted = progress.EntriesCompleted;
                    activity.CurrentEntry = progress.CurrentEntry;
                    activity.UpdatedUtc = DateTime.UtcNow;
                    if (progress.BytesTransferred > 0 && activity.StartedUtc != default(DateTime))
                    {
                        var seconds = Math.Max(0.001, (DateTime.UtcNow - activity.StartedUtc).TotalSeconds);
                        activity.BytesPerSecond = (long)(progress.BytesTransferred / seconds);
                    }
                }
            });

            foreach (var target in targets)
            {
                activity.PeerName = target.Name;
                activity.State = FileTransferStates.Transferring;
                activity.UpdatedUtc = DateTime.UtcNow;
                OnChanged();

                var result = FileTransferSession.Send(identity, trust, target, source, LimitsFor(settings), null,
                    report);

                // A device that restarted, or was paired by an older build, can have a stale saved
                // port. Discovery sees the live one, so one retry is worth it before reporting a fail.
                if (!result.Succeeded && !result.Cancelled && IsAddressFailure(result.Reason) &&
                    RefreshTargetFromDiscovery(target))
                {
                    activity.State = FileTransferStates.Transferring;
                    activity.UpdatedUtc = DateTime.UtcNow;
                    OnChanged();
                    result = FileTransferSession.Send(identity, trust, target, source, LimitsFor(settings), null,
                        report);
                }

                activity.State = FileTransferStates.ToWire(result.State);
                if (!result.Succeeded)
                {
                    activity.ErrorMessage = result.Message;
                }
                else
                {
                    activity.BytesTransferred = manifest.TotalBytes;
                    activity.State = FileTransferStates.Completed;
                    LastError = string.Empty;
                    trust.NoteAddress(target.DeviceId, target.Address, target.Port);
                }
                activity.UpdatedUtc = DateTime.UtcNow;
                RecordHistory(activity, new List<FileTransferPairedDevice> { target });
                OnChanged();
            }
        }

        /// <summary>
        /// Announces a clip instead of pushing it. Only metadata is read: the digest is computed for
        /// files that the policy would cache anyway, and left empty for the ones it defers, so a large
        /// file costs nothing until the receiver asks for it.
        /// </summary>
        private void AnnounceClip(FileTransferJob job, FileTransferActivity activity, List<string> paths,
            List<FileTransferPairedDevice> targets)
        {
            var rules = FileTransferFilterRules.FromSettings(settings);
            var lifetime = Math.Max(1, settings.FileTransferRetentionHours) * 3600000L;
            var local = identity;
            string error;
            var meta = BuildClipMeta(job.TransferId, local == null ? string.Empty : local.DeviceId, paths,
                rules, lifetime, out error,
                job.IsCut ? FileTransferProtocol.OperationCut : FileTransferProtocol.OperationCopy);
            if (meta == null)
            {
                activity.State = FileTransferStates.Failed;
                activity.ErrorMessage = error;
                LastError = error;
                RecordHistory(activity, targets);
                OnChanged();
                return;
            }

            activity.TotalBytes = meta.TotalBytes;
            activity.TotalEntries = meta.TotalFiles;
            activity.Summary = Localization.T("{0} file(s) waiting for download", meta.Files.Count);
            activity.CurrentEntry = meta.Files.Count > 0 ? meta.Files[0].RelativeName : string.Empty;
            activity.State = FileTransferStates.WaitingDownload;
            activity.UpdatedUtc = DateTime.UtcNow;
            if (job.Filtered != null && job.Filtered.Count > 0)
            {
                activity.ErrorMessage = DescribeFiltered(job.Filtered);
            }

            var store = outbox;
            if (store != null)
            {
                var record = FileTransferClipStore.FromMeta(meta, local == null ? string.Empty : local.Name,
                    FileTransferClipRecord.StateWaitingDownload);
                for (var index = 0; index < paths.Count; index++) record.SourcePaths[index] = paths[index];
                store.Upsert(record);
                try
                {
                    store.Save();
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    if (log != null) log("Paxclip could not record an announced clip.", ex);
                }
            }
            OnChanged();

            foreach (var target in targets)
            {
                activity.PeerName = target.Name;
                activity.State = FileTransferStates.WaitingDownload;
                activity.UpdatedUtc = DateTime.UtcNow;
                OnChanged();
                var result = FileTransferClipAnnouncer.Announce(local, target, meta, ListenPort, log);
                if (!result.Succeeded)
                {
                    activity.State = FileTransferStates.Failed;
                    activity.ErrorMessage = result.Message;
                    LastError = result.Message;
                }
                else
                {
                    activity.State = FileTransferStates.WaitingDownload;
                    LastError = string.Empty;
                    if (trust != null) trust.NoteAddress(target.DeviceId, target.Address, target.Port);
                }
                activity.UpdatedUtc = DateTime.UtcNow;
                RecordHistory(activity, new List<FileTransferPairedDevice> { target });
                OnChanged();
            }
        }

        /// <summary>
        /// Builds the announcement from file names, sizes and modified times. Nothing is read unless
        /// the file is small enough to be cached, which is the ADR-0004 rule for digests.
        /// </summary>
        internal static FileTransferClipMeta BuildClipMeta(string clipId, string deviceId, IList<string> paths,
            FileTransferFilterRules rules, long lifetimeMilliseconds, out string error,
            string operation = FileTransferProtocol.OperationCopy)
        {
            error = string.Empty;
            rules = rules ?? FileTransferFilterRules.Default();
            var created = FileTransferProtocol.NowUnixMs();
            var files = new List<FileTransferClipFile>();
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (var index = 0; index < (paths == null ? 0 : paths.Count); index++)
            {
                var path = paths[index];
                try
                {
                    var info = new FileInfo(path);
                    if (!info.Exists)
                    {
                        error = Localization.T("A file in this selection is no longer available.");
                        return null;
                    }
                    var name = Path.GetFileName(path);
                    if (string.IsNullOrEmpty(name))
                    {
                        error = Localization.T("A file in this selection has no usable name.");
                        return null;
                    }
                    if (!names.Add(name))
                    {
                        error = "Two selected files have the same name, so they cannot both stay in one clip.";
                        return null;
                    }
                    var digest = string.Empty;
                    if (rules.AutoCacheMaxBytes > 0 && info.Length <= rules.AutoCacheMaxBytes)
                    {
                        long hashed;
                        digest = FileTransferHashing.HashFileHex(path, out hashed);
                        if (hashed != info.Length)
                        {
                            error = Localization.T("A file changed while it was being read, so nothing was announced.");
                            return null;
                        }
                    }
                    var extension = FileTransferFilter.ExtensionOf(name);
                    var file = new FileTransferClipFile();
                    file.RelativeName = name;
                    file.Extension = extension;
                    file.MimeType = FileTransferMime.TypeOf(extension);
                    file.Size = info.Length;
                    file.ModifiedUnixMs = ToUnixMilliseconds(info.LastWriteTimeUtc);
                    file.Sha256 = digest;
                    files.Add(file);
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException ||
                          ex is NotSupportedException || ex is System.Security.SecurityException))
                    {
                        throw;
                    }
                    error = Localization.T("A file in this selection could not be read: ") + ex.Message;
                    return null;
                }
            }
            if (files.Count == 0)
            {
                error = Localization.T("Nothing in this selection can be announced.");
                return null;
            }
            var meta = FileTransferClipMeta.FromSelection(clipId, deviceId, FileTransferClipMeta.ModeOnDemand,
                files, FileTransferProtocol.DefaultChunkSize, created, created + Math.Max(0, lifetimeMilliseconds),
                operation);
            string reason;
            string message;
            if (!meta.TryValidate(FileTransferLimits.Default(), created, out reason, out message))
            {
                error = message;
                return null;
            }
            return meta;
        }

        internal static long ToUnixMilliseconds(DateTime utc)
        {
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            var value = (long)(utc.ToUniversalTime() - epoch).TotalMilliseconds;
            return value < 0 ? 0 : value;
        }

        private static string DescribeText(string text)
        {
            var characters = text == null ? 0 : text.Length;
            return Localization.T("Clipboard text ({0} characters)", characters);
        }

        private static bool IsAddressFailure(string reason)
        {
            return string.Equals(reason, "peer_unavailable", StringComparison.Ordinal) ||
                   string.Equals(reason, "connection_failed", StringComparison.Ordinal);
        }

        /// <summary>Replaces a saved address with the live one, and reports whether anything changed.</summary>
        private bool RefreshTargetFromDiscovery(FileTransferPairedDevice target)
        {
            var local = discovery;
            if (local == null || target == null) return false;
            var found = local.FindByDeviceId(target.DeviceId);
            if (found == null || string.IsNullOrEmpty(found.Address) || found.Port <= 0) return false;
            if (string.Equals(target.Address, found.Address, StringComparison.Ordinal) &&
                target.Port == found.Port)
            {
                return false;
            }
            target.Address = found.Address;
            target.Port = found.Port;
            if (trust != null) trust.NoteAddress(target.DeviceId, found.Address, found.Port);
            if (log != null)
            {
                log("Paxclip switched " + target.Name + " to its discovered address " + found.Address + ":" +
                    found.Port + ".", null);
            }
            return true;
        }

        private void RecordHistory(FileTransferActivity activity, List<FileTransferPairedDevice> targets)
        {
            var store = history;
            if (store == null) return;
            var entry = new FileTransferHistoryEntry();
            entry.Id = activity.TransferId;
            entry.Direction = activity.Direction;
            entry.PeerName = activity.PeerName;
            entry.PeerDeviceId = targets.Count == 1 ? targets[0].DeviceId : string.Empty;
            entry.Summary = string.IsNullOrEmpty(activity.Summary) ? activity.CurrentEntry : activity.Summary;
            entry.FileCount = activity.EntriesCompleted;
            entry.TotalBytes = activity.TotalBytes;
            entry.State = activity.State;
            entry.ErrorMessage = activity.ErrorMessage;
            entry.StartedUtc = activity.StartedUtc;
            entry.FinishedUtc = activity.UpdatedUtc;
            try
            {
                store.Add(entry);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not save a file-transfer history record.", ex);
            }
        }

        /// <summary>
        /// A direct-send result never touches the clipboard: the files are already where the user put
        /// them. The folder opens at most once, and only after a completed transfer (ADR-012.2).
        /// A failed or cancelled session leaves its part files in the pending ledger so the same
        /// folder can resume them, and so cleanup has something to point at (ADR-006 / ADR-010).
        /// </summary>
        private void FinishDirectReceive(FileTransferSessionResult result)
        {
            var activity = new FileTransferActivity
            {
                TransferId = result.PeerDeviceId + "/direct",
                Direction = FileTransferTaskRecord.DirectionReceive,
                Delivery = FileTransferStates.DeliveryDirect,
                PeerName = result.PeerName,
                State = FileTransferStates.ToWire(result.State),
                BytesTransferred = result.BytesTransferred,
                TotalBytes = result.BytesTransferred,
                CurrentEntry = result.DestinationPath ?? string.Empty,
                Summary = result.DestinationPath ?? string.Empty
            };
            if (!result.Succeeded)
            {
                activity.ErrorMessage = result.Message;
                if (result.State != FileTransferTaskState.Declined) LastError = result.Message;
            }
            lock (sync) activities[activity.TransferId] = activity;
            if (!result.Succeeded)
            {
                RememberPendingParts(result);
                RecordHistory(activity, new List<FileTransferPairedDevice>());
                OnChanged();
                return;
            }

            // A retry that finally finished must forget the parts it no longer needs.
            ForgetPendingParts(result.TransferId);

            if (result.OpenFolderWhenDone && !string.IsNullOrEmpty(result.DestinationPath))
            {
                var open = OpenReceivedFolder;
                if (open != null)
                {
                    try { open(result.DestinationPath); }
                    catch (Exception ex)
                    {
                        if (log != null) log("Paxclip could not open the received folder.", ex);
                    }
                }
            }
            RecordHistory(activity, new List<FileTransferPairedDevice>());
            OnChanged();
        }

        /// <summary>The ledger of unfinished direct-send parts (ADR-006 / ADR-010).</summary>
        private FileTransferPendingPartsStore PendingStore()
        {
            lock (sync)
            {
                if (pendingParts == null)
                {
                    var store = new FileTransferPendingPartsStore(Path.Combine(dataDirectory, "file-transfer-pending.json"));
                    var hours = settings.FileTransferRetentionHours;
                    if (hours <= 0) hours = 24;
                    store.RetentionMilliseconds = hours * 3600000L;
                    store.Load();
                    pendingParts = store;
                }
                return pendingParts;
            }
        }

        /// <summary>Unfinished parts waiting in the user's folders. Never modified by this getter.</summary>
        public List<FileTransferPendingPartRecord> PendingParts()
        {
            return PendingStore().Records();
        }

        /// <summary>
        /// Deletes every recorded part file and empties the ledger. Completed files were renamed away
        /// during the transfer, so they are never in the ledger and can never be deleted here.
        /// </summary>
        public int RemovePendingParts()
        {
            var store = PendingStore();
            var removed = store.RemoveAll();
            if (log != null) log("Paxclip removed " + removed.ToString(CultureInfo.InvariantCulture) + " unfinished part files.", null);
            OnChanged();
            return removed;
        }

        private void RememberPendingParts(FileTransferSessionResult result)
        {
            if (result == null || result.PendingParts == null || result.PendingParts.Count == 0) return;
            try
            {
                PendingStore().Add(result.TransferId, result.DestinationPath,
                    result.PendingParts, FileTransferProtocol.NowUnixMs());
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not record the unfinished part files.", ex);
            }
        }

        private void ForgetPendingParts(string transferId)
        {
            if (string.IsNullOrEmpty(transferId)) return;
            try
            {
                PendingStore().Remove(transferId);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not clear the unfinished part record.", ex);
            }
        }

        private void EndpointCompleted(object sender, FileTransferCompletedEventArgs args)
        {
            var result = args.Result;
            if (result == null) return;
            if (result.Delivery == FileTransferStates.DeliveryDirect)
            {
                FinishDirectReceive(result);
                return;
            }
            if (result.Receiver == null) return;
            var local = cache;
            var store = history;
            var activity = new FileTransferActivity
            {
                TransferId = result.Manifest.TransferId,
                Direction = FileTransferTaskRecord.DirectionReceive,
                PeerName = result.PeerName,
                State = FileTransferStates.Completed,
                TotalBytes = result.Manifest.TotalBytes,
                BytesTransferred = result.Manifest.TotalBytes,
                TotalEntries = result.Manifest.Entries.Count,
                EntriesCompleted = result.Manifest.TotalFiles,
                CurrentEntry = result.Manifest.RootName
            };
            lock (sync) activities[activity.TransferId] = activity;

            if (!settings.FileTransferAutoReceive)
            {
                activity.State = FileTransferStates.Failed;
                activity.ErrorMessage = Localization.T("Automatic receive is off, so these files were not put on the clipboard.");
                RecordHistory(activity, new List<FileTransferPairedDevice>());
                OnChanged();
                return;
            }
            if (string.Equals(result.Manifest.Payload, FileTransferProtocol.PayloadText, StringComparison.Ordinal))
            {
                FinishTextReceive(result, activity, store);
                OnChanged();
                return;
            }
            if (!settings.FileTransferPublishToClipboard)
            {
                activity.State = FileTransferStates.Completed;
                activity.ErrorMessage = Localization.T("The files are in the Paxclip file cache. Copy them from Cross-device files when you need them.");
                ProtectReceivedPaths(result.PublishPaths);
                RecordReceivedHistory(activity);
                OnChanged();
                return;
            }
            if (FileTransferClipboardGuard.HasChangedSince(result.ClipboardToken))
            {
                activity.State = FileTransferStates.Completed;
                activity.ErrorMessage = Localization.T("The clipboard changed while the files were arriving, so they were kept in the file cache.");
                ProtectReceivedPaths(result.PublishPaths);
                RecordReceivedHistory(activity);
                OnChanged();
                return;
            }
            if (publishClipboard == null || result.PublishPaths.Count == 0)
            {
                activity.State = FileTransferStates.Failed;
                activity.ErrorMessage = Localization.T("The files arrived but the clipboard was not available.");
                RecordHistory(activity, new List<FileTransferPairedDevice>());
                OnChanged();
                return;
            }

            var published = false;
            for (var attempt = 0; attempt < 3 && !published; attempt++)
            {
                try
                {
                    published = publishClipboard(result.PublishPaths);
                }
                catch (Exception ex)
                {
                    if (log != null) log("Paxclip could not publish received files to the clipboard.", ex);
                    published = false;
                }
                if (!published) Thread.Sleep(200);
            }

            if (published)
            {
                result.Receiver.MarkClipboardReady();
                activity.State = FileTransferStates.ClipboardReady;
                var until = DateTime.UtcNow.AddHours(Math.Max(1, settings.FileTransferRetentionHours));
                if (local != null) local.ProtectAll(result.PublishPaths, until);
                lock (sync)
                {
                    lastPublishedPaths = result.PublishPaths.ToList();
                    lastPublishedUtc = DateTime.UtcNow;
                }
            }
            else
            {
                activity.State = FileTransferStates.Completed;
                activity.ErrorMessage = Localization.T("The files were received, but another program was holding the clipboard.");
            }
            if (store != null)
            {
                var entry = new FileTransferHistoryEntry();
                entry.Id = activity.TransferId;
                entry.Direction = activity.Direction;
                entry.PeerName = activity.PeerName;
                entry.PeerDeviceId = result.PeerDeviceId;
                entry.Summary = result.Manifest.DescribeSummary();
                entry.FileCount = result.Manifest.TotalFiles;
                entry.TotalBytes = result.Manifest.TotalBytes;
                entry.State = activity.State;
                entry.ErrorMessage = activity.ErrorMessage;
                entry.StartedUtc = activity.StartedUtc;
                entry.FinishedUtc = DateTime.UtcNow;
                try
                {
                    store.Add(entry);
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                }
            }
            OnChanged();
        }

        /// <summary>
        /// A received text manifest is one file in the cache. Read it straight to the clipboard, then
        /// delete it: the user asked for text to paste, not for a file to keep.
        /// </summary>
        private void FinishTextReceive(FileTransferSessionResult result, FileTransferActivity activity,
            FileTransferHistoryStore store)
        {
            var text = string.Empty;
            try
            {
                if (result.PublishPaths.Count > 0 && File.Exists(result.PublishPaths[0]))
                {
                    text = File.ReadAllText(result.PublishPaths[0], Encoding.UTF8);
                }
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not read received clipboard text.", ex);
            }

            var published = false;
            var publisher = PublishTextClipboard;
            if (publisher != null && text.Length > 0)
            {
                for (var attempt = 0; attempt < 3 && !published; attempt++)
                {
                    try
                    {
                        published = publisher(text);
                    }
                    catch (Exception ex)
                    {
                        if (log != null) log("Paxclip could not put received text on the clipboard.", ex);
                        published = false;
                    }
                    if (!published) Thread.Sleep(200);
                }
            }

            if (published)
            {
                result.Receiver.MarkClipboardReady();
                activity.State = FileTransferStates.ClipboardReady;
                lock (sync)
                {
                    lastPublishedText = text;
                    lastPublishedTextUtc = DateTime.UtcNow;
                }
            }
            else
            {
                activity.State = FileTransferStates.Completed;
                activity.ErrorMessage = Localization.T("The text arrived, but another program was holding the clipboard.");
            }

            activity.Summary = DescribeText(text);
            activity.CurrentEntry = DescribeText(text);
            activity.TotalBytes = Encoding.UTF8.GetByteCount(text);
            activity.BytesTransferred = activity.TotalBytes;
            activity.UpdatedUtc = DateTime.UtcNow;

            for (var index = 0; index < result.PublishPaths.Count; index++)
            {
                try { File.Delete(result.PublishPaths[index]); } catch { }
            }

            if (store != null)
            {
                var entry = new FileTransferHistoryEntry();
                entry.Id = activity.TransferId;
                entry.Direction = activity.Direction;
                entry.PeerName = activity.PeerName;
                entry.PeerDeviceId = result.PeerDeviceId;
                entry.Summary = activity.Summary;
                entry.FileCount = 1;
                entry.TotalBytes = activity.TotalBytes;
                entry.State = activity.State;
                entry.ErrorMessage = activity.ErrorMessage;
                entry.StartedUtc = activity.StartedUtc;
                entry.FinishedUtc = DateTime.UtcNow;
                try
                {
                    store.Add(entry);
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                }
            }
        }

        private void EndpointPaired(object sender, FileTransferPairedEventArgs args)
        {
            if (log != null)
            {
                log("Paxclip paired with " + args.Name + ".", null);
            }
            OnChanged();
        }

        private void Maintain()
        {
            if (!settings.FileTransferEnabled) return;
            SweepPendingParts();
            SweepClipLedgers();
            var local = cache;
            if (local == null) return;
            try
            {
                var active = new HashSet<string>(ActiveTransferIds(), StringComparer.Ordinal);
                local.CleanupExpired(active);
                local.EnforceQuota(active);
                // Blob bookkeeping follows the clip folders: a deleted clip loses its references, and
                // a blob nobody points at is reclaimed on the next sweep.
                local.Blobs.Verify();
                local.Blobs.CollectOrphans();
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not clean up the file-transfer cache.", ex);
            }
            OnChanged();
        }

        /// <summary>
        /// Ages out announcements and stops claiming a cache entry whose bytes the retention sweep
        /// already removed, so the cross-device list never shows "cached" for a file that is gone.
        /// </summary>
        private void SweepClipLedgers()
        {
            var now = FileTransferProtocol.NowUnixMs();
            foreach (var store in new[] { outbox, inbox })
            {
                if (store == null) continue;
                try
                {
                    var changed = store.Expire(now);
                    if (store == inbox)
                    {
                        foreach (var record in store.Snapshot())
                        {
                            if (!string.Equals(record.State, FileTransferClipRecord.StateCached, StringComparison.Ordinal)) continue;
                            var present = 0;
                            foreach (var path in record.CachedPaths)
                            {
                                if (File.Exists(path) || Directory.Exists(path)) present++;
                            }
                            if (present > 0) continue;
                            record.State = FileTransferClipRecord.StateCleaned;
                            record.CachedPaths = new List<string>();
                            store.Upsert(record);
                            changed++;
                        }
                    }
                    if (changed > 0) store.Save();
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    if (log != null) log("Paxclip could not tidy the cross-device clip list.", ex);
                }
            }
        }

        /// <summary>
        /// Removes parts that outlived the retention window (ADR-010). Only records this ledger knows
        /// about are touched, and only after the window passes, so a resumable send keeps its bytes.
        /// </summary>
        private void SweepPendingParts()
        {
            try
            {
                var hours = settings.FileTransferRetentionHours;
                if (hours <= 0) hours = 24;
                var expired = PendingStore().Sweep(hours * 3600000L, FileTransferProtocol.NowUnixMs());
                if (expired.Count > 0 && log != null)
                {
                    log("Paxclip removed the parts of " + expired.Count.ToString(CultureInfo.InvariantCulture) +
                        " direct send(s) past the retention window.", null);
                }
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                if (log != null) log("Paxclip could not sweep the unfinished part files.", ex);
            }
        }

        private List<string> ActiveTransferIds()
        {
            lock (sync)
            {
                return activities.Values.Where(activity => !activity.IsFinished)
                    .Select(activity => FileTransferCache.SafeTransferId(activity.TransferId)).ToList();
            }
        }

        private void OnChanged()
        {
            var handler = Changed;
            if (handler == null) return;
            try
            {
                handler(this, EventArgs.Empty);
            }
            catch
            {
            }
        }

        public void Dispose()
        {
            lock (sync)
            {
                StopLocked();
            }
            maintenanceTimer.Dispose();
            if (discovery != null)
            {
                try { discovery.Dispose(); } catch { }
                discovery = null;
            }
            if (identity != null)
            {
                identity.Dispose();
                identity = null;
            }
        }
    }
}

