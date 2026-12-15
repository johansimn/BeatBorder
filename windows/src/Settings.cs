using System;
using System.Collections.Generic;
using System.IO;
using System.Numerics;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeatBorder;

public enum AnimationMode { MusicSync, Lumn, Flow, Idle, Still }
public enum ColorStyle { TrueMatch, Vibrant, TrueNeutrals }
public enum ColorSource { Album, Custom, Sunset, Ocean, Neon, Aurora, Mono, TrueWhite, TrueBlack }
public enum Quality { Low, Normal, Extreme }
public enum MusicSource { Automatic, Spotify, AppleMusic }
public enum DisplayScope { All, Main }

static class Names
{
    public static string Title(this AnimationMode m) => m switch
    {
        AnimationMode.MusicSync => "Music Sync",
        AnimationMode.Lumn => "Lumn",
        AnimationMode.Flow => "Flow",
        AnimationMode.Idle => "Calm",
        _ => "Still",
    };

    public static string Subtitle(this AnimationMode m) => m switch
    {
        AnimationMode.MusicSync => "Pulses with the beat of what's playing",
        AnimationMode.Lumn => "Wide, soft album-color wash that swells to the beat",
        AnimationMode.Flow => "Colors drift around the screen",
        AnimationMode.Idle => "Slow, gentle breathing",
        _ => "A steady glow",
    };

    /// Modes that listen to the music for beats (and need audio access).
    public static bool NeedsBeat(this AnimationMode m) => m == AnimationMode.MusicSync || m == AnimationMode.Lumn;

    /// Laps per second of the travelling lights.
    public static double TravelSpeed(this AnimationMode m) => m switch
    {
        AnimationMode.MusicSync => 0.045, AnimationMode.Lumn => 0.40, AnimationMode.Flow => 0.07,
        AnimationMode.Idle => 0.02, _ => 0,
    };

    /// Revolutions of the colour gradient around the screen per second.
    public static double FlowSpeed(this AnimationMode m) => m switch
    {
        AnimationMode.MusicSync => 0.035, AnimationMode.Lumn => 0.47, AnimationMode.Flow => 0.06,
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

    /// Frame rate while music drives the light (capped by the display's own refresh rate).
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
    public Quality Quality { get; set; } = Quality.Normal;
    public bool ReduceFlashing { get; set; } = false;
    public MusicSource MusicSource { get; set; } = MusicSource.Automatic;
    public bool WelcomeShown { get; set; } = false;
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

    static readonly JsonSerializerOptions json = new()
    {
        WriteIndented = true,
        Converters = { new JsonStringEnumConverter() },
    };

    static SettingsData Load()
    {
        try
        {
            if (File.Exists(FilePath))
                return JsonSerializer.Deserialize<SettingsData>(File.ReadAllText(FilePath), json) ?? new SettingsData();
        }
        catch (Exception e) { Log.Write("Settings unreadable, using defaults: " + e.Message); }
        return new SettingsData();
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
            try { File.WriteAllText(FilePath, JsonSerializer.Serialize(copy, json)); }
            catch (Exception e) { Log.Write("Couldn't save settings: " + e.Message); }
        }
        Changed?.Invoke();
    }

    public static Vector3 CustomAColor => ColorMath.ParseHex(current.CustomA) ?? ColorMath.Hex(0xFF3CAC);
    public static Vector3 CustomBColor => ColorMath.ParseHex(current.CustomB) ?? ColorMath.Hex(0x2B86C5);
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
