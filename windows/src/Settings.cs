using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Numerics;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeatBorder;

public enum AnimationMode { MusicSync, Constellation, Lumn, Flow, Idle, Still }
public enum ColorStyle { TrueMatch, Vibrant, TrueNeutrals }
public enum ColorSource { Album, Custom, Sunset, Ocean, Neon, Aurora, Mono, TrueWhite, TrueBlack }
public enum Quality { Low, Normal, Extreme }
public enum MusicSource { Automatic, Spotify, AppleMusic }
public enum DisplayScope { All, Main }

/// Frame-rate cap. Infinite leaves the rate to the display's own refresh rate. Values match the
/// Mac and Linux apps ("30" ... "480", "infinite").
public enum FrameRateLimit { Fps30, Fps60, Fps75, Fps90, Fps100, Fps120, Fps144, Fps165, Fps180, Fps240, Fps360, Fps480, Infinite }

/// Glow texture resolution. Native follows the display's backing resolution; fixed presets scale
/// the screen's long edge to the preset (supersampling when the preset is larger than the display).
public enum RenderResolution { Native, P360, P480, P720, P1080, K2, K4, K5, K6, K8 }

public static class FrameRateLimitExtensions
{
    public static string Key(this FrameRateLimit limit) => limit switch
    {
        FrameRateLimit.Fps30 => "30",
        FrameRateLimit.Fps60 => "60",
        FrameRateLimit.Fps75 => "75",
        FrameRateLimit.Fps90 => "90",
        FrameRateLimit.Fps100 => "100",
        FrameRateLimit.Fps120 => "120",
        FrameRateLimit.Fps144 => "144",
        FrameRateLimit.Fps165 => "165",
        FrameRateLimit.Fps180 => "180",
        FrameRateLimit.Fps240 => "240",
        FrameRateLimit.Fps360 => "360",
        FrameRateLimit.Fps480 => "480",
        _ => "infinite",
    };

    /// Fixed cap in frames per second, or null for no software cap.
    public static float? Fps(this FrameRateLimit limit) =>
        limit == FrameRateLimit.Infinite ? null : float.Parse(limit.Key(), System.Globalization.CultureInfo.InvariantCulture);

    public static string Title(this FrameRateLimit limit) => limit == FrameRateLimit.Infinite ? "Infinite" : limit.Key() + " fps";

    public static bool TryParse(string? value, out FrameRateLimit limit)
    {
        limit = FrameRateLimit.Infinite;
        if (string.IsNullOrWhiteSpace(value)) return false;
        var s = value.Trim().ToLowerInvariant();
        if (s.StartsWith("fps", StringComparison.Ordinal)) s = s.Substring(3);
        switch (s)
        {
            case "30": limit = FrameRateLimit.Fps30; return true;
            case "60": limit = FrameRateLimit.Fps60; return true;
            case "75": limit = FrameRateLimit.Fps75; return true;
            case "90": limit = FrameRateLimit.Fps90; return true;
            case "100": limit = FrameRateLimit.Fps100; return true;
            case "120": limit = FrameRateLimit.Fps120; return true;
            case "144": limit = FrameRateLimit.Fps144; return true;
            case "165": limit = FrameRateLimit.Fps165; return true;
            case "180": limit = FrameRateLimit.Fps180; return true;
            case "240": limit = FrameRateLimit.Fps240; return true;
            case "360": limit = FrameRateLimit.Fps360; return true;
            case "480": limit = FrameRateLimit.Fps480; return true;
            case "infinite":
            case "inf":
            case "uncapped":
            case "max":
                limit = FrameRateLimit.Infinite; return true;
            default:
                return Enum.TryParse(value.Trim(), true, out limit);
        }
    }
}

public static class RenderResolutionExtensions
{
    public static string Key(this RenderResolution resolution) => resolution switch
    {
        RenderResolution.Native => "native",
        RenderResolution.P360 => "360p",
        RenderResolution.P480 => "480p",
        RenderResolution.P720 => "720p",
        RenderResolution.P1080 => "1080p",
        RenderResolution.K2 => "2k",
        RenderResolution.K4 => "4k",
        RenderResolution.K5 => "5k",
        RenderResolution.K6 => "6k",
        RenderResolution.K8 => "8k",
        _ => "native",
    };

