using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Linq;
using System.Numerics;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

namespace BeatBorder;

/// The tray icon and its menu, and the wiring between the music, the audio and the light. Clicking
/// the icon turns the light on or off; right-clicking opens the menu, which is rebuilt each time.
sealed class TrayApp : ApplicationContext
{
    readonly Control ui = new();
    readonly NotifyIcon icon = new();
    readonly ContextMenuStrip menu = new();
    readonly LightEngine engine = new();
    readonly OverlayRenderer renderer;
    readonly AudioCapture audio = new();
    readonly NowPlayingMonitor player;
    readonly Icon iconOn = MakeIcon(true), iconOff = MakeIcon(false);
    readonly RegisteredWaitHandle turnOnWait;
    MiniPlayerForm? miniPlayer;
    string? lastTrackKey;
    bool quitting;

    public TrayApp(EventWaitHandle turnOn)
    {
        ui.CreateControl();
        var context = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();
        player = new NowPlayingMonitor(context);
        renderer = new OverlayRenderer(engine);

        // Opening BeatBorder always means "light on".
        if (!Settings.Current.Enabled) Settings.Update(s => s.Enabled = true);

        icon.Text = "BeatBorder";
        icon.ContextMenuStrip = menu;
        icon.MouseUp += (_, e) => { if (e.Button == MouseButtons.Left) Toggle(); };
        menu.Opening += (_, e) => { Rebuild(); e.Cancel = false; };
        UpdateIcon();
        icon.Visible = true;

        Settings.Changed += () => ui.BeginInvoke(SettingsChanged);
        player.Changed += PlayerChanged;
        player.Seeked += () => audio.Detector.ResetPhase();
        BeatState.SoundDidStart += () =>
        {
            engine.StayAwake(Clock.Now + 0.035 + Settings.Current.SyncOffset / 1000 + 0.5);
            renderer.Wake();
        };
        SystemEvents.DisplaySettingsChanged += (_, _) => renderer.RequestLayout();
        turnOnWait = ThreadPool.RegisterWaitForSingleObject(turnOn, (_, _) => ui.BeginInvoke(() =>
        {
            if (!Settings.Current.Enabled) Settings.Update(s => s.Enabled = true);
            icon.ShowBalloonTip(3000, "BeatBorder is running", "Click the tray icon to turn the light on or off. Right-click it for options.", ToolTipIcon.None);
        }), null, -1, false);

        SettingsChanged();
        renderer.Start();
        _ = player.StartAsync();

        ui.BeginInvoke(new Action(() =>
        {
            if (!Settings.Current.WelcomeShown)
            {
                Settings.Update(s => s.WelcomeShown = true);
                using var welcome = new WelcomeForm();
                welcome.ShowDialog();
            }
            SyncMiniPlayer();
            _ = RunAutoUpdateCheckAsync();
        }));
    }

    void Toggle() => Settings.Update(s => s.Enabled = !s.Enabled);

    void SettingsChanged()
    {
        UpdateIcon();
        UpdatePalette();
        var s = Settings.Current;
        audio.SetHop(s.Quality.AnalysisHop());
        audio.SetSyncOffset(s.SyncOffset);
        UpdateAudio();
        player.Refresh();
        SyncMiniPlayer();
        renderer.Wake();
        if (lastDisplays != s.Displays) { lastDisplays = s.Displays; renderer.RequestLayout(); }
    }
    DisplayScope? lastDisplays;

    void SyncMiniPlayer()
    {
        bool want = Settings.Current.MiniPlayer;
        if (want)
        {
            if (miniPlayer == null || miniPlayer.IsDisposed)
            {
                miniPlayer = new MiniPlayerForm(player);
                miniPlayer.HiddenByUser += () => { if (Settings.Current.MiniPlayer) Settings.Update(s => s.MiniPlayer = false); };
            }
            if (!miniPlayer.Visible) miniPlayer.Show();
        }
        else if (miniPlayer != null && !miniPlayer.IsDisposed && miniPlayer.Visible)
        {
            miniPlayer.Hide();
        }
    }

