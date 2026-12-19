/// In-memory [BeatBorderPlatform] for tests, desktop, web and the Dart engine's
/// own development: settings with the Mac's defaults, controllable state streams,
/// and an optional synthetic drum loop on the PCM stream so the beat detector and
/// light engine can run without a phone or music app.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/settings.dart';
import 'beatborder_platform.dart';
import 'models.dart';

/// The Mac's registered defaults (Settings.swift), plus the mobile-only keys. The
/// native stores use the same table, so every engine starts from the same values.
const Map<String, Object> beatBorderSettingDefaults = {
  'enabled': true,
  'mode': 'musicSync',
  'colorSource': 'album',
  'colorStyle': 'vibrant',
  'whiteCoverAccents': false,
  'intensity': 0.85,
  'thickness': Settings.phoneDefaultThickness,
  'sensitivity': 0.6,
  'displays': 'all',
  'hdr': false,
  'customA': '#FF3CAC',
  'customB': '#2B86C5',
  'miniPlayer': false,
  'syncOffset': 0.0,
  'hideFromCapture': false,
  'movingLights': true,
  'equalizer': true,
  'showInDock': true,
  'quality': 'extreme',
  'frameRateLimit': 'infinite',
  'resolution': 'native',
  'reduceFlashing': false,
  'musicSource': 'automatic',
  'onboardingDone': false,
  'autoCheckUpdates': true,
  'hideStarPrompt': false,
  // Mobile only.
  'launchAtLogin': false,
  'audioInput': 'playback',
};

class FakeBeatBorderPlatform implements BeatBorderPlatform {
  FakeBeatBorderPlatform({
    PlatformInfo? info,
    Map<String, Object?> settings = const {},
    this.displayGeometry = const DisplayGeometry(
      widthPx: 1179,
      heightPx: 2556,
      devicePixelRatio: 3,
      refreshRate: 120,
      maxRefreshRate: 120,
      supportedRefreshRates: [60, 120],
      cornerRadii: CornerRadii.all(165),
      cornerSource: 'default',
    ),
  }) : platformInfo = info ??
            const PlatformInfo(
              platform: PlatformKind.fake,
              role: PlatformRole.app,
              capabilities: PlatformCapabilities(
                inAppGlow: true,
                microphoneCapture: true,
                nowPlayingPlayers: ['spotify', 'music'],
                transportControls: true,
                seek: true,
                themeFiles: true,
              ),
            ) {
    _settings.addAll(settings);
  }

  PlatformInfo platformInfo;
  DisplayGeometry displayGeometry;
  EnvironmentState environmentState = const EnvironmentState();
  NowPlayingState nowPlayingState = const NowPlayingState(access: PermissionStatus.granted);
  AudioStatus audio = const AudioStatus();
  Map<PermissionKind, PermissionStatus> permissionState = {
    for (final k in PermissionKind.values) k: PermissionStatus.notGranted,
  };

  /// What [exportTheme] wrote, and what [importTheme] returns next.
  String? exportedTheme;
  String? themeToImport;
  final List<Uri> openedUrls = [];
  final List<PlayerCommand> commands = [];
  final Map<String, Object?> _relayLatest = {};

  final _stopwatch = Stopwatch()..start();
  final Map<String, Object?> _settings = {};
  final _settingsCtl = StreamController<SettingsChange>.broadcast();
  final _permissionsCtl = StreamController<Map<PermissionKind, PermissionStatus>>.broadcast();
  final _glowCtl = StreamController<GlowState>.broadcast();
  final _displayCtl = StreamController<DisplayGeometry>.broadcast();
  final _environmentCtl = StreamController<EnvironmentState>.broadcast();
  final _nowPlayingCtl = StreamController<NowPlayingState>.broadcast();
  final _audioCtl = StreamController<AudioStatus>.broadcast();
  final _pcmCtl = StreamController<PcmChunk>.broadcast();
  final _relayCtl = StreamController<RelayMessage>.broadcast();

  int get _nowNs => _stopwatch.elapsedMicroseconds * 1000;

  // MARK: Test controls

  void emitDisplay(DisplayGeometry g) => _displayCtl.add(displayGeometry = g);
  void emitEnvironment(EnvironmentState e) => _environmentCtl.add(environmentState = e);
  void emitNowPlaying(NowPlayingState s) => _nowPlayingCtl.add(nowPlayingState = s);
  void emitAudioStatus(AudioStatus s) => _audioCtl.add(audio = s);
  void emitPcm(PcmChunk c) => _pcmCtl.add(c);
  void emitRelay(RelayMessage m) => _relayCtl.add(m);
  void emitPermissions(Map<PermissionKind, PermissionStatus> p) => _permissionsCtl.add(permissionState = p);

