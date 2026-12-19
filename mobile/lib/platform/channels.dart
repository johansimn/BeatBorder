/// Names of BeatBorder's platform channels. The Kotlin (`Channels.kt`) and Swift
/// (`BeatBorderPlatform.swift`) runners use the same strings; PLATFORM.md documents
/// every method, argument and payload.
library;

/// Method channels (request / response).
abstract final class BeatBorderChannels {
  static const platform = 'beatborder/platform';
  static const settings = 'beatborder/settings';
  static const glow = 'beatborder/glow';
  static const display = 'beatborder/display';
  static const environment = 'beatborder/environment';
  static const nowPlaying = 'beatborder/nowplaying';
  static const audio = 'beatborder/audio';
  static const relay = 'beatborder/relay';
}

/// Event channels. Each sends its current state as soon as it is listened to
/// (except settings, PCM and relay, which only carry changes), then every change.
abstract final class BeatBorderEvents {
  static const settings = 'beatborder/settings/events';
  static const permissions = 'beatborder/platform/permissions';
  static const glow = 'beatborder/glow/events';
  static const display = 'beatborder/display/events';
  static const environment = 'beatborder/environment/events';
  static const nowPlaying = 'beatborder/nowplaying/events';
  static const audioStatus = 'beatborder/audio/status';
  static const pcm = 'beatborder/audio/pcm';
  static const relay = 'beatborder/relay/events';
}

/// Method names, grouped by channel.
abstract final class PlatformMethod {
  static const getInfo = 'getInfo';
  static const getClock = 'getClock';
  static const openUrl = 'openUrl';
  static const openSystemSettings = 'openSystemSettings';
  static const getPermissions = 'getPermissions';
  static const requestPermission = 'requestPermission';
  static const exportTheme = 'exportTheme';
  static const importTheme = 'importTheme';
  static const setKeepScreenOn = 'setKeepScreenOn';
}

abstract final class SettingsMethod {
  static const getAll = 'getAll';
  static const set = 'set';
  static const setMany = 'setMany';
}

abstract final class GlowMethod {
  static const getState = 'getState';
  static const setFrameRate = 'setFrameRate';
  static const setMiniPlayerAccent = 'setMiniPlayerAccent';
}

abstract final class DisplayMethod {
  static const get = 'get';
}

abstract final class EnvironmentMethod {
  static const get = 'get';
}

abstract final class NowPlayingMethod {
  static const getState = 'getState';
  static const command = 'command';
  static const openPlayer = 'openPlayer';
  static const refresh = 'refresh';
}

abstract final class AudioMethod {
  static const getStatus = 'getStatus';
  static const requestAccess = 'requestAccess';
  static const configure = 'configure';
}

abstract final class RelayMethod {
  static const send = 'send';
  static const latest = 'latest';
}

/// The Dart entry point the Android overlay engine runs. It must be a top-level
/// function in the app's main library (lib/main.dart), annotated
/// `@pragma('vm:entry-point')`.
const overlayEntryPoint = 'overlayMain';
