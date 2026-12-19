// Port of Sources/Theme.swift: a portable BeatBorder look (.beatborder.json). Only appearance and
// beat-feel values travel. Encodes byte for byte like the Mac's JSONEncoder with
// [.prettyPrinted, .sortedKeys] and decodes as strictly as its JSONDecoder, so files move freely
// between the Mac, Windows, Linux and phones.

import 'dart:convert';

import 'color_science.dart';
import 'settings.dart';

/// Thrown when a theme file isn't a valid BeatBorder theme.
class ThemeFormatException implements Exception {
  const ThemeFormatException(this.message);

  final String message;

  @override
  String toString() => 'ThemeFormatException: $message';
}

/// The alert the Mac shows when an import fails (title and message).
class ThemeImportError implements Exception {
  const ThemeImportError(this.title, this.message);

  final String title;
  final String message;

  @override
  String toString() => '$title: $message';
}

class BeatBorderTheme {
  BeatBorderTheme();

  /// The current settings as a theme.
  BeatBorderTheme.fromSettings(Settings settings, {this.name = 'My BeatBorder'}) {
    mode = settings.mode.rawValue;
    colorSource = settings.colorSource.rawValue;
    colorStyle = settings.colorStyle.rawValue;
    intensity = settings.intensity;
    thickness = settings.thickness;
    sensitivity = settings.sensitivity;
    quality = settings.quality.rawValue;
    frameRateLimit = settings.frameRateLimit.rawValue;
    resolution = settings.resolution.rawValue;
    equalizer = settings.equalizer;
    movingLights = settings.movingLights;
    reduceFlashing = settings.reduceFlashing;
    whiteCoverAccents = settings.whiteCoverAccents;
    syncOffset = settings.syncOffset;
    customA = settings.customA.encodedString;
    customB = settings.customB.encodedString;
    hdr = settings.hdr;
  }

  /// The theme version this build understands.
  static const supportedVersion = 1;

  int version = 1;
  String name = 'My BeatBorder';
  String mode = AnimationMode.musicSync.rawValue;
  String colorSource = ColorSource.album.rawValue;
  String colorStyle = ColorStyle.vibrant.rawValue;
  double intensity = 0.85;
  double thickness = 60.0;
  double sensitivity = 0.6;
  String quality = Quality.extreme.rawValue;
  String? frameRateLimit;
  String? resolution;
  bool equalizer = true;
  bool movingLights = true;
  bool reduceFlashing = false;
  bool whiteCoverAccents = false;
  double syncOffset = 0.0;
  String customA = '#FF3CAC';
  String customB = '#2B86C5';
  bool? hdr;

  /// Applies the theme, clamping values so a hand-edited file cannot make the light unusable.
  void apply(Settings settings) {
    final m = AnimationMode.fromRaw(mode);
    if (m != null) settings.mode = m;
    final src = ColorSource.fromRaw(colorSource);
    if (src != null) settings.colorSource = src;
    final style = ColorStyle.fromRaw(colorStyle);
    if (style != null) settings.colorStyle = style;
    final q = Quality.fromRaw(quality);
    if (q != null) settings.quality = q;
    final f = frameRateLimit == null ? null : FrameRateLimit.fromRaw(frameRateLimit!);
    if (f != null) settings.frameRateLimit = f;
    final r = resolution == null ? null : RenderResolution.fromRaw(resolution!);
    if (r != null) settings.resolution = r;
    settings.intensity = _clamp(intensity, 0.2, 1.5);
    settings.thickness = _clamp(thickness, 20, 500);
    settings.sensitivity = _clamp(sensitivity, 0, 1);
    settings.syncOffset = _clamp(syncOffset, -100, 300);
    settings.equalizer = equalizer;
    settings.movingLights = movingLights;
    settings.reduceFlashing = reduceFlashing;
    settings.whiteCoverAccents = whiteCoverAccents;
    final a = BBColor.fromEncoded(customA);
    if (a != null) settings.customA = a;
    final b = BBColor.fromEncoded(customB);
    if (b != null) settings.customB = b;
    if (hdr != null) settings.hdr = hdr!;
  }

  static double _clamp(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);

  Map<String, Object> toJson() => {
        'version': version,
        'name': name,
        'mode': mode,
        'colorSource': colorSource,
        'colorStyle': colorStyle,
        'intensity': intensity,
        'thickness': thickness,
        'sensitivity': sensitivity,
        'quality': quality,
        'frameRateLimit': ?frameRateLimit,
        'resolution': ?resolution,
        'equalizer': equalizer,
        'movingLights': movingLights,
        'reduceFlashing': reduceFlashing,
        'whiteCoverAccents': whiteCoverAccents,
        'syncOffset': syncOffset,
        'customA': customA,
        'customB': customB,
        'hdr': ?hdr,
      };

