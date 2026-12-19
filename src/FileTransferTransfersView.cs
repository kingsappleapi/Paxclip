using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// First-level Transfers page: Inbox (received announced / cached clips), active transfers and
    /// the recent history, in one place instead of buttons buried inside Preferences.
    /// </summary>
    internal sealed class FileTransferTransfersView : UserControl
    {
        private readonly FileTransferService service;
        private readonly Button tabInbox;
        private readonly Button tabActive;
        private readonly Button tabHistory;
        private readonly Button clearHistoryButton;
        private readonly FlowLayoutPanel inboxFlow;
        private readonly FlowLayoutPanel activeFlow;
        private readonly FlowLayoutPanel historyFlow;
        private readonly Label noticeLabel;
        private readonly Label inboxEmpty;
        private readonly Label activeEmpty;
        private readonly Label historyEmpty;
        private int selectedTab;
        private string lastSignature = "\0";
        private string notice = string.Empty;
        private bool busy;
        private bool refreshQueued;

        public FileTransferTransfersView(FileTransferService service)
        {
            this.service = service;
            BackColor = RedesignTheme.Background;
            Dock = DockStyle.Fill;
            Padding = new Padding(28, 20, 28, 18);
            Font = new Font("Microsoft YaHei UI", 9f, FontStyle.Regular);

            var header = new Panel { Dock = DockStyle.Top, Height = 64, BackColor = RedesignTheme.Background };
            var title = RedesignTheme.TitleLabel("Transfers", 16.5f, true);
            title.Location = new Point(0, 0);
            var subtitle = RedesignTheme.BodyLabel("Files other devices sent you live here. Small files arrive on their own; large files download when you ask.");
            subtitle.Location = new Point(0, 32);
            header.Controls.Add(title);
            header.Controls.Add(subtitle);

            var bar = new Panel { Dock = DockStyle.Top, Height = 44, BackColor = RedesignTheme.Background };
            tabInbox = MakeTab("Inbox", 0);
            tabActive = MakeTab("In progress", 1);
            tabHistory = MakeTab("History", 2);
            tabInbox.Location = new Point(0, 4);
            tabActive.Location = new Point(tabInbox.Right + 4, 4);
            tabHistory.Location = new Point(tabActive.Right + 4, 4);
            tabInbox.Click += delegate { SelectTab(0); };
            tabActive.Click += delegate { SelectTab(1); };
            tabHistory.Click += delegate { SelectTab(2); };
            bar.Controls.Add(tabInbox);
            bar.Controls.Add(tabActive);
            bar.Controls.Add(tabHistory);

            clearHistoryButton = RedesignTheme.SecondaryButton("Clear history");
            clearHistoryButton.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            clearHistoryButton.Visible = false;
            clearHistoryButton.Click += delegate { ClearHistory(); };
            bar.Controls.Add(clearHistoryButton);
            bar.Resize += delegate
            {
                clearHistoryButton.Location = new Point(Math.Max(0, bar.ClientSize.Width - clearHistoryButton.Width), 4);
            };

            inboxFlow = MakeFlow();
            activeFlow = MakeFlow();
            historyFlow = MakeFlow();
            inboxEmpty = MakeEmpty("Your inbox is empty", "Copy files on a paired device, or send them from the Devices page, and they will show up here.");
            activeEmpty = MakeEmpty("Nothing is transferring right now", "Active sends and downloads appear here with their progress.");
            historyEmpty = MakeEmpty("No transfer history yet", "Completed, declined and expired transfers will be listed here.");

            var content = new Panel { Dock = DockStyle.Fill, BackColor = RedesignTheme.Background };
            content.Controls.Add(inboxFlow);
            content.Controls.Add(inboxEmpty);
            content.Controls.Add(activeFlow);
            content.Controls.Add(activeEmpty);
            content.Controls.Add(historyFlow);
            content.Controls.Add(historyEmpty);
            activeFlow.Visible = activeEmpty.Visible = historyFlow.Visible = historyEmpty.Visible = false;

            var footer = new Panel { Dock = DockStyle.Bottom, Height = 26, BackColor = RedesignTheme.Background };
            noticeLabel = new Label
            {
                Dock = DockStyle.Fill,
                AutoEllipsis = true,
                TextAlign = ContentAlignment.MiddleLeft,
                ForeColor = RedesignTheme.AccentStrong,
                BackColor = RedesignTheme.Background
            };
            footer.Controls.Add(noticeLabel);

            Controls.Add(content);
            Controls.Add(footer);
            Controls.Add(bar);
            Controls.Add(header);

            ContextHelp.Prepare(this, true);
            if (service != null) service.Changed += ServiceChanged;
            SelectTab(0);
            RefreshAll(true);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing && service != null) service.Changed -= ServiceChanged;
            base.Dispose(disposing);
        }

        protected override void OnVisibleChanged(EventArgs e)
        {
            base.OnVisibleChanged(e);
            if (Visible) RefreshAll(false);
        }

        private Button MakeTab(string englishText, int index)
        {
            var button = new Button
            {
                Text = Localization.T(englishText),
                AccessibleName = Localization.T(englishText),
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowAndShrink,
                MinimumSize = new Size(0, 32),
                Padding = new Padding(12, 4, 12, 4),
                FlatStyle = FlatStyle.Flat,
                UseVisualStyleBackColor = false,
                Cursor = Cursors.Hand,
                BackColor = RedesignTheme.Surface,
                ForeColor = RedesignTheme.InkSecondary
            };
            button.FlatAppearance.BorderSize = 1;
            button.FlatAppearance.BorderColor = RedesignTheme.Line;
            button.FlatAppearance.MouseOverBackColor = Color.FromArgb(238, 242, 238);
            return button;
        }

        private static FlowLayoutPanel MakeFlow()
        {
            var flow = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                FlowDirection = FlowDirection.TopDown,
                WrapContents = false,
                AutoScroll = true,
                BackColor = RedesignTheme.Background,
                Padding = new Padding(0, 4, 4, 4)
            };
            flow.Resize += delegate { ResizeRows(flow); };
            return flow;
        }

        private static void ResizeRows(FlowLayoutPanel flow)
        {
            if (flow == null || flow.IsDisposed) return;
            var width = flow.ClientSize.Width - flow.Padding.Horizontal - 4;
            if (flow.VerticalScroll.Visible) width -= SystemInformation.VerticalScrollBarWidth;
            width = Math.Max(260, width);
            for (var i = 0; i < flow.Controls.Count; i++)
            {
                flow.Controls[i].Width = width;
            }
        }

        private static Label MakeEmpty(string titleText, string bodyText)
        {
            return new Label
            {
                Dock = DockStyle.Fill,
                TextAlign = ContentAlignment.MiddleCenter,
                ForeColor = RedesignTheme.InkMuted,
                Text = Localization.T(titleText) + Environment.NewLine + Environment.NewLine + Localization.T(bodyText),
                Padding = new Padding(24)
            };
        }

        private void SelectTab(int index)
        {
            selectedTab = index;
            StyleTab(tabInbox, index == 0);
            StyleTab(tabActive, index == 1);
            StyleTab(tabHistory, index == 2);
            clearHistoryButton.Visible = index == 2;
            inboxFlow.Visible = index == 0;
            inboxEmpty.Visible = index == 0 && inboxFlow.Controls.Count == 0;
            activeFlow.Visible = index == 1;
            activeEmpty.Visible = index == 1 && activeFlow.Controls.Count == 0;
            historyFlow.Visible = index == 2;
            historyEmpty.Visible = index == 2 && historyFlow.Controls.Count == 0;
        }

        private static void StyleTab(Button button, bool selected)
        {
            button.BackColor = selected ? RedesignTheme.AccentSoft : RedesignTheme.Surface;
            button.ForeColor = selected ? RedesignTheme.AccentStrong : RedesignTheme.InkSecondary;
            button.FlatAppearance.BorderColor = selected ? Color.FromArgb(197, 220, 207) : RedesignTheme.Line;
            button.Font = new Font("Microsoft YaHei UI", 9f, selected ? FontStyle.Bold : FontStyle.Regular);
        }

        private void ServiceChanged(object sender, EventArgs e)
        {
            if (IsDisposed || !IsHandleCreated) return;
            if (InvokeRequired)
            {
                if (refreshQueued) return;
                refreshQueued = true;
                try
                {
                    BeginInvoke(new Action(delegate
                    {
                        refreshQueued = false;
                        RefreshAll(false);
                    }));
                }
                catch (Exception ex)
                {
                    if (!(ex is ObjectDisposedException || ex is InvalidOperationException)) throw;
                    refreshQueued = false;
                }
                return;
            }
            RefreshAll(false);
        }

        private void SetNotice(string text)
        {
            notice = text ?? string.Empty;
            noticeLabel.Text = notice;
        }

        private static string FormatWhen(long unixMs)
        {
            if (unixMs <= 0) return string.Empty;
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            return epoch.AddMilliseconds(unixMs).ToLocalTime().ToString("g", CultureInfo.CurrentCulture);
        }

        private void RefreshAll(bool force)
        {
            if (service == null)
            {
                lastSignature = "unavailable";
                inboxFlow.Controls.Clear();
                activeFlow.Controls.Clear();
                historyFlow.Controls.Clear();
                inboxEmpty.Text = Localization.T("File transfer is unavailable in this session.");
                inboxEmpty.Visible = selectedTab == 0;
                activeEmpty.Visible = selectedTab == 1;
                historyEmpty.Visible = selectedTab == 2;
                return;
            }

            var records = service.ClipRecords();
            var activities = service.Activities(80);
            var history = service.RecentTransfers(120);

            var signature = new System.Text.StringBuilder();
            for (var i = 0; i < records.Count; i++)
            {
                var r = records[i];
                signature.Append(r.ClipId).Append(':').Append(r.State).Append(':').Append(r.ErrorMessage).Append(':')
                    .Append((r.CachedPaths == null ? 0 : r.CachedPaths.Count)).Append('|');
            }
            signature.Append('#');
            for (var i = 0; i < activities.Count; i++)
            {
                var a = activities[i];
                signature.Append(a.TransferId).Append(':').Append(a.State).Append(':').Append(a.BytesTransferred).Append(':')
                    .Append(a.EntriesCompleted).Append(':').Append(a.ErrorMessage).Append('|');
            }
            signature.Append('#');
            for (var i = 0; i < history.Count; i++)
            {
                var h = history[i];
                signature.Append(h.Id).Append(':').Append(h.State).Append(':').Append(h.StartedUtc.Ticks).Append('|');
            }
            var sig = signature.ToString();
            if (!force && sig == lastSignature) return;
            lastSignature = sig;

            RebuildInbox(records);
            RebuildActive(activities);
            RebuildHistory(history);
            tabInbox.Text = records.Count > 0 ? Localization.T("Inbox ({0})", records.Count) : Localization.T("Inbox");
            SelectTab(selectedTab);
            ResizeRows(inboxFlow);
            ResizeRows(activeFlow);
            ResizeRows(historyFlow);
        }

        private static Label MakeChip(string englishText, Color back, Color fore)
        {
            return new Label
            {
                Text = Localization.T(englishText),
                AutoSize = true,
                BackColor = back,
                ForeColor = fore,
                Font = new Font("Microsoft YaHei UI", 8f, FontStyle.Bold),
                Padding = new Padding(7, 2, 7, 2),
                Margin = new Padding(0, 0, 0, 0)
            };
        }

        private static Label MakeBadge(string fileName)
        {
            var ext = Path.GetExtension(fileName ?? string.Empty);
            ext = string.IsNullOrEmpty(ext) ? "FILE" : ext.TrimStart('.').ToUpperInvariant();
            if (ext.Length > 4) ext = ext.Substring(0, 4);
            Color back = RedesignTheme.AccentSoft;
            Color fore = RedesignTheme.AccentStrong;
            if (ext == "PNG" || ext == "JPG" || ext == "JPE" || ext == "GIF" || ext == "WEBP" || ext == "BMP")
            {
                back = Color.FromArgb(234, 242, 251);
                fore = Color.FromArgb(60, 101, 150);
            }
            else if (ext == "MP4" || ext == "MOV" || ext == "MKV" || ext == "AVI")
            {
                back = Color.FromArgb(245, 238, 244);
                fore = Color.FromArgb(138, 86, 128);
            }
            else if (ext == "ZIP" || ext == "RAR" || ext == "7Z")
            {
                back = RedesignTheme.WarningSoft;
                fore = RedesignTheme.Warning;
            }
            return new Label
            {
                Text = ext,
                Dock = DockStyle.Fill,
                TextAlign = ContentAlignment.MiddleCenter,
                BackColor = back,
                ForeColor = fore,
                Font = new Font("Microsoft YaHei UI", 7.5f, FontStyle.Bold)
            };
        }

        private static string DisplayName(FileTransferClipRecord record)
        {
            var meta = record.Meta();
            if (meta != null && meta.Files != null && meta.Files.Count > 0 && !string.IsNullOrEmpty(meta.Files[0].RelativeName))
            {
                return meta.Files[0].RelativeName;
            }
            return record.ClipId;
        }

        private void RebuildInbox(List<FileTransferClipRecord> records)
        {
            inboxFlow.SuspendLayout();
            try
            {
                inboxFlow.Controls.Clear();
                for (var i = 0; i < records.Count; i++)
                {
                    inboxFlow.Controls.Add(BuildInboxRow(records[i]));
                }
            }
            finally
            {
                inboxFlow.ResumeLayout(true);
            }
        }

        private RoundedCard BuildInboxRow(FileTransferClipRecord record)
        {
            var state = FileTransferClipStates.For(record);
            var displayName = DisplayName(record);

            var card = new RoundedCard { Height = 122, Margin = new Padding(0, 0, 0, 10), Padding = new Padding(0) };
            var icon = new RoundedCard
            {
                Radius = 10,
                Size = new Size(42, 42),
                Location = new Point(16, 15),
                Padding = new Padding(0)
            };
            icon.Controls.Add(MakeBadge(displayName));
            card.Controls.Add(icon);

            var chipText = "Waiting for download";
            Color chipBack = RedesignTheme.WarningSoft;
            Color chipFore = RedesignTheme.Warning;
            if (state == FileTransferClipStates.Cached)
            {
                chipText = FileTransferClipStates.IsOnClipboard(record) ? "On the clipboard" : "Cached · ready to paste";
                chipBack = RedesignTheme.AccentSoft;
                chipFore = RedesignTheme.AccentStrong;
            }
            else if (state == FileTransferClipStates.Transferring)
            {
                chipText = "Downloading";
                chipBack = RedesignTheme.AccentSoft;
                chipFore = RedesignTheme.AccentStrong;
            }
            else if (state == FileTransferClipStates.Failed)
            {
                chipText = "Failed";
                chipBack = RedesignTheme.DangerSoft;
                chipFore = RedesignTheme.Danger;
            }
            else if (state == FileTransferClipStates.Expired || state == FileTransferClipStates.Cleaned)
            {
                chipText = state == FileTransferClipStates.Expired ? "Expired" : "Cleared from cache";
                chipBack = Color.FromArgb(237, 240, 237);
                chipFore = RedesignTheme.InkMuted;
            }
            else if (state == FileTransferClipStates.Transferring || state == FileTransferClipStates.WaitingTransfer)
            {
                chipText = FileTransferClipStates.Label(state);
                chipBack = RedesignTheme.WarningSoft;
                chipFore = RedesignTheme.Warning;
            }

            var chip = MakeChip(chipText, chipBack, chipFore);
            chip.Location = new Point(card.Width - 140, 14);
            chip.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            card.Controls.Add(chip);

            var title = new Label
            {
                Text = displayName,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(70, 13),
                Size = new Size(300, 22),
                Font = new Font("Microsoft YaHei UI", 10f, FontStyle.Bold),
                ForeColor = RedesignTheme.Ink
            };
            card.Controls.Add(title);

            var size = FileTransferClipStates.FormatSize(record.TotalBytes);
            var fileCount = record.TotalFiles == 1
                ? Localization.T("1 file")
                : Localization.T("{0} files", record.TotalFiles);
            var metaText = record.SourceDeviceName + "  ·  " + fileCount + "  ·  " + size;
            var when = FormatWhen(record.CreatedUnixMs);
            if (when.Length > 0) metaText += "  ·  " + when;
            var meta = new Label
            {
                Text = metaText,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(70, 36),
                Size = new Size(300, 19),
                ForeColor = RedesignTheme.InkSecondary
            };
            card.Controls.Add(meta);

            var noteText = NoteFor(state, record);
            var note = new Label
            {
                Text = noteText,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(70, 57),
                Size = new Size(300, 19),
                ForeColor = RedesignTheme.InkMuted
            };
            card.Controls.Add(note);

            var actions = new FlowLayoutPanel
            {
                Location = new Point(64, 82),
                Size = new Size(320, 34),
                FlowDirection = FlowDirection.LeftToRight,
                WrapContents = false,
                BackColor = Color.Transparent,
                Anchor = AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Bottom
            };

            if (busy && (state == FileTransferClipStates.WaitingDownload || state == FileTransferClipStates.Transferring))
            {
                actions.Controls.Add(new Label
                {
                    AutoSize = true,
                    Text = Localization.T("Working..."),
                    ForeColor = RedesignTheme.InkMuted,
                    Margin = new Padding(0, 7, 0, 0)
                });
            }
            else if (FileTransferClipStates.CanCopy(state))
            {
                var copy = RedesignTheme.PrimaryButton("Copy to clipboard");
                copy.Click += delegate { CopyClip(record); };
                actions.Controls.Add(copy);
                var open = RedesignTheme.SecondaryButton("Show in folder");
                open.Click += delegate { RevealClip(record); };
                actions.Controls.Add(open);
                var save = RedesignTheme.SecondaryButton("Save a copy...");
                save.Click += delegate { SaveClipCopy(record); };
                actions.Controls.Add(save);
                var remove = RedesignTheme.GhostDangerButton("Remove");
                remove.Click += delegate { RemoveClip(record); };
                actions.Controls.Add(remove);
            }
            else if (FileTransferClipStates.CanDownload(state) || FileTransferClipStates.CanRetry(state))
            {
                var download = RedesignTheme.PrimaryButton(FileTransferClipStates.CanRetry(state) ? "Retry" : "Download");
                download.Click += delegate { DownloadClip(record); };
                actions.Controls.Add(download);
                var remove = RedesignTheme.GhostDangerButton("Remove");
                remove.Enabled = FileTransferClipStates.CanRemove(state);
                remove.Click += delegate { RemoveClip(record); };
                actions.Controls.Add(remove);
            }
            else if (FileTransferClipStates.CanRemove(state))
            {
                var remove = RedesignTheme.GhostDangerButton("Remove record");
                remove.Click += delegate { RemoveClip(record); };
                actions.Controls.Add(remove);
            }
            card.Controls.Add(actions);

            card.Resize += delegate
            {
                var width = Math.Max(240, card.ClientSize.Width);
                chip.Location = new Point(Math.Max(270, width - chip.Width - 16), 14);
                title.Size = new Size(Math.Max(120, width - 70 - chip.Width - 34), 22);
                meta.Size = new Size(Math.Max(120, width - 70 - 20), 19);
                note.Size = new Size(Math.Max(120, width - 70 - 20), 19);
                actions.Width = Math.Max(200, width - 64 - 10);
            };
            return card;
        }

        private static string NoteFor(string state, FileTransferClipRecord record)
        {
            if (!string.IsNullOrEmpty(record.ErrorMessage)) return Localization.T(record.ErrorMessage);
            switch (state)
            {
                case FileTransferClipStates.Cached:
                    return Localization.T("Checked and kept in the Paxclip cache. Paste it after copying to the clipboard.");
                case FileTransferClipStates.WaitingDownload:
                    return Localization.T("Only the file details were synced. Choose Download to fetch the bytes.");
                case FileTransferClipStates.Transferring:
                    return Localization.T("Pulling and checking the files from the other device...");
                case FileTransferClipStates.Failed:
                    return Localization.T("The download did not finish. You can retry now.");
                case FileTransferClipStates.Expired:
                    return Localization.T("The other device is no longer offering this file. Copy it there again to resend.");
                case FileTransferClipStates.Cleaned:
                    return Localization.T("The cached files were cleared; only the record remains.");
                default:
                    return FileTransferClipStates.Describe(state, record.TotalFiles, record.TotalBytes);
            }
        }

        private void RebuildActive(List<FileTransferActivity> activities)
        {
            activeFlow.SuspendLayout();
            try
            {
                activeFlow.Controls.Clear();
                var count = 0;
                for (var i = 0; i < activities.Count; i++)
                {
                    var a = activities[i];
                    if (a.IsFinished) continue;
                    var state = (a.State ?? string.Empty).ToUpperInvariant();
                    if (state == FileTransferStates.WaitingDownload) continue;
                    activeFlow.Controls.Add(BuildActiveRow(a));
                    count++;
                }
            }
            finally
            {
                activeFlow.ResumeLayout(true);
            }
        }

        private RoundedCard BuildActiveRow(FileTransferActivity activity)
        {
            var card = new RoundedCard { Height = 108, Margin = new Padding(0, 0, 0, 10), Padding = new Padding(0) };
            var isSend = string.Equals(activity.Direction, FileTransferTaskRecord.DirectionSend, StringComparison.OrdinalIgnoreCase);
            var titleText = !string.IsNullOrEmpty(activity.Summary) && activity.Summary.Length <= 80
                ? activity.Summary
                : (string.IsNullOrEmpty(activity.CurrentEntry) ? Localization.T("Transfer") : activity.CurrentEntry);
            var title = new Label
            {
                Text = titleText,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(16, 13),
                Size = new Size(400, 22),
                Font = new Font("Microsoft YaHei UI", 10f, FontStyle.Bold),
                ForeColor = RedesignTheme.Ink
            };
            card.Controls.Add(title);

            var chip = MakeChip(string.IsNullOrEmpty(activity.StateLabel) ? "Transferring" : activity.StateLabel,
                RedesignTheme.AccentSoft, RedesignTheme.AccentStrong);
            chip.Location = new Point(card.Width - 140, 13);
            chip.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            card.Controls.Add(chip);

            var peer = string.IsNullOrEmpty(activity.PeerName) ? Localization.T("the other device") : activity.PeerName;
            var metaText = (isSend ? Localization.T("Sending to {0}", peer) : Localization.T("Receiving from {0}", peer));
            if (activity.TotalEntries > 1)
            {
                metaText += "  ·  " + Localization.T("{0} of {1} files", activity.EntriesCompleted + 1, activity.TotalEntries);
            }
            var meta = new Label
            {
                Text = metaText,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(16, 38),
                Size = new Size(420, 19),
                ForeColor = RedesignTheme.InkSecondary
            };
            card.Controls.Add(meta);

            double fraction = 0;
            if (activity.TotalBytes > 0) fraction = (double)activity.BytesTransferred / activity.TotalBytes;
            else if (activity.TotalEntries > 0) fraction = (double)activity.EntriesCompleted / activity.TotalEntries;
            if (fraction < 0) fraction = 0;
            if (fraction > 1) fraction = 1;

            var track = new Panel { Height = 6, Location = new Point(16, 66), Width = 400, BackColor = Color.FromArgb(230, 234, 231), Anchor = AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Top };
            var bar = new Panel { Height = 6, Location = new Point(0, 0), Width = 4, BackColor = RedesignTheme.Accent };
            track.Controls.Add(bar);
            track.Resize += delegate
            {
                var w = (int)Math.Round(track.ClientSize.Width * fraction);
                bar.Width = Math.Max(2, w);
            };
            card.Controls.Add(track);

            var pct = (int)Math.Round(fraction * 100);
            var progressText = Localization.T("{0}%", pct);
            if (activity.TotalBytes > 0)
            {
                progressText += "  ·  " + FileTransferClipStates.FormatSize(activity.BytesTransferred) + " / " + FileTransferClipStates.FormatSize(activity.TotalBytes);
            }
            if (activity.BytesPerSecond > 0)
            {
                progressText += "  ·  " + FileTransferClipStates.FormatSize(activity.BytesPerSecond) + "/s";
            }
            var progress = new Label
            {
                Text = progressText,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(16, 78),
                Size = new Size(420, 19),
                ForeColor = RedesignTheme.InkMuted
            };
            card.Controls.Add(progress);

            card.Resize += delegate
            {
                var width = Math.Max(240, card.ClientSize.Width);
                chip.Location = new Point(Math.Max(280, width - chip.Width - 16), 13);
                title.Size = new Size(Math.Max(120, width - 16 - chip.Width - 34), 22);
                meta.Size = new Size(Math.Max(120, width - 32), 19);
                progress.Size = new Size(Math.Max(120, width - 32), 19);
                track.Width = Math.Max(120, width - 32);
            };
            return card;
        }

        private void RebuildHistory(List<FileTransferHistoryEntry> history)
        {
            historyFlow.SuspendLayout();
            try
            {
                historyFlow.Controls.Clear();
                for (var i = 0; i < history.Count; i++)
                {
                    historyFlow.Controls.Add(BuildHistoryRow(history[i]));
                }
            }
            finally
            {
                historyFlow.ResumeLayout(true);
            }
        }

        private RoundedCard BuildHistoryRow(FileTransferHistoryEntry entry)
        {
            var card = new RoundedCard { Height = 66, Margin = new Padding(0, 0, 0, 10), Padding = new Padding(0) };
            var isSend = string.Equals(entry.Direction, FileTransferTaskRecord.DirectionSend, StringComparison.OrdinalIgnoreCase);
            var direction = isSend ? Localization.T("Sent") : Localization.T("Received");
            var peer = string.IsNullOrEmpty(entry.PeerName) ? Localization.T("the other device") : entry.PeerName;
            var summary = string.IsNullOrEmpty(entry.Summary) ? Localization.T("Transfer") : entry.Summary;

            var top = new Label
            {
                Text = direction + "  ·  " + summary,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(16, 11),
                Size = new Size(460, 21),
                Font = new Font("Microsoft YaHei UI", 9.5f, FontStyle.Bold),
                ForeColor = RedesignTheme.Ink
            };
            card.Controls.Add(top);

            var details = peer + "  ·  " + FileTransferClipStates.FormatSize(entry.TotalBytes);
            if (entry.StartedUtc != default(DateTime)) details += "  ·  " + entry.StartedUtc.ToLocalTime().ToString("g", CultureInfo.CurrentCulture);
            var bottom = new Label
            {
                Text = details,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(16, 35),
                Size = new Size(460, 19),
                ForeColor = RedesignTheme.InkSecondary
            };
            card.Controls.Add(bottom);

            var succeeded = entry.Succeeded;
            var chip = MakeChip(string.IsNullOrEmpty(entry.StateLabel) ? (succeeded ? "Completed" : "Finished") : entry.StateLabel,
                succeeded ? RedesignTheme.AccentSoft : Color.FromArgb(237, 240, 237),
                succeeded ? RedesignTheme.AccentStrong : RedesignTheme.InkMuted);
            chip.Location = new Point(card.Width - 130, 13);
            chip.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            card.Controls.Add(chip);

            card.Resize += delegate
            {
                var width = Math.Max(240, card.ClientSize.Width);
                chip.Location = new Point(Math.Max(280, width - chip.Width - 16), 13);
                top.Size = new Size(Math.Max(120, width - 16 - chip.Width - 34), 21);
                bottom.Size = new Size(Math.Max(120, width - 32), 19);
            };
            return card;
        }

        private void DownloadClip(FileTransferClipRecord record)
        {
            if (service == null || record == null || busy) return;
            busy = true;
            var clipId = record.ClipId;
            SetNotice(Localization.T("Downloading {0}...", DisplayName(record)));
            RefreshAll(true);
            var thread = new Thread(delegate()
            {
                var result = service.PullClip(clipId, false);
                var message = result == null
                    ? string.Empty
                    : result.Succeeded
                        ? Localization.T("The files are downloaded and ready to copy or open.")
                        : Localization.T(result.Message);
                try
                {
                    if (IsDisposed || !IsHandleCreated) return;
                    BeginInvoke(new Action(delegate
                    {
                        busy = false;
                        if (!string.IsNullOrEmpty(message)) SetNotice(message);
                        RefreshAll(true);
                    }));
                }
                catch (Exception ex)
                {
                    if (!(ex is ObjectDisposedException || ex is InvalidOperationException)) throw;
                }
            });
            thread.IsBackground = true;
            thread.Start();
        }

        private void CopyClip(FileTransferClipRecord record)
        {
            if (service == null || record == null) return;
            var copied = service.PublishCachedClip(record.ClipId);
            SetNotice(copied
                ? Localization.T("The files are on the clipboard. Paste them in Explorer.")
                : Localization.T("Paxclip could not put these files on the clipboard. Try again in a moment."));
            RefreshAll(true);
        }

        private static string FirstExistingPath(FileTransferClipRecord record)
        {
            foreach (var path in record.CachedPaths ?? new List<string>())
            {
                if (File.Exists(path) || Directory.Exists(path)) return path;
            }
            return null;
        }

        private void RevealClip(FileTransferClipRecord record)
        {
            if (record == null) return;
            var path = FirstExistingPath(record);
            if (path == null)
            {
                SetNotice(Localization.T("The cached file is no longer on disk."));
                return;
            }
            try
            {
                Process.Start(new ProcessStartInfo("explorer.exe", "/select,\"" + path + "\"") { UseShellExecute = true });
            }
            catch (Exception ex)
            {
                if (!(ex is System.ComponentModel.Win32Exception || ex is InvalidOperationException || ex is FileNotFoundException)) throw;
                SetNotice(Localization.T("Windows could not open that file: {0}", ex.Message));
            }
        }

        private void SaveClipCopy(FileTransferClipRecord record)
        {
            if (record == null) return;
            var path = FirstExistingPath(record);
            if (path == null)
            {
                SetNotice(Localization.T("The cached file is no longer on disk."));
                return;
            }
            if (File.Exists(path))
            {
                using (var dialog = new SaveFileDialog())
                {
                    dialog.Title = Localization.T("Save a copy of the received file");
                    dialog.FileName = Path.GetFileName(path);
                    if (dialog.ShowDialog(FindForm()) != DialogResult.OK) return;
                    try
                    {
                        File.Copy(path, dialog.FileName, true);
                        SetNotice(Localization.T("Saved a copy to {0}.", dialog.FileName));
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                        SetNotice(Localization.T("Paxclip could not save the copy: {0}", ex.Message));
                    }
                }
                return;
            }
            using (var dialog = new FolderBrowserDialog())
            {
                dialog.Description = Localization.T("Choose where to save a copy of these files");
                if (dialog.ShowDialog(FindForm()) != DialogResult.OK) return;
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
                SetNotice(Localization.T("Saved {0} file(s) to {1}.", saved, dialog.SelectedPath));
            }
        }

        private void RemoveClip(FileTransferClipRecord record)
        {
            if (record == null || service == null) return;
            var answer = MessageBox.Show(FindForm() ?? (IWin32Window)this,
                Localization.T("Delete the cached files for this clip? The other device is not affected."),
                Localization.T("Paxclip Cross-device Files"), MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            service.RemoveCachedClip(record.ClipId);
            SetNotice(Localization.T("Removed from the inbox."));
            RefreshAll(true);
        }

        private void ClearHistory()
        {
            if (service == null) return;
            var answer = MessageBox.Show(FindForm() ?? (IWin32Window)this,
                Localization.T("Clear all transfer history? Files already in the inbox are not affected."),
                Localization.T("Paxclip Transfer History"), MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            service.ClearHistory();
            SetNotice(Localization.T("Transfer history cleared."));
            RefreshAll(true);
        }
    }
}