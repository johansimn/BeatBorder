using System;
using System.IO;
using System.Numerics;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeatBorder;

/// A portable BeatBorder look, matching the macOS `BeatBorderTheme` JSON schema (version 1).
/// Only appearance and beat-feel values travel; displays and startup settings stay local. Keys are
/// written in sorted order like the Mac's `.sortedKeys` encoder.
public sealed class BeatBorderTheme
{
    [JsonPropertyOrder(18)] public int Version { get; set; } = 1;
    [JsonPropertyOrder(10)] public string Name { get; set; } = "My BeatBorder";
    [JsonPropertyOrder(8)] public string Mode { get; set; } = "musicSync";
    [JsonPropertyOrder(0)] public string ColorSource { get; set; } = "album";
    [JsonPropertyOrder(1)] public string ColorStyle { get; set; } = "vibrant";
    [JsonPropertyOrder(7)] public double Intensity { get; set; } = 0.85;
    [JsonPropertyOrder(17)] public double Thickness { get; set; } = 60.0;
    [JsonPropertyOrder(15)] public double Sensitivity { get; set; } = 0.6;
    [JsonPropertyOrder(11)] public string Quality { get; set; } = "extreme";
    [JsonPropertyOrder(5)] public string? FrameRateLimit { get; set; } = "infinite";
    [JsonPropertyOrder(14)] public string? Resolution { get; set; } = "native";
    [JsonPropertyOrder(4)] public bool Equalizer { get; set; } = true;
    [JsonPropertyOrder(9)] public bool MovingLights { get; set; } = true;
    [JsonPropertyOrder(12)] public bool ReduceFlashing { get; set; } = false;
    [JsonPropertyOrder(19)] public bool WhiteCoverAccents { get; set; } = false;
    [JsonPropertyOrder(16)] public double SyncOffset { get; set; } = 0.0;
    [JsonPropertyOrder(2)] public string CustomA { get; set; } = "#FF3CAC";
    [JsonPropertyOrder(3)] public string CustomB { get; set; } = "#2B86C5";
    /// HDR glow is macOS-only; it's carried through so a Mac theme keeps it.
    [JsonPropertyOrder(6)] public bool? Hdr { get; set; }
}

public static class ThemeIO
{
    static readonly JsonSerializerOptions json = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    static string ModeKey(AnimationMode mode) => mode switch
    {
        AnimationMode.MusicSync => "musicSync",
        AnimationMode.Constellation => "constellation",
        AnimationMode.Lumn => "lumn",
        AnimationMode.Flow => "flow",
        AnimationMode.Idle => "idle",
        _ => "still",
    };

    static AnimationMode? ParseMode(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "musicsync" or "music_sync" => AnimationMode.MusicSync,
        "constellation" => AnimationMode.Constellation,
        "lumn" => AnimationMode.Lumn,
        "flow" => AnimationMode.Flow,
        "idle" or "calm" => AnimationMode.Idle,
        "still" => AnimationMode.Still,
        _ => null,
    };

    static string ColorStyleKey(ColorStyle style) => style switch
    {
        ColorStyle.TrueMatch => "trueMatch",
        ColorStyle.Vibrant => "vibrant",
        _ => "trueNeutrals",
    };

    static ColorStyle? ParseColorStyle(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "truematch" or "true_match" => ColorStyle.TrueMatch,
        "vibrant" => ColorStyle.Vibrant,
        "trueneutrals" or "true_neutrals" => ColorStyle.TrueNeutrals,
        _ => null,
    };

    static string ColorSourceKey(ColorSource source) => source switch
    {
        ColorSource.Album => "album",
        ColorSource.Custom => "custom",
        ColorSource.Sunset => "sunset",
        ColorSource.Ocean => "ocean",
        ColorSource.Neon => "neon",
        ColorSource.Aurora => "aurora",
        ColorSource.Mono => "mono",
        ColorSource.TrueWhite => "trueWhite",
        _ => "trueBlack",
    };

    static ColorSource? ParseColorSource(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "album" => ColorSource.Album,
        "custom" => ColorSource.Custom,
        "sunset" => ColorSource.Sunset,
        "ocean" => ColorSource.Ocean,
        "neon" => ColorSource.Neon,
        "aurora" => ColorSource.Aurora,
        "mono" or "moonlight" => ColorSource.Mono,
        "truewhite" or "true_white" => ColorSource.TrueWhite,
        "trueblack" or "true_black" => ColorSource.TrueBlack,
        _ => null,
    };

    static string QualityKey(Quality quality) => quality switch
    {
        Quality.Low => "low",
        Quality.Normal => "normal",
        _ => "extreme",
    };

    static Quality? ParseQuality(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "low" or "batterysaver" => Quality.Low,
        "normal" or "balanced" => Quality.Normal,
        "extreme" or "maximum" => Quality.Extreme,
        _ => null,
    };

