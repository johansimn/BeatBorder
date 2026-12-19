// Port of Sources/Palette.swift: turns album art into the light around the screen.
//
// Extracts wide-gamut Display P3 pixels into perceptual OKLab micro-cells so subtle nuances and small
// vibrant accents survive, clusters them with deterministic weighted k-means, then shapes them for
// True Match, Vibrant or True Whites & Blacks. Also the 256-stop ring, the white-cover accent
// palette and the helpers that make presets and custom colours rim-ready.

import 'dart:math' as math;
import 'dart:typed_data';

import 'color_science.dart';
import 'numerics.dart';
import 'settings.dart';

/// The colour space of artwork pixels handed to [Palette.analyse].
enum ArtworkColorSpace { srgb, displayP3 }

/// One colour region of a cover (or one colour of the light) and its share of the rim.
class PaletteRegion {
  const PaletteRegion(this.lab, this.share, {this.isWhite = false});

  final OKLab lab;
  final double share;
  final bool isWhite;

  BBColor get color => lab.color;

  PaletteRegion withShare(double share) => PaletteRegion(lab, share, isWhite: isWhite);

  @override
  bool operator ==(Object other) =>
      other is PaletteRegion && other.lab == lab && other.share == share && other.isWhite == isWhite;

  @override
  int get hashCode => Object.hash(lab, share, isWhite);

  @override
  String toString() => 'PaletteRegion($lab, $share${isWhite ? ', white' : ''})';
}

/// The three album palettes for one cover, so switching Color Style is instant.
class AlbumPalettes {
  const AlbumPalettes(this.trueMatch, this.vibrant, this.trueNeutrals);

  static const empty = AlbumPalettes([], [], []);

  final List<PaletteRegion> trueMatch;
  final List<PaletteRegion> vibrant;
  final List<PaletteRegion> trueNeutrals;

  bool get isEmpty => trueMatch.isEmpty && vibrant.isEmpty && trueNeutrals.isEmpty;

  List<PaletteRegion> forStyle(ColorStyle style) => switch (style) {
        ColorStyle.trueMatch => trueMatch,
        ColorStyle.vibrant => vibrant,
        ColorStyle.trueNeutrals => trueNeutrals,
      };
}

// The analysis, and every decision the shaping takes (merging, picking, sorting, shares), run in
// Swift's 32-bit Float arithmetic step for step: covers whose regions tie or sit near a threshold
// (black-and-white art, greyscale ramps, the hue of a grey's rounding noise) land on the very same
// palette as on the Mac. `_F` holds the Float spellings of the Swift literals.
abstract final class _F {
  static final k105 = f32(1.05), k045 = f32(0.45), k090 = f32(0.90), k005 = f32(0.05), k1e6 = f32(1e-6);
  static final k032 = f32(0.032), k014 = f32(0.14), k022 = f32(0.22), k0004 = f32(0.004), k035 = f32(0.035);
  static final k04 = f32(0.04), k020 = f32(0.20), k080 = f32(0.80), k045w = f32(0.045), k092 = f32(0.92);
  static final k003 = f32(0.03), k008 = f32(0.08), k0025 = f32(0.025), k1e4 = f32(1e-4), k065 = f32(0.65);
  static final k05 = f32(0.05), k001 = f32(0.01), k0042 = f32(0.042), k032r = f32(0.32), k002 = f32(0.02);
  static final k045l = f32(0.45);

  // OKLab(linearP3:) constants.
  static final m00 = f32(0.4813873939), m01 = f32(0.4621125371), m02 = f32(0.0565000705);
  static final m10 = f32(0.2288225632), m11 = f32(0.6532215125), m12 = f32(0.1179559252);
  static final m20 = f32(0.0839493105), m21 = f32(0.2241824719), m22 = f32(0.6918682323);
  static final l0 = f32(0.2104542553), l1 = f32(0.7936177850), l2 = f32(0.0040720468);
  static final a0 = f32(1.9779984951), a1 = f32(2.4285922050), a2 = f32(0.4505937099);
  static final b0 = f32(0.0259040371), b1 = f32(0.7827717662), b2 = f32(0.8086757660);

  /// `OKLab(linearP3:)` in Float.
  static OKLab lab(double r, double g, double b) {
    final l = cbrtF32(math.max(f32(f32(f32(m00 * r) + f32(m01 * g)) + f32(m02 * b)), 0));
    final m = cbrtF32(math.max(f32(f32(f32(m10 * r) + f32(m11 * g)) + f32(m12 * b)), 0));
    final s = cbrtF32(math.max(f32(f32(f32(m20 * r) + f32(m21 * g)) + f32(m22 * b)), 0));
    return OKLab(
      f32(f32(f32(l0 * l) + f32(l1 * m)) - f32(l2 * s)),
      f32(f32(f32(a0 * l) - f32(a1 * m)) + f32(a2 * s)),
      f32(f32(f32(b0 * l) + f32(b1 * m)) - f32(b2 * s)),
    );
  }

