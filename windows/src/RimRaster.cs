using System;
using System.Threading.Tasks;

namespace BeatBorder;

/// The rim light's pixels for one display, with no Windows calls in it (so it can be tested
/// anywhere). The display is covered by four strips along its edges, sized to the deepest the light
/// can reach; `Render` fills one strip with premultiplied BGRA.
///
/// The maths is the Mac app's Metal shader (Shader.swift) restated for the CPU: everything that
/// depends only on the position around the rim (palette colour, travelling lights, equalizer, flow,
/// beat wave, drive) is computed once per perimeter pixel, everything that depends only on the
/// distance from the edge (tube, glow, haze, bloom) once per pixel row, and each pixel combines the
/// two through two lookup tables.
sealed class RimRaster
{
    public readonly int W, H, Depth;
    public readonly float LaidOutThickness;
    public readonly AnimationMode Mode;
    readonly bool lumn;
    readonly int perimeter;
    readonly float thickness0;
    public readonly (int x, int y, int w, int h)[] Strips;
    readonly ushort[][] pIndex;
    readonly ushort[][] rowIndex;

    readonly float[] colR, colG, colB, kTube, kNear, drive;
    readonly float[] tube, near, hazeBloom;
    int maxRow;
    readonly OKLab[] lightLabs = new OKLab[4];

    const int CurveSize = 4096;
    const float CurveScale = 256f;
    static readonly byte[] alphaCurve = new byte[CurveSize];
    static readonly float[] gainCurve = new float[CurveSize];
    static readonly byte[] lumnAlphaCurve = new byte[CurveSize];
    static readonly float[] lumnGainCurve = new float[CurveSize];

    static RimRaster()
    {
        for (int i = 0; i < CurveSize; i++)
        {
            float g = i / CurveScale;
            alphaCurve[i] = (byte)Math.Clamp(MathF.Round(0.96f * (1 - MathF.Exp(-g * 1.75f)) * 255), 0, 255);
            gainCurve[i] = 0.95f * (1 - MathF.Exp(-g * 1.62f));
            // Lumn's own curves (Shader.swift): 0.98 alpha, 1.0 gain, clamped to alpha so the
            // premultiplied colour never exceeds it.
            float la = 0.98f * (1 - MathF.Exp(-g * 1.85f));
            lumnAlphaCurve[i] = (byte)Math.Clamp(MathF.Round(la * 255), 0, 255);
            lumnGainCurve[i] = MathF.Min(1 - MathF.Exp(-g * 1.8f), la);
        }
    }

    public RimRaster(int width, int height, float scale, float thicknessPoints, AnimationMode mode = AnimationMode.MusicSync)
    {
        W = Math.Max(width, 4); H = Math.Max(height, 4);
        LaidOutThickness = thicknessPoints;
        Mode = mode;
        lumn = mode == AnimationMode.Lumn;
        // Lumn's ambient wash is 1.5× thicker than the neon rim, swells up to 1.43× on beats
        // (pulse + level + drop) and fades out by 1.42× its swelled reach. The strip must cover
        // the full worst-case depth so the wash never hits a clipped edge.
        thickness0 = thicknessPoints * scale * (lumn ? 1.5f : 1f);
        Depth = (int)Math.Max(1, Math.Min(MathF.Ceiling(thickness0 * (lumn ? 1.42f * 1.43f : 1.55f * 1.35f)) + 2, Math.Min(W, H) / 2));
        perimeter = 2 * (W + H);
        colR = new float[perimeter]; colG = new float[perimeter]; colB = new float[perimeter];
        kTube = new float[perimeter]; kNear = new float[perimeter]; drive = new float[perimeter];
        tube = new float[Depth + 1]; near = new float[Depth + 1]; hazeBloom = new float[Depth + 1];

        Strips = new[]
        {
            (0, 0, W, Depth),
            (0, H - Depth, W, Depth),
            (0, Depth, Depth, Math.Max(H - 2 * Depth, 1)),
            (W - Depth, Depth, Depth, Math.Max(H - 2 * Depth, 1)),
        };
        float blend = Math.Max(thickness0 * 0.6f, 1);
        pIndex = new ushort[4][];
        rowIndex = new ushort[4][];
        Parallel.For(0, 4, s =>
        {
            var (x, y, w, h) = Strips[s];
            var p = new ushort[w * h];
            var r = new ushort[w * h];
            for (int j = 0; j < h; j++)
            {
                for (int i = 0; i < w; i++)
                {
                    float px = x + i + 0.5f, py = y + j + 0.5f;
                    float d = Math.Min(Math.Min(py, H - py), Math.Min(px, W - px));
                    int k = j * w + i;
                    r[k] = (ushort)Math.Min((int)d, Depth);
                    p[k] = (ushort)RimIndex(px, py, blend);
                }
            }
            pIndex[s] = p;
            rowIndex[s] = r;
        });
    }

