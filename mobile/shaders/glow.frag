#version 460 core
// The rim light: a line-by-line port of the Mac's Metal shader (Sources/Shader.swift,
// glow_fragment) for Flutter's FragmentProgram, SDR only. Keep it in step with that file.
//
// Flutter runtime effects have float uniforms and samplers only (no unsigned integers, bit
// operations or dynamic indexing), so:
//  - the 24 equalizer bands are six vec4s, read with tent weights (the same as Metal's
//    mix(bands[b0], bands[b1], fract(fi)));
//  - the 256-stop palette ring is a 256x2 RGBA8 texture holding each 16-bit channel as a high
//    byte (row 0) and a low byte (row 1), read at texel centres and blended here with wrapping,
//    like Metal's linear/repeat sampler;
//  - Constellation's PCG hash of each star cell comes from a lookup texture computed with exact
//    32-bit integer maths in Dart (lib/render/glow_textures.dart): cells -2...253 in x and y, two
//    texels per cell (hash.x, hash.y), each a 16-bit value in R (high byte) and G (low byte);
//  - the 8-bit dither uses a float hash (same triangular +-1 step noise, a different pattern).
// FlutterFragCoord() is in the canvas's local space: the painter draws in physical pixels.

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;        // whole screen, in pixels
uniform vec2 uOrigin;      // top-left of the drawn area on the screen, in pixels
uniform float uThickness;  // glow reach in pixels
uniform float uCorner;     // display corner radius in pixels
uniform float uIntensity;  // master brightness (already includes fade in/out)
uniform float uPhase;      // slow rotation of the base gradient around the rim, wraps at 1
uniform float uClock;      // animation clock in seconds (frozen in Still)
uniform float uPulse;      // beat envelope, 0..1
uniform float uLevel;      // smoothed loudness / breathing, 0..1
uniform float uTravel;     // position of the travelling lights around the rim, wraps at 1
uniform float uFrameIndex; // changes every frame, for the dither
uniform float uStreaks;    // how strong the travelling lights are, 0..1
uniform float uAccent;     // snare/clap sparkle envelope, 0..1
uniform float uQuality;    // 0 low, 1 normal, 2 extreme
uniform vec4 uNotch;       // x, y, w, h in pixels, top-left origin; w == 0 when there is no notch
uniform vec4 uBands0;      // smoothed spectrum, 0..1, bass first (bands 0-3)
uniform vec4 uBands1;
uniform vec4 uBands2;
uniform vec4 uBands3;
uniform vec4 uBands4;
uniform vec4 uBands5;      // bands 20-23
uniform float uDrop;       // burst after a breakdown, 0..1
uniform float uEqAmount;   // how strongly the spectrum shapes the rim, 0..1
uniform float uProportional;
uniform float uMode;       // 0 = neon rim, 1 = Lumn ambient wash, 2 = Constellation
uniform float uAlphaGain;  // 1 / the window's opacity (Android overlays: 1 / 0.8); 1 = the Mac's output
uniform sampler2D uLut;    // 256x2: palette ring, high bytes then low bytes
uniform sampler2D uHash;   // 512x256: PCG hash of star cells

out vec4 fragColor;

const float PI = 3.14159265358979;

