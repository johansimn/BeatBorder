// The Mac's controls and grouped-form layout (SwiftUI `Form` with `.formStyle(.grouped)` on
// macOS 26), drawn in Dart so the phone app looks like the Mac's windows: switches, sliders,
// pop-up buttons, segmented pickers, radio groups, push buttons, swatches and colour wells.
// Metrics in points, measured from the Mac's own windows (tools/parity/macui.sh). Controls keep
// the Mac's size; their touch targets cover the whole row, so they are easy to hit on a phone.

import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/color_science.dart';
import 'mac_style.dart';

Color bbColor(BBColor c) {
  final v = c.rgb;
  return Color.from(alpha: 1, red: v.x, green: v.y, blue: v.z);
}

// MARK: Form layout

/// Row heights of the Mac's grouped form, in points.
abstract final class FormMetrics {
  static const sideMargin = 20.0; // window edge to group box
  static const rowInset = 10.0; // group box edge to row content
  static const groupRadius = 12.0;
  static const toggleRow = 36.5;
  static const popUpRow = 37.25; // placed on the pixel grid like AppKit's, so 37 or 37.5
  static const sliderRow = 36.0;
  static const textRow = 36.0;
  static const buttonsRow = 44.0;
  static const radioItem = 36.5;

  /// Window top to the first section header's text; group box bottom to the next header.
  static const topPadding = 20.0;
  static const headerToBox = 26.0;
  static const boxToNextHeader = 30.0;

}

/// The scrolling grouped form (Settings).
class MacForm extends StatelessWidget {
  const MacForm({super.key, required this.children, this.controller, this.padding});

  final List<Widget> children;
  final ScrollController? controller;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return ColoredBox(
      color: style.windowBackground,
      child: ListView(
        controller: controller,
        padding: padding ?? const EdgeInsets.fromLTRB(0, FormMetrics.topPadding, 0, 39),
        children: children,
      ),
    );
  }
}

/// One `Section` of the form: an optional bold header, the group box with its rows separated by
/// inset hairlines, and an optional caption footer.
class MacSection extends StatelessWidget {
  const MacSection({super.key, this.header, required this.rows, this.footer, this.first = false, this.extraTop = 0});

  final String? header;
  final List<Widget> rows;
  final String? footer;

  /// The first section sits [FormMetrics.topPadding] below the top instead of after a box.
  final bool first;
  final double extraTop;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final visible = rows;
    final children = <Widget>[];
    for (var i = 0; i < visible.length; i++) {
      if (i > 0) {
        children.add(Padding(
          padding: const EdgeInsets.symmetric(horizontal: FormMetrics.rowInset),
          child: SizedBox(height: 1, child: ColoredBox(color: style.separator)),
        ));
      }
      children.add(visible[i]);
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
          FormMetrics.sideMargin, (first ? 0 : FormMetrics.boxToNextHeader) + extraTop, FormMetrics.sideMargin, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null)
            SizedBox(
              height: FormMetrics.headerToBox,
              child: Padding(
                padding: const EdgeInsets.only(left: FormMetrics.rowInset),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Semantics(header: true, child: Text(header!, style: style.headline)),
                ),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: style.groupFill,
              borderRadius: BorderRadius.circular(FormMetrics.groupRadius),
            ),
            child: PixelSnappedColumn(children: children),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(FormMetrics.rowInset, 8.5, FormMetrics.rowInset, 0),
              child: Text(footer!, style: style.text(10, color: style.secondaryLabel, height: 1.3)),
            ),
        ],
      ),
    );
  }
}

/// A row: a label on the left, a control on the right, an optional caption under the label (a
/// disabled feature's reason). The whole row is the touch target when [onTap] is set.
class MacRow extends StatelessWidget {
  const MacRow({
    super.key,
    required this.label,
    this.trailing,
    this.height = FormMetrics.toggleRow,
    this.enabled = true,
    this.caption,
    this.onTap,
    this.semanticsValue,
    this.semanticsToggled,
  });

