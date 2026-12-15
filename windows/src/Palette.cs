using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Linq;
using System.Numerics;

namespace BeatBorder;

/// Turns album art into the light around the screen. A port of the Mac app's Palette.swift:
/// the cover is clustered in OKLab into its real colour regions, weighted by size, then shaped for
/// True Match (faithful) or Vibrant (high-chroma) light.
static class Palette
{
    public struct Region
    {
        public OKLab Lab;
        public float Share;
        public bool IsWhite;
        public Region(OKLab lab, float share, bool isWhite = false) { Lab = lab; Share = share; IsWhite = isWhite; }
    }

    public static (List<Region> trueMatch, List<Region> vibrant, List<Region> trueNeutrals) ExtractBoth(Bitmap image)
    {
        var analysed = Analyse(image);
        return (Lights(analysed, ColorStyle.TrueMatch),
                Lights(analysed, ColorStyle.Vibrant),
                Lights(analysed, ColorStyle.TrueNeutrals));
    }

    /// The cover's colour regions (deterministic weighted k-means in OKLab), largest first.
    public static unsafe List<Region> Analyse(Bitmap src)
    {
        int srcW = Math.Max(src.Width, 1), srcH = Math.Max(src.Height, 1);
        int maxSrc = Math.Max(srcW, srcH);
        int width = srcW, height = srcH;
        if (maxSrc > 640)
        {
            double scale = 512.0 / maxSrc;
            width = Math.Max(1, (int)Math.Round(srcW * scale));
            height = Math.Max(1, (int)Math.Round(srcH * scale));
        }

        using var bmp = new Bitmap(width, height, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(src, 0, 0, width, height);
        }

        const int bins = 32;
        var sums = new Vector3[bins * bins * bins];
        var weights = new float[bins * bins * bins];
        var occupied = new List<int>(4096);

        var data = bmp.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            for (int y = 0; y < height; y++)
            {
                byte* row = (byte*)data.Scan0 + (long)y * data.Stride;
                for (int x = 0; x < width; x++)
                {
                    byte* p = row + x * 4;
                    float a = p[3] / 255f;
                    if (a <= 0.05f) continue;
                    var lab = OKLab.FromSrgb(new Vector3(p[2] / 255f, p[1] / 255f, p[0] / 255f));
                    if (!float.IsFinite(lab.L) || !float.IsFinite(lab.A) || !float.IsFinite(lab.B)) continue;
                    int qL = Math.Clamp((int)(lab.L / 1.05f * bins), 0, bins - 1);
                    int qA = Math.Clamp((int)((lab.A + 0.45f) / 0.90f * bins), 0, bins - 1);
                    int qB = Math.Clamp((int)((lab.B + 0.45f) / 0.90f * bins), 0, bins - 1);
                    int key = (qL << 10) | (qA << 5) | qB;
                    if (weights[key] == 0) occupied.Add(key);
                    sums[key] += new Vector3(lab.L, lab.A, lab.B) * a;
                    weights[key] += a;
                }
            }
        }
        finally { bmp.UnlockBits(data); }

        if (occupied.Count == 0) return new List<Region>();
        var points = new List<(OKLab lab, float w)>(occupied.Count);
        float total = 0;
        var mean = Vector3.Zero;
        foreach (int key in occupied)
        {
            var m = sums[key] / weights[key];
            points.Add((new OKLab(m.X, m.Y, m.Z), weights[key]));
            mean += sums[key];
            total += weights[key];
        }
        if (total <= 16) return new List<Region>();
        mean /= total;

        // Deterministic k-means++ seeding (k = 24) keeps small vivid highlights and subtle shades.
        int k = Math.Min(24, points.Count);
        var centres = new List<OKLab> { new(mean.X, mean.Y, mean.Z) };
        var nearest = points.Select(p => p.lab.Distance(centres[0])).ToArray();
        while (centres.Count < k)
        {
            int best = 0; float bestScore = -1;
            for (int i = 0; i < points.Count; i++)
            {
                float s = nearest[i] * nearest[i] * points[i].w;
                if (s > bestScore) { bestScore = s; best = i; }
            }
            if (bestScore <= 1e-6f) break;
            var chosen = points[best].lab;
            centres.Add(chosen);
            for (int i = 0; i < points.Count; i++) nearest[i] = Math.Min(nearest[i], points[i].lab.Distance(chosen));
        }

