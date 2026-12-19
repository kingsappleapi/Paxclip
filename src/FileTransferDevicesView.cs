using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// First-level Devices page. Paired devices are shown as cards directly in the main window:
    /// send files, mark the preferred device, remove trust, or drop files onto a card to send.
    /// </summary>
    internal sealed class FileTransferDevicesView : UserControl
    {
        private readonly FileTransferService service;
        private readonly FlowLayoutPanel cards;
        private readonly RoundedCard emptyPanel;
        private readonly Label countLabel;
        private readonly Label statusLabel;
        private readonly Button addButton;
        private readonly Panel listPanel;
        private string lastSignature = "\0";
        private bool refreshQueued;

        public FileTransferDevicesView(FileTransferService service)
        {
            this.service = service;
            BackColor = RedesignTheme.Background;
            Dock = DockStyle.Fill;
            Padding = new Padding(28, 20, 28, 18);
            Font = new Font("Microsoft YaHei UI", 9f, FontStyle.Regular);

            var header = new Panel { Dock = DockStyle.Top, Height = 68, BackColor = RedesignTheme.Background };
            var title = RedesignTheme.TitleLabel("Devices", 16.5f, true);
            title.Location = new Point(0, 0);
            var subtitle = RedesignTheme.BodyLabel("Paired devices on the same Wi‑Fi. Copy files to sync them, or send a file straight to a device.");
            subtitle.Location = new Point(0, 32);
            header.Controls.Add(title);
            header.Controls.Add(subtitle);

            addButton = RedesignTheme.PrimaryButton("+  Add device");
            addButton.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            addButton.Click += delegate { AddDevice(); };
            header.Controls.Add(addButton);
            header.Resize += delegate
            {
                addButton.Location = new Point(Math.Max(0, header.ClientSize.Width - addButton.Width), 6);
            };

            listPanel = new Panel { Dock = DockStyle.Fill, BackColor = RedesignTheme.Background };
            countLabel = new Label
            {
                Dock = DockStyle.Top,
                Height = 26,
                Text = Localization.T("Paired devices"),
                ForeColor = RedesignTheme.InkSecondary,
                Font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold),
                TextAlign = ContentAlignment.MiddleLeft
            };
            cards = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                AutoScroll = true,
                WrapContents = true,
                FlowDirection = FlowDirection.LeftToRight,
                BackColor = RedesignTheme.Background,
                Padding = new Padding(0, 2, 0, 0),
                AccessibleName = Localization.T("Paired devices")
            };
            listPanel.Controls.Add(cards);
            listPanel.Controls.Add(countLabel);

            emptyPanel = new RoundedCard { Dock = DockStyle.Fill, Visible = false, BackColor = RedesignTheme.Surface };
            var emptyTitle = RedesignTheme.TitleLabel("No devices are paired yet", 12f, true);
            var emptyText = RedesignTheme.BodyLabel("Open Paxclip on the other device while both are on the same Wi‑Fi, then choose Add device.");
            emptyText.MaximumSize = new Size(460, 0);
            var emptyAdd = RedesignTheme.PrimaryButton("+  Add device");
            emptyAdd.Click += delegate { AddDevice(); };
            emptyPanel.Controls.Add(emptyTitle);
            emptyPanel.Controls.Add(emptyText);
            emptyPanel.Controls.Add(emptyAdd);
            emptyPanel.Resize += delegate
            {
                var y = Math.Max(12, (emptyPanel.ClientSize.Height - 110) / 2);
                var center = emptyPanel.ClientSize.Width / 2;
                emptyTitle.Location = new Point(Math.Max(0, center - emptyTitle.Width / 2), y);
                emptyText.Location = new Point(Math.Max(0, center - emptyText.Width / 2), y + 28);
                emptyAdd.Location = new Point(Math.Max(0, center - emptyAdd.Width / 2), y + 76);
            };
            listPanel.Controls.Add(emptyPanel);
            emptyPanel.BringToFront();

            var footer = new Panel { Dock = DockStyle.Bottom, Height = 46, BackColor = RedesignTheme.Background };
            var hint = new Label
            {
                Dock = DockStyle.Bottom,
                Height = 22,
                AutoEllipsis = true,
                TextAlign = ContentAlignment.MiddleLeft,
                ForeColor = RedesignTheme.InkMuted,
                Text = Localization.T("Drag files onto a device card to send them directly; the other device must press Save first."),
                AccessibleName = Localization.T("Drag files onto a device card to send them directly; the other device must press Save first.")
            };
            statusLabel = new Label
            {
                Dock = DockStyle.Bottom,
                Height = 22,
                AutoEllipsis = true,
                TextAlign = ContentAlignment.MiddleLeft,
                ForeColor = RedesignTheme.AccentStrong
            };
            footer.Controls.Add(statusLabel);
            footer.Controls.Add(hint);

            Controls.Add(listPanel);
            Controls.Add(footer);
            Controls.Add(header);

            ContextHelp.Prepare(this, true);
            if (service != null)
            {
                service.Changed += ServiceChanged;
            }
            RefreshDevices();
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing && service != null)
            {
                service.Changed -= ServiceChanged;
            }
            base.Dispose(disposing);
        }

        protected override void OnVisibleChanged(EventArgs e)
        {
            base.OnVisibleChanged(e);
            if (Visible) RefreshDevices();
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
                        RefreshDevices();
                    }));
                }
                catch (Exception ex)
                {
                    if (!(ex is ObjectDisposedException || ex is InvalidOperationException)) throw;
                    refreshQueued = false;
                }
                return;
            }
            RefreshDevices();
        }

        private bool IsDiscovered(string deviceId)
        {
            if (service == null) return false;
            var peers = service.DiscoveredPeers();
            for (var i = 0; i < peers.Count; i++)
            {
                if (string.Equals(peers[i].DeviceId, deviceId, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        private static bool IsOnline(FileTransferPairedDevice device, bool discovered)
        {
            if (discovered) return true;
            if (device.LastSeenUtc == default(DateTime)) return false;
            return (DateTime.UtcNow - device.LastSeenUtc) < TimeSpan.FromMinutes(2);
        }

        private void RefreshDevices()
        {
            if (service == null)
            {
                cards.Controls.Clear();
                countLabel.Text = Localization.T("File transfer is unavailable in this session.");
                emptyPanel.Visible = false;
                cards.Visible = true;
                return;
            }

            var devices = service.Devices();
            var signature = new System.Text.StringBuilder();
            for (var i = 0; i < devices.Count; i++)
            {
                var d = devices[i];
                signature.Append(d.DeviceId).Append('|').Append(d.Name).Append('|').Append(d.Preferred ? '1' : '0')
                    .Append('|').Append(IsOnline(d, IsDiscovered(d.DeviceId)) ? '1' : '0').Append(';');
            }
            if (signature.ToString() == lastSignature) return;
            lastSignature = signature.ToString();

            cards.SuspendLayout();
            try
            {
                cards.Controls.Clear();
                for (var i = 0; i < devices.Count; i++)
                {
                    cards.Controls.Add(BuildCard(devices[i]));
                }
            }
            finally
            {
                cards.ResumeLayout(true);
            }
            countLabel.Text = Localization.T("Paired devices · {0}", devices.Count);
            cards.Visible = devices.Count > 0;
            emptyPanel.Visible = devices.Count == 0 && addButton.Enabled;
        }

        private RoundedCard BuildCard(FileTransferPairedDevice device)
        {
            var card = new RoundedCard
            {
                Width = 318,
                Height = 150,
                Margin = new Padding(0, 0, 14, 14),
                Padding = new Padding(16),
                AllowDrop = true,
                Tag = device.DeviceId
            };
            var online = IsOnline(device, IsDiscovered(device.DeviceId));

            var avatar = new RoundedCard
            {
                Radius = 11,
                Width = 42,
                Height = 42,
                Location = new Point(16, 16),
                FillColor = RedesignTheme.SurfaceMuted,
                OutlineColor = RedesignTheme.Line,
                BackColor = RedesignTheme.SurfaceMuted
            };
            var initial = string.IsNullOrWhiteSpace(device.Name) ? "?" : device.Name.Trim().Substring(0, 1).ToUpperInvariant();
            avatar.Controls.Add(new Label
            {
                Dock = DockStyle.Fill,
                Text = initial,
                TextAlign = ContentAlignment.MiddleCenter,
                ForeColor = RedesignTheme.AccentStrong,
                Font = new Font("Microsoft YaHei UI", 12f, FontStyle.Bold),
                BackColor = Color.Transparent
            });
            card.Controls.Add(avatar);

            var name = new Label
            {
                Text = string.IsNullOrWhiteSpace(device.Name) ? Localization.T("Paired device") : device.Name,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(70, 16),
                Size = new Size(160, 22),
                Font = new Font("Microsoft YaHei UI", 10.5f, FontStyle.Bold),
                ForeColor = RedesignTheme.Ink
            };
            card.Controls.Add(name);

            if (device.Preferred)
            {
                var badge = new Label
                {
                    Text = Localization.T("Preferred"),
                    AutoSize = true,
                    BackColor = RedesignTheme.AccentSoft,
                    ForeColor = RedesignTheme.AccentStrong,
                    Font = new Font("Microsoft YaHei UI", 8f, FontStyle.Bold),
                    Padding = new Padding(6, 2, 6, 2),
                    Location = new Point(card.Width - 82, 18),
                    Anchor = AnchorStyles.Top | AnchorStyles.Right
                };
                name.Size = new Size(120, 22);
                card.Controls.Add(badge);
            }

            var dot = new Label
            {
                Text = "●",
                AutoSize = true,
                ForeColor = online ? RedesignTheme.Online : RedesignTheme.Offline,
                Location = new Point(69, 44),
                Font = new Font("Microsoft YaHei UI", 8f)
            };
            card.Controls.Add(dot);
            var statusText = online
                ? Localization.T("Online")
                : (device.LastSeenUtc == default(DateTime)
                    ? Localization.T("Not seen on this network yet")
                    : Localization.T("Offline · last seen {0}", device.LastSeenUtc.ToLocalTime().ToString("g", CultureInfo.CurrentCulture)));
            var status = new Label
            {
                Text = statusText,
                AutoSize = false,
                AutoEllipsis = true,
                Location = new Point(84, 42),
                Size = new Size(214, 20),
                ForeColor = RedesignTheme.InkSecondary
            };
            card.Controls.Add(status);

            var actions = new FlowLayoutPanel
            {
                Location = new Point(12, 100),
                Size = new Size(card.Width - 24, 38),
                FlowDirection = FlowDirection.LeftToRight,
                WrapContents = false,
                BackColor = Color.Transparent,
                Anchor = AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Bottom
            };
            var send = RedesignTheme.PrimaryButton("Send files...");
            send.Click += delegate { SendFiles(device); };
            actions.Controls.Add(send);
            if (device.Preferred)
            {
                var current = RedesignTheme.SecondaryButton("Current preferred");
                current.Enabled = false;
                actions.Controls.Add(current);
            }
            else
            {
                var prefer = RedesignTheme.SecondaryButton("Set as preferred");
                prefer.Click += delegate
                {
                    if (service == null) return;
                    service.SetPreferred(device.DeviceId);
                    statusLabel.Text = Localization.T("Copies will go to {0} from now on.", device.Name);
                    RefreshDevices();
                };
                actions.Controls.Add(prefer);
            }
            var remove = RedesignTheme.GhostDangerButton("Remove");
            remove.Anchor = AnchorStyles.Right;
            remove.Click += delegate { RemoveDevice(device); };
            actions.Controls.Add(remove);
            card.Controls.Add(actions);
            card.Resize += delegate
            {
                actions.Width = Math.Max(120, card.ClientSize.Width - 24);
            };

            card.DragEnter += delegate(object s, DragEventArgs e)
            {
                e.Effect = e.Data != null && e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            };
            card.DragOver += delegate(object s, DragEventArgs e)
            {
                e.Effect = e.Data != null && e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            };
            card.DragDrop += delegate(object s, DragEventArgs e)
            {
                var paths = e.Data == null ? null : e.Data.GetData(DataFormats.FileDrop) as string[];
                if (paths == null || paths.Length == 0) return;
                SendPaths(device, paths);
            };
            return card;
        }

        private void SendFiles(FileTransferPairedDevice device)
        {
            var paths = FileTransferSendPrompt.PickFiles(FindForm() ?? (IWin32Window)this);
            if (paths == null || paths.Length == 0) return;
            SendPaths(device, paths);
        }

        private void SendPaths(FileTransferPairedDevice device, IList<string> paths)
        {
            if (service == null) return;
            var activity = FileTransferSendPrompt.Send(FindForm() ?? (IWin32Window)this, service, paths, device.DeviceId);
            if (activity == null) return;
            statusLabel.Text = FileTransferSendPrompt.QueuedMessage(activity);
            RefreshDevices();
        }

        private void RemoveDevice(FileTransferPairedDevice device)
        {
            if (service == null) return;
            var answer = MessageBox.Show(FindForm() ?? (IWin32Window)this,
                Localization.T("Remove trust from \"{0}\"?\r\n\r\nThat device will not be able to send files here until it is paired again.", device.Name),
                Localization.T("Paxclip Paired Devices"), MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            service.RemoveDevice(device.DeviceId);
            statusLabel.Text = Localization.T("{0} is no longer paired.", device.Name);
            RefreshDevices();
        }

        private void AddDevice()
        {
            if (service == null) return;
            if (!service.EnsureRunningForPairing())
            {
                statusLabel.Text = Localization.T(service.LastError);
                return;
            }
            using (var dialog = new FileTransferPairForm(service))
            {
                dialog.ShowDialog(FindForm());
            }
            try
            {
                service.ApplySettings();
            }
            catch (Exception ex)
            {
                Program.WriteRuntimeLog("Paxclip could not reconcile file-transfer settings after pairing.", ex);
            }
            RefreshDevices();
        }
    }
}