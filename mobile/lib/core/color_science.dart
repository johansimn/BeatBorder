// Port of Sources/ColorScience.swift: OKLab / OKLCh in wide-gamut Display P3 and linear light,
// plus the colour value type the settings, palettes and themes share (NSColor's role on the Mac).

import 'dart:math' as math;

/// Target display colour gamut for perceptual gamut mapping and saturation.
enum ColorGamut { srgb, displayP3 }

/// Three components (a colour in some space).
class Vec3 {
  const Vec3(this.x, this.y, this.z);

  static const zero = Vec3(0, 0, 0);

  final double x, y, z;

  Vec3 operator +(Vec3 o) => Vec3(x + o.x, y + o.y, z + o.z);
  Vec3 operator -(Vec3 o) => Vec3(x - o.x, y - o.y, z - o.z);
  Vec3 operator *(double s) => Vec3(x * s, y * s, z * s);
  Vec3 operator /(double s) => Vec3(x / s, y / s, z / s);

  List<double> toList() => [x, y, z];

  @override
  bool operator ==(Object other) => other is Vec3 && other.x == x && other.y == y && other.z == z;

  @override
  int get hashCode => Object.hash(x, y, z);

  @override
  String toString() => 'Vec3($x, $y, $z)';
}

double _cbrt(double x) => x < 0 ? -math.pow(-x, 1 / 3).toDouble() : math.pow(x, 1 / 3).toDouble();

/// OKLab / OKLCh (Björn Ottosson's perceptual colour space). Distances, blends and lightness here
/// match how colours look. BeatBorder works in wide-gamut Display P3 and extended linear light so
/// hues stay intact without clipping to sRGB.
class OKLab {
  const OKLab(this.L, this.a, this.b);

  // ignore: non_constant_identifier_names
  final double L;
  final double a, b;

  /// From gamma-encoded sRGB (0...1, or extended).
  factory OKLab.fromSrgb(Vec3 c) => OKLab.fromLinearSrgb(Vec3(linear(c.x), linear(c.y), linear(c.z)));

  /// From linear sRGB (unclamped, supports extended range / Display P3 values).
  factory OKLab.fromLinearSrgb(Vec3 c) {
    final l = _cbrt(0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z);
    final m = _cbrt(0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z);
    final s = _cbrt(0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z);
    return OKLab._fromLms(l, m, s);
  }

  /// From gamma-encoded Display P3 (uses the sRGB transfer function).
  factory OKLab.fromDisplayP3(Vec3 c) => OKLab.fromLinearP3(Vec3(linear(c.x), linear(c.y), linear(c.z)));

  /// From linear Display P3 (unclamped, supports wide-gamut and HDR highlights).
  factory OKLab.fromLinearP3(Vec3 c) {
    final l = _cbrt(math.max(0.4813873939 * c.x + 0.4621125371 * c.y + 0.0565000705 * c.z, 0));
    final m = _cbrt(math.max(0.2288225632 * c.x + 0.6532215125 * c.y + 0.1179559252 * c.z, 0));
    final s = _cbrt(math.max(0.0839493105 * c.x + 0.2241824719 * c.y + 0.6918682323 * c.z, 0));
    return OKLab._fromLms(l, m, s);
  }

  factory OKLab._fromLms(double l, double m, double s) => OKLab(
        0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
        1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
        0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
      );

  /// From any [BBColor] without clipping wide-gamut Display P3 colours to sRGB
  /// (`OKLab(nsColor:)`: through the colour's Display P3 components).
  factory OKLab.fromColor(BBColor color) => OKLab.fromDisplayP3(color.p3);

  /// Linear sRGB, unclamped (may be out of sRGB gamut).
  Vec3 get linearRgb {
    final l = L + 0.3963377774 * a + 0.2158037573 * b;
    final m = L - 0.1055613458 * a - 0.0638541728 * b;
    final s = L - 0.0894841775 * a - 1.2914855480 * b;
    final l3 = l * l * l, m3 = m * m * m, s3 = s * s * s;
    return Vec3(4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
        -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
        -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3);
  }

  /// Linear Display P3, unclamped (may be out of P3 gamut).
  Vec3 get linearP3 {
    final l = L + 0.3963377774 * a + 0.2158037573 * b;
    final m = L - 0.1055613458 * a - 0.0638541728 * b;
    final s = L - 0.0894841775 * a - 1.2914855480 * b;
    final l3 = l * l * l, m3 = m * m * m, s3 = s * s * s;
    return Vec3(3.1275980365 * l3 - 2.2569789321 * m3 + 0.1293808914 * s3,
        -1.0908951434 * l3 + 2.4132402457 * m3 - 0.3223450984 * s3,
        -0.0260167007 * l3 - 0.5080943481 * m3 + 1.5341110270 * s3);
  }

  bool inGamut([ColorGamut gamut = ColorGamut.srgb]) {
    final c = gamut == ColorGamut.displayP3 ? linearP3 : linearRgb;
    return c.x >= -0.0005 && c.y >= -0.0005 && c.z >= -0.0005 && c.x <= 1.0005 && c.y <= 1.0005 && c.z <= 1.0005;
  }