    public static string Title(this RenderResolution resolution) => resolution switch
    {
        RenderResolution.Native => "Display (Native)",
        RenderResolution.P360 => "360p",
        RenderResolution.P480 => "480p",
        RenderResolution.P720 => "720p",
        RenderResolution.P1080 => "1080p",
        RenderResolution.K2 => "2K",
        RenderResolution.K4 => "4K",
        RenderResolution.K5 => "5K",
        RenderResolution.K6 => "6K",
        RenderResolution.K8 => "8K",
        _ => "Display (Native)",
    };

    /// Landscape target size in pixels for fixed presets.
    public static (int Width, int Height)? PixelSize(this RenderResolution resolution) => resolution switch
    {
        RenderResolution.P360 => (640, 360),
        RenderResolution.P480 => (854, 480),
        RenderResolution.P720 => (1280, 720),
        RenderResolution.P1080 => (1920, 1080),
        RenderResolution.K2 => (2560, 1440),
        RenderResolution.K4 => (3840, 2160),
        RenderResolution.K5 => (5120, 2880),
        RenderResolution.K6 => (6016, 3384),
        RenderResolution.K8 => (7680, 4320),
        _ => null,
    };

    public static float? TargetLongEdge(this RenderResolution resolution)
    {
        var size = resolution.PixelSize();
        return size is { } s ? Math.Max(s.Width, s.Height) : null;
    }

    /// Pixels per point for the glow texture on a display with `logicalWidth` × `logicalHeight`
    /// points backed at `backing` pixels per point. Mirrors RenderResolution.renderScale on macOS.
    public static float RenderScale(this RenderResolution resolution, float logicalWidth, float logicalHeight, float backing, Quality quality)
    {
        var target = resolution.TargetLongEdge();
        if (target is null) return quality.RenderScale(backing);
        float logical = MathF.Max(MathF.Max(logicalWidth, logicalHeight), 1f);
        float baseScale = MathF.Max(backing, 1f);
        float requested = target.Value / logical;
        float maxScale = MathF.Max(baseScale * 4f, 4f);
        return Math.Clamp(requested, 0.125f, maxScale);
    }

    public static bool TryParse(string? value, out RenderResolution resolution)
    {
        resolution = RenderResolution.Native;
        if (string.IsNullOrWhiteSpace(value)) return false;
        switch (value.Trim().ToLowerInvariant())
        {
            case "native":
            case "display":
            case "display (native)": resolution = RenderResolution.Native; return true;
            case "360p":
            case "360":
            case "p360": resolution = RenderResolution.P360; return true;
            case "480p":
            case "480":
            case "p480": resolution = RenderResolution.P480; return true;
            case "720p":
            case "720":
            case "p720": resolution = RenderResolution.P720; return true;
            case "1080p":
            case "1080":
            case "p1080": resolution = RenderResolution.P1080; return true;
            case "2k":
            case "1440p":
            case "k2": resolution = RenderResolution.K2; return true;
            case "4k":
            case "2160p":
            case "k4": resolution = RenderResolution.K4; return true;
            case "5k":
            case "k5": resolution = RenderResolution.K5; return true;
            case "6k":
            case "k6": resolution = RenderResolution.K6; return true;
            case "8k":
            case "4320p":
            case "k8": resolution = RenderResolution.K8; return true;
            default:
                return Enum.TryParse(value.Trim(), true, out resolution);
        }
    }
}

