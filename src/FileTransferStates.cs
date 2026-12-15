using System;

namespace Clipman
{
    internal enum FileTransferTaskState
    {
        Created,
        ManifestSent,
        Accepted,
        Transferring,
        Verifying,
        Completed,
        ClipboardReady,
        Failed,
        Cancelled,
        Paused,
        Expired,
        /// <summary>Metadata-only clip: the receiver may download the bytes later (file-transfer/3).</summary>
        WaitingDownload,
        /// <summary>The cached copy was removed by the user or by the retention sweep.</summary>
        Cleaned,
        /// <summary>Direct send: the offer was sent or shown and nobody has decided yet.</summary>
        Offered,
        /// <summary>Direct send: the other person pressed Decline. Nothing was written to disk.</summary>
        Declined
    }

    /// <summary>
    /// How a task ends its life. A clipboard task still has to publish CLIPBOARD_READY; a direct
    /// task is finished at COMPLETED because the files already sit where the user chose (ADR-006).
    /// </summary>
    internal enum FileTransferDelivery
    {
        Clipboard,
        Direct
    }

    /// <summary>
    /// Task states and the only transitions allowed between them. VERIFYING always precedes
    /// COMPLETED, and COMPLETED always precedes CLIPBOARD_READY, so a task can never claim files it
    /// has not checked or publish a clipboard it has not finished.
    /// </summary>
    internal static class FileTransferStates
    {
        public const string Created = "CREATED";
        public const string ManifestSent = "MANIFEST_SENT";
        public const string Accepted = "ACCEPTED";
        public const string Transferring = "TRANSFERRING";
        public const string Verifying = "VERIFYING";
        public const string Completed = "COMPLETED";
        public const string ClipboardReady = "CLIPBOARD_READY";
        public const string Failed = "FAILED";
        public const string Cancelled = "CANCELLED";
        public const string Paused = "PAUSED";
        public const string Expired = "EXPIRED";
        public const string WaitingDownload = "WAITING_DOWNLOAD";
        public const string Cleaned = "CLEANED";
        public const string Offered = "OFFERED";
        public const string Declined = "DECLINED";
        public const string DeliveryClipboard = "clipboard";
        public const string DeliveryDirect = "direct";

        public static string ToWire(FileTransferDelivery delivery)
        {
            return delivery == FileTransferDelivery.Direct ? DeliveryDirect : DeliveryClipboard;
        }

        public static bool TryParseDelivery(string wire, out FileTransferDelivery delivery)
        {
            switch ((wire ?? string.Empty).Trim().ToLowerInvariant())
            {
                case DeliveryDirect: delivery = FileTransferDelivery.Direct; return true;
                case DeliveryClipboard: delivery = FileTransferDelivery.Clipboard; return true;
                default: delivery = FileTransferDelivery.Clipboard; return false;
            }
        }

        public static string ToWire(FileTransferTaskState state)
        {
            switch (state)
            {
                case FileTransferTaskState.ManifestSent: return ManifestSent;
                case FileTransferTaskState.Accepted: return Accepted;
                case FileTransferTaskState.Transferring: return Transferring;
                case FileTransferTaskState.Verifying: return Verifying;
                case FileTransferTaskState.Completed: return Completed;
                case FileTransferTaskState.ClipboardReady: return ClipboardReady;
                case FileTransferTaskState.Failed: return Failed;
                case FileTransferTaskState.Cancelled: return Cancelled;
                case FileTransferTaskState.Paused: return Paused;
                case FileTransferTaskState.Expired: return Expired;
                case FileTransferTaskState.WaitingDownload: return WaitingDownload;
                case FileTransferTaskState.Cleaned: return Cleaned;
                case FileTransferTaskState.Offered: return Offered;
                case FileTransferTaskState.Declined: return Declined;
                default: return Created;
            }
        }

