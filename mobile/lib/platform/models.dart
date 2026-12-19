/// Typed payloads of BeatBorder's platform channels. Every type parses the map
/// the native side sends (`fromMap`) and can produce it again (`toMap`), which
/// the fake platform and tests use.
library;

import 'dart:typed_data';
import 'dart:ui' show Rect;

double _d(Object? v, [double fallback = 0]) => (v as num?)?.toDouble() ?? fallback;
double? _dn(Object? v) => (v as num?)?.toDouble();
int _i(Object? v, [int fallback = 0]) => (v as num?)?.toInt() ?? fallback;
int? _in(Object? v) => (v as num?)?.toInt();
bool _b(Object? v, [bool fallback = false]) => v as bool? ?? fallback;
String _s(Object? v, [String fallback = '']) => v as String? ?? fallback;
Map<String, Object?> _m(Object? v) =>
    v is Map ? v.map((k, value) => MapEntry(k as String, value)) : const {};
List<Rect> _rects(Object? v) => [
      for (final r in (v as List?) ?? const [])
        Rect.fromLTRB(_d(_m(r)['left']), _d(_m(r)['top']), _d(_m(r)['right']), _d(_m(r)['bottom'])),
    ];
List<Map<String, double>> _rectMaps(List<Rect> rects) => [
      for (final r in rects) {'left': r.left, 'top': r.top, 'right': r.right, 'bottom': r.bottom},
    ];
T _enum<T extends Enum>(List<T> values, Object? name, T fallback) {
  for (final v in values) {
    if (v.name == name) return v;
  }
  return fallback;
}

// MARK: Platform

enum PlatformKind { android, ios, fake }

/// Which engine a channel call comes from. Android runs two Flutter engines: the
/// activity's UI and the overlay that draws the light (the app's brain while the
/// light is on). iOS has one engine doing both.
enum PlatformRole { ui, overlay, app }

class PlatformCapabilities {
  const PlatformCapabilities({
    this.overlay = false,
    this.inAppGlow = false,
    this.systemAudioCapture = false,
    this.microphoneCapture = false,
    this.nowPlayingPlayers = const [],
    this.transportControls = false,
    this.seek = false,
    this.quickToggle = false,
    this.launchAtLogin = false,
    this.hideFromCapture = false,
    this.miniPlayerOverlay = false,
    this.themeFiles = false,
    this.multipleDisplays = false,
    this.hdr = false,
    this.selfUpdate = false,
    this.keepScreenOn = false,
  });

  /// The light is drawn over other apps (Android). Otherwise [inAppGlow].
  final bool overlay;

  /// The light is drawn inside BeatBorder's own screen, around the real screen edge (iOS).
  final bool inAppGlow;

  /// The music apps' own audio can be captured (Android AudioPlaybackCapture).
  final bool systemAudioCapture;
  final bool microphoneCapture;

  /// Player ids (`spotify`, `music`) whose now playing can be read.
  final List<String> nowPlayingPlayers;
  final bool transportControls;
  final bool seek;

  /// A system toggle outside the app (Android: Quick Settings tile, notification, shortcut).
  final bool quickToggle;
  final bool launchAtLogin;

  /// "Hide glow in screen recordings" can be honoured (Android 15+: the light hides while recorded).
  final bool hideFromCapture;

  /// The mini player floats over other apps natively (Android); otherwise Dart draws it in-app.
  final bool miniPlayerOverlay;
  final bool themeFiles;
  final bool multipleDisplays;
  final bool hdr;
  final bool selfUpdate;

  /// Dart may keep the screen awake while the light is on (iOS idle timer).
  final bool keepScreenOn;