float sdRoundBox(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

vec3 toLinear(vec3 c) {
    vec3 hi = pow((max(c, 0.04045) + 0.055) / 1.055, vec3(2.4));
    return mix(hi, c / 12.92, vec3(lessThanEqual(c, vec3(0.04045))));
}

vec3 toGamma(vec3 c) {
    c = clamp(c, 0.0, 1.0);
    vec3 hi = 1.055 * pow(max(c, 0.0031308), vec3(1.0 / 2.4)) - 0.055;
    return mix(hi, c * 12.92, vec3(lessThanEqual(c, vec3(0.0031308))));
}

vec3 oklab(vec3 p3) {
    vec3 c = toLinear(p3);
    vec3 lms = vec3(0.4813873939 * c.r + 0.4621125371 * c.g + 0.0565000705 * c.b,
                    0.2288225632 * c.r + 0.6532215125 * c.g + 0.1179559252 * c.b,
                    0.0839493105 * c.r + 0.2241824719 * c.g + 0.6918682323 * c.b);
    lms = pow(max(lms, 0.0), vec3(1.0 / 3.0));
    return vec3(0.2104542553 * lms.x + 0.7936177850 * lms.y - 0.0040720468 * lms.z,
                1.9779984951 * lms.x - 2.4285922050 * lms.y + 0.4505937099 * lms.z,
                0.0259040371 * lms.x + 0.7827717662 * lms.y - 0.8086757660 * lms.z);
}

vec3 fromOklab(vec3 lab) {
    float l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
    float m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
    float s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
    l = l * l * l; m = m * m * m; s = s * s * s;
    return toGamma(vec3(3.1275980365 * l - 2.2569789321 * m + 0.1293808914 * s,
                        -1.0908951434 * l + 2.4132402457 * m - 0.3223450984 * s,
                        -0.0260167007 * l - 0.5080943481 * m + 1.5341110270 * s));
}

float tanhApprox(float x) {
    // tanh is not available in Flutter shaders; exact formula, overflow-safe for x >= 0 and < 0.
    float e = exp(-2.0 * abs(x));
    return sign(x) * (1.0 - e) / (1.0 + e);
}

// One 16-bit palette stop (row 0 high byte, row 1 low byte).
vec3 lutStop(float i) {
    float u = (i + 0.5) / 256.0;
    vec3 hi = floor(texture(uLut, vec2(u, 0.25)).rgb * 255.0 + 0.5);
    vec3 lo = floor(texture(uLut, vec2(u, 0.75)).rgb * 255.0 + 0.5);
    return (hi * 256.0 + lo) / 65535.0;
}

// Metal: lut.sample(linear, repeat) at fract(fract(t) + 0.5 / 256): stop i at t = i / 256,
// linear in between, wrapping from stop 255 back to stop 0.
vec3 paletteAt(float t) {
    float x = fract(t) * 256.0;
    float i0 = floor(x);
    float f = x - i0;
    i0 = mod(i0, 256.0);
    return mix(lutStop(i0), lutStop(mod(i0 + 1.0, 256.0)), f);
}

float decode16(vec2 v) {
    vec2 b = floor(v * 255.0 + 0.5);
    return (b.x * 256.0 + b.y) / 65535.0;
}

// hash2(uint2(int2(cid) + 1024)) from the lookup texture (cid integral, -2...253).
vec2 cellHash(vec2 cid) {
    float x = (cid.x + 2.0) * 2.0 + 0.5;
    float y = (cid.y + 2.0 + 0.5) / 256.0;
    return vec2(decode16(texture(uHash, vec2(x / 512.0, y)).rg),
                decode16(texture(uHash, vec2((x + 1.0) / 512.0, y)).rg));
}

// 8-bit dither noise source (uniform in 0..1 for both components).
vec2 ditherHash(vec2 p) {
    p = floor(p) + vec2(mod(uFrameIndex * 7919.0, 4093.0), mod(uFrameIndex * 104729.0, 4091.0));
    vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

/// Position around the rim as a fraction of the perimeter, clockwise from the top-left corner.
float rimPosition(vec2 px, vec2 size, float blend) {
    float W = size.x, H = size.y, P = 2.0 * (W + H);
    vec4 dist = vec4(px.y, W - px.x, H - px.y, px.x);                        // top, right, bottom, left
    vec4 s = vec4(px.x, W + px.y, W + H + (W - px.x), 2.0 * W + H + (H - px.y));
    float nearest = min(min(dist.x, dist.y), min(dist.z, dist.w));
    vec4 w = exp(-(dist - nearest) / max(blend, 1.0));
    vec4 ang = s / P * 2.0 * PI;
    float a = atan(dot(w, sin(ang)), dot(w, cos(ang)));
    return fract(a / (2.0 * PI) + 1.0);
}

/// A comet of light at `head` (fraction of the perimeter) moving forwards: bright head, long tail.
float streak(float pos, float head, float len) {
    float d = fract(pos - head + 0.5) - 0.5;   // signed distance along the rim, -0.5..0.5
    return exp(-abs(d) / (d > 0.0 ? len * 0.22 : len)) * (1.0 - smoothstep(0.38, 0.50, abs(d)));
}

/// Distance from the lit boundary (positive inward), including the notch cut-out.
float edgeDistance(vec2 px, vec2 size, float corner, vec4 notch) {
    vec2 c = size * 0.5;
    float d = -sdRoundBox(px - c, c, corner);
    if (notch.z > 0.0) {
        vec2 half_ = vec2(notch.z * 0.5, notch.w);
        vec2 center = vec2(notch.x + half_.x, notch.y);
        d = min(d, max(sdRoundBox(px - center, half_, notch.w * 0.32), 0.0));
    }
    return d;
}

float segmentDistanceSquared(vec2 p, vec2 a, vec2 b) {
    vec2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
    vec2 v = pa - ba * h;
    return dot(v, v);
}

float bandsAt(float fi) {
    // mix(bands[b0], bands[b1], fract(fi)) with b0 = min(int(fi), 23), b1 = min(b0 + 1, 23).
    float f = clamp(fi, 0.0, 23.0);
    vec4 base = vec4(0.0, 1.0, 2.0, 3.0);
    return dot(uBands0, max(1.0 - abs(f - base), 0.0))
         + dot(uBands1, max(1.0 - abs(f - (base + 4.0)), 0.0))
         + dot(uBands2, max(1.0 - abs(f - (base + 8.0)), 0.0))
         + dot(uBands3, max(1.0 - abs(f - (base + 12.0)), 0.0))
         + dot(uBands4, max(1.0 - abs(f - (base + 16.0)), 0.0))
         + dot(uBands5, max(1.0 - abs(f - (base + 20.0)), 0.0));
}

vec4 glow(vec2 px) {
    vec2 c = uSize * 0.5;

    // Distance from the lit boundary, positive towards the middle of the screen. The notch is a
    // box hanging from the top edge (extended upwards so its top corners stay square).
    float d = -sdRoundBox(px - c, c, uCorner);
    if (uNotch.z > 0.0) {
        vec2 half_ = vec2(uNotch.z * 0.5, uNotch.w);
        vec2 center = vec2(uNotch.x + half_.x, uNotch.y);
        d = min(d, max(sdRoundBox(px - center, half_, uNotch.w * 0.32), 0.0));
    }
    if (d < 0.0) { return vec4(0.0); }

    // Beats swell the border outward and trigger a travelling pulse wave along the rim.
    float th = max(uThickness * (1.0 + 0.32 * uPulse + 0.07 * uLevel + 0.14 * uDrop), 1.0);
    bool lumn = abs(uMode - 1.0) < 0.5;
    bool constellation = uMode > 1.5;
    float thr = max(uThickness * (1.0 + 0.26 * uPulse + 0.05 * uLevel + 0.12 * uDrop), 1.0);
    if (constellation) {
        if (d > th * 1.55) { return vec4(0.0); }
    } else if (lumn) {
        if (d > thr * 1.42) { return vec4(0.0); }
    } else if (d > th * 1.35) {
        return vec4(0.0);
    }

    float ph = fract(uPhase);
    float tr = fract(uTravel);
    float pos = rimPosition(px, uSize, (lumn ? thr : th) * 0.6);

    // Base band: the palette ring around the rim, slowly rotating.
    vec3 col = paletteAt(pos + ph);

    int q = int(uQuality + 0.5);

    // Constellation: a field of stars in the rim band, joined by fine links.
    if (constellation) {
        float reach = th * 1.22;
        float cell = max(uThickness * 0.50, 38.0);
        vec2 base = floor(px / cell);
        vec3 starRGB = vec3(0.0);
        vec3 linkRGB = vec3(0.0);
        float starA = 0.0;
        float linkA = 0.0;
        float beat = 1.0 + 0.55 * uPulse + 0.16 * uLevel + 0.20 * uDrop;
        float lineW = max(1.0, uThickness * 0.009);
        for (int j = -1; j <= 1; j++) {
            for (int i = -1; i <= 1; i++) {
                vec2 cid = base + vec2(float(i), float(j));
                vec2 h = cellHash(cid);
                if (h.x < 0.30) { continue; }   // leave gaps so the links form figures, not a mesh
                vec2 drift = vec2(sin(uClock * 0.07 + h.y * 6.2831853),
                                  cos(uClock * 0.06 + h.x * 6.2831853)) * cell * 0.10;
                vec2 star = (cid + 0.16 + 0.68 * h) * cell + drift;
                float ds = edgeDistance(star, uSize, uCorner, uNotch);
                if (ds < 0.0 || ds > reach * 1.35) { continue; }
                float fade = 1.0 - smoothstep(reach * 0.55, reach * 1.35, ds);
                float tw = 0.58 + 0.42 * sin(uClock * (0.7 + 1.4 * h.x) + h.y * 6.2831853 + ph * 6.2831853);
                tw = 0.42 + 0.58 * max(tw, 0.0);
                float wave = 0.72 + 0.28 * sin(pos * 12.5663706 - uClock * 0.9 + h.y * 6.2831853);
                vec3 scol = paletteAt(fract((star.x + star.y * 0.63) / (uSize.x + uSize.y) + ph));
                float anchor = smoothstep(0.82, 0.98, h.x);
                vec3 hot = mix(scol, vec3(1.0), 0.52 + 0.30 * anchor);
                float dist2 = dot(px - star, px - star);
                float radius = (1.0 + 2.4 * h.y) * (0.82 + 0.34 * tw) * (1.0 + 0.38 * uPulse) * (1.0 + 1.6 * anchor);
                float halo = exp(-dist2 / max(radius * radius * 4.0, 1e-3));
                float core = halo * halo * halo * halo;
                float sa = (core * 0.95 + halo * 0.32) * fade * tw * beat * wave;
                // Four cusps and a soft core.
                vec2 axis = sqrt(abs(px - star) / max(1.0, radius * 2.1));
                float glint = 1.0 - smoothstep(0.91, 1.08, axis.x + axis.y);
                sa += glint * (0.36 + 0.62 * anchor) * fade * tw * beat;
                starRGB += hot * sa;
                starA += sa;
                // Sparse diagonals break up the grid. Each edge has exactly one owner: every link
                // starts here and goes right or vertically.
                if (h.y > 0.80 || px.x + 3.5 * lineW < cid.x * cell) { continue; }
                int connections = q < 1 ? 1 : ((h.y < 0.38 && q >= 2) ? 3 : 2);
                for (int k = 0; k < 3; k++) {
                    if (k >= connections) { break; }
                    int side = q < 1 ? (h.y < 0.5 ? 0 : 1) : k;
                    vec2 nid = cid + (side == 0 ? vec2(1.0, 0.0) :
                                      side == 1 ? vec2(0.0, 1.0) :
                                      vec2(1.0, h.x < 0.65 ? 1.0 : -1.0));
                    vec2 margin = vec2(3.5 * lineW);
                    if (any(lessThan(px + margin, min(star, nid * cell))) ||
                        any(greaterThan(px - margin, max(star, (nid + 1.0) * cell)))) { continue; }
                    vec2 nh = cellHash(nid);
                    if (nh.x < 0.30) { continue; }
                    vec2 ndrift = vec2(sin(uClock * 0.07 + nh.y * 6.2831853),
                                       cos(uClock * 0.06 + nh.x * 6.2831853)) * cell * 0.10;
                    vec2 nstar = (nid + 0.16 + 0.68 * nh) * cell + ndrift;
                    float nds = edgeDistance(nstar, uSize, uCorner, uNotch);
                    if (nds < 0.0 || nds > reach * 1.35) { continue; }
                    vec2 delta = nstar - star;
                    float len = length(delta);
                    if (len > cell * 1.50) { continue; }
                    float ld2 = segmentDistanceSquared(px, star, nstar);
                    float line = exp(-ld2 / max(lineW * lineW, 1e-3));
                    float nearEnd = 1.0 - smoothstep(reach * 0.55, reach * 1.35, nds);
                    float la = line * (1.0 - len / (cell * 1.50)) * min(fade, nearEnd) * (0.28 + 0.26 * uPulse + 0.10 * uLevel);
                    linkRGB += mix(scol, vec3(1.0), 0.35) * la;
                    linkA += la;
                }
            }
        }
        // Two opposing pools of light wrap continuously across the corners.
        float arc = 0.5 + 0.5 * cos(12.5663706 * (pos - tr));
        float band = max(1.25, min(5.0, uThickness * 0.028));
        float rim = exp(-d / band) * (0.18 + 0.82 * arc);
        vec3 rimCol = col;
        float shoot = streak(pos, tr, 0.105) * (0.32 + 0.68 * uAccent) * uStreaks * exp(-d / (band * 2.4));
        vec3 shootCol = mix(paletteAt(tr + 0.12), vec3(1.0), 0.56);
        vec3 nebula = rimCol * (0.030 + 0.045 * uPulse) * exp(-d / max(uThickness * 0.62, 1.0));
        // A faint dark veil inside the band keeps the stars readable over bright wallpapers.
        vec3 dark = vec3(0.010, 0.012, 0.030);
        float veilA = 0.20 * (1.0 - smoothstep(0.0, th * 1.55, d)) * min(1.0, uIntensity);
        float drive = uIntensity * (0.86 + 0.20 * uLevel);
        vec3 rgb = nebula + starRGB + linkRGB + rimCol * rim * (0.92 + 0.25 * uPulse) + shootCol * shoot * 0.85 + dark * veilA;
        float a = clamp((starA * 0.82 + linkA * 0.55 + rim * (0.88 + 0.12 * uPulse) + shoot * 0.80 + 0.012) * drive + veilA, 0.0, 1.0);
        rgb = clamp(rgb * drive, 0.0, a);
        // Fade all layers to zero before the strip ends, including the shooting star.
        float edgeFade = 1.0 - smoothstep(1.20 * th, 1.55 * th, d);
        a *= edgeFade;
        rgb *= edgeFade;
        if (q < 2) {
            vec2 r = ditherHash(px);
            float n = (r.x + r.y - 1.0) / 255.0;
            a = clamp(a + n, 0.0, 1.0);
            rgb = clamp(rgb + n, 0.0, a);
        }
        return vec4(rgb, a);
    }

    // Lumn: a wide, soft ambient wash around a thin coloured rim; three broad lobes (plus a faster
    // six-lobe ripple) sweep around the rim.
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
        if (profile < 0.0008) { return vec4(0.0); }
        float drive = 0.62 + 0.95 * uPulse + 0.16 * uLevel + 0.25 * uDrop;
        float g = profile * uIntensity * drive * 1.90;
        float a = clamp(0.98 * (1.0 - exp(-g * 1.85)), 0.0, 1.0);
        // Keep premultiplied colour within alpha.
        float gain = min(1.0 - exp(-g * 1.8), a);
        vec3 rgb = clamp(col, 0.0, 1.0) * gain;
        if (q < 2) {
            vec2 r = ditherHash(px);
            float n = (r.x + r.y - 1.0) / 255.0;
            a = clamp(a + n, 0.0, 1.0);
            rgb = clamp(clamp(col, 0.0, 1.0) * gain + n, 0.0, a);
        }
        return vec4(rgb, a);
    }

    // Travelling lights: comets (2, 3 or 4 by quality), each carrying one of the palette's colours.
    int count = q + 2;
    float lights = 0.0;
    vec3 lightCol = vec3(0.0);
    for (int k = 0; k < 4; k++) {
        if (k >= count) { break; }
        float head = fract(tr + float(k) / float(count));
        float s = streak(pos, head, 0.11);
        lights += s;
        if (uProportional < 0.5) {
            lightCol += paletteAt(float(k) / float(count) + 0.17) * s;
        }
    }
    lightCol /= max(lights, 1e-4);
    float lw = clamp(lights, 0.0, 1.0) * uStreaks;
    float spark = uAccent * lw;          // snares and claps make the travelling lights flare
    // Blend the comet into the band perceptually (an sRGB blend of two hues goes muddy).
    if (uProportional < 0.5 && lw * 0.85 > 0.002) {
        col = fromOklab(mix(oklab(col), oklab(lightCol), lw * 0.85));
    }

    // Equalizer edges: bass at the bottom centre, rising up both sides to the highs at the top.
    float W = uSize.x, H = uSize.y;
    float bottomCentre = (W + H + 0.5 * W) / (2.0 * (W + H));
    float e = abs(fract(pos - bottomCentre + 0.5) - 0.5) * 2.0;   // 0 bottom centre .. 1 top centre
    float eq = bandsAt(e * 23.0);
    float eqGain = mix(1.0, 0.3 + 1.4 * eq, uEqAmount);

    // Fluorescent flow: energy rippling along the tube, two waves drifting in opposite directions.
    float flow = 0.72 + 0.28 * (0.5 + 0.5 * sin((pos * 34.0 - uClock * 0.9) * 2.0 * PI))
                             * (0.6 + 0.4 * sin((pos * 9.0 + uClock * 0.31) * 2.0 * PI));

    // Neon tube profile: a solid tube right at the edge, a tight glow hugging it and a faint haze.
    float tubeW = max(th * 0.055, 1.5);
    float tube = exp(-(d / tubeW) * (d / tubeW));
    float near_ = exp(-d / (th * 0.16 * (1.0 + 0.25 * eq * uEqAmount))) * (1.0 - smoothstep(1.0, 1.35, d / th));
    float haze = exp(-d / (th * 0.42)) * (1.0 - smoothstep(0.9, 1.3, d / th));
    float bloom = q >= 1 ? exp(-d / (th * 0.7)) * (q == 2 ? 0.16 : 0.12) * (1.0 - smoothstep(0.85, 1.3, d / th)) : 0.0;

    // Low resting drive preserves rich colour headroom so kicks, snares and drops hit unmistakably.
    float beatWave = 1.0 + 0.28 * uPulse * (0.55 + 0.45 * cos((pos - tr) * 4.0 * PI));
    float extra = 0.55 * lw + 1.45 * uPulse + 0.35 * uLevel + 0.85 * spark + 1.1 * uDrop;
    float drive = 0.28 + 1.85 * tanhApprox(extra * 0.58);
    float g = ((tube * 1.05 * flow * beatWave + near_ * 0.78 * (0.78 + 0.22 * flow) * beatWave) * eqGain + haze * 0.30 + bloom) * uIntensity * drive;

    // Chromatic saturation curve: rich saturated colour instead of milky white buildup.
    float a = 0.96 * (1.0 - exp(-g * 1.75));
    float gain = 0.95 * (1.0 - exp(-g * 1.62));
    vec3 rgb = col * gain;

    if (q < 2) {
        // 8-bit output: triangular dither of +-1 step on colour and alpha alike.
        vec2 r = ditherHash(px);
        float n = (r.x + r.y - 1.0) / 255.0;
        a = clamp(a + n, 0.0, 1.0);
        rgb = clamp(rgb + n, 0.0, a);
    }
    return vec4(rgb, a);
}

// A window drawn at less than full opacity (Android caps click-through overlays at 80 %) shows
// alpha * colour. Scale the premultiplied pixel back up so the light composites as the Mac's does;
// where that would pass full opacity (the brightest core of the tube) alpha stops at 1 and the
// colour is scaled down evenly, keeping its hue. With a gain of 1 nothing changes.
vec4 windowCompensated(vec4 c) {
    if (uAlphaGain <= 1.0) { return c; }
    float a = min(c.a * uAlphaGain, 1.0);
    vec3 rgb = c.rgb * uAlphaGain;
    float m = max(max(rgb.r, rgb.g), rgb.b);
    if (m > a) { rgb *= a / m; }
    return vec4(rgb, a);
}

void main() {
    // One return in main(): Flutter warns about samplers with several (see flutter#190809).
    fragColor = windowCompensated(glow(FlutterFragCoord().xy + uOrigin));
}
