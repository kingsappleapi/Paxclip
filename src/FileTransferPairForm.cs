using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Threading;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// Pairing dialog. Other Paxclip devices on this network appear in the list by themselves; the
    /// user picks one and sends a request, and the other device asks its user to approve it. No code
    /// is typed on either side. An address can still be entered by hand when discovery is blocked.
    /// </summary>
    internal sealed class FileTransferPairForm : Form
    {
        private static readonly string EmptyHint =
            Localization.T("No Paxclip devices found yet. Make sure Paxclip is running on the other device, both devices are ") +
            Localization.T("on the same network, and Windows Firewall allows Paxclip on private networks. On the other device, ") +
            Localization.T("open File transfer settings and choose Pair a device so it can be found, or enter its address below.");

        private readonly FileTransferService service;
        private readonly ListView peers;
        private readonly Button sendButton;
        private readonly Button refreshButton;
        private readonly Label statusLabel;
        private readonly TextBox addressBox;
        private readonly NumericUpDown portBox;
        private readonly Button manualButton;
        private readonly Label localLabel;
        private readonly System.Windows.Forms.Timer refreshTimer;
        private bool busy;
        private volatile bool closed;
        private string lastHint = string.Empty;

        public FileTransferPairForm(FileTransferService service)
        {
            this.service = service;
            Text = "Paxclip Pair a Device";
            StartPosition = FormStartPosition.CenterParent;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            Width = 700;
            Height = 580;
            MinimizeBox = false;
            MaximizeBox = false;
            ShowInTaskbar = false;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            KeyPreview = true;

            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(12) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            layout.Controls.Add(new Label
            {
                AutoSize = true,
                MaximumSize = new Size(660, 0),
                Text = "Paxclip finds the other Paxclip devices on this network by itself. Choose a device and send a pairing request; the other device only has to approve it.",
                Margin = new Padding(0, 0, 0, 10)
            }, 0, 0);

            layout.Controls.Add(new Label
            {
                AutoSize = true,
                Text = "Devices on this &network:",
                UseMnemonic = true,
                Margin = new Padding(0, 0, 0, 4)
            }, 0, 1);

            peers = new ListView
            {
                Dock = DockStyle.Fill,
                View = View.Details,
                FullRowSelect = true,
                MultiSelect = false,
                HideSelection = false,
                AccessibleName = "Devices found on this network",
                Margin = new Padding(0, 0, 0, 8)
            };
            peers.Columns.Add(Localization.T("Device"), 240);
            peers.Columns.Add(Localization.T("Address"), 180);
            peers.Columns.Add(Localization.T("Status"), 110);
            peers.SelectedIndexChanged += delegate { UpdateButtons(); };
            peers.DoubleClick += delegate { SendRequest(); };
            layout.Controls.Add(peers, 0, 2);

            sendButton = new Button { Text = "&Send pairing request", AutoSize = true };
            sendButton.AccessibleName = "Send a pairing request to the selected device";
            sendButton.AccessibleDescription = "Ask the selected device to pair. Its user sees a prompt and must approve it.";
            sendButton.Click += delegate { SendRequest(); };
            refreshButton = new Button { Text = "&Refresh", AutoSize = true };
            refreshButton.AccessibleName = "Look for devices again";
            refreshButton.Click += delegate { RefreshPeers(); };
            var actions = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0, 0, 0, 8) };
            actions.Controls.Add(sendButton);
            actions.Controls.Add(refreshButton);
            layout.Controls.Add(actions, 0, 3);

            statusLabel = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(660, 0),
                AccessibleName = "Pairing status",
                Margin = new Padding(0, 0, 0, 10)
            };
            layout.Controls.Add(statusLabel, 0, 4);

            layout.Controls.Add(new Label
            {
                AutoSize = true,
                Text = "Or enter the other device's &address:",
                UseMnemonic = true,
                Margin = new Padding(0, 0, 0, 4)
            }, 0, 5);

            addressBox = new TextBox { Width = 190, AccessibleName = "Address of the other device" };
            portBox = new NumericUpDown
            {
                Width = 90,
                Minimum = 1,
                Maximum = 65535,
                Value = 1,
                AccessibleName = "Port of the other device"
            };
            manualButton = new Button { Text = "Send re&quest", AutoSize = true };
            manualButton.AccessibleName = "Send a pairing request to this address";
            manualButton.Click += delegate { SendManualRequest(); };
            var manualRow = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0, 0, 0, 6) };
            manualRow.Controls.Add(addressBox);
            manualRow.Controls.Add(portBox);
            manualRow.Controls.Add(manualButton);
            layout.Controls.Add(manualRow, 0, 6);

            localLabel = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(660, 0),
                ForeColor = SystemColors.GrayText,
                Margin = new Padding(0, 0, 0, 8)
            };
            layout.Controls.Add(localLabel, 0, 7);
            UpdateLocalEndpointLabel();

            var close = new Button { Text = "&Close", AutoSize = true, DialogResult = DialogResult.Cancel };
            var buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Bottom, FlowDirection = FlowDirection.RightToLeft };
            buttons.Controls.Add(close);
            layout.Controls.Add(buttons, 0, 8);

            CancelButton = close;
            Controls.Add(layout);
            ContextHelp.Prepare(this, true);

            RefreshPeers();
            Shown += delegate { peers.Focus(); };
            refreshTimer = new System.Windows.Forms.Timer { Interval = 2000 };
            refreshTimer.Tick += delegate { if (!busy) RefreshPeers(); };
            refreshTimer.Start();
            FormClosed += delegate
            {
                closed = true;
                refreshTimer.Stop();
                refreshTimer.Dispose();
            };
        }

        private FileTransferDiscoveredPeer SelectedPeer()
        {
            if (peers.SelectedItems.Count != 1) return null;
            return peers.SelectedItems[0].Tag as FileTransferDiscoveredPeer;
        }

        private void UpdateLocalEndpointLabel()
        {
            if (localLabel == null) return;
            var off = service != null && !service.Enabled;
            if (service == null || service.ListenPort <= 0)
            {
                localLabel.Text = Localization.T("This device is not listening yet.");
            }
            else
            {
                var port = service.ListenPort.ToString(CultureInfo.InvariantCulture);
                var address = LocalAddress();
                localLabel.Text = address.Length == 0
                    ? Localization.T("This device is listening on port {0}.", port)
                    : Localization.T("This device is listening on {0}:{1}.", address, port);
            }
            if (off)
            {
                localLabel.Text = localLabel.Text + " " + Localization.T(
                    "Cross-device file clipboard is off, so nothing is sent or received yet. Turn it on in File transfer settings before copying files.");
            }
        }

        private string LocalAddress()
        {
            try
            {
                foreach (var address in System.Net.Dns.GetHostAddresses(System.Net.Dns.GetHostName()))
                {
                    if (address.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork) continue;
                    if (System.Net.IPAddress.IsLoopback(address)) continue;
                    return address.ToString();
                }
            }
            catch
            {
            }
            return string.Empty;
        }

        private void RefreshPeers()
        {
            if (service == null) return;
            var selectedId = string.Empty;
            var selected = SelectedPeer();
            if (selected != null) selectedId = selected.DeviceId;

            var paired = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var device in service.Devices())
            {
                paired.Add(device.DeviceId);
            }

            var found = service.DiscoveredPeers();
            found.Sort(delegate(FileTransferDiscoveredPeer left, FileTransferDiscoveredPeer right)
            {
                return string.Compare(left.Name, right.Name, StringComparison.CurrentCultureIgnoreCase);
            });

            peers.BeginUpdate();
            try
            {
                peers.Items.Clear();
                foreach (var peer in found)
                {
                    var item = new ListViewItem(peer.Name);
                    item.SubItems.Add(peer.Address + ":" + peer.Port.ToString(CultureInfo.InvariantCulture));
                    item.SubItems.Add(paired.Contains(peer.DeviceId) ? Localization.T("Paired") : Localization.T("Not paired"));
                    item.Tag = peer;
                    peers.Items.Add(item);
                    if (selectedId.Length > 0 &&
                        string.Equals(peer.DeviceId, selectedId, StringComparison.OrdinalIgnoreCase))
                    {
                        item.Selected = true;
                        item.Focused = true;
                    }
                }
                if (peers.SelectedItems.Count == 0 && peers.Items.Count > 0)
                {
                    peers.Items[0].Selected = true;
                    peers.Items[0].Focused = true;
                }
            }
            finally
            {
                peers.EndUpdate();
            }

            if (!busy && peers.Items.Count == 0 &&
                (statusLabel.Text.Length == 0 || string.Equals(statusLabel.Text, lastHint, StringComparison.Ordinal)))
            {
                lastHint = Localization.T(EmptyHint);
                statusLabel.Text = lastHint;
            }
            UpdateLocalEndpointLabel();
            UpdateButtons();
        }

        private void UpdateButtons()
        {
            var hasSelection = peers.SelectedItems.Count == 1;
            sendButton.Enabled = !busy && hasSelection;
            manualButton.Enabled = !busy;
            refreshButton.Enabled = !busy;
            addressBox.Enabled = !busy;
            portBox.Enabled = !busy;
        }

        private void SendRequest()
        {
            if (busy || service == null) return;
            var peer = SelectedPeer();
            if (peer == null) return;
            if (string.IsNullOrEmpty(peer.Address) || peer.Port <= 0)
            {
                statusLabel.Text = Localization.T("That device has not published an address yet. Try again in a moment.");
                return;
            }
            BeginRequest(peer.Name, peer.Address, peer.Port, peer.DeviceId);
        }

        private void SendManualRequest()
        {
            if (busy || service == null) return;
            var address = (addressBox.Text ?? string.Empty).Trim();
            var port = (int)portBox.Value;
            if (address.Length == 0)
            {
                statusLabel.Text = Localization.T("Enter the other device's address first, or choose a device from the list.");
                addressBox.Focus();
                return;
            }
            System.Net.IPAddress resolved;
            string policyError;
            if (!LocalNetworkPolicy.TryResolveAllowedHost(address, out resolved, out policyError))
            {
                statusLabel.Text = Localization.T(policyError);
                addressBox.Focus();
                return;
            }
            if (IsLocalEndpoint(address, port))
            {
                statusLabel.Text = Localization.T("That address and port belong to this device. Open Paxclip on the other device and choose this device from its list.");
                addressBox.Focus();
                return;
            }
            BeginRequest(address, address, port, string.Empty);
        }

        private void BeginRequest(string displayName, string address, int port, string deviceId)
        {
            if (busy) return;
            busy = true;
            UpdateButtons();
            statusLabel.Text = Localization.T("Sending a pairing request to {0}...", displayName);

            var worker = new Thread(delegate()
            {
                FileTransferPairingResult result = null;
                try
                {
                    result = service.PairWithAddress(address, port, deviceId, delegate(string state)
                    {
                        if (string.Equals(state, "prompting", StringComparison.Ordinal))
                        {
                            Post(delegate
                            {
                                if (!busy) return;
                                statusLabel.Text = Localization.T("Waiting for {0} to approve the request...", displayName);
                            });
                        }
                    });
                }
                catch (Exception ex)
                {
                    result = new FileTransferPairingResult
                    {
                        Reason = "pairing_failed",
                        Message = "Pairing did not complete."
                    };
                    Program.WriteRuntimeLog("Paxclip's pairing request failed unexpectedly.", ex);
                }
                Post(delegate { FinishRequest(displayName, result); });
            })
            {
                IsBackground = true,
                Name = "Paxclip pairing request"
            };
            worker.Start();
        }

        private void FinishRequest(string displayName, FileTransferPairingResult result)
        {
            busy = false;
            if (result == null)
            {
                statusLabel.Text = Localization.T("Pairing did not complete.");
            }
            else if (result.Succeeded)
            {
                if (result.AlreadyPaired)
                {
                    statusLabel.Text = Localization.T("{0} is already paired with this device.", displayName);
                }
                else
                {
                    statusLabel.Text = Localization.T("Paired with {0}. Copies will now offer files to this device.", displayName);
                    addressBox.Text = string.Empty;
                }
            }
            else
            {
                statusLabel.Text = Localization.T(string.IsNullOrEmpty(result.Message)
                    ? "Pairing did not complete."
                    : result.Message);
            }
            RefreshPeers();
        }

        private void Post(Action action)
        {
            if (action == null) return;
            try
            {
                if (!closed && !IsDisposed && IsHandleCreated) BeginInvoke(action);
            }
            catch (Exception ex)
            {
                if (!(ex is ObjectDisposedException || ex is InvalidOperationException)) throw;
            }
        }

        /// <summary>
        /// True when the address/port point back at this very device, where the request would only
        /// wait for a prompt that this same window cannot show.
        /// </summary>
        private bool IsLocalEndpoint(string address, int port)
        {
            if (service == null || port != service.ListenPort) return false;
            try
            {
                var parsed = System.Net.IPAddress.Parse(address);
                if (System.Net.IPAddress.IsLoopback(parsed)) return true;
                foreach (var local in System.Net.Dns.GetHostAddresses(System.Net.Dns.GetHostName()))
                {
                    if (local.AddressFamily == parsed.AddressFamily && local.Equals(parsed)) return true;
                }
            }
            catch
            {
            }
            return false;
        }
    }
}