public sealed class FrameRateLimitJsonConverter : JsonConverter<FrameRateLimit>
{
    public override FrameRateLimit Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Number && reader.TryGetInt32(out int n))
        {
            if (FrameRateLimitExtensions.TryParse(n.ToString(System.Globalization.CultureInfo.InvariantCulture), out var fromNumber)) return fromNumber;
        }
        else if (reader.TokenType == JsonTokenType.String)
        {
            if (FrameRateLimitExtensions.TryParse(reader.GetString(), out var fromString)) return fromString;
        }
        throw new JsonException("Unknown frameRateLimit value.");
    }

    public override void Write(Utf8JsonWriter writer, FrameRateLimit value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.Key());
}

public sealed class RenderResolutionJsonConverter : JsonConverter<RenderResolution>
{
    public override RenderResolution Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.String && RenderResolutionExtensions.TryParse(reader.GetString(), out var resolution))
            return resolution;
        throw new JsonException("Unknown resolution value.");
    }

    public override void Write(Utf8JsonWriter writer, RenderResolution value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.Key());
}

static class Names
{
    public static string Title(this AnimationMode m) => m switch
    {
        AnimationMode.MusicSync => "Music Sync",
        AnimationMode.Constellation => "Constellation",
        AnimationMode.Lumn => "Lumn",
        AnimationMode.Flow => "Flow",
        AnimationMode.Idle => "Calm",
        _ => "Still",
    };

    public static string Subtitle(this AnimationMode m) => m switch
    {
        AnimationMode.MusicSync => "Pulses with the beat of what's playing",
        AnimationMode.Constellation => "Stars link and twinkle around the rim with the beat",
        AnimationMode.Lumn => "Wide, soft album-color wash that swells to the beat",
        AnimationMode.Flow => "Colors drift around the screen",
        AnimationMode.Idle => "Slow, gentle breathing",
        _ => "A steady glow",
    };

    /// Modes that listen to the music for beats (and need audio access).
    public static bool NeedsBeat(this AnimationMode m) =>
        m == AnimationMode.MusicSync || m == AnimationMode.Constellation || m == AnimationMode.Lumn;

    /// Laps per second of the travelling lights.
    public static double TravelSpeed(this AnimationMode m) => m switch
    {
        AnimationMode.MusicSync => 0.045, AnimationMode.Constellation => 0.075,
        AnimationMode.Lumn => 0.40, AnimationMode.Flow => 0.07,
        AnimationMode.Idle => 0.02, _ => 0,
    };

    /// Revolutions of the colour gradient around the screen per second.
    public static double FlowSpeed(this AnimationMode m) => m switch
    {
        AnimationMode.MusicSync => 0.035, AnimationMode.Constellation => 0.018,
        AnimationMode.Lumn => 0.47, AnimationMode.Flow => 0.06,
        AnimationMode.Idle => 0.012, _ => 0,
    };

    public static string Title(this ColorStyle s) => s switch
    {
        ColorStyle.TrueMatch => "True Match",
        ColorStyle.Vibrant => "Vibrant",
        _ => "True Whites & Blacks",
    };

    public static string Subtitle(this ColorStyle s) => s switch
    {
        ColorStyle.TrueMatch => "Faithful wide-gamut album colors without white haze",
        ColorStyle.Vibrant => "Vivid, high-chroma color boost across the border",
        _ => "Faithful album colors with pure white and true black preserved exactly",
    };

    public static string Title(this ColorSource s) => s switch
    {
        ColorSource.Album => "Album Art",
        ColorSource.Custom => "Custom Gradient",
        ColorSource.Sunset => "Sunset",
        ColorSource.Ocean => "Ocean",
        ColorSource.Neon => "Neon",
        ColorSource.Aurora => "Aurora",
        ColorSource.Mono => "Moonlight",
        ColorSource.TrueWhite => "True White",
        _ => "True Black",
    };

