using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace BeatBorder;

// Everything here is plain data and text: no WinForms, so the parity tests can check it on any OS.
// The tray menu, Settings window, mini player and welcome window render from these models.

/// Beat Sync status, as MusicAudioTap.Status on the Mac. There is no "denied": Windows needs no
/// permission to hear an app. `SystemWide` marks the Windows-only fallback that listens to all sound.
public enum BeatStatusKind { Off, Waiting, Listening, Silent, Failed }

public readonly record struct BeatStatus(BeatStatusKind Kind, string Message = "", bool SystemWide = false);

public static class UiText
{
    /// Swift's `Int(x.rounded())`: halves round away from zero.
    public static int Round(double v) => (int)Math.Round(v, MidpointRounding.AwayFromZero);

    // Slider values (SettingsWindow.swift and StatusMenu.swift).
    public static string GlowValue(double intensity) => $"{Round(intensity / 1.5 * 100)} %";
    public static string WidthValue(double thickness) => $"{Round(thickness)} pt";
    public static string PunchValue(double sensitivity) => sensitivity < 0.01 ? "No flashes" : $"{Round(sensitivity * 100)} %";

    public static string TimingValue(double syncOffset)
    {
        int ms = Round(syncOffset);
        if (ms == 0) return "Automatic";
        return $"{Math.Abs(ms)} ms {(ms < 0 ? "earlier" : "later")}";
    }

    /// "5 ms Earlier" / "5 ms Later": snap to a multiple of 5 first, like the Mac.
    public static double EarlierOffset(double syncOffset) => Math.Max(-100, Math.Round(syncOffset / 5, MidpointRounding.AwayFromZero) * 5 - 5);
    public static double LaterOffset(double syncOffset) => Math.Min(300, Math.Round(syncOffset / 5, MidpointRounding.AwayFromZero) * 5 + 5);

    public static string WidthTitle(AnimationMode mode) => mode == AnimationMode.Lumn ? "Thickness" : "Width";

    public static string MovingLightsHelp(AnimationMode mode) =>
        mode == AnimationMode.Constellation ? "Show a shooting star along the rim." : "Bright lights that travel around the rim.";

    public static string EqualizerHelp(AnimationMode mode) =>
        mode == AnimationMode.Lumn || mode == AnimationMode.Constellation
            ? "Used by the neon modes." : "Bass at the bottom of the screen, highs at the top.";

    public const string WhiteCoverHelp = "Uses the cover’s accent colors across the rim when white covers most of the artwork.";
    public const string HideFromCaptureHelp = "Best effort: some recording apps capture every window regardless.";
    public const string HdrNote = "HDR glow is macOS-only.";
    public const string UpdatesCaption = "BeatBorder checks GitHub for a newer release once a day.";
    public const string LogsCaption = "Windows only: the log helps when something's off.";
    public const string ThemeCaption =
        "Save your look as a small JSON file, or import one someone shared. Themes carry colors, animation, width, glow, quality, frame rate, resolution and beat feel; displays and startup settings stay on this PC.";
    public const string ReduceFlashingFooter =
        "The light never flashes more than three times a second. Reduce Flashing makes every change gentle; it's also on whenever animation effects are turned off in Windows Settings.";
    public const string StarLink = "Star BeatBorder on GitHub";
    public const string StarUrl = "https://github.com/johansimn/BeatBorder";

    public static string QualityNote(Quality q) => q switch
    {
        Quality.Low => "Lower shader detail and half-resolution Native rendering on high-DPI displays. Easiest on the battery.",
        Quality.Normal => "Standard shader detail and beat analysis.",
        _ => "Highest shader detail and fastest beat analysis. 16-bit Display P3 color is macOS-only.",
    };

    public static string FrameRateNote(FrameRateLimit r) => r == FrameRateLimit.Infinite
        ? "No software cap. Runs at your display's maximum refresh rate while the light moves; slow rest states stay low. Battery saver still applies."
        : $"Caps the light at {r.Key()} fps while music plays, limited by your display. Battery saver still applies.";

