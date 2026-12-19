/// BeatBorder's platform layer as one Dart interface: the light, settings shared
/// across engines, the display, system state, now playing, audio and the relay
/// between Android's two engines. [MethodChannelBeatBorderPlatform] talks to the
/// Android and iOS runners; [FakeBeatBorderPlatform] stands in for tests, desktop
/// and web.
library;

import 'dart:async';

import 'package:flutter/services.dart';

import 'channels.dart';
import 'models.dart';

abstract class BeatBorderPlatform {
  // MARK: Platform

  Future<PlatformInfo> info();

  /// The platform monotonic clock now (see [ClockSample]).
  Future<ClockSample> clock();

  /// Opens a web link (release page, GitHub) in the browser.
  Future<bool> openUrl(Uri url);
  Future<bool> openSystemSettings(SystemSettingsPage page);

  Future<Map<PermissionKind, PermissionStatus>> permissions();
  Stream<Map<PermissionKind, PermissionStatus>> get permissionChanges;

  /// Shows the system prompt (or opens the Settings page, returning
  /// [PermissionStatus.pending]) for [kind].
  Future<PermissionStatus> requestPermission(PermissionKind kind);

  /// Asks where to save [json] (named [fileName], e.g. `My BeatBorder.beatborder.json`).
  Future<ThemeExportResult> exportTheme({required String json, required String fileName});

  /// Lets the user pick a theme file; its text, or null when cancelled.
  Future<String?> importTheme();

  /// iOS: keep the screen awake (the light is on screen). Android: no effect, false.
  Future<bool> setKeepScreenOn(bool on);

  // MARK: Settings (shared by every engine and the native side)

  /// Every setting: the Mac's defaults overlaid with what is stored.
  Future<Map<String, Object?>> settings();
  Future<void> setSetting(String key, Object? value);
  Future<void> setSettings(Map<String, Object?> values);

  /// Changes from any engine or the native side (tile, notification, boot, mini player).
  Stream<SettingsChange> get settingsChanges;

  // MARK: The light

  Future<GlowState> glowState();
  Stream<GlowState> get glowChanges;

  /// Android overlay: the frame rate to ask the display for (0 = no preference).
  Future<void> setFrameRate(double fps);

  /// Android: the native mini player's accent (the album palette's first colour), ARGB.
  Future<void> setMiniPlayerAccent(int argb);

  // MARK: Display and system

  Future<DisplayGeometry> display();
  Stream<DisplayGeometry> get displayChanges;

  Future<EnvironmentState> environment();
  Stream<EnvironmentState> get environmentChanges;

  // MARK: Now playing

  Future<NowPlayingState> nowPlaying();

  /// Listening starts the native monitor; cancelling the last listener stops it.
  Stream<NowPlayingState> get nowPlayingChanges;

  /// Returns `sent`, `opened` (nothing was running, so the player was opened, like
  /// the Mac) or `unavailable`.
  Future<String> playerCommand(PlayerCommand command, {Duration? position});
  Future<bool> openPlayer();
  Future<void> refreshNowPlaying();

  // MARK: Audio

  Future<AudioStatus> audioStatus();
  Stream<AudioStatus> get audioStatusChanges;

  /// Everything Beat Sync needs for the chosen input: RECORD_AUDIO and Android's
  /// capture consent, or iOS microphone access. Also marks the welcome flow's audio
  /// step as reached (the Mac's `wantsAudio`), so capture may start before onboarding
  /// is done.
  Future<AudioStatus> requestAudioAccess();

  /// [chunkFrames]: samples per PCM chunk (128...4096; the analysis hop).
  Future<AudioStatus> configureAudio({int? chunkFrames});

  /// PCM while capture runs (only sent while listened to).
  Stream<PcmChunk> get pcm;

  // MARK: Relay between engines

  Future<void> relay(String topic, Object? payload);
  Future<Object?> relayLatest(String topic);
  Stream<RelayMessage> get relayMessages;
}

/// The real implementation over MethodChannel / EventChannel.
class MethodChannelBeatBorderPlatform implements BeatBorderPlatform {
  /// [messenger]: a specific engine's messenger; the app's default one when null.
  MethodChannelBeatBorderPlatform({this.messenger});