  factory PlatformCapabilities.fromMap(Map<String, Object?> m) => PlatformCapabilities(
        overlay: _b(m['overlay']),
        inAppGlow: _b(m['inAppGlow']),
        systemAudioCapture: _b(m['systemAudioCapture']),
        microphoneCapture: _b(m['microphoneCapture']),
        nowPlayingPlayers: (m['nowPlayingPlayers'] as List?)?.cast<String>() ?? const [],
        transportControls: _b(m['transportControls']),
        seek: _b(m['seek']),
        quickToggle: _b(m['quickToggle']),
        launchAtLogin: _b(m['launchAtLogin']),
        hideFromCapture: _b(m['hideFromCapture']),
        miniPlayerOverlay: _b(m['miniPlayerOverlay']),
        themeFiles: _b(m['themeFiles']),
        multipleDisplays: _b(m['multipleDisplays']),
        hdr: _b(m['hdr']),
        selfUpdate: _b(m['selfUpdate']),
        keepScreenOn: _b(m['keepScreenOn']),
      );

  Map<String, Object?> toMap() => {
        'overlay': overlay,
        'inAppGlow': inAppGlow,
        'systemAudioCapture': systemAudioCapture,
        'microphoneCapture': microphoneCapture,
        'nowPlayingPlayers': nowPlayingPlayers,
        'transportControls': transportControls,
        'seek': seek,
        'quickToggle': quickToggle,
        'launchAtLogin': launchAtLogin,
        'hideFromCapture': hideFromCapture,
        'miniPlayerOverlay': miniPlayerOverlay,
        'themeFiles': themeFiles,
        'multipleDisplays': multipleDisplays,
        'hdr': hdr,
        'selfUpdate': selfUpdate,
        'keepScreenOn': keepScreenOn,
      };
}

class PlatformInfo {
  const PlatformInfo({
    required this.platform,
    required this.role,
    this.osVersion = '',
    this.sdkInt,
    this.appVersion = '0',
    this.buildNumber = '0',
    this.packageName = '',
    this.deviceModel = '',
    this.capabilities = const PlatformCapabilities(),
  });

  final PlatformKind platform;
  final PlatformRole role;
  final String osVersion;

  /// Android API level; null on iOS.
  final int? sdkInt;
  final String appVersion;
  final String buildNumber;
  final String packageName;
  final String deviceModel;
  final PlatformCapabilities capabilities;

  factory PlatformInfo.fromMap(Map<String, Object?> m) => PlatformInfo(
        platform: _enum(PlatformKind.values, m['platform'], PlatformKind.fake),
        role: _enum(PlatformRole.values, m['role'], PlatformRole.app),
        osVersion: _s(m['osVersion']),
        sdkInt: _in(m['sdkInt']),
        appVersion: _s(m['appVersion'], '0'),
        buildNumber: _s(m['buildNumber'], '0'),
        packageName: _s(m['packageName']),
        deviceModel: _s(m['deviceModel']),
        capabilities: PlatformCapabilities.fromMap(_m(m['capabilities'])),
      );

  Map<String, Object?> toMap() => {
        'platform': platform.name,
        'role': role.name,
        'osVersion': osVersion,
        'sdkInt': sdkInt,
        'appVersion': appVersion,
        'buildNumber': buildNumber,
        'packageName': packageName,
        'deviceModel': deviceModel,
        'capabilities': capabilities.toMap(),
      };
}

/// The platform's monotonic clock: Android System.nanoTime (CLOCK_MONOTONIC), iOS
/// mach_absolute_time in ns (CACurrentMediaTime's clock). Every `...Ns` timestamp in
/// these payloads uses it, and so do Flutter's frame timestamps
/// (`SchedulerBinding.currentSystemFrameTimeStamp`) on both platforms.
class ClockSample {
  const ClockSample(this.monotonicNs);
  final int monotonicNs;

  factory ClockSample.fromMap(Map<String, Object?> m) => ClockSample(_i(m['monotonicNs']));
}

enum PermissionKind { overlay, notificationListener, notifications, microphone, audioCapture, mediaLibrary }

