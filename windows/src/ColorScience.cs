using System;
using System.Numerics;

namespace BeatBorder;

/// OKLab / OKLCh (Björn Ottosson's perceptual colour space), ported from the Mac app's
/// ColorScience.swift. Windows desktops are sRGB, so every gamut here is sRGB.
public readonly struct OKLab : IEquatable<OKLab>
{
    public readonly float L, A, B;

    public OKLab(float l, float a, float b) { L = l; A = a; B = b; }

    /// From gamma-encoded sRGB (0...1).
    public static OKLab FromSrgb(Vector3 c) => FromLinearSrgb(new Vector3(Linear(c.X), Linear(c.Y), Linear(c.Z)));

    /// From gamma-encoded Display P3 (the Mac's wide-gamut colour space; same transfer curve as sRGB).
    public static OKLab FromDisplayP3(Vector3 p3)
    {
        float r = Linear(p3.X), g = Linear(p3.Y), b = Linear(p3.Z);
        return FromLinearSrgb(new Vector3(
            1.2249401f * r - 0.2249404f * g,
            -0.0420569f * r + 1.0420571f * g,
            -0.0196376f * r - 0.0786361f * g + 1.0982735f * b));
    }

    /// From linear sRGB (unclamped).
    public static OKLab FromLinearSrgb(Vector3 c)
    {
        float l = MathF.Cbrt(0.4122214708f * c.X + 0.5363325363f * c.Y + 0.0514459929f * c.Z);
        float m = MathF.Cbrt(0.2119034982f * c.X + 0.6806995451f * c.Y + 0.1073969566f * c.Z);
        float s = MathF.Cbrt(0.0883024619f * c.X + 0.2817188376f * c.Y + 0.6299787005f * c.Z);
        return new OKLab(
            0.2104542553f * l + 0.7936177850f * m - 0.0040720468f * s,
            1.9779984951f * l - 2.4285922050f * m + 0.4505937099f * s,
            0.0259040371f * l + 0.7827717662f * m - 0.8086757660f * s);
    }

    /// Linear sRGB, unclamped (may be out of gamut).
    public Vector3 LinearRgb
    {
        get
        {
            float l = L + 0.3963377774f * A + 0.2158037573f * B;
            float m = L - 0.1055613458f * A - 0.0638541728f * B;
            float s = L - 0.0894841775f * A - 1.2914855480f * B;
            float l3 = l * l * l, m3 = m * m * m, s3 = s * s * s;
            return new Vector3(
                4.0767416621f * l3 - 3.3077115913f * m3 + 0.2309699292f * s3,
                -1.2684380046f * l3 + 2.6097574011f * m3 - 0.3413193965f * s3,
                -0.0041960863f * l3 - 0.7034186147f * m3 + 1.7076147010f * s3);
        }
    }

    public bool InGamut
    {
        get
        {
            var c = LinearRgb;
            return c.X >= -0.0005f && c.Y >= -0.0005f && c.Z >= -0.0005f
                && c.X <= 1.0005f && c.Y <= 1.0005f && c.Z <= 1.0005f;
        }
    }

    /// Gamma-encoded sRGB, clamped to 0...1.
    public Vector3 Srgb
    {
        get { var c = LinearRgb; return new Vector3(Gamma(c.X), Gamma(c.Y), Gamma(c.Z)); }
    }

    public float Chroma => MathF.Sqrt(A * A + B * B);
    /// Hue angle in radians.
    public float Hue => MathF.Atan2(B, A);

    public static OKLab Lch(float l, float c, float h) => new(l, c * MathF.Cos(h), c * MathF.Sin(h));

    /// Same lightness and hue with chroma reduced just enough to be displayable.
    public OKLab GamutMapped()
    {
        if (InGamut) return this;
        float lo = 0, hi = Chroma, h = Hue;
        for (int i = 0; i < 18; i++)
        {
            float mid = (lo + hi) / 2;
            if (Lch(L, mid, h).InGamut) lo = mid; else hi = mid;
        }
        return Lch(L, lo, h);
    }

    /// The most chroma this lightness and hue can have in sRGB.
    public static float MaxChroma(float l, float h)
    {
        float lo = 0, hi = 0.4f;
        for (int i = 0; i < 16; i++)
        {
            float mid = (lo + hi) / 2;
            if (Lch(l, mid, h).InGamut) lo = mid; else hi = mid;
        }
        return lo;
    }

    public float Distance(OKLab o)
    {
        float dl = L - o.L, da = A - o.A, db = B - o.B;
        return MathF.Sqrt(dl * dl + da * da + db * db);
    }

    /// Perceptual blend; hue travels the short way round and chroma doesn't sag in the middle.
    public OKLab Mix(OKLab o, float t)
    {
        float c0 = Chroma, c1 = o.Chroma;
        if (c0 < 0.02f || c1 < 0.02f)
            return new OKLab(L + (o.L - L) * t, A + (o.A - A) * t, B + (o.B - B) * t);
        float dh = o.Hue - Hue;
        if (dh > MathF.PI) dh -= 2 * MathF.PI; else if (dh < -MathF.PI) dh += 2 * MathF.PI;
        return Lch(L + (o.L - L) * t, c0 + (c1 - c0) * t, Hue + dh * t);
    }

    /// Straight (component-wise) blend, for interpolating neighbouring palette stops.
    public OKLab Lerp(OKLab o, float t) => new(L + (o.L - L) * t, A + (o.A - A) * t, B + (o.B - B) * t);

    public static float Linear(float x) => x <= 0.04045f ? x / 12.92f : MathF.Pow((x + 0.055f) / 1.055f, 2.4f);

    public static float Gamma(float x)
    {
        float c = Math.Clamp(x, 0f, 1f);
        return c <= 0.0031308f ? 12.92f * c : 1.055f * MathF.Pow(c, 1 / 2.4f) - 0.055f;
    }

    public bool Equals(OKLab o) => L == o.L && A == o.A && B == o.B;
    public override bool Equals(object? obj) => obj is OKLab o && Equals(o);
    public override int GetHashCode() => HashCode.Combine(L, A, B);
    public static bool operator ==(OKLab a, OKLab b) => a.Equals(b);
    public static bool operator !=(OKLab a, OKLab b) => !a.Equals(b);
}

