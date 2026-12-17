using System;
using System.Drawing;
using System.Media;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// The prompt shown on the device that is being asked to pair. It is only a yes/no question: the
    /// requesting device name, its address and a short certificate fingerprint are shown so the
    /// person can recognise what they are approving.
    /// </summary>
    internal sealed class FileTransferPairRequestForm : Form
    {
        private readonly Timer countdownTimer;
        private readonly Label countdownLabel;
        private int secondsLeft;

        public FileTransferPairRequestForm(FileTransferPairRequest request, int seconds)
        {
            if (request == null) throw new ArgumentNullException("request");
            secondsLeft = Math.Max(5, seconds);

            Text = "Paxclip Pairing Request";
            StartPosition = FormStartPosition.CenterScreen;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MinimizeBox = false;
            MaximizeBox = false;
            ShowInTaskbar = true;
            TopMost = true;
            Width = 590;
            Height = 370;
            KeyPreview = true;

            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(16) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            var header = new Label
            {
                Text = "Pairing request",
                AutoSize = true,
                Font = new Font(FontFamily.GenericSansSerif, 13f, FontStyle.Bold),
                Margin = new Padding(0, 0, 0, 10)
            };
            layout.Controls.Add(header, 0, 0);

            var name = string.IsNullOrEmpty(request.DeviceName) ? "Paxclip device" : request.DeviceName;
            var address = string.IsNullOrEmpty(request.Address) ? Localization.T("unknown address") : request.Address;
            var fingerprint = string.IsNullOrEmpty(request.Fingerprint) ? "unavailable" : request.Fingerprint;
            var body = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(540, 0),
                Text = Localization.T("{0} ({1}) is asking to pair with this device.", name, address) +
                       "\r\n\r\n" +
                       Localization.T("Device fingerprint: {0}", fingerprint) +
                       "\r\n\r\n" +
                       Localization.T("If you approve, the two devices can send copied files to each other on this network.") +
                       " " +
                       Localization.T("Approve only a request you expect; decline anything you did not ask for."),
                AccessibleName = "Pairing request details"
            };
            layout.Controls.Add(body, 0, 1);

            countdownLabel = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(540, 0),
                Margin = new Padding(0, 12, 0, 8),
                Text = CountdownText(secondsLeft)
            };
            layout.Controls.Add(countdownLabel, 0, 2);

            var approve = new Button { Text = "&Approve", AutoSize = true, DialogResult = DialogResult.OK };
            approve.AccessibleName = "Approve the pairing request";
            var decline = new Button { Text = "&Decline", AutoSize = true, DialogResult = DialogResult.Cancel };
            decline.AccessibleName = "Decline the pairing request";
            var buttons = new FlowLayoutPanel
            {
                AutoSize = true,
                Dock = DockStyle.Bottom,
                FlowDirection = FlowDirection.RightToLeft
            };
            buttons.Controls.Add(approve);
            buttons.Controls.Add(decline);
            layout.Controls.Add(buttons, 0, 3);

            Controls.Add(layout);
            CancelButton = decline;
            ActiveControl = decline;
            ContextHelp.Prepare(this, true);

            countdownTimer = new Timer { Interval = 1000 };
            countdownTimer.Tick += delegate { Tick(); };
            Shown += delegate
            {
                try { SystemSounds.Exclamation.Play(); }
                catch (Exception ex)
                {
                    if (!(ex is InvalidOperationException || ex is PlatformNotSupportedException)) throw;
                }
                Activate();
                decline.Focus();
                countdownTimer.Start();
            };
            FormClosed += delegate
            {
                countdownTimer.Stop();
                countdownTimer.Dispose();
            };
        }

        private void Tick()
        {
            secondsLeft--;
            if (secondsLeft <= 0)
            {
                countdownTimer.Stop();
                DialogResult = DialogResult.Cancel;
                Close();
                return;
            }
            countdownLabel.Text = CountdownText(secondsLeft);
        }

        private static string CountdownText(int seconds)
        {
            return Localization.T("This request will be declined automatically in {0} seconds.", seconds);
        }
    }
}