/// `pending`: a Settings page was opened; the answer arrives on the permissions stream.
enum PermissionStatus { granted, notGranted, denied, restricted, unsupported, pending }

Map<PermissionKind, PermissionStatus> parsePermissions(Object? raw) {
  final m = _m(raw);
  return {
    for (final k in PermissionKind.values)
      k: _enum(PermissionStatus.values, m[k.name], PermissionStatus.unsupported),
  };
}

enum SystemSettingsPage { app, overlay, notificationListener, notifications, battery, accessibility }

enum ThemeExportResult { saved, cancelled }

class SettingsChange {
  const SettingsChange(this.changes, this.origin);

  /// Changed keys and their new values (a removed key reports its default).
  final Map<String, Object?> changes;

  /// `ui`, `overlay`, `app` (the iOS engine) or `native` (tile, notification, boot, mini player).
  final String origin;

  factory SettingsChange.fromMap(Map<String, Object?> m) =>
      SettingsChange(_m(m['changes']), _s(m['origin'], 'native'));

  Map<String, Object?> toMap() => {'changes': changes, 'origin': origin};
}

// MARK: Glow

enum GlowPhase { off, starting, on, stopping, needsOverlayPermission, blocked }

class GlowState {
  const GlowState({
    this.phase = GlowPhase.off,
    this.inApp = false,
    this.overlayEngineRunning = false,
    this.firstFrameRendered = false,
    this.windowAlpha = 1,
    this.miniPlayerShown = false,
    this.frameRate = 0,
  });

  final GlowPhase phase;

  /// iOS: the light is drawn inside the app; [phase] mirrors the `enabled` setting.
  final bool inApp;
  final bool overlayEngineRunning;
  final bool firstFrameRendered;

  /// Opacity of the Android overlay window (0.8 so touches reach the apps below on
  /// Android 12+). The renderer may brighten to compensate.
  final double windowAlpha;
  final bool miniPlayerShown;
  final double frameRate;

  factory GlowState.fromMap(Map<String, Object?> m) => GlowState(
        phase: _enum(GlowPhase.values, m['state'], GlowPhase.off),
        inApp: _b(m['inApp']),
        overlayEngineRunning: _b(m['overlayEngineRunning']),
        firstFrameRendered: _b(m['firstFrameRendered']),
        windowAlpha: _d(m['windowAlpha'], 1),
        miniPlayerShown: _b(m['miniPlayerShown']),
        frameRate: _d(m['frameRate']),
      );

  Map<String, Object?> toMap() => {
        'state': phase.name,
        'inApp': inApp,
        'overlayEngineRunning': overlayEngineRunning,
        'firstFrameRendered': firstFrameRendered,
        'windowAlpha': windowAlpha,
        'miniPlayerShown': miniPlayerShown,
        'frameRate': frameRate,
      };
}

// MARK: Display

class CornerRadii {
  const CornerRadii({this.topLeft = 0, this.topRight = 0, this.bottomRight = 0, this.bottomLeft = 0});
  const CornerRadii.all(double r) : this(topLeft: r, topRight: r, bottomRight: r, bottomLeft: r);

  final double topLeft, topRight, bottomRight, bottomLeft;

  double get max => [topLeft, topRight, bottomRight, bottomLeft].reduce((a, b) => a > b ? a : b);

  factory CornerRadii.fromMap(Map<String, Object?> m) => CornerRadii(
        topLeft: _d(m['topLeft']),
        topRight: _d(m['topRight']),
        bottomRight: _d(m['bottomRight']),
        bottomLeft: _d(m['bottomLeft']),
      );

  Map<String, Object?> toMap() =>
      {'topLeft': topLeft, 'topRight': topRight, 'bottomRight': bottomRight, 'bottomLeft': bottomLeft};
}

class Insets {
  const Insets({this.left = 0, this.top = 0, this.right = 0, this.bottom = 0});
  final double left, top, right, bottom;

