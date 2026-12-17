using System;
using System.Drawing;
using System.IO;
using System.Media;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// The dialog shown when another device offers files (ADR-002). Three answers, and the default is
    /// Decline: a stray Enter press must not write anything to disk.
    /// </summary>
    internal sealed class FileTransferOfferForm : Form
    {
        private readonly FileTransferOffer offer;
        private readonly FileTransferPeerInfo peer;
        private readonly FileTransferPendingPartRecord previous;
        private readonly Timer countdownTimer;
        private readonly Label countdownLabel;
        private int secondsLeft;

        public FileTransferOfferDialogResult Decision { get; private set; }

        public FileTransferOfferForm(FileTransferOffer offer, FileTransferPeerInfo peer, int seconds, FileTransferPendingPartRecord previous)
        {
            if (offer == null) throw new ArgumentNullException("offer");
            this.offer = offer;
            this.peer = peer ?? new FileTransferPeerInfo();
            this.previous = previous;
            secondsLeft = Math.Max(5, seconds);
            Decision = new FileTransferOfferDialogResult();

            Text = Localization.T("Paxclip Direct Send");
            StartPosition = FormStartPosition.CenterScreen;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MinimizeBox = false;
            MaximizeBox = false;
            ShowInTaskbar = true;
            TopMost = true;
            Width = 620;
            Height = 400;
            KeyPreview = true;

            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(16) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            var header = new Label
            {
                Text = Localization.T("Incoming file send"),
                AutoSize = true,
                Font = new Font(FontFamily.GenericSansSerif, 13f, FontStyle.Bold),
                Margin = new Padding(0, 0, 0, 10)
            };
            layout.Controls.Add(header, 0, 0);

            var name = string.IsNullOrEmpty(peer.DeviceName) ? "Paxclip device" : peer.DeviceName;
            var address = string.IsNullOrEmpty(peer.Address) ? Localization.T("unknown address") : peer.Address;
            var pin = string.IsNullOrEmpty(peer.CertificatePin) ? "unavailable" : peer.CertificatePin;
            var shortPin = pin.Length > 8 ? pin.Substring(0, 8) : pin;
            var top = offer.TopLevel == null || offer.TopLevel.Count == 0
                ? offer.RootName
                : string.Join(", ", offer.TopLevel.ToArray());

            var body =
                Localization.T("{0} ({1}) wants to send files to this device.", name, address) + " " +
                Localization.T("The name is what the sender reports about itself.") +
                "\r\n\r\n" +
                Localization.T("Certificate {0}", shortPin) + "\r\n" +
                Localization.T("Top level: {0}", top) + "\r\n" +
                Localization.T("Items: {0}", offer.DescribeCount()) + "\r\n" +
                Localization.T("Size: {0}", offer.DescribeSize()) +
                (peer.Paired ? string.Empty : "\r\n\r\n" + Localization.T("This device is not paired yet.")) +
                (previous == null
                    ? string.Empty
                    : "\r\n\r\n" + Localization.T("An earlier attempt stopped at {0}. Save there to continue, or pick another folder to start over.", previous.RootPath));

            var details = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(560, 0),
                Text = body,
                AccessibleName = "Incoming file send details"
            };
            layout.Controls.Add(details, 0, 1);

            countdownLabel = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(560, 0),
                Margin = new Padding(0, 12, 0, 8),
                Text = CountdownText(secondsLeft)
            };
            layout.Controls.Add(countdownLabel, 0, 2);

            var saveAndOpen = new Button { Text = Localization.T("&Save and open folder"), AutoSize = true };
            saveAndOpen.AccessibleName = "Save the files and open the folder afterwards";
            saveAndOpen.Click += delegate { Accept(true); };
            var save = new Button { Text = Localization.T("&Save"), AutoSize = true };
            save.AccessibleName = "Save the files";
            save.Click += delegate { Accept(false); };
            var decline = new Button { Text = Localization.T("&Decline"), AutoSize = true, DialogResult = DialogResult.Cancel };
            decline.AccessibleName = "Decline this send";

            var buttons = new FlowLayoutPanel
            {
                AutoSize = true,
                Dock = DockStyle.Bottom,
                FlowDirection = FlowDirection.RightToLeft
            };
            buttons.Controls.Add(saveAndOpen);
            buttons.Controls.Add(save);
            buttons.Controls.Add(decline);
            layout.Controls.Add(buttons, 0, 3);

            Controls.Add(layout);
            // Enter activates Decline, never a save button: the safe answer is the default one.
            AcceptButton = decline;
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

        private void Accept(bool openFolder)
        {
            var folder = PickDestination();
            if (string.IsNullOrEmpty(folder)) return; // the user backed out of the picker
            Decision.Accepted = true;
            Decision.OpenFolder = openFolder;
            Decision.DestinationDirectory = folder;
            DialogResult = DialogResult.OK;
            Close();
        }

        /// <summary>
        /// Asks where to save. A different folder than the recorded unfinished attempt is confirmed
        /// first: those part files are not reused and only go away with the retention sweep (ADR-010).
        /// </summary>
        private string PickDestination()
        {
            while (true)
            {
                var folder = AskForFolder();
                if (string.IsNullOrEmpty(folder)) return null;
                if (previous == null || FileTransferOfferReceiver.SameDirectory(previous.RootPath, folder)) return folder;

                var answer = MessageBox.Show(this,
                    Localization.T("The earlier unfinished parts stay at {0}.", previous.RootPath) + "\r\n\r\n" +
                    Localization.T("Saving to another folder starts a new send; those parts are cleaned up after the retention window. Continue?"),
                    Localization.T("Paxclip Direct Send"), MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                    MessageBoxDefaultButton.Button2);
                if (answer == DialogResult.Yes) return folder;
            }
        }

        private string AskForFolder()
        {
            if (offer.IsSingleRoot)
            {
                using (var picker = new FolderBrowserDialog())
                {
                    picker.Description = Localization.T("Choose where to save {0}", offer.RootName);
                    picker.ShowNewFolderButton = true;
                    return picker.ShowDialog(this) == DialogResult.OK ? picker.SelectedPath : null;
                }
            }
            using (var picker = new SaveFileDialog())
            {
                picker.Title = Localization.T("Choose where to save {0}", offer.RootName);
                picker.FileName = string.IsNullOrEmpty(offer.RootName) ? Localization.T("Paxclip files") : offer.RootName;
                picker.OverwritePrompt = false; // the writer never overwrites; it picks the next free name
                if (picker.ShowDialog(this) != DialogResult.OK) return null;
                var folder = Path.GetDirectoryName(picker.FileName);
                return string.IsNullOrEmpty(folder) ? null : folder;
            }
        }

        private void Tick()
        {
            secondsLeft--;
            if (secondsLeft <= 0)
            {
                countdownTimer.Stop();
                Decision.Accepted = false;
                Decision.Reason = "offer_expired";
                DialogResult = DialogResult.Cancel;
                Close();
                return;
            }
            countdownLabel.Text = CountdownText(secondsLeft);
        }

        private static string CountdownText(int seconds)
        {
            return Localization.T("This send will be declined automatically in {0} seconds.", seconds);
        }
    }

    internal sealed class FileTransferOfferDialogResult
    {
        public bool Accepted;
        public bool OpenFolder;
        public string DestinationDirectory = string.Empty;
        public string Reason = "user_declined";
    }

    /// <summary>
    /// Bridges the receiving session (background thread) to the dialog (UI thread) and keeps the
    /// answer in the shape the session expects.
    /// </summary>
    internal sealed class FileTransferOfferApprover : IFileTransferOfferApprover
    {
        private readonly Control invoker;
        private readonly Action<string, Exception> log;

        public FileTransferOfferApprover(Control invoker, Action<string, Exception> log)
        {
            this.invoker = invoker;
            this.log = log;
        }

        public FileTransferOfferDecision Ask(FileTransferOffer offer, FileTransferPeerInfo peer, FileTransferPendingPartRecord previous)
        {
            var decision = new FileTransferOfferDecision();
            decision.Accepted = false;
            decision.Reason = "user_declined";
            decision.Message = Localization.T("The other person declined this transfer.");
            if (invoker == null || !invoker.IsHandleCreated) return decision;

            try
            {
                var shown = invoker.Invoke(new Func<FileTransferOfferDialogResult>(delegate
                {
                    using (var form = new FileTransferOfferForm(offer, peer, FileTransferProtocol.OfferTtlMilliseconds / 1000, previous))
                    {
                        form.ShowDialog(invoker);
                        var result = form.Decision;
                        if (result.Accepted) return result;
                        result.Reason = string.IsNullOrEmpty(result.Reason) ? "user_declined" : result.Reason;
                        return result;
                    }
                })) as FileTransferOfferDialogResult;
                if (shown == null) return decision;
                decision.Accepted = shown.Accepted;
                decision.OpenFolder = shown.OpenFolder;
                decision.DestinationDirectory = shown.DestinationDirectory ?? string.Empty;
                if (!shown.Accepted)
                {
                    decision.Reason = string.IsNullOrEmpty(shown.Reason) ? "user_declined" : shown.Reason;
                    decision.Message = decision.Reason == "offer_expired"
                        ? Localization.T("Nobody answered this offer in time.")
                        : Localization.T("The other person declined this transfer.");
                }
                return decision;
            }
            catch (Exception ex)
            {
                if (!(ex is InvalidOperationException || ex is System.Threading.ThreadAbortException || ex is ObjectDisposedException))
                {
                    throw;
                }
                if (log != null) log("Paxclip could not show a direct-send offer.", ex);
                return decision;
            }
        }
    }

    /// <summary>
    /// The one-time explanation shown the first time an unpaired device is allowed to offer files
    /// (ADR-012.1). It never turns the setting on by itself.
    /// </summary>
    internal sealed class FileTransferUnpairedHintForm : Form
    {
        public bool OpenSettings { get; private set; }

        public FileTransferUnpairedHintForm()
        {
            Text = Localization.T("Paxclip Direct Send");
            StartPosition = FormStartPosition.CenterParent;
            Icon = ClipmanApplicationContext.GetApplicationIcon();
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MinimizeBox = false;
            MaximizeBox = false;
            ShowInTaskbar = false;
            Width = 560;
            Height = 250;
            KeyPreview = true;

            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(16) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            var body = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(500, 0),
                Dock = DockStyle.Fill,
                Text = Localization.T("Devices that are not paired can now offer files to this device.") +
                       "\r\n\r\n" +
                       Localization.T("Every offer still asks before anything is written, and an unpaired device is never added to the paired list. Turn this off in File transfer settings if you do not want it."),
                AccessibleName = "Unpaired direct send explanation"
            };
            layout.Controls.Add(body, 0, 0);

            var gotIt = new Button { Text = Localization.T("&Got it"), AutoSize = true, DialogResult = DialogResult.OK };
            var settingsButton = new Button { Text = Localization.T("&Open settings"), AutoSize = true };
            settingsButton.Click += delegate
            {
                OpenSettings = true;
                DialogResult = DialogResult.OK;
                Close();
            };
            var buttons = new FlowLayoutPanel
            {
                AutoSize = true,
                Dock = DockStyle.Bottom,
                FlowDirection = FlowDirection.RightToLeft
            };
            buttons.Controls.Add(settingsButton);
            buttons.Controls.Add(gotIt);
            layout.Controls.Add(buttons, 0, 1);

            Controls.Add(layout);
            AcceptButton = gotIt;
            CancelButton = gotIt;
            ActiveControl = gotIt;
            ContextHelp.Prepare(this, true);
        }
    }
}