  final String label;
  final Widget? trailing;
  final double height;
  final bool enabled;
  final String? caption;
  final VoidCallback? onTap;
  final String? semanticsValue;
  final bool? semanticsToggled;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final labelStyle = style.body.copyWith(color: enabled ? style.label : style.tertiaryLabel);
    Widget text = Text(label, style: labelStyle);
    if (caption != null) {
      text = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          text,
          const SizedBox(height: 2),
          Text(caption!, style: style.text(10, color: style.secondaryLabel, height: 1.3)),
        ],
      );
    }
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: FormMetrics.rowInset, vertical: caption == null ? 0 : 9),
        child: Row(
          children: [
            Expanded(child: text),
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
          ],
        ),
      ),
    );
    return Semantics(
      label: label,
      value: semanticsValue,
      toggled: semanticsToggled,
      enabled: enabled,
      button: onTap != null && semanticsToggled == null,
      excludeSemantics: true,
      onTap: enabled ? onTap : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: row,
      ),
    );
  }
}

/// A full-width text row (captions, notes, status lines).
class MacTextRow extends StatelessWidget {
  const MacTextRow(this.text, {super.key, this.caption = true, this.trailing, this.color});

  final String text;
  final bool caption;
  final Widget? trailing;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final ts = caption
        ? style.text(10, color: color ?? style.secondaryLabel, height: 1.3)
        : style.body.copyWith(color: color ?? style.secondaryLabel);
    return ConstrainedBox(
      // 10 pt padding around 13 pt lines of caption: 46 pt for two lines, at least [FormMetrics.textRow].
      constraints: const BoxConstraints(minHeight: FormMetrics.textRow),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: FormMetrics.rowInset, vertical: 10),
        child: Row(
          children: [
            Expanded(child: Text(text, style: ts)),
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
          ],
        ),
      ),
    );
  }
}

/// A full-width column that puts each child's top, and its own bottom, on the device pixel grid
/// (rounding the running total, as AppKit does), so rows of fractional heights keep sharp edges and
/// add up the way the Mac's do.
class PixelSnappedColumn extends MultiChildRenderObjectWidget {
  const PixelSnappedColumn({super.key, super.children});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderPixelSnappedColumn(MediaQuery.maybeDevicePixelRatioOf(context) ?? 2);

  @override
  void updateRenderObject(BuildContext context, RenderPixelSnappedColumn renderObject) =>
      renderObject.devicePixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2;
}

class _SnappedParentData extends ContainerBoxParentData<RenderBox> {}

class RenderPixelSnappedColumn extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _SnappedParentData>, RenderBoxContainerDefaultsMixin<RenderBox, _SnappedParentData> {
  RenderPixelSnappedColumn(this._dpr);

  double _dpr;
  set devicePixelRatio(double v) {
    if (v == _dpr) return;
    _dpr = v;
    markNeedsLayout();
  }

  double _snap(double v) => (v * _dpr).round() / _dpr;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SnappedParentData) child.parentData = _SnappedParentData();
  }

  @override
  void performLayout() {
    var y = 0.0;
    for (var c = firstChild; c != null; c = childAfter(c)) {
      c.layout(BoxConstraints.tightFor(width: constraints.maxWidth), parentUsesSize: true);
      (c.parentData! as _SnappedParentData).offset = Offset(0, _snap(y));
      y += c.size.height;
    }
    size = constraints.constrain(Size(constraints.maxWidth, _snap(y)));
  }

  double _sum(double Function(RenderBox) f) {
    var h = 0.0;
    for (var c = firstChild; c != null; c = childAfter(c)) {
      h += f(c);
    }
    return h;
  }

  @override
  double computeMinIntrinsicHeight(double width) => _snap(_sum((c) => c.getMinIntrinsicHeight(width)));
  @override
  double computeMaxIntrinsicHeight(double width) => _snap(_sum((c) => c.getMaxIntrinsicHeight(width)));

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// Takes touches in at least a [minSize] square around its child without taking more room: Mac
/// controls are small (a 16 pt switch, 24 pt buttons) and fingers are not. The parent must contain
/// the point for it to arrive, so the area grows only within the row.
class TouchTarget extends SingleChildRenderObjectWidget {
  const TouchTarget({super.key, this.minSize = 44, super.child});