  factory Insets.fromMap(Map<String, Object?> m) =>
      Insets(left: _d(m['left']), top: _d(m['top']), right: _d(m['right']), bottom: _d(m['bottom']));

  Map<String, Object?> toMap() => {'left': left, 'top': top, 'right': right, 'bottom': bottom};
}

/// The screen the light surrounds, in physical pixels of the display as currently
/// rotated, top-left origin. Divide by [devicePixelRatio] for Flutter logical pixels.
class DisplayGeometry {
  const DisplayGeometry({
    this.widthPx = 0,
    this.heightPx = 0,
    this.devicePixelRatio = 1,
    this.rotation = 0,
    this.refreshRate = 60,
    this.maxRefreshRate = 60,
    this.supportedRefreshRates = const [60],
    this.cornerRadii = const CornerRadii(),
    this.cornerSource = 'none',
    this.cornerCurve = 'circular',
    this.cutouts = const [],
    this.cutoutBoundingRects = const [],
    this.cutoutKind = 'none',
    this.safeInsets = const Insets(),
    this.hdr = false,
    this.wideColorGamut = false,
    this.edrHeadroom,
    this.appVsyncOffsetNs = 0,
    this.presentationDeadlineNs = 0,
    this.presentDelayNs,
    this.windowAlpha = 1,
    this.fullScreen = true,
    this.model,
  });

  final double widthPx;
  final double heightPx;
  final double devicePixelRatio;

  /// 0, 90, 180 or 270.
  final int rotation;
  final double refreshRate;
  final double maxRefreshRate;
  final List<double> supportedRefreshRates;

  /// The screen's own rounded corners (the Mac uses 11 pt on built-in displays).
  final CornerRadii cornerRadii;

  /// `system` (Android 12+ reports them), `table` (iOS, by model), `estimate` (iOS, a
  /// model newer than the table), `none`.
  final String cornerSource;

  /// `continuous` (iOS: Apple's screens follow CALayerCornerCurve.continuous with this
  /// radius, a squircle that starts further along the edge than a circular arc) or
  /// `circular` (Android's RoundedCorner approximates the screen with a circle).
  final String cornerCurve;

  /// Camera cut-outs (the Mac's notch rect): on Android 12+ the bounds of the cut-out's
  /// own shape (camera hole or notch), else Android's bounding rects; on iOS the notch
  /// or Dynamic Island from the model table.
  final List<Rect> cutouts;

  /// Android's bounding rects, padded to the status bar's height (not the hole itself).
  final List<Rect> cutoutBoundingRects;

  /// `none`, `hole` (punch-hole camera), `pill`, `notch`, `cutout` (shape unknown),
  /// `island` (iOS Dynamic Island).
  final String cutoutKind;
  final Insets safeInsets;
  final bool hdr;
  final bool wideColorGamut;

  /// iOS: UIScreen.potentialEDRHeadroom (1 = SDR only).
  final double? edrHeadroom;
  final int appVsyncOffsetNs;
  final int presentationDeadlineNs;

  /// Delay from a frame's vsync to the moment it is on screen (Android 13+), else null.
  final int? presentDelayNs;

  /// Opacity of the window the light is drawn in (see [GlowState.windowAlpha]).
  final double windowAlpha;

  /// Whether the window covers the whole screen. False in iPad Split View / Slide Over /
  /// Stage Manager, where the screen's corners and cut-out don't touch the window.
  final bool fullScreen;

  /// iOS: the hardware model identifier the corner and cut-out table matched
  /// (e.g. `iPhone19,2`).
  final String? model;

  Rect get bounds => Rect.fromLTWH(0, 0, widthPx, heightPx);

