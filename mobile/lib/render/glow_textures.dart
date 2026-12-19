// The two data textures glow.frag reads: the 256-stop palette ring (16 bits per channel as high
// and low bytes) and the PCG hash of Constellation's star cells (exact 32-bit maths, which Flutter
// shaders can't do). Both are plain RGBA8 with alpha 255, sampled at texel centres with nearest
// filtering, so every byte arrives in the shader unchanged.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/color_science.dart';
import '../core/numerics.dart';

/// The colour space the light's palette is drawn in.
enum GlowColorSpace {
  /// Convert the Display P3 ring to sRGB (perceptual OKLab gamut mapping, the hue is kept), for
  /// ordinary sRGB surfaces.
  srgb,

  /// Use the gamma-encoded Display P3 ring values as they are, like the Mac's shader: right for a
  /// surface presented in Display P3, and what the parity renders compare.
  displayP3,
}

abstract final class GlowTextures {
  static const lutStops = 256;

  /// Star cells -2...253 on each axis (cell size is at least 38 px: screens up to 9,600 px).
  static const hashCells = 256;
  static const hashOffset = 2;

  /// Rounds to the nearest IEEE half float (ties to even), like the Mac's rgba16Float LUT.
  static double roundToHalf(double x) {
    if (x == 0 || !x.isFinite) return x;
    final ax = x.abs();
    if (ax >= 65520) return x.sign * double.infinity;
    // Spacing of halfs around ax: 2^(e - 10), subnormals below 2^-14 are spaced 2^-24.
    var p = 1.0 / 16384; // 2^-14
    if (ax >= p) {
      while (p * 2 <= ax) {
        p *= 2;
      }
    }
    final spacing = p / 1024;
    final r = ax / spacing;
    final fl = r.floorToDouble();
    final diff = r - fl;
    double n;
    if (diff > 0.5) {
      n = fl + 1;
    } else if (diff < 0.5) {
      n = fl;
    } else {
      n = fl % 2 == 0 ? fl : fl + 1;
    }
    return x.sign * n * spacing;
  }

  /// The palette ring as 256x2 RGBA8 pixels: row 0 holds each channel's high byte, row 1 its low
  /// byte (value = (high * 256 + low) / 65535). [lut] is gamma-encoded Display P3 (`LightFrame.lut`).
  static Uint8List lutPixels(List<Vec3> lut, {GlowColorSpace colorSpace = GlowColorSpace.srgb}) {
    final out = Uint8List(lutStops * 2 * 4);
    for (var i = 0; i < lutStops; i++) {
      var c = i < lut.length ? lut[i] : const Vec3(0, 0, 0);
      if (colorSpace == GlowColorSpace.srgb) {
        c = OKLab.fromDisplayP3(c).gamutMapped(ColorGamut.srgb).srgb;
      }
      final channels = [c.x, c.y, c.z];
      for (var k = 0; k < 3; k++) {
        final v = roundToHalf(channels[k]).clamp(0.0, 1.0);
        final q = (v * 65535).round();
        out[i * 4 + k] = q >> 8;
        out[(lutStops + i) * 4 + k] = q & 0xFF;
      }
      out[i * 4 + 3] = 255;
      out[(lutStops + i) * 4 + 3] = 255;
    }
    return out;
  }

  /// The Metal shader's `hash2` (PCG 2D) with exact 32-bit arithmetic, as Float results.
  static (double, double) pcgHash2(int x, int y) {
    const m = 0xFFFFFFFF;
    var vx = (x * 1664525 + 1013904223) & m;
    var vy = (y * 1664525 + 1013904223) & m;
    vx = (vx + vy * 1664525) & m;
    vy = (vy + vx * 1664525) & m;
    vx ^= vx >>> 16;
    vy ^= vy >>> 16;
    vx = (vx + vy * 1664525) & m;
    vy = (vy + vx * 1664525) & m;
    vx ^= vx >>> 16;
    vy ^= vy >>> 16;
    final k = f32(1.0 / 4294967295.0);
    return (f32(f32(vx.toDouble()) * k), f32(f32(vy.toDouble()) * k));
  }

  // The shader compares hash values with these constants; the 16-bit copy must land on the same
  // side of each as the exact Float value.
  static final List<double> _thresholds = [0.30, 0.38, 0.5, 0.65, 0.80].map(f32).toList();

  static int _encode16(double h) {
    var q = (h * 65535).round().clamp(0, 65535);
    const eps = 2e-6; // headroom for the GPU's division
    for (final t in _thresholds) {
      if (h < t) {
        while (q > 0 && !(q / 65535 < t - eps)) {
          q--;
        }
      } else if (h > t) {
        while (q < 65535 && !(q / 65535 > t + eps)) {
          q++;
        }
      }
    }
    return q;
  }

  /// The star-cell hash table as 512x256 RGBA8 pixels: cell (cx, cy) in -2...253 sits at row
  /// cy + 2, texels 2 (cx + 2) (hash.x) and 2 (cx + 2) + 1 (hash.y); R is the high byte, G the low.
  static Uint8List hashPixels() {
    const w = hashCells * 2;
    final out = Uint8List(w * hashCells * 4);
    for (var cy = 0; cy < hashCells; cy++) {
      for (var cx = 0; cx < hashCells; cx++) {
        final (hx, hy) = pcgHash2(cx - hashOffset + 1024, cy - hashOffset + 1024);
        for (final (k, h) in [(0, hx), (1, hy)]) {
          final q = _encode16(h);
          final o = (cy * w + cx * 2 + k) * 4;
          out[o] = q >> 8;
          out[o + 1] = q & 0xFF;
          out[o + 3] = 255;
        }
      }
    }
    return out;
  }

  static Future<ui.Image> _image(Uint8List pixels, int width, int height) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(pixels, width, height, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  static Future<ui.Image> lutImage(List<Vec3> lut, {GlowColorSpace colorSpace = GlowColorSpace.srgb}) =>
      _image(lutPixels(lut, colorSpace: colorSpace), lutStops, 2);

  static Future<ui.Image> hashImage() => _image(hashPixels(), hashCells * 2, hashCells);
}
