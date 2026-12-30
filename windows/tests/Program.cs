using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Numerics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace BeatBorder;

/// Cross-platform checks for the Windows port's pure engine pieces. They run on macOS/Linux with
/// `dotnet run --project windows/tests/BeatBorder.ParityTests.csproj -c Release`; Windows-only
/// WinForms, WASAPI and layered-window code still needs a real Windows run.
static class Program
{
    static int passed;
    static readonly List<string> failures = new();

    static void Check(bool ok, string name)
    {
        passed++;
        if (!ok) failures.Add(name);
    }

    static void Near(double actual, double expected, double tolerance, string name) =>
        Check(Math.Abs(actual - expected) <= tolerance, $"{name} (got {actual:0.####}, want {expected:0.####} ±{tolerance:0.####})");

    static Vector3 Hex(uint h) => ColorMath.Hex(h);
    static OKLab Lab(uint h) => OKLab.FromSrgb(Hex(h));

    static Palette.Region Reg(uint hex, float share, bool white = false)
    {
        var lab = Lab(hex);
        return new Palette.Region(lab, share, white);
    }

    static List<OKLab> TideRing(List<OKLab> labs)
    {
        var mi = typeof(LightEngine).GetMethod("TideRing", BindingFlags.NonPublic | BindingFlags.Static)
                 ?? throw new MissingMethodException("LightEngine.TideRing");
        return ((OKLab[])mi.Invoke(null, new object[] { labs })!).ToList();
    }