    void PlayerChanged()
    {
        UpdatePalette();
        var key = player.Track?.Key;
        if (key != lastTrackKey)
        {
            lastTrackKey = key;
            audio.Detector.ResetTempo();
        }
        UpdateAudio();
        renderer.Wake();
    }

    void UpdateAudio()
    {
        var s = Settings.Current;
        bool active = s.Enabled && s.Mode.NeedsBeat();
        var t = player.Track;
        audio.SetTarget(t?.App ?? player.SessionApp, t?.IsPlaying ?? false, active);
    }

    void UpdatePalette()
    {
        var s = Settings.Current;
        // Tide uses the exact two selected colors (60/40), without the neon palette's added
        // midpoints and dark-color lift.
        if (s.Mode == AnimationMode.Tide)
        {
            switch (s.ColorSource)
            {
                case ColorSource.Album:
                    var albumTide = player.DisplayPalette(s.ColorStyle);
                    if (albumTide.Count == 0) engine.SetPalette(LightEngine.FallbackPalette);
                    else engine.SetAlbumPalette(albumTide);
                    break;
                case ColorSource.Custom:
                    engine.SetPalette(new[] { Settings.CustomAColor, Settings.CustomBColor });
                    break;
                default:
                    engine.SetPalette(s.ColorSource.Preset() ?? LightEngine.FallbackPalette);
                    break;
            }
            return;
        }
        switch (s.ColorSource)
        {
            case ColorSource.Album:
                var album = player.DisplayPalette(s.ColorStyle);
                if (album.Count == 0) engine.SetPalette(Palette.Blendable(LightEngine.FallbackPalette, s.ColorStyle));
                else engine.SetAlbumPalette(album);
                break;
            case ColorSource.Custom:
                var cols = new[] { Settings.CustomAColor, Settings.CustomBColor }.Select(c => Palette.Glowing(c, s.ColorStyle));
                engine.SetPalette(Palette.Blendable(cols, s.ColorStyle));
                break;
            default:
                engine.SetPalette(Palette.Blendable(s.ColorSource.Preset() ?? LightEngine.FallbackPalette, s.ColorStyle));
                break;
        }
    }

    void UpdateIcon()
    {
        bool on = Settings.Current.Enabled;
        icon.Icon = on ? iconOn : iconOff;
        icon.Text = on ? "BeatBorder is on — click to turn off" : "BeatBorder is off — click to turn on";
    }

    // MARK: Menu

