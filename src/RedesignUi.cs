using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// Quiet, low-saturation palette shared by the redesigned main-window views (Devices, Transfers,
    /// Settings). Kept in one place so the three views look like one product.
    /// </summary>
    internal static class RedesignTheme
    {
        public static readonly Color Background = Color.FromArgb(242, 244, 241);
        public static readonly Color Surface = Color.White;
        public static readonly Color SurfaceMuted = Color.FromArgb(247, 249, 246);
        public static readonly Color Ink = Color.FromArgb(29, 39, 35);
        public static readonly Color InkSecondary = Color.FromArgb(85, 97, 91);
        public static readonly Color InkMuted = Color.FromArgb(138, 148, 142);
        public static readonly Color Line = Color.FromArgb(227, 232, 227);
        public static readonly Color Accent = Color.FromArgb(63, 111, 95);
        public static readonly Color AccentStrong = Color.FromArgb(51, 92, 78);
        public static readonly Color AccentSoft = Color.FromArgb(230, 240, 236);
        public static readonly Color Warning = Color.FromArgb(154, 100, 24);
        public static readonly Color WarningSoft = Color.FromArgb(250, 241, 225);
        public static readonly Color Danger = Color.FromArgb(164, 73, 61);
        public static readonly Color DangerSoft = Color.FromArgb(248, 234, 231);
        public static readonly Color Online = Color.FromArgb(63, 154, 106);
        public static readonly Color Offline = Color.FromArgb(185, 193, 188);

        public static GraphicsPath RoundedPath(Rectangle bounds, int radius)
        {
            var path = new GraphicsPath();
            if (bounds.Width <= 0 || bounds.Height <= 0)
            {
                path.AddRectangle(new Rectangle(bounds.X, bounds.Y, Math.Max(1, bounds.Width), Math.Max(1, bounds.Height)));
                return path;
            }
            var d = Math.Max(1, radius * 2);
            if (d > bounds.Width) d = bounds.Width;
            if (d > bounds.Height) d = bounds.Height;
            path.AddArc(bounds.X, bounds.Y, d, d, 180, 90);
            path.AddArc(bounds.Right - d, bounds.Y, d, d, 270, 90);
            path.AddArc(bounds.Right - d, bounds.Bottom - d, d, d, 0, 90);
            path.AddArc(bounds.X, bounds.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        public static Button PrimaryButton(string englishText)
        {
            return MakeButton(englishText, Accent, Color.White, Accent, AccentStrong);
        }

        public static Button SecondaryButton(string englishText)
        {
            return MakeButton(englishText, Surface, Ink, Line, Color.FromArgb(238, 242, 238));
        }

        public static Button GhostDangerButton(string englishText)
        {
            return MakeButton(englishText, Surface, Danger, Surface, DangerSoft);
        }

        private static Button MakeButton(string englishText, Color back, Color fore, Color border, Color hover)
        {
            var button = new Button
            {
                Text = Localization.T(englishText),
                AccessibleName = Localization.T(englishText),
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowAndShrink,
                MinimumSize = new Size(0, 30),
                Padding = new Padding(10, 4, 10, 4),
                Margin = new Padding(0, 0, 6, 0),
                FlatStyle = FlatStyle.Flat,
                UseVisualStyleBackColor = false,
                BackColor = back,
                ForeColor = fore,
                Cursor = Cursors.Hand,
                TabStop = true
            };
            button.FlatAppearance.BorderSize = 1;
            button.FlatAppearance.BorderColor = border;
            button.FlatAppearance.MouseOverBackColor = hover;
            button.FlatAppearance.MouseDownBackColor = hover;
            return button;
        }

        public static Label TitleLabel(string englishText, float size, bool bold)
        {
            return new Label
            {
                Text = Localization.T(englishText),
                AutoSize = true,
                Font = new Font("Microsoft YaHei UI", size, bold ? FontStyle.Bold : FontStyle.Regular),
                ForeColor = Ink,
                Margin = new Padding(0, 0, 0, 2)
            };
        }

        public static Label BodyLabel(string englishText)
        {
            return new Label
            {
                Text = Localization.T(englishText),
                AutoSize = true,
                ForeColor = InkSecondary,
                Margin = new Padding(0, 0, 0, 0)
            };
        }

        public static Label MutedLabel(string englishText)
        {
            return new Label
            {
                Text = Localization.T(englishText),
                AutoSize = true,
                ForeColor = InkMuted,
                Margin = new Padding(0, 0, 0, 0)
            };
        }
    }

    /// <summary>Small rounded on/off switch used by the redesigned settings views.</summary>
    internal sealed class ToggleSwitch : Control
    {
        private bool checkedState;

        public event EventHandler CheckedChanged;

        public ToggleSwitch()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                     ControlStyles.UserPaint | ControlStyles.ResizeRedraw | ControlStyles.Selectable |
                     ControlStyles.SupportsTransparentBackColor, true);
            Size = new Size(44, 24);
            Cursor = Cursors.Hand;
            TabStop = true;
            BackColor = Color.Transparent;
            AccessibleRole = AccessibleRole.CheckButton;
        }

        public bool Checked
        {
            get { return checkedState; }
            set
            {
                if (checkedState == value) return;
                checkedState = value;
                Invalidate();
                var handler = CheckedChanged;
                if (handler != null) handler(this, EventArgs.Empty);
            }
        }

        protected override void OnClick(EventArgs e)
        {
            base.OnClick(e);
            if (!Enabled) return;
            Focus();
            Checked = !Checked;
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Space)
            {
                if (Enabled) Checked = !Checked;
                e.Handled = true;
                return;
            }
            base.OnKeyDown(e);
        }

        protected override void OnGotFocus(EventArgs e)
        {
            base.OnGotFocus(e);
            Invalidate();
        }

        protected override void OnLostFocus(EventArgs e)
        {
            base.OnLostFocus(e);
            Invalidate();
        }

        protected override void OnEnabledChanged(EventArgs e)
        {
            base.OnEnabledChanged(e);
            Invalidate();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            var track = new Rectangle(0, 0, Math.Max(1, Width - 1), Math.Max(1, Height - 1));
            var trackColor = !Enabled
                ? Color.FromArgb(226, 231, 227)
                : (checkedState ? RedesignTheme.Accent : Color.FromArgb(207, 215, 210));
            using (var path = RedesignTheme.RoundedPath(track, track.Height / 2))
            using (var brush = new SolidBrush(trackColor))
            {
                e.Graphics.FillPath(brush, path);
            }
            var knob = Math.Max(10, Height - 6);
            var knobX = checkedState ? Width - knob - 3 : 3;
            using (var brush = new SolidBrush(Enabled ? Color.White : Color.FromArgb(246, 248, 246)))
            {
                e.Graphics.FillEllipse(brush, knobX, 3, knob, knob);
            }
            if (Focused)
            {
                using (var pen = new Pen(RedesignTheme.Accent) { DashStyle = DashStyle.Dot })
                {
                    e.Graphics.DrawRectangle(pen, 0, 0, Width - 1, Height - 1);
                }
            }
        }
    }

    /// <summary>White card with a soft rounded outline, used by the redesigned views.</summary>
    internal sealed class RoundedCard : Panel
    {
        public int Radius = 14;
        public Color FillColor = RedesignTheme.Surface;
        public Color OutlineColor = RedesignTheme.Line;

        public RoundedCard()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                     ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            BackColor = FillColor;
        }

        protected override void OnResize(EventArgs eventargs)
        {
            base.OnResize(eventargs);
            UpdateRegion();
        }

        private void UpdateRegion()
        {
            if (Width <= 0 || Height <= 0) return;
            using (var path = RedesignTheme.RoundedPath(new Rectangle(0, 0, Width, Height), Radius))
            {
                var previous = Region;
                Region = new Region(path);
                if (previous != null) previous.Dispose();
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (var path = RedesignTheme.RoundedPath(new Rectangle(0, 0, Math.Max(1, Width - 1), Math.Max(1, Height - 1)), Radius))
            using (var fill = new SolidBrush(FillColor))
            using (var pen = new Pen(OutlineColor))
            {
                e.Graphics.FillPath(fill, path);
                e.Graphics.DrawPath(pen, path);
            }
        }
    }
}