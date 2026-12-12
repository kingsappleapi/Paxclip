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
        Expired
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
                default: state = FileTransferTaskState.Created; return false;
            }
        }

        public static bool IsTerminal(FileTransferTaskState state)
        {
            return state == FileTransferTaskState.Failed ||
                   state == FileTransferTaskState.Cancelled ||
                   state == FileTransferTaskState.Expired ||
                   state == FileTransferTaskState.ClipboardReady;
        }

        public static bool CanTransition(FileTransferTaskState from, FileTransferTaskState to)
        {
            if (from == to) return false;
            switch (from)
            {
                case FileTransferTaskState.Created:
                    return to == FileTransferTaskState.ManifestSent ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                case FileTransferTaskState.ManifestSent:
                    return to == FileTransferTaskState.Accepted ||
                           to == FileTransferTaskState.Failed ||
                           to == FileTransferTaskState.Cancelled ||
                           to == FileTransferTaskState.Expired;
                case FileTransferTaskState.Accepted:
                    return to == FileTransferTaskState.Transferring ||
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
                           to == FileTransferTaskState.Failed;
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