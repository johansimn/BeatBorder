using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Linq;
using System.Numerics;
using System.Windows.Forms;
using Microsoft.Win32;

namespace BeatBorder;

/// Colours, fonts and drawing shared by BeatBorder's windows and menu. Sizes are 96-dpi pixels (Mac
/// points) times the window's DPI scale; fonts are pixel-sized so the layout math stays exact.
static class Ui
{
    public static readonly Color Background = Color.FromArgb(28, 28, 32);
    public static readonly Color Card = Color.FromArgb(42, 42, 48);
    public static readonly Color Divider = Color.FromArgb(60, 60, 68);
    public static readonly Color Text = Color.FromArgb(236, 236, 242);
    public static readonly Color Secondary = Color.FromArgb(160, 160, 172);
    public static readonly Color Tertiary = Color.FromArgb(118, 118, 130);
    public static readonly Color Control = Color.FromArgb(58, 58, 66);
    public static readonly Color Accent = Color.FromArgb(124, 92, 255);
    public static readonly Color Orange = Color.FromArgb(255, 159, 10);
    public static readonly Color Green = Color.FromArgb(48, 209, 88);

    public static Font Font(float px, float scale, FontStyle style = FontStyle.Regular) =>
        new("Segoe UI", Math.Max(px * scale, 1), style, GraphicsUnit.Pixel);

    public static Font Semibold(float px, float scale) =>
        new("Segoe UI Semibold", Math.Max(px * scale, 1), FontStyle.Regular, GraphicsUnit.Pixel);

    public static int S(int v, float scale) => (int)MathF.Round(v * scale);

    public static Color FromVector(Vector3 c, int alpha = 255) => Color.FromArgb(alpha,
        (int)MathF.Round(Math.Clamp(c.X, 0, 1) * 255), (int)MathF.Round(Math.Clamp(c.Y, 0, 1) * 255), (int)MathF.Round(Math.Clamp(c.Z, 0, 1) * 255));

    public static Color Blend(Color a, Color b, float t) => Color.FromArgb(
        (int)MathF.Round(a.R + (b.R - a.R) * t), (int)MathF.Round(a.G + (b.G - a.G) * t), (int)MathF.Round(a.B + (b.B - a.B) * t));

    public static GraphicsPath Rounded(RectangleF r, float radius)
    {
        var p = new GraphicsPath();
        float d = Math.Min(radius * 2, Math.Min(r.Width, r.Height));
        if (d <= 0.5f) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    /// A 26 × 12 capsule with the colours as a left-to-right gradient (the Mac's menu and Settings swatch).
    public static Bitmap? Swatch(Vector3[] colors, float scale)
    {
        if (colors.Length == 0) return null;
        int w = Math.Max(1, S(26, scale)), h = Math.Max(1, S(12, scale));
        var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float inset = 0.5f * scale;
        var rect = new RectangleF(inset, inset, w - 2 * inset, h - 2 * inset);
        using var path = Rounded(rect, rect.Height / 2);
        var cols = colors.Length == 1 ? new[] { colors[0], colors[0] } : colors;
        using (var brush = new LinearGradientBrush(new PointF(rect.Left - 1, 0), new PointF(rect.Right + 1, 0), FromVector(cols[0]), FromVector(cols[^1])))
        {
            brush.InterpolationColors = new ColorBlend
            {
                Colors = cols.Select(c => FromVector(c)).ToArray(),
                Positions = Enumerable.Range(0, cols.Length).Select(i => (float)i / (cols.Length - 1)).ToArray(),
            };
            g.FillPath(brush, path);
        }
        using var pen = new Pen(Color.FromArgb(38, 0, 0, 0), Math.Max(0.5f * scale, 1));
        g.DrawPath(pen, path);
        return bmp;
    }

    /// The artwork clipped to a rounded square (menu: 34 px with 6 px corners).
    public static Bitmap RoundedImage(Image art, int size, float radius)
    {
        var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        using var path = Rounded(new RectangleF(0, 0, size, size), radius);
        using var scaled = new Bitmap(art, size, size);
        using var brush = new TextureBrush(scaled);
        g.FillPath(brush, path);
        return bmp;
    }

    public static void Open(string target)
    {
        try { Process.Start(new ProcessStartInfo(target) { UseShellExecute = true }); }
        catch (Exception e) { Log.Write($"Couldn't open {target}: {e.Message}"); }
    }

    /// The taskbar uses the dark theme (the tray icon is drawn white on it, black otherwise).
    public static bool DarkTaskbar
    {
        get
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
                return key?.GetValue("SystemUsesLightTheme") is not int light || light == 0;
            }
            catch { return true; }
        }
    }

    /// The tray icon, drawn like the Mac's 18 pt menu bar template: a screen outline that's thick
    /// with an inner line when on and dashed when off, in the taskbar's text colour.
    public static Icon TrayIcon(bool on, int size, bool dark)
    {
        using var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Color.Transparent);
            float k = size / 18f;
            var ink = dark ? Color.White : Color.Black;
            var screen = new RectangleF(2 * k, 3.5f * k, 14 * k, 11 * k);
            if (on)
            {
                using (var outer = Rounded(screen, 3 * k))
                using (var pen = new Pen(ink, 2.2f * k))
                    g.DrawPath(pen, outer);
                var innerRect = RectangleF.Inflate(screen, -2.6f * k, -2.6f * k);
                using var inner = Rounded(innerRect, 1.2f * k);
                using var thin = new Pen(Color.FromArgb(140, ink), Math.Max(0.8f * k, 1f));
                g.DrawPath(thin, inner);
            }
            else
            {
                var r = RectangleF.Inflate(screen, -0.5f * k, -0.5f * k);
                using var outer = Rounded(r, 2.5f * k);
                using var pen = new Pen(ink, Math.Max(1.2f * k, 1f)) { DashPattern = new[] { 2.2f / 1.2f, 1.6f / 1.2f } };
                g.DrawPath(pen, outer);
            }
        }
        IntPtr h = bmp.GetHicon();
        var icon = (Icon)System.Drawing.Icon.FromHandle(h).Clone();
        Native.DestroyIcon(h);
        return icon;
    }
}