  final double minSize;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderTouchTarget(minSize);

  @override
  void updateRenderObject(BuildContext context, RenderTouchTarget renderObject) => renderObject.minSize = minSize;
}

class RenderTouchTarget extends RenderProxyBox {
  RenderTouchTarget(this.minSize);

  double minSize;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final dx = math.max(0.0, (minSize - size.width) / 2), dy = math.max(0.0, (minSize - size.height) / 2);
    final area = Rect.fromLTRB(-dx, -dy, size.width + dx, size.height + dy);
    if (!area.contains(position)) return false;
    // Inside the child, as far as it is concerned: the gesture recognisers follow the pointer itself.
    final inside = Offset(position.dx.clamp(0.0, size.width), position.dy.clamp(0.0, size.height));
    final c = child;
    if (c != null && c.hitTest(result, position: inside)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}

// MARK: Switch

/// The macOS 26 switch: a 36 x 16 pt capsule with a 20 x 13 pt capsule knob in forms; the
/// regular size ([large], the welcome window's) is 54 x 24 with a 32 x 20 knob.
class MacSwitch extends StatelessWidget {
  const MacSwitch({super.key, required this.value, this.onChanged, this.enabled = true, this.large = false});

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final knob = style.dark ? const Color(0xFFE3E3E3) : const Color(0xFFFFFFFF);
    final size = large ? const Size(54, 24) : const Size(36, 16);
    final s = Opacity(
      opacity: enabled ? 1 : 0.4,
      child: SizedBox.fromSize(
        size: size,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: value ? 1 : 0),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          builder: (context, t, _) => CustomPaint(
            painter: _SwitchPainter(t, Color.lerp(style.quaternaryFill, style.accent, t)!, knob, style.dark,
                knobSize: large ? const Size(32, 20) : const Size(20, 13), inset: large ? 2 : 1.5),
          ),
        ),
      ),
    );
    if (onChanged == null) return s;
    return Semantics(
      container: true,
      toggled: value,
      enabled: enabled,
      child: GestureDetector(onTap: enabled ? () => onChanged!(!value) : null, child: TouchTarget(child: s)),
    );
  }
}

class _SwitchPainter extends CustomPainter {
  _SwitchPainter(this.t, this.track, this.knob, this.dark, {required this.knobSize, required this.inset});
  final double t;
  final Color track, knob;
  final bool dark;
  final Size knobSize;
  final double inset;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, r), Paint()..color = track);
    final kw = knobSize.width, kh = knobSize.height;
    final x = inset + (size.width - kw - 2 * inset) * t;
    final knobRect = Rect.fromLTWH(x, (size.height - kh) / 2, kw, kh);
    final rr = RRect.fromRectAndRadius(knobRect, Radius.circular(kh / 2));
    canvas.drawRRect(rr.shift(const Offset(0, 0.5)),
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, dark ? 0.35 : 0.18)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.8));
    canvas.drawRRect(rr, Paint()..color = knob);
  }

  @override
  bool shouldRepaint(_SwitchPainter old) => old.t != t || old.track != track || old.knob != knob || old.knobSize != knobSize;
}

/// A form row with a switch; tapping anywhere on the row toggles it.
class MacToggleRow extends StatelessWidget {
  const MacToggleRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.caption,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;
  final String? caption;

  @override
  Widget build(BuildContext context) => MacRow(
        label: label,
        enabled: enabled,
        caption: caption,
        semanticsToggled: value,
        onTap: () => onChanged(!value),
        trailing: MacSwitch(value: value, enabled: enabled),
      );
}

// MARK: Slider

