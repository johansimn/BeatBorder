using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Numerics;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace BeatBorder;

/// The tray icon and its menu, and the wiring between the music, the audio and the light. Clicking
/// the icon turns the light on or off; right-clicking opens the menu (StatusMenu on the Mac), which
/// is rebuilt each time it opens. Everything beyond the essentials lives in the Settings window.
sealed class TrayApp : ApplicationContext
{
    readonly Control ui = new();
    readonly NotifyIcon icon = new();
    readonly MenuRenderer menuRenderer = new();
    readonly ContextMenuStrip menu = new();
    readonly ToolTip menuTips = new();
    readonly LightEngine engine = new();
    readonly OverlayRenderer renderer;
    readonly AudioCapture audio = new();
    readonly NowPlayingMonitor player;
    readonly RegisteredWaitHandle turnOnWait;
    Icon? iconOn, iconOff;
    MiniPlayerForm? miniPlayer;
    SettingsForm? settingsForm;
    WelcomeForm? welcome;
    string? lastTrackKey;
    DisplayScope? lastDisplays;
    bool quitting;
    Font? glowTitleFont, glowValueFont;
    float glowFontScale;

    static Color MenuBack => ProfessionalColors.ToolStripDropDownBackground;

    public TrayApp(EventWaitHandle turnOn)
    {
        ui.CreateControl();
        var context = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();
        player = new NowPlayingMonitor(context);
        renderer = new OverlayRenderer(engine);

        // Opening BeatBorder always means "light on".
        if (!Settings.Current.Enabled) Settings.Update(s => s.Enabled = true);

        menu.Renderer = menuRenderer;
        icon.ContextMenuStrip = menu;
        icon.MouseUp += (_, e) => { if (e.Button == MouseButtons.Left) Toggle(); };
        menu.Opening += (_, e) => { Rebuild(); e.Cancel = false; };
        MakeIcons();
        UpdateIcon();
        icon.Visible = true;

        Settings.Changed += OnSettingsChanged;
        player.Changed += PlayerChanged;
        player.Seeked += () => audio.Detector.ResetPhase();
        BeatState.SoundDidStart += () =>
        {
            // Captured now, heard a little later: keep drawing until it arrives (the Mac's 3.5 s).
            engine.StayAwake(Clock.Now + 3.5);
            renderer.Wake();
        };
        SystemEvents.DisplaySettingsChanged += OnDisplaySettingsChanged;
        SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;
        SystemEvents.SessionSwitch += OnSessionSwitch;
        turnOnWait = ThreadPool.RegisterWaitForSingleObject(turnOn, (_, _) => ui.BeginInvoke(Reopen), null, -1, false);

        SettingsChanged();
        renderer.Start();
        _ = player.StartAsync();

        ui.BeginInvoke(new Action(() =>
        {
            if (!Settings.Current.WelcomeShown) ShowWelcome();
            SyncMiniPlayer();
        }));
        // Automatic update check: 4 s after launch, at most once a day.
        var updateTimer = new System.Windows.Forms.Timer { Interval = 4000 };
        updateTimer.Tick += (_, _) =>
        {
            updateTimer.Stop();
            updateTimer.Dispose();
            if (!quitting) UpdaterUI.AutoCheckIfDue(Quit);
        };
        updateTimer.Start();
    }

    void Toggle() => Settings.Update(s => s.Enabled = !s.Enabled);

    /// Opening BeatBorder again while it runs turns the light on and shows Settings (or the welcome
    /// window if it's still open), like reopening the Mac app from Finder or Spotlight.
    void Reopen()
    {
        if (quitting) return;
        if (welcome is { IsDisposed: false }) { welcome.Activate(); return; }
        if (!Settings.Current.Enabled) Settings.Update(s => s.Enabled = true);
        ShowSettings();
    }