  factory DisplayGeometry.fromMap(Map<String, Object?> m) => DisplayGeometry(
        widthPx: _d(m['widthPx']),
        heightPx: _d(m['heightPx']),
        devicePixelRatio: _d(m['devicePixelRatio'], 1),
        rotation: _i(m['rotation']),
        refreshRate: _d(m['refreshRate'], 60),
        maxRefreshRate: _d(m['maxRefreshRate'], 60),
        supportedRefreshRates:
            (m['supportedRefreshRates'] as List?)?.map((e) => _d(e)).toList() ?? const [60],
        cornerRadii: CornerRadii.fromMap(_m(m['cornerRadii'])),
        cornerSource: _s(m['cornerSource'], 'none'),
        cornerCurve: _s(m['cornerCurve'], 'circular'),
        cutouts: _rects(m['cutouts']),
        cutoutBoundingRects: _rects(m['cutoutBoundingRects']),
        cutoutKind: _s(m['cutoutKind'], 'none'),
        safeInsets: Insets.fromMap(_m(m['safeInsets'])),
        hdr: _b(m['hdr']),
        wideColorGamut: _b(m['wideColorGamut']),
        edrHeadroom: _dn(m['edrHeadroom']),
        appVsyncOffsetNs: _i(m['appVsyncOffsetNs']),
        presentationDeadlineNs: _i(m['presentationDeadlineNs']),
        presentDelayNs: _in(m['presentDelayNs']),
        windowAlpha: _d(m['windowAlpha'], 1),
        fullScreen: _b(m['fullScreen'], true),
        model: m['model'] as String?,
      );

  Map<String, Object?> toMap() => {
        'widthPx': widthPx,
        'heightPx': heightPx,
        'devicePixelRatio': devicePixelRatio,
        'rotation': rotation,
        'refreshRate': refreshRate,
        'maxRefreshRate': maxRefreshRate,
        'supportedRefreshRates': supportedRefreshRates,
        'cornerRadii': cornerRadii.toMap(),
        'cornerSource': cornerSource,
        'cornerCurve': cornerCurve,
        'cutouts': _rectMaps(cutouts),
        'cutoutBoundingRects': _rectMaps(cutoutBoundingRects),
        'cutoutKind': cutoutKind,
        'safeInsets': safeInsets.toMap(),
        'hdr': hdr,
        'wideColorGamut': wideColorGamut,
        'edrHeadroom': edrHeadroom,
        'appVsyncOffsetNs': appVsyncOffsetNs,
        'presentationDeadlineNs': presentationDeadlineNs,
        'presentDelayNs': presentDelayNs,
        'windowAlpha': windowAlpha,
        'fullScreen': fullScreen,
        'model': model,
      };
}

// MARK: Environment

/// ProcessInfo.ThermalState's levels. Serious and above cap the light at 60 fps (as on the Mac).
enum ThermalLevel { nominal, fair, serious, critical }

class EnvironmentState {
  const EnvironmentState({
    this.reduceMotion = false,
    this.animationsDisabled = false,
    this.dimFlashingLights,
    this.powerSave = false,
    this.thermal = ThermalLevel.nominal,
    this.thermalStatus,
    this.screenRecording,
    this.screenOn = true,
    this.locked = false,
    this.appVisible = true,
  });

  /// iOS Reduce Motion; Android "Remove animations". The light treats it as Reduce Flashing.
  final bool reduceMotion;
  final bool animationsDisabled;

  /// iOS "Dim Flashing Lights" (MediaAccessibility); null where the OS has no such setting.
  final bool? dimFlashingLights;

  /// Android Battery Saver / iOS Low Power Mode (the Mac caps at 30 fps in Low Power Mode).
  final bool powerSave;
  final ThermalLevel thermal;

  /// Android's raw PowerManager thermal status (0...6).
  final int? thermalStatus;

  /// A screen recording or cast shows the light (Android 15+, iOS); null when unknown.
  final bool? screenRecording;
  final bool screenOn;
  final bool locked;

  /// BeatBorder's own UI is in front.
  final bool appVisible;