/// The Mac's slider: a 6 pt track, filled up to the knob, and a 20 x 16 pt capsule knob. Drag
/// anywhere on it (its touch area is the whole row height).
class MacSlider extends StatefulWidget {
  const MacSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.enabled = true,
    this.semanticLabel,
    this.format,
  });

  final double value, min, max;
  final ValueChanged<double> onChanged;
  final bool enabled;
  final String? semanticLabel;

  /// The value as read out (VoiceOver / TalkBack); a percentage when null.
  final String Function(double)? format;

  @override
  State<MacSlider> createState() => _MacSliderState();
}

class _MacSliderState extends State<MacSlider> {
  static const knob = Size(20, 16);

  void _set(double dx, double width) {
    final travel = math.max(width - knob.width, 1);
    final f = ((dx - knob.width / 2) / travel).clamp(0.0, 1.0);
    widget.onChanged(widget.min + f * (widget.max - widget.min));
  }

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final span = widget.max - widget.min;
    final f = span <= 0 ? 0.0 : ((widget.value - widget.min) / span).clamp(0.0, 1.0);
    // Accessibility steps of a twentieth of the range (the Mac's accessibilityAdjustableAction).
    final step = span / 20;
    final up = math.min(widget.value + step, widget.max), down = math.max(widget.value - step, widget.min);
    String fmt(double v) => widget.format?.call(v) ?? '${(span <= 0 ? 0 : (v - widget.min) / span * 100).round()} %';
    return Semantics(
      container: true,
      slider: true,
      label: widget.semanticLabel,
      value: fmt(widget.value),
      increasedValue: fmt(up),
      decreasedValue: fmt(down),
      enabled: widget.enabled,
      onIncrease: widget.enabled ? () => widget.onChanged(up) : null,
      onDecrease: widget.enabled ? () => widget.onChanged(down) : null,
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.enabled ? (d) => _set(d.localPosition.dx, w) : null,
          onHorizontalDragStart: widget.enabled ? (d) => _set(d.localPosition.dx, w) : null,
          onHorizontalDragUpdate: widget.enabled ? (d) => _set(d.localPosition.dx, w) : null,
          child: SizedBox(
            height: 32,
            width: w,
            child: Opacity(
              opacity: widget.enabled ? 1 : 0.45,
              child: CustomPaint(painter: _SliderPainter(f, style)),
            ),
          ),
        );
      }),
    );
  }
}

class _SliderPainter extends CustomPainter {
  _SliderPainter(this.f, this.style);
  final double f;
  final MacStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    const th = 6.0, kw = 20.0, kh = 16.0;
    final cy = size.height / 2;
    final track = Rect.fromLTWH(0, cy - th / 2, size.width, th);
    canvas.drawRRect(RRect.fromRectAndRadius(track, const Radius.circular(th / 2)), Paint()..color = style.quaternaryFill);
    final kx = kw / 2 + (size.width - kw) * f;
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(0, cy - th / 2, kx, cy + th / 2), const Radius.circular(th / 2)),
        Paint()..color = style.sliderFilled);
    final knob = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(kx, cy), width: kw, height: kh), const Radius.circular(kh / 2));
    canvas.drawRRect(knob.shift(const Offset(0, 1)),
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, style.dark ? 0.4 : 0.2)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2));
    canvas.drawRRect(knob, Paint()..color = style.dark ? const Color(0xFFDFDFDF) : const Color(0xFFFFFFFF));
    if (!style.dark) {
      canvas.drawRRect(knob, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5
        ..color = const Color(0x1F000000));
    }
  }

  @override
  bool shouldRepaint(_SliderPainter old) => old.f != f || old.style != style;
}

/// `LabeledSlider`: the label left; slider and its value (at least 64 pt, right-aligned) right.
class MacSliderRow extends StatelessWidget {
  const MacSliderRow({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
    this.enabled = true,
    this.height = FormMetrics.sliderRow,
  });

  final String label;
  final double value, min, max;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
  final bool enabled;
  final double height;