/// Vector stand-ins for the SF Symbols the Mac uses, so nothing depends on an icon font.
enum Glyph { Previous, Next, Play, Pause, CloseCircle, MusicNote, Star, Waveform, Power, Check }

static class Glyphs
{
    public static void Draw(Graphics g, Glyph glyph, RectangleF r, Color color, Color? cutout = null)
    {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var brush = new SolidBrush(color);
        float cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2, s = Math.Min(r.Width, r.Height);
        switch (glyph)
        {
            case Glyph.Play:
            {
                float h = s * 0.82f, w = h * 0.86f;
                g.FillPolygon(brush, new[] { new PointF(cx - w * 0.42f, cy - h / 2), new PointF(cx - w * 0.42f, cy + h / 2), new PointF(cx + w * 0.58f, cy) });
                break;
            }
            case Glyph.Pause:
            {
                float h = s * 0.78f, bw = s * 0.24f, gap = s * 0.18f;
                g.FillRectangle(brush, cx - gap / 2 - bw, cy - h / 2, bw, h);
                g.FillRectangle(brush, cx + gap / 2, cy - h / 2, bw, h);
                break;
            }
            case Glyph.Previous:
            case Glyph.Next:
            {
                float h = s * 0.62f, w = h * 0.8f, dir = glyph == Glyph.Next ? 1 : -1;
                for (int i = 0; i < 2; i++)
                {
                    float baseX = cx + dir * (i == 0 ? -w : 0);
                    g.FillPolygon(brush, new[] { new PointF(baseX, cy - h / 2), new PointF(baseX, cy + h / 2), new PointF(baseX + dir * w, cy) });
                }
                break;
            }
            case Glyph.CloseCircle:
            {
                g.FillEllipse(brush, cx - s / 2, cy - s / 2, s, s);
                using var pen = new Pen(cutout ?? Ui.Background, Math.Max(s * 0.12f, 1)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
                float a = s * 0.2f;
                g.DrawLine(pen, cx - a, cy - a, cx + a, cy + a);
                g.DrawLine(pen, cx - a, cy + a, cx + a, cy - a);
                break;
            }
            case Glyph.MusicNote:
            {
                float head = s * 0.34f;
                g.FillEllipse(brush, cx - s * 0.36f, cy + s * 0.12f, head * 1.15f, head * 0.9f);
                g.FillRectangle(brush, cx - s * 0.36f + head * 1.15f - s * 0.08f, cy - s * 0.4f, s * 0.08f, s * 0.6f);
                g.FillPolygon(brush, new[]
                {
                    new PointF(cx - s * 0.36f + head * 1.15f - s * 0.08f, cy - s * 0.4f), new PointF(cx + s * 0.3f, cy - s * 0.26f),
                    new PointF(cx + s * 0.3f, cy - s * 0.12f), new PointF(cx - s * 0.36f + head * 1.15f, cy - s * 0.24f),
                });
                break;
            }
            case Glyph.Star:
            {
                var pts = new PointF[10];
                for (int i = 0; i < 10; i++)
                {
                    double ang = -Math.PI / 2 + i * Math.PI / 5;
                    float rad = i % 2 == 0 ? s * 0.48f : s * 0.2f;
                    pts[i] = new PointF(cx + rad * (float)Math.Cos(ang), cy + rad * (float)Math.Sin(ang));
                }
                using var pen = new Pen(color, Math.Max(s * 0.08f, 1)) { LineJoin = LineJoin.Round };
                g.DrawPolygon(pen, pts);
                break;
            }
            case Glyph.Waveform:
            {
                float[] heights = { 0.35f, 0.7f, 1f, 0.6f, 0.3f };
                float bw = s / 9f;
                for (int i = 0; i < heights.Length; i++)
                {
                    float bh = s * 0.9f * heights[i], x = r.X + (r.Width - 9 * bw) / 2 + i * 2 * bw;
                    using var path = Ui.Rounded(new RectangleF(x, cy - bh / 2, bw, bh), bw / 2);
                    g.FillPath(brush, path);
                }
                break;
            }
            case Glyph.Power:
            {
                using var pen = new Pen(color, Math.Max(s * 0.1f, 1.2f)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
                float rad = s * 0.36f;
                g.DrawArc(pen, cx - rad, cy - rad + s * 0.04f, rad * 2, rad * 2, -60, 300);
                g.DrawLine(pen, cx, cy - s * 0.42f, cx, cy - s * 0.02f);
                break;
            }
            case Glyph.Check:
            {
                using var pen = new Pen(color, Math.Max(s * 0.14f, 1.5f)) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };
                g.DrawLines(pen, new[] { new PointF(cx - s * 0.3f, cy), new PointF(cx - s * 0.08f, cy + s * 0.22f), new PointF(cx + s * 0.32f, cy - s * 0.24f) });
                break;
            }
        }
    }

    public static Bitmap Render(Glyph glyph, int size, Color color)
    {
        var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        Draw(g, glyph, new RectangleF(0, 0, size, size), color);
        return bmp;
    }
}

/// A borderless symbol button (the Mac's plain SF Symbol buttons): a highlight on hover and press,
/// a focus ring from the keyboard, and an accessible name.
sealed class GlyphButton : Button
{
    Glyph glyph;
    float glyphSize = 14;
    float scale = 1;
    bool hover, down;
    public Color GlyphColor = Ui.Text;
    public Color? Cutout;
    public bool ShowsHover = true;

