// Draws a LightFrame with glow.frag: the uniforms in shader order (the Mac's GlowUniforms and
// OverlayView.uniforms(for:scale:)), the palette and hash textures, and the strips along the
// screen's edges (and around the cut-out) that hold every lit pixel, like the Mac's overlay.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/light_engine.dart';
import 'glow_textures.dart';

/// Where the light is drawn: the screen in logical pixels, its pixel density, the display's corner
/// radius and the camera cut-out (notch or punch-hole) the light wraps around.
class GlowGeometry {
  const GlowGeometry({
    required this.size,
    required this.devicePixelRatio,
    this.cornerRadius = 0,
    this.cutout,
    this.windowAlpha = 1,
  });

  /// The whole screen, logical pixels.
  final ui.Size size;
  final double devicePixelRatio;

  /// The display's corner radius, logical pixels (0: square corners).
  final double cornerRadius;

  /// The cut-out's bounding box, logical pixels. Like the Mac's notch, the light wraps around a box
  /// hanging from the top edge down to the cut-out's bottom (`notch = (left, 0, width, bottom)`),
  /// its lower corners rounded by 0.32 of its height.
  final ui.Rect? cutout;

  /// Opacity of the window the light is shown in (Android draws click-through overlays at 80 %).
  /// Below 1 the shader scales its output up to make up for it (see glow.frag).
  final double windowAlpha;

  /// The shader's alpha gain: 1 / [windowAlpha], at most 4x; 1 for an opaque window.
  double get alphaGain => windowAlpha >= 1 || windowAlpha <= 0 ? 1 : math.min(1 / windowAlpha, 4);

  double get widthPx => size.width * devicePixelRatio;
  double get heightPx => size.height * devicePixelRatio;

  /// The shader's notch (x, y, w, h) in pixels; zero width when there is none.
  (double, double, double, double) get notchPx {
    final c = cutout;
    if (c == null || c.width <= 0 || c.bottom <= 0) return (0, 0, 0, 0);
    final s = devicePixelRatio;
    return (c.left * s, 0, c.width * s, c.bottom * s);
  }

  @override
  bool operator ==(Object other) =>
      other is GlowGeometry &&
      other.size == size &&
      other.devicePixelRatio == devicePixelRatio &&
      other.cornerRadius == cornerRadius &&
      other.cutout == cutout &&
      other.windowAlpha == windowAlpha;

  @override
  int get hashCode => Object.hash(size, devicePixelRatio, cornerRadius, cutout, windowAlpha);
}

/// glow.frag's float uniforms, in declaration order.
abstract final class GlowUniforms {
  static const size = 0, origin = 2, thickness = 4, corner = 5, intensity = 6, phase = 7, clock = 8, pulse = 9;
  static const level = 10, travel = 11, frameIndex = 12, streaks = 13, accent = 14, quality = 15, notch = 16;
  static const bands = 20, drop = 44, eqAmount = 45, proportional = 46, mode = 47, alphaGain = 48;
  static const count = 49;

  /// Packs [f] for a screen of [widthPx] x [heightPx] pixels. [scale] turns the frame's logical
  /// thickness into pixels (the device pixel ratio); [cornerPx] and [notch] are in pixels.
  /// [alphaGain] makes up for a translucent window (1: the Mac's output).
  static Float32List pack(
    LightFrame f, {
    required double widthPx,
    required double heightPx,
    required double scale,
    double cornerPx = 0,
    (double, double, double, double) notch = (0, 0, 0, 0),
    int frameIndex = 0,
    double originX = 0,
    double originY = 0,
    double alphaGain = 1,
  }) {
    final u = Float32List(count);
    u[size] = widthPx;
    u[size + 1] = heightPx;
    u[origin] = originX;
    u[origin + 1] = originY;
    u[thickness] = f.shaderThickness * scale;
    u[corner] = cornerPx;
    u[intensity] = f.intensity;
    u[phase] = f.phase;
    u[clock] = f.clock;
    u[pulse] = f.pulse;
    u[level] = f.level;
    u[travel] = f.travel;
    u[GlowUniforms.frameIndex] = (frameIndex % 4096).toDouble();
    u[streaks] = f.streaks;
    u[accent] = f.accent;
    u[quality] = f.quality.level;
    u[GlowUniforms.notch] = notch.$1;
    u[GlowUniforms.notch + 1] = notch.$2;
    u[GlowUniforms.notch + 2] = notch.$3;
    u[GlowUniforms.notch + 3] = notch.$4;
    for (var i = 0; i < 24; i++) {
      final v = i < f.eq.length ? f.eq[i] : 0.0;
      u[bands + i] = v.isFinite ? v : 0;
    }
    u[drop] = f.drop;
    u[eqAmount] = f.eqAmount;
    u[proportional] = f.proportionalAlbumColor ? 1 : 0;
    u[mode] = f.shaderMode;
    u[GlowUniforms.alphaGain] = alphaGain;
    return u;
  }

