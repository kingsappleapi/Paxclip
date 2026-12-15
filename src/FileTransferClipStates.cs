using System;
using System.Collections.Generic;
using System.IO;

namespace Clipman
{
    /// <summary>
    /// The seven states the cross-device file list shows, and the exact actions each one allows
    /// (ADR §3.8 / M1.1). Every action the list offers is decided here, so a state can never show a
    /// button that would do nothing, and the rule is covered by tests rather than by the form.
    /// </summary>
    internal static class FileTransferClipStates
    {
        public const string WaitingTransfer = "waiting_transfer";
        public const string Transferring = "transferring";
        public const string WaitingDownload = "waiting_download";
        public const string Cached = "cached";
        public const string Failed = "failed";
        public const string Expired = "expired";
        public const string Cleaned = "cleaned";

        /// <summary>
        /// Maps a stored record to one display state. "Transferring" also covers verifying, because
        /// the user sees one activity; the word the list shows is still accurate.
        /// </summary>
        public static string For(FileTransferClipRecord record)
        {
            if (record == null) return Cleaned;
            var state = (record.State ?? string.Empty).ToUpperInvariant();
            if (state == FileTransferClipRecord.StateWaitingDownload) return WaitingDownload;
            if (state == FileTransferClipRecord.StateCached) return Cached;
            if (state == FileTransferClipRecord.StateExpired) return Expired;
            if (state == FileTransferClipRecord.StateCleaned) return Cleaned;
            if (state == FileTransferClipRecord.StateFailed) return Failed;
            if (state == FileTransferStates.Created || state == FileTransferStates.ManifestSent ||
                state == FileTransferStates.Accepted || state == FileTransferStates.Offered ||
                state == FileTransferStates.Paused)
            {
                return WaitingTransfer;
            }
            if (state == FileTransferStates.Transferring || state == FileTransferStates.Verifying) return Transferring;
            if (state == FileTransferStates.Completed)
            {
                return record.CachedPaths != null && record.CachedPaths.Count > 0 ? Cached : WaitingTransfer;
            }
            if (state == FileTransferStates.ClipboardReady) return Cached;
            if (state == FileTransferStates.Cancelled) return Failed;
            return WaitingTransfer;
        }

        public static string Label(string display)
        {
            switch ((display ?? string.Empty).ToLowerInvariant())
            {
                case WaitingTransfer: return Localization.T("Waiting to send");
                case Transferring: return Localization.T("Transferring");
                case WaitingDownload: return Localization.T("Waiting for download");
                case Cached: return Localization.T("Cached");
                case Failed: return Localization.T("Failed");
                case Expired: return Localization.T("Expired");
                case Cleaned: return Localization.T("Cleared from cache");
                default: return display ?? string.Empty;
            }
        }

        /// <summary>Only an announced clip that is not on disk can be downloaded.</summary>
        public static bool CanDownload(string display)
        {
            return string.Equals(display, WaitingDownload, StringComparison.Ordinal);
        }

        /// <summary>Only bytes that are actually in the cache can be copied.</summary>
        public static bool CanCopy(string display)
        {
            return string.Equals(display, Cached, StringComparison.Ordinal);
        }

        /// <summary>True while these files are the ones the system clipboard points at.</summary>
        public static bool IsOnClipboard(FileTransferClipRecord record)
        {
            return record != null &&
                   string.Equals(record.State, FileTransferStates.ClipboardReady, StringComparison.Ordinal);
        }

        public static bool CanOpen(string display)
        {
            return CanCopy(display);
        }

        public static bool CanRetry(string display)
        {
            return string.Equals(display, Failed, StringComparison.Ordinal);
        }

        public static bool CanRemove(string display)
        {
            return string.Equals(display, Cached, StringComparison.Ordinal) ||
                   string.Equals(display, Failed, StringComparison.Ordinal) ||
                   string.Equals(display, Expired, StringComparison.Ordinal);
        }

        /// <summary>A sentence for the screen reader that says what the state means, not just its name.</summary>
        public static string Describe(string display, int fileCount, long totalBytes)
        {
            var size = FormatSize(totalBytes);
            var files = fileCount == 1 ? Localization.T("1 file") : Localization.T("{0} files", fileCount);
            switch ((display ?? string.Empty).ToLowerInvariant())
            {
                case WaitingTransfer: return Localization.T("{0}, {1}. Waiting for the sending device.", files, size);
                case Transferring: return Localization.T("{0}, {1}. Transferring now.", files, size);
                case WaitingDownload: return Localization.T("{0}, {1}. Needs a download before it can be pasted.", files, size);
                case Cached: return Localization.T("{0}, {1}. Cached and ready to paste or open.", files, size);
                case Failed: return Localization.T("{0}, {1}. The transfer failed.", files, size);
                case Expired: return Localization.T("{0}, {1}. No longer offered by the sending device.", files, size);
                case Cleaned: return Localization.T("{0}, {1}. Only the record remains; the files were cleared.", files, size);
                default: return Localization.T("{0}, {1}.", files, size);
            }
        }

        public static string FormatSize(long bytes)
        {
            if (bytes < 0) bytes = 0;
            if (bytes < 1024L) return Localization.T("{0} bytes", bytes);
            if (bytes < 1024L * 1024L) return Localization.T("{0} KB", (bytes / 1024L).ToString());
            if (bytes < 1024L * 1024L * 1024L) return Localization.T("{0} MB", (bytes / (1024L * 1024L)).ToString());
            return Localization.T("{0} GB", Math.Round((double)bytes / (1024.0 * 1024.0 * 1024.0), 1).ToString());
        }

        public static List<string> AllStates()
        {
            return new List<string>
            {
                WaitingTransfer, Transferring, WaitingDownload, Cached, Failed, Expired, Cleaned
            };
        }
    }
}