    /// Position around the rim as a perimeter index, clockwise from the top-left corner. Near the
    /// corners each side's coordinate is weighted by closeness (a circular mean), as in the shader.
    int RimIndex(float px, float py, float blend)
    {
        float distT = py, distR = W - px, distB = H - py, distL = px;
        float nearest = Math.Min(Math.Min(distT, distR), Math.Min(distB, distL));
        bool corner = (px < Depth || px > W - Depth) && (py < Depth || py > H - Depth);
        float s;
        if (!corner)
        {
            if (nearest == distT) s = px;
            else if (nearest == distR) s = W + py;
            else if (nearest == distB) s = W + H + (W - px);
            else s = 2 * W + H + (H - py);
        }
        else
        {
            float P = perimeter;
            Span<float> dist = stackalloc float[] { distT, distR, distB, distL };
            Span<float> sv = stackalloc float[] { px, W + py, W + H + (W - px), 2 * W + H + (H - py) };
            float sinSum = 0, cosSum = 0;
            for (int i = 0; i < 4; i++)
            {
                float w = MathF.Exp(-(dist[i] - nearest) / blend);
                float ang = sv[i] / P * 2 * MathF.PI;
                sinSum += w * MathF.Sin(ang); cosSum += w * MathF.Cos(ang);
            }
            float a = MathF.Atan2(sinSum, cosSum) / (2 * MathF.PI);
            a -= MathF.Floor(a);
            s = a * P;
        }
        int idx = (int)s % perimeter;
        return idx < 0 ? idx + perimeter : idx;
    }

    /// Per-frame tables. Call once per frame before rendering the strips.
    public void Prepare(LightFrame f)
    {
        PrepareRows(f);
        PreparePerimeter(f);
    }

    void PrepareRows(LightFrame f)
    {
        int q = f.Quality;
        maxRow = 0;
        if (f.Lumn)
        {
            // Lumn's three radial bases: a thin always-lit rim, a plateau-and-shoulder wash core
            // (weighted around the rim by the travelling lobes), and a constant faint wide halo.
            float th = Math.Max(thickness0 * (1 + 0.26f * f.Pulse + 0.05f * f.Level + 0.12f * f.Drop), 1);
            for (int k = 0; k <= Depth; k++)
            {
                float d = k + 0.5f;
                if (d > th * 1.42f) { tube[k] = 0; near[k] = 0; hazeBloom[k] = 0; continue; }
                maxRow = k + 1;
                float x = d / th;
                float cut = 1 - ColorMath.Smoothstep(0.86f, 1.42f, x);
                tube[k] = MathF.Exp(-d / (th * 0.018f)) * cut;
                near[k] = MathF.Exp(-MathF.Max(d - th * 0.056f, 0) / (th * 0.071f)) * cut;
                hazeBloom[k] = 0.06f * MathF.Exp(-d / (th * 0.35f)) * cut;
            }
            return;
        }
        float th2 = Math.Max(thickness0 * (1 + 0.32f * f.Pulse + 0.07f * f.Level + 0.14f * f.Drop), 1);
        float tubeW = Math.Max(th2 * 0.055f, 1.5f);
        for (int k = 0; k <= Depth; k++)
        {
            float d = k + 0.5f;
            if (d > th2 * 1.35f) { tube[k] = 0; near[k] = 0; hazeBloom[k] = 0; continue; }
            maxRow = k + 1;
            float x = d / th2;
            tube[k] = MathF.Exp(-(d / tubeW) * (d / tubeW));
            near[k] = MathF.Exp(-d / (th2 * 0.16f)) * (1 - ColorMath.Smoothstep(1.0f, 1.35f, x));
            float haze = MathF.Exp(-d / (th2 * 0.42f)) * (1 - ColorMath.Smoothstep(0.9f, 1.3f, x));
            float bloom = q >= 1 ? MathF.Exp(-d / (th2 * 0.7f)) * (q == 2 ? 0.16f : 0.12f) * (1 - ColorMath.Smoothstep(0.85f, 1.3f, x)) : 0;
            hazeBloom[k] = haze * 0.30f + bloom;
        }
    }