    void Rebuild()
    {
        menu.Items.Clear();
        var s = Settings.Current;

        var t = player.Track;
        if (t != null)
        {
            var now = new ToolStripMenuItem($"{t.Title}\n{t.Artist}") { Enabled = false };
            if (player.Artwork != null) now.Image = Thumbnail(player.Artwork, 32);
            menu.Items.Add(now);
            menu.Items.Add(Item("⏮  Previous", () => player.Previous()));
            menu.Items.Add(Item(t.IsPlaying ? "⏸  Pause" : "▶  Play", () => player.PlayPause()));
            menu.Items.Add(Item("⏭  Next", () => player.Next()));
        }
        else
        {
            menu.Items.Add(new ToolStripMenuItem(player.SessionApp is MusicApp a
                ? $"{a.Name()} isn't playing anything" : "Open Spotify or Apple Music to sync with music") { Enabled = false });
        }
        menu.Items.Add(new ToolStripSeparator());

        menu.Items.Add(Check("Light On", s.Enabled, Toggle));
        menu.Items.Add(Item("Settings…", OpenSettings));

        var anim = Sub("Animation");
        foreach (var m in Enum.GetValues<AnimationMode>())
            anim.DropDownItems.Add(Check($"{m.Title()} — {m.Subtitle()}", s.Mode == m, () => Settings.Update(x => x.Mode = m)));
        menu.Items.Add(anim);

        var colors = Sub("Colors");
        foreach (var style in Enum.GetValues<ColorStyle>())
            colors.DropDownItems.Add(Check(style.Title(), s.ColorStyle == style, () => Settings.Update(x => x.ColorStyle = style)));
        if (s.ColorSource == ColorSource.Album && s.ColorStyle == ColorStyle.TrueMatch)
        {
            var accents = Check("Use Accent Colors on White Covers", s.WhiteCoverAccents,
                                () => Settings.Update(x => x.WhiteCoverAccents = !x.WhiteCoverAccents));
            accents.ToolTipText = "Uses the cover's accent colors across the rim when white covers most of the artwork.";
            colors.DropDownItems.Add(accents);
        }
        colors.DropDownItems.Add(new ToolStripSeparator());
        foreach (var c in Enum.GetValues<ColorSource>())
        {
            var swatch = c switch
            {
                ColorSource.Album => (player.DisplayPalette(s.ColorStyle) is { Count: > 0 } display ? display.Select(r => r.Lab.Srgb).ToArray() : LightEngine.FallbackPalette),
                ColorSource.Custom => new[] { Settings.CustomAColor, Settings.CustomBColor },
                _ => c.Preset() ?? LightEngine.FallbackPalette,
            };
            var it = Check(c.Title(), s.ColorSource == c, () => Settings.Update(x => x.ColorSource = c));
            it.Image = Swatch(swatch);
            colors.DropDownItems.Add(it);
            if (c == ColorSource.Album || c == ColorSource.Custom) colors.DropDownItems.Add(new ToolStripSeparator());
        }
        colors.DropDownItems.Add(Item("Pick Gradient Start Color…", () => PickColor(0)));
        colors.DropDownItems.Add(Item("Pick Gradient End Color…", () => PickColor(1)));
        menu.Items.Add(colors);

        var glow = Sub("Glow");
        foreach (var (name, v) in new[] { ("Soft", 0.45), ("Medium", 0.85), ("Bright", 1.15), ("Brightest", 1.5) })
            glow.DropDownItems.Add(Check(name, Math.Abs(s.Intensity - v) < 0.01, () => Settings.Update(x => x.Intensity = v)));
        menu.Items.Add(glow);

        var width = Sub("Width");
        foreach (var (name, v) in new[] { ("Thin", 30.0), ("Medium", 60.0), ("Wide", 120.0), ("Very Wide", 240.0) })
            width.DropDownItems.Add(Check(name, Math.Abs(s.Thickness - v) < 0.5, () => Settings.Update(x => x.Thickness = v)));
        menu.Items.Add(width);

        var punch = Sub("Beat Punch");
        foreach (var (name, v) in new[] { ("Off (no flashes)", 0.0), ("Soft", 0.3), ("Medium", 0.6), ("Hard", 1.0) })
            punch.DropDownItems.Add(Check(name, Math.Abs(s.Sensitivity - v) < 0.01, () => Settings.Update(x => x.Sensitivity = v)));
        menu.Items.Add(punch);

        var delay = Sub("Beat Delay");
        foreach (var v in new[] { -50.0, 0, 50, 100, 150, 200, 250, 300 })
        {
            string name = v == 0 ? "None" : (v > 0 ? "+" : "−") + $"{Math.Abs(v):0} ms";
            if (v == 200) name += " (Bluetooth headphones)";
            delay.DropDownItems.Add(Check(name, Math.Abs(s.SyncOffset - v) < 0.5, () => Settings.Update(x => x.SyncOffset = v)));
        }
        delay.DropDownItems.Add(new ToolStripSeparator());
        var earlier = Item("5 ms Earlier", () => Settings.Update(x => x.SyncOffset = Math.Clamp(x.SyncOffset - 5, -100, 300)));
        earlier.Enabled = s.SyncOffset > -100;
        delay.DropDownItems.Add(earlier);
        var later = Item("5 ms Later", () => Settings.Update(x => x.SyncOffset = Math.Clamp(x.SyncOffset + 5, -100, 300)));
        later.Enabled = s.SyncOffset < 300;
        delay.DropDownItems.Add(later);
        menu.Items.Add(delay);

        var more = Sub("More");
        var quality = Sub("Quality");
        foreach (var q in Enum.GetValues<Quality>())
            quality.DropDownItems.Add(Check(q.Title(), s.Quality == q, () => Settings.Update(x => x.Quality = q)));
        more.DropDownItems.Add(quality);
        var frameRate = Sub("Frame Rate");
        foreach (var f in Enum.GetValues<FrameRateLimit>())
            frameRate.DropDownItems.Add(Check(f.Title(), s.FrameRateLimit == f, () => Settings.Update(x => x.FrameRateLimit = f)));
        more.DropDownItems.Add(frameRate);
        var resolution = Sub("Resolution");
        foreach (var r in Enum.GetValues<RenderResolution>())
            resolution.DropDownItems.Add(Check(r.Title(), s.Resolution == r, () => Settings.Update(x => x.Resolution = r)));
        more.DropDownItems.Add(resolution);
        var source = Sub("Music Source");
        foreach (var m in Enum.GetValues<MusicSource>())
            source.DropDownItems.Add(Check(m.Title(), s.MusicSource == m, () => Settings.Update(x => x.MusicSource = m)));
        more.DropDownItems.Add(source);
        var displays = Sub("Displays");
        displays.DropDownItems.Add(Check("All Displays", s.Displays == DisplayScope.All, () => Settings.Update(x => x.Displays = DisplayScope.All)));
        displays.DropDownItems.Add(Check("Main Display Only", s.Displays == DisplayScope.Main, () => Settings.Update(x => x.Displays = DisplayScope.Main)));
        more.DropDownItems.Add(displays);
        bool neon = s.Mode != AnimationMode.Tide && s.Mode != AnimationMode.Constellation;
        var moving = Check("Moving Lights", s.MovingLights, () => Settings.Update(x => x.MovingLights = !x.MovingLights));
        moving.Enabled = s.Mode != AnimationMode.Tide;
        more.DropDownItems.Add(moving);
        var eqEdges = Check("Equalizer Edges", s.Equalizer, () => Settings.Update(x => x.Equalizer = !x.Equalizer));
        eqEdges.Enabled = neon;
        more.DropDownItems.Add(eqEdges);
        more.DropDownItems.Add(Check("Reduce Flashing", s.ReduceFlashing, () => Settings.Update(x => x.ReduceFlashing = !x.ReduceFlashing)));
        more.DropDownItems.Add(Check("Hide from Screenshots", s.HideFromCapture, () => Settings.Update(x => x.HideFromCapture = !x.HideFromCapture)));
        more.DropDownItems.Add(new ToolStripSeparator());
        more.DropDownItems.Add(Check("Mini Player", miniPlayer?.Visible == true, () => Settings.Update(x => x.MiniPlayer = !x.MiniPlayer)));
        more.DropDownItems.Add(Check("Check for Updates Automatically", s.AutoCheckUpdates, () => Settings.Update(x => x.AutoCheckUpdates = !x.AutoCheckUpdates)));
        var theme = Sub("Theme");
        theme.DropDownItems.Add(Item("Export Theme…", () => ExportTheme(null)));
        theme.DropDownItems.Add(Item("Import Theme…", () => ImportTheme(null)));
        more.DropDownItems.Add(theme);
        more.DropDownItems.Add(new ToolStripSeparator());
        more.DropDownItems.Add(Check("Start with Windows", StartsWithWindows, ToggleStartWithWindows));
        more.DropDownItems.Add(Item("Open Log Folder", () => Process.Start(new ProcessStartInfo(Settings.Folder) { UseShellExecute = true })));
        menu.Items.Add(more);

        menu.Items.Add(new ToolStripSeparator());
        string status = !s.Mode.NeedsBeat() ? "Beat Sync: off (choose Music Sync, Constellation or Tide)"
            : !s.Enabled ? "Beat Sync: off" : audio.Status;
        menu.Items.Add(new ToolStripMenuItem(status) { Enabled = false });
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(Item("Check for Updates…", () => { _ = CheckForUpdatesAsync(null); }));
        menu.Items.Add(Item("Quit BeatBorder", Quit));
    }