    public GlyphButton(Glyph glyph, string label)
    {
        this.glyph = glyph;
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        Cursor = Cursors.Hand;
        Text = "";
        SetLabel(label);
    }

    public void SetLabel(string label)
    {
        AccessibleName = label;
        AccessibleRole = AccessibleRole.PushButton;
    }

    public void SetGlyph(Glyph g, float size, float scale)
    {
        if (glyph == g && glyphSize == size && this.scale == scale) return;
        glyph = g; glyphSize = size; this.scale = scale;
        Invalidate();
    }

    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = down = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { down = true; Invalidate(); base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(BackColor);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        var rect = new RectangleF(0, 0, Width, Height);
        if (ShowsHover && (hover || down))
        {
            using var path = Ui.Rounded(RectangleF.Inflate(rect, -0.5f, -0.5f), 6 * scale);
            using var b = new SolidBrush(Color.FromArgb(down ? 70 : 38, 255, 255, 255));
            g.FillPath(b, path);
        }
        float sz = glyphSize * scale;
        var color = Enabled ? GlyphColor : Color.FromArgb(110, GlyphColor);
        Glyphs.Draw(g, glyph, new RectangleF((Width - sz) / 2, (Height - sz) / 2, sz, sz), color, Cutout ?? BackColor);
        if (Focused && ShowFocusCues)
            ControlPaint.DrawFocusRectangle(g, Rectangle.Inflate(ClientRectangle, -1, -1));
    }
}

/// The Mac's NSAlert: a bold heading, a message and buttons, as a task dialog.
static class Alerts
{
    public static void Show(IWin32Window? owner, string heading, string text) => Ask(owner, heading, text, "OK");

