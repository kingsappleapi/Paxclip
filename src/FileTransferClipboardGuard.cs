using System;
using System.Runtime.InteropServices;

namespace Clipman
{
    /// <summary>
    /// Keeps the cross-device clipboard from replacing something the user copied after a transfer
    /// started (ADR-0006). Windows exposes a monotonically increasing sequence number that changes on
    /// every clipboard write, so comparing the number captured before a transfer with the number at
    /// publish time is enough to tell whether the user moved on.
    /// </summary>
    internal sealed class FileTransferClipboardGuard
    {
        private const int ClipboardWriteFailedRetries = 5;
        private uint publishedSequence;

        [DllImport("user32.dll")]
        private static extern uint GetClipboardSequenceNumber();

        /// <summary>
        /// The current sequence number, or zero when Windows cannot report it. Zero means "unknown"
        /// and never blocks a publish on its own.
        /// </summary>
        public static uint CaptureToken()
        {
            try
            {
                return GetClipboardSequenceNumber();
            }
            catch (Exception ex)
            {
                if (!(ex is DllNotFoundException || ex is EntryPointNotFoundException)) throw;
                return 0;
            }
        }

        /// <summary>True when the clipboard changed since <paramref name="token"/> was captured.</summary>
        public static bool HasChangedSince(uint token)
        {
            if (token == 0) return false;
            var now = CaptureToken();
            if (now == 0) return false;
            return now != token;
        }

        /// <summary>Records the sequence this device just wrote, so its own echo is not re-sent.</summary>
        public void NotePublished()
        {
            publishedSequence = CaptureToken();
        }

        public uint PublishedSequence
        {
            get { return publishedSequence; }
        }

        public const int MaximumWriteAttempts = ClipboardWriteFailedRetries;
    }
}