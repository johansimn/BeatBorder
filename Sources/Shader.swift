/// Metal source for the rim light, compiled at launch with `makeLibrary(source:)`.
/// Keep `Uniforms` in sync with `GlowUniforms` in Overlay.swift (checked at startup).
///
/// Each display is drawn as up to five strips along its edges (and around the notch), so only those
/// pixels are rendered and composited. Every strip runs the same shader in whole-screen coordinates:
/// `origin` is where the strip sits on the screen, `size` is the whole screen.
///
/// Colours come from a 256-stop palette ring (`lut`) that the CPU builds and blends in OKLab, so
/// what's on screen is exactly the palette BeatBorder chose, with perceptual blends between colours.
let glowShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float2 size;        // whole screen, in pixels
    float2 origin;      // top-left of this strip on the screen, in pixels
    float2 stripSize;   // this strip, in pixels
    float  thickness;   // glow reach in pixels
    float  corner;      // display corner radius in pixels
    float  intensity;   // master brightness (already includes fade in/out)
    float  phase;       // slow rotation of the base gradient around the rim, wraps at 1
    float  clock;       // animation clock in seconds (frozen in Still)
    float  pulse;       // beat envelope, 0..1, jumps on each beat then decays
    float  level;       // smoothed loudness / breathing, 0..1
    float  travel;      // position of the travelling lights around the rim, wraps at 1
    float  edr;         // extended-range headroom multiplier (1 when rendering SDR)
    float  linearOut;   // 1 when the target is a linear extended-range buffer
    float  frameIndex;  // changes every frame, for the dither
    float  streaks;     // how strong the travelling lights are, 0..1
    float  accent;      // snare/clap sparkle envelope, 0..1
    float  quality;     // 0 low, 1 normal, 2 extreme
    float4 notch;       // x, y, w, h in pixels, top-left origin; w == 0 when there is no notch
    float  bands[24];   // smoothed spectrum, 0..1, bass first
    float  drop;        // burst after a breakdown, 0..1
    float  eqAmount;    // how strongly the spectrum shapes the rim, 0..1
    float  proportionalAlbumColor;
    float  mode;         // 0 = neon rim, 1 = Lumn ambient wash, 2 = Constellation
};

struct VOut {
    float4 pos [[position]];
    float2 uv;
};

