// Port of Sources/Settings.swift: every enum with its raw values, titles and per-mode constants,
// the per-frame RenderSettings snapshot, and the persisted Settings (UserDefaults on the Mac, an
// injected key-value store here) with the same keys, defaults and change notifications.

import 'dart:async';
import 'dart:convert';

import 'color_science.dart';

/// How the rim light moves.
enum AnimationMode {
  musicSync('musicSync', 'Music Sync', "Pulses with the beat of what's playing", 0.045, 0.035),
  constellation('constellation', 'Constellation', 'Stars link and twinkle around the rim with the beat', 0.075, 0.018),
  lumn('lumn', 'Lumn', 'Wide, soft album-color wash that swells to the beat', 0.40, 0.47),
  flow('flow', 'Flow', 'Colors drift around the screen', 0.07, 0.06),
  idle('idle', 'Calm', 'Slow, gentle breathing', 0.02, 0.012),
  still('still', 'Still', 'A steady glow', 0, 0);

  const AnimationMode(this.rawValue, this.title, this.subtitle, this.travelSpeed, this.flowSpeed);

  final String rawValue;
  final String title;
  final String subtitle;

  /// Laps per second of the travelling lights.
  final double travelSpeed;

  /// Revolutions of the colour gradient around the screen per second.
  final double flowSpeed;

  /// Modes that listen to the music for beats (and need audio access).
  bool get needsBeat => this == musicSync || this == constellation || this == lumn;

  static AnimationMode? fromRaw(String raw) => _byRaw(values, raw, (e) => e.rawValue);
}

/// How album and effect colours are rendered around the screen.
enum ColorStyle {
  trueMatch('trueMatch', 'True Match', 'Faithful wide-gamut album colors without white haze'),
  vibrant('vibrant', 'Vibrant', 'Vivid, high-chroma color boost across the border'),
  trueNeutrals('trueNeutrals', 'True Whites & Blacks',
      'Faithful album colors with pure white and true black preserved exactly');

  const ColorStyle(this.rawValue, this.title, this.subtitle);

  final String rawValue;
  final String title;
  final String subtitle;

  static ColorStyle? fromRaw(String raw) => _byRaw(values, raw, (e) => e.rawValue);
}

/// Where the glow colours come from.
enum ColorSource {
  album('album', 'Album Art', null),
  custom('custom', 'Custom Gradient', null),
  sunset('sunset', 'Sunset', [0xFF5E62, 0xFF9966, 0xFFC371, 0xFF4E8A]),
  ocean('ocean', 'Ocean', [0x00C6FF, 0x0072FF, 0x00F5D4, 0x3A86FF]),
  neon('neon', 'Neon', [0xFF00E5, 0x00F0FF, 0x7B2FFF, 0xFF2E63]),
  aurora('aurora', 'Aurora', [0x00FFA3, 0x03E1FF, 0xDC1FFF, 0x00FF6A]),
  mono('mono', 'Moonlight', [0x9BB4FF, 0x6E8EFF, 0xC2D1FF, 0x88A5FF]),
  trueWhite('trueWhite', 'True White', [0xFFFFFF]),
  trueBlack('trueBlack', 'True Black', [0x000000]);

  const ColorSource(this.rawValue, this.title, this._hexes);

  final String rawValue;
  final String title;
  final List<int>? _hexes;

  /// The preset's colours (sRGB), or null for Album Art and Custom Gradient.
  List<BBColor>? get preset => _hexes?.map(BBColor.hex).toList();

  static ColorSource? fromRaw(String raw) => _byRaw(values, raw, (e) => e.rawValue);
}

/// Rendering and analysis quality. Low saves battery, Extreme spares nothing.
enum Quality {
  low('low', 'Battery Saver', 30, 512, 0),
  normal('normal', 'Balanced', 60, 256, 1),
  extreme('extreme', 'Maximum', 120, 128, 2);

  const Quality(this.rawValue, this.title, this.musicFrameRate, this.analysisHop, this.level);

  final String rawValue;
  final String title;

  /// Frame rate while music drives the light (Extreme uses the display's highest rate).
  final double musicFrameRate;

  /// Audio analysis hop in samples (detection latency is about one hop).
  final int analysisHop;

  /// 0, 1, 2 for the shader.
  final double level;

