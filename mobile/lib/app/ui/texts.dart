// Every text the app shows, next to the Mac's (StatusMenu.swift, SettingsWindow.swift,
// Welcome.swift, MiniPlayer.swift, Updater.swift). Word for word, except where the Mac names
// something only a Mac has (the menu bar, the Dock, login items, System Settings, Retina, Display
// P3 output, System Audio Recording): there the phone's own equivalent is named, the way the
// Windows and Linux ports do it. Plain data, so tests can check it without widgets.

import '../../core/settings.dart';
import '../../platform/models.dart';

enum Phone { android, ios }

class Texts {
  const Texts(this.phone);

  final Phone phone;

  bool get _android => phone == Phone.android;

  static const appName = 'BeatBorder';
  static const starLink = 'Star BeatBorder on GitHub';
  static const starUrl = 'https://github.com/johansimn/BeatBorder';
  static const releasesUrl = 'https://github.com/johansimn/BeatBorder/releases/latest';

  // MARK: Settings (SettingsWindow.swift)

  static const settingsTitle = 'BeatBorder Settings';
  static const general = 'General', light = 'Light', performance = 'Performance', theme = 'Theme';
  static const beat = 'Beat', displays = 'Displays', updates = 'Updates', accessibility = 'Accessibility';
  static const lightOn = 'Light on', musicFrom = 'Music from', showInDock = 'Show in Dock', miniPlayer = 'Mini player';
  static const animation = 'Animation', colors = 'Colors', colorMatch = 'Color match';
  static const whiteCoverAccents = 'Use accent colors on white covers';
  static const gradientStart = 'Gradient start', gradientEnd = 'Gradient end';
  static const glow = 'Glow', movingLights = 'Moving lights', equalizerEdges = 'Equalizer edges';
  static const quality = 'Quality', frameRate = 'Frame rate', resolution = 'Resolution';
  static const exportTheme = 'Export Theme…', importTheme = 'Import Theme…';
  static const beatPunch = 'Beat punch', beatTiming = 'Beat timing';
  static const earlier = '5 ms Earlier', later = '5 ms Later', reset = 'Reset';
  static const showOn = 'Show on', hdrGlow = 'HDR glow', hideFromCapture = 'Hide glow in screen recordings';
  static const autoCheck = 'Check for updates automatically', checkForUpdates = 'Check for Updates…';
  static const updatesCaption = 'BeatBorder checks GitHub for a newer release once a day.';
  static const reduceFlashing = 'Reduce flashing', dismiss = 'Dismiss';

  static String widthTitle(AnimationMode mode) => mode == AnimationMode.lumn ? 'Thickness' : 'Width';

  /// "57 %": the Glow slider (0.2 ... 1.5 shown as a share of the maximum).
  static String glowValue(double v) => '${_round(v / 1.5 * 100)} %';
  static String widthValue(double v) => '${_round(v)} pt';
  static String punchValue(double v) => v < 0.01 ? 'No flashes' : '${_round(v * 100)} %';

  static String timingValue(double value) {
    final ms = _round(value);
    if (ms == 0) return 'Automatic';
    return '${ms.abs()} ms ${ms < 0 ? 'earlier' : 'later'}';
  }

  /// Swift's `.rounded()` (half away from zero).
  static int _round(double v) => v < 0 ? -((-v) + 0.5).floor() : (v + 0.5).floor();

  String get launchAtLogin => _android ? 'Launch at startup' : 'Launch at login';
  String? get launchAtLoginReason => _android ? null : "iOS doesn't let apps open by themselves.";
  String get showInDockReason => _android
      ? 'Android has no Dock: the Quick Settings tile turns the light on or off.'
      : 'iOS has no Dock: opening BeatBorder turns the light on.';
  String? get musicFromReason => _android ? null : 'iOS lets BeatBorder read Apple Music only.';
  String get showOnReason => 'A phone has one display.';
  static const hdrReason = 'HDR glow is macOS-only.';

  String hideFromCaptureNote({required bool available}) {
    if (!available) return 'Needs Android 15 or newer.';
    return _android
        ? 'The light hides while the screen is recorded or cast.'
        : 'The light hides while the screen is recorded, mirrored or shared.';
  }

  String get themeCaption =>
      'Save your look as a small JSON file, or import one someone shared. Themes carry colors, '
      'animation, width, glow, quality, frame rate, resolution and beat feel; permissions and '
      'displays stay on this phone.';

  String qualityNote(Quality q) => switch (q) {
        Quality.low => 'Lower shader detail and lower-resolution Native rendering. Easiest on the battery.',
        Quality.normal => 'Standard shader detail and beat analysis.',
        Quality.extreme => 'Highest shader detail and fastest beat analysis. 16-bit Display P3 color is macOS-only.',
      };