    public static string ResolutionNote(RenderResolution r) => r switch
    {
        RenderResolution.Native => "Matches your display's native resolution.",
        RenderResolution.K4 or RenderResolution.K5 or RenderResolution.K6 or RenderResolution.K8 =>
            $"Renders the glow at {r.Title()} and supersamples on smaller displays when needed. Uses more CPU and memory.",
        _ => $"Renders the glow at {r.Title()} and scales the long edge to it.",
    };

    public static string LatencyNote(string app, int latencyMs) => latencyMs > 0
        ? $"{app}'s output delay of {latencyMs} ms is compensated automatically. Use Beat Timing to move the flash earlier or later."
        : "The output delay of your speakers or headphones is compensated automatically. Use Beat Timing to move the flash earlier or later.";

    /// The status line in Settings → Beat.
    public static string SettingsBeatStatus(BeatStatus s, string app, bool modeNeedsBeat) => s.Kind switch
    {
        BeatStatusKind.Listening => $"Listening to {app}" + (s.SystemWide ? " (all system sound)" : ""),
        BeatStatusKind.Waiting => "Waiting for music",
        BeatStatusKind.Silent => "Ready",
        BeatStatusKind.Off => modeNeedsBeat ? "Off" : "Off (choose Music Sync, Constellation or Lumn)",
        _ => s.Message,
    };

    /// The Beat Sync line in the tray menu.
    public static string MenuBeatStatus(BeatStatus s, string app, bool playerRunning, bool modeNeedsBeat) => s.Kind switch
    {
        BeatStatusKind.Listening => $"Beat Sync: listening to {app}" + (s.SystemWide ? " (all system sound)" : ""),
        BeatStatusKind.Waiting => playerRunning ? $"Beat Sync: press play in {app}" : "Beat Sync: waiting for music",
        BeatStatusKind.Silent => "Beat Sync: ready",
        BeatStatusKind.Off => modeNeedsBeat ? "Beat Sync: off" : "Beat Sync: off (choose Music Sync, Constellation or Lumn)",
        _ => $"Beat Sync unavailable: {s.Message}",
    };

    public static string TrayTooltip(bool on) => on
        ? "BeatBorder is on — click to turn off, right-click for more"
        : "BeatBorder is off — click to turn on, right-click for more";

    /// Mini player times: m:ss, or h:mm:ss from an hour (Duration.formatted(.time(pattern:))).
    public static string Time(double seconds)
    {
        long s = (long)Math.Floor(Math.Max(seconds, 0));
        if (s >= 3600) return $"{s / 3600}:{s / 60 % 60:00}:{s % 60:00}";
        return $"{s / 60}:{s % 60:00}";
    }

    public static string AppList(IReadOnlyList<string> installed) =>
        installed.Count == 0 ? "Spotify or Apple Music" : string.Join(" and ", installed);
}

/// Output latency of the render endpoint the music plays through. WASAPI reports the shared-mode
/// engine latency (stream latency plus the endpoint buffer); Bluetooth codecs add a delay Windows
/// doesn't report, so a typical A2DP figure is added for Bluetooth endpoints. 35 ms stays the floor
/// for wired outputs: it's what the Windows build used before latency was measured.
public static class OutputLatencyModel
{
    public const double Floor = 0.035;
    public const double Bluetooth = 0.200;

    public static double Seconds(long streamLatencyHns, long devicePeriodHns, bool bluetooth)
    {
        double engine = (Math.Max(streamLatencyHns, 0) + 2 * Math.Max(devicePeriodHns, 0)) / 1e7;
        if (!double.IsFinite(engine) || engine > 1) engine = 0;
        return Math.Max(Floor, engine) + (bluetooth ? Bluetooth : 0);
    }

