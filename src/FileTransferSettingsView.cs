using System;
using System.Drawing;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// The redesigned Settings page. Only the five decisions a normal person makes are on the
    /// surface; the other fifteen options live behind "Open advanced settings" (the old page had
    /// twenty-one controls). Every control writes straight into the shared AppSettings instance and
    /// asks the host to save and re-apply. Card heights are measured from the rendered text so the
    /// page keeps working in every language and at every window width.
    /// </summary>
    internal sealed class FileTransferSettingsView : UserControl
    {
        private const int CardPadLeft = 18;
        private const int CardPadRight = 18;
        private const int CardPadTop = 14;
        private const int CardPadBottom = 16;

        private readonly AppSettings settings;
        private readonly Action persist;
        private readonly Action showAllPreferences;

        private readonly Panel scroll;
        private readonly FlowLayoutPanel stack;
        private readonly RoundedCard banner;
        private readonly Label bannerText;
        private readonly RoundedCard masterCard;
        private readonly RoundedCard receiveCard;
        private readonly RoundedCard scopeCard;
        private readonly RoundedCard advancedCard;
        private readonly RoundedCard otherCard;
        private readonly ToggleSwitch masterSwitch;

        private readonly Label masterTitle;
        private readonly Label masterDesc;
        private readonly Label masterState;

        private readonly Label receiveTitle;
        private readonly Label receiveDesc;
        private readonly RadioButton radioInbox;
        private readonly Label inboxDesc;
        private readonly RadioButton radioClipboard;
        private readonly Label clipboardDesc;
        private readonly Panel autoReceiveRow;
        private readonly Label autoReceiveLabel;
        private readonly ToggleSwitch autoReceiveSwitch;
        private readonly Label autoReceiveDesc;
        private readonly Panel syncTextRow;
        private readonly Label syncTextLabel;
        private readonly ToggleSwitch syncTextSwitch;
        private readonly Label syncTextDesc;

        private readonly Label scopeTitle;
        private readonly Label scopeDesc;
        private readonly RadioButton radioPreferred;
        private readonly Label preferredDesc;
        private readonly RadioButton radioAll;
        private readonly Label allDesc;

        private readonly Label advancedTitle;
        private readonly Label advancedDesc;
        private readonly Button advancedButton;

        private readonly Label otherTitle;
        private readonly Label otherDesc;
        private readonly Button otherButton;

        private readonly Label footnote;
        private bool loading;
        private bool layingOut;

        public FileTransferSettingsView(AppSettings settings, FileTransferService service, Action persist, Action showAllPreferences)
        {
            this.settings = settings ?? new AppSettings();
            this.persist = persist;
            this.showAllPreferences = showAllPreferences;

            BackColor = RedesignTheme.Background;
            Dock = DockStyle.Fill;
            Font = new Font("Microsoft YaHei UI", 9f, FontStyle.Regular);

            scroll = new Panel { Dock = DockStyle.Fill, AutoScroll = true, BackColor = RedesignTheme.Background, Padding = new Padding(28, 20, 28, 18) };
            stack = new FlowLayoutPanel
            {
                FlowDirection = FlowDirection.TopDown,
                WrapContents = false,
                AutoScroll = false,
                BackColor = RedesignTheme.Background,
                Location = new Point(28, 20),
                Width = 700
            };
            scroll.Controls.Add(stack);
            scroll.Resize += delegate { Relayout(); };
            Controls.Add(scroll);

            var title = RedesignTheme.TitleLabel("Settings", 16.5f, true);
            title.Margin = new Padding(0, 0, 0, 2);
            stack.Controls.Add(title);

            var subtitle = new Label
            {
                Text = Localization.T("Only the choices you make day to day live here. Everything else keeps a sensible default and stays behind advanced settings."),
                AutoSize = true,
                MaximumSize = new Size(820, 0),
                ForeColor = RedesignTheme.InkSecondary,
                Margin = new Padding(0, 0, 0, 14)
            };
            stack.Controls.Add(subtitle);

            // ----- Banner shown while the master switch is off -----
            banner = new RoundedCard
            {
                Height = 42,
                Width = 700,
                Margin = new Padding(0, 0, 0, 12),
                FillColor = RedesignTheme.WarningSoft,
                OutlineColor = Color.FromArgb(226, 201, 162),
                BackColor = RedesignTheme.WarningSoft
            };
            bannerText = new Label
            {
                AutoSize = false,
                TextAlign = ContentAlignment.MiddleLeft,
                ForeColor = RedesignTheme.Warning,
                Text = Localization.T("Cross-device transfer is off. Turn it on to be found, paired and able to exchange files.")
            };
            banner.Controls.Add(bannerText);
            stack.Controls.Add(banner);

            // ----- 1. Master switch -----
            masterCard = NewCard();
            masterTitle = AddCardLabel(masterCard, "Cross-device transfer", TitleFont(), RedesignTheme.Ink);
            masterDesc = AddCardLabel(masterCard, "Send and receive files with paired devices on the same Wi‑Fi. While this is off, nothing is heard, sent or received.", null, RedesignTheme.InkSecondary);
            masterSwitch = new ToggleSwitch { AccessibleName = Localization.T("Cross-device transfer") };
            masterState = new Label { AutoSize = false, ForeColor = RedesignTheme.InkSecondary, TextAlign = ContentAlignment.MiddleRight, Text = Localization.T("On") };
            masterCard.Controls.Add(masterSwitch);
            masterCard.Controls.Add(masterState);
            masterSwitch.CheckedChanged += delegate
            {
                if (loading) return;
                settings.FileTransferEnabled = masterSwitch.Checked;
                Commit();
            };
            stack.Controls.Add(masterCard);

            // ----- 2. Receive and paste -----
            stack.Controls.Add(NewSectionLabel("Receive and paste"));
            receiveCard = NewCard();

            receiveTitle = AddCardLabel(receiveCard, "When a file arrives", TitleFont(), RedesignTheme.Ink);
            receiveDesc = AddCardLabel(receiveCard, "Most of the time keeping it in the Inbox is safest: nothing you copied gets replaced without asking.", null, RedesignTheme.InkSecondary);

            radioInbox = NewRadio(receiveCard, "Keep it in the Inbox until I choose to paste", RedesignTheme.Ink);
            inboxDesc = AddCardLabel(receiveCard, "Checked files wait in Paxclip's own cache. Open Transfers and choose Copy to clipboard when you want them.", null, RedesignTheme.InkMuted);

            radioClipboard = NewRadio(receiveCard, "Put it on the clipboard right away", RedesignTheme.Ink);
            clipboardDesc = AddCardLabel(receiveCard, "Only fills the clipboard if you did not copy anything else while the file was on its way; otherwise the file stays in the Inbox.", null, RedesignTheme.InkMuted);

            autoReceiveSwitch = new ToggleSwitch { AccessibleName = Localization.T("Receive files automatically from paired devices") };
            autoReceiveRow = new Panel { BackColor = Color.Transparent };
            autoReceiveLabel = NewSwitchLabel("Receive files automatically from paired devices");
            autoReceiveRow.Controls.Add(autoReceiveLabel);
            autoReceiveRow.Controls.Add(autoReceiveSwitch);
            receiveCard.Controls.Add(autoReceiveRow);
            autoReceiveDesc = AddCardLabel(receiveCard, "When off, files offered by paired devices are declined; you can still download them from the Inbox manually.", null, RedesignTheme.InkSecondary);

            syncTextSwitch = new ToggleSwitch { AccessibleName = Localization.T("Also sync the text I copy") };
            syncTextRow = new Panel { BackColor = Color.Transparent };
            syncTextLabel = NewSwitchLabel("Also sync the text I copy");
            syncTextRow.Controls.Add(syncTextLabel);
            syncTextRow.Controls.Add(syncTextSwitch);
            receiveCard.Controls.Add(syncTextRow);
            syncTextDesc = AddCardLabel(receiveCard, "Copied text goes straight into the other device's clipboard without becoming a file. Passwords and keys are never sent.", null, RedesignTheme.InkSecondary);

            radioInbox.CheckedChanged += delegate
            {
                if (loading || !radioInbox.Checked) return;
                settings.FileTransferPublishToClipboard = false;
                Commit();
            };
            radioClipboard.CheckedChanged += delegate
            {
                if (loading || !radioClipboard.Checked) return;
                settings.FileTransferPublishToClipboard = true;
                Commit();
            };
            autoReceiveSwitch.CheckedChanged += delegate
            {
                if (loading) return;
                settings.FileTransferAutoReceive = autoReceiveSwitch.Checked;
                Commit();
            };
            syncTextSwitch.CheckedChanged += delegate
            {
                if (loading) return;
                settings.FileTransferSyncText = syncTextSwitch.Checked;
                Commit();
            };
            stack.Controls.Add(receiveCard);

            // ----- 3. Send scope -----
            stack.Controls.Add(NewSectionLabel("Who gets the files I copy"));
            scopeCard = NewCard();

            scopeTitle = AddCardLabel(scopeCard, "When I copy files", TitleFont(), RedesignTheme.Ink);
            scopeDesc = AddCardLabel(scopeCard, "With only one paired device both choices do the same thing.", null, RedesignTheme.InkSecondary);

            radioPreferred = NewRadio(scopeCard, "Send only to the preferred device", RedesignTheme.Ink);
            preferredDesc = AddCardLabel(scopeCard, "Saves network and disk space. Pick the preferred device on the Devices page at any time.", null, RedesignTheme.InkMuted);

            radioAll = NewRadio(scopeCard, "Send to every paired device that is online", RedesignTheme.Ink);
            allDesc = AddCardLabel(scopeCard, "Useful when several of your own devices should all stay in sync.", null, RedesignTheme.InkMuted);

            radioPreferred.CheckedChanged += delegate
            {
                if (loading || !radioPreferred.Checked) return;
                settings.FileTransferBroadcastToAll = false;
                Commit();
            };
            radioAll.CheckedChanged += delegate
            {
                if (loading || !radioAll.Checked) return;
                settings.FileTransferBroadcastToAll = true;
                Commit();
            };
            stack.Controls.Add(scopeCard);

            // ----- 4. Advanced (the other 15 options) -----
            stack.Controls.Add(NewSectionLabel("More"));
            advancedCard = NewCard();
            advancedTitle = AddCardLabel(advancedCard, "Advanced transfer settings", TitleFont(), RedesignTheme.Ink);
            advancedDesc = AddCardLabel(advancedCard, "Auto-cache size limit, sending filters, cache folder and limits, retention, concurrency, discovery: 15 options. Defaults suit almost everyone.", null, RedesignTheme.InkSecondary);
            advancedButton = RedesignTheme.PrimaryButton("Open advanced settings");
            advancedButton.Click += delegate
            {
                using (var dialog = new FileTransferAdvancedForm(settings, service, persist))
                {
                    dialog.ShowDialog(FindForm());
                }
                SyncFromSettings();
            };
            advancedCard.Controls.Add(advancedButton);
            stack.Controls.Add(advancedCard);

            // ----- 5. Everything else (hotkeys, storage, startup...) -----
            otherCard = NewCard();
            otherTitle = AddCardLabel(otherCard, "Other Paxclip settings", TitleFont(), RedesignTheme.Ink);
            otherDesc = AddCardLabel(otherCard, "Hotkeys, storage and password, startup and updates, sensitive data, clipboard history.", null, RedesignTheme.InkSecondary);
            otherButton = RedesignTheme.SecondaryButton("Open full settings...");
            otherButton.Click += delegate
            {
                if (showAllPreferences == null) return;
                showAllPreferences();
                SyncFromSettings();
            };
            otherCard.Controls.Add(otherButton);
            stack.Controls.Add(otherCard);

            footnote = new Label
            {
                AutoSize = true,
                MaximumSize = new Size(820, 0),
                ForeColor = RedesignTheme.InkMuted,
                Margin = new Padding(2, 2, 0, 0),
                Text = Localization.T("Simple defaults suit most people. Everything further is one click away under Advanced transfer settings.")
            };
            stack.Controls.Add(footnote);

            ContextHelp.Prepare(this, true);
            SyncFromSettings();
            Relayout();
        }

        private static Font TitleFont()
        {
            return new Font("Microsoft YaHei UI", 10f, FontStyle.Bold);
        }

        private RoundedCard NewCard()
        {
            return new RoundedCard
            {
                Height = 60,
                Width = 700,
                Margin = new Padding(0, 0, 0, 12),
                Padding = new Padding(0),
                BackColor = RedesignTheme.Surface
            };
        }

        private static Label AddCardLabel(Control card, string englishText, Font font, Color foreColor)
        {
            var label = new Label
            {
                Text = Localization.T(englishText),
                AutoSize = false,
                ForeColor = foreColor,
                BackColor = Color.Transparent
            };
            if (font != null) label.Font = font;
            card.Controls.Add(label);
            return label;
        }

        private static RadioButton NewRadio(Control card, string englishText, Color foreColor)
        {
            var radio = new RadioButton
            {
                AutoSize = true,
                ForeColor = foreColor,
                BackColor = Color.Transparent,
                Text = Localization.T(englishText),
                Padding = new Padding(0)
            };
            card.Controls.Add(radio);
            return radio;
        }

        private static Label NewSwitchLabel(string englishText)
        {
            return new Label
            {
                Text = Localization.T(englishText),
                AutoSize = false,
                ForeColor = RedesignTheme.Ink,
                BackColor = Color.Transparent
            };
        }

        private static Label NewSectionLabel(string englishText)
        {
            return new Label
            {
                Text = Localization.T(englishText),
                AutoSize = true,
                ForeColor = RedesignTheme.InkSecondary,
                Font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold),
                Margin = new Padding(2, 2, 0, 8)
            };
        }

        private static int MeasureHeight(string text, Font font, int width)
        {
            if (width < 30) width = 30;
            var measured = TextRenderer.MeasureText(text ?? string.Empty, font, new Size(width, 0), TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl);
            return Math.Max(measured.Height + 2, font.Height + 2);
        }

        /// <summary>Tiny cursor that stacks controls top to bottom inside a card.</summary>
        private sealed class CardCursor
        {
            public RoundedCard Card;
            public int Width;
            public int Y;

            public int ContentWidth
            {
                get { return Math.Max(120, Width - CardPadLeft - CardPadRight); }
            }

            public void PlaceLabel(Label label, int topGap, int bottomGap, int leftIndent, int rightReserve)
            {
                if (label == null) return;
                var available = Math.Max(80, ContentWidth - leftIndent - rightReserve);
                var height = MeasureHeight(label.Text, label.Font, available);
                Y += topGap;
                label.Location = new Point(CardPadLeft + leftIndent, Y);
                label.Size = new Size(available, height);
                Y += height + bottomGap;
            }

            public void PlaceRadio(RadioButton radio, int topGap)
            {
                var available = ContentWidth - 8;
                radio.MaximumSize = new Size(available, 0);
                var pref = radio.GetPreferredSize(new Size(available, 0));
                Y += topGap;
                radio.Location = new Point(CardPadLeft - 2, Y);
                radio.Size = new Size(Math.Min(available, Math.Max(radio.PreferredSize.Width, pref.Width)), Math.Max(pref.Height, radio.Font.Height + 4));
                Y += radio.Height;
            }

            public void PlaceSwitchRow(Panel row, Label label, ToggleSwitch toggle, int topGap, int bottomGap)
            {
                Y += topGap;
                var rowWidth = ContentWidth;
                var textWidth = Math.Max(80, rowWidth - toggle.Width - 14);
                var textHeight = MeasureHeight(label.Text, label.Font, textWidth);
                var rowHeight = Math.Max(32, textHeight + 6);
                row.Location = new Point(CardPadLeft, Y);
                row.Size = new Size(rowWidth, rowHeight);
                label.Location = new Point(0, Math.Max(2, (rowHeight - textHeight) / 2));
                label.Size = new Size(textWidth, textHeight);
                toggle.Location = new Point(Math.Max(0, rowWidth - toggle.Width), Math.Max(2, (rowHeight - toggle.Height) / 2));
                Y += rowHeight + bottomGap;
            }

            public void PlaceActionRow(Label title, Label desc, Button button, int topGap, int bottomGap)
            {
                Y += topGap;
                var btnW = button.PreferredSize.Width;
                var btnH = Math.Max(button.PreferredSize.Height, 30);
                var textWidth = Math.Max(100, Width - CardPadLeft - CardPadRight - btnW - 18);
                var titleH = MeasureHeight(title.Text, title.Font, textWidth);
                var descH = MeasureHeight(desc.Text, desc.Font, textWidth);
                var textH = titleH + 3 + descH;
                var rowH = Math.Max(textH, btnH);
                title.Location = new Point(CardPadLeft, Y);
                title.Size = new Size(textWidth, titleH);
                desc.Location = new Point(CardPadLeft, Y + titleH + 3);
                desc.Size = new Size(textWidth, descH);
                button.Location = new Point(Width - CardPadRight - btnW, Y + Math.Max(0, (rowH - btnH) / 2));
                Y += rowH + bottomGap;
            }
        }

        private void Relayout()
        {
            if (layingOut || masterCard == null) return;
            layingOut = true;
            try
            {
                var width = Math.Max(380, scroll.ClientSize.Width - scroll.Padding.Horizontal - 20);
                stack.SuspendLayout();
                stack.Width = width;
                var cardWidth = Math.Max(340, width - 6);

                banner.Width = cardWidth;
                var bannerInner = Math.Max(120, cardWidth - 28);
                var bannerHeight = Math.Max(42, MeasureHeight(bannerText.Text, bannerText.Font, bannerInner) + 10);
                banner.Height = bannerHeight;
                bannerText.Location = new Point(14, 0);
                bannerText.Size = new Size(bannerInner, bannerHeight);

                masterCard.Width = cardWidth;
                var c1 = Begin(masterCard, cardWidth);
                var toggleW = masterSwitch.Width;
                c1.PlaceLabel(masterTitle, 0, 2, 0, toggleW + 70);
                c1.PlaceLabel(masterDesc, 0, 0, 0, toggleW + 70);
                masterSwitch.Location = new Point(cardWidth - CardPadRight - toggleW, MasterSwitchY());
                masterState.Location = new Point(cardWidth - CardPadRight - toggleW - 44, masterSwitch.Top - 1);
                masterState.Size = new Size(38, masterSwitch.Height + 2);
                End(c1);

                receiveCard.Width = cardWidth;
                var c2 = Begin(receiveCard, cardWidth);
                c2.PlaceLabel(receiveTitle, 0, 3, 0, 0);
                c2.PlaceLabel(receiveDesc, 0, 4, 0, 0);
                c2.PlaceRadio(radioInbox, 6);
                c2.PlaceLabel(inboxDesc, 2, 4, 22, 0);
                c2.PlaceRadio(radioClipboard, 8);
                c2.PlaceLabel(clipboardDesc, 2, 10, 22, 0);
                c2.PlaceSwitchRow(autoReceiveRow, autoReceiveLabel, autoReceiveSwitch, 8, 2);
                c2.PlaceLabel(autoReceiveDesc, 0, 10, 0, 0);
                c2.PlaceSwitchRow(syncTextRow, syncTextLabel, syncTextSwitch, 6, 2);
                c2.PlaceLabel(syncTextDesc, 0, 0, 0, 0);
                End(c2);

                scopeCard.Width = cardWidth;
                var c3 = Begin(scopeCard, cardWidth);
                c3.PlaceLabel(scopeTitle, 0, 3, 0, 0);
                c3.PlaceLabel(scopeDesc, 0, 4, 0, 0);
                c3.PlaceRadio(radioPreferred, 6);
                c3.PlaceLabel(preferredDesc, 2, 6, 22, 0);
                c3.PlaceRadio(radioAll, 6);
                c3.PlaceLabel(allDesc, 2, 0, 22, 0);
                End(c3);

                advancedCard.Width = cardWidth;
                var c4 = Begin(advancedCard, cardWidth);
                c4.PlaceActionRow(advancedTitle, advancedDesc, advancedButton, 0, 0);
                End(c4);

                otherCard.Width = cardWidth;
                var c5 = Begin(otherCard, cardWidth);
                c5.PlaceActionRow(otherTitle, otherDesc, otherButton, 0, 0);
                End(c5);

                // Keep the scrolling canvas tall enough for every child.
                var bottom = 0;
                for (var i = 0; i < stack.Controls.Count; i++)
                {
                    var c = stack.Controls[i];
                    if (c.Bottom > bottom) bottom = c.Bottom;
                }
                stack.Height = bottom + 12;
                stack.ResumeLayout(true);
            }
            finally
            {
                layingOut = false;
            }
        }

        private static CardCursor Begin(RoundedCard card, int width)
        {
            var cursor = new CardCursor { Card = card, Width = width, Y = CardPadTop };
            card.SuspendLayout();
            return cursor;
        }

        private static void End(CardCursor cursor)
        {
            cursor.Card.Height = cursor.Y + CardPadBottom;
            cursor.Card.ResumeLayout(true);
        }

        private int MasterSwitchY()
        {
            // Vertically centre the switch against the title + description block.
            var blockBottom = masterDesc.Bottom;
            var y = (CardPadTop + blockBottom) / 2 - masterSwitch.Height / 2;
            return Math.Max(CardPadTop, y);
        }

        private void SyncFromSettings()
        {
            loading = true;
            try
            {
                masterSwitch.Checked = settings.FileTransferEnabled;
                radioInbox.Checked = !settings.FileTransferPublishToClipboard;
                radioClipboard.Checked = settings.FileTransferPublishToClipboard;
                autoReceiveSwitch.Checked = settings.FileTransferAutoReceive;
                syncTextSwitch.Checked = settings.FileTransferSyncText;
                radioPreferred.Checked = !settings.FileTransferBroadcastToAll;
                radioAll.Checked = settings.FileTransferBroadcastToAll;
            }
            finally
            {
                loading = false;
            }
            UpdateEnabledState();
        }

        private void UpdateEnabledState()
        {
            var on = masterSwitch.Checked;
            banner.Visible = !on;
            receiveCard.Enabled = on;
            scopeCard.Enabled = on;
        }

        private void Commit()
        {
            UpdateEnabledState();
            if (persist != null) persist();
        }
    }
}