  String get _powerLimits => _android ? 'Battery Saver and thermal limits still apply.' : 'Low Power Mode and thermal limits still apply.';

  String frameRateNote(FrameRateLimit r) => r == FrameRateLimit.infinite
      ? "No software cap. Runs at your display's maximum refresh rate while the light moves; slow rest states stay low. $_powerLimits"
      : 'Caps the light at ${r.rawValue} fps while music plays, limited by your display. $_powerLimits';

  String resolutionNote(RenderResolution r) => switch (r) {
        RenderResolution.native =>
          _android ? "Matches your display's native resolution." : "Matches your display's Retina backing resolution.",
        RenderResolution.k4 || RenderResolution.k5 || RenderResolution.k6 || RenderResolution.k8 =>
          'Renders the glow at ${r.title} and supersamples on smaller displays when needed. Uses more GPU memory.',
        _ => 'Renders the glow at ${r.title} and scales the long edge to it.',
      };

  /// SettingsView.latencyNote. [latencyMs]: the output delay compensated (0 when unknown).
  String latencyNote({required String player, required int latencyMs, required bool microphone}) {
    if (microphone) {
      return 'BeatBorder hears the music through the microphone, just as you do. Use Beat Timing to move the flash earlier or later.';
    }
    if (latencyMs > 0) {
      return "$player's output delay of $latencyMs ms is compensated automatically. Use Beat Timing to move the flash earlier or later.";
    }
    return 'The output delay of your speakers or headphones is compensated automatically. Use Beat Timing to move the flash earlier or later.';
  }

  /// SettingsView.beatStatusText.
  String beatStatus(AudioStatus s, {required String player, required AnimationMode mode}) {
    final mic = s.input == AudioInput.microphone;
    return switch (s.status) {
      AudioStatusCode.listening => mic ? 'Listening to the room' : 'Listening to $player',
      AudioStatusCode.waiting => 'Waiting for music',
      AudioStatusCode.silent => 'Ready',
      AudioStatusCode.denied => _android && !mic ? "Can't hear $player" : 'Needs audio access',
      AudioStatusCode.needsPermission => 'Needs audio access',
      AudioStatusCode.needsConsent => 'Needs your OK to hear $player',
      AudioStatusCode.failed => s.message ?? 'Unavailable',
      AudioStatusCode.off => mode.needsBeat ? 'Off' : 'Off (choose Music Sync, Constellation or Lumn)',
    };
  }

  static const openPrivacySettings = 'Open Privacy Settings', allowAudio = 'Allow…', useMicrophone = 'Use Microphone';
  static const listenTo = 'Listen to';
  static String audioInputTitle(AudioInput i) => i == AudioInput.microphone ? 'Microphone' : 'Music App';

  String get reduceFlashingFooter => _android
      ? "The light never flashes more than three times a second. Reduce Flashing makes every change gentle; it's also on whenever Remove animations is on in Android's accessibility settings."
      : "The light never flashes more than three times a second. Reduce Flashing makes every change gentle; it's also on whenever Reduce Motion or Dim Flashing Lights is on in Settings → Accessibility.";

  // MARK: Status menu (StatusMenu.swift)

  static const lightOnMenu = 'Light On', pickStart = 'Pick Gradient Start Color…', pickEnd = 'Pick Gradient End Color…';
  static const settingsMenu = 'Settings…';
  static const previousTrack = 'Previous Track', nextTrack = 'Next Track', play = 'Play', pause = 'Pause';
  static String notPlaying(String player) => "$player isn't playing anything";
  static String openPlayer(String player) => 'Open $player';
  String get installPlayer =>
      _android ? 'Install Spotify or Apple Music to sync with music' : 'Install Apple Music to sync with music';
  static String allowRead(String player) => 'Allow BeatBorder to Read $player…';
  static String nowPlayingLabel(String title, String artist) => 'Now playing: $title by $artist';

  /// StatusMenu.audioStatusItem, with the phone's extra states.
  String beatSyncLine(AudioStatus s, {required String player, required bool playerRunning, required AnimationMode mode}) {
    final mic = s.input == AudioInput.microphone;
    return switch (s.status) {
      AudioStatusCode.listening => 'Beat Sync: listening to ${mic ? 'the room' : player}',
      AudioStatusCode.waiting => playerRunning ? 'Beat Sync: press play in $player' : 'Beat Sync: waiting for music',
      AudioStatusCode.silent => 'Beat Sync: ready',
      AudioStatusCode.denied =>
        _android && !mic ? "Beat Sync can't hear $player" : 'Beat Sync needs audio access — Open Settings…',
      AudioStatusCode.needsPermission => 'Beat Sync needs audio access — Allow…',
      AudioStatusCode.needsConsent => 'Beat Sync needs your OK to hear $player — Allow…',
      AudioStatusCode.failed => 'Beat Sync unavailable: ${s.message ?? ''}',
      AudioStatusCode.off =>
        mode.needsBeat ? 'Beat Sync: off' : 'Beat Sync: off (choose Music Sync, Constellation or Lumn)',
    };
  }