    /// The device looks like Bluetooth from its enumerator, connector or name.
    public static bool LooksBluetooth(string? enumerator, string? connectedDeviceId, string? friendlyName)
    {
        static bool Has(string? s, string part) => s != null && s.Contains(part, StringComparison.OrdinalIgnoreCase);
        return Has(enumerator, "BTH") || Has(connectedDeviceId, "bthenum") || Has(connectedDeviceId, "bthhfenum")
            || Has(connectedDeviceId, "bthledevice") || Has(friendlyName, "Bluetooth") || Has(friendlyName, "Hands-Free");
    }
}

// MARK: Tray menu

public enum MenuEntryKind { Item, Toggle, Submenu, Separator, NowPlaying, Controls, Slider, Status }

public sealed record MenuEntry(string Id, MenuEntryKind Kind, string Title = "", bool Checked = false, bool Enabled = true,
                               string Subtitle = "", IReadOnlyList<MenuEntry>? Children = null);

/// What the tray menu shows, gathered by TrayApp when the menu opens.
public sealed record TrayMenuState(SettingsData Settings, string? TrackTitle, string? TrackArtist, bool TrackPlaying,
                                   bool PlayerRunning, string ActivePlayer, string? PreferredPlayer, BeatStatus Beat);

/// The Mac status menu (StatusMenu.rebuild), item for item. Everything else lives in Settings.
public static class TrayMenuModel
{
    static readonly MenuEntry Sep = new("-", MenuEntryKind.Separator);

    public static List<MenuEntry> Build(TrayMenuState st)
    {
        var s = st.Settings;
        var items = new List<MenuEntry>();
        if (st.TrackTitle != null)
            items.Add(new("nowPlaying", MenuEntryKind.NowPlaying, st.TrackTitle, Enabled: false, Subtitle: st.TrackArtist ?? ""));
        else if (st.PlayerRunning)
            items.Add(new("nowPlaying", MenuEntryKind.Item, $"{st.ActivePlayer} isn't playing anything", Enabled: false));
        else if (st.PreferredPlayer is string app)
            items.Add(new("openPlayer", MenuEntryKind.Item, $"Open {app}"));
        else
            items.Add(new("nowPlaying", MenuEntryKind.Item, "Install Spotify or Apple Music to sync with music", Enabled: false));
        if (st.TrackTitle != null || st.PlayerRunning)
            items.Add(new("controls", MenuEntryKind.Controls, Checked: st.TrackPlaying));
        items.Add(Sep);

        items.Add(new("light", MenuEntryKind.Toggle, "Light On", s.Enabled));

        var modes = Enum.GetValues<AnimationMode>()
            .Select(m => new MenuEntry("mode:" + m, MenuEntryKind.Toggle, m.Title(), s.Mode == m, Subtitle: m.Subtitle())).ToList();
        items.Add(new("animation", MenuEntryKind.Submenu, "Animation", Children: modes));

        var colors = new List<MenuEntry>();
        foreach (var style in Enum.GetValues<ColorStyle>())
            colors.Add(new("style:" + style, MenuEntryKind.Toggle, style.Title(), s.ColorStyle == style, Subtitle: style.Subtitle()));
        colors.Add(Sep);
        foreach (var c in Enum.GetValues<ColorSource>())
        {
            colors.Add(new("source:" + c, MenuEntryKind.Toggle, c.Title(), s.ColorSource == c));
            if (c == ColorSource.Custom || c == ColorSource.Album) colors.Add(Sep);
        }
        colors.Add(Sep);
        colors.Add(new("pickStart", MenuEntryKind.Item, "Pick Gradient Start Color…"));
        colors.Add(new("pickEnd", MenuEntryKind.Item, "Pick Gradient End Color…"));
        items.Add(new("colors", MenuEntryKind.Submenu, "Colors", Children: colors));
        items.Add(new("glow", MenuEntryKind.Slider, "Glow", Subtitle: UiText.GlowValue(s.Intensity)));
        items.Add(Sep);

        items.Add(new("status", MenuEntryKind.Status,
                      UiText.MenuBeatStatus(st.Beat, st.ActivePlayer, st.PlayerRunning, s.Mode.NeedsBeat()), Enabled: false));
        items.Add(Sep);
        items.Add(new("checkUpdates", MenuEntryKind.Item, "Check for Updates…"));
        items.Add(new("settings", MenuEntryKind.Item, "Settings…"));
        items.Add(new("quit", MenuEntryKind.Item, "Quit BeatBorder"));
        return items;
    }
}