  /// Pixels per point for the glow. The light is soft, so Low renders at 1 pixel per point.
  double renderScale(double backing) => this == low ? 1 : backing;

  static Quality? fromRaw(String raw) => _byRaw(values, raw, (e) => e.rawValue);
}

/// Frame-rate cap while music drives the light. [infinite] leaves the rate to the display.
enum FrameRateLimit {
  fps30('30'),
  fps60('60'),
  fps75('75'),
  fps90('90'),
  fps100('100'),
  fps120('120'),
  fps144('144'),
  fps165('165'),
  fps180('180'),
  fps240('240'),
  fps360('360'),
  fps480('480'),
  infinite('infinite');

  const FrameRateLimit(this.rawValue);

  final String rawValue;

  /// Fixed cap in frames per second, or null for no software cap.
  double? get fps => this == infinite ? null : double.parse(rawValue);

  String get title => this == infinite ? 'Infinite' : '$rawValue fps';

  static FrameRateLimit? fromRaw(String raw) => _byRaw(values, raw, (e) => e.rawValue);
}

/// Resolution of the glow textures. [native] matches the display's backing resolution.
enum RenderResolution {
  native('native', 'Display (Native)', null),
  p360('360p', '360p', (640, 360)),
  p480('480p', '480p', (854, 480)),
  p720('720p', '720p', (1280, 720)),
  p1080('1080p', '1080p', (1920, 1080)),
  k2('2k', '2K', (2560, 1440)),
  k4('4k', '4K', (3840, 2160)),
  k5('5k', '5K', (5120, 2880)),
  k6('6k', '6K', (6016, 3384)),
  k8('8k', '8K', (7680, 4320));

  const RenderResolution(this.rawValue, this.title, this.pixelSize);

  final String rawValue;
  final String title;

  /// Landscape target size in pixels for fixed presets.
  final (double width, double height)? pixelSize;

  double? get targetLongEdge {
    final size = pixelSize;
    if (size == null) return null;
    return size.$1 > size.$2 ? size.$1 : size.$2;
  }

  /// Pixels per logical pixel for the glow on a display of [logicalWidth] x [logicalHeight] at
  /// [backing] physical pixels per logical pixel. Fixed presets scale the screen's long edge to the
  /// preset's long edge (supersampling when larger, at most 4x the backing); native follows the
  /// display and keeps Quality's Low rule.
  double renderScale(
      {required double logicalWidth, required double logicalHeight, required double backing, required Quality quality}) {
    final target = targetLongEdge;
    if (target == null) return quality.renderScale(backing);
    final logical = _max3(logicalWidth, logicalHeight, 1);
    final base = backing > 1 ? backing : 1.0;
    final requested = target / logical;
    final maxScale = base * 4 > 4 ? base * 4 : 4.0;
    final lo = requested > 0.125 ? requested : 0.125;
    return lo < maxScale ? lo : maxScale;
  }

  static RenderResolution? fromRaw(String raw) => _byRaw(values, raw, (e) => e.rawValue);
}

/// Which app's music drives the light.
enum MusicSource {
  automatic('automatic', 'Automatic'),
  spotify('spotify', 'Spotify'),
  appleMusic('appleMusic', 'Apple Music');

  const MusicSource(this.rawValue, this.title);

  final String rawValue;
  final String title;

  static MusicSource? fromRaw(String raw) => _byRaw(values, raw, (e) => e.rawValue);
}

/// Which displays get the light (the Mac's multi-display option).
enum DisplayScope {
  all('all', 'All Displays'),
  main('main', 'Main Display Only');

  const DisplayScope(this.rawValue, this.title);

  final String rawValue;
  final String title;

  static DisplayScope? fromRaw(String raw) => _byRaw(values, raw, (e) => e.rawValue);
}

T? _byRaw<T>(List<T> values, String raw, String Function(T) key) {
  for (final v in values) {
    if (key(v) == raw) return v;
  }
  return null;
}

double _max3(double a, double b, double c) {
  var m = a > b ? a : b;
  return m > c ? m : c;
}