  // MARK: Welcome (Welcome.swift)

  static const welcomeTitle = 'Welcome to BeatBorder';
  static const allow = 'Allow', allowed = 'Allowed', done = 'Done';
  static const seeWhatsPlaying = "See what's playing", moveWithTheBeat = 'Move with the beat';
  static const showTheLight = 'Show the light';

  String get welcomeSubtitle => _android
      ? "A neon glow around your screen in the colors of what's playing, moving with the music. Three quick permissions make it work."
      : "A neon glow around your screen in the colors of what's playing, moving with the music. Two quick permissions make it work.";

  static String appList(List<String> installed) =>
      installed.isEmpty ? 'Spotify or Apple Music' : installed.join(' and ');

  String get overlayDetail =>
      'BeatBorder draws its glow around the edge of the screen, over your other apps. Android calls this Display over other apps.';

  String playerDetail(String apps) => _android
      ? 'BeatBorder reads the song and its album art from $apps, and lets you play, pause and skip from BeatBorder. Android calls this Notification access.'
      : 'BeatBorder reads the song and its album art from Apple Music, and lets you play, pause and skip from BeatBorder. iOS calls this Media & Apple Music.';

  String audioDetail(String apps) => _android
      ? 'BeatBorder listens to $apps only, live and in memory. Nothing is recorded or saved. Android asks whether BeatBorder may record or cast; only the sound is used.'
      : 'BeatBorder listens to the music playing around you through the microphone, live and in memory. Nothing is recorded or saved. Optional: without it the light breathes instead.';

  String get loginToggle => 'Open BeatBorder when the phone starts';

  String get welcomeFooter => _android
      ? 'Turn the light on or off from Quick Settings or its notification; open BeatBorder for more.'
      : 'Opening BeatBorder turns the light on; tap the screen for the controls.';

  String get overlayDenied =>
      "Android didn't allow it. Turn on BeatBorder in Settings → Apps → Display over other apps.";
  String get playerDenied => _android
      ? "Android didn't allow it. Turn on BeatBorder in Settings → Notifications → Device & app notifications."
      : "iOS didn't allow it. Turn on Media & Apple Music for BeatBorder in Settings → Privacy & Security.";
  String get playerNoAnswer => _android
      ? 'No answer yet. Allow it on the page that opened, then come back.'
      : 'No answer yet. Try again, or allow it in Settings → Privacy & Security → Media & Apple Music.';
  String get audioDenied => _android
      ? "Android didn't allow it. Press Allow to ask again."
      : "iOS didn't allow it. Turn on the Microphone for BeatBorder in Settings → Privacy & Security.";
  static String pressPlay(String player) => 'Allowed? Press play in $player and the light starts moving.';
  String get noPlayerInstalled =>
      _android ? 'Install Spotify or use Apple Music, then come back.' : 'Install Apple Music, then come back.';
  static String opening(String player) => "Opening $player… press Allow again once it's open.";

  // MARK: Mini player (MiniPlayer.swift)

  static const nothingPlaying = 'Nothing playing';
  static String notOpen(String player) => "$player isn't open";
  static const hideMiniPlayer = 'Hide Mini Player', playbackPosition = 'Playback position';

  /// Duration formatted like `.time(pattern: .minuteSecond)` / `.hourMinuteSecond`.
  static String time(double seconds) {
    final s = seconds.isFinite && seconds > 0 ? seconds.floor() : 0;
    String two(int v) => v.toString().padLeft(2, '0');
    if (seconds >= 3600) return '${s ~/ 3600}:${two(s ~/ 60 % 60)}:${two(s % 60)}';
    return '${s ~/ 60}:${two(s % 60)}';
  }

  // MARK: Updates and themes (Updater.swift, Theme.swift)

  static const ok = 'OK', later_ = 'Later', viewRelease = 'View Release';
  String get installUpdate => _android ? 'Download Update' : 'View Release';
  static const updateFailedTitle = "Couldn't check for updates";
  static const exportFailedTitle = "Couldn't export the theme";
  static const themeExported = 'Theme exported';
  static const pickStartTitle = 'Gradient Start Color', pickEndTitle = 'Gradient End Color';
}
