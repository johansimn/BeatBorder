import AppKit
import simd

/// Target display color gamut for perceptual gamut mapping and saturation.
enum ColorGamut {
    case srgb
    case displayP3
}

/// OKLab / OKLCh (Björn Ottosson's perceptual colour space). Distances, blends and lightness here
/// match how colours look: a blue and a yellow at the same L look equally bright, a blend between two
/// hues stays colourful instead of passing through grey, and "same hue, brighter" keeps the hue a
/// person would name. BeatBorder runs in wide-gamut Display P3 and extended linear light here so Mac
/// Retina / XDR hues stay intact without clipping to sRGB.
struct OKLab: Equatable {
    var L: Float, a: Float, b: Float

    init(L: Float, a: Float, b: Float) { self.L = L; self.a = a; self.b = b }

    /// From gamma-encoded sRGB (0...1, or extended).
    init(srgb c: SIMD3<Float>) {
        self.init(linearSRGB: SIMD3(OKLab.linear(c.x), OKLab.linear(c.y), OKLab.linear(c.z)))
    }

    /// From linear sRGB (unclamped, supports extended range / Display P3 values).
    init(linearSRGB c: SIMD3<Float>) {
        let l = cbrtf(0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z)
        let m = cbrtf(0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z)
        let s = cbrtf(0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z)
        L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    }

    /// From gamma-encoded Display P3 (uses the sRGB transfer function).
    init(displayP3 c: SIMD3<Float>) {
        self.init(linearP3: SIMD3(OKLab.linear(c.x), OKLab.linear(c.y), OKLab.linear(c.z)))
    }

    /// From linear Display P3 (unclamped, supports wide-gamut and HDR highlights).
    init(linearP3 c: SIMD3<Float>) {
        let l = cbrtf(max(0.4813873939 * c.x + 0.4621125371 * c.y + 0.0565000705 * c.z, 0))
        let m = cbrtf(max(0.2288225632 * c.x + 0.6532215125 * c.y + 0.1179559252 * c.z, 0))
        let s = cbrtf(max(0.0839493105 * c.x + 0.2241824719 * c.y + 0.6918682323 * c.z, 0))
        L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    }

    /// From any `NSColor` (catalog, grayscale, sRGB, Display P3, or extended range) without clipping
    /// wide-gamut Display P3 colours to sRGB.
    init(nsColor color: NSColor) {
        if let p3 = color.usingColorSpace(.displayP3) {
            self.init(displayP3: SIMD3(Float(p3.redComponent), Float(p3.greenComponent), Float(p3.blueComponent)))
        } else if let ext = color.usingColorSpace(.extendedSRGB) {
            let lin = SIMD3(OKLab.signedLinear(Float(ext.redComponent)),
                            OKLab.signedLinear(Float(ext.greenComponent)),
                            OKLab.signedLinear(Float(ext.blueComponent)))
            self.init(linearSRGB: lin)
        } else {
            self.init(srgb: color.rgb)
        }
    }

    /// Linear sRGB, unclamped (may be out of sRGB gamut).
    var linearRGB: SIMD3<Float> {
        let l = L + 0.3963377774 * a + 0.2158037573 * b
        let m = L - 0.1055613458 * a - 0.0638541728 * b
        let s = L - 0.0894841775 * a - 1.2914855480 * b
        let l3 = l * l * l, m3 = m * m * m, s3 = s * s * s
        return SIMD3(4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
                     -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
                     -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3)
    }

    /// Linear Display P3, unclamped (may be out of P3 gamut).
    var linearP3: SIMD3<Float> {
        let l = L + 0.3963377774 * a + 0.2158037573 * b
        let m = L - 0.1055613458 * a - 0.0638541728 * b
        let s = L - 0.0894841775 * a - 1.2914855480 * b
        let l3 = l * l * l, m3 = m * m * m, s3 = s * s * s
        return SIMD3(3.1275980365 * l3 - 2.2569789321 * m3 + 0.1293808914 * s3,
                     -1.0908951434 * l3 + 2.4132402457 * m3 - 0.3223450984 * s3,
                     -0.0260167007 * l3 - 0.5080943481 * m3 + 1.5341110270 * s3)
    }