/// The values the renderer reads every frame, cached so a frame never touches the store.
class RenderSettings {
  const RenderSettings({
    this.enabled = true,
    this.mode = AnimationMode.musicSync,
    this.colorStyle = ColorStyle.vibrant,
    this.intensity = 0.85,
    this.thickness = 60.0,
    this.sensitivity = 0.6,
    this.quality = Quality.extreme,
    this.frameRateLimit = FrameRateLimit.infinite,
    this.resolution = RenderResolution.native,
    this.equalizer = true,
    this.movingLights = true,
    this.reduceFlashing = false,
  });

  final bool enabled;
  final AnimationMode mode;
  final ColorStyle colorStyle;
  final double intensity;
  final double thickness;
  final double sensitivity;
  final Quality quality;
  final FrameRateLimit frameRateLimit;
  final RenderResolution resolution;
  final bool equalizer;
  final bool movingLights;
  final bool reduceFlashing;
}

/// Where settings are persisted (UserDefaults on the Mac). Values are bool, num or String;
/// writing null removes the key. The platform layer supplies one (for example backed by
/// SharedPreferences / NSUserDefaults through a method channel); [JsonKeyValueStore] keeps
/// everything in one JSON document.
abstract interface class KeyValueStore {
  Object? read(String key);
  void write(String key, Object? value);
  Iterable<String> get keys;
}

/// An in-memory store (tests, previews).
class MemoryKeyValueStore implements KeyValueStore {
  MemoryKeyValueStore([Map<String, Object?>? initial]) : _values = {...?initial};

  final Map<String, Object?> _values;

  @override
  Object? read(String key) => _values[key];

  @override
  void write(String key, Object? value) {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }

  @override
  Iterable<String> get keys => _values.keys;
}

/// A store kept as one JSON object. [onSave] receives the whole document after every write, so the
/// platform side can write it to a file atomically.
class JsonKeyValueStore extends MemoryKeyValueStore {
  JsonKeyValueStore({String? json, this.onSave}) : super(_parse(json));

  final void Function(String json)? onSave;

  static Map<String, Object?> _parse(String? json) {
    if (json == null || json.trim().isEmpty) return {};
    try {
      final v = jsonDecode(json);
      if (v is Map<String, dynamic>) {
        return {
          for (final e in v.entries)
            if (e.value is bool || e.value is num || e.value is String) e.key: e.value,
        };
      }
    } on FormatException {
      // A damaged file means starting from the defaults, like a missing one.
    }
    return {};
  }

  /// The whole store as a JSON document (keys sorted).
  String encode() {
    final sorted = _values.keys.toList()..sort();
    return jsonEncode({for (final k in sorted) k: _values[k]});
  }

  @override
  void write(String key, Object? value) {
    super.write(key, value);
    onSave?.call(encode());
  }
}

/// Persisted settings, `Settings.swift` key for key. Every change refreshes [render] and notifies
/// listeners (`Settings.didChange`).
class Settings {
  /// [overrides] replaces some of the Mac's registered defaults on this platform (see
  /// [phoneDefaults]); stored values always win, so saved settings and themes carry over unchanged.
  Settings(this.store, {this.overrides = const {}}) {
    _refreshRender();
  }

  final KeyValueStore store;
  final Map<String, Object> overrides;

  /// Default Width on phones, in the Mac's points (the setting's units and 20...500 range are the
  /// Mac's). Chosen so the rim covers the same share of a phone screen as the Mac's 60 pt does on
  /// a Mac: a band of width w around a W x H screen covers 1 - (W - 2w)(H - 2w) / (W H). At 60 pt
  /// that is 19.7 % of a 13" MacBook Air (1470 x 956 pt), 19.2 % of a 14" MacBook Pro (1512 x 982),
  /// 17.1 % of a 15" Air (1710 x 1112) and 16.9 % of a 16" Pro (1728 x 1117): 18.2 % on average.
  /// The same 18.2 % takes 25.5 pt on a 393 x 852 iPhone, 26.2 pt on a 402 x 874 iPhone Pro,
  /// 27.0 pt on a 412 x 923 Pixel 9, 23.4 pt on a 360 x 780 Galaxy S25 and 28.6-29.4 pt on the
  /// largest phones; 26 pt sits in the middle of that.
  static const double phoneDefaultThickness = 26.0;

  /// The registered defaults that differ on Android and iOS.
  static const Map<String, Object> phoneDefaults = {'thickness': phoneDefaultThickness};