  /// The file's text, exactly as the Mac writes it.
  String encode() {
    final map = toJson();
    final keys = map.keys.toList()..sort();
    final b = StringBuffer('{\n');
    for (var i = 0; i < keys.length; i++) {
      b.write('  ${_quote(keys[i])} : ${_value(map[keys[i]]!)}');
      b.write(i == keys.length - 1 ? '\n' : ',\n');
    }
    b.write('}');
    return b.toString();
  }

  static String _value(Object v) {
    if (v is String) return _quote(v);
    if (v is bool) return v ? 'true' : 'false';
    if (v is int) return '$v';
    final d = v as double;
    if (d == d.truncateToDouble() && d.abs() < 1e15) return d.toInt().toString();
    return d.toString();
  }

  static String _quote(String s) {
    final b = StringBuffer('"');
    for (final r in s.runes) {
      switch (r) {
        case 0x22:
          b.write(r'\"');
        case 0x5C:
          b.write(r'\\');
        case 0x2F:
          b.write(r'\/');
        case 0x0A:
          b.write(r'\n');
        case 0x0D:
          b.write(r'\r');
        case 0x09:
          b.write(r'\t');
        case 0x08:
          b.write(r'\b');
        case 0x0C:
          b.write(r'\f');
        default:
          if (r < 0x20) {
            b.write('\\u${r.toRadixString(16).padLeft(4, '0')}');
          } else {
            b.writeCharCode(r);
          }
      }
    }
    b.write('"');
    return b.toString();
  }

  /// Decodes a theme as strictly as the Mac's JSONDecoder: every non-optional key must be there
  /// with the right type (unknown keys are ignored). Throws [ThemeFormatException].
  static BeatBorderTheme decode(String text) {
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (e) {
      throw ThemeFormatException('The data isn\u2019t valid JSON (${e.message}).');
    }
    if (decoded is! Map<String, dynamic>) throw const ThemeFormatException('The theme is not a JSON object.');
    final root = decoded;
    final t = BeatBorderTheme();
    T req<T>(String key, T? Function(Object?) cast) {
      if (!root.containsKey(key) || root[key] == null) throw ThemeFormatException('Missing value for "$key".');
      final v = cast(root[key]);
      if (v == null) throw ThemeFormatException('Wrong type for "$key".');
      return v;
    }

    T? opt<T>(String key, T? Function(Object?) cast) {
      if (!root.containsKey(key) || root[key] == null) return null;
      final v = cast(root[key]);
      if (v == null) throw ThemeFormatException('Wrong type for "$key".');
      return v;
    }

    String? str(Object? v) => v is String ? v : null;
    double? dbl(Object? v) => v is num ? v.toDouble() : null;
    bool? boo(Object? v) => v is bool ? v : null;
    int? integer(Object? v) => v is int ? v : null;

    t.version = req('version', integer);
    t.name = req('name', str);
    t.mode = req('mode', str);
    t.colorSource = req('colorSource', str);
    t.colorStyle = req('colorStyle', str);
    t.intensity = req('intensity', dbl);
    t.thickness = req('thickness', dbl);
    t.sensitivity = req('sensitivity', dbl);
    t.quality = req('quality', str);
    t.frameRateLimit = opt('frameRateLimit', str);
    t.resolution = opt('resolution', str);
    t.equalizer = req('equalizer', boo);
    t.movingLights = req('movingLights', boo);
    t.reduceFlashing = req('reduceFlashing', boo);
    t.whiteCoverAccents = req('whiteCoverAccents', boo);
    t.syncOffset = req('syncOffset', dbl);
    t.customA = req('customA', str);
    t.customB = req('customB', str);
    t.hdr = opt('hdr', boo);
    return t;
  }

  /// `ThemeIO.importTheme`: the theme in a file's text, or the Mac's error alert.
  static BeatBorderTheme importText(String text) {
    final BeatBorderTheme theme;
    try {
      theme = decode(text);
    } on ThemeFormatException catch (e) {
      throw ThemeImportError("Couldn't read that theme",
          'Choose a .beatborder.json file exported from BeatBorder.\n\n${e.message}');
    }
    if (theme.version != supportedVersion) {
      throw ThemeImportError('This theme needs a newer BeatBorder',
          'The file uses theme version ${theme.version}; this build understands version $supportedVersion.');
    }
    return theme;
  }

  /// The export file name for a theme called [themeName].
  static String fileName(String themeName) => '${safeName(themeName)}.beatborder.json';

  /// `/` and `:` become `-`; an empty name becomes "BeatBorder Theme".
  static String safeName(String name) {
    final trimmed = name.trim();
    final safe = trimmed.replaceAll('/', '-').replaceAll(':', '-');
    return safe.isEmpty ? 'BeatBorder Theme' : safe;
  }
}
