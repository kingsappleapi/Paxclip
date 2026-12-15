using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// The File transfer page in Preferences. It only edits settings; the running engine is the
    /// FileTransferService the window was created with.
    /// </summary>
    internal sealed class FileTransferPreferencesPage
    {
        private const long BytesPerGigabyte = 1024L * 1024L * 1024L;

        private readonly AppSettings settings;
        private readonly FileTransferService service;
        private readonly CheckBox enabled;
        private readonly CheckBox autoReceive;
        private readonly CheckBox publishToClipboard;
        private readonly CheckBox skipHidden;
        private readonly CheckBox skipSystem;
        private readonly ComboBox autoCacheMode;
        private readonly NumericUpDown autoCacheMegabytes;
        private readonly TextBox blockedExtensions;
        private readonly TextBox excludedDirectories;
        private readonly Button crossDeviceFiles;
        private readonly CheckBox allowUnpairedOffers;
        private readonly CheckBox syncText;
        private readonly CheckBox broadcast;
        private readonly CheckBox discoveryEnabled;
        private readonly TextBox cacheDirectory;
        private readonly Button browse;
        private readonly NumericUpDown cacheGigabytes;
        private readonly NumericUpDown retentionHours;
        private readonly NumericUpDown concurrency;
        private readonly CheckBox relayEnabled;
        private readonly NumericUpDown relayHours;
        private readonly Button pairDevice;
        private readonly Button manageDevices;
        private readonly Button transferHistory;
        private readonly Button clearCache;
        private readonly Label status;
        private readonly Timer refreshTimer;
        private bool disposed;

        public TabPage Page { get; private set; }

        public FileTransferPreferencesPage(AppSettings settings, FileTransferService service)
        {
            this.settings = settings;
            this.service = service;

            Page = new TabPage("File transfer");
            Page.AccessibleDescription = "Cross-device file clipboard preferences. Shortcut Ctrl+7.";

            var layout = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                AutoScroll = true,
                ColumnCount = 2,
                Padding = new Padding(6)
            };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));

            enabled = NewCheck("Enable cross-device file &clipboard", settings.FileTransferEnabled);
            enabled.AccessibleDescription = "When enabled, copying files or folders in Explorer can offer them to your paired Paxclip devices on this local network. Text, links, pictures and the existing clipboard history keep working whether this is on or off.";
            AddFullRow(layout, enabled);

            autoReceive = NewCheck("Automatically receive files from &paired devices", settings.FileTransferAutoReceive);
            autoReceive.AccessibleDescription = "When enabled, files sent by a paired device are downloaded, checked and put on this clipboard automatically. Only paired devices can send. Turn this off to refuse incoming files instead of preparing them.";
            AddFullRow(layout, autoReceive);

            publishToClipboard = NewCheck("Also put received files on the &clipboard", settings.FileTransferPublishToClipboard);
            publishToClipboard.AccessibleDescription = "When enabled and nothing else was copied while the files arrived, Paxclip replaces the clipboard with the verified files so you can paste them at once. When disabled, files wait in the file cache until you copy them from Cross-device files.";
            AddFullRow(layout, publishToClipboard);

            allowUnpairedOffers = NewCheck("Allow &unpaired devices to offer files", settings.FileTransferAllowUnpairedOffers);
            allowUnpairedOffers.AccessibleDescription = "When enabled, a device that is not paired can offer files when you share the same network. Every offer asks before anything is saved, and the device is never added to the paired list.";
            AddFullRow(layout, allowUnpairedOffers);

            syncText = NewCheck("Also send copied &text to the paired device", settings.FileTransferSyncText);
            syncText.AccessibleDescription = "When enabled, text you copy goes to the paired device and is pasted there with Ctrl+V, without saving a file. Text that looks like a password, key or other sensitive value is never sent.";
            AddFullRow(layout, syncText);

            broadcast = NewCheck("Send copies to &every paired device", settings.FileTransferBroadcastToAll);
            broadcast.AccessibleDescription = "When enabled, a copied selection is sent to every paired device that is online. Otherwise it goes only to the preferred device, which reduces network and disk use.";
            AddFullRow(layout, broadcast);

            discoveryEnabled = NewCheck("&Find other Paxclip devices on the local network", settings.FileTransferDiscoveryEnabled);
            discoveryEnabled.AccessibleDescription = "When enabled, Paxclip advertises itself and searches for other Paxclip devices on this local network, so devices can be found for pairing and a paired device can be reached without typing its address. Pairing by address always remains available.";
            AddFullRow(layout, discoveryEnabled);

            autoCacheMode = new ComboBox { Width = 240, DropDownStyle = ComboBoxStyle.DropDownList };
            autoCacheMode.AccessibleName = "Automatic caching for copied files";
            autoCacheMode.AccessibleDescription = "Choose what Paxclip copies to the other device right away. Small files are transferred at once; anything larger is announced, and the other device downloads it when its owner asks. Off means every file waits for that request.";
            AddAutoCacheChoices(settings.FileTransferAutoCacheMode);
            AddLabeledRow(layout, "Copied &files:", autoCacheMode, new Label { Text = string.Empty, AutoSize = true });

            autoCacheMegabytes = NewNumeric(SafeMegabytes(settings.FileTransferAutoCacheMaxBytes), 1, 4096, 1);
            autoCacheMegabytes.AccessibleName = "Largest file copied right away, in megabytes";
            autoCacheMegabytes.AccessibleDescription = "Files at or below this size, and a whole selection at or below it, are copied immediately. Anything larger is announced and waits for a download request.";
            AddLabeledRow(layout, "Copy files up to:", autoCacheMegabytes, new Label { Text = "MB", AutoSize = true });

            skipHidden = NewCheck("Never send &hidden files", settings.FileTransferSkipHiddenFiles);
            skipHidden.AccessibleDescription = "Hidden files are skipped before a transfer starts. Turning this off allows them, except when a blocked extension or an excluded folder applies.";
            AddFullRow(layout, skipHidden);

            skipSystem = NewCheck("Never send &system files", settings.FileTransferSkipSystemFiles);
            skipSystem.AccessibleDescription = "System files are skipped before a transfer starts. Turning this off allows them, except when a blocked extension or an excluded folder applies.";
            AddFullRow(layout, skipSystem);

            blockedExtensions = NewTextBox(settings.FileTransferBlockedExtensions);
            blockedExtensions.AccessibleName = "Extensions that never leave this device";
            blockedExtensions.AccessibleDescription = "One extension per line, such as .key or .pem. A copied file with one of these extensions stays on this device and is not announced to any other device.";
            AddLabeledRow(layout, "Never send these &extensions:", blockedExtensions, null);

            excludedDirectories = NewTextBox(settings.FileTransferExcludedDirectories);
            excludedDirectories.AccessibleName = "Folders that never leave this device";
            excludedDirectories.AccessibleDescription = "One folder per line. Files inside these folders are neither copied nor announced, whatever their extension.";
            AddLabeledRow(layout, "Never send files &in:", excludedDirectories, null);

            cacheDirectory = new TextBox { Width = 455, Text = settings.FileTransferCacheDirectory ?? string.Empty };
            cacheDirectory.AccessibleName = "File transfer cache folder";
            cacheDirectory.AccessibleDescription = "Folder where received files wait until you paste or the retention period passes. Paxclip never writes received files into your own folders.";
            browse = new Button { Text = "&Browse...", AutoSize = true };
            browse.AccessibleDescription = "Choose the folder where received files are kept. Existing cached transfers stay where they are until the cache is cleared.";
            browse.Click += delegate { BrowseForCacheFolder(); };
            AddLabeledRow(layout, "Cache &folder:", cacheDirectory, browse);

            cacheGigabytes = NewNumeric(GigabytesFor(settings.FileTransferCacheMaxBytes), 1, 1024, 1);
            cacheGigabytes.AccessibleName = "Maximum cache size in gigabytes";
            cacheGigabytes.AccessibleDescription = "Largest amount of disk space received files may use. When the limit is reached, the oldest finished transfers are removed first, but never files the clipboard still references.";
            AddLabeledRow(layout, "Maximum cache &size:", cacheGigabytes, new Label { Text = "GB", AutoSize = true });

            retentionHours = NewNumeric(SafeHours(settings.FileTransferRetentionHours), 1, 8760, 1);
            retentionHours.AccessibleName = "Keep received files for hours";
            retentionHours.AccessibleDescription = "How long received files stay in the cache before they can be cleaned up. Files still referenced by the clipboard are kept regardless of this value.";
            AddLabeledRow(layout, "Keep received files for:", retentionHours, new Label { Text = "hours", AutoSize = true });

            concurrency = NewNumeric(SafeConcurrency(settings.FileTransferMaxConcurrentTransfers), 1, 4, 1);
            concurrency.AccessibleName = "Simultaneous file transfers";
            concurrency.AccessibleDescription = "How many outgoing transfers may run at once. Lower values keep disk and network use predictable on slow machines.";
            AddLabeledRow(layout, "Simultaneous &transfers:", concurrency, new Label { Text = string.Empty, AutoSize = true });

            relayEnabled = NewCheck("Use Paxclip &Server for devices on another network", settings.FileTransferRelayEnabled);
            relayEnabled.AccessibleDescription = "When enabled and a Paxclip Server is configured in Settings, a clip for a device that is not on this network is encrypted on this device and relayed through your own server. The server only stores encrypted blocks it cannot read. Off by default.";
            AddFullRow(layout, relayEnabled);

            relayHours = NewNumeric(SafeHours(settings.FileTransferRelayTtlHours), 1, FileTransferRelayEnvelope.TtlHoursMaximum, 1);
            relayHours.AccessibleName = "Hours the server keeps a relayed clip";
            relayHours.AccessibleDescription = "How long Paxclip Server keeps an unclaimed relayed clip before deleting it. The transfer is deleted as soon as every receiving device has acknowledged it, whatever this value is.";
            AddLabeledRow(layout, "Keep relayed clips for:", relayHours, new Label { Text = "hours", AutoSize = true });

            pairDevice = new Button { Text = "&Pair a device...", AutoSize = true };
            pairDevice.AccessibleDescription = "Pair another Paxclip device on this local network. Paxclip finds nearby devices by itself; choose one and send a request, then approve it on the other device. Only paired devices can exchange files.";
            pairDevice.Click += delegate { PairDevice(); };
            manageDevices = new Button { Text = "&Manage devices...", AutoSize = true };
            manageDevices.AccessibleDescription = "Review paired devices, choose which one receives copies by default, or remove trust from a device.";
            manageDevices.Click += delegate { ManageDevices(); };
            transferHistory = new Button { Text = "Transfer &history...", AutoSize = true };
            transferHistory.AccessibleDescription = "Review recent file transfers, including direction, device, size, speed and any failure reason. File contents are never recorded here.";
            transferHistory.Click += delegate { ShowHistory(); };
            clearCache = new Button { Text = "Clear &cache", AutoSize = true };
            clearCache.AccessibleDescription = "Delete received files that are no longer referenced by the clipboard. Running transfers and files you can still paste are kept.";
            clearCache.Click += delegate { ClearCache(); };

            crossDeviceFiles = new Button { Text = "Cross-device &files...", AutoSize = true };
            crossDeviceFiles.AccessibleDescription = "Open the list of files other devices announced or sent. It shows what each one is waiting for and lets you download, copy, open, save or delete it.";
            crossDeviceFiles.Click += delegate { ShowCrossDeviceFiles(); };

            var buttons = new FlowLayoutPanel { AutoSize = true, WrapContents = true };
            buttons.Controls.Add(pairDevice);
            buttons.Controls.Add(crossDeviceFiles);
            buttons.Controls.Add(manageDevices);
            buttons.Controls.Add(transferHistory);
            buttons.Controls.Add(clearCache);
            AddFullRow(layout, buttons);

            status = new Label { AutoSize = true, MaximumSize = new Size(700, 0), Text = string.Empty };
            status.AccessibleName = "File transfer status";
            AddFullRow(layout, status);

            AddFullRow(layout, new Label
            {
                AutoSize = true,
                MaximumSize = new Size(700, 0),
                Text = "Files travel directly between paired devices on this network. They are checked with SHA-256 before they reach the clipboard. When the server relay is enabled, only encrypted blocks leave this machine and Paxclip Server cannot read a file name or a byte of content. Cut stays on the computer where you pressed it."
            });

            Page.Controls.Add(layout);

            Page.Enter += delegate { Refresh(); };
            refreshTimer = new Timer { Interval = 1000 };
            refreshTimer.Tick += delegate { Refresh(); };
            refreshTimer.Start();
            Refresh();
        }

        public void ApplyTo(AppSettings target)
        {
            if (target == null) return;
            target.FileTransferEnabled = enabled.Checked;
            target.FileTransferAutoReceive = autoReceive.Checked;
            target.FileTransferPublishToClipboard = publishToClipboard.Checked;
            target.FileTransferSkipHiddenFiles = skipHidden.Checked;
            target.FileTransferSkipSystemFiles = skipSystem.Checked;
            target.FileTransferAutoCacheMode = SelectedAutoCacheMode();
            target.FileTransferAutoCacheMaxBytes = (long)autoCacheMegabytes.Value * 1024L * 1024L;
            target.FileTransferBlockedExtensions = ParseLines(blockedExtensions.Text);
            target.FileTransferExcludedDirectories = ParseLines(excludedDirectories.Text);
            target.FileTransferAllowUnpairedOffers = allowUnpairedOffers.Checked;
            target.FileTransferSyncText = syncText.Checked;
            target.FileTransferBroadcastToAll = broadcast.Checked;
            target.FileTransferDiscoveryEnabled = discoveryEnabled.Checked;
            var folder = (cacheDirectory.Text ?? string.Empty).Trim();
            target.FileTransferCacheDirectory = folder;
            target.FileTransferCacheMaxBytes = (long)cacheGigabytes.Value * BytesPerGigabyte;
            target.FileTransferRetentionHours = (int)retentionHours.Value;
            target.FileTransferRelayEnabled = relayEnabled.Checked;
            target.FileTransferRelayTtlHours = (int)relayHours.Value;
            target.FileTransferMaxConcurrentTransfers = (int)concurrency.Value;
        }

        public void Shutdown()
        {
            if (disposed) return;
            disposed = true;
            refreshTimer.Stop();
            refreshTimer.Dispose();
        }

        private void Refresh()
        {
            var on = enabled.Checked;
            autoReceive.Enabled = on;
            publishToClipboard.Enabled = on;
            skipHidden.Enabled = on;
            skipSystem.Enabled = on;
            autoCacheMode.Enabled = on;
            autoCacheMegabytes.Enabled = on;
            blockedExtensions.Enabled = on;
            excludedDirectories.Enabled = on;
            crossDeviceFiles.Enabled = service != null;
            broadcast.Enabled = on;
            discoveryEnabled.Enabled = on;
            cacheDirectory.Enabled = on;
            browse.Enabled = on;
            cacheGigabytes.Enabled = on;
            retentionHours.Enabled = on;
            concurrency.Enabled = on;
            pairDevice.Enabled = service != null;
            manageDevices.Enabled = service != null;
            transferHistory.Enabled = service != null;
            clearCache.Enabled = on && service != null;

            if (!on)
            {
                var pairedWhileOff = service == null ? 0 : service.Devices().Count;
                status.Text = pairedWhileOff > 0
                    ? Localization.T("Cross-device file clipboard is off. {0} device(s) are already paired; turn it on to send and receive.", pairedWhileOff)
                    : Localization.T("Cross-device file clipboard is off. Nothing is sent or received.");
                return;
            }
            if (service == null)
            {
                status.Text = Localization.T("File transfer is unavailable in this session.");
                return;
            }
            var devices = service.Devices().Count;
            var peers = service.DiscoveredPeers().Count;
            var text = service.Running
                ? Localization.T("Listening on port {0}.", service.ListenPort.ToString(CultureInfo.InvariantCulture))
                : Localization.T("The listener is not running.");
            text += " " + (devices == 1
                ? Localization.T("1 paired device.")
                : Localization.T("{0} paired devices.", devices));
            if (peers > 0) text += " " + Localization.T("{0} found on this network.", peers);
            var activities = service.Activities(3);
            if (activities.Count > 0)
            {
                var first = activities[0];
                text += " " + first.StateLabel;
                if (!string.IsNullOrEmpty(first.PeerName)) text += Localization.T(" with ") + first.PeerName;
                text += ".";
            }
            if (service.PairingOpen) text += " " + Localization.T("Pairing is open for one minute.");
            if (!string.IsNullOrEmpty(service.LastError)) text += " " + service.LastError;
            status.Text = text;
        }

        private void BrowseForCacheFolder()
        {
            using (var dialog = new FolderBrowserDialog())
            {
                dialog.Description = "Choose the folder for received files";
                dialog.ShowNewFolderButton = true;
                var current = (cacheDirectory.Text ?? string.Empty).Trim();
                if (current.Length > 0 && Directory.Exists(current)) dialog.SelectedPath = current;
                if (dialog.ShowDialog(Page.FindForm()) != DialogResult.OK) return;
                cacheDirectory.Text = dialog.SelectedPath;
            }
        }

        private void PairDevice()
        {
            if (service == null) return;
            if (!service.EnsureRunningForPairing())
            {
                status.Text = service.LastError;
                return;
            }
            using (var dialog = new FileTransferPairForm(service)) dialog.ShowDialog(Page.FindForm());
            ReconcileListenerState();
            Refresh();
        }

        private void ManageDevices()
        {
            if (service == null) return;
            if (!service.EnsureRunningForPairing())
            {
                status.Text = service.LastError;
                return;
            }
            using (var dialog = new FileTransferDevicesForm(service)) dialog.ShowDialog(Page.FindForm());
            ReconcileListenerState();
            Refresh();
        }

        private void ShowCrossDeviceFiles()
        {
            if (service == null) return;
            if (!service.EnsureRunningForPairing())
            {
                status.Text = service.LastError;
                return;
            }
            using (var dialog = new FileTransferClipCenterForm(service)) dialog.ShowDialog(Page.FindForm());
            ReconcileListenerState();
            Refresh();
        }

        private void AddAutoCacheChoices(string selected)
        {
            autoCacheMode.Items.Clear();
            autoCacheMode.Items.Add(new KeyValuePair<string, string>(FileTransferModes.Small,
                Localization.T("Small files only")));
            autoCacheMode.Items.Add(new KeyValuePair<string, string>(FileTransferModes.Types,
                Localization.T("Small files of the chosen types")));
            autoCacheMode.Items.Add(new KeyValuePair<string, string>(FileTransferModes.Off,
                Localization.T("Nothing; every file waits for a request")));
            var mode = FileTransferModes.Normalize(selected);
            for (var index = 0; index < autoCacheMode.Items.Count; index++)
            {
                var pair = (KeyValuePair<string, string>)autoCacheMode.Items[index];
                if (string.Equals(pair.Key, mode, StringComparison.Ordinal))
                {
                    autoCacheMode.SelectedIndex = index;
                    return;
                }
            }
            autoCacheMode.SelectedIndex = 0;
        }

        private string SelectedAutoCacheMode()
        {
            if (autoCacheMode.SelectedItem == null) return FileTransferModes.Small;
            var pair = (KeyValuePair<string, string>)autoCacheMode.SelectedItem;
            return FileTransferModes.Normalize(pair.Key);
        }

        private static TextBox NewTextBox(List<string> values)
        {
            var box = new TextBox
            {
                Width = 455,
                Height = 58,
                Multiline = true,
                ScrollBars = ScrollBars.Vertical,
                AcceptsReturn = true
            };
            box.Text = JoinLines(values);
            return box;
        }

        private static string JoinLines(List<string> values)
        {
            if (values == null || values.Count == 0) return string.Empty;
            return string.Join(Environment.NewLine, values.ToArray());
        }

        private static List<string> ParseLines(string text)
        {
            var list = new List<string>();
            if (string.IsNullOrEmpty(text)) return list;
            var lines = text.Replace("\r\n", "\n").Split('\n');
            for (var index = 0; index < lines.Length; index++)
            {
                var candidate = (lines[index] ?? string.Empty).Trim();
                if (candidate.Length > 0) list.Add(candidate);
            }
            return list;
        }

        private static int SafeMegabytes(long bytes)
        {
            if (bytes <= 0) return 20;
            var megabytes = (int)Math.Round((double)bytes / (1024.0 * 1024.0), MidpointRounding.AwayFromZero);
            return Math.Min(Math.Max(megabytes, 1), 4096);
        }

        private void ShowHistory()
        {
            if (service == null) return;
            if (!service.EnsureRunningForPairing())
            {
                status.Text = service.LastError;
                return;
            }
            using (var dialog = new FileTransferHistoryForm(service)) dialog.ShowDialog(Page.FindForm());
            ReconcileListenerState();
            Refresh();
        }

        /// <summary>
        /// The pairing and device dialogs start the listener and local discovery on their own, even
        /// while file transfer or discovery is switched off. Reconcile both afterwards so "off"
        /// keeps meaning the machine is neither reachable nor advertising itself.
        /// </summary>
        private void ReconcileListenerState()
        {
            if (service == null) return;
            try
            {
                service.ApplySettings();
            }
            catch (Exception ex)
            {
                status.Text = ex.Message;
            }
        }

        private void ClearCache()
        {
            if (service == null) return;
            var answer = MessageBox.Show(Page.FindForm(),
                Localization.T("Delete received files that are not on the clipboard any more?\r\n\r\n") +
                "Files you can still paste are kept, and running transfers are not interrupted.",
                Localization.T("Paxclip File Transfer"), MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2);
            if (answer != DialogResult.Yes) return;
            try
            {
                service.ClearCache();
            }
            catch (Exception ex)
            {
                MessageBox.Show(Page.FindForm(), Localization.T("Paxclip could not clear the file-transfer cache.\r\n\r\n") + ex.Message,
                    Localization.T("Paxclip File Transfer"), MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            Refresh();
        }

        private static CheckBox NewCheck(string text, bool value)
        {
            return new CheckBox { Text = text, Checked = value, AutoSize = true, Width = 660 };
        }

        private static NumericUpDown NewNumeric(int value, int minimum, int maximum, int increment)
        {
            return new NumericUpDown
            {
                Width = 90,
                Minimum = minimum,
                Maximum = maximum,
                Increment = increment,
                Value = Math.Min(Math.Max(value, minimum), maximum)
            };
        }

        private static void AddFullRow(TableLayoutPanel panel, Control control)
        {
            var row = panel.RowCount++;
            panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            control.Margin = new Padding(3, 3, 3, 8);
            panel.Controls.Add(control, 0, row);
            panel.SetColumnSpan(control, 2);
        }

        private static void AddLabeledRow(TableLayoutPanel panel, string labelText, Control field, Control trailing)
        {
            var row = panel.RowCount++;
            panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            var label = new Label { Text = labelText, AutoSize = true, TextAlign = ContentAlignment.MiddleLeft };
            label.Margin = new Padding(3, 9, 3, 8);
            panel.Controls.Add(label, 0, row);
            var host = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0) };
            host.Controls.Add(field);
            if (trailing != null)
            {
                trailing.Margin = new Padding(6, 6, 3, 0);
                host.Controls.Add(trailing);
            }
            panel.Controls.Add(host, 1, row);
        }

        private static int GigabytesFor(long bytes)
        {
            if (bytes <= 0) return 5;
            var gigabytes = (int)Math.Round((double)bytes / BytesPerGigabyte, MidpointRounding.AwayFromZero);
            return Math.Min(Math.Max(gigabytes, 1), 1024);
        }

        private static int SafeHours(int hours)
        {
            return Math.Min(Math.Max(hours, 1), 8760);
        }

        private static int SafeConcurrency(int value)
        {
            return Math.Min(Math.Max(value, 1), 4);
        }
    }
}