    static OKLab LutAt(OKLab[] lut, float t)
    {
        int n = lut.Length;
        float x = (t - MathF.Floor(t)) * n;
        int i0 = (int)x;
        if (i0 >= n) i0 = 0;
        int i1 = (i0 + 1) % n;
        return lut[i0].Lerp(lut[i1], x - i0);
    }

    static float Streak(float pos, float head, float len)
    {
        float d = pos - head + 0.5f;
        d = d - MathF.Floor(d) - 0.5f;
        float tail = MathF.Exp(-Math.Max(-d, 0) / len);
        float nose = MathF.Exp(-Math.Max(d, 0) / (len * 0.22f));
        return tail * nose;
    }

    void PreparePerimeter(LightFrame f)
    {
        var lut = f.Lut;
        if (lut.Length == 0) return;
        if (f.Lumn)
        {
            // Lumn: the ring already holds the two-colour 60/40 gradient. The thin rim stays at
            // 0.90 everywhere; the plateau wash core is weighted by three travelling lobes (plus
            // a faster six-lobe ripple) chasing counterclockwise around the rim via f.Travel.
            float intensityL = f.Intensity;
            float beatDrive = intensityL * (0.62f + 0.95f * f.Pulse + 0.16f * f.Level + 0.25f * f.Drop) * 1.90f * CurveScale;
            const float twoPiL = 2 * MathF.PI;
            Parallel.For(0, 4, part =>
            {
                int from = perimeter * part / 4, to = perimeter * (part + 1) / 4;
                for (int i = from; i < to; i++)
                {
                    float pos = (i + 0.5f) / perimeter;
                    var rgb = LutAt(lut, pos + f.Phase).Srgb;
                    colR[i] = rgb.X * 255; colG[i] = rgb.Y * 255; colB[i] = rgb.Z * 255;
                    float w3 = MathF.Cos(twoPiL * 3f * (pos + f.Travel));
                    float w6 = MathF.Cos(twoPiL * 6f * (pos + 1.25f * f.Travel) + 0.8f);
                    float lobe = Math.Clamp(0.5f + 0.40f * w3 + 0.15f * w6, 0f, 1f);
                    float washW = 1.85f * MathF.Pow(lobe, 1.35f);
                    kTube[i] = 0.90f;
                    kNear[i] = washW;
                    drive[i] = beatDrive;
                }
            });
            return;
        }
        int count = Math.Clamp(f.Quality, 0, 2) + 2;
        for (int k = 0; k < count; k++) lightLabs[k] = LutAt(lut, (float)k / count + 0.17f);
        float bottomCentre = (W + H + 0.5f * W) / (2f * (W + H));
        const float twoPi = 2 * MathF.PI;
        float intensity = f.Intensity;
        Parallel.For(0, 4, part =>
        {
            int from = perimeter * part / 4, to = perimeter * (part + 1) / 4;
            for (int i = from; i < to; i++)
            {
                float pos = (i + 0.5f) / perimeter;
                var col = LutAt(lut, pos + f.Phase);
                float lights = 0, lL = 0, lA = 0, lB = 0;
                for (int k = 0; k < count; k++)
                {
                    float head = f.Travel + (float)k / count;
                    head -= MathF.Floor(head);
                    float s = Streak(pos, head, 0.11f);
                    lights += s;
                    lL += lightLabs[k].L * s; lA += lightLabs[k].A * s; lB += lightLabs[k].B * s;
                }
                float inv = 1 / Math.Max(lights, 1e-4f);
                float lw = Math.Clamp(lights, 0, 1) * f.Streaks;
                float spark = f.Accent * lw;
                if (lw * 0.85f > 0.002f)
                    col = col.Mix(new OKLab(lL * inv, lA * inv, lB * inv), lw * 0.85f);
                var rgb = col.Srgb;
                colR[i] = rgb.X * 255; colG[i] = rgb.Y * 255; colB[i] = rgb.Z * 255;

                float e = pos - bottomCentre + 0.5f;
                e = MathF.Abs(e - MathF.Floor(e) - 0.5f) * 2;
                float fi = e * 23;
                int b0 = Math.Min((int)fi, 23), b1 = Math.Min(b0 + 1, 23);
                float eq = f.Eq[b0] + (f.Eq[b1] - f.Eq[b0]) * (fi - MathF.Floor(fi));
                float eqGain = 1 + (0.3f + 1.4f * eq - 1) * f.EqAmount;

                float flow = 0.72f + 0.28f * (0.5f + 0.5f * MathF.Sin((pos * 34 - f.ClockValue * 0.9f) * twoPi))
                                           * (0.6f + 0.4f * MathF.Sin((pos * 9 + f.ClockValue * 0.31f) * twoPi));
                float beatWave = 1 + 0.28f * f.Pulse * (0.55f + 0.45f * MathF.Cos((pos - f.Travel) * 2 * twoPi));
                float extra = 0.55f * lw + 1.45f * f.Pulse + 0.35f * f.Level + 0.85f * spark + 1.1f * f.Drop;
                float drv = 0.28f + 1.85f * MathF.Tanh(extra * 0.58f);

                kTube[i] = 1.05f * flow * beatWave * eqGain;
                kNear[i] = 0.78f * (0.78f + 0.22f * flow) * beatWave * eqGain;
                drive[i] = intensity * drv * CurveScale;
            }
        });
    }

