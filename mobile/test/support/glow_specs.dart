// Parity frame specs (tools/parity/frames.py) as LightFrames, rendered through the app's own
// GlowRenderer the way tools/parity/macrender renders them with the Mac's Metal shader.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:beatborder_mobile/core/color_science.dart';
import 'package:beatborder_mobile/core/light_engine.dart';
import 'package:beatborder_mobile/core/settings.dart';
import 'package:beatborder_mobile/render/glow_renderer.dart';

double _n(Map<String, dynamic> spec, String key, [double fallback = 0]) => (spec[key] as num?)?.toDouble() ?? fallback;

/// The spec as the LightFrame the engine would hand over.
LightFrame frameFromSpec(Map<String, dynamic> spec, {int lutVersion = 1}) {
  final mode = spec['mode'] as String;
  final q = _n(spec, 'quality', 2).round();
  return LightFrame(
    lut: [for (final c in spec['lut'] as List) Vec3((c[0] as num).toDouble(), (c[1] as num).toDouble(), (c[2] as num).toDouble())],
    lutVersion: lutVersion,
    intensity: _n(spec, 'intensity', 0.85),
    thickness: _n(spec, 'thickness', 60),
    phase: _n(spec, 'phase'),
    clock: _n(spec, 'clock'),
    pulse: _n(spec, 'pulse'),
    level: _n(spec, 'level'),
    travel: _n(spec, 'travel'),
    accent: _n(spec, 'accent'),
    streaks: _n(spec, 'streaks', 1),
    drop: _n(spec, 'drop'),
    eqAmount: _n(spec, 'eqAmount'),
    eq: Float64List.fromList([
      for (var i = 0; i < 24; i++) i < (spec['eq'] as List? ?? const []).length ? ((spec['eq'] as List)[i] as num).toDouble() : 0.0,
    ]),
    lumn: mode == 'lumn',
    constellation: mode == 'constellation',
    proportionalAlbumColor: _n(spec, 'proportional') > 0.5,
    quality: Quality.values.firstWhere((v) => v.level.round() == q),
  );
}

/// Renders [spec] at its pixel size; returns premultiplied RGBA bytes.
Future<Uint8List> renderSpec(GlowRenderer renderer, Map<String, dynamic> spec, {required int lutVersion}) async {
  final w = spec['width'] as int, h = spec['height'] as int;
  final scale = _n(spec, 'scale', 1);
  final notch = spec['notch'] as List?;
  final f = frameFromSpec(spec, lutVersion: lutVersion);
  await renderer.setFrame(f);
  final geometry = GlowGeometry(
    size: ui.Size(w / scale, h / scale),
    devicePixelRatio: scale,
    cornerRadius: _n(spec, 'corner') / scale,
    cutout: notch == null || (notch[2] as num) <= 0
        ? null
        : ui.Rect.fromLTWH((notch[0] as num) / scale, (notch[1] as num) / scale, (notch[2] as num) / scale,
            (notch[3] as num) / scale),
  );
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.scale(scale); // logical -> pixels, as on a screen with this pixel ratio
  renderer.paint(canvas, f, geometry, frameIndex: 0);
  final image = await recorder.endRecording().toImage(w, h);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