// MARK: Settings window

public enum SettingsRowKind { Toggle, Picker, Choices, Segmented, Caption, Slider, Buttons, Color, Status, Link }

/// One row of a grouped section. `Text` is a caption, a slider's value or a row's note.
public sealed record SettingsRow(string Id, SettingsRowKind Kind, string Label = "", bool Enabled = true, string Help = "", string Text = "");

public sealed record SettingsSection(string Title, IReadOnlyList<SettingsRow> Rows, string Footer = "");

public enum StartupState { Off, On, NeedsApproval, Unavailable }

/// Live values the Settings window shows besides the settings themselves.
public sealed record SettingsContext(string ActivePlayer, int LatencyMs, BeatStatus Beat, StartupState Startup);

/// The Mac's Settings form (SettingsWindow.swift), section by section and row by row.
public static class SettingsModel
{
    public static readonly string[] SectionTitles = { "General", "Light", "Performance", "Theme", "Beat", "Displays", "Updates", "Accessibility", "" };

    public static List<SettingsSection> Build(SettingsData s, SettingsContext c)
    {
        var general = new List<SettingsRow>
        {
            new("enabled", SettingsRowKind.Toggle, "Light on"),
            new("musicSource", SettingsRowKind.Picker, "Music from"),
            new("launchAtLogin", SettingsRowKind.Toggle, "Launch at login", Enabled: c.Startup != StartupState.Unavailable),
        };
        if (c.Startup == StartupState.Unavailable)
            general.Add(new("launchNote", SettingsRowKind.Caption, Text: "Unzip BeatBorder to a folder of its own to launch it at login."));
        else if (c.Startup == StartupState.NeedsApproval)
            general.Add(new("launchApproval", SettingsRowKind.Buttons, Text: "Needs your approval in Windows Settings.", Label: "Open Startup Apps"));
        general.Add(new("miniPlayer", SettingsRowKind.Toggle, "Mini player"));

        var light = new List<SettingsRow>
        {
            new("mode", SettingsRowKind.Choices, "Animation"),
            new("colorSource", SettingsRowKind.Picker, "Colors"),
            new("colorStyle", SettingsRowKind.Segmented, "Color match"),
            new("colorStyleNote", SettingsRowKind.Caption, Text: s.ColorStyle.Subtitle()),
        };
        if (s.ColorSource == ColorSource.Album && s.ColorStyle == ColorStyle.TrueMatch)
            light.Add(new("whiteCoverAccents", SettingsRowKind.Toggle, "Use accent colors on white covers", Help: UiText.WhiteCoverHelp));
        if (s.ColorSource == ColorSource.Custom)
        {
            light.Add(new("customA", SettingsRowKind.Color, "Gradient start"));
            light.Add(new("customB", SettingsRowKind.Color, "Gradient end"));
        }
        light.Add(new("intensity", SettingsRowKind.Slider, "Glow", Text: UiText.GlowValue(s.Intensity)));
        light.Add(new("thickness", SettingsRowKind.Slider, UiText.WidthTitle(s.Mode), Text: UiText.WidthValue(s.Thickness)));
        light.Add(new("movingLights", SettingsRowKind.Toggle, "Moving lights", Enabled: s.Mode != AnimationMode.Lumn,
                      Help: UiText.MovingLightsHelp(s.Mode)));
        light.Add(new("equalizer", SettingsRowKind.Toggle, "Equalizer edges",
                      Enabled: s.Mode != AnimationMode.Lumn && s.Mode != AnimationMode.Constellation, Help: UiText.EqualizerHelp(s.Mode)));

        var performance = new List<SettingsRow>
        {
            new("quality", SettingsRowKind.Picker, "Quality"),
            new("qualityNote", SettingsRowKind.Caption, Text: UiText.QualityNote(s.Quality)),
            new("frameRateLimit", SettingsRowKind.Picker, "Frame rate"),
            new("frameRateNote", SettingsRowKind.Caption, Text: UiText.FrameRateNote(s.FrameRateLimit)),
            new("resolution", SettingsRowKind.Picker, "Resolution"),
            new("resolutionNote", SettingsRowKind.Caption, Text: UiText.ResolutionNote(s.Resolution)),
        };

        var theme = new List<SettingsRow>
        {
            new("themeNote", SettingsRowKind.Caption, Text: UiText.ThemeCaption),
            new("themeButtons", SettingsRowKind.Buttons),
        };

        var beat = new List<SettingsRow>
        {
            new("sensitivity", SettingsRowKind.Slider, "Beat punch", Text: UiText.PunchValue(s.Sensitivity)),
            new("syncOffset", SettingsRowKind.Slider, "Beat timing", Text: UiText.TimingValue(s.SyncOffset)),
            new("timingButtons", SettingsRowKind.Buttons),
            new("latencyNote", SettingsRowKind.Caption, Text: UiText.LatencyNote(c.ActivePlayer, c.LatencyMs)),
            new("beatStatus", SettingsRowKind.Status, Text: UiText.SettingsBeatStatus(c.Beat, c.ActivePlayer, s.Mode.NeedsBeat())),
        };

        var displays = new List<SettingsRow>
        {
            new("displays", SettingsRowKind.Picker, "Show on"),
            new("hdr", SettingsRowKind.Toggle, "HDR glow", Enabled: false, Help: UiText.HdrNote),
            new("hdrNote", SettingsRowKind.Caption, Text: UiText.HdrNote),
            new("hideFromCapture", SettingsRowKind.Toggle, "Hide glow in screen recordings", Help: UiText.HideFromCaptureHelp),
        };

        var updates = new List<SettingsRow>
        {
            new("autoCheckUpdates", SettingsRowKind.Toggle, "Check for updates automatically"),
            new("updatesRow", SettingsRowKind.Buttons, "Check for Updates…", Text: UiText.UpdatesCaption),
            new("logsRow", SettingsRowKind.Buttons, "Open Log Folder", Text: UiText.LogsCaption),
        };

        var sections = new List<SettingsSection>
        {
            new("General", general),
            new("Light", light),
            new("Performance", performance),
            new("Theme", theme),
            new("Beat", beat),
            new("Displays", displays),
            new("Updates", updates),
            new("Accessibility", new[] { new SettingsRow("reduceFlashing", SettingsRowKind.Toggle, "Reduce flashing") }, UiText.ReduceFlashingFooter),
        };
        if (!s.HideStarPrompt)
            sections.Add(new("", new[] { new SettingsRow("star", SettingsRowKind.Link, UiText.StarLink) }));
        return sections;
    }
}