  /// Reduce Flashing is forced on by the system (the Mac: Reduce Motion or Dim Flashing Lights).
  bool get systemReducesFlashing => reduceMotion || (dimFlashingLights ?? false);

  factory EnvironmentState.fromMap(Map<String, Object?> m) => EnvironmentState(
        reduceMotion: _b(m['reduceMotion']),
        animationsDisabled: _b(m['animationsDisabled']),
        dimFlashingLights: m['dimFlashingLights'] as bool?,
        powerSave: _b(m['powerSave']),
        thermal: _enum(ThermalLevel.values, m['thermal'], ThermalLevel.nominal),
        thermalStatus: _in(m['thermalStatus']),
        screenRecording: m['screenRecording'] as bool?,
        screenOn: _b(m['screenOn'], true),
        locked: _b(m['locked']),
        appVisible: _b(m['appVisible'], true),
      );

  Map<String, Object?> toMap() => {
        'reduceMotion': reduceMotion,
        'animationsDisabled': animationsDisabled,
        'dimFlashingLights': dimFlashingLights,
        'powerSave': powerSave,
        'thermal': thermal.name,
        'thermalStatus': thermalStatus,
        'screenRecording': screenRecording,
        'screenOn': screenOn,
        'locked': locked,
        'appVisible': appVisible,
      };
}

// MARK: Now playing

/// The Mac's PlayerKind raw values: `spotify`, `music` (Apple Music).
abstract final class PlayerId {
  static const spotify = 'spotify';
  static const music = 'music';

  static String displayName(String id) => id == music ? 'Apple Music' : 'Spotify';
}

/// The Mac's TrackInfo. Position is valid at [positionTimeNs] (platform monotonic clock).
class TrackInfo {
  const TrackInfo({
    required this.player,
    required this.id,
    required this.title,
    this.packageName = '',
    this.artist = '',
    this.album = '',
    this.isPlaying = false,
    this.duration = Duration.zero,
    this.position = Duration.zero,
    this.positionTimeNs = 0,
    this.speed = 1,
  });

  final String player;
  final String packageName;
  final String id;
  final String title;
  final String artist;
  final String album;
  final bool isPlaying;
  final Duration duration;
  final Duration position;
  final int positionTimeNs;
  final double speed;

  /// `player:id`, the key the Mac uses to reset the tempo on a new song.
  String get key => '$player:$id';

  /// Playback position extrapolated to [nowNs] (TrackInfo.position(at:)).
  Duration positionAt(int nowNs) {
    if (!isPlaying) return position;
    final us = position.inMicroseconds + ((nowNs - positionTimeNs) / 1000 * speed).round();
    final p = Duration(microseconds: us < 0 ? 0 : us);
    return duration > Duration.zero && p > duration ? duration : p;
  }

  factory TrackInfo.fromMap(Map<String, Object?> m) => TrackInfo(
        player: _s(m['player'], PlayerId.spotify),
        packageName: _s(m['package']),
        id: _s(m['id']),
        title: _s(m['title']),
        artist: _s(m['artist']),
        album: _s(m['album']),
        isPlaying: _b(m['isPlaying']),
        duration: Duration(milliseconds: _i(m['durationMs'])),
        position: Duration(milliseconds: _i(m['positionMs'])),
        positionTimeNs: _i(m['positionTimeNs']),
        speed: _d(m['speed'], 1),
      );

  Map<String, Object?> toMap() => {
        'player': player,
        'package': packageName,
        'id': id,
        'title': title,
        'artist': artist,
        'album': album,
        'isPlaying': isPlaying,
        'durationMs': duration.inMilliseconds,
        'positionMs': position.inMilliseconds,
        'positionTimeNs': positionTimeNs,
        'speed': speed,
      };
}

class PlayerActivity {
  const PlayerActivity({this.running = false, this.playing = false});
  final bool running;
  final bool playing;
}