  /// Gamma-encoded sRGB, clamped.
  Vec3 get srgb {
    final c = linearRgb;
    return Vec3(gamma(c.x), gamma(c.y), gamma(c.z));
  }

  /// Gamma-encoded Display P3, clamped.
  Vec3 get displayP3 {
    final c = linearP3;
    return Vec3(gamma(c.x), gamma(c.y), gamma(c.z));
  }

  /// Wide-gamut Display P3 colour for UI swatches and palettes (`OKLab.nsColor`).
  BBColor get color {
    final p3 = gamutMapped(ColorGamut.displayP3).displayP3;
    return BBColor.displayP3(p3.x, p3.y, p3.z);
  }

  double get chroma => math.sqrt(a * a + b * b);

  /// Hue angle in radians.
  double get hue => math.atan2(b, a);

  static OKLab lch(double l, double c, double h) => OKLab(l, c * math.cos(h), c * math.sin(h));

  /// The same lightness and hue with chroma reduced just enough to be displayable in [gamut]
  /// (keeps the hue exact instead of clipping channels, which shifts it).
  OKLab gamutMapped([ColorGamut gamut = ColorGamut.srgb]) {
    if (inGamut(gamut)) return this;
    double lo = 0, hi = chroma;
    final h = hue;
    for (var i = 0; i < 18; i++) {
      final mid = (lo + hi) / 2;
      if (OKLab.lch(L, mid, h).inGamut(gamut)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return OKLab.lch(L, lo, h);
  }

  /// The most chroma this lightness and hue can have in [gamut].
  static double maxChroma(double l, double h, [ColorGamut gamut = ColorGamut.srgb]) {
    double lo = 0, hi = gamut == ColorGamut.displayP3 ? 0.5 : 0.4;
    for (var i = 0; i < 16; i++) {
      final mid = (lo + hi) / 2;
      if (lch(l, mid, h).inGamut(gamut)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  double distance(OKLab o) {
    final dl = L - o.L, da = a - o.a, db = b - o.b;
    return math.sqrt(dl * dl + da * da + db * db);
  }

  /// Perceptual blend; hue travels the short way round and chroma doesn't sag in the middle.
  OKLab mix(OKLab o, double t) {
    final c0 = chroma, c1 = o.chroma;
    if (c0 < 0.02 || c1 < 0.02) {
      return OKLab(L + (o.L - L) * t, a + (o.a - a) * t, b + (o.b - b) * t);
    }
    var dh = o.hue - hue;
    if (dh > math.pi) {
      dh -= 2 * math.pi;
    } else if (dh < -math.pi) {
      dh += 2 * math.pi;
    }
    return OKLab.lch(L + (o.L - L) * t, c0 + (c1 - c0) * t, hue + dh * t);
  }

  static double linear(double x) => x <= 0.04045 ? x / 12.92 : math.pow((x + 0.055) / 1.055, 2.4).toDouble();

  static double signedLinear(double x) => x < 0 ? -linear(-x) : linear(x);

  static double gamma(double x) {
    final c = math.min(math.max(x, 0.0), 1.0);
    return c <= 0.0031308 ? 12.92 * c : 1.055 * math.pow(c, 1 / 2.4) - 0.055;
  }

  @override
  bool operator ==(Object other) => other is OKLab && other.L == L && other.a == a && other.b == b;

  @override
  int get hashCode => Object.hash(L, a, b);

  @override
  String toString() => 'OKLab($L, $a, $b)';
}

/// Smallest angle between two hues (radians, 0...pi).
double hueGap(double a, double b) {
  var d = (a - b).abs().remainder(2 * math.pi);
  if (d > math.pi) d = 2 * math.pi - d;
  return d;
}

/// The colour spaces a [BBColor] can be defined in.
enum ColorSpaceKind { srgb, displayP3 }

/// A colour as the app stores and shows it: sRGB (hex) or Display P3 (wide gamut) components,
/// gamma-encoded. The Mac app uses NSColor for this; conversions here use the standard D65
/// matrices (ColorSync's table-based sRGB curve differs from them by less than 1e-4).
class BBColor {
  const BBColor.srgb(this.r, this.g, this.b) : space = ColorSpaceKind.srgb;
  const BBColor.displayP3(this.r, this.g, this.b) : space = ColorSpaceKind.displayP3;

  /// `NSColor(hex:)`.
  factory BBColor.hex(int hex) =>
      BBColor.srgb(((hex >> 16) & 0xFF) / 255, ((hex >> 8) & 0xFF) / 255, (hex & 0xFF) / 255);

  final ColorSpaceKind space;
  final double r, g, b;

  /// `NSColor(hexString:)`: "#RRGGBB" or "RRGGBB" (surrounding "#" and spaces ignored).
  static BBColor? fromHexString(String hexString) {
    final s = _trim(hexString, '# ');
    if (s.length != 6) return null;
    if (!RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(s)) return null;
    return BBColor.hex(int.parse(s, radix: 16));
  }

  /// `NSColor(encodedString:)`: "p3:r,g,b" for wide-gamut picks, otherwise a hex string.
  static BBColor? fromEncoded(String encoded) {
    if (encoded.startsWith('p3:')) {
      final parts = <double>[];
      for (final p in encoded.substring(3).split(',')) {
        if (p.isEmpty) continue;
        final v = _swiftDouble(p);
        if (v != null) parts.add(v);
      }
      if (parts.length != 3) return null;
      return BBColor.displayP3(parts[0], parts[1], parts[2]);
    }
    return fromHexString(encoded);
  }

  /// Linear-light sRGB of this colour. Converting a Display P3 colour clamps its components to
  /// 0...1 first, like ColorSync does for NSColor's (non-extended) Display P3 space.
  Vec3 get _linearSrgb {
    if (space == ColorSpaceKind.srgb) return Vec3(OKLab.signedLinear(r), OKLab.signedLinear(g), OKLab.signedLinear(b));
    return _p3ToSrgb(Vec3(OKLab.linear(_clamp01(r)), OKLab.linear(_clamp01(g)), OKLab.linear(_clamp01(b))));
  }

  /// Linear-light Display P3 of this colour, unclamped.
  Vec3 get _linearP3 {
    final c = Vec3(OKLab.signedLinear(r), OKLab.signedLinear(g), OKLab.signedLinear(b));
    if (space == ColorSpaceKind.displayP3) return c;
    return _srgbToP3(c);
  }

  static double _encode(double x) {
    final m = x.abs();
    final v = m <= 0.0031308 ? 12.92 * m : 1.055 * math.pow(m, 1 / 2.4) - 0.055;
    return x < 0 ? -v : v;
  }

  /// Extended (unclamped) gamma-encoded sRGB components.
  Vec3 get extendedSrgb {
    if (space == ColorSpaceKind.srgb) return Vec3(r, g, b);
    final c = _linearSrgb;
    return Vec3(_encode(c.x), _encode(c.y), _encode(c.z));
  }

  /// sRGB components, clamped to the sRGB gamut (`NSColor.rgb`).
  Vec3 get rgb {
    final c = extendedSrgb;
    return Vec3(_clamp01(c.x), _clamp01(c.y), _clamp01(c.z));
  }

  /// Display P3 components without sRGB gamut clipping (`NSColor.p3`); a "p3:" pick keeps its
  /// values exactly as stored, even extended ones.
  Vec3 get p3 {
    if (space == ColorSpaceKind.displayP3) return Vec3(r, g, b);
    final c = _linearP3;
    return Vec3(_encode(c.x), _encode(c.y), _encode(c.z));
  }

  /// "#RRGGBB" of the colour clamped to sRGB.
  String get hexString {
    final c = rgb;
    String h(double v) => math.max(0, math.min(255, _swiftRound(v * 255))).toRadixString(16).toUpperCase().padLeft(2, '0');
    return '#${h(c.x)}${h(c.y)}${h(c.z)}';
  }

  /// Preserves Display P3 wide-gamut coordinates when outside sRGB, falling back to `#RRGGBB`.
  String get encodedString {
    final e = extendedSrgb;
    if (e.x < -0.001 || e.x > 1.001 || e.y < -0.001 || e.y > 1.001 || e.z < -0.001 || e.z > 1.001) {
      final p = p3;
      return 'p3:${p.x.toStringAsFixed(5)},${p.y.toStringAsFixed(5)},${p.z.toStringAsFixed(5)}';
    }
    return hexString;
  }

  @override
  bool operator ==(Object other) =>
      other is BBColor && other.space == space && other.r == r && other.g == g && other.b == b;

  @override
  int get hashCode => Object.hash(space, r, g, b);

  @override
  String toString() => space == ColorSpaceKind.srgb ? 'BBColor.srgb($r, $g, $b)' : 'BBColor.displayP3($r, $g, $b)';
}

double _clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);

/// Swift's `rounded()`: to nearest, ties away from zero (Dart's `round()` does the same).
int _swiftRound(double v) => v.round();

Vec3 _srgbToP3(Vec3 c) => Vec3(0.8224621 * c.x + 0.177538 * c.y + 0.0 * c.z,
    0.0331941 * c.x + 0.9668058 * c.y + 0.0 * c.z, 0.0170827 * c.x + 0.0723974 * c.y + 0.9105199 * c.z);

Vec3 _p3ToSrgb(Vec3 c) => Vec3(1.2249401 * c.x - 0.2249404 * c.y + 0.0 * c.z,
    -0.0420569 * c.x + 1.0420571 * c.y + 0.0 * c.z, -0.0196376 * c.x - 0.0786361 * c.y + 1.0982735 * c.z);

String _trim(String s, String chars) {
  var start = 0, end = s.length;
  while (start < end && chars.contains(s[start])) {
    start++;
  }
  while (end > start && chars.contains(s[end - 1])) {
    end--;
  }
  return s.substring(start, end);
}

/// `Double(String)`: a plain decimal or exponent literal (no surrounding spaces).
double? _swiftDouble(String s) {
  if (!RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$').hasMatch(s)) return null;
  return double.tryParse(s);
}