/// Grouped-form geometry in 96-dpi pixels (Mac points), shared by the Settings window and its test.
public static class SettingsLayout
{
    public const int ClientWidth = 480, ClientHeight = 720;
    public const int Margin = 20, Inset = 12, HeaderHeight = 26, SectionGap = 14, FooterGap = 6;
    public const int RowHeight = 34, ChoiceHeight = 38, ChoicesHeaderHeight = 28, StatusHeight = 30, LinkHeight = 32;
    public const int PickerWidth = 210, SliderValueWidth = 72, SegmentedWidth = 300, ButtonHeight = 26, CornerRadius = 10;

    public sealed record Placement(string Id, int X, int Y, int Width, int Height);
    public sealed record Card(int X, int Y, int Width, int Height, IReadOnlyList<int> Dividers);

    public sealed class Result
    {
        public readonly List<Placement> Rows = new();
        public readonly List<Placement> Headers = new();
        public readonly List<Placement> Footers = new();
        public readonly List<Card> Cards = new();
        public int Height;
        public Placement Row(string id) => Rows.First(r => r.Id == id);
    }

    /// `measure(text, width)` returns the wrapped height of caption text in 96-dpi pixels.
    public static Result Compute(IReadOnlyList<SettingsSection> sections, int width, Func<string, int, int> measure,
                                 int choiceCount = 6)
    {
        var res = new Result();
        int cardX = Margin, cardW = Math.Max(width - 2 * Margin, 200), innerW = cardW - 2 * Inset;
        int y = 8;
        foreach (var sec in sections)
        {
            if (sec.Title.Length > 0)
            {
                res.Headers.Add(new(sec.Title, cardX + 4, y, cardW - 4, HeaderHeight - 6));
                y += HeaderHeight;
            }
            else y += 4;
            int top = y;
            var dividers = new List<int>();
            for (int i = 0; i < sec.Rows.Count; i++)
            {
                var row = sec.Rows[i];
                int h = RowHeightFor(row, innerW, measure, choiceCount);
                res.Rows.Add(new(row.Id, cardX + Inset, y, innerW, h));
                y += h;
                if (i < sec.Rows.Count - 1) dividers.Add(y);
            }
            res.Cards.Add(new(cardX, top, cardW, y - top, dividers));
            if (sec.Footer.Length > 0)
            {
                int fh = measure(sec.Footer, cardW - 8);
                res.Footers.Add(new(sec.Title, cardX + 4, y + FooterGap, cardW - 8, fh));
                y += FooterGap + fh;
            }
            y += SectionGap;
        }
        res.Height = y + 6;
        return res;
    }

