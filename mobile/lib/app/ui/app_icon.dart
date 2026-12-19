// BeatBorder's app icon drawn in code, a port of AppIcon.dockImage (Sources/AppIcon.swift): a dark
// tile holding a screen whose rim glows pink, violet and blue (grey when the light is off).

import 'package:flutter/widgets.dart';

class AppIcon extends StatelessWidget {
  const AppIcon({super.key, this.size = 56, this.on = true});

  final double size;
  final bool on;

  @override
  Widget build(BuildContext context) =>
      ExcludeSemantics(child: CustomPaint(size: Size.square(size), painter: AppIconPainter(on: on)));
}

class AppIconPainter extends CustomPainter {
  AppIconPainter({this.on = true});

  final bool on;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 1024;
    canvas.save();
    canvas.scale(s);
    // The Mac draws in a bottom-left origin; these rects are already flipped to top-left.
    const tile = Rect.fromLTWH(100, 100, 824, 824);
    final tilePath = Path()..addRRect(RRect.fromRectAndRadius(tile, const Radius.circular(185)));
    canvas.drawPath(
        tilePath.shift(const Offset(0, 10)),
        Paint()
          ..color = const Color(0x59000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12));
    canvas.drawPath(tilePath, Paint()..color = const Color(0xFF0B0912));
    canvas.save();
    canvas.clipPath(tilePath);
    canvas.drawRect(
        tile,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF1D1630), Color(0xFF07060B)],
          ).createShader(tile));

    const screen = Rect.fromLTWH(232, 324, 560, 400);
    final screenRRect = RRect.fromRectAndRadius(screen, const Radius.circular(46));
    final colors = on
        ? const [Color(0xFFFF4FB8), Color(0xFF8B5CFF), Color(0xFF2CC8FF)]
        : const [Color(0xFF4A4658), Color(0xFF3A3747), Color(0xFF45505C)];
    if (on) {
      for (final (blur, alpha) in const [(90.0, 0.55), (40.0, 0.8)]) {
        canvas.drawRRect(
            screenRRect,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 26
              ..color = Color.fromRGBO(0x9D, 0x5C, 0xFF, alpha)
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur / 2));
      }
    }
    canvas.drawRRect(screenRRect, Paint()..color = const Color(0xFF050408));
    // The gradient rim runs from the screen's top-left (pink) to its bottom-right (blue).
    canvas.save();
    canvas.clipRRect(screenRRect.inflate(on ? 11 : 7));
    canvas.drawRRect(
        screenRRect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = on ? 22 : 14
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: colors,
          ).createShader(screen));
    canvas.restore();
    if (on) {
      canvas.save();
      canvas.clipRRect(screenRRect);
      for (var inset = 10.0; inset <= 70; inset += 12) {
        final r = screen.deflate(inset);
        final radius = (46 - inset).clamp(8, 46).toDouble();
        canvas.drawRRect(
            RRect.fromRectAndRadius(r, Radius.circular(radius)),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 12
              ..color = Color.fromRGBO(0x9D, 0x5C, 0xFF, 0.16 * (1 - inset / 80)));
      }
      canvas.restore();
    }
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(AppIconPainter old) => old.on != on;
}