    func inGamut(_ gamut: ColorGamut) -> Bool {
        let c = gamut == .displayP3 ? linearP3 : linearRGB
        return c.x >= -0.0005 && c.y >= -0.0005 && c.z >= -0.0005
            && c.x <= 1.0005 && c.y <= 1.0005 && c.z <= 1.0005
    }

    var inGamut: Bool { inGamut(.srgb) }

    /// Gamma-encoded sRGB, clamped.
    var srgb: SIMD3<Float> {
        let c = linearRGB
        return SIMD3(OKLab.gamma(c.x), OKLab.gamma(c.y), OKLab.gamma(c.z))
    }

    /// Gamma-encoded Display P3, clamped.
    var displayP3: SIMD3<Float> {
        let c = linearP3
        return SIMD3(OKLab.gamma(c.x), OKLab.gamma(c.y), OKLab.gamma(c.z))
    }

    /// Wide-gamut Display P3 NSColor for UI swatches and controls.
    var nsColor: NSColor {
        let p3 = gamutMapped(.displayP3).displayP3
        return NSColor(displayP3Red: CGFloat(p3.x), green: CGFloat(p3.y), blue: CGFloat(p3.z), alpha: 1)
    }

    var chroma: Float { (a * a + b * b).squareRoot() }
    /// Hue angle in radians.
    var hue: Float { atan2(b, a) }

    static func lch(_ L: Float, _ C: Float, _ h: Float) -> OKLab { OKLab(L: L, a: C * cos(h), b: C * sin(h)) }

    /// The same lightness and hue with chroma reduced just enough to be displayable in `gamut`
    /// (keeps the hue exact instead of clipping channels, which shifts it).
    func gamutMapped(_ gamut: ColorGamut = .srgb) -> OKLab {
        if inGamut(gamut) { return self }
        var lo: Float = 0, hi = chroma
        let h = hue
        for _ in 0..<18 {
            let mid = (lo + hi) / 2
            if OKLab.lch(L, mid, h).inGamut(gamut) { lo = mid } else { hi = mid }
        }
        return OKLab.lch(L, lo, h)
    }

    /// The most chroma this lightness and hue can have in `gamut`.
    static func maxChroma(L: Float, h: Float, gamut: ColorGamut = .srgb) -> Float {
        var lo: Float = 0, hi: Float = gamut == .displayP3 ? 0.5 : 0.4
        for _ in 0..<16 {
            let mid = (lo + hi) / 2
            if lch(L, mid, h).inGamut(gamut) { lo = mid } else { hi = mid }
        }
        return lo
    }

    func distance(_ o: OKLab) -> Float { simd_distance(SIMD3(L, a, b), SIMD3(o.L, o.a, o.b)) }

    /// Perceptual blend; hue travels the short way round and chroma doesn't sag in the middle.
    func mix(_ o: OKLab, _ t: Float) -> OKLab {
        let c0 = chroma, c1 = o.chroma
        if c0 < 0.02 || c1 < 0.02 {
            return OKLab(L: L + (o.L - L) * t, a: a + (o.a - a) * t, b: b + (o.b - b) * t)
        }
        var dh = o.hue - hue
        if dh > .pi { dh -= 2 * .pi } else if dh < -.pi { dh += 2 * .pi }
        return OKLab.lch(L + (o.L - L) * t, c0 + (c1 - c0) * t, hue + dh * t)
    }

    static func linear(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4) }
    static func signedLinear(_ x: Float) -> Float { x < 0 ? -linear(-x) : linear(x) }
    static func gamma(_ x: Float) -> Float {
        let c = min(max(x, 0), 1)
        return c <= 0.0031308 ? 12.92 * c : 1.055 * powf(c, 1 / 2.4) - 0.055
    }
}

/// Smallest angle between two hues (radians, 0...pi).
func hueGap(_ a: Float, _ b: Float) -> Float {
    var d = abs(a - b).truncatingRemainder(dividingBy: 2 * .pi)
    if d > .pi { d = 2 * .pi - d }
    return d
}