  /// The defaults registered on the Mac (`register(defaults:)`).
  static final Map<String, Object> registeredDefaults = {
    'enabled': true,
    'mode': AnimationMode.musicSync.rawValue,
    'colorSource': ColorSource.album.rawValue,
    'colorStyle': ColorStyle.vibrant.rawValue,
    'whiteCoverAccents': false,
    'intensity': 0.85,
    'thickness': 60.0,
    'sensitivity': 0.6,
    'displays': DisplayScope.all.rawValue,
    'hdr': false,
    'customA': BBColor.hex(0xFF3CAC).hexString,
    'customB': BBColor.hex(0x2B86C5).hexString,
    'miniPlayer': false,
    'syncOffset': 0.0,
    'hideFromCapture': false,
    'movingLights': true,
    'equalizer': true,
    'showInDock': true,
    'quality': Quality.extreme.rawValue,
    'frameRateLimit': FrameRateLimit.infinite.rawValue,
    'resolution': RenderResolution.native.rawValue,
    'reduceFlashing': false,
    'musicSource': MusicSource.automatic.rawValue,
  };

  /// Keys whose presence means preferences from an earlier version exist.
  static const earlierPreferenceKeys = {
    'mode', 'colorSource', 'intensity', 'thickness', 'sensitivity', 'quality', 'enabled', 'showInDock', 'miniPlayer',
    'syncOffset',
  };

  final List<void Function()> _listeners = [];
  final StreamController<void> _changes = StreamController<void>.broadcast(sync: true);

  RenderSettings _render = const RenderSettings();

  /// Snapshot of the per-frame values, refreshed on every change.
  RenderSettings get render => _render;

  /// Fires after every change (synchronously, like the Mac's notification on the main thread).
  Stream<void> get changes => _changes.stream;

  void addListener(void Function() listener) => _listeners.add(listener);

  void removeListener(void Function() listener) => _listeners.remove(listener);

  void _refreshRender() {
    _render = RenderSettings(
      enabled: enabled,
      mode: mode,
      colorStyle: colorStyle,
      intensity: intensity,
      thickness: thickness,
      sensitivity: sensitivity,
      quality: quality,
      frameRateLimit: frameRateLimit,
      resolution: resolution,
      equalizer: equalizer,
      movingLights: movingLights,
      reduceFlashing: reduceFlashing,
    );
  }

  void _changed() {
    _refreshRender();
    for (final l in List.of(_listeners)) {
      l();
    }
    _changes.add(null);
  }

  /// Someone else wrote to [store] (another engine, a Quick Settings tile, a theme applied
  /// natively): refresh [render] and notify listeners, as a change made here would.
  void storeChanged() => _changed();

  Object? _value(String key) => store.read(key) ?? overrides[key] ?? registeredDefaults[key];

