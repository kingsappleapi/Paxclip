using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// Shared entry point for an explicit direct send (ADR-008): pick the source, pick the target
    /// device, then hand the work to <see cref="FileTransferService.QueueDirectSend"/>. Nothing is
    /// transferred until the other device presses Save, and the files never enter the clipboard cache.
    /// </summary>
    internal static class FileTransferSendPrompt
    {
        /// <summary>Asks for one or more files. Returns null when the user cancels.</summary>
        internal static string[] PickFiles(IWin32Window owner)
        {
            using (var dialog = new OpenFileDialog())
            {
                dialog.Title = Localization.T("Send files");
                dialog.Multiselect = true;
                dialog.CheckFileExists = true;
                dialog.CheckPathExists = true;
                if (dialog.ShowDialog(owner) != DialogResult.OK) return null;
                return dialog.FileNames;
            }
        }

        /// <summary>Asks for a single folder. Returns null when the user cancels.</summary>
        internal static string[] PickFolder(IWin32Window owner)
        {
            using (var dialog = new FolderBrowserDialog())
            {
                dialog.Description = Localization.T("Send a folder");
                dialog.ShowNewFolderButton = false;
                if (dialog.ShowDialog(owner) != DialogResult.OK) return null;
                if (string.IsNullOrWhiteSpace(dialog.SelectedPath)) return null;
                return new[] { dialog.SelectedPath };
            }
        }

        /// <summary>
        /// Starts the send. When <paramref name="deviceId"/> is empty the user picks the target first.
        /// Returns the queued activity, or null when nothing was queued.
        /// </summary>
        internal static FileTransferActivity Send(IWin32Window owner, FileTransferService service, IList<string> paths, string deviceId)
        {
            if (service == null) return null;

            var sources = ExistingPaths(paths);
            if (sources.Length == 0)
            {
                MessageBox.Show(owner, Localization.T("None of the selected items is still on disk."),
                    Localization.T("Paxclip Direct Send"), MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return null;
            }

            if (string.IsNullOrEmpty(deviceId))
            {
                using (var picker = new FileTransferSendTargetForm(service, sources, string.Empty))
                {
                    if (picker.ShowDialog(owner) != DialogResult.OK) return null;
                    deviceId = picker.SelectedDeviceId;
                }
            }
            if (string.IsNullOrEmpty(deviceId)) return null;

            var activity = service.QueueDirectSend(sources, deviceId);
            if (activity == null)
            {
                var reason = string.IsNullOrWhiteSpace(service.LastError)
                    ? Localization.T("Paxclip could not start the file send.")
                    : Localization.T(service.LastError);
                MessageBox.Show(owner, reason, Localization.T("Paxclip Direct Send"),
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return null;
            }
            return activity;
        }

        /// <summary>The one-sentence status shown after an offer is queued.</summary>
        internal static string QueuedMessage(FileTransferActivity activity)
        {
            var device = activity == null || string.IsNullOrEmpty(activity.PeerName)
                ? Localization.T("the other device")
                : activity.PeerName;
            var count = activity == null ? 0 : activity.TotalEntries;
            return count == 1
                ? Localization.T("Offer sent to {0}. It must press Save before anything is transferred.", device)
                : Localization.T("Offer sent to {0} for {1} items. It must press Save before anything is transferred.", device, count);
        }

        private static string[] ExistingPaths(IEnumerable<string> paths)
        {
            if (paths == null) return new string[0];
            return paths
                .Where(path => !string.IsNullOrWhiteSpace(path))
                .Select(path => path.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .Where(path => File.Exists(path) || Directory.Exists(path))
                .ToArray();
        }
    }
}