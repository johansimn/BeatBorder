// OKLab, gamut mapping, cusps, blends and colour encodings against the Mac's ColorScience.swift
// and NSColor (test/fixtures/color.json from tools/swiftdump).
//
// Tolerances: Swift computes in 32-bit Float, Dart in 64-bit double, so OKLab and gamma values agree
// to float rounding (2e-6). Bisections (gamut mapping, max chroma) can end one step apart: 16 steps
// of 0.4 or 0.5 give 1e-5. NSColor conversions between sRGB and Display P3 go through ColorSync,
// whose sRGB profile uses a 1024-entry curve table instead of the exact transfer function: those
// components agree to 1e-4 in linear light (0.03 of an 8-bit step), OKLab to 2e-4. Palette.light
// of an achromatic colour depends on the hue of float noise and is not compared.

import 'package:beatborder_mobile/core/color_science.dart';
import 'package:beatborder_mobile/core/light_engine.dart';
import 'package:beatborder_mobile/core/numerics.dart';
import 'package:beatborder_mobile/core/palette.dart';
import 'package:beatborder_mobile/core/settings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fixtures.dart';

const floatTol = 2e-6;
const bisectTol = 1e-5;
const colorSyncTol = 1e-4;
const colorSyncLabTol = 2e-4;

/// A shaped palette colour can land one max-chroma bisection step (7.6e-6 chroma) apart, which shows
/// up to 5e-5 in linear light (0.013 of an 8-bit step).
const paletteTol = 5e-5;

/// Compares gamma-encoded components in linear light (where ColorSync's table error is uniform).
void expectLinearClose(Vec3 actual, Object? expected, String what, [double tol = colorSyncTol]) {
  final e = nums(expected);
  final a = actual.toList();
  for (var i = 0; i < 3; i++) {
    expectClose(OKLab.signedLinear(a[i]), OKLab.signedLinear(e[i]), tol, '$what[$i] (linear)');
  }
}

Vec3 v3(Object? v) {
  final l = nums(v);
  return Vec3(l[0], l[1], l[2]);
}

List<double> labList(OKLab l) => [l.L, l.a, l.b];