class NowPlayingState {
  const NowPlayingState({
    this.access = PermissionStatus.notGranted,
    this.monitoring = false,
    this.activePlayer = PlayerId.spotify,
    this.running = false,
    this.anythingPlaying = false,
    this.preferredPlayer,
    this.installed = const [],
    this.players = const {},
    this.track,
    this.artworkKey,
    this.artwork,
    this.seek = false,
    this.trackChanged = false,
  });

  /// Android: notification access; iOS: Apple Music library access.
  final PermissionStatus access;
  final bool monitoring;

  /// The app whose music drives the light (NowPlayingMonitor.activePlayer).
  final String activePlayer;

  /// The active app has a session (Android) or is in use (iOS) — the Mac's isRunning.
  final bool running;
  final bool anythingPlaying;

  /// The app to open when nothing is running, or null when none is installed.
  final String? preferredPlayer;
  final List<String> installed;
  final Map<String, PlayerActivity> players;
  final TrackInfo? track;
  final String? artworkKey;

  /// PNG bytes of the album art (at most 600 px), or null. The wrapper keeps the last
  /// one, so this is always the current track's art even though the native side only
  /// sends it when it changes.
  final Uint8List? artwork;

  /// Playback jumped or resumed: re-learn the beat phase (NowPlayingMonitor.didSeek).
  final bool seek;

  /// A new song (or none): reset the tempo, as the Mac's AppDelegate.playerChanged does.
  final bool trackChanged;

  factory NowPlayingState.fromMap(Map<String, Object?> m, {Uint8List? artwork}) => NowPlayingState(
        access: _enum(PermissionStatus.values, m['access'], PermissionStatus.notGranted),
        monitoring: _b(m['monitoring']),
        activePlayer: _s(m['activePlayer'], PlayerId.spotify),
        running: _b(m['running']),
        anythingPlaying: _b(m['anythingPlaying']),
        preferredPlayer: m['preferredPlayer'] as String?,
        installed: (m['installed'] as List?)?.cast<String>() ?? const [],
        players: _m(m['players']).map((k, v) =>
            MapEntry(k, PlayerActivity(running: _b(_m(v)['running']), playing: _b(_m(v)['playing'])))),
        track: m['track'] == null ? null : TrackInfo.fromMap(_m(m['track'])),
        artworkKey: m['artworkKey'] as String?,
        artwork: artwork ?? m['artwork'] as Uint8List?,
        seek: _b(m['seek']),
        trackChanged: _b(m['trackChanged']),
      );

  Map<String, Object?> toMap() => {
        'access': access.name,
        'monitoring': monitoring,
        'activePlayer': activePlayer,
        'running': running,
        'anythingPlaying': anythingPlaying,
        'preferredPlayer': preferredPlayer,
        'installed': installed,
        'players': players.map((k, v) => MapEntry(k, {'running': v.running, 'playing': v.playing})),
        'track': track?.toMap(),
        'artworkKey': artworkKey,
        'artwork': artwork,
        'artworkIncluded': true,
        'seek': seek,
        'trackChanged': trackChanged,
      };
}

enum PlayerCommand { playPause, play, pause, next, previous, seek }

// MARK: Audio

/// MusicAudioTap.Status plus the mobile consent states.
enum AudioStatusCode { off, waiting, listening, silent, denied, failed, needsPermission, needsConsent }

/// `playback`: the music apps' own audio (Android AudioPlaybackCapture).
/// `microphone`: the room (iOS always; Android when chosen or when an app forbids capture).
enum AudioInput { playback, microphone }

class AudioStatus {
  const AudioStatus({
    this.status = AudioStatusCode.off,
    this.message,
    this.input = AudioInput.playback,
    this.player = PlayerId.spotify,
    this.latencyMs = 0,
    this.latencyEstimated = true,
    this.outputLatencyMs = 0,
    this.route = 'unknown',
    this.routeName = '',
    this.sampleRate = 48000,
    this.chunkFrames = 256,
    this.capturing = false,
    this.micHearsMusic,
  });