  /// Where LabeledContent's content starts, as a share of the row's content width.
  static const contentStart = 0.45;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final text = format(value);
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: FormMetrics.rowInset),
        child: LayoutBuilder(builder: (context, c) {
          final start = c.maxWidth * contentStart;
          return Row(children: [
            SizedBox(width: start, child: Text(label, style: style.body, maxLines: 1, overflow: TextOverflow.ellipsis)),
            Expanded(
              child: MacSlider(
                value: value,
                min: min,
                max: max,
                onChanged: onChanged,
                enabled: enabled,
                semanticLabel: label,
                format: format,
              ),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 64),
              child: Text(text, textAlign: TextAlign.right, style: style.text(13, color: style.secondaryLabel, mono: true)),
            ),
          ]);
        }),
      ),
    );
  }
}

// MARK: Pop-up button

/// The chevron.up.chevron.down in a 20 pt circle that marks a form's pop-up picker.
class MacPopUpIndicator extends StatelessWidget {
  const MacPopUpIndicator({super.key, this.enabled = true});
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return SizedBox(
      width: 20,
      height: 20,
      child: CustomPaint(painter: _ChevronsPainter(style.controlFill, enabled ? style.label : style.tertiaryLabel)),
    );
  }
}

class _ChevronsPainter extends CustomPainter {
  _ChevronsPainter(this.fill, this.color);
  final Color fill, color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    canvas.drawCircle(c, size.width / 2, Paint()..color = fill);
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    const hw = 3.4, h = 2.6, gap = 1.6;
    canvas.drawPath(
        Path()
          ..moveTo(c.dx - hw, c.dy - gap)
          ..lineTo(c.dx, c.dy - gap - h)
          ..lineTo(c.dx + hw, c.dy - gap),
        p);
    canvas.drawPath(
        Path()
          ..moveTo(c.dx - hw, c.dy + gap)
          ..lineTo(c.dx, c.dy + gap + h)
          ..lineTo(c.dx + hw, c.dy + gap),
        p);
  }

  @override
  bool shouldRepaint(_ChevronsPainter old) => old.fill != fill || old.color != color;
}

/// One choice in a pop-up or menu.
class MacChoice<T> {
  const MacChoice(this.value, this.title, {this.subtitle, this.swatch});
  final T value;
  final String title;
  final String? subtitle;
  final List<BBColor>? swatch;
}

/// A form row with a pop-up picker (`Picker` in a grouped `Form`): the current choice and the
/// chevrons on the right; tapping the row opens the menu.
class MacPopUpRow<T> extends StatelessWidget {
  const MacPopUpRow({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.onChanged,
    this.enabled = true,
    this.caption,
    this.displayTitle,
  });

  final String label;
  final T value;
  final List<MacChoice<T>> choices;
  final ValueChanged<T> onChanged;
  final bool enabled;
  final String? caption;

  /// Shown instead of the selected choice's title (a disabled row's effective value).
  final String? displayTitle;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final selected = choices.where((c) => c.value == value).firstOrNull;
    final title = displayTitle ?? selected?.title ?? '';
    return Builder(builder: (rowContext) {
      return MacRow(
        label: label,
        enabled: enabled,
        caption: caption,
        height: FormMetrics.popUpRow,
        semanticsValue: title,
        onTap: () async {
          final box = rowContext.findRenderObject() as RenderBox?;
          final anchor = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
          final picked = await showMacMenu<T>(rowContext, choices: choices, selected: value, anchor: anchor);
          if (picked != null) onChanged(picked);
        },
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (selected?.swatch != null && displayTitle == null) ...[Swatch(colors: selected!.swatch!), const SizedBox(width: 8)],
          Text(title, style: style.body.copyWith(color: enabled ? style.label : style.tertiaryLabel)),
          const SizedBox(width: 12),
          MacPopUpIndicator(enabled: enabled),
          const SizedBox(width: 3.5),
        ]),
      );
    });
  }
}

// MARK: Menus

