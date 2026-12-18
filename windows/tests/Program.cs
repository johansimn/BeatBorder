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

    static List<OKLab> LumnRing(List<OKLab> labs)
    {
        var mi = typeof(LightEngine).GetMethod("LumnRing", BindingFlags.NonPublic | BindingFlags.Static)
                 ?? throw new MissingMethodException("LightEngine.LumnRing");
        return ((OKLab[])mi.Invoke(null, new object[] { labs })!).ToList();
    }

    static int Main(string[] args)
    {
        if (args.Length == 3 && args[0] == "render") return ParityRender.Run(args[1], args[2]);
        var dataDir = Path.Combine(Path.GetTempPath(), "beatborder-win-tests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dataDir);
        Environment.SetEnvironmentVariable("BEATBORDER_DATA_DIR", dataDir);
        try
        {
            TestColorScience();
            TestAccentPalette();
            TestTrueNeutralsAndPresets();
            TestLumnRing();
            TestFlashGovernor();
            TestRimRaster();
            TestBeatDetector();
            TestPatternPrediction();
            TestSettingsPresetsAndTheme();
            TestConstellation();
            TestUiText();
            TestTrayMenuModel();
            TestSettingsModelAndLayout();
            TestWindowGeometry();
            TestUpdater();
            TestThemeColors();
            TestSettingsDefaultsAndUpgrade(dataDir);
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

    static void TestLumnRing()
    {
        var red = Lab(0xFF0000);
        var blue = Lab(0x0000FF);
        var ring = LumnRing(new List<OKLab> { red, blue });
        Check(ring.Count == LightEngine.LutSize, "Lumn ring has 256 stops");
        Check(ring[0].Distance(red) < 1e-3f, "Lumn ring starts at primary");
        Check(ring[64].Distance(red) < 1e-3f, "Lumn ring holds primary before the blend");
        Check(ring[80].Distance(red) > 0.05f && ring[80].Distance(blue) > 0.05f, "Lumn ring blends primary to secondary");
        Check(ring[96].Distance(blue) < 1e-3f && ring[128].Distance(blue) < 1e-3f, "Lumn ring holds secondary opposite primary");
        Check(ring[192].Distance(red) < 1e-3f, "Lumn ring wraps back to primary");
        Check(ring[1].Distance(ring[255]) < 1e-4f && ring[64].Distance(ring[192]) < 1e-4f, "Lumn ring is symmetric around the wrap");
        var single = LumnRing(new List<OKLab> { red });
        Check(single.Count == 256 && single.All(c => c.Distance(red) < 1e-3f), "single-colour Lumn ring stays uniform");
        var empty = LumnRing(new List<OKLab>());
        Check(empty.Count == 256 && empty.All(c => float.IsFinite(c.L) && float.IsFinite(c.A) && float.IsFinite(c.B)),
              "empty Lumn ring uses finite fallback");
    }

    static void TestFlashGovernor()
    {
        var lut = LumnRing(new List<OKLab> { Lab(0xFF3355), Lab(0x2266FF) }).ToArray();
        LightFrame BaseFrame() => new()
        {
            Lut = lut, Intensity = 0.85f, Quality = 1, Lumn = true, Level = 0.2f, Travel = 0.2f,
        };
        var calm = BaseFrame();
        calm.Pulse = 0;
        var hit = BaseFrame();
        hit.Pulse = 1f;
        float l0 = FlashGovernor.Luminance(calm);
        float l1 = FlashGovernor.Luminance(hit);
        Check(float.IsFinite(l0) && l0 > 0, "Lumn luminance is positive");
        Check(l1 > l0 * 1.05f && float.IsFinite(l1), "Lumn luminance rises with beat pulse");
        float redLum = FlashGovernor.Luminance(hit, 1, 1);
        Check(redLum >= l1, "Lumn worst-case weight never lowers luminance");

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
        Check(suppressed > 0, "flash governor limits more than three Lumn flashes per second");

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
        Check(gentleSuppressed > 0, "Reduce Flashing scales Lumn beats");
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
        var lut = LumnRing(new List<OKLab> { Lab(0x8E3C81), Lab(0xE0A23C) }).ToArray();
        LightFrame Frame(bool lumn, float pulse, int quality = 1) => new()
        {
            Lut = lut, Intensity = 0.85f, Quality = quality, Lumn = lumn, Pulse = pulse, Level = 0.2f,
            Travel = 0.2f, Phase = 0.1f, Streaks = 1, EqAmount = 0.5f,
            Eq = Enumerable.Range(0, 24).Select(i => 0.2f + 0.02f * i).ToArray(),
        };

        var lumn = new RimRaster(320, 200, 1f, 20f, AnimationMode.Lumn);
        var rest0 = RenderStats(lumn, Frame(true, 0f));
        var rest1 = RenderStats(lumn, Frame(true, 1f));
        Check(rest0.nonzero > 0 && rest1.nonzero > 0, "Lumn strips render pixels");
        Check(rest0.premultiplied && rest1.premultiplied, "Lumn pixels stay premultiplied");
        Check(rest1.alphaSum > rest0.alphaSum * 1.05, "Lumn wash swells with the beat pulse");
        Check(rest1.nonzero >= rest0.nonzero, "Lumn beat swell never clips the wash");
        Check(lumn.Strips.All(s => s.w > 0 && s.h > 0 && s.x >= 0 && s.y >= 0 && s.x + s.w <= lumn.W && s.y + s.h <= lumn.H),
              "Lumn strips cover only the display edge");

        var neon = new RimRaster(320, 200, 1f, 20f, AnimationMode.MusicSync);
        var n0 = RenderStats(neon, Frame(false, 0f));
        var n1 = RenderStats(neon, Frame(false, 1f, 2));
        Check(n0.nonzero > 0 && n1.nonzero > 0, "neon strips render pixels");
        Check(n0.premultiplied && n1.premultiplied, "neon pixels stay premultiplied");
        Check(n1.alphaSum > n0.alphaSum, "neon pulse brightens the rim");

        // Lumn is 1.5x the neon reach and its strip depth covers the worst-case 1.42x swell.
        var shallow = new RimRaster(320, 200, 1f, 20f, AnimationMode.Lumn);
        var deep = new RimRaster(320, 200, 1f, 20f, AnimationMode.MusicSync);
        Check(shallow.Depth > deep.Depth, "Lumn strip depth covers its wider wash");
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
        Check(AnimationMode.Lumn.NeedsBeat() && !AnimationMode.Flow.NeedsBeat(), "needs-beat modes match Mac");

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
        var legacy = JsonSerializer.Deserialize<SettingsData>("{\"Mode\":\"Lumn\",\"Quality\":\"Normal\",\"Enabled\":true}", Settings.Json);
        Check(legacy != null && legacy.Mode == AnimationMode.Lumn && legacy.Quality == Quality.Normal
              && legacy.FrameRateLimit == FrameRateLimit.Infinite && legacy.Resolution == RenderResolution.Native,
              "legacy settings JSON stays compatible");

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
        var lut = LumnRing(new List<OKLab> { Lab(0x8E3C81), Lab(0xE0A23C) }).ToArray();
        var con = new RimRaster(320, 200, 1f, 20f, AnimationMode.Constellation);
        LightFrame FrameCon(float pulse) => new()
        {
            Lut = lut, Intensity = 0.85f, Quality = 2, Lumn = false, Constellation = true,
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
            Check(frame.Constellation && !frame.Lumn, "LightEngine marks Constellation frames");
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

    // MARK: UI text, menu, Settings and updater (the models the WinForms windows render)

    static void TestUiText()
    {
        Check(UiText.Round(2.5) == 3 && UiText.Round(-2.5) == -3 && UiText.Round(0.49) == 0, "Swift rounding (halves away from zero)");
        Check(UiText.GlowValue(1.5) == "100 %" && UiText.GlowValue(0.75) == "50 %" && UiText.GlowValue(0.2) == "13 %", "Glow value N %");
        Check(UiText.WidthValue(90) == "90 pt" && UiText.WidthValue(20.4) == "20 pt", "Width value N pt");
        Check(UiText.PunchValue(0) == "No flashes" && UiText.PunchValue(0.009) == "No flashes" && UiText.PunchValue(0.5) == "50 %",
              "Beat punch value");
        Check(UiText.TimingValue(0) == "Automatic" && UiText.TimingValue(0.4) == "Automatic", "Beat timing automatic");
        Check(UiText.TimingValue(-35) == "35 ms earlier" && UiText.TimingValue(120) == "120 ms later", "Beat timing earlier/later");
        Near(UiText.EarlierOffset(7), 0, 1e-9, "5 ms Earlier snaps 7 to 0");
        Near(UiText.LaterOffset(7), 10, 1e-9, "5 ms Later snaps 7 to 10");
        Near(UiText.EarlierOffset(7.5), 5, 1e-9, "5 ms Earlier rounds 7.5 up first");
        Near(UiText.EarlierOffset(-7.5), -15, 1e-9, "5 ms Earlier rounds -7.5 away from zero");
        Near(UiText.EarlierOffset(-100), -100, 1e-9, "5 ms Earlier clamps at -100");
        Near(UiText.LaterOffset(300), 300, 1e-9, "5 ms Later clamps at 300");
        Near(UiText.LaterOffset(-2), 5, 1e-9, "5 ms Later from -2");
        Check(UiText.WidthTitle(AnimationMode.Lumn) == "Thickness" && UiText.WidthTitle(AnimationMode.MusicSync) == "Width", "Width/Thickness title");
        Check(UiText.Time(0) == "0:00" && UiText.Time(65.9) == "1:05" && UiText.Time(3725) == "1:02:05", "mini player time format");
        Check(UiText.AppList(Array.Empty<string>()) == "Spotify or Apple Music" && UiText.AppList(new[] { "Spotify", "Apple Music" }) == "Spotify and Apple Music",
              "welcome app list");
        Check(UiText.TrayTooltip(true) == "BeatBorder is on — click to turn off, right-click for more", "tray tooltip (on)");
        Check(UiText.MenuBeatStatus(new BeatStatus(BeatStatusKind.Listening), "Spotify", true, true) == "Beat Sync: listening to Spotify",
              "menu status listening");
        Check(UiText.MenuBeatStatus(new BeatStatus(BeatStatusKind.Listening, SystemWide: true), "Spotify", true, true)
              == "Beat Sync: listening to Spotify (all system sound)", "menu status system-wide fallback");
        Check(UiText.MenuBeatStatus(new BeatStatus(BeatStatusKind.Waiting), "Apple Music", true, true) == "Beat Sync: press play in Apple Music"
              && UiText.MenuBeatStatus(new BeatStatus(BeatStatusKind.Waiting), "Apple Music", false, true) == "Beat Sync: waiting for music",
              "menu status waiting");
        Check(UiText.MenuBeatStatus(new BeatStatus(BeatStatusKind.Off), "Spotify", false, false) == "Beat Sync: off (choose Music Sync, Constellation or Lumn)",
              "menu status off for non-beat modes");
        Check(UiText.MenuBeatStatus(new BeatStatus(BeatStatusKind.Failed, "boom"), "Spotify", true, true) == "Beat Sync unavailable: boom",
              "menu status failure");
        Check(UiText.SettingsBeatStatus(new BeatStatus(BeatStatusKind.Silent), "Spotify", true) == "Ready"
              && UiText.SettingsBeatStatus(new BeatStatus(BeatStatusKind.Listening), "Spotify", true) == "Listening to Spotify",
              "Settings beat status");
        Check(UiText.LatencyNote("Spotify", 48).StartsWith("Spotify's output delay of 48 ms is compensated automatically."), "latency note with value");
        Check(UiText.QualityNote(Quality.Normal) == "Standard shader detail and beat analysis.", "quality note (Normal) matches Mac");
        Check(UiText.FrameRateNote(FrameRateLimit.Fps120).StartsWith("Caps the light at 120 fps while music plays"), "frame rate note");
        Check(UiText.ResolutionNote(RenderResolution.K4).StartsWith("Renders the glow at 4K and supersamples"), "resolution note 4K");
        Check(UiText.HdrNote.Contains("macOS-only"), "HDR note says macOS-only");

        Near(OutputLatencyModel.Seconds(0, 0, false), 0.035, 1e-9, "latency floor 35 ms");
        Near(OutputLatencyModel.Seconds(400_000, 100_000, false), 0.06, 1e-9, "latency = stream + 2 periods");
        Near(OutputLatencyModel.Seconds(400_000, 100_000, true), 0.26, 1e-9, "Bluetooth adds 200 ms");
        Near(OutputLatencyModel.Seconds(50_000_000, 0, false), 0.035, 1e-9, "implausible engine latency ignored");
        Check(OutputLatencyModel.LooksBluetooth("BTHENUM", null, null) && OutputLatencyModel.LooksBluetooth(null, @"{2}.\\?\bthenum#{...}", null)
              && OutputLatencyModel.LooksBluetooth("MMDEVAPI", null, "Headphones (WH-1000XM4 Hands-Free)")
              && !OutputLatencyModel.LooksBluetooth("HDAUDIO", @"{2}.\\?\hdaudio#func_01", "Speakers (Realtek(R) Audio)"), "Bluetooth endpoint detection");
    }

    static string[] Ids(IEnumerable<MenuEntry> entries) => entries.Select(e => e.Id).ToArray();

    static void TestTrayMenuModel()
    {
        var s = new SettingsData { Enabled = true, Mode = AnimationMode.MusicSync, ColorSource = ColorSource.Album, ColorStyle = ColorStyle.Vibrant, Intensity = 0.75 };
        var playing = TrayMenuModel.Build(new TrayMenuState(s, "Song", "Artist", true, true, "Spotify", "Spotify", new BeatStatus(BeatStatusKind.Listening)));
        Check(Ids(playing).SequenceEqual(new[] { "nowPlaying", "controls", "-", "light", "animation", "colors", "glow", "-", "status", "-", "checkUpdates", "settings", "quit" }),
              "tray menu order matches the Mac status menu: " + string.Join(",", Ids(playing)));
        var np = playing[0];
        Check(np.Kind == MenuEntryKind.NowPlaying && np.Title == "Song" && np.Subtitle == "Artist" && !np.Enabled, "now playing item");
        Check(playing[1].Kind == MenuEntryKind.Controls && playing[1].Checked, "controls row shows pause while playing");
        var light = playing.First(e => e.Id == "light");
        Check(light.Title == "Light On" && light.Checked, "Light On item");
        var anim = playing.First(e => e.Id == "animation").Children!;
        Check(anim.Count == 6 && anim.All(e => e.Subtitle.Length > 0) && anim.Count(e => e.Checked) == 1
              && anim.First(e => e.Checked).Id == "mode:MusicSync", "Animation submenu with subtitles and one checkmark");
        var colors = playing.First(e => e.Id == "colors").Children!;
        Check(Ids(colors).SequenceEqual(new[]
              {
                  "style:TrueMatch", "style:Vibrant", "style:TrueNeutrals", "-", "source:Album", "-", "source:Custom", "-",
                  "source:Sunset", "source:Ocean", "source:Neon", "source:Aurora", "source:Mono", "source:TrueWhite", "source:TrueBlack",
                  "-", "pickStart", "pickEnd",
              }), "Colors submenu order and separators: " + string.Join(",", Ids(colors)));
        Check(colors.First(e => e.Id == "pickStart").Title == "Pick Gradient Start Color…" && colors.First(e => e.Id == "pickEnd").Title == "Pick Gradient End Color…",
              "gradient picker titles");
        Check(colors.Where(e => e.Id.StartsWith("style:")).All(e => e.Subtitle.Length > 0), "colour styles have subtitles");
        var glow = playing.First(e => e.Id == "glow");
        Check(glow.Kind == MenuEntryKind.Slider && glow.Title == "Glow" && glow.Subtitle == "50 %", "inline Glow slider");
        Check(playing.First(e => e.Id == "status").Title == "Beat Sync: listening to Spotify", "status line");
        Check(playing.Last().Title == "Quit BeatBorder" && playing[^2].Title == "Settings…" && playing[^3].Title == "Check for Updates…", "menu footer titles");
        Check(!playing.Any(e => e.Title.Contains("Width") || e.Title.Contains("Beat Punch") || e.Title.Contains("Beat Delay") || e.Title == "More"),
              "Settings-only items left the tray menu");

        var idle = TrayMenuModel.Build(new TrayMenuState(s, null, null, false, true, "Apple Music", "Apple Music", new BeatStatus(BeatStatusKind.Waiting)));
        Check(idle[0].Title == "Apple Music isn't playing anything" && !idle[0].Enabled && idle[1].Id == "controls" && !idle[1].Checked,
              "running player with nothing playing");
        var closed = TrayMenuModel.Build(new TrayMenuState(s, null, null, false, false, "Spotify", "Spotify", new BeatStatus(BeatStatusKind.Waiting)));
        Check(closed[0].Id == "openPlayer" && closed[0].Title == "Open Spotify" && closed[0].Enabled && closed[1].Id == "-", "Open <player> when it isn't running");
        var none = TrayMenuModel.Build(new TrayMenuState(s, null, null, false, false, "Spotify", null, new BeatStatus(BeatStatusKind.Off)));
        Check(none[0].Title == "Install Spotify or Apple Music to sync with music" && !none[0].Enabled, "install hint without a player");
        var off = TrayMenuModel.Build(new TrayMenuState(s with { Enabled = false }, null, null, false, false, "Spotify", null, new BeatStatus(BeatStatusKind.Off)));
        Check(!off.First(e => e.Id == "light").Checked, "Light On unchecked when off");
    }

    static SettingsContext Ctx(StartupState startup = StartupState.Off) =>
        new("Spotify", 48, new BeatStatus(BeatStatusKind.Listening), startup);

    static string[] RowIds(List<SettingsSection> m, string section) => m.First(x => x.Title == section).Rows.Select(r => r.Id).ToArray();

    static void TestSettingsModelAndLayout()
    {
        var d = new SettingsData();
        var m = SettingsModel.Build(d, Ctx());
        Check(m.Select(x => x.Title).SequenceEqual(new[] { "General", "Light", "Performance", "Theme", "Beat", "Displays", "Updates", "Accessibility", "" }),
              "Settings sections in Mac order");
        Check(RowIds(m, "General").SequenceEqual(new[] { "enabled", "musicSource", "launchAtLogin", "miniPlayer" }), "General rows");
        Check(RowIds(m, "Light").SequenceEqual(new[] { "mode", "colorSource", "colorStyle", "colorStyleNote", "intensity", "thickness", "movingLights", "equalizer" }),
              "Light rows (album + Vibrant)");
        Check(RowIds(m, "Performance").SequenceEqual(new[] { "quality", "qualityNote", "frameRateLimit", "frameRateNote", "resolution", "resolutionNote" }),
              "Performance rows");
        Check(RowIds(m, "Beat").SequenceEqual(new[] { "sensitivity", "syncOffset", "timingButtons", "latencyNote", "beatStatus" }), "Beat rows");
        Check(RowIds(m, "Displays").SequenceEqual(new[] { "displays", "hdr", "hdrNote", "hideFromCapture" }), "Displays rows");
        Check(RowIds(m, "Updates").SequenceEqual(new[] { "autoCheckUpdates", "updatesRow", "logsRow" }), "Updates rows");
        Check(m.First(x => x.Title == "Accessibility").Footer == UiText.ReduceFlashingFooter, "Reduce Flashing footer");
        var rows = m.SelectMany(x => x.Rows).ToDictionary(r => r.Id);
        Check(rows["enabled"].Label == "Light on" && rows["miniPlayer"].Label == "Mini player" && rows["launchAtLogin"].Label == "Launch at login",
              "General labels");
        Check(rows["intensity"].Text == UiText.GlowValue(d.Intensity) && rows["thickness"].Label == "Width" && rows["sensitivity"].Label == "Beat punch"
              && rows["syncOffset"].Label == "Beat timing" && rows["syncOffset"].Text == "Automatic", "slider labels and values");
        Check(!rows["hdr"].Enabled && rows["hdrNote"].Text == UiText.HdrNote, "HDR glow is shown disabled with a macOS-only note");
        Check(rows["updatesRow"].Label == "Check for Updates…" && rows["updatesRow"].Text == UiText.UpdatesCaption, "updates row");
        Check(rows["star"].Label == "Star BeatBorder on GitHub", "Star link shown by default");
        Check(rows["colorStyleNote"].Text == d.ColorStyle.Subtitle(), "colour style caption follows the style");

        var trueMatch = SettingsModel.Build(d with { ColorStyle = ColorStyle.TrueMatch }, Ctx());
        Check(RowIds(trueMatch, "Light").Contains("whiteCoverAccents"), "white-cover accents for Album + True Match");
        var custom = SettingsModel.Build(d with { ColorSource = ColorSource.Custom, ColorStyle = ColorStyle.TrueMatch }, Ctx());
        Check(!RowIds(custom, "Light").Contains("whiteCoverAccents") && RowIds(custom, "Light").Contains("customA") && RowIds(custom, "Light").Contains("customB"),
              "gradient rows only for Custom Gradient");
        var lumn = SettingsModel.Build(d with { Mode = AnimationMode.Lumn }, Ctx()).SelectMany(x => x.Rows).ToDictionary(r => r.Id);
        Check(lumn["thickness"].Label == "Thickness" && !lumn["movingLights"].Enabled && !lumn["equalizer"].Enabled, "Lumn disables moving lights and equalizer");
        var con = SettingsModel.Build(d with { Mode = AnimationMode.Constellation }, Ctx()).SelectMany(x => x.Rows).ToDictionary(r => r.Id);
        Check(con["movingLights"].Enabled && !con["equalizer"].Enabled && con["movingLights"].Help == "Show a shooting star along the rim.",
              "Constellation keeps moving lights, disables equalizer");
        var hidden = SettingsModel.Build(d with { HideStarPrompt = true }, Ctx());
        Check(!hidden.Any(x => x.Title.Length == 0), "dismissed Star prompt stays hidden");
        Check(RowIds(SettingsModel.Build(d, Ctx(StartupState.Unavailable)), "General").Contains("launchNote")
              && !SettingsModel.Build(d, Ctx(StartupState.Unavailable)).SelectMany(x => x.Rows).First(r => r.Id == "launchAtLogin").Enabled,
              "launch at login unavailable from a temporary folder");
        Check(RowIds(SettingsModel.Build(d, Ctx(StartupState.NeedsApproval)), "General").Contains("launchApproval"), "launch at login needs approval row");

        // Layout: everything fits the 480 pt window, rows sit inside their cards and never overlap.
        foreach (var model in new[] { m, custom, SettingsModel.Build(d, Ctx(StartupState.NeedsApproval)) })
        {
            int width = SettingsLayout.ClientWidth - 17;
            var lay = SettingsLayout.Compute(model, width, SettingsLayout.EstimateText);
            int total = model.Sum(x => x.Rows.Count);
            Check(lay.Rows.Count == total && lay.Cards.Count == model.Count, "layout places every row and card");
            Check(lay.Rows.All(r => r.X >= SettingsLayout.Margin && r.X + r.Width <= width - SettingsLayout.Margin), "rows fit the window width");
            var ordered = lay.Rows.OrderBy(r => r.Y).ToList();
            Check(ordered.Zip(ordered.Skip(1)).All(p => p.First.Y + p.First.Height <= p.Second.Y), "rows don't overlap");
            Check(lay.Rows.All(r => lay.Cards.Any(c => r.Y >= c.Y && r.Y + r.Height <= c.Y + c.Height)), "rows sit inside their cards");
            Check(lay.Headers.All(h => lay.Rows.All(r => h.Y + h.Height <= r.Y || h.Y >= r.Y + r.Height)), "headers don't overlap rows");
            Check(lay.Height > SettingsLayout.ClientHeight, "the form scrolls in a 720 pt window, like the Mac");
            var choice = lay.Row("mode");
            Check(choice.Height == SettingsLayout.ChoicesHeaderHeight + 6 * SettingsLayout.ChoiceHeight, "animation list height");
        }
        Check(SettingsLayout.ClientWidth == 480 && SettingsLayout.ClientHeight == 720, "Settings window is 480 x 720");
    }

    static void TestWindowGeometry()
    {
        Check(MiniPlayerLayout.Width == 320 && MiniPlayerLayout.Height == 96 && MiniPlayerLayout.Art == 70 && MiniPlayerLayout.ArtRadius == 12,
              "mini player is 320 x 96 with 70 pt artwork");
        Check(MiniPlayerLayout.TextX + MiniPlayerLayout.TextWidth + MiniPlayerLayout.Padding == MiniPlayerLayout.Width, "mini player text column fits");
        int top = MiniPlayerLayout.ColumnTop(true, false);
        int bottom = top + MiniPlayerLayout.TitleHeight + MiniPlayerLayout.ArtistHeight + MiniPlayerLayout.ProgressHeight + MiniPlayerLayout.ControlsHeight
                     + 3 * MiniPlayerLayout.Spacing;
        Check(top >= 0 && bottom <= MiniPlayerLayout.Height, $"mini player column fits vertically ({top}..{bottom})");
        Check(3 * MiniPlayerLayout.ButtonWidth + 2 * MiniPlayerLayout.ButtonSpacing <= MiniPlayerLayout.TextWidth, "mini player controls fit");
        Check(WelcomeLayout.Width == 520 && WelcomeLayout.Height == 560 && WelcomeLayout.Padding == 32 && WelcomeLayout.Icon == 56, "welcome window geometry");
        Check(WelcomeLayout.Title == "Welcome to BeatBorder" && WelcomeLayout.LaunchAtLogin == "Open BeatBorder when I log in", "welcome text");

        var screens = new List<(int, int, int, int)> { (0, 0, 1920, 1040), (1920, 0, 2560, 1400) };
        Check(WindowFrames.IsOnScreen(1580, 24, 320, 96, screens), "mini player default position is on screen");
        Check(WindowFrames.IsOnScreen(4200, 100, 320, 96, screens), "window on the second display is on screen");
        Check(!WindowFrames.IsOnScreen(5000, 100, 320, 96, screens) && !WindowFrames.IsOnScreen(100, -200, 320, 96, screens),
              "window off every display is moved back");
        WindowFrames.Save("TestFrame", 123, -45);
        Check(WindowFrames.Load("TestFrame") == (123, -45) && WindowFrames.Load("Missing") == null, "window positions round-trip");
    }

    static string ReleaseJson(params string[] assets) =>
        "{\"tag_name\":\"v1.4.0\",\"name\":\"BeatBorder 1.4\",\"html_url\":\"https://github.com/johansimn/BeatBorder/releases/tag/v1.4.0\",\"body\":\"Notes\",\"assets\":["
        + string.Join(",", assets.Select(a => $"{{\"name\":\"{a}\",\"browser_download_url\":\"https://example.invalid/{a}\",\"size\":10}}")) + "]}";

    static void TestUpdater()
    {
        Check(Updater.LatestUrl.EndsWith("/releases/latest"), "updater asks for /releases/latest");
        Check(Updater.IsNewer("v1.4.0", "1.3.0") && !Updater.IsNewer("v1.3.0", "1.3.0") && !Updater.IsNewer("1.2.9", "1.3.0")
              && Updater.IsNewer("1.10", "1.9.9"), "version comparison");
        Check(Updater.DisplayVersion("v1.4.0") == "1.4.0", "display version drops v");
        Check(Updater.ErrorForStatus(200) == null && Updater.ErrorForStatus(404) == "No BeatBorder release was found on GitHub."
              && Updater.ErrorForStatus(403) == Updater.ErrorForStatus(429) && Updater.ErrorForStatus(500) == "GitHub returned HTTP 500.",
              "GitHub error messages");
        var both = Updater.ParseRelease(ReleaseJson("BeatBorder-macOS.zip", "BeatBorder-Windows-x64.zip", "BeatBorder-Windows-x64.zip.sha256",
                                                    "BeatBorder-Windows-ARM64.zip", "BeatBorder-Windows-ARM64.zip.sha256"));
        Check(both.Tag == "v1.4.0" && both.Assets.Count == 5 && both.Notes == "Notes", "release JSON parses");
        Check(Updater.PickAsset(both, false)?.Name == "BeatBorder-Windows-x64.zip", "x64 picks the x64 zip");
        Check(Updater.PickAsset(both, true)?.Name == "BeatBorder-Windows-ARM64.zip", "ARM64 picks the ARM64 zip");
        var armOnly = Updater.ParseRelease(ReleaseJson("BeatBorder-Windows-ARM64.zip"));
        Check(Updater.PickAsset(armOnly, false) == null, "x64 never takes an ARM64 build");
        var x64Only = Updater.ParseRelease(ReleaseJson("BeatBorder-Windows-x64.zip"));
        Check(Updater.PickAsset(x64Only, true)?.Name == "BeatBorder-Windows-x64.zip", "ARM64 falls back to x64");
        Check(Updater.PickAsset(Updater.ParseRelease(ReleaseJson("BeatBorder-macOS.zip")), false) == null, "no Windows asset");
        Check(Updater.ChecksumAsset(both, both.Assets[1])?.Name == "BeatBorder-Windows-x64.zip.sha256"
              && Updater.ChecksumAsset(x64Only, x64Only.Assets[0]) == null, "checksum asset lookup");
        string abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
        Check(Updater.Sha256Hex(System.Text.Encoding.ASCII.GetBytes("abc")) == abc, "SHA-256 known vector");
        Check(Updater.ParseChecksum(abc.ToUpperInvariant() + "  BeatBorder-Windows-x64.zip\n") == abc, "checksum file parses (sha256sum format)");
        Check(Updater.ParseChecksum("nope") == null && Updater.ParseChecksum("") == null && Updater.ParseChecksum(abc[..63]) == null,
              "invalid checksum files rejected");
        string longNotes = new string('x', 4000);
        Check(Updater.ClipNotes(longNotes).Length == Updater.NotesLimit + 1 && Updater.ClipNotes(longNotes).EndsWith("…") && Updater.NotesLimit == 3500,
              "release notes clipped at 3500 characters");
        Check(Updater.PromptText("1.3.0", "  Fixes  ") == "You have 1.3.0.\n\nFixes" && Updater.PromptText("1.3.0", null) == "You have 1.3.0.",
              "install prompt text");
    }

    static void TestThemeColors()
    {
        var p3 = OKLab.FromDisplayP3(new Vector3(0.5f, 0.4f, 1f));
        Near(p3.L, 0.626, 0.004, "P3 (0.5, 0.4, 1) OKLab L");
        Near(p3.A, 0.066, 0.004, "P3 (0.5, 0.4, 1) OKLab a");
        Near(p3.B, -0.220, 0.004, "P3 (0.5, 0.4, 1) OKLab b");
        var red = OKLab.FromDisplayP3(new Vector3(1, 0, 0));
        Check(!red.InGamut && red.GamutMapped().InGamut, "P3 red is outside sRGB and maps into it");
        var white = ColorMath.ParseColor("p3:1,1,1");
        Check(white is Vector3 w && ColorMath.ToHex(w) == "#FFFFFF", "p3 white parses to #FFFFFF");
        Check(ColorMath.ParseColor("p3:1,0") == null && ColorMath.ParseColor("p3:a,b,c") == null && ColorMath.ParseColor(null) == null,
              "invalid p3 rejected");
        Check(ColorMath.ParseColor("#ff3cac") is Vector3 h && ColorMath.ToHex(h) == "#FF3CAC", "hex colours still parse");
        Check(ColorMath.NormalizeColor("p3:0.5,0.4,1") == "p3:0.5,0.4,1" && ColorMath.NormalizeColor("#ff3cac") == "#FF3CAC"
              && ColorMath.NormalizeColor("bogus") == null, "colour normalisation keeps p3 and uppercases hex");

        var theme = ThemeIO.FromSettings(new SettingsData { CustomA = "p3:0.5,0.4,1", CustomB = "#2b86c5", Hdr = true }, "P3");
        string json = ThemeIO.ToJson(theme);
        Check(json.Contains("\"customA\": \"p3:0.5,0.4,1\"") && json.Contains("\"customB\": \"#2B86C5\"") && json.Contains("\"hdr\": true"),
              "theme writes p3 colours and hdr");
        var keys = new List<string>();
        using (var doc = JsonDocument.Parse(json)) keys.AddRange(doc.RootElement.EnumerateObject().Select(p => p.Name));
        Check(keys.SequenceEqual(keys.OrderBy(k => k, StringComparer.Ordinal)), "theme keys are sorted like the Mac's JSONEncoder: " + string.Join(",", keys));
        var parsed = ThemeIO.Parse(json);
        Check(parsed.CustomA == "p3:0.5,0.4,1" && parsed.Hdr == true, "theme p3 + hdr round-trip");
        string macTheme = "{\"version\":1,\"name\":\"Mac\",\"mode\":\"lumn\",\"colorSource\":\"custom\",\"colorStyle\":\"vibrant\",\"customA\":\"p3:1,0.2,0.6\","
                          + "\"customB\":\"#2B86C5\",\"intensity\":1,\"thickness\":120,\"sensitivity\":0.5,\"syncOffset\":0,\"equalizer\":true,"
                          + "\"movingLights\":true,\"reduceFlashing\":false,\"whiteCoverAccents\":false,\"quality\":\"extreme\",\"hdr\":true}";
        string path = Path.Combine(Settings.Folder, "mac.beatborder.json");
        File.WriteAllText(path, macTheme);
        var result = ThemeIO.ImportFile(path);
        Check(result.Ok && Settings.Current.CustomA == "p3:1,0.2,0.6" && Settings.Current.Hdr && Settings.Current.Mode == AnimationMode.Lumn,
              "Mac theme with p3 colour imports");
        Check(ColorMath.ToHex(Settings.CustomAColor) != "#FF3CAC", "imported p3 colour is used (gamut mapped)");
        File.WriteAllText(path, macTheme.Replace("\"version\":1", "\"version\":2"));
        var newer = ThemeIO.ImportFile(path);
        Check(!newer.Ok && newer.Title == "This theme needs a newer BeatBorder", "newer theme version refused with the Mac's message");
        File.WriteAllText(path, "not json");
        var broken = ThemeIO.ImportFile(path);
        Check(!broken.Ok && broken.Title == "Couldn't read that theme", "unreadable theme refused with the Mac's message");
        Check(ThemeIO.FileName("My/Look") == "My-Look.beatborder.json" && ThemeIO.FileName(" ") == "BeatBorder Theme.beatborder.json", "theme file names");
        Settings.Update(x => { x.CustomA = "#FF3CAC"; x.Hdr = false; x.Mode = AnimationMode.MusicSync; });
    }

    static void TestSettingsDefaultsAndUpgrade(string dataDir)
    {
        var d = new SettingsData();
        Check(!d.Hdr && !d.HideStarPrompt && !d.WelcomeShown, "new settings: HDR off, Star prompt shown, welcome pending");
        var json = JsonSerializer.Serialize(d with { HideStarPrompt = true, Hdr = true }, Settings.Json);
        Check(json.Contains("\"hideStarPrompt\": true") && json.Contains("\"hdr\": true"), "settings write hideStarPrompt and hdr");
        var load = typeof(Settings).GetMethod("Load", BindingFlags.NonPublic | BindingFlags.Static);
        string file = Path.Combine(dataDir, "settings.json");
        string saved = File.Exists(file) ? File.ReadAllText(file) : "";
        try
        {
            File.WriteAllText(file, "{\"Mode\":\"Lumn\",\"Enabled\":true}");
            var upgraded = load?.Invoke(null, null) as SettingsData;
            Check(upgraded != null && upgraded.WelcomeShown, "upgrading from a build without the welcome window skips it");
            File.WriteAllText(file, "{\"Mode\":\"Lumn\",\"WelcomeShown\":false}");
            var fresh = load?.Invoke(null, null) as SettingsData;
            Check(fresh != null && !fresh.WelcomeShown, "an unfinished welcome is shown again");
        }
        finally
        {
            if (saved.Length > 0) File.WriteAllText(file, saved); else File.Delete(file);
        }
    }
}
