// The Mac's colour panel (NSColorPanel in wheel mode, no opacity) as a bottom sheet: a hue and
// saturation wheel, a brightness slider, the colour and its hex code. Changes apply live, as the
// panel's do.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../core/color_science.dart';
import 'controls.dart';
import 'mac_style.dart';
import 'texts.dart';

Future<void> showColorPicker(BuildContext context,
    {required String title, required BBColor initial, required ValueChanged<BBColor> onChanged}) {
  final style = MacTheme.of(context);
  return Navigator.of(context).push(PageRouteBuilder<void>(
    opaque: false,
    barrierDismissible: true,
    barrierColor: const Color(0x55000000),
    barrierLabel: 'Close',
    transitionDuration: const Duration(milliseconds: 220),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (context, a, _) => MacTheme(
      style: style,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ColorPickerPanel(title: title, initial: initial, onChanged: onChanged),
      ),
    ),
    transitionsBuilder: (context, a, _, child) => SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ));
}

/// HSV with the hue in turns (0...1).
class Hsv {
  const Hsv(this.h, this.s, this.v);
  final double h, s, v;

  factory Hsv.fromRgb(double r, double g, double b) {
    final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
    final d = mx - mn;
    double h = 0;
    if (d > 1e-9) {
      if (mx == r) {
        h = ((g - b) / d) % 6;
      } else if (mx == g) {
        h = (b - r) / d + 2;
      } else {
        h = (r - g) / d + 4;
      }
      h /= 6;
      if (h < 0) h += 1;
    }
    return Hsv(h, mx <= 0 ? 0 : d / mx, mx);
  }

  BBColor toColor() {
    final hh = (h % 1) * 6;
    final c = v * s;
    final x = c * (1 - ((hh % 2) - 1).abs());
    final m = v - c;
    final (r, g, b) = switch (hh.floor()) {
      0 => (c, x, 0.0),
      1 => (x, c, 0.0),
      2 => (0.0, c, x),
      3 => (0.0, x, c),
      4 => (x, 0.0, c),
      _ => (c, 0.0, x),
    };
    // Round to 8 bits, as the colour panel's sRGB output is stored ("#RRGGBB").
    double q(double t) => ((t + m).clamp(0.0, 1.0) * 255).round() / 255;
    return BBColor.srgb(q(r), q(g), q(b));
  }
}

class ColorPickerPanel extends StatefulWidget {
  const ColorPickerPanel({super.key, required this.title, required this.initial, required this.onChanged});
  final String title;
  final BBColor initial;
  final ValueChanged<BBColor> onChanged;

  @override
  State<ColorPickerPanel> createState() => _ColorPickerPanelState();
}

class _ColorPickerPanelState extends State<ColorPickerPanel> {
  late Hsv _hsv;

  @override
  void initState() {
    super.initState();
    final c = widget.initial.rgb;
    _hsv = Hsv.fromRgb(c.x, c.y, c.z);
  }

  void _set(Hsv v) {
    setState(() => _hsv = v);
    widget.onChanged(v.toColor());
  }

  void _wheel(Offset p, double radius) {
    final d = p - Offset(radius, radius);
    final s = (d.distance / radius).clamp(0.0, 1.0);
    var h = math.atan2(-d.dy, d.dx) / (2 * math.pi);
    if (h < 0) h += 1;
    _set(Hsv(h, s, _hsv.v <= 0.02 ? 1 : _hsv.v));
  }

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final media = MediaQuery.of(context);
    final color = _hsv.toColor();
    final wheel = math.min(240.0, media.size.width - 80);
    return Container(
      width: math.min(media.size.width, 440),
      padding: EdgeInsets.fromLTRB(20, 10, 20, 20 + media.padding.bottom),
      decoration: BoxDecoration(
        color: style.dark ? const Color(0xFF262626) : const Color(0xFFF5F5F5),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        boxShadow: const [BoxShadow(color: Color(0x44000000), blurRadius: 30)],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(
          child: Container(
            width: 36,
            height: 5,
            decoration: BoxDecoration(color: style.tertiaryLabel, borderRadius: BorderRadius.circular(2.5)),
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: Text(widget.title, style: style.text(13, weight: FontWeight.w700))),
          MacButton(Texts.done, onPressed: () => Navigator.of(context).pop()),
        ]),
        const SizedBox(height: 14),
        Center(
          child: Semantics(
            label: 'Hue and saturation',
            value: color.hexString,
            child: GestureDetector(
              onPanDown: (d) => _wheel(d.localPosition, wheel / 2),
              onPanUpdate: (d) => _wheel(d.localPosition, wheel / 2),
              child: CustomPaint(size: Size.square(wheel), painter: _WheelPainter(_hsv)),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(children: [
          Text('Brightness', style: style.text(11, weight: FontWeight.w500, color: style.secondaryLabel)),
          const SizedBox(width: 12),
          Expanded(
            child: MacSlider(
              value: _hsv.v,
              min: 0,
              max: 1,
              semanticLabel: 'Brightness',
              onChanged: (v) => _set(Hsv(_hsv.h, _hsv.s, v)),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Container(
            width: 44,
            height: 24,
            decoration: BoxDecoration(
              color: bbColor(color),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: const Color(0x26000000), width: 0.5),
            ),
          ),
          const SizedBox(width: 10),
          Text(color.hexString, style: style.text(13, color: style.secondaryLabel, mono: true)),
        ]),
      ]),
    );
  }
}

class _WheelPainter extends CustomPainter {
  _WheelPainter(this.hsv);
  final Hsv hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final c = Offset(r, r);
    final rect = Rect.fromCircle(center: c, radius: r);
    // Hue around (counter-clockwise from red at 3 o'clock, like the colour panel), white centre.
    final hues = [for (var i = 0; i <= 6; i++) bbColor(Hsv(1 - i / 6, 1, 1).toColor())];
    canvas.drawCircle(c, r, Paint()..shader = SweepGradient(colors: hues).createShader(rect));
    canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = const RadialGradient(colors: [Color(0xFFFFFFFF), Color(0x00FFFFFF)]).createShader(rect));
    canvas.drawCircle(c, r, Paint()..color = Color.fromRGBO(0, 0, 0, 1 - hsv.v));
    final a = hsv.h * 2 * math.pi;
    final p = c + Offset(math.cos(a), -math.sin(a)) * (hsv.s * r);
    canvas.drawCircle(p, 7, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..color = const Color(0xFFFFFFFF));
    canvas.drawCircle(p, 8.5, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..color = const Color(0x66000000));
  }

  @override
  bool shouldRepaint(_WheelPainter old) => old.hsv.h != hsv.h || old.hsv.s != hsv.s || old.hsv.v != hsv.v;
}