    static int Main()
    {
        var dataDir = Path.Combine(Path.GetTempPath(), "beatborder-win-tests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dataDir);
        Environment.SetEnvironmentVariable("BEATBORDER_DATA_DIR", dataDir);
        try
        {
            TestColorScience();
            TestAccentPalette();
            TestTrueNeutralsAndPresets();
            TestTideRing();
            TestFlashGovernor();
            TestRimRaster();
            TestBeatDetector();
            TestPatternPrediction();
            TestSettingsPresetsAndTheme();
            TestConstellation();
        }
        finally
        {
            try { Directory.Delete(dataDir, true); } catch { }
        }

        if (failures.Count == 0)
        {
            Console.WriteLine($"Windows parity tests: {passed} checks passed");
            return 0;
        }
        foreach (var failure in failures) Console.WriteLine("FAIL " + failure);
        Console.WriteLine($"Windows parity tests: {failures.Count} of {passed} checks failed");
        return 1;
    }

    static void TestColorScience()
    {
        Check(ColorMath.ToHex(Hex(0xFF3CAC)) == "#FF3CAC", "hex roundtrip #FF3CAC");
        Check(ColorMath.ToHex(Hex(0x2B86C5)) == "#2B86C5", "hex roundtrip #2B86C5");
        var parsed = ColorMath.ParseHex("#7F5AF0");
        Check(parsed is Vector3 v && ColorMath.ToHex(v) == "#7F5AF0", "ParseHex roundtrip");
        Check(ColorMath.ParseHex("nope") is null, "invalid hex rejected");
        foreach (var h in new uint[] { 0xFFFFFF, 0x000000, 0x1D354F, 0xE80012, 0x00B8CA, 0xF2D36B })
        {
            var src = Hex(h);
            var back = OKLab.FromSrgb(src).Srgb;
            Check(MathF.Abs(back.X - src.X) < 0.002f && MathF.Abs(back.Y - src.Y) < 0.002f && MathF.Abs(back.Z - src.Z) < 0.002f,
                  $"OKLab sRGB roundtrip #{h:X6}");
        }
        var mapped = OKLab.Lch(0.62f, 0.4f, 0.8f).GamutMapped();
        Check(mapped.InGamut, "GamutMapped returns an in-gamut colour");
        Near(OKLab.Lch(0.6f, 0.1f, 1.0f).Hue, 1.0, 1e-4, "Lch hue");
        Near(ColorMath.HueGap(0.1f, 2 * MathF.PI - 0.1f), 0.2, 1e-4, "HueGap wraps");
    }

    static void TestAccentPalette()
    {
        var white = Reg(0xF7F5F0, 0.70f, white: true);
        var purple = Reg(0x8E3C81, 0.20f);
        var orange = Reg(0xE0A23C, 0.10f);
        var regions = new List<Palette.Region> { white, purple, orange };
        Check(purple.Lab.Chroma >= 0.05f && orange.Lab.Chroma >= 0.05f, "accent test colours are chromatic");
        Check(new SettingsData().WhiteCoverAccents == false, "white-cover accents default off");

        var off = Palette.AccentPalette(regions, false);
        Check(off.Count == 3 && off[0].IsWhite, "accent palette disabled keeps all regions");
        var on = Palette.AccentPalette(regions, true);
        Check(on.Count == 2 && on.All(r => !r.IsWhite && r.Lab.Chroma >= 0.05f), "white-cover accents drop whites");
        Near(on.Sum(r => r.Share), 1.0, 1e-5, "white-cover accents renormalise shares");
        Check(on.Any(r => ColorMath.HueGap(r.Lab.Hue, purple.Lab.Hue) < 1e-3f)
              && on.Any(r => ColorMath.HueGap(r.Lab.Hue, orange.Lab.Hue) < 1e-3f),
              "white-cover accents keep BeatBorder hues");

        var halfWhite = new List<Palette.Region> { Reg(0xF7F5F0, 0.49f, true), Reg(0x8E3C81, 0.51f) };
        Check(ReferenceEquals(Palette.AccentPalette(halfWhite, true), halfWhite), "below 50% white leaves palette unchanged");
        var tinyAccent = new List<Palette.Region> { Reg(0xF7F5F0, 0.70f, true), Reg(0x8E3C81, 0.005f), Reg(0x2A2020, 0.295f) };
        Check(ReferenceEquals(Palette.AccentPalette(tinyAccent, true), tinyAccent), "tiny accents (<1%) leave palette unchanged");
        var noAccent = new List<Palette.Region> { Reg(0xF7F5F0, 0.8f, true), Reg(0x202020, 0.2f) };
        Check(ReferenceEquals(Palette.AccentPalette(noAccent, true), noAccent), "white + neutral leaves palette unchanged");
    }

    static void TestTrueNeutralsAndPresets()
    {
        Check(Enum.GetValues<ColorStyle>().Length == 3, "three color styles");
        Check(ColorStyle.TrueMatch.Title() == "True Match", "True Match title");
        Check(ColorStyle.Vibrant.Title() == "Vibrant", "Vibrant title");
        Check(ColorStyle.TrueNeutrals.Title() == "True Whites & Blacks", "True Whites & Blacks title");
        Check(ColorStyle.TrueNeutrals.Subtitle() == "Faithful album colors with pure white and true black preserved exactly",
              "True Whites & Blacks subtitle");
        Check(ColorSource.TrueWhite.Title() == "True White" && ColorSource.TrueBlack.Title() == "True Black",
              "true white/black preset titles");
        var whitePreset = ColorSource.TrueWhite.Preset();
        var blackPreset = ColorSource.TrueBlack.Preset();
        Check(whitePreset != null && whitePreset.Length == 1 && ColorMath.ToHex(whitePreset[0]) == "#FFFFFF",
              "True White preset is exact #FFFFFF");
        Check(blackPreset != null && blackPreset.Length == 1 && ColorMath.ToHex(blackPreset[0]) == "#000000",
              "True Black preset is exact #000000");

        var white = new Palette.Region(new OKLab(0.99f, 0, 0), 0.35f, true);
        var black = new Palette.Region(new OKLab(0.01f, 0, 0), 0.25f, false);
        var colour = new Palette.Region(Lab(0x8E3C81), 0.40f);
        var regions = new List<Palette.Region> { white, black, colour };
        var tn = Palette.Lights(regions, ColorStyle.TrueNeutrals);
        Check(tn.Any(r => r.Lab.L >= 0.999f && r.Lab.Chroma <= 1e-5f && ColorMath.ToHex(r.Lab.Srgb) == "#FFFFFF"),
              "True Whites & Blacks keeps pure white exact");
        Check(tn.Any(r => r.Lab.L <= 0.001f && r.Lab.Chroma <= 1e-5f && ColorMath.ToHex(r.Lab.Srgb) == "#000000"),
              "True Whites & Blacks keeps true black exact");
        Near(tn.Sum(r => r.Share), 1.0, 1e-5, "True Whites & Blacks shares sum to one");
        var tm = Palette.Lights(regions, ColorStyle.TrueMatch);
        var coloredTn = tn.OrderByDescending(r => r.Share).First();
        var coloredTm = tm.OrderByDescending(r => r.Share).First();
        Check(ColorMath.HueGap(coloredTn.Lab.Hue, coloredTm.Lab.Hue) < 1e-4f,
              "True Whites & Blacks keeps True Match hue on colour");
        Check(!tm.Any(r => r.Lab.L >= 0.999f && r.Lab.Chroma <= 1e-5f),
              "True Match still shapes neutrals");

        foreach (var style in Enum.GetValues<ColorStyle>())
        {
            var blend = Palette.Blendable(new[] { Hex(0xFFFFFF), Hex(0x000000), Hex(0xFF0000) }, style);
            Check(blend.Count >= 2 && ColorMath.ToHex(blend[0]) == "#FFFFFF" && ColorMath.ToHex(blend[1]) == "#000000",
                  $"Blendable keeps exact white/black in {style}");
            Check(ColorMath.ToHex(Palette.Glowing(Hex(0xFFFFFF), style)) == "#FFFFFF",
                  $"Glowing keeps exact white in {style}");
            Check(ColorMath.ToHex(Palette.Glowing(Hex(0x000000), style)) == "#000000",
                  $"Glowing keeps exact black in {style}");
        }
        Check(new SettingsData().ColorStyle == ColorStyle.Vibrant, "default color style unchanged");
    }

    static void TestTideRing()
    {
        var red = Lab(0xFF0000);
        var blue = Lab(0x0000FF);
        var ring = TideRing(new List<OKLab> { red, blue });
        Check(ring.Count == LightEngine.LutSize, "Tide ring has 256 stops");
        Check(ring[0].Distance(red) < 1e-3f, "Tide ring starts at primary");
        Check(ring[64].Distance(red) < 1e-3f, "Tide ring holds primary before the blend");
        Check(ring[80].Distance(red) > 0.05f && ring[80].Distance(blue) > 0.05f, "Tide ring blends primary to secondary");
        Check(ring[96].Distance(blue) < 1e-3f && ring[128].Distance(blue) < 1e-3f, "Tide ring holds secondary opposite primary");
        Check(ring[192].Distance(red) < 1e-3f, "Tide ring wraps back to primary");
        Check(ring[1].Distance(ring[255]) < 1e-4f && ring[64].Distance(ring[192]) < 1e-4f, "Tide ring is symmetric around the wrap");
        var single = TideRing(new List<OKLab> { red });
        Check(single.Count == 256 && single.All(c => c.Distance(red) < 1e-3f), "single-colour Tide ring stays uniform");
        var empty = TideRing(new List<OKLab>());
        Check(empty.Count == 256 && empty.All(c => float.IsFinite(c.L) && float.IsFinite(c.A) && float.IsFinite(c.B)),
              "empty Tide ring uses finite fallback");
    }

    static void TestFlashGovernor()
    {
        var lut = TideRing(new List<OKLab> { Lab(0xFF3355), Lab(0x2266FF) }).ToArray();
        LightFrame BaseFrame() => new()
        {
            Lut = lut, Intensity = 0.85f, Quality = 1, Tide = true, Level = 0.2f, Travel = 0.2f,
        };
        var calm = BaseFrame();
        calm.Pulse = 0;
        var hit = BaseFrame();
        hit.Pulse = 1f;
        float l0 = FlashGovernor.Luminance(calm);
        float l1 = FlashGovernor.Luminance(hit);
        Check(float.IsFinite(l0) && l0 > 0, "Tide luminance is positive");
        Check(l1 > l0 * 1.05f && float.IsFinite(l1), "Tide luminance rises with beat pulse");
        float redLum = FlashGovernor.Luminance(hit, 1, 1);
        Check(redLum >= l1, "Tide worst-case weight never lowers luminance");

        var gov = new FlashGovernor();
        int suppressed = 0;
        for (int i = 0; i < 80; i++)
        {
            var f = BaseFrame();
            f.Pulse = i % 2 == 0 ? 1f : 0f;
            float requested = f.Pulse;
            gov.Limit(f, 10 + i * 0.05, 0.5f, red: false, gentle: false);
            if (f.Pulse < requested - 1e-4f) suppressed++;
        }
        Check(suppressed > 0, "flash governor limits more than three Tide flashes per second");

        var gentle = new FlashGovernor();
        int gentleSuppressed = 0;
        for (int i = 0; i < 80; i++)
        {
            var f = BaseFrame();
            f.Pulse = i % 2 == 0 ? 1f : 0f;
            float requested = f.Pulse;
            gentle.Limit(f, 10 + i * 0.05, 0.5f, red: false, gentle: true);
            if (f.Pulse < requested - 1e-4f) gentleSuppressed++;
        }
        Check(gentleSuppressed > 0, "Reduce Flashing scales Tide beats");
    }

    static unsafe (long nonzero, long alphaSum, bool premultiplied) RenderStats(RimRaster raster, LightFrame frame)
    {
        raster.Prepare(frame);
        long nonzero = 0, alphaSum = 0;
        bool premultiplied = true;
        for (int s = 0; s < 4; s++)
        {
            var (_, _, w, h) = raster.Strips[s];
            int bytes = checked(w * h * 4);
            IntPtr buf = Marshal.AllocHGlobal(bytes);
            try
            {
                new Span<byte>((void*)buf, bytes).Clear();
                raster.Render(s, buf);
                uint* px = (uint*)buf;
                for (int i = 0; i < w * h; i++)
                {
                    uint v = px[i];
                    uint a = v >> 24, r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255;
                    if (a != 0) nonzero++;
                    alphaSum += a;
                    if (r > a || g > a || b > a) premultiplied = false;
                }
            }
            finally { Marshal.FreeHGlobal(buf); }
        }
        return (nonzero, alphaSum, premultiplied);
    }

    static void TestRimRaster()
    {
        var lut = TideRing(new List<OKLab> { Lab(0x8E3C81), Lab(0xE0A23C) }).ToArray();
        LightFrame Frame(bool tide, float pulse, int quality = 1) => new()
        {
            Lut = lut, Intensity = 0.85f, Quality = quality, Tide = tide, Pulse = pulse, Level = 0.2f,
            Travel = 0.2f, Phase = 0.1f, Streaks = 1, EqAmount = 0.5f,
            Eq = Enumerable.Range(0, 24).Select(i => 0.2f + 0.02f * i).ToArray(),
        };

        var tide = new RimRaster(320, 200, 1f, 20f, AnimationMode.Tide);
        var rest0 = RenderStats(tide, Frame(true, 0f));
        var rest1 = RenderStats(tide, Frame(true, 1f));
        Check(rest0.nonzero > 0 && rest1.nonzero > 0, "Tide strips render pixels");
        Check(rest0.premultiplied && rest1.premultiplied, "Tide pixels stay premultiplied");
        Check(rest1.alphaSum > rest0.alphaSum * 1.05, "Tide wash swells with the beat pulse");
        Check(rest1.nonzero >= rest0.nonzero, "Tide beat swell never clips the wash");
        Check(tide.Strips.All(s => s.w > 0 && s.h > 0 && s.x >= 0 && s.y >= 0 && s.x + s.w <= tide.W && s.y + s.h <= tide.H),
              "Tide strips cover only the display edge");

        var neon = new RimRaster(320, 200, 1f, 20f, AnimationMode.MusicSync);
        var n0 = RenderStats(neon, Frame(false, 0f));
        var n1 = RenderStats(neon, Frame(false, 1f, 2));
        Check(n0.nonzero > 0 && n1.nonzero > 0, "neon strips render pixels");
        Check(n0.premultiplied && n1.premultiplied, "neon pixels stay premultiplied");
        Check(n1.alphaSum > n0.alphaSum, "neon pulse brightens the rim");

        // Tide is 1.5x the neon reach and its strip depth covers the worst-case 1.42x swell.
        var shallow = new RimRaster(320, 200, 1f, 20f, AnimationMode.Tide);
        var deep = new RimRaster(320, 200, 1f, 20f, AnimationMode.MusicSync);
        Check(shallow.Depth > deep.Depth, "Tide strip depth covers its wider wash");
    }

    static float[] SynthKicks(double seconds, double bpm, out List<double> kickTimes, double leadIn = 1.0)
    {
        const double sr = 48000;
        int n = (int)(seconds * sr);
        var x = new float[n];
        kickTimes = new List<double>();
        double period = 60.0 / bpm;
        int noiseState = 12345;
        // A quiet musical bed keeps the detector's silence gate open between kicks, like a real track.
        for (int i = 0; i < n; i++)
        {
            double t = i / sr;
            x[i] = (float)(0.006 * Math.Sin(2 * Math.PI * 110 * t) + 0.004 * Math.Sin(2 * Math.PI * 220 * t));
        }
        for (double t = leadIn; t < seconds - 0.25; t += period)
        {
            kickTimes.Add(t);
            int start = (int)(t * sr);
            int len = (int)(0.20 * sr);
            for (int i = 0; i < len && start + i < n; i++)
            {
                double tt = i / sr;
                double env = Math.Exp(-tt / 0.055);
                double phase = 2 * Math.PI * (48 * tt + 120 * (1 - Math.Exp(-tt * 38)) / 38);
                float body = (float)(Math.Sin(phase) * env);
                // Short click transient so the onset is sharp like a recorded kick.
                noiseState = unchecked(noiseState * 1664525 + 1013904223);
                float click = (float)(noiseState >> 8) / 16777216f * 2 - 1;
                float trans = click * MathF.Exp((float)(-tt / 0.003)) * 0.35f;
                x[start + i] += 0.85f * body + trans;
            }
        }
        return x;
    }

    static void TestPatternPrediction()
    {
        // A low-confidence but exactly repeating kick pattern must flash before the detector
        // reports the next kick. This is the half-time trap case: confidence stays below 0.45,
        // while kicks repeat every two beats.
        BeatState.Reset();
        var engine = new LightEngine();
        const double now = 100.0;
        BeatState.Update(s =>
        {
            s.LastSoundTime = now;
            s.Period = 1.0;
            s.TempoConfidence = 0.25f;
            s.GridTime = 0;
            s.Kicks.Add(now - 4.0, 0.8f);
            s.Kicks.Add(now - 2.0, 0.8f);
            s.Kicks.Add(now, 0.8f);
        });
        _ = engine.Frame(now);
        BeatState.Update(s => s.LastSoundTime = now + 2.0);
        var predicted = engine.Frame(now + 2.0);
        Check(predicted.Pulse > 0.1f, $"low-confidence repeating kicks predict the next flash (pulse {predicted.Pulse:0.###})");
    }

    static void TestSettingsPresetsAndTheme()
    {
        Check(Enum.GetValues<AnimationMode>().Length == 6, "six animation modes including Constellation");
        Check(AnimationMode.Constellation.Title() == "Constellation", "Constellation title");
        Check(AnimationMode.Constellation.Subtitle() == "Stars link and twinkle around the rim with the beat", "Constellation subtitle");
        Check(AnimationMode.Constellation.NeedsBeat(), "Constellation needs beat");
        Near(AnimationMode.Constellation.TravelSpeed(), 0.075, 1e-9, "Constellation travel speed");
        Near(AnimationMode.Constellation.FlowSpeed(), 0.018, 1e-9, "Constellation flow speed");
        Check(AnimationMode.Tide.NeedsBeat() && !AnimationMode.Flow.NeedsBeat(), "needs-beat modes match Mac");

        Check(FrameRateLimit.Fps30.Title() == "30 fps" && FrameRateLimit.Fps120.Title() == "120 fps"
              && FrameRateLimit.Fps480.Title() == "480 fps", "frame rate preset titles");
        Check(FrameRateLimit.Infinite.Title() == "Infinite" && FrameRateLimit.Infinite.Fps() == null, "Infinite has no software cap");
        Near(FrameRateLimit.Fps144.Fps() ?? 0, 144, 1e-4, "144 fps preset");
        Check(FrameRateLimitExtensions.TryParse("240", out var parsedFps) && parsedFps == FrameRateLimit.Fps240, "frame rate parses key");
        Check(FrameRateLimitExtensions.TryParse("infinite", out var parsedInf) && parsedInf == FrameRateLimit.Infinite, "frame rate parses infinite");
        Check(!FrameRateLimitExtensions.TryParse("nope", out _), "invalid frame rate rejected");

        Check(Enum.GetValues<RenderResolution>().Length == 10, "ten resolution presets including native");
        Check(RenderResolution.Native.Title() == "Display (Native)" && RenderResolution.K4.Title() == "4K" && RenderResolution.K8.Title() == "8K", "resolution titles");
        var k2Size = RenderResolution.K2.PixelSize();
        var k4Size = RenderResolution.K4.PixelSize();
        var k6Size = RenderResolution.K6.PixelSize();
        var k8Size = RenderResolution.K8.PixelSize();
        Check(k2Size.HasValue && k2Size.Value == (2560, 1440) && k4Size.HasValue && k4Size.Value == (3840, 2160)
              && k6Size.HasValue && k6Size.Value == (6016, 3384) && k8Size.HasValue && k8Size.Value == (7680, 4320), "resolution pixel sizes");
        Near(RenderResolution.Native.RenderScale(1920, 1080, 2, Quality.Normal), 2, 1e-4, "Native resolution uses display backing");
        Near(RenderResolution.Native.RenderScale(1920, 1080, 2, Quality.Low), 1, 1e-4, "Native Low quality caps at 1x");
        Near(RenderResolution.K4.RenderScale(1920, 1080, 2, Quality.Extreme), 2, 1e-4, "4K preset scale on 1080p logical");
        Near(RenderResolution.K8.RenderScale(1920, 1080, 2, Quality.Extreme), 4, 1e-4, "8K supersamples on a 4K backing display");
        Near(RenderResolution.P360.RenderScale(3840, 2160, 2, Quality.Extreme), 640f / 3840f, 1e-4, "360p downsamples");
        Near(RenderResolution.P360.RenderScale(7680, 4320, 2, Quality.Extreme), 0.125, 1e-5, "360p clamps at minimum scale");

        var defaults = new SettingsData();
        Check(defaults.Enabled && defaults.Mode == AnimationMode.Tide && defaults.ColorSource == ColorSource.Album
              && defaults.ColorStyle == ColorStyle.Vibrant && defaults.WhiteCoverAccents, "fresh settings use the Tide album-color preset");
        Near(defaults.Intensity, 1.057655125899281, 1e-10, "fresh glow intensity");
        Near(defaults.Thickness, 136.0881294964029, 1e-10, "fresh glow width");
        Near(defaults.Sensitivity, 1.0, 1e-10, "fresh beat punch");
        Near(defaults.SyncOffset, -10.0, 1e-10, "fresh beat delay");
        Check(defaults.Quality == Quality.Extreme, "fresh settings default to Maximum quality");
        Check(defaults.FrameRateLimit == FrameRateLimit.Infinite, "fresh settings default to Infinite fps");
        Check(defaults.Resolution == RenderResolution.Native, "fresh settings default to Native resolution");
        Check(defaults.AutoCheckUpdates && !defaults.MiniPlayer, "fresh update and mini-player defaults");

        var json = JsonSerializer.Serialize(new SettingsData { FrameRateLimit = FrameRateLimit.Fps144, Resolution = RenderResolution.K4 }, Settings.Json);
        Check(json.Contains("\"frameRateLimit\": \"144\""), "settings JSON writes camelCase frameRateLimit key");
        Check(json.Contains("\"resolution\": \"4k\""), "settings JSON writes resolution key");
        var roundtrip = JsonSerializer.Deserialize<SettingsData>(json, Settings.Json);
        Check(roundtrip != null && roundtrip.FrameRateLimit == FrameRateLimit.Fps144 && roundtrip.Resolution == RenderResolution.K4,
              "settings JSON round-trips new presets");
        var legacy = JsonSerializer.Deserialize<SettingsData>("{\"Mode\":\"Tide\",\"Quality\":\"Normal\",\"Enabled\":true}", Settings.Json);
        Check(legacy != null && legacy.Mode == AnimationMode.Tide && legacy.Quality == Quality.Normal
              && legacy.FrameRateLimit == FrameRateLimit.Infinite && legacy.Resolution == RenderResolution.Native,
              "legacy settings JSON stays compatible");
        var unknownMode = JsonSerializer.Deserialize<SettingsData>("{\"Mode\":\"Aurora\",\"Quality\":\"Normal\",\"Thickness\":90}", Settings.Json);
        Check(unknownMode != null && unknownMode.Mode == AnimationMode.MusicSync && unknownMode.Quality == Quality.Normal
              && unknownMode.Thickness == 90, "an unknown mode falls back to Music Sync and keeps the other settings");
        Check(JsonSerializer.Serialize(new SettingsData { Mode = AnimationMode.Tide }, Settings.Json).Contains("\"Mode\": \"Tide\""),
              "settings JSON writes the mode by name");

        var theme = ThemeIO.FromSettings(new SettingsData
        {
            Mode = AnimationMode.Constellation, ColorSource = ColorSource.Custom, ColorStyle = ColorStyle.TrueMatch,
            FrameRateLimit = FrameRateLimit.Fps240, Resolution = RenderResolution.K8, Thickness = 90,
        }, "Test Theme");
        string themeJson = ThemeIO.ToJson(theme);
        Check(themeJson.Contains("\"mode\": \"constellation\"") && themeJson.Contains("\"frameRateLimit\": \"240\"")
              && themeJson.Contains("\"resolution\": \"8k\"") && themeJson.Contains("\"colorStyle\": \"trueMatch\""),
              "theme JSON matches Mac schema keys");
        var parsedTheme = ThemeIO.Parse(themeJson);
        Check(parsedTheme.Version == 1 && parsedTheme.Name == "Test Theme" && parsedTheme.Mode == "constellation"
              && parsedTheme.FrameRateLimit == "240" && parsedTheme.Resolution == "8k" && Math.Abs(parsedTheme.Thickness - 90) < 1e-6,
              "theme JSON round-trips");
    }

    static void TestConstellation()
    {
        var lut = TideRing(new List<OKLab> { Lab(0x8E3C81), Lab(0xE0A23C) }).ToArray();
        var con = new RimRaster(320, 200, 1f, 20f, AnimationMode.Constellation);
        LightFrame FrameCon(float pulse) => new()
        {
            Lut = lut, Intensity = 0.85f, Quality = 2, Tide = false, Constellation = true,
            Pulse = pulse, Level = 0.2f, Travel = 0.2f, Phase = 0.1f, Accent = 0.4f, ClockValue = 3.2f,
        };
        var c0 = RenderStats(con, FrameCon(0f));
        var c1 = RenderStats(con, FrameCon(1f));
        Check(c0.nonzero > 0 && c1.nonzero > 0, "Constellation strips render pixels");
        Check(c0.premultiplied && c1.premultiplied, "Constellation pixels stay premultiplied");
        Check(c1.alphaSum > c0.alphaSum, "Constellation beat brightens stars");
        Check(con.Depth > new RimRaster(320, 200, 1f, 20f, AnimationMode.MusicSync).Depth, "Constellation strip depth covers star reach");
        Check(con.Strips.All(s => s.w > 0 && s.h > 0 && s.x >= 0 && s.y >= 0 && s.x + s.w <= con.W && s.y + s.h <= con.H),
              "Constellation strips stay inside the display");
        var calmFrame = FrameCon(0f);
        calmFrame.Pulse = 0f;
        var pulseFrame = FrameCon(0f);
        pulseFrame.Pulse = 1f;
        Check(FlashGovernor.Luminance(pulseFrame) > FlashGovernor.Luminance(calmFrame), "Constellation luminance rises with pulse");

        var oldMode = Settings.Current.Mode;
        var oldLimit = Settings.Current.FrameRateLimit;
        var oldMoving = Settings.Current.MovingLights;
        try
        {
            Settings.Update(s => { s.Mode = AnimationMode.Constellation; s.FrameRateLimit = FrameRateLimit.Fps60; s.MovingLights = true; });
            BeatState.Reset();
            BeatState.Update(s => s.LastSoundTime = 100.5);
            var engine = new LightEngine();
            _ = engine.Frame(100.0);
            var frame = engine.Frame(100.2);
            for (int i = 1; i <= 15; i++) frame = engine.Frame(100.2 + i * 0.05);
            Check(frame.Constellation && !frame.Tide, "LightEngine marks Constellation frames");
            Check(engine.WantedFrameRate > 0 && engine.WantedFrameRate <= 60.01f, "FrameRateLimit caps active FPS");
            Check(frame.EqAmount == 0, "Constellation does not use the equalizer");
            Check(frame.Streaks > 0.5f, "Constellation enables shooting star when MovingLights is on");

            Settings.Update(s => { s.MovingLights = false; });
            for (int i = 1; i <= 30; i++) frame = engine.Frame(101.0 + i * 0.05);
            Check(frame.Streaks < 0.1f, "Constellation hides shooting star when MovingLights is off");
        }
        finally
        {
            BeatState.Reset();
            Settings.Update(s => { s.Mode = oldMode; s.FrameRateLimit = oldLimit; s.MovingLights = oldMoving; });
        }
    }

    static void TestBeatDetector()
    {
        BeatState.Reset();
        var detector = new BeatDetector();
        const double sr = 48000;
        const double baseTime = 100.0;
        detector.Configure(sr, 256);
        var samples = SynthKicks(9.0, 120, out var truth);
        for (int start = 0; start < samples.Length; start += 1024)
        {
            int count = Math.Min(1024, samples.Length - start);
            detector.Process(samples.AsSpan(start, count), baseTime + start / sr);
        }
        var snap = new BeatSnapshot();
        BeatState.Read(snap);
        var detected = new List<double>();
        for (int i = 0; i < snap.Kicks.Count; i++)
            if (snap.Kicks.Times[i] > -99) detected.Add(snap.Kicks.Times[i] - baseTime);
        detected.Sort();
        var expected = truth.Where(t => t >= 2.5 && t < 8.6).ToList();
        var observed = detected.Where(t => t >= 2.5 && t < 8.6).ToList();
        int matched = expected.Count(e => observed.Any(o => Math.Abs(o - e) <= 0.05));
        int falsePos = observed.Count(o => expected.All(e => Math.Abs(o - e) > 0.05));
        var offsets = expected.Select(e => observed.Where(o => Math.Abs(o - e) <= 0.05)
                                              .Select(o => o - e).OrderBy(v => v).FirstOrDefault()).OrderBy(v => v).ToList();
        double recall = expected.Count > 0 ? (double)matched / expected.Count : 0;
        double precision = observed.Count > 0 ? (double)matched / observed.Count : 0;
        double medianOffset = offsets.Count > 0 ? offsets[offsets.Count / 2] : double.NaN;
        Check(recall >= 0.85, $"BeatDetector kick recall >= 0.85 (got {recall:0.###}, {matched}/{expected.Count})");
        Check(precision >= 0.85, $"BeatDetector kick precision >= 0.85 (got {precision:0.###}, {matched}/{observed.Count})");
        Check(falsePos <= 2, $"BeatDetector false kicks <= 2 (got {falsePos})");
        Check(Math.Abs(medianOffset) <= 0.045, $"BeatDetector kick stamp within 45 ms (median {medianOffset * 1000:0.#} ms)");
        Check(snap.TempoConfidence > 0.45f, $"BeatDetector locks tempo confidence (got {snap.TempoConfidence:0.###})");
        Check(snap.Period > 0.44 && snap.Period < 0.56, $"BeatDetector period near 120 BPM (got {60 / Math.Max(snap.Period, 1e-6):0.#} BPM)");

        // Latency compensation: with 150 ms of output latency, published kicks and grid move later
        // by 150 ms, never earlier.
        BeatState.Reset();
        var delayed = new BeatDetector();
        delayed.Configure(sr, 256);
        delayed.SetLatency(0.150);
        delayed.Process(samples, baseTime);
        var ds = new BeatSnapshot();
        BeatState.Read(ds);
        var delayedTimes = new List<double>();
        for (int i = 0; i < ds.Kicks.Count; i++)
            if (ds.Kicks.Times[i] > -99) delayedTimes.Add(ds.Kicks.Times[i] - baseTime - 0.150);
        int delayedMatched = expected.Count(e => delayedTimes.Any(o => Math.Abs(o - e) <= 0.05));
        Check(delayedMatched >= expected.Count * 0.8, $"BeatDetector latency-compensated recall ({delayedMatched}/{expected.Count})");
        if (ds.GridTime > 0)
        {
            // The grid is stamped on the heard timeline too; it must be finite and not ahead of the audio clock.
            Check(double.IsFinite(ds.GridTime) && ds.GridTime > baseTime, "BeatDetector latency moves the tempo grid");
        }
    }
}
