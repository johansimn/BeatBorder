using System;
using System.Collections.Generic;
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
    public     readonly AnimationMode Mode;
    readonly bool lumn;
    readonly bool constellation;
    readonly int perimeter;
    readonly float thickness0;

    public readonly (int x, int y, int w, int h)[] Strips;
    readonly ushort[][] pIndex;
    readonly ushort[][] rowIndex;

    readonly float[] colR, colG, colB, kTube, kNear, drive;
    readonly float[] tube, near, hazeBloom;
    int maxRow;
    readonly OKLab[] lightLabs = new OKLab[4];

    // Constellation sprites, rebuilt each Prepare and rasterised additively over the rim band.
    struct StarSprite { public float X, Y, Radius, Weight, Anchor, R, G, B; }
    struct LinkSprite { public float X1, Y1, X2, Y2, AlphaBase, R, G, B; }
    readonly List<StarSprite> stars = new();
    readonly List<LinkSprite> links = new();
    OKLab[] cLut = Array.Empty<OKLab>();
    float cDrive, cPulse, cLevel, cDrop, cTravel, cAccent, cStreaks, cPhase, cIntensity, cReach, cTh;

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
        constellation = mode == AnimationMode.Constellation;
        // Lumn's ambient wash is 1.5× thicker than the neon rim, swells up to 1.43× on beats
        // (pulse + level + drop) and fades out by 1.42× its swelled reach. Constellation is 1.25×
        // thicker (matching Overlay) and its reach/cut is 1.55× thick. The strip must cover the
        // full worst-case depth so the wash or star field never hits a clipped edge.
        thickness0 = thicknessPoints * scale * (lumn ? 1.5f : (constellation ? 1.25f : 1f));
        float depthFactor = lumn ? 1.42f * 1.43f : (constellation ? 1.55f * 1.55f : 1.55f * 1.35f);
        Depth = (int)Math.Max(1, Math.Min(MathF.Ceiling(thickness0 * depthFactor) + 2, Math.Min(W, H) / 2));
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
        if (constellation) { PrepareConstellation(f); return; }
        PrepareRows(f);
        PreparePerimeter(f);
    }

    static float Smooth(float e0, float e1, float x)
    {
        float t = Math.Clamp((x - e0) / (e1 - e0), 0f, 1f);
        return t * t * (3 - 2 * t);
    }

    static float Frac(float x) => x - MathF.Floor(x);

    /// PCG 2D hash ported from Shader.swift's hash2.
    static (float x, float y) Hash2(int x, int y)
    {
        unchecked
        {
            uint vx = (uint)(x + 1024), vy = (uint)(y + 1024);
            vx = vx * 1664525u + 1013904223u;
            vy = vy * 1664525u + 1013904223u;
            vx += vy * 1664525u; vy += vx * 1664525u;
            vx ^= vx >> 16; vy ^= vy >> 16;
            vx += vy * 1664525u; vy += vx * 1664525u;
            vx ^= vx >> 16; vy ^= vy >> 16;
            return (vx * (1f / 4294967295f), vy * (1f / 4294967295f));
        }
    }

    float EdgeDistance(float px, float py) => Math.Min(Math.Min(py, H - py), Math.Min(px, W - px));

    float RimPositionAt(float px, float py, float blend) => (float)RimIndex(px, py, blend) / perimeter;

    static float SegmentDistance(float px, float py, float ax, float ay, float bx, float by)
    {
        float pax = px - ax, pay = py - ay, bax = bx - ax, bay = by - ay;
        float h = Math.Clamp((pax * bax + pay * bay) / MathF.Max(bax * bax + bay * bay, 1e-4f), 0f, 1f);
        float dx = pax - bax * h, dy = pay - bay * h;
        return MathF.Sqrt(dx * dx + dy * dy);
    }

    /// Port of the Metal shader's Constellation branch: a deterministic star field with fine
    /// links, twinkle, beat swell, a shooting star and a faint dark veil inside the rim band.
    void PrepareConstellation(LightFrame f)
    {
        stars.Clear(); links.Clear();
        maxRow = Depth;
        if (f.Lut.Length == 0) return;
        cLut = f.Lut;
        cPulse = f.Pulse; cLevel = f.Level; cDrop = f.Drop;
        cTravel = f.Travel; cAccent = f.Accent; cStreaks = f.Streaks; cPhase = f.Phase;
        cIntensity = f.Intensity;
        cDrive = f.Intensity * (0.86f + 0.20f * f.Level);
        float th = MathF.Max(thickness0 * (1 + 0.32f * f.Pulse + 0.07f * f.Level + 0.14f * f.Drop), 1f);
        cTh = th;
        cReach = th * 1.22f;
        float cell = MathF.Max(thickness0 * 0.50f, 38f);
        float lineW = MathF.Max(1f, thickness0 * 0.009f);
        float beat = 1f + 0.55f * f.Pulse + 0.16f * f.Level + 0.20f * f.Drop;
        float clock = f.ClockValue;
        float blend = MathF.Max(thickness0 * 0.6f, 1f);
        float limit = MathF.Min(cReach * 1.35f, Depth - 0.5f);
        int q = Math.Clamp(f.Quality, 0, 2);
        var white = new OKLab(1, 0, 0);
        int maxCx = (int)MathF.Ceiling(W / cell) + 1;
        int maxCy = (int)MathF.Ceiling(H / cell) + 1;
        for (int cy = -1; cy <= maxCy; cy++)
        {
            for (int cx = -1; cx <= maxCx; cx++)
            {
                var h = Hash2(cx, cy);
                if (h.x < 0.30f) continue;
                float driftX = MathF.Sin(clock * 0.07f + h.y * 6.2831853f) * cell * 0.10f;
                float driftY = MathF.Cos(clock * 0.06f + h.x * 6.2831853f) * cell * 0.10f;
                float sx = (cx + 0.16f + 0.68f * h.x) * cell + driftX;
                float sy = (cy + 0.16f + 0.68f * h.y) * cell + driftY;
                float ds = EdgeDistance(sx, sy);
                if (ds < 0 || ds > limit) continue;
                float fade = 1f - Smooth(cReach * 0.55f, cReach * 1.35f, ds);
                float tw = 0.58f + 0.42f * MathF.Sin(clock * (0.7f + 1.4f * h.x) + h.y * 6.2831853f + f.Phase * 6.2831853f);
                tw = 0.42f + 0.58f * MathF.Max(tw, 0f);
                float pos = RimPositionAt(sx, sy, blend);
                float wave = 0.72f + 0.28f * MathF.Sin(pos * 12.5663706f - clock * 0.9f + h.y * 6.2831853f);
                var col = LutAt(cLut, Frac((sx + sy * 0.63f) / (W + H) + f.Phase));
                float anchor = Smooth(0.82f, 0.98f, h.x);
                var hot = col.Lerp(white, 0.52f + 0.30f * anchor).Srgb;
                float radius = (1f + 2.4f * h.y) * (0.82f + 0.34f * tw) * (1f + 0.38f * f.Pulse) * (1f + 1.6f * anchor);
                stars.Add(new StarSprite
                {
                    X = sx, Y = sy, Radius = radius, Weight = fade * tw * beat * wave, Anchor = anchor,
                    R = hot.X, G = hot.Y, B = hot.Z,
                });
                if (h.y > 0.80f) continue;
                int connections = q < 1 ? 1 : ((h.y < 0.38f && q >= 2) ? 3 : 2);
                for (int k = 0; k < connections; k++)
                {
                    int side = q < 1 ? (h.y < 0.5f ? 0 : 1) : k;
                    int nxCell = cx + (side == 0 ? 1 : (side == 1 ? 0 : 1));
                    int nyCell = cy + (side == 0 ? 0 : (side == 1 ? 1 : (h.x < 0.65f ? 1 : -1)));
                    var nh = Hash2(nxCell, nyCell);
                    if (nh.x < 0.30f) continue;
                    float ndriftX = MathF.Sin(clock * 0.07f + nh.y * 6.2831853f) * cell * 0.10f;
                    float ndriftY = MathF.Cos(clock * 0.06f + nh.x * 6.2831853f) * cell * 0.10f;
                    float nx = (nxCell + 0.16f + 0.68f * nh.x) * cell + ndriftX;
                    float ny = (nyCell + 0.16f + 0.68f * nh.y) * cell + ndriftY;
                    float nds = EdgeDistance(nx, ny);
                    if (nds < 0 || nds > limit) continue;
                    float dx = nx - sx, dy = ny - sy;
                    float len = MathF.Sqrt(dx * dx + dy * dy);
                    if (len > cell * 1.50f) continue;
                    float nearEnd = 1f - Smooth(cReach * 0.55f, cReach * 1.35f, nds);
                    var linkCol = col.Lerp(white, 0.35f).Srgb;
                    links.Add(new LinkSprite
                    {
                        X1 = sx, Y1 = sy, X2 = nx, Y2 = ny,
                        AlphaBase = (1f - len / (cell * 1.50f)) * MathF.Min(fade, nearEnd) * (0.28f + 0.26f * f.Pulse + 0.10f * f.Level),
                        R = linkCol.X, G = linkCol.Y, B = linkCol.Z,
                    });
                }
            }
        }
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
        return MathF.Exp(-MathF.Abs(d) / (d > 0 ? len * 0.22f : len)) * (1f - Smooth(0.38f, 0.50f, MathF.Abs(d)));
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
                    float w6 = MathF.Cos(twoPiL * (6f * pos + 8f * f.Travel) + 0.8f);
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

    static unsafe void AddPixel(uint* dst, int idx, float r, float g, float b, float a)
    {
        uint v = dst[idx];
        float curA = (v >> 24) & 255, curR = (v >> 16) & 255, curG = (v >> 8) & 255, curB = v & 255;
        float na = MathF.Min(255f, curA + a * 255f);
        float nr = MathF.Min(na, curR + r * 255f);
        float ng = MathF.Min(na, curG + g * 255f);
        float nb = MathF.Min(na, curB + b * 255f);
        uint A = (uint)Math.Clamp((int)MathF.Round(na), 0, 255);
        uint R = (uint)Math.Clamp((int)MathF.Round(nr), 0, 255);
        uint G = (uint)Math.Clamp((int)MathF.Round(ng), 0, 255);
        uint B = (uint)Math.Clamp((int)MathF.Round(nb), 0, 255);
        if (R > A) R = A;
        if (G > A) G = A;
        if (B > A) B = A;
        dst[idx] = (A << 24) | (R << 16) | (G << 8) | B;
    }

    unsafe void RenderConstellation(int s, IntPtr destination)
    {
        var (sx0, sy0, width, height) = Strips[s];
        uint* dst = (uint*)destination;
        var pIdx = pIndex[s]; var rIdx = rowIndex[s];
        var lut = cLut;
        if (lut.Length == 0) return;
        float drive = cDrive;
        float nebScale = MathF.Max(thickness0 * 0.62f, 1f);
        float th = MathF.Max(cTh, 1f);
        float tr = Frac(cTravel);
        float band = Math.Clamp(th * 0.028f, 1.25f, 5.0f);
        var shootCol = LutAt(lut, Frac(tr + 0.12f)).Lerp(new OKLab(1, 0, 0), 0.56f).Srgb;
        float shootBase = (0.32f + 0.68f * cAccent) * cStreaks;
        float rimK = 0.92f + 0.25f * cPulse;
        float rimA = 0.88f + 0.12f * cPulse;
        float nebK = 0.030f + 0.045f * cPulse;
        float veilK = 0.20f * MathF.Min(1f, cIntensity);
        int parts = Math.Clamp(Environment.ProcessorCount, 1, 8);
        Parallel.For(0, parts, part =>
        {
            int r0 = height * part / parts, r1 = height * (part + 1) / parts;
            for (int j = r0; j < r1; j++)
            {
                int k = j * width;
                for (int i = 0; i < width; i++, k++)
                {
                    float d = rIdx[k] + 0.5f;
                    float pos = (pIdx[k] + 0.5f) / perimeter;
                    float arc = 0.5f + 0.5f * MathF.Cos(12.5663706f * (pos - tr));
                    float rim = MathF.Exp(-d / band) * (0.18f + 0.82f * arc);
                    float shootRaw = Streak(pos, tr, 0.105f) * shootBase * MathF.Exp(-d / (band * 2.4f));
                    float veil = veilK * (1f - Smooth(0f, th * 1.55f, d));
                    float edgeFade = 1f - Smooth(1.20f * th, 1.55f * th, d);
                    var rimCol = LutAt(lut, pos + cPhase).Srgb;
                    float nebF = nebK * MathF.Exp(-d / nebScale);
                    float r = rimCol.X * nebF + rimCol.X * rim * rimK + shootCol.X * shootRaw * 0.85f + 0.010f * veil;
                    float g = rimCol.Y * nebF + rimCol.Y * rim * rimK + shootCol.Y * shootRaw * 0.85f + 0.012f * veil;
                    float b = rimCol.Z * nebF + rimCol.Z * rim * rimK + shootCol.Z * shootRaw * 0.85f + 0.030f * veil;
                    float a = Math.Clamp((rim * rimA + shootRaw * 0.80f + 0.012f) * drive + veil, 0f, 1f) * edgeFade;
                    r = Math.Clamp(r * drive * edgeFade, 0f, a);
                    g = Math.Clamp(g * drive * edgeFade, 0f, a);
                    b = Math.Clamp(b * drive * edgeFade, 0f, a);
                    uint A = (uint)Math.Clamp((int)MathF.Round(a * 255f), 0, 255);
                    uint R = Math.Min(A, (uint)Math.Clamp((int)MathF.Round(r * 255f), 0, 255));
                    uint G = Math.Min(A, (uint)Math.Clamp((int)MathF.Round(g * 255f), 0, 255));
                    uint B = Math.Min(A, (uint)Math.Clamp((int)MathF.Round(b * 255f), 0, 255));
                    dst[k] = (A << 24) | (R << 16) | (G << 8) | B;
                }
            }
        });
        if (drive <= 0.0005f) return;
        float lineW = MathF.Max(1f, thickness0 * 0.009f);
        foreach (var link in links)
        {
            if (link.AlphaBase <= 0.001f) continue;
            int x0 = Math.Max(sx0, (int)MathF.Floor(MathF.Min(link.X1, link.X2) - lineW * 3f - 1f));
            int x1 = Math.Min(sx0 + width - 1, (int)MathF.Ceiling(MathF.Max(link.X1, link.X2) + lineW * 3f + 1f));
            int y0 = Math.Max(sy0, (int)MathF.Floor(MathF.Min(link.Y1, link.Y2) - lineW * 3f - 1f));
            int y1 = Math.Min(sy0 + height - 1, (int)MathF.Ceiling(MathF.Max(link.Y1, link.Y2) + lineW * 3f + 1f));
            for (int py = y0; py <= y1; py++)
            {
                int row = (py - sy0) * width;
                for (int px = x0; px <= x1; px++)
                {
                    int idx = row + (px - sx0);
                    float edgeFade = 1f - Smooth(1.20f * th, 1.55f * th, rIdx[idx] + 0.5f);
                    if (edgeFade <= 0.001f) continue;
                    float ld = SegmentDistance(px + 0.5f, py + 0.5f, link.X1, link.Y1, link.X2, link.Y2);
                    float line = MathF.Exp(-(ld * ld) / MathF.Max(lineW * lineW, 1e-3f));
                    if (line < 0.002f) continue;
                    float la = line * link.AlphaBase * edgeFade;
                    AddPixel(dst, idx, link.R * la * drive, link.G * la * drive, link.B * la * drive, la * 0.55f * drive);
                }
            }
        }
        foreach (var star in stars)
        {
            if (star.Weight <= 0.001f) continue;
            float rad = star.Radius;
            int x0 = Math.Max(sx0, (int)MathF.Floor(star.X - rad * 3f));
            int x1 = Math.Min(sx0 + width - 1, (int)MathF.Ceiling(star.X + rad * 3f));
            int y0 = Math.Max(sy0, (int)MathF.Floor(star.Y - rad * 3f));
            int y1 = Math.Min(sy0 + height - 1, (int)MathF.Ceiling(star.Y + rad * 3f));
            float r2 = MathF.Max(rad * rad, 1e-3f);
            float denom = MathF.Max(1f, rad * 2.1f);
            for (int py = y0; py <= y1; py++)
            {
                int row = (py - sy0) * width;
                for (int px = x0; px <= x1; px++)
                {
                    int idx = row + (px - sx0);
                    float edgeFade = 1f - Smooth(1.20f * th, 1.55f * th, rIdx[idx] + 0.5f);
                    if (edgeFade <= 0.001f) continue;
                    float dx = px + 0.5f - star.X, dy = py + 0.5f - star.Y;
                    float d2 = dx * dx + dy * dy;
                    float halo = MathF.Exp(-d2 / (r2 * 4f));
                    float core = halo * halo * halo * halo;
                    float glint = (1f - Smooth(0.91f, 1.08f, MathF.Sqrt(MathF.Abs(dx) / denom) + MathF.Sqrt(MathF.Abs(dy) / denom))) * (0.36f + 0.62f * star.Anchor);
                    float sa = (core * 0.95f + halo * 0.32f + glint) * star.Weight * edgeFade;
                    if (sa < 0.002f) continue;
                    AddPixel(dst, idx, star.R * sa * drive, star.G * sa * drive, star.B * sa * drive, sa * 0.82f * drive);
                }
            }
        }
    }

    static uint MixChannel(uint c00, uint c10, uint c01, uint c11, float w00, float w10, float w01, float w11, int shift)
    {
        float v = ((c00 >> shift) & 255u) * w00 + ((c10 >> shift) & 255u) * w10
                + ((c01 >> shift) & 255u) * w01 + ((c11 >> shift) & 255u) * w11;
        return (uint)Math.Clamp((int)MathF.Round(v), 0, 255);
    }

    /// Scales a rendered strip bitmap (premultiplied BGRA) into a differently sized destination,
    /// used when the chosen Resolution preset renders at fewer or more pixels than the display.
    public static unsafe void ScaleInto(IntPtr source, int sw, int sh, IntPtr destination, int dw, int dh)
    {
        if (sw == dw && sh == dh)
        {
            Buffer.MemoryCopy((void*)source, (void*)destination, (long)dw * dh * 4, (long)sw * sh * 4);
            return;
        }
        uint* src = (uint*)source;
        uint* dst = (uint*)destination;
        float scaleX = (float)sw / dw, scaleY = (float)sh / dh;
        int parts = Math.Clamp(Environment.ProcessorCount, 1, 8);
        Parallel.For(0, parts, part =>
        {
            int y0 = dh * part / parts, y1 = dh * (part + 1) / parts;
            for (int y = y0; y < y1; y++)
            {
                float fy = (y + 0.5f) * scaleY - 0.5f;
                int sy0 = (int)MathF.Floor(fy);
                float ty = fy - sy0;
                int sy1 = Math.Clamp(sy0 + 1, 0, sh - 1);
                sy0 = Math.Clamp(sy0, 0, sh - 1);
                int row = y * dw, srcRow0 = sy0 * sw, srcRow1 = sy1 * sw;
                float iy = 1f - ty;
                for (int x = 0; x < dw; x++)
                {
                    float fx = (x + 0.5f) * scaleX - 0.5f;
                    int sx0 = (int)MathF.Floor(fx);
                    float tx = fx - sx0;
                    int sx1 = Math.Clamp(sx0 + 1, 0, sw - 1);
                    sx0 = Math.Clamp(sx0, 0, sw - 1);
                    float ix = 1f - tx;
                    uint c00 = src[srcRow0 + sx0], c10 = src[srcRow0 + sx1];
                    uint c01 = src[srcRow1 + sx0], c11 = src[srcRow1 + sx1];
                    float w00 = ix * iy, w10 = tx * iy, w01 = ix * ty, w11 = tx * ty;
                    uint A = MixChannel(c00, c10, c01, c11, w00, w10, w01, w11, 24);
                    uint R = MixChannel(c00, c10, c01, c11, w00, w10, w01, w11, 16);
                    uint G = MixChannel(c00, c10, c01, c11, w00, w10, w01, w11, 8);
                    uint B = MixChannel(c00, c10, c01, c11, w00, w10, w01, w11, 0);
                    if (R > A) R = A;
                    if (G > A) G = A;
                    if (B > A) B = A;
                    dst[row + x] = (A << 24) | (R << 16) | (G << 8) | B;
                }
            }
        });
    }

    /// Fills strip `s` (row-major, `Strips[s].w` pixels per row) with premultiplied BGRA.
    public unsafe void Render(int s, IntPtr destination)
    {
        if (constellation) { RenderConstellation(s, destination); return; }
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