        public static bool TryParse(string wire, out FileTransferTaskState state)
        {
            switch ((wire ?? string.Empty).Trim().ToUpperInvariant())
            {
                case Created: state = FileTransferTaskState.Created; return true;
                case ManifestSent: state = FileTransferTaskState.ManifestSent; return true;
                case Accepted: state = FileTransferTaskState.Accepted; return true;
                case Transferring: state = FileTransferTaskState.Transferring; return true;
                case Verifying: state = FileTransferTaskState.Verifying; return true;
                case Completed: state = FileTransferTaskState.Completed; return true;
                case ClipboardReady: state = FileTransferTaskState.ClipboardReady; return true;
                case Failed: state = FileTransferTaskState.Failed; return true;
                case Cancelled: state = FileTransferTaskState.Cancelled; return true;
                case Paused: state = FileTransferTaskState.Paused; return true;
                case Expired: state = FileTransferTaskState.Expired; return true;
                case WaitingDownload: state = FileTransferTaskState.WaitingDownload; return true;
                case Cleaned: state = FileTransferTaskState.Cleaned; return true;
                case Offered: state = FileTransferTaskState.Offered; return true;
                case Declined: state = FileTransferTaskState.Declined; return true;
                default: state = FileTransferTaskState.Created; return false;
            }
        }

        public static bool IsTerminal(FileTransferTaskState state)
        {
            return IsTerminal(state, FileTransferDelivery.Clipboard);
        }

        /// <summary>
        /// Terminal depends on how the files left the wire. A clipboard task is only finished once
        /// the files are on the clipboard; a direct task is finished at COMPLETED, because the files
        /// already sit in the folder the user picked (ADR-006, ADR §3.7).
        /// </summary>
        public static bool IsTerminal(FileTransferTaskState state, FileTransferDelivery delivery)
        {
            if (state == FileTransferTaskState.Failed ||
                state == FileTransferTaskState.Cancelled ||
                state == FileTransferTaskState.Expired ||
                state == FileTransferTaskState.Declined ||
                state == FileTransferTaskState.Cleaned)
            {
                return true;
            }
            if (delivery == FileTransferDelivery.Direct)
            {
                return state == FileTransferTaskState.Completed;
            }
            return state == FileTransferTaskState.ClipboardReady;
        }

        public static bool CanTransition(FileTransferTaskState from, FileTransferTaskState to)
        {
            if (from == to) return false;
            switch (from)
            {
                case FileTransferTaskState.Created:
                    return to == FileTransferTaskState.ManifestSent ||
                           to == FileTransferTaskState.Offered ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                case FileTransferTaskState.Offered:
                    return to == FileTransferTaskState.Accepted ||
                           to == FileTransferTaskState.Declined ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                case FileTransferTaskState.ManifestSent:
                    return to == FileTransferTaskState.Accepted ||
                           to == FileTransferTaskState.WaitingDownload ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                case FileTransferTaskState.Accepted:
                    return to == FileTransferTaskState.WaitingDownload ||
                           to == FileTransferTaskState.Transferring ||
                           to == FileTransferTaskState.Paused ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                case FileTransferTaskState.Transferring:
                    return to == FileTransferTaskState.Verifying ||
                           to == FileTransferTaskState.Paused ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                case FileTransferTaskState.Verifying:
                    return to == FileTransferTaskState.Completed ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                case FileTransferTaskState.Completed:
                    return to == FileTransferTaskState.ClipboardReady ||
                           to == FileTransferTaskState.Cleaned ||
                           to == FileTransferTaskState.Failed;
                case FileTransferTaskState.WaitingDownload:
                    return to == FileTransferTaskState.Transferring ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired ||
                           to == FileTransferTaskState.Cleaned;
                case FileTransferTaskState.Paused:
                    return to == FileTransferTaskState.Transferring ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                default:
                    return false;
            }
        }

        public static string[] AllowedTargets(FileTransferTaskState from)
        {
            var all = (FileTransferTaskState[])Enum.GetValues(typeof(FileTransferTaskState));
            var allowed = new System.Collections.Generic.List<string>();
            for (var index = 0; index < all.Length; index++)
            {
                if (CanTransition(from, all[index])) allowed.Add(ToWire(all[index]));
            }
            return allowed.ToArray();
        }
    }
}