/// Shows a Mac-style menu of [choices] (a pop-up menu, check mark on the selected one) near
/// [anchor] (global rect) and returns the picked value.
Future<T?> showMacMenu<T>(BuildContext context,
    {required List<MacChoice<T>> choices, T? selected, Rect? anchor}) {
  final style = MacTheme.of(context);
  return Navigator.of(context).push<T>(_MenuRoute<T>(choices, selected, anchor, style));
}

class _MenuRoute<T> extends PopupRoute<T> {
  _MenuRoute(this.choices, this.selected, this.anchor, this.style);
  final List<MacChoice<T>> choices;
  final T? selected;
  final Rect? anchor;
  final MacStyle style;

  @override
  Color? get barrierColor => const Color(0x00000000);
  @override
  bool get barrierDismissible => true;
  @override
  String? get barrierLabel => 'Dismiss menu';
  @override
  Duration get transitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    const itemHeight = 32.0, subtitleHeight = 46.0, pad = 5.0;
    final hasSub = choices.any((c) => c.subtitle != null);
    final h = choices.length * (hasSub ? subtitleHeight : itemHeight) + 2 * pad;
    final width = math.min(screen.width - 32, hasSub ? 340.0 : 260.0);
    final a = anchor ?? Rect.fromCenter(center: screen.center(Offset.zero), width: 0, height: 0);
    final maxH = screen.height - media.padding.top - media.padding.bottom - 24;
    final height = math.min(h, maxH);
    // Like a macOS pop-up menu: the selected item over the button, kept on screen.
    final index = math.max(choices.indexWhere((c) => c.value == selected), 0);
    var top = a.center.dy - pad - (index + 0.5) * (hasSub ? subtitleHeight : itemHeight);
    top = top.clamp(media.padding.top + 12, screen.height - media.padding.bottom - 12 - height);
    final left = (a.right - width).clamp(16.0, screen.width - 16 - width);
    return MacTheme(
      style: style,
      child: FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: Stack(children: [
          Positioned(
            left: left,
            top: top,
            width: width,
            height: height,
            child: _MenuPanel(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: pad),
                children: [
                  for (final c in choices)
                    _MenuItem(
                      title: c.title,
                      subtitle: c.subtitle,
                      checked: c.value == selected,
                      leading: c.swatch == null ? null : Swatch(colors: c.swatch!),
                      height: hasSub ? subtitleHeight : itemHeight,
                      onTap: () => Navigator.of(context).pop(c.value),
                    ),
                ],
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The menu's rounded, shadowed panel.
class _MenuPanel extends StatelessWidget {
  const _MenuPanel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: style.menuBackground,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: style.dark ? const Color(0x26FFFFFF) : const Color(0x14000000), width: 0.5),
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: ClipRRect(borderRadius: BorderRadius.circular(12), child: child),
    );
  }
}

class _MenuItem extends StatefulWidget {
  const _MenuItem({required this.title, this.subtitle, this.checked = false, this.leading, required this.height, required this.onTap});
  final String title;
  final String? subtitle;
  final bool checked;
  final Widget? leading;
  final double height;
  final VoidCallback onTap;

  @override
  State<_MenuItem> createState() => _MenuItemState();
}

class _MenuItemState extends State<_MenuItem> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final fg = _down ? const Color(0xFFFFFFFF) : style.label;
    return Semantics(
      container: true,
      button: true,
      selected: widget.checked,
      label: widget.title,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTap: widget.onTap,
        child: Container(
          height: widget.height,
          margin: const EdgeInsets.symmetric(horizontal: 5),
          decoration: BoxDecoration(
            color: _down ? style.accent : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(children: [
            SizedBox(width: 24, child: widget.checked ? Icon(_checkmark, size: 12, color: fg) : null),
            if (widget.leading != null) ...[widget.leading!, const SizedBox(width: 8)],
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.title, style: style.body.copyWith(color: fg), maxLines: 1, overflow: TextOverflow.ellipsis),
                if (widget.subtitle != null)
                  Text(widget.subtitle!,
                      style: style.text(11, color: _down ? const Color(0xD9FFFFFF) : style.secondaryLabel),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
              ]),
            ),
            const SizedBox(width: 10),
          ]),
        ),
      ),
    );
  }
}