  static double chroma(OKLab c) => f32(math.sqrt(f32(f32(c.a * c.a) + f32(c.b * c.b))));

  /// `atan2f` (Apple's can differ from the correctly rounded value by one ulp; ties that close
  /// don't decide anything here).
  static double hue(OKLab c) => f32(math.atan2(c.b, c.a));

  /// `simd_distance`.
  static double distance(OKLab x, OKLab y) {
    final dl = f32(x.L - y.L), da = f32(x.a - y.a), db = f32(x.b - y.b);
    return f32(math.sqrt(f32(f32(f32(dl * dl) + f32(da * da)) + f32(db * db))));
  }

  /// `OKLab.mix`.
  static OKLab mix(OKLab x, OKLab o, double t) {
    final c0 = chroma(x), c1 = chroma(o);
    if (c0 < k002 || c1 < k002) {
      return OKLab(f32(x.L + f32(f32(o.L - x.L) * t)), f32(x.a + f32(f32(o.a - x.a) * t)),
          f32(x.b + f32(f32(o.b - x.b) * t)));
    }
    final h0 = hue(x);
    var dh = f32(hue(o) - h0);
    if (dh > floatPi) {
      dh = f32(dh - floatTwoPi);
    } else if (dh < -floatPi) {
      dh = f32(dh + floatTwoPi);
    }
    final c = f32(c0 + f32(f32(c1 - c0) * t));
    final h = f32(h0 + f32(dh * t));
    return OKLab(f32(x.L + f32(f32(o.L - x.L) * t)), f32(c * f32(math.cos(h))), f32(c * f32(math.sin(h))));
  }

  /// `hueGap`.
  static double hueGap(double a, double b) {
    var d = f32(a - b).abs().remainder(floatTwoPi);
    if (d > floatPi) d = f32(floatTwoPi - d);
    return d;
  }

  /// `angle(from:to:)`.
  static double angle(double a, double b) {
    var d = f32(b - a);
    while (d < 0) {
      d = f32(d + floatTwoPi);
    }
    return d;
  }

  static double sum(Iterable<PaletteRegion> regions) {
    var t = 0.0;
    for (final r in regions) {
      t = f32(t + r.share);
    }
    return t;
  }
}

abstract final class Palette {
  /// Analysis plus the colour style's shaping (`Palette.extract`).
  static List<PaletteRegion> extract(Uint8List rgba, int width, int height,
          {ColorStyle style = ColorStyle.vibrant, ArtworkColorSpace space = ArtworkColorSpace.srgb}) =>
      lights(analyse(rgba, width, height, space: space), style: style);

  /// Analyses the artwork once and produces all three palettes (`Palette.extractBoth`).
  static AlbumPalettes extractAll(Uint8List rgba, int width, int height,
      {ArtworkColorSpace space = ArtworkColorSpace.srgb}) {
    final analysed = analyse(rgba, width, height, space: space);
    return AlbumPalettes(lights(analysed, style: ColorStyle.trueMatch), lights(analysed, style: ColorStyle.vibrant),
        lights(analysed, style: ColorStyle.trueNeutrals));
  }

  /// The cover's colour regions (deterministic weighted k-means in Display P3 OKLab), largest
  /// first. [rgba] is 8-bit RGBA with straight (unpremultiplied) alpha, rows top to bottom. Covers
  /// up to 640 px are sampled pixel for pixel, bit-identical to the Mac; larger ones are first
  /// scaled to 512 px on the long side (area average in linear light; CoreGraphics' high-quality
  /// resampler differs slightly).
  static List<PaletteRegion> analyse(Uint8List rgba, int srcW, int srcH,
      {ArtworkColorSpace space = ArtworkColorSpace.srgb}) {
    if (srcW <= 0 || srcH <= 0 || rgba.length < srcW * srcH * 4) return const [];
    final lin = _linearP3Pixels(rgba, srcW, srcH, space);
    final maxSrc = math.max(srcW, srcH);
    if (maxSrc <= 640) return _cluster(lin, srcW * srcH);
    final scale = 512.0 / maxSrc;
    final width = math.max(1, (srcW * scale).round());
    final height = math.max(1, (srcH * scale).round());
    return _cluster(_downsample(lin, srcW, srcH, width, height), width * height);
  }