    /// Returns the index of the pressed button, or -1 if the dialog was closed.
    public static int Ask(IWin32Window? owner, string heading, string text, params string[] buttons)
    {
        var page = new TaskDialogPage { Caption = "BeatBorder", Heading = heading, Text = text, AllowCancel = true };
        var list = buttons.Select(b => new TaskDialogButton(b)).ToArray();
        foreach (var b in list) page.Buttons.Add(b);
        if (list.Length > 0) page.DefaultButton = list[0];
        try
        {
            var result = owner != null ? TaskDialog.ShowDialog(owner, page) : TaskDialog.ShowDialog(page, TaskDialogStartupLocation.CenterScreen);
            return Array.IndexOf(list, result);
        }
        catch (Exception e)
        {
            Log.Write("Task dialog failed: " + e.Message);
            var answer = owner != null
                ? MessageBox.Show(owner, heading + "\n\n" + text, "BeatBorder", buttons.Length > 1 ? MessageBoxButtons.OKCancel : MessageBoxButtons.OK)
                : MessageBox.Show(heading + "\n\n" + text, "BeatBorder", buttons.Length > 1 ? MessageBoxButtons.OKCancel : MessageBoxButtons.OK);
            return answer == DialogResult.OK ? 0 : -1;
        }
    }
}

/// The standard colour dialog with a title ("Gradient Start Color" like the Mac's colour panel).
sealed class TitledColorDialog : ColorDialog
{
    public string Title = "";

    protected override IntPtr HookProc(IntPtr hWnd, int msg, IntPtr wparam, IntPtr lparam)
    {
        if (msg == Native.WM_INITDIALOG && Title.Length > 0) Native.SetWindowText(hWnd, Title);
        return base.HookProc(hWnd, msg, wparam, lparam);
    }

    /// Asks for a colour starting from `current`; null if cancelled.
    public static Vector3? Pick(IWin32Window? owner, string title, Vector3 current)
    {
        using var dialog = new TitledColorDialog { Title = title, FullOpen = true, AnyColor = true, Color = Ui.FromVector(current) };
        var result = owner != null ? dialog.ShowDialog(owner) : dialog.ShowDialog();
        if (result != DialogResult.OK) return null;
        var c = dialog.Color;
        return new Vector3(c.R / 255f, c.G / 255f, c.B / 255f);
    }
}

/// A slider that lets the mouse wheel scroll the window it sits in, like a Mac form, instead of
/// nudging its value. The keyboard still adjusts it.
sealed class FormSlider : TrackBar
{
    public Control? ScrollHost;

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == (int)Native.WM_MOUSEWHEEL && ScrollHost is { IsHandleCreated: true })
        {
            Native.SendMessage(ScrollHost.Handle, Native.WM_MOUSEWHEEL, m.WParam, m.LParam);
            return;
        }
        base.WndProc(ref m);
    }
}

/// A drop-down list that scrolls its window on the wheel unless it's open.
sealed class FormComboBox : ComboBox
{
    public Control? ScrollHost;

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == (int)Native.WM_MOUSEWHEEL && !DroppedDown && ScrollHost is { IsHandleCreated: true })
        {
            Native.SendMessage(ScrollHost.Handle, Native.WM_MOUSEWHEEL, m.WParam, m.LParam);
            return;
        }
        base.WndProc(ref m);
    }
}

/// How a two-line menu item's text is drawn.
enum MenuTextStyle { Subtitle, NowPlaying }

/// The menu renderer: items tagged with a MenuTextStyle get a second, smaller secondary line (the
/// Mac's NSMenuItem.subtitle, and the now-playing item's bold title over the artist).
sealed class MenuRenderer : ToolStripProfessionalRenderer
{
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
    {
        int nl = e.Text?.IndexOf('\n') ?? -1;
        if (e.Item.Tag is not MenuTextStyle style || nl <= 0 || e.TextFont == null)
        {
            base.OnRenderItemText(e);
            return;
        }
        string first = e.Text![..nl], second = e.Text[(nl + 1)..];
        using var titleFont = style == MenuTextStyle.NowPlaying ? new Font(e.TextFont, FontStyle.Bold) : (Font)e.TextFont.Clone();
        using var subFont = new Font(e.TextFont.FontFamily, e.TextFont.Size * 0.86f, FontStyle.Regular, e.TextFont.Unit);
        var flags = TextFormatFlags.Left | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding;
        var r = e.TextRectangle;
        int h1 = TextRenderer.MeasureText(e.Graphics, "Ag", titleFont, Size.Empty, flags).Height;
        int h2 = TextRenderer.MeasureText(e.Graphics, "Ag", subFont, Size.Empty, flags).Height;
        int y = r.Top + Math.Max((r.Height - h1 - h2) / 2, 0);
        var titleColor = style == MenuTextStyle.NowPlaying ? SystemColors.MenuText : e.TextColor;
        TextRenderer.DrawText(e.Graphics, first, titleFont, new Rectangle(r.Left, y, r.Width, h1), titleColor, flags);
        TextRenderer.DrawText(e.Graphics, second, subFont, new Rectangle(r.Left, y + h1, r.Width, h2), SystemColors.GrayText, flags);
    }
}