const _checkmark = CupertinoIcons.checkmark;

// MARK: Segmented control

/// `.pickerStyle(.segmented)`: equal segments in a 24 pt rounded track, the selected one raised.
class MacSegmented<T> extends StatelessWidget {
  const MacSegmented({super.key, required this.choices, required this.selected, required this.onChanged});

  final List<MacChoice<T>> choices;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return Container(
      height: 24,
      decoration: BoxDecoration(color: style.controlFill, borderRadius: BorderRadius.circular(7)),
      child: Row(children: [
        for (final c in choices)
          Expanded(
            child: Semantics(
              container: true,
              button: true,
              selected: c.value == selected,
              label: c.title,
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(c.value),
                child: Container(
                  margin: const EdgeInsets.all(0.5),
                  decoration: c.value == selected
                      ? BoxDecoration(color: style.controlSelected, borderRadius: BorderRadius.circular(6.5))
                      : null,
                  alignment: Alignment.center,
                  // A phone's narrow form shrinks a long title rather than cutting it.
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: FittedBox(fit: BoxFit.scaleDown, child: Text(c.title, style: style.body, maxLines: 1)),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

// MARK: Radio group

/// `.pickerStyle(.inline)` with a label: the label on top, then one radio button per choice with
/// its title and caption-sized subtitle.
class MacRadioGroup<T> extends StatelessWidget {
  const MacRadioGroup({super.key, required this.label, required this.choices, required this.selected, required this.onChanged});

  final String label;
  final List<MacChoice<T>> choices;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    // The Mac's radio group: the label, then each choice as its title (the button centred on its
    // first line) over a caption, 36.5 pt apart.
    final titleLine = _lineHeight(style.body);
    return Padding(
      padding: const EdgeInsets.fromLTRB(FormMetrics.rowInset, 10, FormMetrics.rowInset, 7.5),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(height: 20.5, child: Align(alignment: Alignment.topLeft, child: Text(label, style: style.body))),
        for (final c in choices)
          Semantics(
            inMutuallyExclusiveGroup: true,
            checked: c.value == selected,
            label: c.subtitle == null ? c.title : '${c.title}, ${c.subtitle}',
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(c.value),
              child: ConstrainedBox(
                // 36.5 pt per choice; more when a narrow screen wraps its caption.
                constraints: const BoxConstraints(minHeight: FormMetrics.radioItem),
                child: Padding(
                  padding: const EdgeInsets.only(top: 3.5, bottom: 2.5),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(height: titleLine, child: Center(child: MacRadio(selected: c.value == selected))),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(c.title, style: style.body),
                        if (c.subtitle != null) ...[
                          const SizedBox(height: 1.5),
                          Text(c.subtitle!, style: style.text(10, color: style.secondaryLabel)),
                        ],
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// The height of one line of [style] as laid out.
double _lineHeight(TextStyle style) {
  final p = TextPainter(text: TextSpan(text: 'Ag', style: style), textDirection: TextDirection.ltr)..layout();
  final h = p.height;
  p.dispose();
  return h;
}

/// A 16 pt radio button.
class MacRadio extends StatelessWidget {
  const MacRadio({super.key, required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return SizedBox(
      width: 16,
      height: 16,
      child: DecoratedBox(
        decoration: BoxDecoration(shape: BoxShape.circle, color: selected ? style.accent : style.quaternaryFill),
        child: selected
            ? Center(
                child: Container(
                    width: 6, height: 6, decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFFFFFFFF))))
            : null,
      ),
    );
  }
}

// MARK: Buttons

/// A bordered push button: 24 pt tall (regular) or 30 pt (large, capsule); [prominent] fills it with
/// the accent colour (the default button).
class MacButton extends StatefulWidget {
  const MacButton(this.title, {super.key, this.onPressed, this.large = false, this.prominent = false, this.semanticLabel});

  final String title;
  final VoidCallback? onPressed;
  final bool large;
  final bool prominent;
  final String? semanticLabel;

  @override
  State<MacButton> createState() => _MacButtonState();
}

class _MacButtonState extends State<MacButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    final enabled = widget.onPressed != null;
    var fill = enabled ? style.controlFill : style.controlFillDisabled;
    var fg = enabled ? style.label : style.tertiaryLabel;
    if (widget.prominent && enabled) {
      fill = style.accent;
      fg = const Color(0xFFFFFFFF);
    }
    if (_down) fill = Color.alphaBlend(style.dark ? const Color(0x22FFFFFF) : const Color(0x18000000), fill);
    final h = widget.large ? 28.0 : 24.0;
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: widget.semanticLabel ?? widget.title,
      excludeSemantics: true,
      onTap: widget.onPressed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onPressed,
        child: TouchTarget(
          child: Container(
            height: h,
            padding: EdgeInsets.symmetric(horizontal: widget.large ? 14 : 12),
            decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(widget.large ? h / 2 : 6.5)),
            alignment: Alignment.center,
            child: Text(widget.title, style: style.text(13, color: fg)),
          ),
        ),
      ),
    );
  }
}

/// A row of push buttons (8 pt apart).
class MacButtonsRow extends StatelessWidget {
  const MacButtonsRow({super.key, required this.buttons, this.height = FormMetrics.buttonsRow});
  final List<Widget> buttons;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: FormMetrics.rowInset),
          child: Row(children: [
            for (var i = 0; i < buttons.length; i++) ...[if (i > 0) const SizedBox(width: 8), buttons[i]],
          ]),
        ),
      );
}

/// A link-styled text button (the star prompt's "Dismiss").
class MacLinkButton extends StatelessWidget {
  const MacLinkButton(this.title, {super.key, required this.onPressed, this.size = 10});
  final String title;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return Semantics(
      container: true,
      button: true,
      label: title,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: TouchTarget(child: Text(title, style: style.text(size, color: style.link))),
      ),
    );
  }
}

// MARK: Swatches and colour wells

/// The 26 x 12 pt capsule gradient the Mac shows next to each colour source.
class Swatch extends StatelessWidget {
  const Swatch({super.key, required this.colors, this.width = 26, this.height = 12});
  final List<BBColor> colors;
  final double width, height;