  final BinaryMessenger? messenger;

  MethodChannel _ch(String name) => MethodChannel(name, const StandardMethodCodec(), messenger);

  late final _platform = _ch(BeatBorderChannels.platform);
  late final _settings = _ch(BeatBorderChannels.settings);
  late final _glow = _ch(BeatBorderChannels.glow);
  late final _display = _ch(BeatBorderChannels.display);
  late final _environment = _ch(BeatBorderChannels.environment);
  late final _nowPlaying = _ch(BeatBorderChannels.nowPlaying);
  late final _audio = _ch(BeatBorderChannels.audio);
  late final _relay = _ch(BeatBorderChannels.relay);

  /// One broadcast stream per event channel: a second `receiveBroadcastStream`
  /// would replace the first listener on the native side. The native side starts
  /// a stream when its first Dart listener arrives (sending the current state to
  /// it) and stops when the last one leaves; a later listener should read the
  /// current state with the matching getter.
  final _streams = <String, Stream<Map<String, Object?>>>{};

  Stream<Map<String, Object?>> _events(String name) => _streams.putIfAbsent(
        name,
        () => EventChannel(name, const StandardMethodCodec(), messenger)
            .receiveBroadcastStream()
            .map((e) => (e as Map).cast<String, Object?>()),
      );

  Future<Map<String, Object?>> _map(MethodChannel ch, String method, [Object? args]) async =>
      ((await ch.invokeMethod<Map<Object?, Object?>>(method, args)) ?? const {}).cast<String, Object?>();

  // Platform

  @override
  Future<PlatformInfo> info() async => PlatformInfo.fromMap(await _map(_platform, PlatformMethod.getInfo));

  @override
  Future<ClockSample> clock() async => ClockSample.fromMap(await _map(_platform, PlatformMethod.getClock));

  @override
  Future<bool> openUrl(Uri url) async =>
      await _platform.invokeMethod<bool>(PlatformMethod.openUrl, {'url': url.toString()}) ?? false;

  @override
  Future<bool> openSystemSettings(SystemSettingsPage page) async =>
      await _platform.invokeMethod<bool>(PlatformMethod.openSystemSettings, {'page': page.name}) ?? false;

  @override
  Future<Map<PermissionKind, PermissionStatus>> permissions() async =>
      parsePermissions(await _map(_platform, PlatformMethod.getPermissions));

  @override
  Stream<Map<PermissionKind, PermissionStatus>> get permissionChanges =>
      _events(BeatBorderEvents.permissions).map(parsePermissions);

  @override
  Future<PermissionStatus> requestPermission(PermissionKind kind) async {
    final s = await _platform.invokeMethod<String>(PlatformMethod.requestPermission, {'name': kind.name});
    return PermissionStatus.values.firstWhere((v) => v.name == s, orElse: () => PermissionStatus.notGranted);
  }

  @override
  Future<ThemeExportResult> exportTheme({required String json, required String fileName}) async {
    final s = await _platform.invokeMethod<String>(PlatformMethod.exportTheme, {'json': json, 'fileName': fileName});
    return s == 'saved' ? ThemeExportResult.saved : ThemeExportResult.cancelled;
  }

  @override
  Future<String?> importTheme() => _platform.invokeMethod<String>(PlatformMethod.importTheme);

  @override
  Future<bool> setKeepScreenOn(bool on) async =>
      await _platform.invokeMethod<bool>(PlatformMethod.setKeepScreenOn, {'on': on}) ?? false;

  // Settings

  @override
  Future<Map<String, Object?>> settings() => _map(_settings, SettingsMethod.getAll);

  @override
  Future<void> setSetting(String key, Object? value) =>
      _settings.invokeMethod<void>(SettingsMethod.set, {'key': key, 'value': value});

  @override
  Future<void> setSettings(Map<String, Object?> values) =>
      _settings.invokeMethod<void>(SettingsMethod.setMany, {'values': values});