  /// Simulates a change made elsewhere (another engine, the tile...).
  void externalSettingsChange(Map<String, Object?> values, {String origin = 'native'}) =>
      _apply(values, origin);

  Timer? _beat;
  int _beatSample = 0;
  int _seq = 0;

  /// Feeds a drum loop (kick on every beat, hi-hat between) to [pcm] in real time,
  /// and reports a playing track and "listening".
  void startSyntheticBeat({double bpm = 120, int sampleRate = 48000, int chunkFrames = 256}) {
    stopSyntheticBeat();
    final rnd = math.Random(7);
    final beatLen = (sampleRate * 60 / bpm).round();
    final start = _nowNs;
    _beatSample = 0;
    var first = true;
    emitAudioStatus(AudioStatus(
        status: AudioStatusCode.listening, sampleRate: sampleRate, chunkFrames: chunkFrames, capturing: true));
    emitNowPlaying(NowPlayingState(
      access: PermissionStatus.granted,
      monitoring: true,
      running: true,
      anythingPlaying: true,
      installed: const ['spotify'],
      track: TrackInfo(
          player: PlayerId.spotify,
          id: 'synthetic:$bpm',
          title: 'Synthetic Beat',
          artist: '${bpm.round()} BPM',
          isPlaying: true,
          duration: const Duration(minutes: 3),
          positionTimeNs: start),
      trackChanged: true,
    ));
    _beat = Timer.periodic(Duration(microseconds: chunkFrames * 1000000 ~/ sampleRate), (_) {
      // Catch up to real time so timer jitter never drifts the stream.
      final due = ((_nowNs - start) * sampleRate / 1e9).floor();
      while (_beatSample + chunkFrames <= due) {
        final f = Float32List(chunkFrames);
        for (var i = 0; i < chunkFrames; i++) {
          final n = _beatSample + i;
          final inBeat = n % beatLen;
          final t = inBeat / sampleRate;
          final kick = math.sin(2 * math.pi * (50 + 90 * math.exp(-t * 30)) * t) * math.exp(-t * 9);
          final half = (n + beatLen ~/ 2) % beatLen / sampleRate;
          final hat = (rnd.nextDouble() * 2 - 1) * 0.25 * math.exp(-half * 60);
          f[i] = (0.8 * kick + hat).toDouble();
        }
        _pcmCtl.add(PcmChunk(
          sampleRate: sampleRate,
          timeNs: start + (_beatSample * 1e9 / sampleRate).round(),
          frames: f,
          seq: _seq++,
          restart: first,
        ));
        first = false;
        _beatSample += chunkFrames;
      }
    });
  }

  void stopSyntheticBeat() {
    _beat?.cancel();
    _beat = null;
  }

  // MARK: Platform

  @override
  Future<PlatformInfo> info() async => platformInfo;

  @override
  Future<ClockSample> clock() async => ClockSample(_nowNs);

  @override
  Future<bool> openUrl(Uri url) async {
    openedUrls.add(url);
    return true;
  }

  @override
  Future<bool> openSystemSettings(SystemSettingsPage page) async => true;

  @override
  Future<Map<PermissionKind, PermissionStatus>> permissions() async => Map.of(permissionState);

  @override
  Stream<Map<PermissionKind, PermissionStatus>> get permissionChanges => _permissionsCtl.stream;

  @override
  Future<PermissionStatus> requestPermission(PermissionKind kind) async {
    emitPermissions({...permissionState, kind: PermissionStatus.granted});
    return PermissionStatus.granted;
  }

  @override
  Future<ThemeExportResult> exportTheme({required String json, required String fileName}) async {
    exportedTheme = json;
    return ThemeExportResult.saved;
  }

  @override
  Future<String?> importTheme() async => themeToImport;

  @override
  Future<bool> setKeepScreenOn(bool on) async => platformInfo.capabilities.keepScreenOn;

  // MARK: Settings

  @override
  Future<Map<String, Object?>> settings() async => {...beatBorderSettingDefaults, ..._settings};

  @override
  Future<void> setSetting(String key, Object? value) async => _apply({key: value}, platformInfo.role.name);

