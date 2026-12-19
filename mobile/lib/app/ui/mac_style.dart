// The Mac's look (macOS 26, AppKit/SwiftUI system colours and fonts) for the phone UI, in dark and
// light, measured from the Mac app's own windows rendered by tools/parity/macui.sh.

import 'package:flutter/widgets.dart';

/// Colours and type, resolved for one appearance.
@immutable
class MacStyle {
  const MacStyle._({
    required this.dark,
    required this.fontFamily,
    required this.variableFont,
    required this.windowBackground,
    required this.groupFill,
    required this.separator,
    required this.label,
    required this.secondaryLabel,
    required this.tertiaryLabel,
    required this.quaternaryFill,
    required this.controlFill,
    required this.controlFillDisabled,
    required this.controlSelected,
    required this.sliderFilled,
    required this.accent,
    required this.link,
    required this.orange,
    required this.green,
    required this.menuBackground,
  });

  /// [fontFamily]: null uses the platform's system font (Roboto on Android); iOS passes
  /// `CupertinoSystemText` (SF Pro); tests load SF Pro from macOS. [variableFont]: the family is a
  /// variable font whose weight and optical size must be set as variations (SFNS.ttf in tests).
  factory MacStyle({required bool dark, String? fontFamily, bool variableFont = false}) {
    // Grey levels over the group fill, as macOS composites its translucent label and fill colours.
    Color w(double a) => Color.fromRGBO(255, 255, 255, a);
    Color b(double a) => Color.fromRGBO(0, 0, 0, a);
    return dark
        ? MacStyle._(
            dark: true,
            fontFamily: fontFamily,
            variableFont: variableFont,
            windowBackground: const Color(0xFF1E1E1E),
            groupFill: w(0.03),
            separator: w(0.05),
            label: w(0.85),
            secondaryLabel: w(0.55),
            tertiaryLabel: w(0.25),
            quaternaryFill: w(0.1),
            controlFill: w(0.08),
            controlFillDisabled: w(0.037),
            controlSelected: w(0.2),
            sliderFilled: w(0.23),
            accent: const Color(0xFF0A84FF),
            link: const Color(0xFF5A9AF8),
            orange: const Color(0xFFFF9F0A),
            green: const Color(0xFF32D74B),
            menuBackground: const Color(0xF2282828),
          )
        : MacStyle._(
            dark: false,
            fontFamily: fontFamily,
            variableFont: variableFont,
            windowBackground: const Color(0xFFFFFFFF),
            groupFill: b(0.03),
            separator: b(0.05),
            label: b(0.85),
            secondaryLabel: b(0.5),
            tertiaryLabel: b(0.26),
            quaternaryFill: b(0.1),
            controlFill: b(0.077),
            controlFillDisabled: b(0.04),
            controlSelected: b(0.19),
            sliderFilled: b(0.227),
            accent: const Color(0xFF007AFF),
            link: const Color(0xFF2B66D3),
            orange: const Color(0xFFFF9500),
            green: const Color(0xFF28CD41),
            menuBackground: const Color(0xF5F6F6F6),
          );
  }

  final bool dark;
  final String? fontFamily;
  final bool variableFont;
  final Color windowBackground;
  final Color groupFill;
  final Color separator;
  final Color label;
  final Color secondaryLabel;
  final Color tertiaryLabel;
  final Color quaternaryFill;
  final Color controlFill;
  final Color controlFillDisabled;
  final Color controlSelected;
  final Color sliderFilled;
  final Color accent;
  final Color link;
  final Color orange;
  final Color green;
  final Color menuBackground;

  /// A system-font style. [size] in points; SwiftUI's macOS sizes: body 13, callout 12,
  /// subheadline 11, caption 10, headline 13 bold, title 22, large title 26.
  TextStyle text(double size, {FontWeight weight = FontWeight.w400, Color? color, double? height, bool mono = false}) {
    return TextStyle(
      // iOS: SF Pro Text below 20 pt, SF Pro Display from 20 pt (CoreText's optical sizes).
      fontFamily: fontFamily == 'CupertinoSystemText' && size >= 20 ? 'CupertinoSystemDisplay' : fontFamily,
      fontSize: size,
      fontWeight: weight,
      color: color ?? label,
      height: height ?? _lineHeight(size),
      leadingDistribution: TextLeadingDistribution.even,
      letterSpacing: _tracking(size),
      fontFeatures: mono ? const [FontFeature.tabularFigures()] : null,
      fontVariations: variableFont
          ? [FontVariation('wght', weight.value.toDouble()), FontVariation('opsz', size.clamp(6, 96).toDouble())]
          : null,
    );
  }

  /// macOS's line heights for its text sizes (body 13/16, callout 12/15, subheadline 11/14,
  /// caption 10/13), which SwiftUI uses for wrapped text; others keep the font's own.
  static double? _lineHeight(double size) => switch (size) {
        10 => 1.3,
        11 => 14 / 11,
        12 => 15 / 12,
        13 => 16 / 13,
        _ => null,
      };

  /// SF Pro's tracking (CoreText applies it automatically; Flutter's text engine doesn't, which is
  /// why Cupertino's own styles set letterSpacing). Values from Apple's SF Pro tracking table, in points.
  double? _tracking(double size) {
    // SF only (the variable SF Pro of the tests, or iOS's system font); Roboto has its own spacing.
    if (!variableFont && !(fontFamily?.startsWith('CupertinoSystem') ?? false)) return null;
    return switch (size) {
      10 => 0.12,
      11 => 0.06,
      12 => 0.0,
      13 => -0.08,
      15 => -0.23,
      17 => -0.43,
      26 => 0.07,
      _ => null,
    };
  }

  TextStyle get body => text(13);
  TextStyle get caption => text(10, color: secondaryLabel);
  TextStyle get headline => text(13, weight: FontWeight.w700);
}

/// Provides the [MacStyle] for the current appearance.
class MacTheme extends InheritedWidget {
  const MacTheme({super.key, required this.style, required super.child});

  final MacStyle style;

  static MacStyle of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<MacTheme>()!.style;

  @override
  bool updateShouldNotify(MacTheme old) =>
      old.style.dark != style.dark || old.style.fontFamily != style.fontFamily || old.style.variableFont != style.variableFont;
}