void main() {
  final fx = loadFixture('color.json') as Map<String, dynamic>;

  void checkConversion(OKLab lab, Map<String, dynamic> out, String what) {
    expectAllClose(labList(lab), nums(out['lab']), floatTol, '$what lab');
    expectLinearClose(lab.srgb, out['srgb'], '$what srgb', floatTol);
    expectLinearClose(lab.displayP3, out['p3'], '$what p3', floatTol);
    expectAllClose(lab.linearRgb.toList(), nums(out['linearRGB']), 1e-5, '$what linearRGB');
    expectAllClose(lab.linearP3.toList(), nums(out['linearP3']), 1e-5, '$what linearP3');
    expect(lab.inGamut(ColorGamut.srgb), out['inSRGB'], reason: '$what inSRGB');
    expect(lab.inGamut(ColorGamut.displayP3), out['inP3'], reason: '$what inP3');
    expectClose(lab.chroma, num2d(out['chroma']), floatTol, '$what chroma');
    if (lab.chroma > 1e-4) expectClose(lab.hue, num2d(out['hue']), 1e-4, '$what hue');
    expectAllClose(labList(lab.gamutMapped(ColorGamut.srgb)), nums(out['mappedSRGB']), bisectTol, '$what mappedSRGB');
    expectAllClose(labList(lab.gamutMapped(ColorGamut.displayP3)), nums(out['mappedP3']), bisectTol, '$what mappedP3');
    if (lab.chroma > 1e-4) {
      expectAllClose(labList(Palette.light(lab)), nums(out['light']), bisectTol, '$what light');
      expectAllClose(labList(Palette.light(lab, ColorGamut.srgb)), nums(out['lightSRGB']), bisectTol, '$what lightSRGB');
    }
  }

  test('OKLab from sRGB, Display P3 and linear P3', () {
    for (final (key, make) in [
      ('fromSRGB', OKLab.fromSrgb),
      ('fromP3', OKLab.fromDisplayP3),
      ('fromLinearP3', OKLab.fromLinearP3),
    ]) {
      for (final row in fx[key] as List) {
        final r = row as Map<String, dynamic>;
        checkConversion(make(v3(r['in'])), r['out'] as Map<String, dynamic>, '$key ${r['in']}');
      }
    }
  });

  test('LCh, gamut mapping and maximum chroma', () {
    for (final row in fx['lch'] as List) {
      final r = row as Map<String, dynamic>;
      final input = nums(r['in']);
      final lab = OKLab.lch(input[0], input[1], input[2]);
      checkConversion(lab, r['out'] as Map<String, dynamic>, 'lch $input');
      final maxC = nums(r['maxC']);
      expectClose(OKLab.maxChroma(input[0], input[2], ColorGamut.srgb), maxC[0], bisectTol, 'maxC srgb $input');
      expectClose(OKLab.maxChroma(input[0], input[2], ColorGamut.displayP3), maxC[1], bisectTol, 'maxC p3 $input');
    }
  });

  test('cusp lightness is the very same Float step', () {
    for (final row in fx['cusps'] as List) {
      final r = nums(row);
      expect(Palette.cuspLightness(f32(r[0]), ColorGamut.srgb), f32(r[1]), reason: 'srgb cusp at ${r[0]}');
      expect(Palette.cuspLightness(f32(r[0]), ColorGamut.displayP3), f32(r[2]), reason: 'p3 cusp at ${r[0]}');
    }
  });

  test('perceptual mix and hue gap', () {
    for (final row in fx['mix'] as List) {
      final r = row as Map<String, dynamic>;
      final a = nums(r['a']), b = nums(r['b']);
      final la = OKLab(a[0], a[1], a[2]), lb = OKLab(b[0], b[1], b[2]);
      final ts = [0.0, 0.25, 0.5, 0.8, 1.0];
      final expected = r['t'] as List;
      for (var i = 0; i < ts.length; i++) {
        expectAllClose(labList(la.mix(lb, ts[i])), nums(expected[i]), floatTol, 'mix t=${ts[i]}');
      }
    }
    for (final row in fx['hueGap'] as List) {
      final r = nums(row);
      expectClose(hueGap(r[0], r[1]), r[2], floatTol, 'hueGap $r');
    }
  });

  test('colours: hex, p3: encoding, Display P3 and sRGB components', () {
    final named = <BBColor>[...LightEngine.fallbackPalette];
    for (final src in ColorSource.values) {
      named.addAll(src.preset ?? const []);
    }
    final s = Settings(MemoryKeyValueStore());
    named.addAll([s.customA, s.customB]);
    named.addAll(const [
      BBColor.displayP3(1, 0, 0),
      BBColor.displayP3(0, 1, 0.3),
      BBColor.displayP3(0.2, 0.4, 0.6),
      BBColor.displayP3(0, 0, 1),
    ]);
    final rows = fx['colours'] as List;
    expect(named.length, rows.length);
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i] as Map<String, dynamic>, c = named[i];
      expect(c.hexString, r['hex']);
      expect(c.encodedString, r['encoded']);
      expectLinearClose(c.p3, r['p3'], 'p3 ${r['hex']}');
      expectLinearClose(c.rgb, r['rgb'], 'rgb ${r['hex']}');
      expectAllClose(labList(OKLab.fromColor(c)), nums(r['lab']), colorSyncLabTol, 'lab ${r['hex']}');
    }
    for (final row in fx['parsed'] as List) {
      final r = row as Map<String, dynamic>;
      final c = BBColor.fromEncoded(r['in'] as String);
      expect(c != null, r['ok'], reason: 'parse "${r['in']}"');
      if (c == null) continue;
      expectLinearClose(c.p3, r['p3'], 'parsed p3 ${r['in']}');
      expectLinearClose(c.rgb, r['rgb'], 'parsed rgb ${r['in']}');
      expect(c.hexString, r['hex'], reason: 'hex ${r['in']}');
      expect(c.encodedString, r['encoded'], reason: 'encoded ${r['in']}');
    }
  });

  test('blendable presets and glowing custom colours in every style', () {
    // Fed the Display P3 values ColorSync gave Swift, so only the palette maths is compared.
    final p3ByHex = <String, BBColor>{
      for (final row in fx['colours'] as List)
        (row as Map<String, dynamic>)['hex'] as String: () {
          final p = nums(row['p3']);
          return BBColor.displayP3(p[0], p[1], p[2]);
        }(),
    };
    for (final row in fx['presets'] as List) {
      final r = row as Map<String, dynamic>;
      final style = ColorStyle.fromRaw(r['style'] as String)!;
      final source = r['source'] as String;
      final hexes = source == 'fallback' ? LightEngine.fallbackPalette : ColorSource.fromRaw(source)!.preset!;
      final input = [for (final c in hexes) p3ByHex[c.hexString]!];
      final out = Palette.blendable(input, style: style);
      final expected = r['blendable'] as List;
      expect(out.length, expected.length, reason: '$source $style');
      for (var i = 0; i < out.length; i++) {
        expectLinearClose(out[i].p3, expected[i], '$source $style blendable[$i]', paletteTol);
      }
    }
    final s = Settings(MemoryKeyValueStore());
    final hexInputs = [s.customA, s.customB, BBColor.hex(0x101020), BBColor.hex(0x7F7F7F), BBColor.hex(0xFFFFFF),
      BBColor.hex(0x000000), const BBColor.displayP3(0.05, 0.6, 0.1)];
    final customs = [for (final c in fx['customInputs'] as List) v3(c)];
    for (var i = 0; i < hexInputs.length; i++) {
      expectLinearClose(hexInputs[i].p3, customs[i].toList(), 'custom input $i');
    }
    final inputs = [for (final c in customs) BBColor.displayP3(c.x, c.y, c.z)];
    for (final row in fx['glowing'] as List) {
      final r = row as Map<String, dynamic>;
      final style = ColorStyle.fromRaw(r['style'] as String)!;
      final glow = [for (final c in inputs) Palette.glowing(c, style: style)];
      final expected = r['glowing'] as List;
      for (var i = 0; i < glow.length; i++) {
        expectLinearClose(glow[i].p3, expected[i], '$style glowing[$i]', paletteTol);
      }
      // Swift blended its own glowing results; start from those to compare blendable alone.
      final swiftGlow = [for (final c in expected.take(2)) () { final p = nums(c); return BBColor.displayP3(p[0], p[1], p[2]); }()];
      final blend = Palette.blendable(swiftGlow, style: style);
      final expectedBlend = r['blendable'] as List;
      expect(blend.length, expectedBlend.length);
      for (var i = 0; i < blend.length; i++) {
        expectLinearClose(blend[i].p3, expectedBlend[i], '$style custom blendable[$i]', paletteTol);
      }
    }
  });
}