  @override
  Future<void> setSettings(Map<String, Object?> values) async => _apply(values, platformInfo.role.name);

  void _apply(Map<String, Object?> values, String origin) {
    final changes = <String, Object?>{};
    for (final e in values.entries) {
      final before = _settings[e.key] ?? beatBorderSettingDefaults[e.key];
      if (e.value == null) {
        _settings.remove(e.key);
      } else {
        _settings[e.key] = e.value;
      }
      final now = _settings[e.key] ?? beatBorderSettingDefaults[e.key];
      if (now != before) changes[e.key] = now;
    }
    if (changes.isEmpty) return;
    _settingsCtl.add(SettingsChange(changes, origin));
    if (changes.containsKey('enabled')) _glowCtl.add(_glow());
  }

  @override
  Stream<SettingsChange> get settingsChanges => _settingsCtl.stream;

  // MARK: Glow, display, environment

  GlowState _glow() {
    final on = (_settings['enabled'] ?? beatBorderSettingDefaults['enabled']) == true;
    return GlowState(phase: on ? GlowPhase.on : GlowPhase.off, inApp: true, firstFrameRendered: on);
  }

  @override
  Future<GlowState> glowState() async => _glow();

  @override
  Stream<GlowState> get glowChanges => _glowCtl.stream;

  @override
  Future<void> setFrameRate(double fps) async {}

  @override
  Future<void> setMiniPlayerAccent(int argb) async {}

  @override
  Future<DisplayGeometry> display() async => displayGeometry;

  @override
  Stream<DisplayGeometry> get displayChanges => _displayCtl.stream;

  @override
  Future<EnvironmentState> environment() async => environmentState;

  @override
  Stream<EnvironmentState> get environmentChanges => _environmentCtl.stream;

  // MARK: Now playing

  @override
  Future<NowPlayingState> nowPlaying() async => nowPlayingState;

  @override
  Stream<NowPlayingState> get nowPlayingChanges => _nowPlayingCtl.stream;

  @override
  Future<String> playerCommand(PlayerCommand command, {Duration? position}) async {
    commands.add(command);
    final t = nowPlayingState.track;
    if (t == null) return 'unavailable';
    final playing = switch (command) {
      PlayerCommand.playPause => !t.isPlaying,
      PlayerCommand.play => true,
      PlayerCommand.pause => false,
      _ => t.isPlaying,
    };
    emitNowPlaying(NowPlayingState(
      access: nowPlayingState.access,
      monitoring: nowPlayingState.monitoring,
      activePlayer: nowPlayingState.activePlayer,
      running: true,
      anythingPlaying: playing,
      preferredPlayer: nowPlayingState.preferredPlayer,
      installed: nowPlayingState.installed,
      track: TrackInfo(
        player: t.player,
        id: t.id,
        title: t.title,
        artist: t.artist,
        album: t.album,
        isPlaying: playing,
        duration: t.duration,
        position: command == PlayerCommand.seek ? (position ?? Duration.zero) : t.positionAt(_nowNs),
        positionTimeNs: _nowNs,
      ),
      artworkKey: nowPlayingState.artworkKey,
      artwork: nowPlayingState.artwork,
      seek: command == PlayerCommand.seek || (playing && !t.isPlaying),
    ));
    return 'sent';
  }

  @override
  Future<bool> openPlayer() async => nowPlayingState.preferredPlayer != null;

  @override
  Future<void> refreshNowPlaying() async {}

  // MARK: Audio

  @override
  Future<AudioStatus> audioStatus() async => audio;

  @override
  Stream<AudioStatus> get audioStatusChanges => _audioCtl.stream;

  @override
  Future<AudioStatus> requestAudioAccess() async {
    emitPermissions({
      ...permissionState,
      PermissionKind.microphone: PermissionStatus.granted,
      PermissionKind.audioCapture: PermissionStatus.granted,
    });
    return audio;
  }

  @override
  Future<AudioStatus> configureAudio({int? chunkFrames}) async => audio;

  @override
  Stream<PcmChunk> get pcm => _pcmCtl.stream;

  // MARK: Relay

  @override
  Future<void> relay(String topic, Object? payload) async => _relayLatest[topic] = payload;

  @override
  Future<Object?> relayLatest(String topic) async => _relayLatest[topic];

  @override
  Stream<RelayMessage> get relayMessages => _relayCtl.stream;
}