  @override
  Stream<SettingsChange> get settingsChanges => _events(BeatBorderEvents.settings).map(SettingsChange.fromMap);

  // Glow

  @override
  Future<GlowState> glowState() async => GlowState.fromMap(await _map(_glow, GlowMethod.getState));

  @override
  Stream<GlowState> get glowChanges => _events(BeatBorderEvents.glow).map(GlowState.fromMap);

  @override
  Future<void> setFrameRate(double fps) => _glow.invokeMethod<void>(GlowMethod.setFrameRate, {'fps': fps});

  @override
  Future<void> setMiniPlayerAccent(int argb) =>
      _glow.invokeMethod<void>(GlowMethod.setMiniPlayerAccent, {'color': argb.toSigned(32)});

  // Display and environment

  @override
  Future<DisplayGeometry> display() async => DisplayGeometry.fromMap(await _map(_display, DisplayMethod.get));

  @override
  Stream<DisplayGeometry> get displayChanges => _events(BeatBorderEvents.display).map(DisplayGeometry.fromMap);

  @override
  Future<EnvironmentState> environment() async =>
      EnvironmentState.fromMap(await _map(_environment, EnvironmentMethod.get));

  @override
  Stream<EnvironmentState> get environmentChanges =>
      _events(BeatBorderEvents.environment).map(EnvironmentState.fromMap);

  // Now playing. Album art is sent only when it changes; keep the last one.

  String? _artworkKey;
  Uint8List? _artwork;

  NowPlayingState _parseNowPlaying(Map<String, Object?> m) {
    if (m['artworkIncluded'] == true) {
      _artworkKey = m['artworkKey'] as String?;
      _artwork = m['artwork'] as Uint8List?;
    } else if (m['artworkKey'] != _artworkKey) {
      // A key we have no bytes for (or none): don't show stale art.
      _artworkKey = m['artworkKey'] as String?;
      _artwork = null;
    }
    return NowPlayingState.fromMap(m, artwork: _artwork);
  }

  @override
  Future<NowPlayingState> nowPlaying() async => _parseNowPlaying(await _map(_nowPlaying, NowPlayingMethod.getState));

  @override
  Stream<NowPlayingState> get nowPlayingChanges => _events(BeatBorderEvents.nowPlaying).map(_parseNowPlaying);

  @override
  Future<String> playerCommand(PlayerCommand command, {Duration? position}) async =>
      await _nowPlaying.invokeMethod<String>(NowPlayingMethod.command, {
        'action': command.name,
        if (position != null) 'positionMs': position.inMilliseconds,
      }) ??
      'unavailable';

  @override
  Future<bool> openPlayer() async => await _nowPlaying.invokeMethod<bool>(NowPlayingMethod.openPlayer) ?? false;

  @override
  Future<void> refreshNowPlaying() => _nowPlaying.invokeMethod<void>(NowPlayingMethod.refresh);

  // Audio

  @override
  Future<AudioStatus> audioStatus() async => AudioStatus.fromMap(await _map(_audio, AudioMethod.getStatus));

  @override
  Stream<AudioStatus> get audioStatusChanges => _events(BeatBorderEvents.audioStatus).map(AudioStatus.fromMap);

  @override
  Future<AudioStatus> requestAudioAccess() async => AudioStatus.fromMap(await _map(_audio, AudioMethod.requestAccess));

  @override
  Future<AudioStatus> configureAudio({int? chunkFrames}) async =>
      AudioStatus.fromMap(await _map(_audio, AudioMethod.configure, {'chunkFrames': ?chunkFrames}));

  @override
  Stream<PcmChunk> get pcm => _events(BeatBorderEvents.pcm).map(PcmChunk.fromMap);

  // Relay

  @override
  Future<void> relay(String topic, Object? payload) =>
      _relay.invokeMethod<void>(RelayMethod.send, {'topic': topic, 'payload': payload});

  @override
  Future<Object?> relayLatest(String topic) => _relay.invokeMethod<Object?>(RelayMethod.latest, {'topic': topic});

  @override
  Stream<RelayMessage> get relayMessages => _events(BeatBorderEvents.relay).map(RelayMessage.fromMap);
}
