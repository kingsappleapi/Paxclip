using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// Explicit target chooser for a direct send. Only paired devices appear here: this client can
    /// only open a file-transfer/2 offer towards a device it already trusts, and the receiving side
    /// still has to press Save before a single byte moves.
    /// </summary>
    internal sealed class FileTransferSendTargetForm : Form
    {
        private readonly ListView list;
        private readonly Label status;
        private readonly Button send;

        public string SelectedDeviceId { get; private set; }

        public FileTransferSendTargetForm(FileTransferService service, IList<string> paths, string preselectedDeviceId)
        {
            SelectedDeviceId = string.Empty;
            var count = paths == null ? 0 : paths.Count;

            Text = Localization.T("Paxclip Send Files");
            StartPosition = FormStartPosition.CenterParent;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            Width = 660;
            Height = 420;
            MinimizeBox = false;
            MaximizeBox = false;
            ShowInTaskbar = false;
            FormBorderStyle = FormBorderStyle.FixedDialog;

            var summary = new Label
            {
                Dock = DockStyle.Top,
                AutoSize = false,
                Height = 46,
                Text = count == 1
                    ? Localization.T("Choose the device that should receive this item. It must press Save before anything is transferred.")
                    : Localization.T("Choose the device that should receive these {0} items. It must press Save before anything is transferred.", count),
                AccessibleName = "Send target summary"
            };

            list = new ListView
            {
                Dock = DockStyle.Fill,
                View = View.Details,
                FullRowSelect = true,
                MultiSelect = false,
                AccessibleName = "Send target devices"
            };
            list.Columns.Add(Localization.T("Device"), 220);
            list.Columns.Add(Localization.T("Address"), 200);
            list.Columns.Add(Localization.T("Preferred"), 90);
            list.SelectedIndexChanged += delegate { UpdateSend(); };
            list.DoubleClick += delegate { Accept(); };

            status = new Label { Dock = DockStyle.Bottom, AutoSize = false, Height = 44, Text = string.Empty, AccessibleName = "Send target status" };

            send = new Button { Text = Localization.T("Send &here"), AutoSize = true };
            send.AccessibleName = "Send the selected items to the chosen device";
            send.AccessibleDescription = "Starts a direct send. The other device must press Save before any file is transferred.";
            send.Click += delegate { Accept(); };
            var cancel = new Button { Text = Localization.T("&Cancel"), AutoSize = true, DialogResult = DialogResult.Cancel };

            var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, FlowDirection = FlowDirection.RightToLeft };
            buttons.Controls.Add(cancel);
            buttons.Controls.Add(send);

            Controls.Add(list);
            Controls.Add(status);
            Controls.Add(buttons);
            Controls.Add(summary);
            CancelButton = cancel;
            AcceptButton = send;

            Populate(service, preselectedDeviceId);
            ContextHelp.Prepare(this, true);
        }

        private void Populate(FileTransferService service, string preselectedDeviceId)
        {
            list.BeginUpdate();
            list.Items.Clear();
            var devices = service == null ? new List<FileTransferPairedDevice>() : service.Devices();
            foreach (var device in devices)
            {
                var item = new ListViewItem(device.Name);
                item.SubItems.Add(device.Address.Length == 0
                    ? Localization.T("Not seen yet")
                    : device.Address + ":" + device.Port.ToString(CultureInfo.InvariantCulture));
                item.SubItems.Add(device.Preferred ? Localization.T("Yes") : Localization.T("No"));
                item.Tag = device.DeviceId;
                list.Items.Add(item);
            }
            list.EndUpdate();

            if (list.Items.Count == 0)
            {
                status.Text = Localization.T("No devices are paired yet. Pair a device in File transfer settings before sending files.");
            }
            else
            {
                var index = PreferredItemIndex(preselectedDeviceId);
                list.Items[index].Selected = true;
                list.Items[index].Focused = true;
                status.Text = Localization.T("Only paired devices can receive files from this computer.");
            }
            UpdateSend();
        }

        private int PreferredItemIndex(string preselectedDeviceId)
        {
            if (!string.IsNullOrEmpty(preselectedDeviceId))
            {
                for (var index = 0; index < list.Items.Count; index++)
                {
                    if (string.Equals(list.Items[index].Tag as string, preselectedDeviceId, StringComparison.OrdinalIgnoreCase))
                        return index;
                }
            }
            return 0;
        }

        private void UpdateSend()
        {
            send.Enabled = list.Items.Count > 0 && list.SelectedItems.Count == 1;
            if (list.Items.Count > 0) AcceptButton = send;
        }

        private void Accept()
        {
            if (list.SelectedItems.Count != 1) return;
            SelectedDeviceId = list.SelectedItems[0].Tag as string ?? string.Empty;
            if (SelectedDeviceId.Length == 0) return;
            DialogResult = DialogResult.OK;
            Close();
        }
    }
}