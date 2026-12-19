// glow.frag against the Mac's Metal shader: small frames from tools/parity/frames.py (every mode,
// the 8-bit dither, phone screens with rounded corners and a cut-out) rendered by the Mac
// (test/fixtures/glow, from tools/swiftdump/dump.sh) and here through GlowRenderer, compared like
// tools/parity/compare.py: composited over black and over mid-grey, error in 8-bit steps over the
// lit pixels. The full-size comparison is tools/parity/run.sh.
//
// Tolerances: mean <= 0.15 and 99th percentile <= 1 step (float rounding between Metal and
// Flutter); frames at Normal/Low quality carry a +-1 step dither whose noise pattern differs
// (Flutter shaders have no 32-bit integers for the Mac's PCG hash): mean <= 1, p99 <= 2.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:beatborder_mobile/core/color_science.dart';
import 'package:beatborder_mobile/core/light_engine.dart';
import 'package:beatborder_mobile/render/glow_renderer.dart';
import 'package:beatborder_mobile/render/glow_textures.dart';
import 'package:beatborder_mobile/render/glow_view.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fixtures.dart';
import 'support/glow_specs.dart';

/// (mean, p99, max) error in 8-bit steps over pixels lit in either image.
(double, double, double) diff(Uint8List mac, Uint8List port) {
  final errs = <double>[];
  for (var i = 0; i < mac.length; i += 4) {
    if (mac[i + 3] <= 2 && port[i + 3] <= 2) continue;
    var e = 0.0;
    for (final bg in [0.0, 0.45 * 255]) {
      for (var c = 0; c < 3; c++) {
        final a = mac[i + c] + bg * (1 - mac[i + 3] / 255);
        final b = port[i + c] + bg * (1 - port[i + 3] / 255);
        e = math.max(e, (a - b).abs());
      }
    }
    errs.add(e);
  }
  if (errs.isEmpty) return (0, 0, 0);
  errs.sort();
  final mean = errs.reduce((a, b) => a + b) / errs.length;
  return (mean, errs[((errs.length - 1) * 0.99).round()], errs.last);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final specs = (jsonDecode(File('test/fixtures/glow/frames.json').readAsStringSync()) as Map)['frames'] as List;
  late GlowRenderer renderer;

  setUpAll(() async => renderer = await GlowRenderer.load(colorSpace: GlowColorSpace.displayP3));
  tearDownAll(() => renderer.dispose());

  for (var i = 0; i < specs.length; i++) {
    final spec = specs[i] as Map<String, dynamic>;
    test('${spec['name']} matches the Mac', () async {
      final mac = decodePng(File('test/fixtures/glow/${spec['name']}.png').readAsBytesSync());
      final rgba = await renderSpec(renderer, spec, lutVersion: i + 1);
      expect(rgba.length, mac.pixels.length);
      final (mean, p99, max) = diff(mac.pixels, rgba);
      // ignore: avoid_print
      print('${spec['name']}: mean ${mean.toStringAsFixed(3)}, p99 $p99, max $max');
      final dithered = (spec['quality'] as num) < 2;
      expect(mean, lessThanOrEqualTo(dithered ? 1.0 : 0.15));
      expect(p99, lessThanOrEqualTo(dithered ? 2.0 : 1.0));
    });
  }

  test('uniforms are packed in shader order', () {
    final f = LightFrame(thickness: 50, intensity: 0.7, pulse: 0.4, lumn: true, eq: Float64List(24)..[23] = 0.9);
    final u = GlowUniforms.pack(f, widthPx: 1080, heightPx: 2400, scale: 3, cornerPx: 120, notch: (500, 0, 80, 90),
        frameIndex: 4097);
    expect(u.length, GlowUniforms.count);
    expect([u[0], u[1]], [1080, 2400]);
    expect(u[GlowUniforms.thickness], 50 * 1.5 * 3);
    expect(u[GlowUniforms.corner], 120);
    expect(u[GlowUniforms.frameIndex], 1);
    expect(u.sublist(GlowUniforms.notch, GlowUniforms.notch + 4), [500, 0, 80, 90]);
    expect(u[GlowUniforms.bands + 23], closeTo(0.9, 1e-7));
    expect(u[GlowUniforms.mode], 1);
    expect(u[GlowUniforms.intensity], closeTo(0.7, 1e-7));
  });

  test('strips cover the rim like the Mac overlay', () {
    final strips = GlowUniforms.strips(
        widthPx: 1080, heightPx: 2400, thickness: 60, scale: 2.625, lumn: false, constellation: false,
        notch: (505, 0, 70, 100));
    final depth = (60 * 2.625 * 1.55 * 1.35).ceilToDouble() + 2;
    expect(strips.first, ui.Rect.fromLTWH(0, 0, 1080, depth));
    expect(strips.length, 5); // top, bottom, left, right, and the band below the cut-out
    expect(strips.last, ui.Rect.fromLTRB(505 - depth, depth, 575 + depth, 100 + depth));
    // Strips may overlap (here the band below the cut-out reaches into the left strip); the
    // renderer fills them as one path, so no pixel is drawn twice.
    final deep = GlowUniforms.strips(
        widthPx: 1170, heightPx: 2532, thickness: 20, scale: 3, lumn: false, constellation: false,
        notch: (271, 0, 628, 300));
    expect(deep.last, ui.Rect.fromLTRB(271 - deep.first.height, deep.first.height, 899 + deep.first.height, 300 + deep.first.height));
  });

  test('palette texture holds 16-bit half-rounded stops', () {
    expect(GlowTextures.roundToHalf(0.1), 0.0999755859375);
    expect(GlowTextures.roundToHalf(1.0), 1.0);
    expect(GlowTextures.roundToHalf(1e-6), closeTo(1e-6, 6e-8));
    final px = GlowTextures.lutPixels([for (var i = 0; i < 256; i++) Vec3(i / 255, 0.5, 1)],
        colorSpace: GlowColorSpace.displayP3);
    int value(int stop, int c) => px[stop * 4 + c] * 256 + px[(256 + stop) * 4 + c];
    expect(value(255, 0), 65535);
    expect(value(0, 2), 65535);
    expect(value(10, 1), (0.5 * 65535).round());
    expect(px[3], 255);
    // sRGB surfaces get the ring gamut-mapped into sRGB (a P3 green loses chroma, keeps its hue).
    final srgb = GlowTextures.lutPixels([const Vec3(0, 1, 0)], colorSpace: GlowColorSpace.srgb);
    expect(srgb[0] * 256 + srgb[1024], lessThan(65535 * 0.2)); // red stays low
    expect(srgb[1] * 256 + srgb[1025], greaterThan(65535 * 0.8));
  });

  test('hash texture keeps the shader\'s threshold decisions', () {
    final px = GlowTextures.hashPixels();
    const thresholds = [0.30, 0.38, 0.5, 0.65, 0.80];
    for (var cy = -2; cy < 40; cy++) {
      for (var cx = -2; cx < 40; cx++) {
        final (hx, hy) = GlowTextures.pcgHash2(cx + 1024, cy + 1024);
        for (final (k, h) in [(0, hx), (1, hy)]) {
          final o = ((cy + 2) * 512 + (cx + 2) * 2 + k) * 4;
          final q = (px[o] * 256 + px[o + 1]) / 65535;
          expect((q - h).abs(), lessThan(5e-5));
          for (final t in thresholds) {
            expect(q < t, h < t, reason: 'cell $cx,$cy hash $h vs $q at $t');
          }
        }
      }
    }
  });

  testWidgets('GlowView paints the frames it is given, inside the display corners', (tester) async {
    tester.view.physicalSize = const ui.Size(400, 300);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final frame = ValueNotifier(LightFrame(
        lut: List.filled(256, const Vec3(1, 0.2, 0.4)), lutVersion: 7, intensity: 0.85, thickness: 20));
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
        key: key, child: GlowView(frame: frame, cornerRadius: 24, colorSpace: GlowColorSpace.displayP3)));
    await tester.runAsync(() async {
      for (var i = 0; i < 100 && find.byType(CustomPaint).evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(find.descendant(of: find.byType(GlowView), matching: find.byType(CustomPaint)), findsOneWidget);
    frame.value = frame.value.copy()..pulse = 0.5;
    await tester.pump();
    final bytes = await tester.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.buffer.asUint8List();
    });
    int alpha(int x, int y) => bytes![(y * 400 + x) * 4 + 3];
    expect(alpha(200, 0), greaterThan(200)); // the rim at the top edge
    expect(alpha(0, 150), greaterThan(200)); // and the left edge
    expect(alpha(200, 150), 0); // nothing in the middle of the screen
    expect(alpha(1, 1), 0); // outside the rounded display corner
  });
}