  /// Premultiplied linear Display P3 floats, exactly as CoreGraphics draws 8-bit artwork into the
  /// Mac's `extendedLinearDisplayP3` float context: each channel is linearised through a 12-bit
  /// table (round(linear * 4096)), sRGB is converted to Display P3 with the matrix in 2.14 fixed
  /// point and rounded to 1/4096, alpha becomes round(a * 4096 / 255) / 4096 and multiplies the
  /// colour. (Measured against CGContext.draw: bit-identical on 17,408 test pixels.)
  static Float32List _linearP3Pixels(Uint8List rgba, int w, int h, ArtworkColorSpace space) {
    final table = Int32List(256);
    for (var i = 0; i < 256; i++) {
      table[i] = (OKLab.linear(i / 255) * 4096).round();
    }
    final out = Float32List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      final o = i * 4;
      final r = table[rgba[o]], g = table[rgba[o + 1]], b = table[rgba[o + 2]];
      int pr, pg, pb;
      if (space == ArtworkColorSpace.srgb) {
        pr = (13475 * r + 2909 * g + 8192) >> 14;
        pg = (544 * r + 15840 * g + 8192) >> 14;
        pb = (280 * r + 1186 * g + 14918 * b + 8192) >> 14;
      } else {
        pr = r;
        pg = g;
        pb = b;
      }
      final a = (rgba[o + 3] * 4096 / 255 + 0.5).floor();
      // Products of two 13-bit integers: exact in a float.
      out[o] = pr * a / 16777216;
      out[o + 1] = pg * a / 16777216;
      out[o + 2] = pb * a / 16777216;
      out[o + 3] = a / 4096;
    }
    return out;
  }

  /// Area-average resample of premultiplied pixels.
  static Float32List _downsample(Float32List src, int sw, int sh, int dw, int dh) {
    final out = Float32List(dw * dh * 4);
    final fx = sw / dw, fy = sh / dh;
    for (var y = 0; y < dh; y++) {
      final y0 = y * fy, y1 = (y + 1) * fy;
      for (var x = 0; x < dw; x++) {
        final x0 = x * fx, x1 = (x + 1) * fx;
        double r = 0, g = 0, b = 0, a = 0, wsum = 0;
        for (var sy = y0.floor(); sy < y1.ceil() && sy < sh; sy++) {
          final wy = math.min(y1, sy + 1.0) - math.max(y0, sy.toDouble());
          if (wy <= 0) continue;
          for (var sx = x0.floor(); sx < x1.ceil() && sx < sw; sx++) {
            final wx = math.min(x1, sx + 1.0) - math.max(x0, sx.toDouble());
            if (wx <= 0) continue;
            final w = wx * wy, o = (sy * sw + sx) * 4;
            r += src[o] * w;
            g += src[o + 1] * w;
            b += src[o + 2] * w;
            a += src[o + 3] * w;
            wsum += w;
          }
        }
        final o = (y * dw + x) * 4;
        if (wsum > 0) {
          out[o] = r / wsum;
          out[o + 1] = g / wsum;
          out[o + 2] = b / wsum;
          out[o + 3] = a / wsum;
        }
      }
    }
    return out;
  }

  static List<PaletteRegion> _cluster(Float32List px, int count) {
    // Accumulate every pixel into a 32×32×32 perceptual OKLab micro-cell table preserving exact
    // weighted sums per cell (~0.03 OKLab step, zero quantization bias inside each cell).
    const bins = 32;
    final grid = Float64List(bins * bins * bins * 4);
    final occupied = <int>[];
    double lastR = double.nan, lastG = double.nan, lastB = double.nan, lastA = double.nan;
    var lastLab = const OKLab(0, 0, 0);
    for (var idx = 0; idx < count; idx++) {
      final off = idx * 4;
      final a = px[off + 3];
      if (!(a > _F.k005)) continue;
      final pr = px[off], pg = px[off + 1], pb = px[off + 2];
      final OKLab lab;
      if (pr == lastR && pg == lastG && pb == lastB && a == lastA) {
        lab = lastLab;
      } else {
        final invA = f32(1 / a);
        lab = _F.lab(f32(pr * invA), f32(pg * invA), f32(pb * invA));
        lastR = pr;
        lastG = pg;
        lastB = pb;
        lastA = a;
        lastLab = lab;
      }
      if (!lab.L.isFinite || !lab.a.isFinite || !lab.b.isFinite) continue;
      final qL = _bin(f32(lab.L / _F.k105) * bins, bins);
      final qA = _bin(f32(f32(lab.a + _F.k045) / _F.k090) * bins, bins);
      final qB = _bin(f32(f32(lab.b + _F.k045) / _F.k090) * bins, bins);
      final key = (qL << 10) | (qA << 5) | qB;
      final k4 = key * 4;
      if (grid[k4 + 3] == 0) occupied.add(key);
      grid[k4] = f32(grid[k4] + f32(lab.L * a));
      grid[k4 + 1] = f32(grid[k4 + 1] + f32(lab.a * a));
      grid[k4 + 2] = f32(grid[k4 + 2] + f32(lab.b * a));
      grid[k4 + 3] = f32(grid[k4 + 3] + a);
    }

    if (occupied.isEmpty) return const [];
    final n = occupied.length;
    final pL = Float64List(n), pA = Float64List(n), pB = Float64List(n), pW = Float64List(n);
    double total = 0, mL = 0, mA = 0, mB = 0;
    for (var i = 0; i < n; i++) {
      final k4 = occupied[i] * 4;
      final w = grid[k4 + 3];
      pL[i] = f32(grid[k4] / w);
      pA[i] = f32(grid[k4 + 1] / w);
      pB[i] = f32(grid[k4 + 2] / w);
      pW[i] = w;
      mL = f32(mL + grid[k4]);
      mA = f32(mA + grid[k4 + 1]);
      mB = f32(mB + grid[k4 + 2]);
      total = f32(total + w);
    }
    if (!(total > 16)) return const [];
    mL = f32(mL / total);
    mA = f32(mA / total);
    mB = f32(mB / total);

    double dist(int i, double l, double a, double b) {
      final dl = f32(pL[i] - l), da = f32(pA[i] - a), db = f32(pB[i] - b);
      return f32(math.sqrt(f32(f32(f32(dl * dl) + f32(da * da)) + f32(db * db))));
    }

    // Deterministic k-means++ seeding (k = 24) preserves small vibrant highlights & subtle shades.
    final k = math.min(24, n);
    final cL = <double>[mL], cA = <double>[mA], cB = <double>[mB];
    final nearest = Float64List(n);
    for (var i = 0; i < n; i++) {
      nearest[i] = dist(i, mL, mA, mB);
    }
    while (cL.length < k) {
      var best = 0;
      double bestScore = -1;
      for (var i = 0; i < n; i++) {
        final s = f32(f32(nearest[i] * nearest[i]) * pW[i]);
        if (s > bestScore) {
          bestScore = s;
          best = i;
        }
      }
      if (!(bestScore > _F.k1e6)) break;
      final l = pL[best], a = pA[best], b = pB[best];
      cL.add(l);
      cA.add(a);
      cB.add(b);
      for (var i = 0; i < n; i++) {
        nearest[i] = math.min(nearest[i], dist(i, l, a, b));
      }
    }

    final m = cL.length;
    final assign = Int32List(n);
    for (var iter = 0; iter < 14; iter++) {
      final sL = Float64List(m), sA = Float64List(m), sB = Float64List(m), ws = Float64List(m);
      for (var i = 0; i < n; i++) {
        var bi = 0;
        var bd = double.infinity;
        for (var j = 0; j < m; j++) {
          final d = dist(i, cL[j], cA[j], cB[j]);
          if (d < bd) {
            bd = d;
            bi = j;
          }
        }
        assign[i] = bi;
        final w = pW[i];
        sL[bi] = f32(sL[bi] + f32(pL[i] * w));
        sA[bi] = f32(sA[bi] + f32(pA[i] * w));
        sB[bi] = f32(sB[bi] + f32(pB[i] * w));
        ws[bi] = f32(ws[bi] + w);
      }
      for (var j = 0; j < m; j++) {
        if (ws[j] > 0) {
          cL[j] = f32(sL[j] / ws[j]);
          cA[j] = f32(sA[j] / ws[j]);
          cB[j] = f32(sB[j] / ws[j]);
        }
      }
    }

    final shares = Float64List(m);
    for (var i = 0; i < n; i++) {
      shares[assign[i]] = f32(shares[assign[i]] + pW[i]);
    }
    final out = <PaletteRegion>[
      for (var j = 0; j < m; j++)
        if (shares[j] > 0) PaletteRegion(OKLab(cL[j], cA[j], cB[j]), f32(shares[j] / total)),
    ];
    stableSort(out, (x, y) => x.share > y.share);
    return out;
  }

  static int _bin(double v, int bins) {
    if (v.isNaN) return 0;
    final i = v >= 2147483647 ? 2147483647 : (v <= -2147483648 ? -2147483648 : v.truncate());
    return math.min(math.max(i, 0), bins - 1);
  }

  // MARK: Choosing and shaping light colours

  static List<PaletteRegion> lights(List<PaletteRegion> regions, {ColorStyle style = ColorStyle.vibrant}) {
    final families = <PaletteRegion>[];
    for (final region in stableSorted(regions, (a, b) => a.share > b.share)) {
      if (!(region.share > 0)) continue;
      final rc = _F.chroma(region.lab);
      final i = families.indexWhere((family) {
        final fc = _F.chroma(family.lab);
        if (fc < _F.k032 || rc < _F.k032) {
          return fc < _F.k032 && rc < _F.k032 && f32(family.lab.L - region.lab.L).abs() < _F.k014;
        }
        // Merge only very close hues (~12 deg) so nuanced warm/cool shades remain distinct.
        return _F.hueGap(_F.hue(family.lab), _F.hue(region.lab)) < _F.k022 &&
            f32(family.lab.L - region.lab.L).abs() < _F.k022;
      });
      if (i >= 0) {
        final share = f32(families[i].share + region.share);
        families[i] = PaletteRegion(_F.mix(families[i].lab, region.lab, f32(region.share / share)), share,
            isWhite: families[i].isWhite);
      } else {
        families.add(region);
      }
    }
    stableSort(families, (a, b) => a.share > b.share);
    if (families.isEmpty) return const [];
    final main = families.first;

    final picked = <PaletteRegion>[main];
    for (final family in families.skip(1)) {
      if (picked.length < 12 && family.share >= _F.k0004) {
        picked.add(family);
      } else {
        var best = 0;
        var bestD = _F.distance(picked[0].lab, family.lab);
        for (var j = 1; j < picked.length; j++) {
          final d = _F.distance(picked[j].lab, family.lab);
          if (d < bestD) {
            best = j;
            bestD = d;
          }
        }
        picked[best] = picked[best].withShare(f32(picked[best].share + family.share));
      }
    }

    final chromatic = picked.where((r) => _F.chroma(r.lab) >= _F.k035).toList();
    final chromaticShare = _F.sum(chromatic);
    final dominantChromatic = maxBy(chromatic, (a, b) => a.share < b.share);

    switch (style) {
      case ColorStyle.vibrant:
        return _shapeVibrant(picked, chromatic, chromaticShare);
      case ColorStyle.trueNeutrals:
        return _shapeTrueNeutrals(picked, chromaticShare, dominantChromatic);
      case ColorStyle.trueMatch:
        return _shapeTrueMatch(picked, chromaticShare, dominantChromatic);
    }
  }

  /// Prevents large black/white borders from washing out the rim when the cover has colour.
  static List<PaletteRegion> _rebalanceNeutrals(List<PaletteRegion> picked, double chromaticShare) {
    final working = List<PaletteRegion>.of(picked);
    if (chromaticShare >= _F.k04) {
      final neutralShare = f32(1 - chromaticShare);
      if (neutralShare > 0.25) {
        final neutralScale = f32(_F.k020 / neutralShare);
        final colorScale = f32(_F.k080 / chromaticShare);
        for (var i = 0; i < working.length; i++) {
          final r = working[i];
          working[i] = r.withShare(f32(r.share * (_F.chroma(r.lab) < _F.k035 ? neutralScale : colorScale)));
        }
      }
    }
    return working;
  }

  static List<PaletteRegion> _shapeTrueMatch(
      List<PaletteRegion> picked, double chromaticShare, PaletteRegion? dominantChromatic) {
    var working = _rebalanceNeutrals(picked, chromaticShare);
    final total = math.max(_F.sum(working), _F.k1e6);
    working = _sortAroundHueWheel(working);
    return [
      for (final region in working)
        PaletteRegion(_shapeFaithful(region.lab, dominantChromatic, chromaticShare), f32(region.share / total),
            isWhite: region.lab.L >= _F.k080 && _F.chroma(region.lab) < _F.k045w),
    ];
  }

  /// True Match's faithful shaping for one region: neutral borders are tinted toward the cover's
  /// dominant hue and chromatic regions keep their hue without pastel washout.
  static OKLab _shapeFaithful(OKLab c, PaletteRegion? dominantChromatic, double chromaticShare) {
    final chroma = _F.chroma(c);
    if (chroma < _F.k035) {
      // Keep neutral borders tinted in the cover's dominant hue so effects avoid chalky white haze.
      if (dominantChromatic != null && chromaticShare >= _F.k04) {
        final h = _F.hue(dominantChromatic.lab);
        if (c.L < f32(0.35)) {
          final l = math.max(0.22, math.min(0.34, 0.18 + c.L * 0.42));
          final cc = math.min(OKLab.maxChroma(l, h, ColorGamut.displayP3), math.max(chroma, 0.045));
          return OKLab.lch(l, cc, h).gamutMapped(ColorGamut.displayP3);
        } else {
          final l = math.min(0.52, math.max(0.32, c.L * 0.56));
          final cc = math.min(OKLab.maxChroma(l, h, ColorGamut.displayP3), math.max(chroma, 0.055));
          return OKLab.lch(l, cc, h).gamutMapped(ColorGamut.displayP3);
        }
      } else {
        // Truly monochrome artwork: clean cool slate instead of stark white glare.
        final l = math.max(0.26, math.min(0.56, 0.22 + c.L * 0.38));
        return OKLab.lch(l, math.max(chroma, 0.035), 4.25).gamutMapped(ColorGamut.displayP3);
      }
    }
    // Faithful album colour in Display P3: preserve hue and richness without washing out to white.
    final h = _F.hue(c);
    var l = c.L;
    if (l < f32(0.30)) l = 0.24 + (l / 0.30) * 0.10;
    if (l > f32(0.78)) l = 0.78 - (l - 0.78) * 0.40;
    final room = OKLab.maxChroma(l, h, ColorGamut.displayP3);
    final cc = math.min(room, math.max(chroma * 1.12, chroma));
    return OKLab.lch(l, cc, h).gamutMapped(ColorGamut.displayP3);
  }

  /// True Whites & Blacks: faithful album colours, with near-white and near-black regions snapped
  /// to exact pure white / pure black instead of being tinted or lifted.
  static List<PaletteRegion> _shapeTrueNeutrals(
      List<PaletteRegion> picked, double chromaticShare, PaletteRegion? dominantChromatic) {
    var working = _rebalanceNeutrals(picked, chromaticShare);
    final total = math.max(_F.sum(working), _F.k1e6);
    working = _sortAroundHueWheel(working);
    return [
      for (final region in working)
        _trueNeutral(region, f32(region.share / total), dominantChromatic, chromaticShare),
    ];
  }

  static PaletteRegion _trueNeutral(
      PaletteRegion region, double share, PaletteRegion? dominantChromatic, double chromaticShare) {
    final c = region.lab;
    final chroma = _F.chroma(c);
    final isWhite = c.L >= _F.k080 && chroma < _F.k045w;
    if (c.L >= _F.k092 && chroma <= _F.k003) return PaletteRegion(const OKLab(1, 0, 0), share, isWhite: true);
    if (c.L <= _F.k008 && chroma <= _F.k003) return PaletteRegion(const OKLab(0, 0, 0), share);
    return PaletteRegion(_shapeFaithful(c, dominantChromatic, chromaticShare), share, isWhite: isWhite);
  }

  static List<PaletteRegion> _shapeVibrant(
      List<PaletteRegion> picked, List<PaletteRegion> chromatic, double chromaticShare) {
    List<PaletteRegion> working;
    if (chromaticShare >= _F.k0025 && chromatic.isNotEmpty) {
      // Drop neutral black/grey/white regions so the border bursts with the cover's real hues.
      working = chromatic;
    } else {
      // Purely monochrome cover in Vibrant mode: sleek luminous moonlight-indigo tones.
      working = [
        for (final r in picked)
          () {
            final l = math.max(0.42, math.min(0.68, 0.34 + r.lab.L * 0.38));
            final hue = r.lab.L < _F.k045l ? 4.55 : 3.95; // deep violet-indigo / ice cyan-blue
            final cc = math.min(OKLab.maxChroma(l, hue, ColorGamut.displayP3), 0.14);
            return PaletteRegion(OKLab.lch(l, cc, hue).gamutMapped(ColorGamut.displayP3), r.share);
          }(),
      ];
    }

    // Sub-linear share compression gives vibrant accent details generous presence on the rim.
    working = [
      for (final r in working) PaletteRegion(r.lab, f32(math.pow(math.max(r.share, _F.k1e4), _F.k065).toDouble())),
    ];
    final rawTotal = math.max(_F.sum(working), _F.k1e6);
    working = [for (final r in working) PaletteRegion(r.lab, f32(r.share / rawTotal))];
    working = _sortAroundHueWheel(working);

    var shaped = <PaletteRegion>[
      for (final region in working)
        () {
          final c = region.lab;
          if (chromaticShare < _F.k0025) return region;
          final h = _F.hue(c);
          final chroma = _F.chroma(c);
          final cusp = cuspLightness(h, ColorGamut.displayP3);
          final l = math.min(math.max(cusp + (c.L - cusp) * 0.22, 0.38), 0.78);
          final room = OKLab.maxChroma(l, h, ColorGamut.displayP3);
          final vivid = _smoothstep(0.025, 0.12, chroma);
          final cc = math.min(room, math.max(chroma * 1.9, room * (0.72 + 0.26 * vivid)));
          return PaletteRegion(OKLab.lch(l, cc, h).gamutMapped(ColorGamut.displayP3), region.share);
        }(),
    ];

    // Single-hue cover: add a vivid harmonic companion so the border stays dynamic & colourful.
    if (shaped.length == 1) {
      final only = shaped.first;
      final h2 = f32(_F.hue(only.lab) + f32(0.32));
      final cusp2 = cuspLightness(h2, ColorGamut.displayP3);
      final l2 = math.min(math.max(cusp2, 0.42), 0.78);
      final c2 = OKLab.maxChroma(l2, h2, ColorGamut.displayP3) * 0.92;
      shaped = [
        PaletteRegion(only.lab, f32(0.68)),
        PaletteRegion(OKLab.lch(l2, c2, h2).gamutMapped(ColorGamut.displayP3), f32(0.32)),
      ];
    }
    return shaped;
  }

  static List<PaletteRegion> _sortAroundHueWheel(List<PaletteRegion> regions) {
    final main = maxBy(regions, (a, b) => a.share < b.share);
    if (main == null) return regions;
    final h = _F.hue(main.lab);
    final rest = stableSorted(regions.where((r) => r != main),
        (a, b) => _F.angle(h, _F.hue(a.lab)) < _F.angle(h, _F.hue(b.lab)));
    return [main, ...rest];
  }

  /// White-cover accents: when white holds half the cover or more, light the rim with the cover's
  /// colourful accents instead (only used with True Match, see `displayPalette`).
  static List<PaletteRegion> accentPalette(List<PaletteRegion> regions, {required bool enabled}) {
    if (!enabled || _F.sum(regions.where((r) => r.isWhite)) < 0.5) return regions;
    final accents = regions.where((r) => !r.isWhite && _F.chroma(r.lab) >= _F.k05).toList();
    final total = _F.sum(accents);
    if (total < _F.k001) return regions;
    return [for (final r in accents) PaletteRegion(r.lab, f32(r.share / total))];
  }

  /// Render each region over its share of the rim. Each boundary gets a short, symmetric
  /// transition sized to the smaller neighbour, leaving the centre of each accent visible.
  /// Positions are computed in Float like the Mac, so every stop falls in the same segment.
  static List<OKLab> ring(List<PaletteRegion> regions, int count) {
    if (regions.isEmpty) return const [];
    final first = regions.first;
    if (regions.length == 1) return List.filled(count, first.lab.gamutMapped(ColorGamut.displayP3));
    var start = 0.0;
    final segStart = <double>[], segEnd = <double>[];
    for (final region in regions) {
      segStart.add(start);
      segEnd.add(f32(start + region.share));
      start = f32(start + region.share);
    }
    final n = regions.length;
    final half = f32(first.share * 0.5);
    return List.generate(count, (sample) {
      // Start in the centre of the main colour, so texture wrapping falls on a steady band.
      final x = f32(f32(f32(sample / count) + half).remainder(1));
      var i = segEnd.indexWhere((end) => x < end);
      if (i < 0) i = n - 1;
      final next = (i + 1) % n;
      final previous = (i + n - 1) % n;
      final region = regions[i];
      final inset = math.min(_F.k0042, f32(math.min(region.share, regions[previous].share) * _F.k032r));
      final outset = math.min(_F.k0042, f32(math.min(region.share, regions[next].share) * _F.k032r));
      final fromStart = f32(x - segStart[i]);
      final toEnd = f32(segEnd[i] - x);
      if (fromStart < inset && inset > 0) {
        return regions[previous].lab.mix(region.lab, _smoothstep(-inset, inset, fromStart)).gamutMapped(ColorGamut.displayP3);
      }
      if (toEnd < outset && outset > 0) {
        return region.lab.mix(regions[next].lab, _smoothstep(-outset, outset, -toEnd)).gamutMapped(ColorGamut.displayP3);
      }
      return region.lab.gamutMapped(ColorGamut.displayP3);
    });
  }

  /// The colour as light in wide-gamut Display P3: same hue, at the lightness where the screen
  /// shows that hue most vividly without lifting dark colours into pastel white.
  static OKLab light(OKLab c, [ColorGamut gamut = ColorGamut.displayP3]) {
    final h = c.hue;
    final cusp = cuspLightness(h, gamut);
    final l = math.min(math.max(cusp + (c.L - cusp) * 0.22, 0.38), 0.88);
    final room = OKLab.maxChroma(l, h, gamut);
    final vivid = _smoothstep(0.03, 0.14, c.chroma);
    final cc = math.min(room, math.max(c.chroma * 1.85, room * (0.55 + 0.42 * vivid)));
    return OKLab.lch(l, cc, h).gamutMapped(gamut);
  }

  static final double _cuspStep = f32(0.02);
  static final double _cuspStart = f32(0.32);
  static final double _cuspEnd = f32(0.97);

  /// The lightness at which hue [h] reaches its largest displayable chroma in [gamut]. Steps in
  /// Swift Float like the Mac, so the lightness it returns is the very same value.
  static double cuspLightness(double h, [ColorGamut gamut = ColorGamut.displayP3]) {
    double best = 0.7, bestC = 0;
    var l = _cuspStart;
    while (l <= _cuspEnd) {
      final c = OKLab.maxChroma(l, h, gamut);
      if (c > bestC) {
        bestC = c;
        best = l;
      }
      l = f32(l + _cuspStep);
    }
    return f32(best);
  }

  /// Exact pure white / pure black from a user pick or preset, kept unchanged in every style.
  static OKLab? _pureNeutral(OKLab lab) {
    if (lab.L >= 0.97 && lab.chroma <= 0.012) return const OKLab(1, 0, 0);
    if (lab.L <= 0.03 && lab.chroma <= 0.012) return const OKLab(0, 0, 0);
    return null;
  }

  /// Any palette (preset, custom gradient) made rim-ready without reordering it: a perceptual
  /// in-between colour wherever two neighbours would meet in a grey RGB blend, with optional
  /// Vibrant P3 boost. Pure white and pure black are never tinted or lifted.
  static List<BBColor> blendable(List<BBColor> colours, {ColorStyle style = ColorStyle.trueMatch}) {
    final labs = [
      for (final c in colours)
        () {
          final lab = OKLab.fromColor(c);
          final neutral = _pureNeutral(lab);
          if (neutral != null) return neutral;
          if (style != ColorStyle.vibrant) return lab.gamutMapped(ColorGamut.displayP3);
          if (lab.chroma < 0.035) {
            // Give neutral presets (e.g. Moonlight) a sleek cool-indigo glow instead of white haze.
            final l = math.max(0.48, math.min(0.68, lab.L * 0.68));
            return OKLab.lch(l, 0.14, 4.18).gamutMapped(ColorGamut.displayP3);
          }
          final h = lab.hue;
          final cusp = cuspLightness(h, ColorGamut.displayP3);
          final l = math.min(math.max(cusp + (lab.L - cusp) * 0.32, 0.38), 0.78);
          final room = OKLab.maxChroma(l, h, ColorGamut.displayP3);
          return OKLab.lch(l, math.min(room, math.max(lab.chroma * 1.4, room * 0.90)), h).gamutMapped(ColorGamut.displayP3);
        }(),
    ];
    if (labs.length <= 1) return [for (final l in labs) l.color];
    final out = <OKLab>[];
    for (var i = 0; i < labs.length; i++) {
      final c = labs[i];
      out.add(c);
      final next = labs[(i + 1) % labs.length];
      final muddy = hueGap(c.hue, next.hue) > 1.6 && c.chroma > 0.05 && next.chroma > 0.05;
      if (muddy && out.length + (labs.length - i - 1) + 1 <= 12) {
        out.add(c.mix(next, 0.5).gamutMapped(ColorGamut.displayP3));
      }
    }
    return [for (final l in out) l.color];
  }

  /// A colour someone picked, lifted just enough to read as light without washing deep colours
  /// into pastel. Pure white and pure black stay exactly as chosen in every style.
  static BBColor glowing(BBColor colour, {ColorStyle style = ColorStyle.trueMatch}) {
    final c = OKLab.fromColor(colour);
    final neutral = _pureNeutral(c);
    if (neutral != null) return neutral.color;
    final minL = style == ColorStyle.vibrant ? 0.36 : 0.26;
    if (c.L >= minL && style == ColorStyle.trueMatch) return c.gamutMapped(ColorGamut.displayP3).color;
    final l = math.max(c.L, minL);
    if (style == ColorStyle.vibrant && c.chroma >= 0.03) {
      final room = OKLab.maxChroma(l, c.hue, ColorGamut.displayP3);
      final cc = math.min(room, math.max(c.chroma * 1.3, room * 0.75));
      return OKLab.lch(l, cc, c.hue).gamutMapped(ColorGamut.displayP3).color;
    }
    return OKLab.lch(l, c.chroma, c.hue).gamutMapped(ColorGamut.displayP3).color;
  }

  static double _smoothstep(double e0, double e1, double x) {
    final t = math.min(math.max((x - e0) / (e1 - e0), 0.0), 1.0);
    return t * t * (3 - 2 * t);
  }
}
