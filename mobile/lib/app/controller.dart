// The Mac's AppDelegate for the phone: it wires the platform layer to the core (settings, now
// playing and album colours, audio, system state, the display) and, where this engine draws the
// light, drives its frames.
//
// One controller runs per Flutter engine:
//  - iOS: the app's only engine shows the UI and draws the light (`light: true, audio: true`).
//  - Android, overlay engine (`overlayMain`): the brain while the light is on; it draws the light
//    over every app and analyses the music (`light: true, audio: true`).
//  - Android, UI engine (`main`): Settings, Welcome and the home screen. It follows now playing for
//    the artwork and the album swatches but leaves the audio and the light to the overlay engine.

import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../core/core.dart';
import '../platform/platform.dart';
import 'settings_sync.dart';

/// Decodes album art (PNG or JPEG bytes) and analyses it into the album palettes.
typedef ArtworkAnalyser = Future<AlbumPalettes> Function(Uint8List encoded);

/// Decodes with dart:ui's codecs to straight 8-bit RGBA, then analyses in another isolate (~0.1 s
/// for a 600 px cover), like the Mac's Palette.extractBoth off the main thread.
Future<AlbumPalettes> analyseArtworkInIsolate(Uint8List encoded) async {
  final codec = await ui.instantiateImageCodec(encoded);
  final frame = await codec.getNextFrame();
  final image = frame.image;
  final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  final w = image.width, h = image.height;
  image.dispose();
  codec.dispose();
  if (data == null || w == 0 || h == 0) return AlbumPalettes.empty;
  final rgba = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  return Isolate.run(() => BeatBorderCore.analyseArtwork(rgba, w, h));
}

class BeatBorderController extends ChangeNotifier {
  BeatBorderController._(this.platform, this.info, this.sync,
      {required this.drivesLight, required this.listensToAudio, ArtworkAnalyser? analyser})
      : _analyse = analyser ?? analyseArtworkInIsolate {
    core = BeatBorderCore(settings: sync.settings, conditions: conditions);
  }

  /// Connects to [platform]. [light]: this engine draws the light (frames, display geometry).
  /// [audio]: this engine analyses the music (PCM).
  static Future<BeatBorderController> start(
    BeatBorderPlatform platform, {
    required bool light,
    required bool audio,
    ArtworkAnalyser? analyser,
  }) async {
    final info = await platform.info();
    final sync = await SettingsSync.connect(platform, role: info.role.name);
    final c = BeatBorderController._(platform, info, sync,
        drivesLight: light, listensToAudio: audio, analyser: analyser);
    await c._connect();
    return c;
  }

  final BeatBorderPlatform platform;
  final PlatformInfo info;
  final SettingsSync sync;
  final bool drivesLight;
  final bool listensToAudio;
  final ArtworkAnalyser _analyse;
  final PlatformConditions conditions = PlatformConditions();
  late final BeatBorderCore core;

  Settings get settings => sync.settings;
  PlatformCapabilities get capabilities => info.capabilities;
  bool get isIOS => info.platform == PlatformKind.ios;
  bool get isAndroid => info.platform == PlatformKind.android;

  // MARK: Platform state (what the UI shows)

  NowPlayingState nowPlaying = const NowPlayingState();
  AudioStatus audio = const AudioStatus();
  EnvironmentState environment = const EnvironmentState();
  DisplayGeometry? display;
  GlowState glow = const GlowState();
  Map<PermissionKind, PermissionStatus> permissions = const {};

  /// The player whose music drives the light (NowPlayingMonitor.activePlayer.name).
  String get playerName => PlayerId.displayName(nowPlaying.track?.player ?? nowPlaying.activePlayer);

  /// The app to open, or null when none is installed (NowPlayingMonitor.preferredPlayer).
  String? get preferredPlayerName =>
      nowPlaying.preferredPlayer == null ? null : PlayerId.displayName(nowPlaying.preferredPlayer!);

