using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>Review, choose or remove paired devices.</summary>
    internal sealed class FileTransferDevicesForm : Form
    {
        private readonly FileTransferService service;
        private readonly ListView list;
        private readonly Label status;
        private readonly Button prefer;
        private readonly Button remove;
        private readonly Button sendFiles;
        private readonly Button sendFolder;

        public FileTransferDevicesForm(FileTransferService service)
        {
            this.service = service;
            Text = "Paxclip Paired Devices";
            StartPosition = FormStartPosition.CenterParent;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            Width = 720;
            Height = 420;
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
                AccessibleName = "Paired devices"
            };
            list.Columns.Add("Device", 180);
            list.Columns.Add("Address", 170);
            list.Columns.Add("Preferred", 80);
            list.Columns.Add("Paired", 130);
            list.Columns.Add("Last seen", 130);
            list.SelectedIndexChanged += delegate { UpdateButtons(); };
            list.AllowDrop = true;
            list.DragEnter += delegate(object sender, DragEventArgs args)
            {
                args.Effect = args.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            };
            list.DragDrop += delegate(object sender, DragEventArgs args)
            {
                var dropped = args.Data.GetData(DataFormats.FileDrop) as string[];
                if (dropped != null && dropped.Length > 0) SendPaths(dropped);
            };

            status = new Label { Dock = DockStyle.Bottom, AutoSize = false, Height = 44, Text = string.Empty, AccessibleName = "Device status" };

            prefer = new Button { Text = "Set &preferred", AutoSize = true };
            prefer.AccessibleName = "Set preferred receiving device";
            prefer.Click += delegate { SetPreferred(); };
            remove = new Button { Text = "&Remove trust", AutoSize = true };
            remove.AccessibleName = "Remove trust from the selected device";
            remove.Click += delegate { RemoveSelected(); };
            sendFiles = new Button { Text = Localization.T("Send &files..."), AutoSize = true };
            sendFiles.AccessibleName = "Send files to the selected device";
            sendFiles.AccessibleDescription = "Choose files to offer to the selected device. The other device must press Save before anything is transferred.";
            sendFiles.Click += delegate { SendFiles(); };
            sendFolder = new Button { Text = Localization.T("Send f&older..."), AutoSize = true };
            sendFolder.AccessibleName = "Send a folder to the selected device";
            sendFolder.AccessibleDescription = "Choose one folder to offer to the selected device. The other device must press Save before anything is transferred.";
            sendFolder.Click += delegate { SendFolder(); };
            var close = new Button { Text = "&Close", AutoSize = true, DialogResult = DialogResult.Cancel };

            var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, FlowDirection = FlowDirection.RightToLeft };
            buttons.Controls.Add(close);
            buttons.Controls.Add(remove);
            buttons.Controls.Add(prefer);
            buttons.Controls.Add(sendFolder);
            buttons.Controls.Add(sendFiles);

            Controls.Add(list);
            Controls.Add(status);
            Controls.Add(buttons);
            CancelButton = close;

            RefreshList();
            ContextHelp.Prepare(this, true);
        }

        private void RefreshList()
        {
            list.BeginUpdate();
            list.Items.Clear();
            foreach (var device in service.Devices())
            {
                var item = new ListViewItem(device.Name);
                item.SubItems.Add(device.Address.Length == 0
                    ? Localization.T("Not seen yet")
                    : device.Address + ":" + device.Port.ToString(CultureInfo.InvariantCulture));
                item.SubItems.Add(device.Preferred ? Localization.T("Yes") : Localization.T("No"));
                item.SubItems.Add(device.PairedUtc == default(DateTime) ? string.Empty : device.PairedUtc.ToString("g", CultureInfo.CurrentCulture));
                item.SubItems.Add(device.LastSeenUtc == default(DateTime) ? Localization.T("Never") : device.LastSeenUtc.ToString("g", CultureInfo.CurrentCulture));
                item.Tag = device.DeviceId;
                list.Items.Add(item);
            }
            list.EndUpdate();
            if (list.Items.Count == 0)
            {
                status.Text = Localization.T("No devices are paired yet. Use Pair a device in File transfer settings.");
            }
            else if (string.IsNullOrEmpty(status.Text))
            {
                status.Text = Localization.T("Only paired devices can send files to this computer.");
            }
            UpdateButtons();
        }

        private void UpdateButtons()
        {
            var hasSelection = list.SelectedItems.Count == 1;
            prefer.Enabled = hasSelection;
            remove.Enabled = hasSelection;
            sendFiles.Enabled = hasSelection;
            sendFolder.Enabled = hasSelection;
        }

        private void SendFiles()
        {
            var paths = FileTransferSendPrompt.PickFiles(this);
            if (paths == null || paths.Length == 0) return;
            SendPaths(paths);
        }

        private void SendFolder()
        {
            var paths = FileTransferSendPrompt.PickFolder(this);
            if (paths == null || paths.Length == 0) return;
            SendPaths(paths);
        }

        /// <summary>
        /// A direct send is always an explicit action towards one device (ADR-008). A drop with no
        /// row selected still asks which device should receive it instead of guessing.
        /// </summary>
        private void SendPaths(IList<string> paths)
        {
            var deviceId = SelectedDeviceId();
            if (deviceId.Length == 0 && list.Items.Count == 1)
            {
                list.Items[0].Selected = true;
                deviceId = SelectedDeviceId();
            }
            var activity = FileTransferSendPrompt.Send(this, service, paths, deviceId);
            if (activity == null) return;
            status.Text = FileTransferSendPrompt.QueuedMessage(activity);
        }

        private string SelectedDeviceId()
        {
            if (list.SelectedItems.Count != 1) return string.Empty;
            return list.SelectedItems[0].Tag as string ?? string.Empty;
        }

        private void SetPreferred()
        {
            var id = SelectedDeviceId();
            if (id.Length == 0) return;
            service.SetPreferred(id);
            status.Text = Localization.T("Copies will go to the preferred device unless you turn on sending to every paired device.");
            RefreshList();
        }

        private void RemoveSelected()
        {
            var id = SelectedDeviceId();
            if (id.Length == 0) return;
            var name = list.SelectedItems[0].Text;
            var answer = MessageBox.Show(this,
                Localization.T("Remove trust from \"") + name + "\"?\r\n\r\nThat device will not be able to send files here until it is paired again.",
                Localization.T("Paxclip Paired Devices"), MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            service.RemoveDevice(id);
            status.Text = name + Localization.T(" is no longer trusted.");
            RefreshList();
        }
    }
}