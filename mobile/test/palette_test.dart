// Album palettes against the Mac's Palette.swift: the same cover bytes (test/fixtures/covers/*.png)
// analysed by Palette.analyse on the Mac (via CoreGraphics into linear Display P3 floats) and here,
// then shaped for every colour style, the white-cover accents and the 256-stop rings
// (test/fixtures/palette.json from tools/swiftdump).
//
// The analysis reproduces CoreGraphics' 8-bit -> linear Display P3 conversion and Swift's Float
// arithmetic step for step, so regions, shares, counts and orders are bit-identical (counts and
// orders are compared exactly). Shaped colours go through gamut-mapping bisections and cos/sin,
// computed in double here (Apple's single-precision libm is not correctly rounded): they agree to
// 1e-6 in OKLab, shares to 1e-7, the 256-stop rings to 5e-6 (the largest seen: 7e-8, 2e-8, 1.1e-6).

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:beatborder_mobile/core/color_science.dart';
import 'package:beatborder_mobile/core/palette.dart';
import 'package:beatborder_mobile/core/settings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fixtures.dart';

const labTol = 1e-6;
const shareTol = 1e-7;
const ringTol = 5e-6;

List<PaletteRegion> regions(Object? rows) => [
      for (final r in rows as List)
        PaletteRegion(OKLab(num2d(r[0]), num2d(r[1]), num2d(r[2])), num2d(r[3]), isWhite: r[4] as bool),
    ];

double maxLabDiff = 0, maxShareDiff = 0, maxRingDiff = 0;

void compareRegions(List<PaletteRegion> actual, List<PaletteRegion> expected, String what) {
  expect(actual.length, expected.length, reason: '$what: region count');
  for (var i = 0; i < actual.length; i++) {
    final a = actual[i], e = expected[i];
    final d = a.lab.distance(e.lab);
    maxLabDiff = math.max(maxLabDiff, d);
    maxShareDiff = math.max(maxShareDiff, (a.share - e.share).abs());
    if (d > labTol) fail('$what[$i]: OKLab ${a.lab} vs Swift ${e.lab} (distance $d)');
    expectClose(a.share, e.share, shareTol, '$what[$i] share');
    expect(a.isWhite, e.isWhite, reason: '$what[$i] isWhite');
  }
}

void compareRing(List<OKLab> actual, Object? expected, String what) {
  final e = expected as List;
  expect(actual.length, e.length, reason: '$what: ring size');
  for (var i = 0; i < actual.length; i++) {
    final x = nums(e[i]);
    final d = actual[i].distance(OKLab(x[0], x[1], x[2]));
    maxRingDiff = math.max(maxRingDiff, d);
    if (d > ringTol) fail('$what[$i]: ${actual[i]} vs Swift $x (distance $d)');
  }
}

void main() {
  final covers = loadFixture('palette.json') as List;

  for (final c in covers) {
    final cover = c as Map<String, dynamic>;
    final name = cover['name'] as String;
    test('palette for cover "$name" matches the Mac', () {
      final img = decodePng(File('test/fixtures/covers/$name.png').readAsBytesSync());
      expect(img.width, cover['width']);
      expect(img.height, cover['height']);
      final analysed = Palette.analyse(img.pixels, img.width, img.height);
      final swiftRegions = regions(cover['regions']);
      compareRegions(analysed, swiftRegions, '$name regions');
      final styles = cover['styles'] as Map<String, dynamic>;
      for (final style in ColorStyle.values) {
        final s = styles[style.rawValue] as Map<String, dynamic>;
        // Shape Swift's own regions too, so shaping is checked without the analysis' rounding.
        final fromSwift = Palette.lights(swiftRegions, style: style);
        compareRegions(fromSwift, regions(s['lights']), '$name ${style.rawValue} lights (Swift regions)');
        final lights = Palette.lights(analysed, style: style);
        compareRegions(lights, regions(s['lights']), '$name ${style.rawValue} lights');
        final accent = Palette.accentPalette(lights, enabled: true);
        compareRegions(accent, regions(s['accent']), '$name ${style.rawValue} accent');
        compareRing(Palette.ring(lights, 256), s['ring'], '$name ${style.rawValue} ring');
        if (s['accentRing'] != null) {
          compareRing(Palette.ring(accent, 256), s['accentRing'], '$name ${style.rawValue} accent ring');
        }
        expect(Palette.accentPalette(lights, enabled: false), same(lights));
      }
      final all = Palette.extractAll(img.pixels, img.width, img.height);
      expect(all.forStyle(ColorStyle.vibrant), Palette.lights(analysed, style: ColorStyle.vibrant));
    });
  }

  tearDownAll(() {
    // ignore: avoid_print
    print('palette: max OKLab diff $maxLabDiff, share diff $maxShareDiff, ring diff $maxRingDiff');
  });

  test('large covers are scaled to 512 px like the Mac and stay close to the 1:1 analysis', () {
    final img = decodePng(File('test/fixtures/covers/album.png').readAsBytesSync());
    // Upscale 200 -> 800 (nearest), which the analysis scales back down to 512.
    const n = 800;
    final big = List<int>.filled(n * n * 4, 0);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final s = ((y * img.height ~/ n) * img.width + (x * img.width ~/ n)) * 4;
        for (var k = 0; k < 4; k++) {
          big[(y * n + x) * 4 + k] = img.pixels[s + k];
        }
      }
    }
    final a = Palette.lights(Palette.analyse(img.pixels, img.width, img.height), style: ColorStyle.trueMatch);
    final b = Palette.lights(Palette.analyse(Uint8List.fromList(big), n, n), style: ColorStyle.trueMatch);
    expect(b.first.lab.distance(a.first.lab), lessThan(0.03));
  });
}
