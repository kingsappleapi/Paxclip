using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>Recent and running file transfers: device, size, speed, state and failure reason.</summary>
    internal sealed class FileTransferHistoryForm : Form
    {
        private readonly FileTransferService service;
        private readonly ListView list;
        private readonly Label status;
        private readonly Timer timer;
        private readonly Button cleanParts;

        public FileTransferHistoryForm(FileTransferService service)
        {
            this.service = service;
            Text = "Paxclip File Transfer History";
            StartPosition = FormStartPosition.CenterParent;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            Width = 860;
            Height = 460;
            MinimizeBox = false;
            MaximizeBox = false;
            ShowInTaskbar = false;
            FormBorderStyle = FormBorderStyle.FixedDialog;

            list = new ListView
            {
                Dock = DockStyle.Fill,
                View = View.Details,
                FullRowSelect = true,
                MultiSelect = false,
                AccessibleName = "File transfer history"
            };
            list.Columns.Add("When", 130);
            list.Columns.Add("Direction", 80);
            list.Columns.Add("Device", 140);
            list.Columns.Add("Selection", 220);
            list.Columns.Add("Size", 80);
            list.Columns.Add("Speed", 80);
            list.Columns.Add("State", 110);
            list.Columns.Add("Reason", 300);
            list.SelectedIndexChanged += delegate { ShowSelectedDetail(); };

            status = new Label { Dock = DockStyle.Bottom, AutoSize = false, Height = 52, Text = string.Empty, AccessibleName = "Transfer detail" };

            var clearHistory = new Button { Text = Localization.T("Clear &history"), AutoSize = true };
            clearHistory.AccessibleDescription = Localization.T("Remove the transfer log. Received files stay in the cache and on the clipboard.");
            clearHistory.Click += delegate
            {
                if (MessageBox.Show(this, Localization.T("Clear the transfer history? Received files are not deleted."), Localization.T("Paxclip File Transfer History"),
                        MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
                service.ClearHistory();
                RefreshList();
            };
            var close = new Button { Text = "&Close", AutoSize = true, DialogResult = DialogResult.Cancel };
            cleanParts = new Button { Text = Localization.T("Clean up unfinished &parts"), AutoSize = true };
            cleanParts.AccessibleName = "Clean up unfinished parts";
            cleanParts.AccessibleDescription = "Delete the part files that interrupted direct sends left in your folders. Files that already arrived are never touched.";
            cleanParts.Click += delegate { CleanUpPendingParts(); };
            var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, FlowDirection = FlowDirection.RightToLeft };
            buttons.Controls.Add(close);
            buttons.Controls.Add(cleanParts);
            buttons.Controls.Add(clearHistory);

            Controls.Add(list);
            Controls.Add(status);
            Controls.Add(buttons);
            CancelButton = close;

            RefreshList();
            timer = new Timer { Interval = 1000 };
            timer.Tick += delegate { RefreshList(); };
            timer.Start();
            FormClosed += delegate { timer.Stop(); timer.Dispose(); };
            ContextHelp.Prepare(this, true);
        }

        private void RefreshList()
        {
            var selected = list.SelectedItems.Count == 1 ? list.SelectedItems[0].Tag as string : null;
            list.BeginUpdate();
            list.Items.Clear();

            foreach (var activity in service.Activities(6))
            {
                if (activity.IsFinished) continue;
                var item = new ListViewItem(activity.StartedUtc.ToLocalTime().ToString("t", CultureInfo.CurrentCulture));
                item.SubItems.Add(activity.Direction == FileTransferTaskRecord.DirectionSend ? Localization.T("Sending") : Localization.T("Receiving"));
                item.SubItems.Add(activity.PeerName);
                item.SubItems.Add(Trim(activity.CurrentEntry, 60));
                item.SubItems.Add(Clipman.FileTransferManifest.FormatBytes(activity.TotalBytes));
                item.SubItems.Add(activity.BytesPerSecond > 0
                    ? Clipman.FileTransferManifest.FormatBytes(activity.BytesPerSecond) + "/s"
                    : string.Empty);
                item.SubItems.Add(activity.StateLabel);
                item.SubItems.Add(Localization.T(activity.ErrorMessage));
                item.Tag = "active:" + activity.TransferId;
                list.Items.Add(item);
            }

            foreach (var record in service.RecentTransfers(80))
            {
                var item = new ListViewItem(record.FinishedUtc == default(DateTime)
                    ? record.StartedUtc.ToLocalTime().ToString("g", CultureInfo.CurrentCulture)
                    : record.FinishedUtc.ToLocalTime().ToString("g", CultureInfo.CurrentCulture));
                item.SubItems.Add(record.Direction == FileTransferTaskRecord.DirectionSend ? Localization.T("Sending") : Localization.T("Receiving"));
                item.SubItems.Add(record.PeerName);
                item.SubItems.Add(Localization.T(Trim(record.Summary, 60)));
                item.SubItems.Add(Clipman.FileTransferManifest.FormatBytes(record.TotalBytes));
                item.SubItems.Add(record.PeakBytesPerSecond > 0
                    ? Clipman.FileTransferManifest.FormatBytes(record.PeakBytesPerSecond) + "/s"
                    : string.Empty);
                item.SubItems.Add(record.StateLabel);
                item.SubItems.Add(Localization.T(record.ErrorMessage));
                item.Tag = "history:" + record.Id;
                list.Items.Add(item);
            }
            list.EndUpdate();

            var pending = service.PendingParts();
            cleanParts.Enabled = pending.Count > 0;

            if (list.Items.Count == 0)
            {
                status.Text = Localization.T("No file transfers yet. Copy files on a paired device to start one.");
            }
            else if (selected != null)
            {
                for (var index = 0; index < list.Items.Count; index++)
                {
                    if (string.Equals(list.Items[index].Tag as string, selected, StringComparison.Ordinal))
                    {
                        list.Items[index].Selected = true;
                        break;
                    }
                }
            }
        }

        private void ShowSelectedDetail()
        {
            if (list.SelectedItems.Count != 1) return;
            var item = list.SelectedItems[0];
            status.Text = item.SubItems[4].Text + "  -  " + item.SubItems[6].Text +
                          (item.SubItems[7].Text.Length > 0 ? "  -  " + item.SubItems[7].Text : string.Empty);
        }

        /// <summary>
        /// Deletes the part files that interrupted direct sends left behind. Only what the pending
        /// ledger recorded is removed: completed files were renamed during the transfer and never
        /// appear in it (ADR-006 / ADR-010).
        /// </summary>
        private void CleanUpPendingParts()
        {
            var pending = service.PendingParts();
            if (pending.Count == 0)
            {
                status.Text = Localization.T("There are no unfinished parts to clean up.");
                RefreshList();
                return;
            }

            var files = 0;
            var bytes = 0L;
            foreach (var record in pending)
            {
                files += record.Parts.Count;
                foreach (var part in record.Parts)
                {
                    try
                    {
                        var info = new System.IO.FileInfo(part);
                        if (info.Exists) bytes += info.Length;
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is System.IO.IOException || ex is UnauthorizedAccessException || ex is ArgumentException)) throw;
                    }
                }
            }

            var answer = MessageBox.Show(this,
                Localization.T("Paxclip found {0} unfinished part files from interrupted direct sends, using {1}.",
                    files, Clipman.FileTransferManifest.FormatBytes(bytes)) +
                "\r\n\r\n" + Localization.T("Files that already arrived are never touched. Remove these parts?"),
                Localization.T("Paxclip File Transfer History"), MessageBoxButtons.YesNo, MessageBoxIcon.Warning,
                MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;

            var removed = service.RemovePendingParts();
            status.Text = Localization.T("Removed {0} unfinished part files.", removed);
            RefreshList();
        }

        private static string Trim(string text, int maximum)
        {
            if (string.IsNullOrEmpty(text)) return string.Empty;
            return text.Length <= maximum ? text : text.Substring(0, maximum - 1) + "...";
        }
    }
}