    /// Fills strip `s` (row-major, `Strips[s].w` pixels per row) with premultiplied BGRA.
    public unsafe void Render(int s, IntPtr destination)
    {
        var (_, _, width, height) = Strips[s];
        int rows = maxRow;
        var tb = tube; var nr = near; var hb = hazeBloom;
        var kT = kTube; var kN = kNear; var dr = drive;
        var cr = colR; var cg = colG; var cb = colB;
        var pIdx = pIndex[s]; var rIdx = rowIndex[s];
        var aCurve = lumn ? lumnAlphaCurve : alphaCurve;
        var gCurve = lumn ? lumnGainCurve : gainCurve;
        int parts = Math.Clamp(Environment.ProcessorCount, 1, 8);
        Parallel.For(0, parts, part =>
        {
            uint* dst = (uint*)destination;
            int r0 = height * part / parts, r1 = height * (part + 1) / parts;
            for (int j = r0; j < r1; j++)
            {
                int k = j * width;
                for (int i = 0; i < width; i++, k++)
                {
                    int r = rIdx[k];
                    if (r >= rows) { dst[k] = 0; continue; }
                    int p = pIdx[k];
                    float g = (tb[r] * kT[p] + nr[r] * kN[p] + hb[r]) * dr[p];
                    int gi = g >= CurveSize - 1 ? CurveSize - 1 : (int)g;
                    uint a = aCurve[gi];
                    if (a == 0) { dst[k] = 0; continue; }
                    float gain = gCurve[gi];
                    uint R = (uint)(cr[p] * gain + 0.5f), G = (uint)(cg[p] * gain + 0.5f), B = (uint)(cb[p] * gain + 0.5f);
                    if (R > a) R = a;
                    if (G > a) G = a;
                    if (B > a) B = a;
                    dst[k] = (a << 24) | (R << 16) | (G << 8) | B;
                }
            }
        });
    }
}
