using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Threading;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// The cross-device file list: announced clips on the left of the state machine, cached files on
    /// the right. Every action is enabled from <see cref="FileTransferClipStates"/>, so a button that
    /// cannot work for the selected row is disabled rather than silently doing nothing.
    /// </summary>
    internal sealed class FileTransferClipCenterForm : Form
    {
        private readonly FileTransferService service;
        private readonly ListView list;
        private readonly Label detail;
        private readonly Button download;
        private readonly Button copy;
        private readonly Button open;
        private readonly Button reveal;
        private readonly Button saveCopy;
        private readonly Button remove;
        private readonly Button sendViaServer;
        private readonly System.Windows.Forms.Timer timer;
        private bool busy;

        public FileTransferClipCenterForm(FileTransferService service)
        {
            this.service = service;
            Text = "Paxclip Cross-device Files";
            StartPosition = FormStartPosition.CenterParent;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            Width = 900;
            Height = 500;
            MinimizeBox = false;
            MaximizeBox = true;
            ShowInTaskbar = false;

            list = new ListView
            {
                Dock = DockStyle.Fill,
                View = View.Details,
                FullRowSelect = true,
                MultiSelect = false,
                HideSelection = false,
                AccessibleName = "Cross-device files",
                AccessibleDescription = "Files other devices announced or sent. The state column says what you can do with each one."
            };
            list.Columns.Add("Name", 300);
            list.Columns.Add("From", 150);
            list.Columns.Add("Files", 60);
            list.Columns.Add("Size", 90);
            list.Columns.Add("State", 150);
            list.Columns.Add("When", 150);
            list.SelectedIndexChanged += delegate { UpdateActions(); };
            list.DoubleClick += delegate { ActivateSelected(); };

            detail = new Label
            {
                Dock = DockStyle.Bottom,
                AutoSize = false,
                Height = 56,
                Text = string.Empty,
                AccessibleName = "Selected clip detail"
            };

            download = NewButton("&Download", "Download the announced files into the Paxclip cache. Nothing is pasted until you ask for it.");
            download.Click += delegate { DownloadSelected(); };
            copy = NewButton("&Copy to clipboard", "Put the cached files on the Windows clipboard so you can paste them in Explorer.");
            copy.Click += delegate { CopySelected(); };
            open = NewButton("&Open file", "Open the cached file in its usual application. Paxclip never runs received files on its own.");
            open.Click += delegate { OpenSelected(false); };
            reveal = NewButton("Show in &folder", "Open the cache folder with this file selected.");
            reveal.Click += delegate { OpenSelected(true); };
            saveCopy = NewButton("Save a &copy...", "Copy the cached files to a folder you choose. The cached copy stays in the list.");
            saveCopy.Click += delegate { SaveSelectedCopy(); };
            remove = NewButton("&Remove from cache", "Delete the cached files. Open or copy them first if you still need them.");
            remove.Click += delegate { RemoveSelected(); };
            sendViaServer = NewButton("Send via Paxclip &Server...",
                "Choose files and relay them, encrypted, through your own Paxclip Server to a paired device on another network.");
            sendViaServer.Click += delegate { SendViaServer(); };
            var close = new Button { Text = "&Close", AutoSize = true, DialogResult = DialogResult.Cancel };
            close.AccessibleDescription = "Close the cross-device file list. Cached files stay where they are.";

            var buttons = new FlowLayoutPanel
            {
                Dock = DockStyle.Bottom,
                AutoSize = true,
                FlowDirection = FlowDirection.LeftToRight,
                Padding = new Padding(6)
            };
            buttons.Controls.Add(download);
            buttons.Controls.Add(copy);
            buttons.Controls.Add(open);
            buttons.Controls.Add(reveal);
            buttons.Controls.Add(saveCopy);
            buttons.Controls.Add(remove);
            buttons.Controls.Add(sendViaServer);
            buttons.Controls.Add(close);

            Controls.Add(list);
            Controls.Add(detail);
            Controls.Add(buttons);
            CancelButton = close;

            RefreshList();
            timer = new System.Windows.Forms.Timer { Interval = 2000 };
            timer.Tick += delegate { RefreshList(); };
            timer.Start();
            FormClosed += delegate { timer.Stop(); timer.Dispose(); };
            ContextHelp.Prepare(this, true);
        }

        private static Button NewButton(string text, string help)
        {
            var button = new Button { Text = text, AutoSize = true };
            button.AccessibleDescription = help;
            return button;
        }

        private FileTransferClipRecord SelectedRecord()
        {
            if (list.SelectedItems.Count != 1) return null;
            return list.SelectedItems[0].Tag as FileTransferClipRecord;
        }

        private void RefreshList()
        {
            if (busy) return;
            var selected = SelectedRecord();
            var records = service == null ? new List<FileTransferClipRecord>() : service.ClipRecords();
            list.BeginUpdate();
            try
            {
                list.Items.Clear();
                foreach (var record in records)
                {
                    var state = FileTransferClipStates.For(record);
                    var meta = record.Meta();
                    var name = meta != null && meta.Files.Count > 0 ? meta.Files[0].RelativeName : record.ClipId;
                    if (meta != null && meta.Files.Count > 1)
                    {
                        name = Localization.T("{0} and {1} more", name, meta.Files.Count - 1);
                    }
                    var item = new ListViewItem(name);
                    item.SubItems.Add(record.SourceDeviceName);
                    item.SubItems.Add(record.TotalFiles.ToString(CultureInfo.CurrentCulture));
                    item.SubItems.Add(FileTransferClipStates.FormatSize(record.TotalBytes));
                    item.SubItems.Add(FileTransferClipStates.Label(state));
                    item.SubItems.Add(FormatWhen(record));
                    item.Tag = record;
                    list.Items.Add(item);
                }
            }
            finally
            {
                list.EndUpdate();
            }

            if (selected != null)
            {
                for (var index = 0; index < list.Items.Count; index++)
                {
                    var candidate = list.Items[index].Tag as FileTransferClipRecord;
                    if (candidate != null && string.Equals(candidate.ClipId, selected.ClipId, StringComparison.Ordinal))
                    {
                        list.Items[index].Selected = true;
                        break;
                    }
                }
            }
            if (list.Items.Count > 0 && list.SelectedItems.Count == 0)
            {
                list.Items[0].Selected = true;
            }
            UpdateActions();
        }

        private static string FormatWhen(FileTransferClipRecord record)
        {
            if (record.CreatedUnixMs <= 0) return string.Empty;
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            return epoch.AddMilliseconds(record.CreatedUnixMs).ToLocalTime()
                .ToString("g", CultureInfo.CurrentCulture);
        }

        private void UpdateActions()
        {
            var record = SelectedRecord();
            var state = record == null ? string.Empty : FileTransferClipStates.For(record);
            download.Enabled = !busy && FileTransferClipStates.CanDownload(state);
            copy.Enabled = !busy && FileTransferClipStates.CanCopy(state);
            open.Enabled = !busy && FileTransferClipStates.CanOpen(state);
            reveal.Enabled = !busy && FileTransferClipStates.CanOpen(state);
            saveCopy.Enabled = !busy && FileTransferClipStates.CanCopy(state);
            remove.Enabled = !busy && FileTransferClipStates.CanRemove(state);
            if (record == null)
            {
                detail.Text = service == null
                    ? Localization.T("File transfer is unavailable in this session.")
                    : Localization.T("No cross-device files yet. Copy a file on a paired device, or wait for one to arrive.");
                list.AccessibleDescription = detail.Text;
                return;
            }
            var text = FileTransferClipStates.Describe(state, record.TotalFiles, record.TotalBytes);
            if (!string.IsNullOrEmpty(record.ErrorMessage)) text += " " + record.ErrorMessage;
            if (FileTransferClipStates.IsOnClipboard(record))
            {
                text += " " + Localization.T("These files are on your clipboard now.");
            }
            detail.Text = text;
            list.AccessibleDescription = text;
        }

        private void ActivateSelected()
        {
            var record = SelectedRecord();
            if (record == null) return;
            var state = FileTransferClipStates.For(record);
            if (FileTransferClipStates.CanDownload(state))
            {
                DownloadSelected();
            }
            else if (FileTransferClipStates.CanCopy(state))
            {
                CopySelected();
            }
        }

        private void DownloadSelected()
        {
            var record = SelectedRecord();
            if (record == null || busy) return;
            busy = true;
            UpdateActions();
            detail.Text = Localization.T("Downloading {0}...", record.TotalFiles);
            var clipId = record.ClipId;
            var thread = new Thread(delegate()
            {
                var result = service == null ? null : service.PullClip(clipId, false);
                var message = result == null
                    ? string.Empty
                    : result.Succeeded
                        ? Localization.T("The files are downloaded and ready to copy or open.")
                        : result.Message;
                OnWorkerFinished(message);
            });
            thread.IsBackground = true;
            thread.Start();
        }

        private void SendViaServer()
        {
            if (service == null || busy) return;
            if (!service.RelayAvailable)
            {
                detail.Text = Localization.T("Turn on the Paxclip Server relay and pair a device that supports it first.");
                return;
            }
            var paths = new List<string>();
            using (var dialog = new OpenFileDialog
            {
                Multiselect = true,
                Title = Localization.T("Files to relay through Paxclip Server")
            })
            {
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                paths.AddRange(dialog.FileNames);
            }
            if (paths.Count == 0) return;
            busy = true;
            UpdateActions();
            detail.Text = Localization.T("Encrypting and announcing through Paxclip Server...");
            var thread = new Thread(delegate()
            {
                var result = service.PublishViaRelay(paths);
                var message = result.Succeeded
                    ? Localization.T("Announced through Paxclip Server. The other device downloads it when you ask there.")
                    : result.Message;
                OnWorkerFinished(message);
            });
            thread.IsBackground = true;
            thread.Start();
        }

        private void OnWorkerFinished(string message)
        {
            try
            {
                if (IsDisposed || !IsHandleCreated) return;
                BeginInvoke(new Action(delegate
                {
                    busy = false;
                    RefreshList();
                    if (!string.IsNullOrEmpty(message)) detail.Text = message;
                }));
            }
            catch (Exception ex)
            {
                if (!(ex is ObjectDisposedException || ex is InvalidOperationException)) throw;
            }
        }

        private void CopySelected()
        {
            var record = SelectedRecord();
            if (record == null || service == null) return;
            var copied = service.PublishCachedClip(record.ClipId);
            detail.Text = copied
                ? Localization.T("The files are on the clipboard. Paste them in Explorer.")
                : Localization.T("Paxclip could not put these files on the clipboard. Try again in a moment.");
            RefreshList();
        }

        private void OpenSelected(bool reveal)
        {
            var record = SelectedRecord();
            if (record == null) return;
            var path = FirstExistingPath(record);
            if (path == null)
            {
                detail.Text = Localization.T("The cached file is no longer on disk.");
                return;
            }
            try
            {
                if (reveal)
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("explorer.exe",
                        "/select,\"" + path + "\"") { UseShellExecute = true });
                }
                else
                {
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(path) { UseShellExecute = true });
                }
            }
            catch (Exception ex)
            {
                if (!(ex is System.ComponentModel.Win32Exception || ex is InvalidOperationException ||
                      ex is FileNotFoundException))
                {
                    throw;
                }
                detail.Text = Localization.T("Windows could not open that file: {0}", ex.Message);
            }
        }

        private void SaveSelectedCopy()
        {
            var record = SelectedRecord();
            if (record == null) return;
            var path = FirstExistingPath(record);
            if (path == null)
            {
                detail.Text = Localization.T("The cached file is no longer on disk.");
                return;
            }
            if (File.Exists(path))
            {
                using (var dialog = new SaveFileDialog())
                {
                    dialog.Title = Localization.T("Save a copy of the received file");
                    dialog.FileName = Path.GetFileName(path);
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    try
                    {
                        File.Copy(path, dialog.FileName, true);
                        detail.Text = Localization.T("Saved a copy to {0}.", dialog.FileName);
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                        detail.Text = Localization.T("Paxclip could not save the copy: {0}", ex.Message);
                    }
                }
                return;
            }
            using (var dialog = new FolderBrowserDialog())
            {
                dialog.Description = Localization.T("Choose where to save a copy of these files");
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                var saved = 0;
                foreach (var source in record.CachedPaths)
                {
                    try
                    {
                        if (!File.Exists(source)) continue;
                        File.Copy(source, Path.Combine(dialog.SelectedPath, Path.GetFileName(source)), true);
                        saved++;
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    }
                }
                detail.Text = Localization.T("Saved {0} file(s) to {1}.", saved, dialog.SelectedPath);
            }
        }

        private void RemoveSelected()
        {
            var record = SelectedRecord();
            if (record == null || service == null) return;
            var answer = MessageBox.Show(this,
                Localization.T("Delete the cached files for this clip? The other device is not affected."),
                Localization.T("Paxclip Cross-device Files"), MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            service.RemoveCachedClip(record.ClipId);
            RefreshList();
        }

        private static string FirstExistingPath(FileTransferClipRecord record)
        {
            foreach (var path in record.CachedPaths ?? new List<string>())
            {
                if (File.Exists(path) || Directory.Exists(path)) return path;
            }
            return null;
        }
    }
}