    static ToolStripMenuItem Item(string text, Action run)
    {
        var it = new ToolStripMenuItem(text);
        it.Click += (_, _) => run();
        return it;
    }

    static ToolStripMenuItem Check(string text, bool on, Action run)
    {
        var it = Item(text, run);
        it.Checked = on;
        return it;
    }

    static ToolStripMenuItem Sub(string text) => new(text);

    void PickColor(int slot)
    {
        var s = Settings.Current;
        var current = slot == 0 ? Settings.CustomAColor : Settings.CustomBColor;
        using var dialog = new ColorDialog
        {
            FullOpen = true,
            Color = Color.FromArgb((int)(current.X * 255), (int)(current.Y * 255), (int)(current.Z * 255)),
        };
        if (dialog.ShowDialog() != DialogResult.OK) return;
        var c = dialog.Color;
        string hex = ColorMath.ToHex(new Vector3(c.R / 255f, c.G / 255f, c.B / 255f));
        Settings.Update(x =>
        {
            x.ColorSource = ColorSource.Custom;
            if (slot == 0) x.CustomA = hex; else x.CustomB = hex;
        });
    }

    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public static bool StartsWithWindows
    {
        get
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunKey);
                return key?.GetValue("BeatBorder") is string;
            }
            catch { return false; }
        }
    }

    public static void SetStartWithWindows(bool on)
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKey, writable: true) ?? Registry.CurrentUser.CreateSubKey(RunKey);
        if (on)
        {
            if (Environment.ProcessPath is string path) key.SetValue("BeatBorder", $"\"{path}\"");
        }
        else key.DeleteValue("BeatBorder", false);
    }

    static void ToggleStartWithWindows() => SetStartWithWindows(!StartsWithWindows);

    static void ShowMessage(IWin32Window? owner, string text, string caption, MessageBoxButtons buttons, MessageBoxIcon icon)
    {
        if (owner != null) MessageBox.Show(owner, text, caption, buttons, icon);
        else MessageBox.Show(text, caption, buttons, icon);
    }

    void OpenSettings()
    {
        using var form = new SettingsForm(owner => CheckForUpdatesAsync(owner));
        form.ShowDialog();
    }

    void ExportTheme(IWin32Window? owner)
    {
        using var dialog = new SaveFileDialog
        {
            Title = "Export BeatBorder Theme",
            Filter = "BeatBorder Theme (*.beatborder.json)|*.beatborder.json|JSON (*.json)|*.json",
            FileName = "My BeatBorder.beatborder.json",
            AddExtension = true,
            OverwritePrompt = true,
        };
        if (dialog.ShowDialog(owner) != DialogResult.OK) return;
        try
        {
            ThemeIO.ExportFile(dialog.FileName, Settings.Current, "My BeatBorder");
            ShowMessage(owner, "Theme saved to:\n" + dialog.FileName, "BeatBorder Themes", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
        catch (Exception e)
        {
            ShowMessage(owner, "Couldn't export the theme.\n\n" + e.Message, "BeatBorder Themes", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    void ImportTheme(IWin32Window? owner)
    {
        using var dialog = new OpenFileDialog
        {
            Title = "Import BeatBorder Theme",
            Filter = "BeatBorder Theme (*.beatborder.json)|*.beatborder.json|JSON (*.json)|*.json",
            Multiselect = false,
            CheckFileExists = true,
        };
        if (dialog.ShowDialog(owner) != DialogResult.OK) return;
        var result = ThemeIO.ImportFile(dialog.FileName);
        ShowMessage(owner, result.Message, "BeatBorder Themes", MessageBoxButtons.OK, result.Ok ? MessageBoxIcon.Information : MessageBoxIcon.Warning);
    }

    Task RunAutoUpdateCheckAsync()
    {
        if (!Settings.Current.AutoCheckUpdates) return Task.CompletedTask;
        return UpdaterUI.CheckAsync(null, true, Quit, msg =>
        {
            try { icon.ShowBalloonTip(7000, "BeatBorder update available", msg, ToolTipIcon.Info); }
            catch { }
        });
    }

    public Task CheckForUpdatesAsync(IWin32Window? owner) => CheckForUpdatesAsync(owner, false);

    async Task CheckForUpdatesAsync(IWin32Window? owner, bool automatic)
    {
        await UpdaterUI.CheckAsync(owner, automatic, Quit, msg =>
        {
            try { icon.ShowBalloonTip(7000, "BeatBorder update available", msg, ToolTipIcon.Info); }
            catch { }
        });
    }

    void Quit()
    {
        if (quitting) return;
        quitting = true;
        try
        {
            foreach (Form f in Application.OpenForms.Cast<Form>().ToArray())
            {
                try { if (f is MiniPlayerForm mp) mp.ForceClose(); else f.Close(); } catch { }
            }
        }
        catch { }
        try { miniPlayer?.ForceClose(); } catch { }
        icon.Visible = false;
        renderer.Dispose();
        audio.Dispose();
        player.Dispose();
        turnOnWait.Unregister(null);
        ExitThread();
    }

    // MARK: Images

    static Image Thumbnail(Bitmap art, int size)
    {
        var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        g.DrawImage(art, 0, 0, size, size);
        return bmp;
    }

    static Image? Swatch(Vector3[] colors)
    {
        if (colors.Length == 0) return null;
        var bmp = new Bitmap(26, 12, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var path = RoundedRect(new RectangleF(0.5f, 0.5f, 25, 11), 5.5f);
        static Color C(Vector3 v) => Color.FromArgb((int)(Math.Clamp(v.X, 0, 1) * 255), (int)(Math.Clamp(v.Y, 0, 1) * 255), (int)(Math.Clamp(v.Z, 0, 1) * 255));
        using var brush = new LinearGradientBrush(new PointF(0, 0), new PointF(26, 0), C(colors[0]), C(colors[^1]));
        if (colors.Length > 2)
        {
            brush.InterpolationColors = new ColorBlend
            {
                Colors = colors.Select(C).ToArray(),
                Positions = Enumerable.Range(0, colors.Length).Select(i => (float)i / (colors.Length - 1)).ToArray(),
            };
        }
        g.FillPath(brush, path);
        using var pen = new Pen(Color.FromArgb(40, 0, 0, 0), 1);
        g.DrawPath(pen, path);
        return bmp;
    }

    static GraphicsPath RoundedRect(RectangleF r, float radius)
    {
        float d = radius * 2;
        var p = new GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    /// The tray icon: a screen outline that glows in BeatBorder's colours when the light is on.
    static Icon MakeIcon(bool on)
    {
        const int size = 32;
        using var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Color.Transparent);
            using var path = RoundedRect(new RectangleF(4, 7, 24, 18), 4);
            if (on)
            {
                using var glow = new Pen(Color.FromArgb(110, 0x7F, 0x5A, 0xF0), 6);
                g.DrawPath(glow, path);
                using var brush = new LinearGradientBrush(new PointF(0, 0), new PointF(size, size), Color.FromArgb(0x2C, 0xB1, 0xFF), Color.FromArgb(0xFF, 0x6A, 0xD5));
                using var pen = new Pen(brush, 3);
                g.DrawPath(pen, path);
            }
            else
            {
                using var pen = new Pen(Color.FromArgb(220, 150, 150, 150), 2.5f);
                g.DrawPath(pen, path);
            }
        }
        IntPtr h = bmp.GetHicon();
        var icon = (Icon)Icon.FromHandle(h).Clone();
        Native.DestroyIcon(h);
        return icon;
    }
}