    public static int RowHeightFor(SettingsRow row, int innerWidth, Func<string, int, int> measure, int choiceCount = 6) => row.Kind switch
    {
        SettingsRowKind.Choices => ChoicesHeaderHeight + choiceCount * ChoiceHeight,
        SettingsRowKind.Caption => measure(row.Text, innerWidth) + 14,
        SettingsRowKind.Buttons when row.Text.Length > 0 =>
            Math.Max(RowHeight + 4, measure(row.Text, innerWidth - ButtonsWidth(row) - 12) + 16),
        SettingsRowKind.Buttons => RowHeight + 4,
        SettingsRowKind.Status => StatusHeight,
        SettingsRowKind.Link => LinkHeight,
        _ => RowHeight,
    };

    /// Width of a Buttons row's single button (rows with a caption have one button on the right).
    public static int ButtonsWidth(SettingsRow row) => row.Label.Length == 0 ? 0 : Math.Max(96, 16 + 7 * row.Label.Length);

    /// A rough text measure for tests: Segoe UI caption text at about 6 px per character, 15 px lines.
    public static int EstimateText(string text, int width)
    {
        int perLine = Math.Max(8, width / 6);
        int lines = 0;
        foreach (var para in text.Split('\n'))
        {
            int len = 0;
            int count = 1;
            foreach (var word in para.Split(' '))
            {
                if (len > 0 && len + 1 + word.Length > perLine) { count++; len = word.Length; }
                else len += (len > 0 ? 1 : 0) + word.Length;
            }
            lines += count;
        }
        return Math.Max(1, lines) * 15;
    }
}

// MARK: Mini player and welcome geometry (96-dpi pixels = Mac points)

