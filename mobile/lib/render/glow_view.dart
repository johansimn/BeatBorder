// The full-screen light as a widget: give it the frames (a ValueListenable the frame ticker
// updates with BeatBorderCore.frame(displayTime)) and the screen's corner radius and cut-out.
// Place it so it covers the whole screen (its top-left at the screen's top-left), above the
// content, inside an IgnorePointer if it must not take touches.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../core/light_engine.dart';
import 'glow_renderer.dart';
import 'glow_textures.dart';

/// Paints frames with a loaded [GlowRenderer].
class GlowPainter extends CustomPainter {
  GlowPainter({
    required this.renderer,
    required this.frame,
    required this.devicePixelRatio,
    this.cornerRadius = 0,
    this.cutout,
    this.frameIndex,
    this.windowAlpha = 1,
  }) : super(repaint: frame);

  final GlowRenderer renderer;
  final ValueListenable<LightFrame> frame;
  final double devicePixelRatio;

  /// Logical pixels.
  final double cornerRadius;

  /// The camera cut-out's bounding box, logical pixels.
  final Rect? cutout;

  /// The dither's frame counter (the Mac's frameIndex); null: the renderer counts drawn frames.
  final ValueListenable<int>? frameIndex;

  /// Opacity of the window the light is shown in (see [GlowGeometry.windowAlpha]).
  final double windowAlpha;

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame.value;
    renderer.setFrame(f); // uploads a changed palette; this frame may still use the previous one
    renderer.paint(
        canvas,
        f,
        GlowGeometry(
            size: size,
            devicePixelRatio: devicePixelRatio,
            cornerRadius: cornerRadius,
            cutout: cutout,
            windowAlpha: windowAlpha),
        frameIndex: frameIndex?.value);
  }

  @override
  bool shouldRepaint(GlowPainter old) =>
      old.renderer != renderer ||
      old.frame != frame ||
      old.devicePixelRatio != devicePixelRatio ||
      old.cornerRadius != cornerRadius ||
      old.cutout != cutout ||
      old.windowAlpha != windowAlpha;
}

/// The light around the screen.
class GlowView extends StatefulWidget {
  const GlowView({
    super.key,
    required this.frame,
    this.cornerRadius = 0,
    this.cutout,
    this.colorSpace = GlowColorSpace.srgb,
    this.devicePixelRatio,
    this.windowAlpha = 1,
  });

  /// The current frame; the view repaints whenever it changes.
  final ValueListenable<LightFrame> frame;

  /// The display's corner radius, logical pixels.
  final double cornerRadius;

  /// The camera cut-out's bounding box (notch or punch-hole), logical pixels.
  final Rect? cutout;

  /// The colour space of the surface the light is shown on.
  final GlowColorSpace colorSpace;

  /// Pixels per logical pixel the shader works in. Defaults to MediaQuery's.
  final double? devicePixelRatio;

  /// Opacity of the window the light is shown in: Android's click-through overlay is drawn at
  /// 80 %, and the shader brightens to make up for it. 1 draws exactly what the Mac draws.
  final double windowAlpha;

  @override
  State<GlowView> createState() => _GlowViewState();
}

class _GlowViewState extends State<GlowView> {
  GlowRenderer? _renderer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(GlowView old) {
    super.didUpdateWidget(old);
    if (old.colorSpace != widget.colorSpace) _load();
  }

  Future<void> _load() async {
    final space = widget.colorSpace;
    final r = await GlowRenderer.load(colorSpace: space);
    await r.setFrame(widget.frame.value);
    if (!mounted || space != widget.colorSpace) {
      r.dispose();
      return;
    }
    setState(() {
      _renderer?.dispose();
      _renderer = r;
    });
  }

  @override
  void dispose() {
    _renderer?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = _renderer;
    if (r == null) return const SizedBox.expand();
    return SizedBox.expand(
      child: CustomPaint(
        painter: GlowPainter(
          renderer: r,
          frame: widget.frame,
          devicePixelRatio: widget.devicePixelRatio ?? MediaQuery.devicePixelRatioOf(context),
          cornerRadius: widget.cornerRadius,
          cutout: widget.cutout,
          windowAlpha: widget.windowAlpha,
        ),
      ),
    );
  }
}