static class ColorMath
{
    /// Smallest angle between two hues (radians, 0...pi).
    public static float HueGap(float a, float b)
    {
        float d = MathF.Abs(a - b) % (2 * MathF.PI);
        if (d > MathF.PI) d = 2 * MathF.PI - d;
        return d;
    }

    public static float Smoothstep(float e0, float e1, float x)
    {
        float t = Math.Clamp((x - e0) / (e1 - e0), 0f, 1f);
        return t * t * (3 - 2 * t);
    }

    public static Vector3 Hex(uint hex) =>
        new(((hex >> 16) & 0xFF) / 255f, ((hex >> 8) & 0xFF) / 255f, (hex & 0xFF) / 255f);

    public static Vector3? ParseHex(string? s)
    {
        if (s == null) return null;
        s = s.Trim().TrimStart('#');
        if (s.Length != 6 || !uint.TryParse(s, System.Globalization.NumberStyles.HexNumber, null, out var v)) return null;
        return Hex(v);
    }

    /// A stored colour: `#RRGGBB`, or the Mac's wide-gamut `p3:r,g,b` (Display P3, 0...1), which is
    /// mapped into sRGB by reducing chroma at the same lightness and hue. Returns gamma sRGB.
    public static Vector3? ParseColor(string? s)
    {
        if (s == null) return null;
        var t = s.Trim();
        if (!t.StartsWith("p3:", StringComparison.OrdinalIgnoreCase)) return ParseHex(t);
        var parts = t.Substring(3).Split(',');
        if (parts.Length != 3) return null;
        var v = new float[3];
        for (int i = 0; i < 3; i++)
        {
            if (!double.TryParse(parts[i].Trim(), System.Globalization.NumberStyles.Float,
                                 System.Globalization.CultureInfo.InvariantCulture, out double d) || !double.IsFinite(d))
                return null;
            v[i] = (float)d;
        }
        return OKLab.FromDisplayP3(new Vector3(v[0], v[1], v[2])).GamutMapped().Srgb;
    }

    /// The form a colour is stored in: `p3:` values stay as written (so a Mac theme round-trips),
    /// hex is normalised to `#RRGGBB`. Null if it isn't a colour.
    public static string? NormalizeColor(string? s)
    {
        if (ParseColor(s) is not Vector3 c) return null;
        var t = s!.Trim();
        return t.StartsWith("p3:", StringComparison.OrdinalIgnoreCase) ? "p3:" + t.Substring(3) : ToHex(c);
    }

    public static string ToHex(Vector3 c)
    {
        int r = (int)MathF.Round(Math.Clamp(c.X, 0, 1) * 255), g = (int)MathF.Round(Math.Clamp(c.Y, 0, 1) * 255),
            b = (int)MathF.Round(Math.Clamp(c.Z, 0, 1) * 255);
        return $"#{r:X2}{g:X2}{b:X2}";
    }
}