public static class MiniPlayerLayout
{
    public const int Width = 320, Height = 96, Padding = 13, Art = 70, ArtRadius = 12, Gap = 12, CornerRadius = 22;
    public const int TextX = Padding + Art + Gap;                 // 95
    public const int TextWidth = Width - TextX - Padding;         // 212
    public const int TitleHeight = 17, ArtistHeight = 15, ProgressHeight = 12, ControlsHeight = 18, Spacing = 4;
    public const int ButtonWidth = 22, ButtonHeight = 18, ButtonSpacing = 18, OpenButtonHeight = 22;
    /// Default origin: 20 from the right edge of the work area and 24 below its top (the Mac's
    /// `v.maxX - 340, v.maxY - 120` for a 320 × 96 panel).
    public const int RightMargin = 20, TopMargin = 24;

    /// Top of the text column: centred against the artwork like the Mac's HStack.
    public static int ColumnTop(bool hasTrack, bool showsOpenButton)
    {
        int h = TitleHeight + Spacing + ArtistHeight;
        if (hasTrack) h += Spacing + ProgressHeight + Spacing + ControlsHeight + 1;
        else if (showsOpenButton) h += 2 + Spacing + OpenButtonHeight;
        return Padding + (Art - h) / 2;
    }
}

public static class WelcomeLayout
{
    public const int Width = 520, Height = 560, Padding = 32, Icon = 56, StepCircle = 28, StepGap = 14, Spacing = 22;
    public const int ButtonWidth = 84, DoneWidth = 88, DoneHeight = 32;
    public const string Title = "Welcome to BeatBorder";
    public const string Subtitle = "A neon glow around your screen in the colors of what's playing, moving with the music. Windows needs no permissions; two quick checks make sure it works.";
    public const string Step1 = "See what's playing";
    public const string Step2 = "Move with the beat";
    public const string LaunchAtLogin = "Open BeatBorder when I log in";
    public const string Footer = "Click the tray icon to turn the light on or off; right-click it for more.";

    public static string Step1Detail(string apps) =>
        $"BeatBorder reads the song and its album art from {apps} through Windows' media controls, and lets you play, pause and skip from the tray.";
    public static string Step2Detail(string apps) =>
        $"BeatBorder listens to {apps} only, live and in memory. Nothing is recorded or saved.";
}

/// Remembered window positions (the Mac's frame autosave names), in %APPDATA%\BeatBorder.
public static class WindowFrames
{
    static readonly object gate = new();
    static string FilePath => Path.Combine(Settings.Folder, "window-frames.json");

    public static (int X, int Y)? Load(string name)
    {
        lock (gate)
        {
            try
            {
                if (!File.Exists(FilePath)) return null;
                var map = JsonSerializer.Deserialize<Dictionary<string, int[]>>(File.ReadAllText(FilePath));
                if (map != null && map.TryGetValue(name, out var p) && p.Length == 2) return (p[0], p[1]);
            }
            catch { }
            return null;
        }
    }

    public static void Save(string name, int x, int y)
    {
        lock (gate)
        {
            try
            {
                Dictionary<string, int[]> map = new();
                if (File.Exists(FilePath))
                    map = JsonSerializer.Deserialize<Dictionary<string, int[]>>(File.ReadAllText(FilePath)) ?? new();
                map[name] = new[] { x, y };
                File.WriteAllText(FilePath, JsonSerializer.Serialize(map));
            }
            catch { }
        }
    }

    /// A window at `x, y` of the given size is usable if a decent part of it lies on some screen.
    public static bool IsOnScreen(int x, int y, int width, int height, IEnumerable<(int X, int Y, int W, int H)> screens,
                                  int insetX = 40, int insetY = 30)
    {
        int l = x + insetX, t = y + insetY, r = x + width - insetX, b = y + height - insetY;
        if (r <= l || b <= t) { l = x; t = y; r = x + width; b = y + height; }
        return screens.Any(s => l < s.X + s.W && r > s.X && t < s.Y + s.H && b > s.Y);
    }
}
