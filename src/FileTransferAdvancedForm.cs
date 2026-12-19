using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// The settings that used to fill the whole File transfer preferences page. Kept out of the way
    /// behind one "Advanced" button; every control maps to the same settings fields as before, and
    /// the defaults match the previous release (small files up to 20 MB auto-cached, 1 GB cache,
    /// 7 days retention, two concurrent transfers).
    /// </summary>
    internal sealed class FileTransferAdvancedForm : Form
    {
        private const long BytesPerGigabyte = 1024L * 1024L * 1024L;
        private const long BytesPerMegabyte = 1024L * 1024L;

        private readonly AppSettings settings;
        private readonly FileTransferService service;
        private readonly Action applySettings;

        private readonly ComboBox autoCacheMode;
        private readonly NumericUpDown autoCacheMegabytes;
        private readonly NumericUpDown concurrency;
        private readonly NumericUpDown cacheGigabytes;
        private readonly NumericUpDown retentionDays;
        private readonly TextBox cacheDirectory;
        private readonly ToggleSwitch skipHidden;
        private readonly ToggleSwitch skipSystem;
        private readonly TextBox blockedExtensions;
        private readonly TextBox excludedDirectories;
        private readonly ToggleSwitch allowUnpaired;
        private readonly ToggleSwitch discoveryEnabled;
        private readonly Label portValue;

        public FileTransferAdvancedForm(AppSettings settings, FileTransferService service, Action applySettings)
        {
            this.settings = settings ?? new AppSettings();
            this.service = service;
            this.applySettings = applySettings;

            Text = Localization.T("Paxclip Advanced Settings");
            StartPosition = FormStartPosition.CenterParent;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            ClientSize = new Size(820, 680);
            Font = new Font("Microsoft YaHei UI", 9f, FontStyle.Regular);
            MinimizeBox = false;
            MaximizeBox = false;
            ShowInTaskbar = false;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            KeyPreview = true;
            BackColor = RedesignTheme.Background;
            Padding = new Padding(14, 14, 14, 8);

            var scroll = new Panel
            {
                Dock = DockStyle.Fill,
                AutoScroll = true,
                BackColor = RedesignTheme.Background
            };
            var stack = new TableLayoutPanel
            {
                Location = new Point(0, 0),
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowOnly,
                ColumnCount = 1,
                BackColor = RedesignTheme.Background,
                Width = 760
            };
            stack.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            scroll.Resize += delegate { SyncStackWidth(scroll, stack); };

            var intro = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(720, 0),
                ForeColor = RedesignTheme.InkSecondary,
                Margin = new Padding(2, 0, 2, 10),
                Text = Localization.T("These options keep their defaults for almost everyone. Changing them affects how cross-device transfers behave in detail.")
            };
            stack.Controls.Add(intro, 0, 0);
            stack.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            // ----- Transfer policy -----
            autoCacheMode = new ComboBox
            {
                DropDownStyle = ComboBoxStyle.DropDownList,
                Width = 320,
                AccessibleName = Localization.T("Send copied files right away")
            };
            autoCacheMode.Items.Add(new KeyValuePair<string, string>(FileTransferModes.Small, Localization.T("Small files only (default)")));
            autoCacheMode.Items.Add(new KeyValuePair<string, string>(FileTransferModes.Types, Localization.T("Small files of the chosen types")));
            autoCacheMode.Items.Add(new KeyValuePair<string, string>(FileTransferModes.Off, Localization.T("Nothing; every file waits for a download")));
            var mode = FileTransferModes.Normalize(settings.FileTransferAutoCacheMode);
            autoCacheMode.SelectedIndex = mode == FileTransferModes.Types ? 1 : (mode == FileTransferModes.Off ? 2 : 0);

            autoCacheMegabytes = NewNumeric(SafeMegabytes(settings.FileTransferAutoCacheMaxBytes), 1, 4096);
            autoCacheMegabytes.AccessibleName = Localization.T("Largest file copied right away, in megabytes");

            concurrency = NewNumeric(SafeConcurrency(settings.FileTransferMaxConcurrentTransfers), 1, 4);
            concurrency.AccessibleName = Localization.T("Concurrent transfers");

            cacheGigabytes = NewNumeric(SafeGigabytes(settings.FileTransferCacheMaxBytes), 1, 1024);
            cacheGigabytes.AccessibleName = Localization.T("Maximum cache size in gigabytes");

            retentionDays = NewNumeric(SafeDays(settings.FileTransferRetentionHours), 1, 365);
            retentionDays.AccessibleName = Localization.T("Keep received files for days");

            cacheDirectory = new TextBox
            {
                Width = 320,
                Text = settings.FileTransferCacheDirectory ?? string.Empty,
                AccessibleName = Localization.T("Cache folder")
            };
            var browse = RedesignTheme.SecondaryButton("Change...");
            browse.Click += delegate { BrowseCacheFolder(); };
            browse.Margin = new Padding(6, 0, 0, 0);
            var directoryRow = new FlowLayoutPanel { AutoSize = true, WrapContents = false, BackColor = RedesignTheme.Background, Margin = new Padding(0) };
            directoryRow.Controls.Add(cacheDirectory);
            directoryRow.Controls.Add(browse);

            var cleanCache = RedesignTheme.SecondaryButton("Clean up...");
            cleanCache.Click += delegate { CleanCache(); };
            var cleanParts = RedesignTheme.SecondaryButton("Clear unfinished parts");
            cleanParts.Click += delegate { ClearPendingParts(); };
            var maintenanceRow = new FlowLayoutPanel { AutoSize = true, WrapContents = false, BackColor = RedesignTheme.Background };
            maintenanceRow.Controls.Add(cleanCache);
            maintenanceRow.Controls.Add(cleanParts);

            var policy = NewRows();
            AddRow(policy, "Copied files that transfer right away", autoCacheMode);
            AddRow(policy, "Largest file that transfers right away", WithUnit(autoCacheMegabytes, "MB"));
            AddRow(policy, "Transfers at the same time", concurrency);
            AddRow(policy, "Cache limit", WithUnit(cacheGigabytes, "GB"));
            AddRow(policy, "Keep received files for", WithUnit(retentionDays, "days"));
            AddRow(policy, "Cache folder", directoryRow);
            AddFullRow(policy, new Label
            {
                AutoSize = true,
                MaximumSize = new Size(480, 0),
                ForeColor = RedesignTheme.InkMuted,
                Text = Localization.T("Leave the cache folder empty to use the default Paxclip folder. Files you can still paste from the clipboard are never cleaned.")
            });
            AddRow(policy, "Clean up", maintenanceRow);
            AddGroup(stack, "Transfer policy", policy);

            // ----- Safety and privacy -----
            skipHidden = NewSwitch(settings.FileTransferSkipHiddenFiles, "Do not send hidden files");
            skipSystem = NewSwitch(settings.FileTransferSkipSystemFiles, "Do not send system files");
            blockedExtensions = new TextBox
            {
                Width = 360,
                Height = 58,
                Multiline = true,
                ScrollBars = ScrollBars.Vertical,
                Text = string.Join(Environment.NewLine, (settings.FileTransferBlockedExtensions ?? new List<string>()).ToArray()),
                AccessibleName = Localization.T("Extensions that are never sent"),
                AccessibleDescription = Localization.T("One extension per line, for example .key or .pem. Matching files stay on this device.")
            };
            excludedDirectories = new TextBox
            {
                Width = 360,
                Height = 58,
                Multiline = true,
                ScrollBars = ScrollBars.Vertical,
                Text = string.Join(Environment.NewLine, (settings.FileTransferExcludedDirectories ?? new List<string>()).ToArray()),
                AccessibleName = Localization.T("Folders that are never sent"),
                AccessibleDescription = Localization.T("One folder per line. Leave empty for no limit.")
            };
            allowUnpaired = NewSwitch(settings.FileTransferAllowUnpairedOffers, "Allow unpaired devices to offer files");
            allowUnpaired.CheckedChanged += delegate
            {
                if (allowUnpaired.Checked && !settings.FileTransferUnpairedHintShown)
                {
                    settings.FileTransferUnpairedHintShown = true;
                    try
                    {
                        using (var hint = new FileTransferUnpairedHintForm())
                        {
                            hint.ShowDialog(this);
                        }
                    }
                    catch (Exception ex)
                    {
                        Program.WriteRuntimeLog("Paxclip could not show the unpaired direct-send note.", ex);
                    }
                }
            };

            var safety = NewRows();
            AddRow(safety, "Hidden files", skipHidden);
            AddRow(safety, "System files", skipSystem);
            AddRow(safety, "Extensions never sent", blockedExtensions);
            AddRow(safety, "Folders never sent", excludedDirectories);
            AddRow(safety, "Unpaired devices", allowUnpaired);
            AddFullRow(safety, new Label
            {
                AutoSize = true,
                MaximumSize = new Size(500, 0),
                ForeColor = RedesignTheme.InkMuted,
                Text = Localization.T("Unpaired offers still need you to press Save every time, and the device is never remembered. Passwords and key-like text are always excluded from text sync.")
            });
            AddGroup(stack, "Safety and privacy", safety);

            // ----- Network -----
            discoveryEnabled = NewSwitch(settings.FileTransferDiscoveryEnabled, "Find other Paxclip devices on this network");
            discoveryEnabled.CheckedChanged += delegate { ApplyDraft(); };
            portValue = new Label
            {
                AutoSize = true,
                ForeColor = RedesignTheme.InkSecondary,
                Margin = new Padding(0, 6, 0, 0)
            };
            UpdatePortValue();

            var network = NewRows();
            AddRow(network, "Local network discovery", discoveryEnabled);
            AddRow(network, "Listening port", portValue);
            AddGroup(stack, "Network and discovery", network);

            scroll.Controls.Add(stack);
            Controls.Add(scroll);

            var ok = RedesignTheme.PrimaryButton("Done");
            ok.Click += delegate
            {
                ApplyAll();
                DialogResult = DialogResult.OK;
                Close();
            };
            var cancel = RedesignTheme.SecondaryButton("Cancel");
            cancel.DialogResult = DialogResult.Cancel;
            var footerHost = new Panel
            {
                Dock = DockStyle.Bottom,
                Height = 46,
                BackColor = RedesignTheme.Background
            };
            var footer = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                FlowDirection = FlowDirection.RightToLeft,
                WrapContents = false,
                BackColor = RedesignTheme.Background,
                Padding = new Padding(0, 8, 2, 0)
            };
            footer.Controls.Add(ok);
            footer.Controls.Add(cancel);
            footerHost.Controls.Add(footer);
            Controls.Add(footerHost);
            AcceptButton = ok;
            CancelButton = cancel;

            ContextHelp.Prepare(this, true);
        }

        protected override void OnLoad(EventArgs e)
        {
            base.OnLoad(e);
            foreach (Control control in Controls)
            {
                var panel = control as Panel;
                if (panel == null || panel == null || !(panel.AutoScroll)) continue;
                foreach (Control child in panel.Controls)
                {
                    var table = child as TableLayoutPanel;
                    if (table != null) SyncStackWidth(panel, table);
                }
            }
        }

        private static void SyncStackWidth(Panel scroll, TableLayoutPanel stack)
        {
            var width = scroll.ClientSize.Width - (scroll.VerticalScroll.Visible ? 22 : 4);
            if (width > 200) stack.Width = width;
        }

        private void UpdatePortValue()
        {
            if (service != null && service.Running && service.ListenPort > 0)
            {
                portValue.Text = Localization.T("Automatic · running on port {0}", service.ListenPort.ToString(CultureInfo.InvariantCulture));
            }
            else
            {
                portValue.Text = Localization.T("Automatic · not listening right now");
            }
        }

        private static TableLayoutPanel NewRows()
        {
            var table = new TableLayoutPanel
            {
                Dock = DockStyle.Top,
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowAndShrink,
                ColumnCount = 2,
                BackColor = RedesignTheme.Surface,
                Padding = new Padding(14, 6, 14, 10)
            };
            table.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 250));
            table.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            return table;
        }

        private void AddGroup(TableLayoutPanel stack, string titleEnglish, TableLayoutPanel rows)
        {
            var title = new Label
            {
                AutoSize = true,
                Text = Localization.T(titleEnglish),
                ForeColor = RedesignTheme.InkSecondary,
                Font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold),
                Margin = new Padding(4, 4, 4, 6)
            };
            var card = new RoundedCard { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Padding = new Padding(0), BackColor = RedesignTheme.Surface };
            card.Controls.Add(rows);

            var row = stack.RowCount;
            stack.RowCount = row + 1;
            stack.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            stack.Controls.Add(title, 0, row);

            row = stack.RowCount;
            stack.RowCount = row + 1;
            stack.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            stack.Controls.Add(card, 0, row);
        }

        private static void AddRow(TableLayoutPanel table, string labelEnglish, Control control)
        {
            var row = table.RowCount;
            table.RowCount = row + 1;
            table.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            var label = new Label
            {
                Text = Localization.T(labelEnglish),
                AutoSize = true,
                ForeColor = RedesignTheme.Ink,
                Margin = new Padding(0, 8, 10, 6),
                Anchor = AnchorStyles.Left
            };
            control.Anchor = AnchorStyles.Left;
            control.Margin = new Padding(0, 4, 0, 4);
            table.Controls.Add(label, 0, row);
            table.Controls.Add(control, 1, row);
        }

        private static void AddFullRow(TableLayoutPanel table, Control control)
        {
            var row = table.RowCount;
            table.RowCount = row + 1;
            table.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            control.Margin = new Padding(0, 2, 0, 8);
            table.Controls.Add(control, 0, row);
            table.SetColumnSpan(control, 2);
        }

        private static Control WithUnit(Control control, string unitEnglish)
        {
            var row = new FlowLayoutPanel { AutoSize = true, WrapContents = false, BackColor = RedesignTheme.Surface };
            row.Controls.Add(control);
            row.Controls.Add(new Label
            {
                AutoSize = true,
                Text = Localization.T(unitEnglish),
                ForeColor = RedesignTheme.InkSecondary,
                Margin = new Padding(4, 6, 0, 0)
            });
            return row;
        }

        private static NumericUpDown NewNumeric(int value, int minimum, int maximum)
        {
            var numeric = new NumericUpDown
            {
                Width = 88,
                Minimum = minimum,
                Maximum = maximum,
                Value = Math.Min(Math.Max(value, minimum), maximum)
            };
            return numeric;
        }

        private static ToggleSwitch NewSwitch(bool value, string accessibleNameEnglish)
        {
            return new ToggleSwitch
            {
                Checked = value,
                AccessibleName = Localization.T(accessibleNameEnglish),
                Margin = new Padding(0, 2, 0, 2)
            };
        }

        private static int SafeMegabytes(long bytes)
        {
            if (bytes <= 0) return 20;
            var megabytes = (int)Math.Round((double)bytes / BytesPerMegabyte, MidpointRounding.AwayFromZero);
            return Math.Min(Math.Max(megabytes, 1), 4096);
        }

        private static int SafeGigabytes(long bytes)
        {
            if (bytes <= 0) return 1;
            var gigabytes = (int)Math.Round((double)bytes / BytesPerGigabyte, MidpointRounding.AwayFromZero);
            return Math.Min(Math.Max(gigabytes, 1), 1024);
        }

        private static int SafeDays(int hours)
        {
            if (hours <= 0) return 7;
            var days = (int)Math.Round(hours / 24.0, MidpointRounding.AwayFromZero);
            return Math.Min(Math.Max(days, 1), 365);
        }

        private static int SafeConcurrency(int value)
        {
            if (value <= 0) return 2;
            return Math.Min(Math.Max(value, 1), 4);
        }

        private static string SelectedAutoCacheMode(ComboBox box)
        {
            if (box.SelectedItem == null) return FileTransferModes.Small;
            var pair = (KeyValuePair<string, string>)box.SelectedItem;
            return FileTransferModes.Normalize(pair.Key);
        }

        private static List<string> ParseLines(string text)
        {
            var list = new List<string>();
            if (string.IsNullOrWhiteSpace(text)) return list;
            foreach (var raw in text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n'))
            {
                var line = raw.Trim();
                if (line.Length == 0) continue;
                if (!list.Contains(line, StringComparer.OrdinalIgnoreCase)) list.Add(line);
            }
            return list;
        }

        private void ApplyDraft()
        {
            settings.FileTransferDiscoveryEnabled = discoveryEnabled.Checked;
        }

        private void ApplyAll()
        {
            settings.FileTransferAutoCacheMode = SelectedAutoCacheMode(autoCacheMode);
            settings.FileTransferAutoCacheMaxBytes = (long)autoCacheMegabytes.Value * BytesPerMegabyte;
            settings.FileTransferMaxConcurrentTransfers = (int)concurrency.Value;
            settings.FileTransferCacheMaxBytes = (long)cacheGigabytes.Value * BytesPerGigabyte;
            settings.FileTransferRetentionHours = (int)retentionDays.Value * 24;
            settings.FileTransferCacheDirectory = (cacheDirectory.Text ?? string.Empty).Trim();
            settings.FileTransferSkipHiddenFiles = skipHidden.Checked;
            settings.FileTransferSkipSystemFiles = skipSystem.Checked;
            settings.FileTransferBlockedExtensions = ParseLines(blockedExtensions.Text);
            settings.FileTransferExcludedDirectories = ParseLines(excludedDirectories.Text);
            settings.FileTransferAllowUnpairedOffers = allowUnpaired.Checked;
            settings.FileTransferDiscoveryEnabled = discoveryEnabled.Checked;
            if (applySettings != null) applySettings();
        }

        private void BrowseCacheFolder()
        {
            using (var dialog = new FolderBrowserDialog())
            {
                dialog.Description = Localization.T("Choose the folder for received files");
                dialog.ShowNewFolderButton = true;
                var current = (cacheDirectory.Text ?? string.Empty).Trim();
                if (current.Length > 0 && Directory.Exists(current)) dialog.SelectedPath = current;
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                cacheDirectory.Text = dialog.SelectedPath;
            }
        }

        private void CleanCache()
        {
            if (service == null)
            {
                MessageBox.Show(this, Localization.T("File transfer is unavailable in this session."), Localization.T("Paxclip Advanced Settings"), MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            var removed = service.ClearCache();
            MessageBox.Show(this, Localization.T("Cleaned up {0} bytes of cache that were no longer needed.", removed),
                Localization.T("Paxclip Advanced Settings"), MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        private void ClearPendingParts()
        {
            if (service == null)
            {
                MessageBox.Show(this, Localization.T("File transfer is unavailable in this session."), Localization.T("Paxclip Advanced Settings"), MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            var removed = service.RemovePendingParts();
            MessageBox.Show(this, Localization.T("Removed {0} unfinished transfer part(s).", removed),
                Localization.T("Paxclip Advanced Settings"), MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }
}