    public static Vector3[]? Preset(this ColorSource s)
    {
        static Vector3 c(uint h) => ColorMath.Hex(h);
        return s switch
        {
            ColorSource.Sunset => new[] { c(0xFF5E62), c(0xFF9966), c(0xFFC371), c(0xFF4E8A) },
            ColorSource.Ocean => new[] { c(0x00C6FF), c(0x0072FF), c(0x00F5D4), c(0x3A86FF) },
            ColorSource.Neon => new[] { c(0xFF00E5), c(0x00F0FF), c(0x7B2FFF), c(0xFF2E63) },
            ColorSource.Aurora => new[] { c(0x00FFA3), c(0x03E1FF), c(0xDC1FFF), c(0x00FF6A) },
            ColorSource.Mono => new[] { c(0x9BB4FF), c(0x6E8EFF), c(0xC2D1FF), c(0x88A5FF) },
            ColorSource.TrueWhite => new[] { c(0xFFFFFF) },
            ColorSource.TrueBlack => new[] { c(0x000000) },
            _ => null,
        };
    }

    public static string Title(this Quality q) => q switch
    {
        Quality.Low => "Battery Saver", Quality.Normal => "Balanced", _ => "Maximum",
    };

    /// Pixels per point for the glow. The light is soft, so Low renders at 1x on high-DPI displays.
    public static float RenderScale(this Quality q, float backing) => q == Quality.Low ? 1f : MathF.Max(backing, 1f);

    /// Legacy frame rate for the quality preset (kept for callers and old tests).
    public static float MusicFrameRate(this Quality q) => q switch { Quality.Low => 30, Quality.Normal => 60, _ => 120 };

    /// Audio analysis hop in samples (detection latency is about one hop).
    public static int AnalysisHop(this Quality q) => q switch { Quality.Low => 512, Quality.Normal => 256, _ => 128 };

    /// 0, 1, 2 for the renderer.
    public static int Level(this Quality q) => (int)q;

    public static string Title(this MusicSource s) => s switch
    {
        MusicSource.Automatic => "Automatic", MusicSource.Spotify => "Spotify", _ => "Apple Music",
    };
}

/// Everything BeatBorder remembers, saved as JSON in %APPDATA%\BeatBorder\settings.json. A published
/// instance is never changed again (Update makes a copy), so the render and audio threads can read
/// `Settings.Current` at any time without locks.
public sealed record SettingsData
{
    public bool Enabled { get; set; } = true;
    public AnimationMode Mode { get; set; } = AnimationMode.MusicSync;
    public ColorSource ColorSource { get; set; } = ColorSource.Album;
    public ColorStyle ColorStyle { get; set; } = ColorStyle.Vibrant;
    /// Use the cover's accent colours across the rim when white covers most of the artwork.
    public bool WhiteCoverAccents { get; set; } = false;
    /// Overall brightness of the glow, 0.2 ... 1.5.
    public double Intensity { get; set; } = 0.85;
    /// Glow reach in points (1/96 inch), 20 ... 500.
    public double Thickness { get; set; } = 60;
    /// "Beat Punch", 0 ... 1. 0 means no beat flashes at all.
    public double Sensitivity { get; set; } = 0.6;
    public DisplayScope Displays { get; set; } = DisplayScope.All;
    public string CustomA { get; set; } = "#FF3CAC";
    public string CustomB { get; set; } = "#2B86C5";
    /// Extra delay applied to beats, in milliseconds (Bluetooth headphones need 150-250).
    public double SyncOffset { get; set; } = 0;
    public bool HideFromCapture { get; set; } = false;
    public bool MovingLights { get; set; } = true;
    public bool Equalizer { get; set; } = true;
    public Quality Quality { get; set; } = Quality.Extreme;
    /// Cap for the active frame rate. Infinite leaves it to the display's maximum refresh rate.
    [JsonPropertyName("frameRateLimit")]
    public FrameRateLimit FrameRateLimit { get; set; } = FrameRateLimit.Infinite;
    /// Resolution of the glow textures: the display's native backing or a fixed preset.
    [JsonPropertyName("resolution")]
    public RenderResolution Resolution { get; set; } = RenderResolution.Native;
    [JsonPropertyName("autoCheckUpdates")]
    public bool AutoCheckUpdates { get; set; } = true;
    [JsonPropertyName("miniPlayer")]
    public bool MiniPlayer { get; set; } = false;
    public bool ReduceFlashing { get; set; } = false;
    public MusicSource MusicSource { get; set; } = MusicSource.Automatic;
    /// The welcome window has been completed (the Mac's onboardingDone).
    public bool WelcomeShown { get; set; } = false;
    /// HDR glow (macOS only). Kept so themes from a Mac round-trip unchanged.
    [JsonPropertyName("hdr")]
    public bool Hdr { get; set; } = false;
    /// The Settings window's "Star BeatBorder on GitHub" row was dismissed.
    [JsonPropertyName("hideStarPrompt")]
    public bool HideStarPrompt { get; set; } = false;
}