        var assign = new int[points.Count];
        for (int iter = 0; iter < 14; iter++)
        {
            var cs = new Vector3[centres.Count];
            var cw = new float[centres.Count];
            for (int i = 0; i < points.Count; i++)
            {
                var (p, w) = points[i];
                int bi = 0; float bd = float.PositiveInfinity;
                for (int j = 0; j < centres.Count; j++)
                {
                    float d = p.Distance(centres[j]);
                    if (d < bd) { bd = d; bi = j; }
                }
                assign[i] = bi;
                cs[bi] += new Vector3(p.L, p.A, p.B) * w;
                cw[bi] += w;
            }
            for (int j = 0; j < centres.Count; j++)
                if (cw[j] > 0) { var m = cs[j] / cw[j]; centres[j] = new OKLab(m.X, m.Y, m.Z); }
        }

        var shares = new float[centres.Count];
        for (int i = 0; i < points.Count; i++) shares[assign[i]] += points[i].w;
        return Enumerable.Range(0, centres.Count)
            .Where(j => shares[j] > 0)
            .Select(j => new Region(centres[j], shares[j] / total))
            .OrderByDescending(r => r.Share)
            .ToList();
    }

    public static List<Region> Lights(List<Region> regions, ColorStyle style)
    {
        var families = new List<Region>();
        foreach (var region in regions.OrderByDescending(r => r.Share))
        {
            if (region.Share <= 0) continue;
            int found = families.FindIndex(family =>
            {
                if (family.Lab.Chroma < 0.032f || region.Lab.Chroma < 0.032f)
                    return family.Lab.Chroma < 0.032f && region.Lab.Chroma < 0.032f
                        && MathF.Abs(family.Lab.L - region.Lab.L) < 0.14f;
                return ColorMath.HueGap(family.Lab.Hue, region.Lab.Hue) < 0.22f
                    && MathF.Abs(family.Lab.L - region.Lab.L) < 0.22f;
            });
            if (found >= 0)
            {
                var f = families[found];
                float share = f.Share + region.Share;
                f.Lab = f.Lab.Mix(region.Lab, region.Share / share);
                f.Share = share;
                families[found] = f;
            }
            else families.Add(region);
        }
        families = families.OrderByDescending(f => f.Share).ToList();
        if (families.Count == 0) return new List<Region>();

        var picked = new List<Region> { families[0] };
        foreach (var family in families.Skip(1))
        {
            if (picked.Count < 12 && family.Share >= 0.004f) picked.Add(family);
            else
            {
                int bi = 0; float bd = float.PositiveInfinity;
                for (int i = 0; i < picked.Count; i++)
                {
                    float d = picked[i].Lab.Distance(family.Lab);
                    if (d < bd) { bd = d; bi = i; }
                }
                var p = picked[bi]; p.Share += family.Share; picked[bi] = p;
            }
        }

        var chromatic = picked.Where(r => r.Lab.Chroma >= 0.035f).ToList();
        float chromaticShare = chromatic.Sum(r => r.Share);
        Region? dominantChromatic = chromatic.Count > 0 ? chromatic.OrderByDescending(r => r.Share).First() : null;

        return style switch
        {
            ColorStyle.Vibrant => ShapeVibrant(picked, chromatic, chromaticShare),
            ColorStyle.TrueNeutrals => ShapeTrueNeutrals(picked, chromaticShare, dominantChromatic),
            _ => ShapeTrueMatch(picked, chromaticShare, dominantChromatic),
        };
    }

    static List<Region> ShapeTrueMatch(List<Region> picked, float chromaticShare, Region? dominantChromatic)
    {
        var working = picked.ToList();
        // Keep large black/white borders from washing out the rim when the cover has colour.
        if (chromaticShare >= 0.04f)
        {
            float neutralShare = 1 - chromaticShare;
            if (neutralShare > 0.25f)
            {
                float neutralScale = 0.20f / neutralShare, colorScale = 0.80f / chromaticShare;
                for (int i = 0; i < working.Count; i++)
                {
                    var r = working[i];
                    r.Share *= r.Lab.Chroma < 0.035f ? neutralScale : colorScale;
                    working[i] = r;
                }
            }
        }
        float total = Math.Max(working.Sum(r => r.Share), 1e-6f);
        working = SortAroundHueWheel(working);

        return working.Select(region =>
        {
            float share = region.Share / total;
            var c = region.Lab;
            bool isWhite = c.L >= 0.80f && c.Chroma < 0.045f;
            OKLab color;
            if (c.Chroma < 0.035f)
            {
                if (dominantChromatic is Region tint && chromaticShare >= 0.04f)
                {
                    float h = tint.Lab.Hue;
                    if (c.L < 0.35f)
                    {
                        float L = Math.Max(0.22f, Math.Min(0.34f, 0.18f + c.L * 0.42f));
                        float C = Math.Min(OKLab.MaxChroma(L, h), Math.Max(c.Chroma, 0.045f));
                        color = OKLab.Lch(L, C, h).GamutMapped();
                    }
                    else
                    {
                        float L = Math.Min(0.52f, Math.Max(0.32f, c.L * 0.56f));
                        float C = Math.Min(OKLab.MaxChroma(L, h), Math.Max(c.Chroma, 0.055f));
                        color = OKLab.Lch(L, C, h).GamutMapped();
                    }
                }
                else
                {
                    // Truly monochrome artwork: clean cool slate instead of stark white glare.
                    float L = Math.Max(0.26f, Math.Min(0.56f, 0.22f + c.L * 0.38f));
                    color = OKLab.Lch(L, Math.Max(c.Chroma, 0.035f), 4.25f).GamutMapped();
                }
            }
            else
            {
                float h = c.Hue, L = c.L;
                if (L < 0.30f) L = 0.24f + (L / 0.30f) * 0.10f;
                if (L > 0.78f) L = 0.78f - (L - 0.78f) * 0.40f;
                float room = OKLab.MaxChroma(L, h);
                float C = Math.Min(room, Math.Max(c.Chroma * 1.12f, c.Chroma));
                color = OKLab.Lch(L, C, h).GamutMapped();
            }
            return new Region(color, share, isWhite);
        }).ToList();
    }

    /// True Whites & Blacks: faithful album colors, with near-white and near-black regions snapped
    /// to exact pure white / pure black instead of being tinted or lifted.
    static List<Region> ShapeTrueNeutrals(List<Region> picked, float chromaticShare, Region? dominantChromatic)
    {
        var working = picked.ToList();
        if (chromaticShare >= 0.04f)
        {
            float neutralShare = 1 - chromaticShare;
            if (neutralShare > 0.25f)
            {
                float neutralScale = 0.20f / neutralShare, colorScale = 0.80f / chromaticShare;
                for (int i = 0; i < working.Count; i++)
                {
                    var r = working[i];
                    r.Share *= r.Lab.Chroma < 0.035f ? neutralScale : colorScale;
                    working[i] = r;
                }
            }
        }
        float total = Math.Max(working.Sum(r => r.Share), 1e-6f);
        working = SortAroundHueWheel(working);

        return working.Select(region =>
        {
            float share = region.Share / total;
            var c = region.Lab;
            bool isWhite = c.L >= 0.80f && c.Chroma < 0.045f;
            if (c.L >= 0.92f && c.Chroma <= 0.03f) return new Region(new OKLab(1, 0, 0), share, true);
            if (c.L <= 0.08f && c.Chroma <= 0.03f) return new Region(new OKLab(0, 0, 0), share, false);
            OKLab color;
            if (c.Chroma < 0.035f)
            {
                if (dominantChromatic is Region tint && chromaticShare >= 0.04f)
                {
                    float h = tint.Lab.Hue;
                    if (c.L < 0.35f)
                    {
                        float L = Math.Max(0.22f, Math.Min(0.34f, 0.18f + c.L * 0.42f));
                        float C = Math.Min(OKLab.MaxChroma(L, h), Math.Max(c.Chroma, 0.045f));
                        color = OKLab.Lch(L, C, h).GamutMapped();
                    }
                    else
                    {
                        float L = Math.Min(0.52f, Math.Max(0.32f, c.L * 0.56f));
                        float C = Math.Min(OKLab.MaxChroma(L, h), Math.Max(c.Chroma, 0.055f));
                        color = OKLab.Lch(L, C, h).GamutMapped();
                    }
                }
                else
                {
                    float L = Math.Max(0.26f, Math.Min(0.56f, 0.22f + c.L * 0.38f));
                    color = OKLab.Lch(L, Math.Max(c.Chroma, 0.035f), 4.25f).GamutMapped();
                }
            }
            else
            {
                float h = c.Hue, L = c.L;
                if (L < 0.30f) L = 0.24f + (L / 0.30f) * 0.10f;
                if (L > 0.78f) L = 0.78f - (L - 0.78f) * 0.40f;
                float room = OKLab.MaxChroma(L, h);
                float C = Math.Min(room, Math.Max(c.Chroma * 1.12f, c.Chroma));
                color = OKLab.Lch(L, C, h).GamutMapped();
            }
            return new Region(color, share, isWhite);
        }).ToList();
    }

    static List<Region> ShapeVibrant(List<Region> picked, List<Region> chromatic, float chromaticShare)
    {
        List<Region> working;
        if (chromaticShare >= 0.025f && chromatic.Count > 0) working = chromatic.ToList();
        else
        {
            // Monochrome cover: luminous moonlight-indigo tones.
            working = picked.Select(r =>
            {
                float L = Math.Max(0.42f, Math.Min(0.68f, 0.34f + r.Lab.L * 0.38f));
                float hue = r.Lab.L < 0.45f ? 4.55f : 3.95f;
                float C = Math.Min(OKLab.MaxChroma(L, hue), 0.14f);
                return new Region(OKLab.Lch(L, C, hue).GamutMapped(), r.Share);
            }).ToList();
        }

        working = working.Select(r => new Region(r.Lab, MathF.Pow(Math.Max(r.Share, 1e-4f), 0.65f))).ToList();
        float rawTotal = Math.Max(working.Sum(r => r.Share), 1e-6f);
        working = working.Select(r => new Region(r.Lab, r.Share / rawTotal)).ToList();
        working = SortAroundHueWheel(working);

        var shaped = working.Select(region =>
        {
            var c = region.Lab;
            if (chromaticShare < 0.025f) return region;
            float h = c.Hue;
            float cusp = CuspLightness(h);
            float L = Math.Clamp(cusp + (c.L - cusp) * 0.22f, 0.38f, 0.78f);
            float room = OKLab.MaxChroma(L, h);
            float vivid = ColorMath.Smoothstep(0.025f, 0.12f, c.Chroma);
            float C = Math.Min(room, Math.Max(c.Chroma * 1.9f, room * (0.72f + 0.26f * vivid)));
            return new Region(OKLab.Lch(L, C, h).GamutMapped(), region.Share);
        }).ToList();

        // Single-hue cover: add a vivid companion so the border stays colourful.
        if (shaped.Count == 1)
        {
            var only = shaped[0];
            float h2 = only.Lab.Hue + 0.32f;
            float cusp2 = CuspLightness(h2);
            float L2 = Math.Clamp(cusp2, 0.42f, 0.78f);
            float C2 = OKLab.MaxChroma(L2, h2) * 0.92f;
            shaped = new List<Region>
            {
                new(only.Lab, 0.68f),
                new(OKLab.Lch(L2, C2, h2).GamutMapped(), 0.32f),
            };
        }
        return shaped;
    }

    static List<Region> SortAroundHueWheel(List<Region> regions)
    {
        if (regions.Count == 0) return regions;
        int mainIndex = 0;
        for (int i = 1; i < regions.Count; i++) if (regions[i].Share > regions[mainIndex].Share) mainIndex = i;
        var main = regions[mainIndex];
        var rest = regions.Where((_, i) => i != mainIndex)
            .OrderBy(r => Angle(main.Lab.Hue, r.Lab.Hue)).ToList();
        rest.Insert(0, main);
        return rest;
    }

    /// BeatBorder's option for mostly white covers: when white covers at least half the rim and
    /// real accents are present, drop the whites and renormalise the accents. A port of
    /// Palette.accentPalette in Palette.swift.
    public static List<Region> AccentPalette(List<Region> regions, bool enabled)
    {
        if (!enabled) return regions;
        float whiteShare = regions.Where(r => r.IsWhite).Sum(r => r.Share);
        if (whiteShare < 0.5f) return regions;
        var accents = regions.Where(r => !r.IsWhite && r.Lab.Chroma >= 0.05f).ToList();
        float total = accents.Sum(r => r.Share);
        if (total < 0.01f) return regions;
        return accents.Select(r => new Region(r.Lab, r.Share / total)).ToList();
    }

    /// Each region over its share of the rim, with a short perceptual blend at each boundary.
    public static OKLab[] Ring(List<Region> regions, int count)
    {
        if (regions.Count == 0) return Array.Empty<OKLab>();
        if (regions.Count == 1) return Enumerable.Repeat(regions[0].Lab.GamutMapped(), count).ToArray();
        var segments = new (float start, float end)[regions.Count];
        float start = 0;
        for (int i = 0; i < regions.Count; i++) { segments[i] = (start, start + regions[i].Share); start += regions[i].Share; }
        var first = regions[0];
        var ring = new OKLab[count];
        for (int sample = 0; sample < count; sample++)
        {
            float x = ((float)sample / count + first.Share * 0.5f) % 1f;
            int i = Array.FindIndex(segments, s => x < s.end);
            if (i < 0) i = regions.Count - 1;
            int next = (i + 1) % regions.Count, previous = (i + regions.Count - 1) % regions.Count;
            var region = regions[i];
            float inset = Math.Min(0.042f, Math.Min(region.Share, regions[previous].Share) * 0.32f);
            float outset = Math.Min(0.042f, Math.Min(region.Share, regions[next].Share) * 0.32f);
            float fromStart = x - segments[i].start, toEnd = segments[i].end - x;
            if (fromStart < inset && inset > 0)
                ring[sample] = regions[previous].Lab.Mix(region.Lab, ColorMath.Smoothstep(-inset, inset, fromStart)).GamutMapped();
            else if (toEnd < outset && outset > 0)
                ring[sample] = region.Lab.Mix(regions[next].Lab, ColorMath.Smoothstep(-outset, outset, -toEnd)).GamutMapped();
            else
                ring[sample] = region.Lab.GamutMapped();
        }
        return ring;
    }

    /// The lightness at which hue h reaches its largest displayable chroma.
    public static float CuspLightness(float h)
    {
        float best = 0.7f, bestC = 0;
        for (float L = 0.32f; L <= 0.97f; L += 0.02f)
        {
            float c = OKLab.MaxChroma(L, h);
            if (c > bestC) { bestC = c; best = L; }
        }
        return best;
    }

    /// Any palette (preset, custom gradient) made rim-ready without reordering it.
    public static List<Vector3> Blendable(IEnumerable<Vector3> colours, ColorStyle style)
    {
        var labs = colours.Select(c =>
        {
            var lab = OKLab.FromSrgb(c);
            if (lab.L >= 0.97f && lab.Chroma <= 0.012f) return new OKLab(1, 0, 0);
            if (lab.L <= 0.03f && lab.Chroma <= 0.012f) return new OKLab(0, 0, 0);
            if (style != ColorStyle.Vibrant) return lab.GamutMapped();
            if (lab.Chroma < 0.035f)
            {
                float l = Math.Max(0.48f, Math.Min(0.68f, lab.L * 0.68f));
                return OKLab.Lch(l, 0.14f, 4.18f).GamutMapped();
            }
            float h = lab.Hue;
            float cusp = CuspLightness(h);
            float L = Math.Clamp(cusp + (lab.L - cusp) * 0.32f, 0.38f, 0.78f);
            float room = OKLab.MaxChroma(L, h);
            return OKLab.Lch(L, Math.Min(room, Math.Max(lab.Chroma * 1.4f, room * 0.90f)), h).GamutMapped();
        }).ToList();
        if (labs.Count <= 1) return labs.Select(l => l.Srgb).ToList();
        var outList = new List<OKLab>();
        for (int i = 0; i < labs.Count; i++)
        {
            var c = labs[i];
            outList.Add(c);
            var next = labs[(i + 1) % labs.Count];
            bool muddy = ColorMath.HueGap(c.Hue, next.Hue) > 1.6f && c.Chroma > 0.05f && next.Chroma > 0.05f;
            if (muddy && outList.Count + (labs.Count - i - 1) + 1 <= 12) outList.Add(c.Mix(next, 0.5f).GamutMapped());
        }
        return outList.Select(l => l.Srgb).ToList();
    }

    /// A colour someone picked, lifted just enough to read as light.
    public static Vector3 Glowing(Vector3 colour, ColorStyle style)
    {
        var c = OKLab.FromSrgb(colour);
        if (c.L >= 0.97f && c.Chroma <= 0.012f) return Vector3.One;
        if (c.L <= 0.03f && c.Chroma <= 0.012f) return Vector3.Zero;
        float minL = style == ColorStyle.Vibrant ? 0.36f : 0.26f;
        if (c.L >= minL && style == ColorStyle.TrueMatch) return c.GamutMapped().Srgb;
        float L = Math.Max(c.L, minL);
        if (style == ColorStyle.Vibrant && c.Chroma >= 0.03f)
        {
            float room = OKLab.MaxChroma(L, c.Hue);
            float C = Math.Min(room, Math.Max(c.Chroma * 1.3f, room * 0.75f));
            return OKLab.Lch(L, C, c.Hue).GamutMapped().Srgb;
        }
        return OKLab.Lch(L, c.Chroma, c.Hue).GamutMapped().Srgb;
    }

    static float Angle(float a, float b)
    {
        float d = b - a;
        while (d < 0) d += 2 * MathF.PI;
        return d;
    }
}