  @override
  Widget build(BuildContext context) {
    final cs = [for (final c in colors.length == 1 ? [...colors, ...colors] : colors) bbColor(c)];
    return ExcludeSemantics(
      child: Container(
        width: width,
        height: height,
        decoration: ShapeDecoration(
          shape: StadiumBorder(side: BorderSide(color: const Color(0x26000000), width: 0.5, strokeAlign: BorderSide.strokeAlignInside)),
          gradient: cs.isEmpty ? null : LinearGradient(colors: cs),
        ),
      ),
    );
  }
}

/// SwiftUI's ColorPicker in a form: a rounded colour well.
class MacColorWell extends StatelessWidget {
  const MacColorWell({super.key, required this.color});
  final BBColor color;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return Container(
      width: 38,
      height: 22,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: style.controlFill, borderRadius: BorderRadius.circular(6)),
      child: DecoratedBox(
        decoration: BoxDecoration(color: bbColor(color), borderRadius: BorderRadius.circular(3.5)),
      ),
    );
  }
}

/// The disclosure arrow of a submenu.
class MacDisclosure extends StatelessWidget {
  const MacDisclosure({super.key, required this.open, this.color});
  final bool open;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final style = MacTheme.of(context);
    return AnimatedRotation(
      turns: open ? 0.25 : 0,
      duration: const Duration(milliseconds: 150),
      child: Icon(CupertinoIcons.chevron_right, size: 11, color: color ?? style.secondaryLabel),
    );
  }
}
