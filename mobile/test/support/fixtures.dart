// Fixture loading and comparison helpers for the cross-implementation tests (fixtures come from
// tools/swiftdump, which runs the Mac app's own Swift sources).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// Parsed JSON of test/fixtures/[name].
dynamic loadFixture(String name) => jsonDecode(File('test/fixtures/$name').readAsStringSync());

double num2d(Object? v) => v == null ? double.nan : (v as num).toDouble();

List<double> nums(Object? v) => [for (final x in v as List) num2d(x)];

/// Expects |actual - expected| <= tol (NaN only matches NaN).
void expectClose(double actual, double expected, double tol, String what) {
  if (expected.isNaN || actual.isNaN) {
    expect(actual.isNaN, expected.isNaN, reason: '$what: $actual vs $expected');
    return;
  }
  if ((actual - expected).abs() > tol) {
    fail('$what: got $actual, Swift $expected (diff ${(actual - expected).abs()}, tolerance $tol)');
  }
}

void expectAllClose(List<double> actual, List<double> expected, double tol, String what) {
  expect(actual.length, expected.length, reason: '$what: length');
  for (var i = 0; i < actual.length; i++) {
    expectClose(actual[i], expected[i], tol, '$what[$i]');
  }
}

/// A decoded 8-bit RGBA image.
class Rgba {
  Rgba(this.width, this.height, this.pixels);

  final int width, height;
  final Uint8List pixels;
}

/// Minimal PNG decoder for the fixture covers: 8-bit RGB or RGBA, non-interlaced (what ImageIO
/// writes). Ancillary chunks (colour profiles) are ignored, so the bytes are exactly the ones
/// Swift analysed.
Rgba decodePng(Uint8List data) {
  final bd = ByteData.sublistView(data);
  var off = 8;
  int width = 0, height = 0, colorType = 0;
  final idat = BytesBuilder();
  while (off < data.length) {
    final len = bd.getUint32(off);
    final type = String.fromCharCodes(data.sublist(off + 4, off + 8));
    final body = data.sublist(off + 8, off + 8 + len);
    if (type == 'IHDR') {
      final h = ByteData.sublistView(body);
      width = h.getUint32(0);
      height = h.getUint32(4);
      final depth = body[8];
      colorType = body[9];
      if (depth != 8 || (colorType != 2 && colorType != 6) || body[12] != 0) {
        throw UnsupportedError('PNG depth $depth type $colorType interlace ${body[12]}');
      }
    } else if (type == 'IDAT') {
      idat.add(body);
    } else if (type == 'IEND') {
      break;
    }
    off += 12 + len;
  }
  final raw = Uint8List.fromList(zlib.decode(idat.toBytes()));
  final bpp = colorType == 6 ? 4 : 3;
  final stride = width * bpp;
  final out = Uint8List(width * height * 4);
  var prev = Uint8List(stride);
  for (var y = 0; y < height; y++) {
    final filter = raw[y * (stride + 1)];
    final line = Uint8List.fromList(raw.sublist(y * (stride + 1) + 1, (y + 1) * (stride + 1)));
    for (var x = 0; x < stride; x++) {
      final a = x >= bpp ? line[x - bpp] : 0;
      final b = prev[x];
      final c = x >= bpp ? prev[x - bpp] : 0;
      int add;
      switch (filter) {
        case 0:
          add = 0;
        case 1:
          add = a;
        case 2:
          add = b;
        case 3:
          add = (a + b) >> 1;
        case 4:
          final p = a + b - c;
          final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
          add = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c);
        default:
          throw UnsupportedError('PNG filter $filter');
      }
      line[x] = (line[x] + add) & 0xFF;
    }
    for (var x = 0; x < width; x++) {
      final o = (y * width + x) * 4;
      out[o] = line[x * bpp];
      out[o + 1] = line[x * bpp + 1];
      out[o + 2] = line[x * bpp + 2];
      out[o + 3] = bpp == 4 ? line[x * bpp + 3] : 255;
    }
    prev = line;
  }
  return Rgba(width, height, out);
}