    public static BeatBorderTheme FromSettings(SettingsData s, string name = "My BeatBorder") => new()
    {
        Version = 1,
        Name = string.IsNullOrWhiteSpace(name) ? "My BeatBorder" : name,
        Mode = ModeKey(s.Mode),
        ColorSource = ColorSourceKey(s.ColorSource),
        ColorStyle = ColorStyleKey(s.ColorStyle),
        Intensity = s.Intensity,
        Thickness = s.Thickness,
        Sensitivity = s.Sensitivity,
        Quality = QualityKey(s.Quality),
        FrameRateLimit = s.FrameRateLimit.Key(),
        Resolution = s.Resolution.Key(),
        Equalizer = s.Equalizer,
        MovingLights = s.MovingLights,
        ReduceFlashing = s.ReduceFlashing,
        WhiteCoverAccents = s.WhiteCoverAccents,
        SyncOffset = s.SyncOffset,
        CustomA = ColorMath.NormalizeColor(s.CustomA) ?? "#FF3CAC",
        CustomB = ColorMath.NormalizeColor(s.CustomB) ?? "#2B86C5",
        Hdr = s.Hdr,
    };

    public static string ToJson(BeatBorderTheme theme) => JsonSerializer.Serialize(theme, json);

    public static string ExportJson(SettingsData s, string name = "My BeatBorder") => ToJson(FromSettings(s, name));

    public static BeatBorderTheme Parse(string jsonText)
    {
        var theme = JsonSerializer.Deserialize<BeatBorderTheme>(jsonText, json)
                    ?? throw new InvalidDataException("Empty theme file.");
        if (theme.Version != 1)
            throw new InvalidDataException($"The file uses theme version {theme.Version}; this build understands version 1.");
        return theme;
    }

    /// Applies the theme, clamping values so a hand-edited file cannot make the light unusable.
    public static void Apply(BeatBorderTheme theme)
    {
        if (theme.Version != 1) throw new InvalidDataException("Unsupported theme version.");
        Settings.Update(s =>
        {
            if (ParseMode(theme.Mode) is { } mode) s.Mode = mode;
            if (ParseColorSource(theme.ColorSource) is { } source) s.ColorSource = source;
            if (ParseColorStyle(theme.ColorStyle) is { } style) s.ColorStyle = style;
            if (ParseQuality(theme.Quality) is { } quality) s.Quality = quality;
            if (FrameRateLimitExtensions.TryParse(theme.FrameRateLimit, out var fps)) s.FrameRateLimit = fps;
            if (RenderResolutionExtensions.TryParse(theme.Resolution, out var resolution)) s.Resolution = resolution;
            s.Intensity = Math.Clamp(theme.Intensity, 0.2, 1.5);
            s.Thickness = Math.Clamp(theme.Thickness, 20, 500);
            s.Sensitivity = Math.Clamp(theme.Sensitivity, 0, 1);
            s.SyncOffset = Math.Clamp(theme.SyncOffset, -100, 300);
            s.Equalizer = theme.Equalizer;
            s.MovingLights = theme.MovingLights;
            s.ReduceFlashing = theme.ReduceFlashing;
            s.WhiteCoverAccents = theme.WhiteCoverAccents;
            if (ColorMath.NormalizeColor(theme.CustomA) is { } a) s.CustomA = a;
            if (ColorMath.NormalizeColor(theme.CustomB) is { } b) s.CustomB = b;
            if (theme.Hdr is bool hdr) s.Hdr = hdr;
        });
    }

    /// Writes the theme atomically (a temporary file, then a rename), like the Mac's `.atomic` write.
    public static void ExportFile(string path, SettingsData s, string? name = null)
    {
        var safe = string.IsNullOrWhiteSpace(name) ? "My BeatBorder" : name!;
        string temp = path + ".tmp-" + Guid.NewGuid().ToString("N");
        File.WriteAllText(temp, ExportJson(s, safe));
        File.Move(temp, path, overwrite: true);
    }

    /// The Mac's "safeName(name) + .beatborder.json".
    public static string FileName(string name)
    {
        var safe = (name ?? "").Trim().Replace("/", "-").Replace(":", "-").Replace("\\", "-");
        return (safe.Length == 0 ? "BeatBorder Theme" : safe) + ".beatborder.json";
    }

    /// Reads and applies a theme file. On failure, returns the Mac's alert title and message.
    /// Success is silent, as on the Mac.
    public static (bool Ok, string Title, string Message) ImportFile(string path)
    {
        BeatBorderTheme theme;
        try
        {
            theme = JsonSerializer.Deserialize<BeatBorderTheme>(File.ReadAllText(path), json)
                    ?? throw new InvalidDataException("The file is empty.");
        }
        catch (Exception e)
        {
            return (false, "Couldn't read that theme", "Choose a .beatborder.json file exported from BeatBorder.\n\n" + e.Message);
        }
        if (theme.Version != 1)
            return (false, "This theme needs a newer BeatBorder",
                    $"The file uses theme version {theme.Version}; this build understands version 1.");
        Apply(theme);
        return (true, "", "");
    }
}