  final AudioStatusCode status;
  final String? message;
  final AudioInput input;
  final String player;

  /// What to add to a PCM chunk's [PcmChunk.timeNs] to get when it is heard (0 for the mic).
  final double latencyMs;
  final bool latencyEstimated;

  /// The output route's delay, whatever the input (for Settings' latency note).
  final double outputLatencyMs;

  /// speaker, wired, usb, line, hdmi, bluetooth, bluetoothLE, hearingAid, cast, airplay, other, unknown.
  final String route;
  final String routeName;
  final int sampleRate;
  final int chunkFrames;
  final bool capturing;

  /// iOS: false when the music goes to headphones, where the microphone can't hear it.
  final bool? micHearsMusic;

  factory AudioStatus.fromMap(Map<String, Object?> m) => AudioStatus(
        status: _enum(AudioStatusCode.values, m['status'], AudioStatusCode.off),
        message: m['message'] as String?,
        input: _enum(AudioInput.values, m['input'], AudioInput.playback),
        player: _s(m['player'], PlayerId.spotify),
        latencyMs: _d(m['latencyMs']),
        latencyEstimated: _b(m['latencyEstimated'], true),
        outputLatencyMs: _d(m['outputLatencyMs']),
        route: _s(m['route'], 'unknown'),
        routeName: _s(m['routeName']),
        sampleRate: _i(m['sampleRate'], 48000),
        chunkFrames: _i(m['chunkFrames'], 256),
        capturing: _b(m['capturing']),
        micHearsMusic: m['micHearsMusic'] as bool?,
      );

  Map<String, Object?> toMap() => {
        'status': status.name,
        'message': message,
        'input': input.name,
        'player': player,
        'latencyMs': latencyMs,
        'latencyEstimated': latencyEstimated,
        'outputLatencyMs': outputLatencyMs,
        'route': route,
        'routeName': routeName,
        'sampleRate': sampleRate,
        'chunkFrames': chunkFrames,
        'capturing': capturing,
        'micHearsMusic': micHearsMusic,
      };
}

/// Mono float PCM, analysed in memory and dropped. [timeNs] is the platform
/// monotonic time of the first sample: when it was mixed for output (playback
/// capture; heard [AudioStatus.latencyMs] later) or heard (microphone).
class PcmChunk {
  const PcmChunk({
    required this.sampleRate,
    required this.timeNs,
    required this.frames,
    this.seq = 0,
    this.restart = false,
  });

  final int sampleRate;
  final int timeNs;
  final Float32List frames;

  /// Increments per chunk; a gap means chunks were dropped.
  final int seq;

  /// First chunk after capture (re)started: the stream is discontinuous here.
  final bool restart;

  Duration get duration => Duration(microseconds: frames.length * 1000000 ~/ sampleRate);

  factory PcmChunk.fromMap(Map<String, Object?> m) => PcmChunk(
        sampleRate: _i(m['sampleRate'], 48000),
        timeNs: _i(m['timeNs']),
        frames: m['frames'] as Float32List? ?? Float32List(0),
        seq: _i(m['seq']),
        restart: _b(m['restart']),
      );

  Map<String, Object?> toMap() =>
      {'sampleRate': sampleRate, 'timeNs': timeNs, 'frames': frames, 'seq': seq, 'restart': restart};
}

// MARK: Relay

/// A message one engine sent to the others (Android: UI ↔ overlay), e.g. the album
/// palette the overlay computed, for the UI's swatches.
class RelayMessage {
  const RelayMessage(this.topic, this.payload, this.from);
  final String topic;
  final Object? payload;
  final String from;

  factory RelayMessage.fromMap(Map<String, Object?> m) =>
      RelayMessage(_s(m['topic']), m['payload'], _s(m['from'], 'native'));
}
