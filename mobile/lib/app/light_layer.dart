// The light on screen: GlowView fed by the controller's frames, with the display's corner radius and
// camera cut-out, rendered at the Resolution setting's scale, compensating a translucent overlay
// window, and hidden while the screen is recorded when the user asked for that. Covers the whole
// screen and never takes touches.

import 'package:flutter/widgets.dart';

import '../platform/platform.dart';
import '../render/glow_view.dart';
import 'controller.dart';

class LightLayer extends StatelessWidget {
  const LightLayer({super.key, required this.controller});

  final BeatBorderController controller;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ValueListenableBuilder<bool>(
          valueListenable: controller.lightVisible,
          builder: (context, visible, _) => !visible
              ? const SizedBox.expand()
              : ListenableBuilder(listenable: controller, builder: (context, _) => _glow(context)),
        ),
      ),
    );
  }

  Widget _glow(BuildContext context) {
    final media = MediaQuery.of(context);
    final g = LightGeometry.from(controller.display, media.size, media.devicePixelRatio);
    final s = controller.settings;
    final scale = s.resolution.renderScale(
        logicalWidth: media.size.width, logicalHeight: media.size.height, backing: media.devicePixelRatio, quality: s.quality);
    Widget glow = GlowView(
      frame: controller.frame,
      cornerRadius: g.cornerRadius,
      cutout: g.cutout,
      devicePixelRatio: scale,
      // Only Android's overlay window is translucent; the in-app light (iOS) is opaque.
      windowAlpha: controller.capabilities.overlay ? g.windowAlpha : 1,
    );
    return RepaintBoundary(child: ResolutionScaled(renderScale: scale, devicePixelRatio: media.devicePixelRatio, child: glow));
  }
}

/// Where the light goes on this screen, from the platform's display geometry (physical pixels).
class LightGeometry {
  const LightGeometry({this.cornerRadius = 0, this.cutout, this.windowAlpha = 1});

  /// Logical pixels.
  final double cornerRadius;

  /// The top camera cut-out (notch, punch hole, Dynamic Island), logical pixels; the light wraps
  /// around it like the Mac's around the notch. Null when there is none at the top edge.
  final Rect? cutout;
  final double windowAlpha;

  static LightGeometry from(DisplayGeometry? d, Size screen, double dpr) {
    if (d == null || !d.fullScreen) return LightGeometry(windowAlpha: d?.windowAlpha ?? 1);
    final scale = d.devicePixelRatio > 0 ? d.devicePixelRatio : dpr;
    // One radius for all four corners (the shader's); the largest keeps the tube on the glass.
    final radius = d.cornerRadii.max / scale;
    Rect? cutout;
    for (final c in d.cutouts) {
      // Only a cut-out at the top edge as the screen is held (the shader wraps a box hanging from
      // the top); in landscape the camera sits at a side and the light runs straight past it.
      final r = Rect.fromLTRB(c.left / scale, c.top / scale, c.right / scale, c.bottom / scale);
      if (r.width <= 0 || r.height <= 0) continue;
      if (r.top > r.height * 1.5 || r.bottom > screen.height / 4 || r.width > screen.width * 0.8) continue;
      cutout = cutout == null ? r : cutout.expandToInclude(r);
    }
    return LightGeometry(cornerRadius: radius, cutout: cutout, windowAlpha: d.windowAlpha);
  }
}

/// Renders [child] at [renderScale] pixels per logical pixel instead of the screen's
/// [devicePixelRatio] (the Mac's RenderResolution.renderScale): the child is drawn scaled by
/// renderScale / devicePixelRatio into an offscreen layer, which is then scaled back to the screen
/// with filtering — fewer pixels than the screen (presets below it, Battery Saver), or more
/// (supersampling). At the screen's own scale it is drawn directly.
class ResolutionScaled extends StatelessWidget {
  const ResolutionScaled({super.key, required this.renderScale, required this.devicePixelRatio, required this.child});

  final double renderScale;
  final double devicePixelRatio;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final k = renderScale / devicePixelRatio;
    if ((k - 1).abs() < 0.01) return child;
    return Transform(
      transform: Matrix4.diagonal3Values(1 / k, 1 / k, 1),
      filterQuality: FilterQuality.medium,
      child: Transform(transform: Matrix4.diagonal3Values(k, k, 1), child: child),
    );
  }
}