    void OnSettingsChanged()
    {
        if (ui.InvokeRequired) ui.BeginInvoke(SettingsChanged);
        else SettingsChanged();
    }

    void SettingsChanged()
    {
        if (quitting) return;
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

    void OnDisplaySettingsChanged(object? sender, EventArgs e)
    {
        renderer.RequestLayout();
        MakeIcons();
        UpdateIcon();
        miniPlayer?.KeepOnScreen();
    }

    void OnUserPreferenceChanged(object? sender, UserPreferenceChangedEventArgs e)
    {
        // Switching the taskbar between light and dark changes the tray icon's ink.
        if (e.Category == UserPreferenceCategory.General) { MakeIcons(); UpdateIcon(); }
    }

    void OnSessionSwitch(object? sender, SessionSwitchEventArgs e)
    {
        if (e.Reason == SessionSwitchReason.SessionLock) renderer.SetLocked(true);
        else if (e.Reason == SessionSwitchReason.SessionUnlock) renderer.SetLocked(false);
    }

    /// Shown only while the light is on and the mini player is enabled; hiding closes it outright.
    void SyncMiniPlayer()
    {
        var s = Settings.Current;
        if (s.MiniPlayer && s.Enabled)
        {
            if (miniPlayer == null || miniPlayer.IsDisposed)
            {
                miniPlayer = new MiniPlayerForm(player);
                miniPlayer.HiddenByUser += () => { if (Settings.Current.MiniPlayer) Settings.Update(x => x.MiniPlayer = false); };
            }
            if (!miniPlayer.Visible) miniPlayer.Show();
        }
        else if (miniPlayer != null)
        {
            var old = miniPlayer;
            miniPlayer = null;
            if (!old.IsDisposed) old.ForceClose();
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
        // Lumn uses the exact two selected colors (60/40), without the neon palette's added
        // midpoints and dark-color lift.
        if (s.Mode == AnimationMode.Lumn)
        {
            switch (s.ColorSource)
            {
                case ColorSource.Album:
                    var albumLumn = player.DisplayPalette(s.ColorStyle);
                    if (albumLumn.Count == 0) engine.SetPalette(LightEngine.FallbackPalette);
                    else engine.SetAlbumPalette(albumLumn);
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

    void MakeIcons()
    {
        int size = Math.Max(16, SystemInformation.SmallIconSize.Width);
        bool dark = Ui.DarkTaskbar;
        var oldOn = iconOn;
        var oldOff = iconOff;
        iconOn = Ui.TrayIcon(true, size, dark);
        iconOff = Ui.TrayIcon(false, size, dark);
        if (oldOn != null || oldOff != null)
        {
            icon.Icon = Settings.Current.Enabled ? iconOn : iconOff;
            oldOn?.Dispose();
            oldOff?.Dispose();
        }
    }

    void UpdateIcon()
    {
        bool on = Settings.Current.Enabled;
        icon.Icon = on ? iconOn : iconOff;
        icon.Text = UiText.TrayTooltip(on);
    }

    // MARK: Menu

    void Rebuild()
    {
        DisposeItems(menu.Items);
        float scale = menu.DeviceDpi / 96f;
        var t = player.Track;
        var state = new TrayMenuState(Settings.Current, t?.Title, t?.Artist, t?.IsPlaying ?? false, player.IsRunning,
                                      player.ActivePlayer.Name(), player.PreferredPlayer?.Name(), audio.Status);
        menu.SuspendLayout();
        foreach (var entry in TrayMenuModel.Build(state)) menu.Items.Add(Make(entry, scale));
        menu.ResumeLayout();
    }

    static void DisposeItems(ToolStripItemCollection items)
    {
        var old = items.Cast<ToolStripItem>().ToList();
        items.Clear();
        foreach (var item in old)
        {
            if (item is ToolStripMenuItem mi && mi.HasDropDownItems) DisposeItems(mi.DropDownItems);
            var image = item.Image;
            item.Dispose();
            image?.Dispose();
        }
    }

    ToolStripItem Make(MenuEntry e, float scale)
    {
        switch (e.Kind)
        {
            case MenuEntryKind.Separator:
                return new ToolStripSeparator();
            case MenuEntryKind.NowPlaying:
            {
                var item = new ToolStripMenuItem(e.Title + "\n" + e.Subtitle)
                {
                    Enabled = false,
                    Tag = MenuTextStyle.NowPlaying,
                    AccessibleName = $"Now playing: {e.Title} by {e.Subtitle}",
                };
                if (player.Artwork is Bitmap art)
                {
                    try
                    {
                        item.Image = Ui.RoundedImage(art, Ui.S(34, scale), 6 * scale);
                        item.ImageScaling = ToolStripItemImageScaling.None;
                    }
                    catch { }
                }
                return item;
            }
            case MenuEntryKind.Controls:
                return ControlsRow(e.Checked, scale);
            case MenuEntryKind.Slider:
                return GlowRow(scale);
            case MenuEntryKind.Status:
            {
                var item = new ToolStripMenuItem(e.Title) { Enabled = false };
                var kind = audio.Status.Kind;
                if (kind == BeatStatusKind.Listening) item.Image = Glyphs.Render(Glyph.Waveform, Ui.S(16, scale), SystemColors.MenuText);
                else if (kind == BeatStatusKind.Failed)
                {
                    using var warning = SystemIcons.Warning.ToBitmap();
                    item.Image = new Bitmap(warning, Ui.S(16, scale), Ui.S(16, scale));
                }
                if (item.Image != null) item.ImageScaling = ToolStripItemImageScaling.None;
                return item;
            }
            case MenuEntryKind.Submenu:
            {
                var sub = new ToolStripMenuItem(e.Title);
                sub.DropDown.Renderer = menuRenderer;
                if (e.Id == "colors" && sub.DropDown is ToolStripDropDownMenu dd) dd.ShowCheckMargin = true;
                foreach (var child in e.Children ?? Array.Empty<MenuEntry>()) sub.DropDownItems.Add(Make(child, scale));
                return sub;
            }
            default:
            {
                bool subtitled = e.Subtitle.Length > 0;
                var item = new ToolStripMenuItem(subtitled ? e.Title + "\n" + e.Subtitle : e.Title)
                {
                    Checked = e.Checked,
                    Enabled = e.Enabled,
                    AccessibleName = e.Title,
                };
                if (subtitled)
                {
                    item.Tag = MenuTextStyle.Subtitle;
                    item.AccessibleDescription = e.Subtitle;
                }
                if (e.Id.StartsWith("source:", StringComparison.Ordinal) && Enum.TryParse<ColorSource>(e.Id[7..], out var source))
                {
                    item.Image = Ui.Swatch(SwatchColors(source), scale);
                    item.ImageScaling = ToolStripItemImageScaling.None;
                }
                string id = e.Id;
                item.Click += (_, _) => Run(id);
                return item;
            }
        }
    }

    Vector3[] SwatchColors(ColorSource c) => c switch
    {
        ColorSource.Album => player.DisplayPalette(Settings.Current.ColorStyle) is { Count: > 0 } display
            ? display.Select(r => r.Lab.Srgb).ToArray() : LightEngine.FallbackPalette,
        ColorSource.Custom => new[] { Settings.CustomAColor, Settings.CustomBColor },
        _ => c.Preset() ?? Array.Empty<Vector3>(),
    };

    void Run(string id)
    {
        switch (id)
        {
            case "openPlayer": player.OpenPlayer(); return;
            case "light": Toggle(); return;
            case "pickStart": PickGradientColor(null, 0); return;
            case "pickEnd": PickGradientColor(null, 1); return;
            case "checkUpdates": _ = UpdaterUI.CheckAsync(null, manual: true, Quit); return;
            case "settings": ShowSettings(); return;
            case "quit": Quit(); return;
        }
        int colon = id.IndexOf(':');
        if (colon < 0) return;
        string kind = id[..colon], value = id[(colon + 1)..];
        if (kind == "mode" && Enum.TryParse<AnimationMode>(value, out var mode)) Settings.Update(x => x.Mode = mode);
        else if (kind == "style" && Enum.TryParse<ColorStyle>(value, out var style)) Settings.Update(x => x.ColorStyle = style);
        else if (kind == "source" && Enum.TryParse<ColorSource>(value, out var source)) Settings.Update(x => x.ColorSource = source);
    }

    /// The Mac's controls row: previous, play/pause and next as borderless symbol buttons, 38 × 30
    /// each, 8 apart, centred in a 270 × 34 row.
    ToolStripItem ControlsRow(bool playing, float scale)
    {
        var panel = new Panel { Size = new Size(Ui.S(270, scale), Ui.S(34, scale)), BackColor = MenuBack, Margin = Padding.Empty };
        var specs = new (Glyph Glyph, string Label, float Size, Action Run)[]
        {
            (Glyph.Previous, "Previous Track", 14, player.Previous),
            (playing ? Glyph.Pause : Glyph.Play, playing ? "Pause" : "Play", 17, player.PlayPause),
            (Glyph.Next, "Next Track", 14, player.Next),
        };
        int bw = Ui.S(38, scale), bh = Ui.S(30, scale), gap = Ui.S(8, scale);
        int x = (panel.Width - (3 * bw + 2 * gap)) / 2, y = (panel.Height - bh) / 2;
        foreach (var spec in specs)
        {
            var b = new GlyphButton(spec.Glyph, spec.Label)
            {
                Bounds = new Rectangle(x, y, bw, bh),
                BackColor = MenuBack,
                GlyphColor = SystemColors.MenuText,
            };
            b.SetGlyph(spec.Glyph, spec.Size, scale);
            var run = spec.Run;
            b.Click += (_, _) => run();
            menuTips.SetToolTip(b, spec.Label);
            panel.Controls.Add(b);
            x += bw + gap;
        }
        return new ToolStripControlHost(panel)
        {
            AutoSize = false, Size = panel.Size, Margin = Padding.Empty, Padding = Padding.Empty,
            AccessibleName = "Playback controls",
        };
    }

    /// The Mac's inline Glow slider: label, value ("N %") and a continuous slider in a 270 × 44 row.
    ToolStripItem GlowRow(float scale)
    {
        var s = Settings.Current;
        if (glowTitleFont == null || glowValueFont == null || glowFontScale != scale)
        {
            glowTitleFont?.Dispose();
            glowValueFont?.Dispose();
            glowTitleFont = Ui.Semibold(11, scale);
            glowValueFont = Ui.Font(10, scale);
            glowFontScale = scale;
        }
        var panel = new Panel { Size = new Size(Ui.S(270, scale), Ui.S(44, scale)), BackColor = MenuBack, Margin = Padding.Empty };
        var title = new Label
        {
            Text = "Glow", AutoSize = false, BackColor = MenuBack, ForeColor = SystemColors.GrayText,
            Font = glowTitleFont, UseMnemonic = false,
            Bounds = new Rectangle(Ui.S(20, scale), Ui.S(5, scale), Ui.S(120, scale), Ui.S(16, scale)),
        };
        var value = new Label
        {
            AutoSize = false, BackColor = MenuBack, ForeColor = SystemColors.GrayText, TextAlign = ContentAlignment.MiddleRight,
            Font = glowValueFont, Text = UiText.GlowValue(s.Intensity),
            Bounds = new Rectangle(panel.Width - Ui.S(18 + 80, scale), Ui.S(5, scale), Ui.S(80, scale), Ui.S(16, scale)),
        };
        var slider = new TrackBar
        {
            Minimum = 20, Maximum = 150, SmallChange = 1, LargeChange = 7, TickStyle = TickStyle.None, AutoSize = false,
            BackColor = MenuBack, AccessibleName = "Glow", AccessibleDescription = value.Text,
            Bounds = new Rectangle(Ui.S(18, scale), Ui.S(22, scale), panel.Width - Ui.S(18 + 16, scale), Ui.S(22, scale)),
        };
        slider.Value = Math.Clamp(UiText.Round(s.Intensity * 100), slider.Minimum, slider.Maximum);
        slider.Scroll += (_, _) =>
        {
            double v = slider.Value / 100.0;
            value.Text = UiText.GlowValue(v);
            slider.AccessibleDescription = value.Text;
            Settings.Update(x => x.Intensity = v);
        };
        panel.Controls.Add(title);
        panel.Controls.Add(value);
        panel.Controls.Add(slider);
        return new ToolStripControlHost(panel)
        {
            AutoSize = false, Size = panel.Size, Margin = Padding.Empty, Padding = Padding.Empty, AccessibleName = "Glow",
        };
    }

    /// Picks a gradient colour (the Mac switches to Custom Gradient as the colour panel opens).
    public static void PickGradientColor(IWin32Window? owner, int slot)
    {
        if (Settings.Current.ColorSource != ColorSource.Custom) Settings.Update(x => x.ColorSource = ColorSource.Custom);
        var current = slot == 0 ? Settings.CustomAColor : Settings.CustomBColor;
        if (TitledColorDialog.Pick(owner, slot == 0 ? "Gradient Start Color" : "Gradient End Color", current) is not Vector3 c) return;
        string hex = ColorMath.ToHex(c);
        Settings.Update(x =>
        {
            if (slot == 0) x.CustomA = hex; else x.CustomB = hex;
        });
    }

    void ShowSettings()
    {
        if (settingsForm == null || settingsForm.IsDisposed)
        {
            settingsForm = new SettingsForm(player, audio, Quit);
            settingsForm.FormClosed += (_, _) => settingsForm = null;
        }
        settingsForm.ShowAndActivate();
    }

    void ShowWelcome()
    {
        welcome = new WelcomeForm(player, audio);
        welcome.FormClosed += (_, _) => welcome = null;
        welcome.Show();
        welcome.Activate();
    }

    // MARK: Startup

    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string ApprovedKey = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";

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

    /// Launch at login's state, like SMAppService.status: on, off, turned off by the user in
    /// Windows Settings (needs their approval there), or unavailable from a temporary folder.
    public static StartupState StartupStatus
    {
        get
        {
            try
            {
                var path = Environment.ProcessPath ?? "";
                if (path.StartsWith(Path.GetTempPath(), StringComparison.OrdinalIgnoreCase)) return StartupState.Unavailable;
            }
            catch { }
            if (!StartsWithWindows) return StartupState.Off;
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(ApprovedKey);
                if (key?.GetValue("BeatBorder") is byte[] b && b.Length > 0 && (b[0] & 1) == 1) return StartupState.NeedsApproval;
            }
            catch { }
            return StartupState.On;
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

    void Quit()
    {
        if (quitting) return;
        quitting = true;
        Settings.Changed -= OnSettingsChanged;
        SystemEvents.DisplaySettingsChanged -= OnDisplaySettingsChanged;
        SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged;
        SystemEvents.SessionSwitch -= OnSessionSwitch;
        try { miniPlayer?.ForceClose(); } catch { }
        try
        {
            foreach (Form f in Application.OpenForms.Cast<Form>().ToArray())
            {
                try { if (f is MiniPlayerForm mp) mp.ForceClose(); else f.Close(); } catch { }
            }
        }
        catch { }
        icon.Visible = false;
        renderer.Dispose();
        audio.Dispose();
        player.Dispose();
        turnOnWait.Unregister(null);
        ExitThread();
    }
}
