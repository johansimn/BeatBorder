using System;
using System.IO;
using System.Numerics;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeatBorder;

/// A portable BeatBorder look, matching the macOS `BeatBorderTheme` JSON schema (version 1).
/// Only appearance and beat-feel values travel; permissions, displays and login items stay local.
public sealed class BeatBorderTheme
{
    public int Version { get; set; } = 1;
    public string Name { get; set; } = "My BeatBorder";
    public string Mode { get; set; } = "musicSync";
    public string ColorSource { get; set; } = "album";
    public string ColorStyle { get; set; } = "vibrant";
    public double Intensity { get; set; } = 0.85;
    public double Thickness { get; set; } = 60.0;
    public double Sensitivity { get; set; } = 0.6;
    public string Quality { get; set; } = "extreme";
    public string? FrameRateLimit { get; set; } = "infinite";
    public string? Resolution { get; set; } = "native";
    public bool Equalizer { get; set; } = true;
    public bool MovingLights { get; set; } = true;
    public bool ReduceFlashing { get; set; } = false;
    public bool WhiteCoverAccents { get; set; } = false;
    public double SyncOffset { get; set; } = 0.0;
    public string CustomA { get; set; } = "#FF3CAC";
    public string CustomB { get; set; } = "#2B86C5";
    public bool? Hdr { get; set; }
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
        AnimationMode.Tide => "tide",
        AnimationMode.Flow => "flow",
        AnimationMode.Idle => "idle",
        _ => "still",
    };

    static AnimationMode? ParseMode(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "musicsync" or "music_sync" => AnimationMode.MusicSync,
        "constellation" => AnimationMode.Constellation,
        "tide" => AnimationMode.Tide,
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
        CustomA = s.CustomA,
        CustomB = s.CustomB,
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
            if (ColorMath.ParseHex(theme.CustomA) is { } a) s.CustomA = ColorMath.ToHex(a);
            if (ColorMath.ParseHex(theme.CustomB) is { } b) s.CustomB = ColorMath.ToHex(b);
        });
    }

    public static void ExportFile(string path, SettingsData s, string? name = null)
    {
        var safe = string.IsNullOrWhiteSpace(name) ? "My BeatBorder" : name!;
        File.WriteAllText(path, ExportJson(s, safe));
    }

    /// Reads and applies a theme file. Returns success, a user-facing message and the theme name.
    public static (bool Ok, string Message, string Name) ImportFile(string path)
    {
        try
        {
            var theme = Parse(File.ReadAllText(path));
            Apply(theme);
            return (true, $"Imported \"{theme.Name}\".", theme.Name);
        }
        catch (Exception e)
        {
            return (false, "Couldn't read that theme. Choose a .beatborder.json file exported from BeatBorder.\n\n" + e.Message, "");
        }
    }
}