static class Settings
{
    static readonly object gate = new();
    static volatile SettingsData current = Load();

    public static SettingsData Current => current;

    /// Raised on the thread that made the change (the UI thread).
    public static event Action? Changed;

    public static string Folder
    {
        get
        {
            // The env override keeps tests and portable runs away from the user's real settings.
            var dir = Environment.GetEnvironmentVariable("BEATBORDER_DATA_DIR");
            if (string.IsNullOrEmpty(dir))
                dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "BeatBorder");
            Directory.CreateDirectory(dir);
            return dir;
        }
    }

    static string FilePath => Path.Combine(Folder, "settings.json");

    internal static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true,
        Converters = { new FrameRateLimitJsonConverter(), new RenderResolutionJsonConverter(), new JsonStringEnumConverter() },
    };

    static SettingsData Load()
    {
        try
        {
            if (File.Exists(FilePath))
            {
                string text = File.ReadAllText(FilePath);
                var data = JsonSerializer.Deserialize<SettingsData>(text, Json) ?? new SettingsData();
                // Someone upgrading from a build without the welcome window has used BeatBorder
                // already: no welcome for them (the Mac's hasEarlierPreferences).
                if (!data.WelcomeShown && !HasKey(text, nameof(SettingsData.WelcomeShown))) data.WelcomeShown = true;
                return data;
            }
        }
        catch (Exception e) { Log.Write("Settings unreadable, using defaults: " + e.Message); }
        return new SettingsData();
    }

    static bool HasKey(string json, string key)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            return doc.RootElement.ValueKind == JsonValueKind.Object
                && doc.RootElement.EnumerateObject().Any(p => string.Equals(p.Name, key, StringComparison.OrdinalIgnoreCase));
        }
        catch { return false; }
    }

    public static void Update(Action<SettingsData> change)
    {
        lock (gate)
        {
            var copy = current with { };
            change(copy);
            copy.Intensity = Math.Clamp(copy.Intensity, 0.2, 1.5);
            copy.Thickness = Math.Clamp(copy.Thickness, 20, 500);
            copy.Sensitivity = Math.Clamp(copy.Sensitivity, 0, 1);
            copy.SyncOffset = Math.Clamp(copy.SyncOffset, -100, 300);
            current = copy;
            try { File.WriteAllText(FilePath, JsonSerializer.Serialize(copy, Json)); }
            catch (Exception e) { Log.Write("Couldn't save settings: " + e.Message); }
        }
        Changed?.Invoke();
    }

    /// The custom gradient colours in sRGB. Wide-gamut `p3:` values (from a Mac theme) are mapped
    /// into sRGB here and stored unchanged, so exporting the theme again keeps them.
    public static Vector3 CustomAColor => ColorMath.ParseColor(current.CustomA) ?? ColorMath.Hex(0xFF3CAC);
    public static Vector3 CustomBColor => ColorMath.ParseColor(current.CustomB) ?? ColorMath.Hex(0x2B86C5);
}

static class Log
{
    static readonly object gate = new();

    public static void Write(string message)
    {
        try
        {
            lock (gate)
            {
                var path = Path.Combine(Settings.Folder, "beatborder.log");
                var info = new FileInfo(path);
                if (info.Exists && info.Length > 512 * 1024) info.Delete();
                File.AppendAllText(path, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff}  {message}{Environment.NewLine}");
            }
        }
        catch { }
    }
}