  /// The album's colours as the rim shows them (NowPlayingMonitor.palette), empty without art.
  List<BBColor> get albumColors => [for (final r in core.displayPalette) r.color];

  /// The swatch for a colour source, as the Mac's menu and Settings draw it.
  List<BBColor> swatchColors(ColorSource c) => switch (c) {
        ColorSource.album => albumColors.isEmpty ? LightEngine.fallbackPalette : albumColors,
        ColorSource.custom => [settings.customA, settings.customB],
        _ => c.preset ?? const [],
      };

  final _subs = <StreamSubscription<Object?>>[];
  bool _disposed = false;

  Future<void> _connect() async {
    settings.addListener(_settingsChanged);
    _subs.add(core.soundStarted.listen((_) => wake()));

    final results = await Future.wait<Object?>([
      platform.nowPlaying(),
      platform.audioStatus(),
      platform.environment(),
      platform.glowState(),
      platform.permissions(),
      if (drivesLight) platform.display(),
    ]);
    _nowPlayingChanged(results[0] as NowPlayingState);
    _audioChanged(results[1] as AudioStatus);
    _environmentChanged(results[2] as EnvironmentState);
    glow = results[3] as GlowState;
    permissions = results[4] as Map<PermissionKind, PermissionStatus>;
    if (drivesLight) display = results[5] as DisplayGeometry;

    _subs
      ..add(platform.nowPlayingChanges.listen(_nowPlayingChanged))
      ..add(platform.audioStatusChanges.listen(_audioChanged))
      ..add(platform.environmentChanges.listen(_environmentChanged))
      ..add(platform.glowChanges.listen((g) {
        glow = g;
        _changed();
      }))
      ..add(platform.permissionChanges.listen((p) {
        permissions = p;
        _changed();
      }));
    if (drivesLight) {
      _subs.add(platform.displayChanges.listen((g) {
        display = g;
        _changed();
        wake();
      }));
    }
    if (listensToAudio) {
      _subs.add(platform.pcm.listen(_pcm));
      _hop = settings.quality.analysisHop;
      unawaited(_configureChunks());
    }
    if (drivesLight) {
      _ticker = Ticker(_onTick, debugLabel: 'BeatBorder light');
      _updateVisibility();
      wake();
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _settingsChanged() {
    if (listensToAudio && settings.quality.analysisHop != _hop) {
      _hop = settings.quality.analysisHop;
      unawaited(_configureChunks());
    }
    _updateVisibility();
    _accentMaybeChanged();
    _changed();
    wake();
  }

  // MARK: Now playing and album colours

  String? _artworkKey;
  int _artworkSeq = 0;

  void _nowPlayingChanged(NowPlayingState s) {
    nowPlaying = s;
    final t = s.track;
    core.setTrack(t == null
        ? null
        : NowPlayingTrack(
            player: t.player,
            id: t.id,
            name: t.title,
            artist: t.artist,
            album: t.album,
            artworkKey: s.artworkKey,
            isPlaying: t.isPlaying,
            duration: t.duration.inMicroseconds / 1e6,
            position: t.position.inMicroseconds / 1e6,
            fetchedAt: t.positionTimeNs / 1e9,
          ));
    if (s.seek) core.notifySeek();
    if (t == null) {
      // Nothing playing anywhere: no album colours (NowPlayingMonitor.publishActive).
      _artworkKey = null;
      _artworkSeq++;
    } else if (s.artworkKey != _artworkKey && s.artwork != null) {
      // New art: the previous album's colours stay until it's analysed, as on the Mac.
      _artworkKey = s.artworkKey;
      unawaited(_analyseArtwork(s.artwork!, ++_artworkSeq));
    }
    _accentMaybeChanged();
    _changed();
    wake();
  }

  Future<void> _analyseArtwork(Uint8List bytes, int seq) async {
    AlbumPalettes palettes;
    try {
      palettes = await _analyse(bytes);
    } catch (_) {
      return; // undecodable art: keep what's lit
    }
    if (_disposed || seq != _artworkSeq) return;
    core.setAlbumPalettes(palettes);
    _accentMaybeChanged();
    _changed();
    wake();
  }

  int? _sentAccent;

  /// Android's native mini player takes the album's first colour as its accent (the Mac's
  /// MiniPlayerModel.accent), white without art.
  void _accentMaybeChanged() {
    if (!drivesLight || !capabilities.miniPlayerOverlay) return;
    final colors = albumColors;
    final argb = colors.isEmpty ? 0xFFFFFFFF : _argb(colors.first);
    if (argb == _sentAccent) return;
    _sentAccent = argb;
    unawaited(platform.setMiniPlayerAccent(argb));
  }

  static int _argb(BBColor c) {
    final v = c.rgb;
    int b(double x) => (x.clamp(0.0, 1.0) * 255).round();
    return 0xFF000000 | b(v.x) << 16 | b(v.y) << 8 | b(v.z);
  }

  Future<String> command(PlayerCommand c) => platform.playerCommand(c);
  Future<bool> openPlayer() => platform.openPlayer();

  // MARK: Audio

  int _hop = 256;
  int? _sampleRate;

  Future<void> _configureChunks() async {
    try {
      await platform.configureAudio(chunkFrames: _hop);
    } catch (_) {}
  }

  void _pcm(PcmChunk c) {
    if (c.restart || c.sampleRate != _sampleRate) {
      _sampleRate = c.sampleRate;
      core.configureAudio(sampleRate: c.sampleRate.toDouble());
    }
    core.processPcm(c.frames, bufferStart: c.timeNs / 1e9);
  }

  void _audioChanged(AudioStatus s) {
    audio = s;
    // Beats are stamped for when they're heard: the output's delay after capture (0 for a mic).
    core.setOutputLatency(s.latencyMs / 1000);
    _changed();
  }

  // MARK: System state

  /// The light is hidden while the screen is recorded or shared and the user asked for that.
  bool get hiddenFromCapture => settings.hideFromCapture && (environment.screenRecording ?? false);

  /// Whether the light can be seen now (not hidden, screen on and unlocked).
  final ValueNotifier<bool> lightVisible = ValueNotifier(true);

  void _environmentChanged(EnvironmentState e) {
    environment = e;
    conditions
      ..reduceMotion = e.reduceMotion
      ..dimFlashingLights = e.dimFlashingLights ?? false
      ..lowPowerMode = e.powerSave
      ..thermalSerious = e.thermal.index >= ThermalLevel.serious.index;
    _updateVisibility();
    _changed();
    wake();
  }

  void _updateVisibility() {
    final e = environment;
    lightVisible.value = !hiddenFromCapture && e.screenOn && !e.locked;
    if (!lightVisible.value) _ticker?.stop();
  }

  // MARK: The light's frames

  /// The current frame; the light repaints whenever it changes.
  final ValueNotifier<LightFrame> frame = ValueNotifier(LightFrame());

  Ticker? _ticker;
  double _rate = 60;
  double? _lastDrawnVsync;
  double _lastShown = 0;
  double _clockOffset = 0;
  bool _clockChecked = false;
  int _clockSamples = 0;
  double? _clockBest;

  /// Frames are being drawn (false: the light is still, nothing runs).
  bool get ticking => _ticker?.isActive ?? false;

  /// Display refresh rate (Hz).
  double get refreshRate => math.max(display?.refreshRate ?? 60, 1);

  /// Something changed (settings, palette, display, sound started): make sure frames render.
  void wake() {
    final t = _ticker;
    if (t == null || _disposed || !lightVisible.value || t.isActive) return;
    // A starting rate that never exceeds an explicit cap; the next frame picks the real rate.
    _rate = math.min(settings.frameRateLimit.fps ?? 60, 60);
    _lastDrawnVsync = null;
    t.start();
  }

  void _onTick(Duration _) {
    final stamp = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final vsync = stamp.inMicroseconds / 1e6;
    if (!_clockChecked) _checkClock(vsync);
    // Draw at the engine's wanted rate: skip vsyncs until a frame is due.
    final last = _lastDrawnVsync;
    if (last != null && _rate < refreshRate - 0.5 && vsync - last < 1 / _rate - 0.5 / refreshRate) return;
    _lastDrawnVsync = vsync;
    renderAt(vsync + _clockOffset + presentDelay);
  }

  /// Seconds from a frame's vsync until it is on the glass: Android measures it (API 33+);
  /// otherwise two refresh periods (the Mac: the link's target time plus the compositor's delay).
  double get presentDelay {
    final ns = display?.presentDelayNs;
    if (ns != null && ns > 0 && ns < 200e6) return ns / 1e9;
    return 2 / refreshRate;
  }

  /// The platform's PCM clock and Flutter's frame clock are the same monotonic clock (PLATFORM.md).
  /// Checked over the first frames; if they differ (an emulator restored from a snapshot, the fake),
  /// the offset is measured instead. Each sample is late by the time from the vsync to the reply,
  /// so the smallest of them is the closest.
  void _checkClock(double vsync) {
    _clockSamples++;
    if (_clockSamples >= 8) _clockChecked = true;
    final last = _clockChecked;
    platform.clock().then((c) {
      final diff = c.monotonicNs / 1e9 - vsync;
      if (_clockBest == null || diff < _clockBest!) _clockBest = diff;
      final best = _clockBest!;
      _clockOffset = best.abs() < 0.25 ? 0 : best;
      if (kDebugMode && last) {
        debugPrint('BeatBorder clock: platform - vsync = ${(best * 1000).toStringAsFixed(2)} ms'
            '${_clockOffset == 0 ? ' (same clock)' : ' (offset applied)'}');
      }
    }, onError: (Object _) {});
  }

  /// Computes the frame shown at [shownAt] (seconds, PCM clock) and paces the ticker: the engine
  /// asks for 0 frames a second when nothing moves, which stops it until the next wake.
  @visibleForTesting
  LightFrame renderAt(double shownAt) {
    final t = shownAt > _lastShown ? shownAt : _lastShown + 1e-4;
    _lastShown = t;
    final f = core.frame(t);
    frame.value = f;
    final wanted = core.wantedFrameRate;
    _rate = wanted > 0 ? math.min(wanted, refreshRate) : 0;
    if (wanted <= 0) _ticker?.stop();
    _requestDisplayRate(wanted);
    return f;
  }

  // Android: the overlay window's preferred refresh rate follows the light, raised at once and
  // lowered only after two seconds, so a short pause doesn't switch the panel 120 → 60 → 120 Hz.
  double _displayRate = -1;
  double _lowerSince = -1;

  void _requestDisplayRate(double wanted) {
    if (!capabilities.overlay) return;
    final g = display;
    final rates = [...?g?.supportedRefreshRates]..sort();
    final max = g?.maxRefreshRate ?? 60;
    double target;
    if (wanted <= 0) {
      target = 0; // no preference while still
    } else if (wanted >= max || rates.isEmpty) {
      target = max;
    } else {
      target = rates.firstWhere((r) => r >= wanted - 0.5, orElse: () => max);
    }
    if (target == _displayRate) {
      _lowerSince = -1;
      return;
    }
    final now = _lastShown;
    // Stopping: no frame follows to apply a deferred change, so let go of the rate now.
    if (_displayRate > 0 && target > 0 && target < _displayRate) {
      if (_lowerSince < 0) _lowerSince = now;
      if (now - _lowerSince < 2) return;
    }
    _lowerSince = -1;
    _displayRate = target;
    unawaited(platform.setFrameRate(target));
  }

  // MARK: Lifecycle

  @override
  void dispose() {
    _disposed = true;
    _ticker?.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    settings.removeListener(_settingsChanged);
    core.dispose();
    unawaited(sync.dispose());
    frame.dispose();
    lightVisible.dispose();
    super.dispose();
  }
}