  /// `UserDefaults.bool(forKey:)`.
  bool _bool(String key) {
    final v = _value(key);
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.toLowerCase();
      return s == 'yes' || s == 'true' || s == '1';
    }
    return false;
  }

  /// `UserDefaults.double(forKey:)`.
  double _double(String key) {
    final v = _value(key);
    if (v is num) return v.toDouble();
    if (v is bool) return v ? 1 : 0;
    if (v is String) return double.tryParse(v) ?? 0;
    return 0;
  }

  String? _string(String key) {
    final v = _value(key);
    if (v is String) return v;
    if (v is num || v is bool) return '$v';
    return null;
  }

  void _set(String key, Object? value) {
    store.write(key, value);
    _changed();
  }

  bool get enabled => _bool('enabled');
  set enabled(bool v) => _set('enabled', v);

  AnimationMode get mode => AnimationMode.fromRaw(_string('mode') ?? '') ?? AnimationMode.musicSync;
  set mode(AnimationMode v) => _set('mode', v.rawValue);

  ColorSource get colorSource => ColorSource.fromRaw(_string('colorSource') ?? '') ?? ColorSource.album;
  set colorSource(ColorSource v) => _set('colorSource', v.rawValue);

  ColorStyle get colorStyle => ColorStyle.fromRaw(_string('colorStyle') ?? '') ?? ColorStyle.vibrant;
  set colorStyle(ColorStyle v) => _set('colorStyle', v.rawValue);

  bool get whiteCoverAccents => _bool('whiteCoverAccents');
  set whiteCoverAccents(bool v) => _set('whiteCoverAccents', v);

  /// Overall brightness of the glow, 0.2 ... 1.5.
  double get intensity => _double('intensity');
  set intensity(double v) => _set('intensity', v);

  /// Glow reach in points (logical pixels), 20 ... 500.
  double get thickness => _double('thickness');
  set thickness(double v) => _set('thickness', v);

  /// How hard beats hit the light ("Beat Punch"), 0 ... 1. 0 means no beat flashes at all.
  /// It never changes which sounds count as beats.
  double get sensitivity => _double('sensitivity');
  set sensitivity(double v) => _set('sensitivity', v);

  DisplayScope get displays => DisplayScope.fromRaw(_string('displays') ?? '') ?? DisplayScope.all;
  set displays(DisplayScope v) => _set('displays', v.rawValue);

  /// Extended dynamic range on the Mac (the phone renderer is SDR only; kept for themes).
  bool get hdr => _bool('hdr');
  set hdr(bool v) => _set('hdr', v);

  bool get miniPlayer => _bool('miniPlayer');
  set miniPlayer(bool v) => _set('miniPlayer', v);

  /// Extra delay applied to beats, in milliseconds, for outputs that under-report latency.
  double get syncOffset => _double('syncOffset');
  set syncOffset(double v) => _set('syncOffset', v);

  /// Bright lights in the album's colours that travel around the band.
  bool get movingLights => _bool('movingLights');
  set movingLights(bool v) => _set('movingLights', v);

  Quality get quality => Quality.fromRaw(_string('quality') ?? '') ?? Quality.extreme;
  set quality(Quality v) => _set('quality', v.rawValue);

  /// Cap for the active frame rate. Infinite leaves it to the display's maximum refresh rate.
  FrameRateLimit get frameRateLimit => FrameRateLimit.fromRaw(_string('frameRateLimit') ?? '') ?? FrameRateLimit.infinite;
  set frameRateLimit(FrameRateLimit v) => _set('frameRateLimit', v.rawValue);

  /// Resolution of the glow textures: the display's native backing or a fixed preset.
  RenderResolution get resolution => RenderResolution.fromRaw(_string('resolution') ?? '') ?? RenderResolution.native;
  set resolution(RenderResolution v) => _set('resolution', v.rawValue);

  bool get showInDock => _bool('showInDock');
  set showInDock(bool v) => _set('showInDock', v);

  /// The spectrum shapes the rim: bass at the bottom, highs at the top.
  bool get equalizer => _bool('equalizer');
  set equalizer(bool v) => _set('equalizer', v);

  /// Keep the glow out of screenshots and screen recordings.
  bool get hideFromCapture => _bool('hideFromCapture');
  set hideFromCapture(bool v) => _set('hideFromCapture', v);

  /// Gentler light changes: no strobing, softer beats (also on with the system's Reduce Motion or
  /// reduced flashing settings, see PlatformConditions).
  bool get reduceFlashing => _bool('reduceFlashing');
  set reduceFlashing(bool v) => _set('reduceFlashing', v);

  MusicSource get musicSource => MusicSource.fromRaw(_string('musicSource') ?? '') ?? MusicSource.automatic;
  set musicSource(MusicSource v) => _set('musicSource', v.rawValue);

  /// Preferences from an earlier version exist (so permissions were granted back then).
  bool get hasEarlierPreferences => store.keys.any(earlierPreferenceKeys.contains);

  /// The welcome flow has been completed (or skipped for someone upgrading).
  bool get onboardingDone => _bool('onboardingDone');
  set onboardingDone(bool v) => _set('onboardingDone', v);

  BBColor get customA => BBColor.fromEncoded(_string('customA') ?? '') ?? _systemPink;
  set customA(BBColor v) => _set('customA', v.encodedString);

  BBColor get customB => BBColor.fromEncoded(_string('customB') ?? '') ?? _systemBlue;
  set customB(BBColor v) => _set('customB', v.encodedString);

  static final _systemPink = BBColor.hex(0xFF2D55);
  static final _systemBlue = BBColor.hex(0x007AFF);

  /// Releases the change stream.
  void dispose() {
    _listeners.clear();
    _changes.close();
  }
}
