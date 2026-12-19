using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Linq;
using System.Windows.Forms;

namespace BeatBorder;

/// The small floating now-playing card (MiniPlayer.swift): 320 × 96, artwork with an accent glow,
/// title and artist, a progress bar from the media timeline, and previous / play-pause / next. It
/// floats above other windows without taking focus, drags from anywhere, remembers where it was
/// (top right by default), shows a close button on hover and a context menu. Shown only while the
/// light is on and the mini player is enabled.
sealed class MiniPlayerForm : Form
{
    const string FrameName = "BeatBorderMiniPlayer";

    /// Elapsed and total times with a capsule between them, in the accent colour.
    sealed class ProgressView : Control
    {
        public double Position, Duration;
        public Color Accent = Color.White;
        public float Zoom = 1;

        public ProgressView()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            AccessibleRole = AccessibleRole.ProgressBar;
            AccessibleName = "Playback position";
        }

        public void Set(double position, double duration, Color accent)
        {
            Position = position;
            Duration = duration;
            Accent = accent;
            AccessibleDescription = $"{UiText.Time(position)} of {UiText.Time(duration)}";
            Invalidate();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.Clear(BackColor);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            var flags = TextFormatFlags.NoPadding | TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix;
            string left = UiText.Time(Position), right = UiText.Time(Duration);
            int lw = TextRenderer.MeasureText(g, left, Font, Size.Empty, flags).Width;
            int rw = TextRenderer.MeasureText(g, right, Font, Size.Empty, flags).Width;
            TextRenderer.DrawText(g, left, Font, new Rectangle(0, 0, lw + 1, Height), Ui.Secondary, flags | TextFormatFlags.Left);
            TextRenderer.DrawText(g, right, Font, new Rectangle(Width - rw - 1, 0, rw + 1, Height), Ui.Secondary, flags | TextFormatFlags.Right);
            float gap = 6 * Zoom, h = 4 * Zoom;
            var bar = new RectangleF(lw + gap, (Height - h) / 2, Math.Max(Width - lw - rw - 2 * gap, 1), h);
            using (var track = Ui.Rounded(bar, h / 2))
            using (var b = new SolidBrush(Color.FromArgb(38, 255, 255, 255)))
                g.FillPath(b, track);
            double frac = Duration > 0 ? Math.Clamp(Position / Duration, 0, 1) : 0;
            if (frac > 0)
            {
                using var done = Ui.Rounded(new RectangleF(bar.X, bar.Y, Math.Max((float)(bar.Width * frac), h), h), h / 2);
                using var b = new SolidBrush(Accent);
                g.FillPath(b, done);
            }
        }
    }

    readonly NowPlayingMonitor player;
    readonly Label title = new() { AutoSize = false, AutoEllipsis = true, UseMnemonic = false, TextAlign = ContentAlignment.MiddleLeft };
    readonly Label artist = new() { AutoSize = false, AutoEllipsis = true, UseMnemonic = false, TextAlign = ContentAlignment.MiddleLeft };
    readonly ProgressView progress = new();
    readonly GlyphButton previous = new(Glyph.Previous, "Previous Track");
    readonly GlyphButton playPause = new(Glyph.Play, "Play");
    readonly GlyphButton next = new(Glyph.Next, "Next Track");
    readonly GlyphButton close = new(Glyph.CloseCircle, "Hide Mini Player") { ShowsHover = false, Visible = false };
    readonly Button openButton = new() { FlatStyle = FlatStyle.Flat, UseMnemonic = false, Cursor = Cursors.Hand };
    readonly ContextMenuStrip contextMenu = new();
    readonly ToolTip tips = new();
    readonly System.Windows.Forms.Timer tick = new() { Interval = 1000 };
    readonly System.Windows.Forms.Timer hover = new() { Interval = 150 };
    Bitmap? art;
    object? artSource;
    Color accent = Color.White;
    float scale = 1;
    bool allowClose, dragging, moved;
    Point dragStart, formStart;
    Font? titleFont, artistFont, timeFont, buttonFont;

    /// The user closed it (close button or menu): the caller turns the setting off.
    public event Action? HiddenByUser;

    public MiniPlayerForm(NowPlayingMonitor player)
    {
        this.player = player;
        AutoScaleMode = AutoScaleMode.None;
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        Text = "BeatBorder mini player";
        AccessibleName = "BeatBorder mini player";
        DoubleBuffered = true;
        ForeColor = Ui.Text;
        scale = DeviceDpi / 96f;
        Size = new Size(Ui.S(MiniPlayerLayout.Width, scale), Ui.S(MiniPlayerLayout.Height, scale));
        Location = InitialLocation();

        title.ForeColor = Ui.Text;
        artist.ForeColor = Ui.Secondary;
        openButton.FlatAppearance.BorderSize = 0;
        openButton.ForeColor = Ui.Text;
        openButton.BackColor = Ui.Control;
        openButton.Click += (_, _) => player.OpenPlayer();
        previous.Click += (_, _) => player.Previous();
        playPause.Click += (_, _) => player.PlayPause();
        next.Click += (_, _) => player.Next();
        close.Click += (_, _) => HiddenByUser?.Invoke();
        close.GlyphColor = Ui.Secondary;
        tips.SetToolTip(previous, "Previous Track");
        tips.SetToolTip(next, "Next Track");
        tips.SetToolTip(close, "Hide Mini Player");
        Controls.AddRange(new Control[] { close, title, artist, progress, previous, playPause, next, openButton });

        contextMenu.Opening += (_, e) =>
        {
            foreach (var item in contextMenu.Items.Cast<ToolStripItem>().ToList()) item.Dispose();
            contextMenu.Items.Clear();
            contextMenu.Items.Add("Hide Mini Player", null, (_, _) => HiddenByUser?.Invoke());
            if (player.PreferredPlayer is MusicApp app) contextMenu.Items.Add($"Open {app.Name()}", null, (_, _) => player.OpenPlayer());
            e.Cancel = false;
        };
        ContextMenuStrip = contextMenu;

        foreach (var c in new Control[] { this, title, artist, progress })
        {
            c.MouseDown += DragDown;
            c.MouseMove += DragMove;
            c.MouseUp += DragUp;
        }
        tick.Tick += (_, _) => { if (player.Track?.IsPlaying == true) UpdateProgress(); };
        hover.Tick += (_, _) => UpdateHover();
        player.Changed += OnPlayerChanged;
        Settings.Changed += OnPlayerChanged;
        FormClosing += (_, e) =>
        {
            if (e.CloseReason == CloseReason.UserClosing && !allowClose)
            {
                e.Cancel = true;
                HiddenByUser?.Invoke();
            }
        };
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            // A floating panel that never takes focus (the Mac's non-activating NSPanel).
            cp.ExStyle |= Native.WS_EX_TOOLWINDOW_STYLE | Native.WS_EX_NOACTIVATE_STYLE | Native.WS_EX_TOPMOST;
            cp.ClassStyle |= Native.CS_DROPSHADOW;
            return cp;
        }
    }

    public void ForceClose()
    {
        allowClose = true;
        Close();
    }

    Point InitialLocation()
    {
        var screens = Screen.AllScreens.Select(s => (s.WorkingArea.X, s.WorkingArea.Y, s.WorkingArea.Width, s.WorkingArea.Height)).ToList();
        if (WindowFrames.Load(FrameName) is (int x, int y) && WindowFrames.IsOnScreen(x, y, Width, Height, screens))
            return new Point(x, y);
        return DefaultLocation();
    }

    Point DefaultLocation()
    {
        var area = Screen.PrimaryScreen?.WorkingArea ?? new Rectangle(0, 0, 1280, 800);
        return new Point(area.Right - Width - Ui.S(MiniPlayerLayout.RightMargin, scale), area.Top + Ui.S(MiniPlayerLayout.TopMargin, scale));
    }

    /// After a display goes away, bring the player back onto a screen that exists.
    public void KeepOnScreen()
    {
        if (IsDisposed) return;
        var screens = Screen.AllScreens.Select(s => (s.WorkingArea.X, s.WorkingArea.Y, s.WorkingArea.Width, s.WorkingArea.Height)).ToList();
        if (!WindowFrames.IsOnScreen(Left, Top, Width, Height, screens)) Location = DefaultLocation();
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Native.RoundCorners(Handle);
        ApplyScale(DeviceDpi / 96f);
        Sync(true);
        KeepOnScreen();
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        tick.Start();
        hover.Start();
    }

    protected override void OnDpiChanged(DpiChangedEventArgs e)
    {
        var location = Location;
        base.OnDpiChanged(e);
        ApplyScale(e.DeviceDpiNew / 96f);
        Location = dragging ? location : e.SuggestedRectangle.Location;
        Sync(true);
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        tick.Stop();
        hover.Stop();
        player.Changed -= OnPlayerChanged;
        Settings.Changed -= OnPlayerChanged;
        art?.Dispose();
        art = null;
        base.OnFormClosed(e);
    }

    void ApplyScale(float s)
    {
        scale = Math.Max(s, 0.5f);
        var old = new[] { titleFont, artistFont, timeFont, buttonFont };
        titleFont = Ui.Semibold(13, scale);
        artistFont = Ui.Font(11, scale);
        timeFont = Ui.Font(9, scale);
        buttonFont = Ui.Font(11, scale);
        title.Font = titleFont;
        artist.Font = artistFont;
        progress.Font = timeFont;
        progress.Zoom = scale;
        openButton.Font = buttonFont;
        Size = new Size(Ui.S(MiniPlayerLayout.Width, scale), Ui.S(MiniPlayerLayout.Height, scale));
        foreach (var f in old) f?.Dispose();
    }

    void OnPlayerChanged()
    {
        if (IsDisposed || !IsHandleCreated) return;
        if (InvokeRequired) { BeginInvoke(new Action(OnPlayerChanged)); return; }
        Sync(false);
    }

    int S(int v) => Ui.S(v, scale);

    /// Reads the player and lays the card out (the Mac's sync()).
    void Sync(bool force)
    {
        var t = player.Track;
        bool running = player.IsRunning;
        var preferred = player.PreferredPlayer;
        string playerName = (t?.App ?? preferred ?? player.ActivePlayer).Name();
        bool showOpen = t == null && !running && preferred != null;

        var palette = player.DisplayPalette(Settings.Current.ColorStyle);
        var newAccent = palette.Count > 0 ? Ui.FromVector(palette[0].Lab.Srgb) : Color.White;
        if (newAccent != accent || force)
        {
            accent = newAccent;
            var back = Ui.Blend(Color.FromArgb(34, 34, 40), accent, 0.18f);
            BackColor = back;
            foreach (Control c in Controls) c.BackColor = back;
            openButton.BackColor = Ui.Blend(back, Color.White, 0.14f);
            close.Cutout = back;
        }

        if (!ReferenceEquals(player.Artwork, artSource))
        {
            artSource = player.Artwork;
            art?.Dispose();
            art = null;
            if (player.Artwork is Bitmap source)
            {
                try { art = new Bitmap(source); } catch { art = null; }
            }
        }

        title.Text = t?.Title ?? (running ? "Nothing playing" : $"{playerName} isn't open");
        artist.Text = t?.Artist ?? "BeatBorder";
        bool playing = t?.IsPlaying == true;
        playPause.SetLabel(playing ? "Pause" : "Play");
        tips.SetToolTip(playPause, playing ? "Pause" : "Play");
        openButton.Text = $"Open {playerName}";
        openButton.AccessibleName = openButton.Text;

        int top = MiniPlayerLayout.ColumnTop(t != null, showOpen);
        int x = S(MiniPlayerLayout.TextX), w = S(MiniPlayerLayout.TextWidth);
        title.Bounds = new Rectangle(x, S(top), w, S(MiniPlayerLayout.TitleHeight));
        int y = top + MiniPlayerLayout.TitleHeight + MiniPlayerLayout.Spacing;
        artist.Bounds = new Rectangle(x, S(y), w, S(MiniPlayerLayout.ArtistHeight));
        y += MiniPlayerLayout.ArtistHeight + MiniPlayerLayout.Spacing;

        progress.Visible = previous.Visible = playPause.Visible = next.Visible = t != null;
        progress.Bounds = new Rectangle(x, S(y), w, S(MiniPlayerLayout.ProgressHeight));
        int by = y + MiniPlayerLayout.ProgressHeight + MiniPlayerLayout.Spacing + 1;
        int step = MiniPlayerLayout.ButtonWidth + MiniPlayerLayout.ButtonSpacing;
        foreach (var (b, i, size) in new[] { (previous, 0, 12f), (playPause, 1, 15f), (next, 2, 12f) })
        {
            b.Bounds = new Rectangle(x + S(i * step), S(by), S(MiniPlayerLayout.ButtonWidth), S(MiniPlayerLayout.ButtonHeight));
            b.SetGlyph(b == playPause ? (playing ? Glyph.Pause : Glyph.Play) : b == previous ? Glyph.Previous : Glyph.Next, size, scale);
        }

        openButton.Visible = showOpen;
        int ow = TextRenderer.MeasureText(openButton.Text, buttonFont ?? Font).Width + S(20);
        openButton.Bounds = new Rectangle(x, S(top + MiniPlayerLayout.TitleHeight + MiniPlayerLayout.Spacing + MiniPlayerLayout.ArtistHeight + 2 + MiniPlayerLayout.Spacing),
                                          Math.Min(ow, w), S(MiniPlayerLayout.OpenButtonHeight));
        close.Bounds = new Rectangle(S(6), S(6), S(16), S(16));
        close.SetGlyph(Glyph.CloseCircle, 14, scale);
        UpdateProgress();
        Invalidate();
    }

    void UpdateProgress()
    {
        var t = player.Track;
        if (t == null) return;
        progress.Set(t.PositionAt(DateTimeOffset.Now), t.Duration, accent);
    }

    void UpdateHover()
    {
        bool inside = Visible && RectangleToScreen(ClientRectangle).Contains(Cursor.Position);
        if (close.Visible != inside) close.Visible = inside;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(BackColor);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        using (var border = new Pen(Color.FromArgb(51, accent), Math.Max(scale, 1)))
            g.DrawRectangle(border, 0, 0, Width - 1, Height - 1);

        var artRect = new RectangleF(S(MiniPlayerLayout.Padding), S(MiniPlayerLayout.Padding), S(MiniPlayerLayout.Art), S(MiniPlayerLayout.Art));
        float radius = MiniPlayerLayout.ArtRadius * scale;
        // The accent glow behind the artwork (a 10 pt shadow at 45% on the Mac).
        for (int i = 5; i >= 1; i--)
        {
            using var glow = Ui.Rounded(RectangleF.Inflate(artRect, i * 2 * scale, i * 2 * scale), radius + i * 2 * scale);
            using var b = new SolidBrush(Color.FromArgb((int)(115 * (6 - i) / 15f), accent));
            g.FillPath(b, glow);
        }
        using var clip = Ui.Rounded(artRect, radius);
        if (art != null)
        {
            var state = g.Save();
            g.SetClip(clip);
            // Fill the square like aspectRatio(.fill): crop the longer side.
            float side = Math.Min(art.Width, art.Height);
            var src = new RectangleF((art.Width - side) / 2, (art.Height - side) / 2, side, side);
            g.DrawImage(art, artRect, src, GraphicsUnit.Pixel);
            g.Restore(state);
        }
        else
        {
            using var b = new SolidBrush(Color.FromArgb(28, 255, 255, 255));
            g.FillPath(b, clip);
            float n = 22 * scale;
            Glyphs.Draw(g, Glyph.MusicNote, new RectangleF(artRect.X + (artRect.Width - n) / 2, artRect.Y + (artRect.Height - n) / 2, n, n), Ui.Secondary);
        }
    }

    // MARK: Dragging (from anywhere but the buttons)

    void DragDown(object? sender, MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left) return;
        dragging = true;
        moved = false;
        dragStart = Cursor.Position;
        formStart = Location;
    }

    void DragMove(object? sender, MouseEventArgs e)
    {
        if (!dragging) return;
        var p = Cursor.Position;
        if (!moved && Math.Abs(p.X - dragStart.X) + Math.Abs(p.Y - dragStart.Y) < 3) return;
        moved = true;
        Location = new Point(formStart.X + p.X - dragStart.X, formStart.Y + p.Y - dragStart.Y);
    }

    void DragUp(object? sender, MouseEventArgs e)
    {
        if (!dragging) return;
        dragging = false;
        if (moved) WindowFrames.Save(FrameName, Left, Top);
    }
}