vertex VOut glow_vertex(uint vid [[vertex_id]]) {
    // One oversized triangle that covers the whole viewport.
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

static float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static float3 toLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

static float3 toGamma(float3 c) {
    c = clamp(c, 0.0, 1.0);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

static float3 oklab(float3 p3) {
    float3 c = toLinear(p3);
    float3 lms = float3(0.4813873939 * c.r + 0.4621125371 * c.g + 0.0565000705 * c.b,
                        0.2288225632 * c.r + 0.6532215125 * c.g + 0.1179559252 * c.b,
                        0.0839493105 * c.r + 0.2241824719 * c.g + 0.6918682323 * c.b);
    lms = pow(max(lms, 0.0), 1.0 / 3.0);
    return float3(0.2104542553 * lms.x + 0.7936177850 * lms.y - 0.0040720468 * lms.z,
                  1.9779984951 * lms.x - 2.4285922050 * lms.y + 0.4505937099 * lms.z,
                  0.0259040371 * lms.x + 0.7827717662 * lms.y - 0.8086757660 * lms.z);
}

static float3 fromOklab(float3 lab) {
    float l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
    float m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
    float s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
    l = l * l * l; m = m * m * m; s = s * s * s;
    return toGamma(float3(3.1275980365 * l - 2.2569789321 * m + 0.1293808914 * s,
                          -1.0908951434 * l + 2.4132402457 * m - 0.3223450984 * s,
                          -0.0260167007 * l - 0.5080943481 * m + 1.5341110270 * s));
}

/// Integer hash (PCG 2D), uniform in 0..1 for both components.
static float2 hash2(uint2 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * 1664525u; v.y += v.x * 1664525u;
    v = v ^ (v >> 16u);
    v.x += v.y * 1664525u; v.y += v.x * 1664525u;
    v = v ^ (v >> 16u);
    return float2(v) * (1.0 / 4294967295.0);
}

static float3 paletteAt(texture2d<float> lut, float t) {
    constexpr sampler ring(filter::linear, address::repeat, coord::normalized);
    // Texel i holds the stop at i/256; wrap before sampling so t == 0 and t == 1 hit identical hardware coords.
    return lut.sample(ring, float2(fract(fract(t) + 0.5 / 256.0), 0.5)).rgb;
}

/// Position around the rim as a fraction of the perimeter, clockwise from the top-left corner.
/// Each side contributes its own coordinate, weighted by how close the pixel is to that side, and the
/// result is a circular mean, so colours stay continuous around the corners.
static float rimPosition(float2 px, float2 size, float blend) {
    float W = size.x, H = size.y, P = 2.0 * (W + H);
    float4 dist = float4(px.y, W - px.x, H - px.y, px.x);                        // top, right, bottom, left
    float4 s = float4(px.x, W + px.y, W + H + (W - px.x), 2.0 * W + H + (H - px.y));
    float nearest = min(min(dist.x, dist.y), min(dist.z, dist.w));
    float4 w = exp(-(dist - nearest) / max(blend, 1.0));
    float4 ang = s / P * 2.0 * M_PI_F;
    float a = atan2(dot(w, sin(ang)), dot(w, cos(ang)));
    return fract(a / (2.0 * M_PI_F) + 1.0);
}

/// A comet of light at `head` (fraction of the perimeter) moving forwards: bright head, long tail.
static float streak(float pos, float head, float len) {
    float d = fract(pos - head + 0.5) - 0.5;   // signed distance along the rim, -0.5..0.5
    // Ease the tail to zero before the signed circular distance wraps.
    return exp(-abs(d) / (d > 0.0 ? len * 0.22 : len)) * (1.0 - smoothstep(0.38, 0.50, abs(d)));
}

/// Distance from the lit boundary (positive inward), including the notch cut-out.
static float edgeDistance(float2 px, float2 size, float corner, float4 notch) {
    float2 c = size * 0.5;
    float d = -sdRoundBox(px - c, c, corner);
    if (notch.z > 0.0) {
        float2 half_ = float2(notch.z * 0.5, notch.w);
        float2 center = float2(notch.x + half_.x, notch.y);
        d = min(d, max(sdRoundBox(px - center, half_, notch.w * 0.32), 0.0));
    }
    return d;
}

static float segmentDistanceSquared(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
    float2 v = pa - ba * h;
    return dot(v, v);
}

fragment float4 glow_fragment(VOut in [[stage_in]], constant Uniforms& u [[buffer(0)]],
                              texture2d<float> lut [[texture(0)]]) {
    float2 px = u.origin + in.uv * u.stripSize;
    float2 c = u.size * 0.5;

    // Distance from the lit boundary, positive towards the middle of the screen. The notch is a
    // box hanging from the top edge (extended upwards so its top corners stay square), and the
    // light wraps around it like any other edge.
    float d = -sdRoundBox(px - c, c, u.corner);
    if (u.notch.z > 0.0) {
        float2 half_ = float2(u.notch.z * 0.5, u.notch.w);
        float2 center = float2(u.notch.x + half_.x, u.notch.y);
        d = min(d, max(sdRoundBox(px - center, half_, u.notch.w * 0.32), 0.0));
    }
    if (d < 0.0) { return float4(0.0); }

    // Beats swell the border outward and trigger a travelling pulse wave along the rim.
    float th = max(u.thickness * (1.0 + 0.32 * u.pulse + 0.07 * u.level + 0.14 * u.drop), 1.0);
    bool lumn = abs(u.mode - 1.0) < 0.5;
    bool constellation = u.mode > 1.5;
    // Lumn has its own softer swell. Use one reach (not the neon `th` multiplied by another swell),
    // and size the early exit to that reach so the strips never clip the wash.
    float thr = max(u.thickness * (1.0 + 0.26 * u.pulse + 0.05 * u.level + 0.12 * u.drop), 1.0);
    if (constellation) {
        if (d > th * 1.55) { return float4(0.0); }
    } else if (lumn) {
        if (d > thr * 1.42) { return float4(0.0); }
    } else if (d > th * 1.35) {
        return float4(0.0);   // the strips are sized to this reach
    }

    float ph = fract(u.phase);
    float tr = fract(u.travel);
    float pos = rimPosition(px, u.size, (lumn ? thr : th) * 0.6);

    // Base band: the palette ring around the rim, slowly rotating.
    float3 col = paletteAt(lut, pos + ph);

    int q = int(u.quality + 0.5);

    // Constellation: a field of stars in the rim band, joined by fine links. Each screen cell
    // holds one deterministic star; neighbouring cells connect when close enough. Stars twinkle
    // with the music clock, the beat swells and brightens them, and a single shooting star runs
    // around the perimeter. Colours come from the same OKLab album palette as the neon rim.
    if (constellation) {
        float reach = th * 1.22;
        float cell = max(u.thickness * 0.50, 38.0);
        float2 base = floor(px / cell);
        float3 starRGB = float3(0.0);
        float3 linkRGB = float3(0.0);
        float starA = 0.0;
        float linkA = 0.0;
        // Include both ends of connections crossing a cell boundary at every quality.
        const int span = 1;
        float beat = 1.0 + 0.55 * u.pulse + 0.16 * u.level + 0.20 * u.drop;
        float lineW = max(1.0, u.thickness * 0.009);
        for (int j = -span; j <= span; j++) {
            for (int i = -span; i <= span; i++) {
                float2 cid = base + float2(float(i), float(j));
                float2 h = hash2(uint2(int2(cid) + 1024));
                if (h.x < 0.30) { continue; }   // leave gaps so the links form figures, not a mesh
                float2 drift = float2(sin(u.clock * 0.07 + h.y * 6.2831853),
                                      cos(u.clock * 0.06 + h.x * 6.2831853)) * cell * 0.10;
                float2 star = (cid + 0.16 + 0.68 * h) * cell + drift;
                float ds = edgeDistance(star, u.size, u.corner, u.notch);
                if (ds < 0.0 || ds > reach * 1.35) { continue; }
                float fade = 1.0 - smoothstep(reach * 0.55, reach * 1.35, ds);
                float tw = 0.58 + 0.42 * sin(u.clock * (0.7 + 1.4 * h.x) + h.y * 6.2831853 + ph * 6.2831853);
                tw = 0.42 + 0.58 * max(tw, 0.0);
                float wave = 0.72 + 0.28 * sin(pos * 12.5663706 - u.clock * 0.9 + h.y * 6.2831853);
                float3 col = paletteAt(lut, fract((star.x + star.y * 0.63) / (u.size.x + u.size.y) + ph));
                float anchor = smoothstep(0.82, 0.98, h.x);
                float3 hot = mix(col, float3(1.0), 0.52 + 0.30 * anchor);
                float dist2 = dot(px - star, px - star);
                float radius = (1.0 + 2.4 * h.y) * (0.82 + 0.34 * tw) * (1.0 + 0.38 * u.pulse) * (1.0 + 1.6 * anchor);
                float halo = exp(-dist2 / max(radius * radius * 4.0, 1e-3));
                float core = halo * halo * halo * halo;
                float sa = (core * 0.95 + halo * 0.32) * fade * tw * beat * wave;
                // Four cusps and a soft core, like the word markers in LyricScreen.
                float2 axis = sqrt(abs(px - star) / max(1.0, radius * 2.1));
                float glint = 1.0 - smoothstep(0.91, 1.08, axis.x + axis.y);
                sa += glint * (0.36 + 0.62 * anchor) * fade * tw * beat;
                starRGB += hot * sa;
                starA += sa;
                // Sparse diagonals break up the grid. Each edge has exactly one owner.
                // Every link starts here and goes right or vertically. Its ends
                // stay inside their own cells, so cull impossible pairs before
                // computing neighbor motion, distance to the notch or line falloff.
                if (h.y > 0.80 || px.x + 3.5 * lineW < cid.x * cell) { continue; }
                int connections = q < 1 ? 1 : ((h.y < 0.38 && q >= 2) ? 3 : 2);
                for (int k = 0; k < connections; k++) {
                    int side = q < 1 ? (h.y < 0.5 ? 0 : 1) : k;
                    float2 nid = cid + (side == 0 ? float2(1.0, 0.0) :
                                        side == 1 ? float2(0.0, 1.0) :
                                        float2(1.0, h.x < 0.65 ? 1.0 : -1.0));
                    float2 margin = float2(3.5 * lineW);
                    if (any(px + margin < min(star, nid * cell)) ||
                        any(px - margin > max(star, (nid + 1.0) * cell))) { continue; }
                    float2 nh = hash2(uint2(int2(nid) + 1024));
                    if (nh.x < 0.30) { continue; }
                    float2 ndrift = float2(sin(u.clock * 0.07 + nh.y * 6.2831853),
                                           cos(u.clock * 0.06 + nh.x * 6.2831853)) * cell * 0.10;
                    float2 nstar = (nid + 0.16 + 0.68 * nh) * cell + ndrift;
                    float nds = edgeDistance(nstar, u.size, u.corner, u.notch);
                    if (nds < 0.0 || nds > reach * 1.35) { continue; }
                    float2 delta = nstar - star;
                    float len = length(delta);
                    if (len > cell * 1.50) { continue; }
                    float ld2 = segmentDistanceSquared(px, star, nstar);
                    float line = exp(-ld2 / max(lineW * lineW, 1e-3));
                    float nearEnd = 1.0 - smoothstep(reach * 0.55, reach * 1.35, nds);
                    float la = line * (1.0 - len / (cell * 1.50)) * min(fade, nearEnd) * (0.28 + 0.26 * u.pulse + 0.10 * u.level);
                    linkRGB += mix(col, float3(1.0), 0.35) * la;
                    linkA += la;
                }
            }
        }
        // Two opposing pools of light wrap continuously across the corners.
        float arc = 0.5 + 0.5 * cos(12.5663706 * (pos - tr));
        float band = max(1.25, min(5.0, u.thickness * 0.028));
        float rim = exp(-d / band) * (0.18 + 0.82 * arc);
        float3 rimCol = col;
        float shoot = streak(pos, tr, 0.105) * (0.32 + 0.68 * u.accent)
                      * u.streaks * exp(-d / (band * 2.4));
        float3 shootCol = mix(paletteAt(lut, tr + 0.12), float3(1.0), 0.56);
        float3 nebula = rimCol * (0.030 + 0.045 * u.pulse)
            * exp(-d / max(u.thickness * 0.62, 1.0));
        // A faint dark veil inside the band keeps the stars readable over bright wallpapers.
        float3 dark = float3(0.010, 0.012, 0.030);
        float veilA = 0.20 * (1.0 - smoothstep(0.0, th * 1.55, d)) * min(1.0, u.intensity);
        float drive = u.intensity * (0.86 + 0.20 * u.level);
        float3 rgb = nebula + starRGB + linkRGB + rimCol * rim * (0.92 + 0.25 * u.pulse) + shootCol * shoot * 0.85 + dark * veilA;
        float a = clamp((starA * 0.82 + linkA * 0.55 + rim * (0.88 + 0.12 * u.pulse) + shoot * 0.80 + 0.012) * drive + veilA, 0.0, 1.0);
        rgb = clamp(rgb * drive, 0.0, a);
        // Fade all layers to zero before the strip ends, including the shooting star.
        float edgeFade = 1.0 - smoothstep(1.20 * th, 1.55 * th, d);
        a *= edgeFade;
        rgb *= edgeFade;
        if (u.linearOut > 0.5) {
            float linGain = toLinear(float3(a)).r;
            float boost = 1.0 + (min(u.edr, 2.2) - 1.0) * clamp(starA + shoot, 0.0, 1.0);
            rgb = toLinear(clamp(rgb / max(a, 1e-3), 0.0, 1.0)) * linGain * boost;
        } else if (q < 2) {
            float2 r = hash2(uint2(px) + uint2(uint(u.frameIndex) * 7919u, uint(u.frameIndex) * 104729u));
            float n = (r.x + r.y - 1.0) / 255.0;
            a = clamp(a + n, 0.0, 1.0);
            rgb = clamp(rgb + n, 0.0, a);
        }
        return float4(rgb, a);
    }

    // Lumn: a wide, soft ambient wash. The CPU builds a two-colour (60% / 40%) OKLab palette ring.
    // A thin coloured rim stays lit all the way round, while a brighter, thicker wash chases
    // counterclockwise inside it: three broad lobes (plus a faster six-lobe ripple) sweep around
    // the rim, opening a flat full-colour plateau and wide halo where they pass and letting the
    // wash thin out between them. Beats swell reach and drive brightness; colours migrate with
    // the ring (u.phase) slightly faster than the lobes (u.travel).
    if (lumn) {
        float x = d / thr;
        float cut = 1.0 - smoothstep(0.86, 1.42, x);
        float thin = exp(-d / (thr * 0.018));
        float w3 = cos(6.2831853 * 3.0 * (pos + tr));
        // The ripple must complete an integer number of cycles per lap.
        float w6 = cos(6.2831853 * (6.0 * pos + 8.0 * tr) + 0.8);
        float lobe = clamp(0.5 + 0.40 * w3 + 0.15 * w6, 0.0, 1.0);
        float washW = 1.85 * pow(lobe, 1.35);
        float wash = exp(-max(d - thr * 0.056, 0.0) / (thr * 0.071));
        float halo = 0.06 * exp(-d / (thr * 0.35));
        float profile = cut * (0.90 * thin + washW * wash + halo);
        if (profile < 0.0008) { return float4(0.0); }
        float drive = 0.62 + 0.95 * u.pulse + 0.16 * u.level + 0.25 * u.drop;
        float g = profile * u.intensity * drive * 1.90;
        float a = clamp(0.98 * (1.0 - exp(-g * 1.85)), 0.0, 1.0);
        // Keep premultiplied colour within alpha (Windows clamps the same way).
        float gain = min(1.0 - exp(-g * 1.8), a);
        float3 rgb = clamp(col, 0.0, 1.0) * gain;
        if (u.linearOut > 0.5) {
            float linGain = toLinear(float3(gain)).r;
            float boost = 1.0 + (min(u.edr, 2.2) - 1.0) * clamp(profile * (0.65 + 0.35 * u.pulse), 0.0, 1.0);
            rgb = toLinear(clamp(col, 0.0, 1.0)) * linGain * boost;
        } else if (q < 2) {
            float2 r = hash2(uint2(px) + uint2(uint(u.frameIndex) * 7919u, uint(u.frameIndex) * 104729u));
            float n = (r.x + r.y - 1.0) / 255.0;
            a = clamp(a + n, 0.0, 1.0);
            rgb = clamp(clamp(col, 0.0, 1.0) * gain + n, 0.0, a);
        }
        return float4(rgb, a);
    }

    // Travelling lights: comets (2, 3 or 4 by quality), each carrying one of the palette's colours,
    // chasing each other around the screen.
    int count = q + 2;
    float lights = 0.0;
    float3 lightCol = float3(0.0);
    for (int k = 0; k < count; k++) {
        float head = fract(tr + float(k) / float(count));
        float s = streak(pos, head, 0.11);
        lights += s;
        if (u.proportionalAlbumColor < 0.5) {
            lightCol += paletteAt(lut, float(k) / float(count) + 0.17) * s;
        }
    }
    lightCol /= max(lights, 1e-4);
    float lw = clamp(lights, 0.0, 1.0) * u.streaks;
    float spark = u.accent * lw;          // snares and claps make the travelling lights flare
    // Blend the comet into the band perceptually (an sRGB blend of two hues goes muddy).
    if (u.proportionalAlbumColor < 0.5 && lw * 0.85 > 0.002) {
        col = fromOklab(mix(oklab(col), oklab(lightCol), lw * 0.85));
    }

    // Equalizer edges: bass at the bottom centre, rising through the mids up both sides to the
    // highs at the top centre (around the notch). Each stretch of rim glows with its own band.
    float W = u.size.x, H = u.size.y;
    float bottomCentre = (W + H + 0.5 * W) / (2.0 * (W + H));
    float e = abs(fract(pos - bottomCentre + 0.5) - 0.5) * 2.0;   // 0 bottom centre .. 1 top centre
    float fi = e * 23.0;
    int b0 = min(int(fi), 23);
    int b1 = min(b0 + 1, 23);
    float eq = mix(u.bands[b0], u.bands[b1], fract(fi));
    float eqGain = mix(1.0, 0.3 + 1.4 * eq, u.eqAmount);

    // Fluorescent flow: energy rippling along the tube, two waves drifting in opposite directions.
    float flow = 0.72 + 0.28 * (0.5 + 0.5 * sin((pos * 34.0 - u.clock * 0.9) * 2.0 * M_PI_F))
                             * (0.6 + 0.4 * sin((pos * 9.0 + u.clock * 0.31) * 2.0 * M_PI_F));

    // Neon tube profile: a solid, intensely coloured tube right at the edge, a tight glow hugging it
    // and a faint haze that's gone by ~1.3 widths. Nothing reaches into the screen.
    float tubeW = max(th * 0.055, 1.5);
    float tube = exp(-(d / tubeW) * (d / tubeW));
    float near_ = exp(-d / (th * 0.16 * (1.0 + 0.25 * eq * u.eqAmount))) * (1.0 - smoothstep(1.0, 1.35, d / th));
    float haze = exp(-d / (th * 0.42)) * (1.0 - smoothstep(0.9, 1.3, d / th));
    float bloom = q >= 1 ? exp(-d / (th * 0.7)) * (q == 2 ? 0.16 : 0.12) * (1.0 - smoothstep(0.85, 1.3, d / th)) : 0.0;

    // Low resting drive preserves rich color headroom so kicks, snares and drops hit unmistakably.
    float beatWave = 1.0 + 0.28 * u.pulse * (0.55 + 0.45 * cos((pos - tr) * 4.0 * M_PI_F));
    float extra = 0.55 * lw + 1.45 * u.pulse + 0.35 * u.level + 0.85 * spark + 1.1 * u.drop;
    float drive = 0.28 + 1.85 * tanh(extra * 0.58);
    float g = ((tube * 1.05 * flow * beatWave + near_ * 0.78 * (0.78 + 0.22 * flow) * beatWave) * eqGain + haze * 0.30 + bloom) * u.intensity * drive;

    // Chromatic saturation curve: rich saturated Display P3 color instead of milky white buildup.
    float a = 0.96 * (1.0 - exp(-g * 1.75));
    float gain = 0.95 * (1.0 - exp(-g * 1.62));
    float3 rgb = col * gain;

    if (u.linearOut > 0.5) {
        float linGain = toLinear(float3(gain)).r;
        // Extra headroom goes directly to chromatic emission, preserving hue without bleaching to white.
        float boost = 1.0 + (min(u.edr, 2.2) - 1.0) * clamp(tube * (0.65 + 0.35 * u.pulse) + (u.pulse * 0.35 + lw * 0.3) * near_, 0.0, 1.0);
        rgb = toLinear(clamp(col, 0.0, 1.0)) * linGain * boost;
    } else if (q < 2) {
        // 8-bit output: triangular dither of ±1 step on colour and alpha alike, so neither the long
        // falloff nor its transparency bands (Extreme renders 16-bit colour and needs none).
        float2 r = hash2(uint2(px) + uint2(uint(u.frameIndex) * 7919u, uint(u.frameIndex) * 104729u));
        float n = (r.x + r.y - 1.0) / 255.0;
        a = clamp(a + n, 0.0, 1.0);
        rgb = clamp(rgb + n, 0.0, a);
    }
    return float4(rgb, a);
}
"""