  /// The strips (pixels) that hold every lit pixel: top, bottom, left, right and below the
  /// cut-out, exactly as the Mac lays out its overlay strips. [thickness] is the frame's logical
  /// thickness before the mode's scale.
  static List<ui.Rect> strips({
    required double widthPx,
    required double heightPx,
    required double thickness,
    required double scale,
    required bool lumn,
    required bool constellation,
    (double, double, double, double) notch = (0, 0, 0, 0),
  }) {
    final w = widthPx, h = heightPx;
    final factor = lumn ? 1.5 * 1.42 * 1.43 : (constellation ? 1.25 * 1.55 * 1.55 : 1.55 * 1.35);
    final depth = math.min((thickness * scale * factor).ceilToDouble() + 2, math.min(w, h) / 2);
    final side = math.max(h - 2 * depth, 0.0);
    final out = <ui.Rect>[
      ui.Rect.fromLTWH(0, 0, w, depth),
      ui.Rect.fromLTWH(0, h - depth, w, depth),
      if (side > 0) ui.Rect.fromLTWH(0, depth, depth, side),
      if (side > 0) ui.Rect.fromLTWH(w - depth, depth, depth, side),
    ];
    if (notch.$3 > 0) {
      final x0 = math.max(notch.$1 - depth, 0.0), x1 = math.min(notch.$1 + notch.$3 + depth, w);
      final bottom = math.min(notch.$4 + depth, h / 2);
      if (bottom > depth) out.add(ui.Rect.fromLTRB(x0, depth, x1, bottom));
    }
    return out;
  }
}

/// glow.frag with its textures. Load once ([load]); [setFrame] keeps the palette texture in step
/// with the frames' LUT; [paint] draws a frame.
class GlowRenderer {
  GlowRenderer._(ui.FragmentProgram program, this._hash, this.colorSpace) : _shader = program.fragmentShader();

  static const assetKey = 'shaders/glow.frag';

  /// Loads the shader and builds the hash texture.
  static Future<GlowRenderer> load({GlowColorSpace colorSpace = GlowColorSpace.srgb}) async {
    final program = await ui.FragmentProgram.fromAsset(assetKey);
    final hash = await GlowTextures.hashImage();
    return GlowRenderer._(program, hash, colorSpace);
  }

  final ui.FragmentShader _shader;
  final ui.Image _hash;
  final GlowColorSpace colorSpace;
  ui.Image? _lut;
  int _lutVersion = -1;
  int _pendingVersion = -1;
  int _requested = 0, _applied = 0;
  int _drawn = 0;
  bool _disposed = false;

  /// Whether a palette has arrived (nothing is drawn before).
  bool get ready => _lut != null;

  /// Starts uploading [f]'s palette when it changed. Resolves when this frame's palette (or a
  /// newer one) is in place; frames keep using the previous palette until then. While palettes
  /// change every frame (a crossfade), each upload that finishes after a newer one has landed is
  /// dropped, so the ring never steps backwards.
  Future<void> setFrame(LightFrame f) async {
    final version = f.lutVersion;
    if (version == _lutVersion || version == _pendingVersion) return;
    _pendingVersion = version;
    final seq = ++_requested;
    final image = await GlowTextures.lutImage(f.lut, colorSpace: colorSpace);
    if (_disposed || seq < _applied) {
      image.dispose();
      return;
    }
    _lut?.dispose();
    _lut = image;
    _lutVersion = version;
    _applied = seq;
    if (_pendingVersion == version) _pendingVersion = -1;
  }

  /// Draws [f] on [canvas], whose origin is the screen's top-left corner in logical pixels.
  /// [frameIndex] seeds the dither (Normal and Low quality); by default it counts drawn frames.
  void paint(ui.Canvas canvas, LightFrame f, GlowGeometry g, {int? frameIndex}) {
    final lut = _lut;
    if (lut == null || _disposed || f.intensity <= 0.0005) return;
    _drawn = (_drawn + 1) % 4096;
    final s = g.devicePixelRatio;
    final w = g.widthPx, h = g.heightPx;
    final notch = g.notchPx;
    final u = GlowUniforms.pack(f,
        widthPx: w,
        heightPx: h,
        scale: s,
        cornerPx: g.cornerRadius * s,
        notch: notch,
        frameIndex: frameIndex ?? _drawn,
        alphaGain: g.alphaGain);
    for (var i = 0; i < u.length; i++) {
      _shader.setFloat(i, u[i]);
    }
    _shader.setImageSampler(0, lut, filterQuality: ui.FilterQuality.none);
    _shader.setImageSampler(1, _hash, filterQuality: ui.FilterQuality.none);
    final path = ui.Path();
    for (final r in GlowUniforms.strips(
        widthPx: w,
        heightPx: h,
        thickness: f.thickness,
        scale: s,
        lumn: f.lumn,
        constellation: f.constellation,
        notch: notch)) {
      path.addRect(r);
    }
    canvas.save();
    // Draw in physical pixels: FlutterFragCoord() is in the canvas's local space.
    canvas.scale(1 / s);
    canvas.drawPath(path, ui.Paint()
      ..shader = _shader
      ..isAntiAlias = false);
    canvas.restore();
  }

  void dispose() {
    _disposed = true;
    _lut?.dispose();
    _hash.dispose();
    _shader.dispose();
  }
}

