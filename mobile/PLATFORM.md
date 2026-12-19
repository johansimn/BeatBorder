# BeatBorder mobile: platform layer

The native side of the Flutter app: what Android and iOS provide to Dart, how it maps to the
Mac app (`Sources/*.swift`), and what each platform can't do.

- Android: `android/app/src/main/kotlin/local/beatborder/app/` (Kotlin, no plugins)
- iOS: `ios/Runner/Platform/` (Swift, no plugins, no CocoaPods), wired in `ios/Runner/AppDelegate.swift`
- Dart: `lib/platform/` (`import 'package:beatborder_mobile/platform/platform.dart';`)

## For the app (Dart)

```dart
import 'package:beatborder_mobile/platform/platform.dart';

final p = beatBorderPlatform;          // MethodChannel implementation on Android/iOS, fake elsewhere
final info = await p.info();           // platform, role (ui / overlay / app), capabilities
p.settingsChanges.listen(...);         // settings live in native code, shared by every engine
p.pcm.listen((chunk) => ...);          // mono float32 PCM with a monotonic timestamp
```

`BeatBorderPlatform` (abstract) is the whole API; `MethodChannelBeatBorderPlatform` talks to the
native side; `FakeBeatBorderPlatform` runs anywhere (tests, desktop) and can emit any state,
including a synthetic beat (`startSyntheticBeat(bpm: 120)`). Assign `beatBorderPlatform = fake`
in tests.

### Two engines on Android, one on iOS

| | Android | iOS |
|---|---|---|
| Light | Its own Flutter engine (`overlayMain`) in a full-screen, click-through overlay window owned by `GlowService`, over every app | Drawn by the app itself, full screen, inside BeatBorder |
| UI | `MainActivity`'s engine (`main`) | Same engine |
| `info().role` | `ui` or `overlay` | `app` |
| `capabilities.inAppGlow` | false | true |

**The lead must add the overlay entry point to `lib/main.dart`:**

```dart
@pragma('vm:entry-point')
void overlayMain() { /* runApp(the renderer) — transparent background, no UI */ }
```

Android starts it by name in the main library. Until it exists, the overlay window stays empty.
`lib/platform/overlay_placeholder.dart` is a stand-in (a hue-cycling test border that follows the
screen's corners, rings each cut-out, and shows PCM arrival) plus a channel harness `main()`:
`flutter run -t lib/platform/overlay_placeholder.dart`. Replace it with the real renderer.

On Android the overlay engine is the brain while the light is on (it receives PCM, now playing,
display and environment like the UI engine); both engines read and write the same native settings
store and see each other's changes on `settingsChanges` (with `origin` = the writer's role). The
`relay` channel passes anything else between them (`relay(topic, payload)`, `relayLatest(topic)`,
`relayMessages`); the sender doesn't get its own message. On iOS there is one engine, so relay only
remembers and echoes (`from: "app"`).

### Clock

All `*Ns` timestamps (PCM `timeNs`, track `positionTimeNs`, `getClock().monotonicNs`) are on the
clock behind Flutter's engine time (`std::chrono::steady_clock`): `System.nanoTime()` /
CLOCK_MONOTONIC on Android, CLOCK_MONOTONIC_RAW on iOS (AVAudioTime host times are converted).
So `chunk.timeNs` compares directly with frame timestamps; `clock()` gives "now" for offsets.

## Channel contract

Method channels answer on the platform thread; errors are `PlatformException` with code
`bad_args`, `denied`, `failed` or `unsupported`. Event channels marked "snapshot" send their
current state as soon as they are listened to, then every change.

### `beatborder/platform`

| Method | Arguments | Result |
|---|---|---|
| `getInfo` | | `{platform: android/ios, role, osVersion, sdkInt?, appVersion, buildNumber, packageName, deviceModel, capabilities{overlay, inAppGlow, systemAudioCapture, microphoneCapture, nowPlayingPlayers[], transportControls, seek, quickToggle, launchAtLogin, hideFromCapture, miniPlayerOverlay, themeFiles, multipleDisplays, hdr, selfUpdate, keepScreenOn}}` |
| `getClock` | | `{monotonicNs, elapsedRealtimeNs (Android) / uptimeNs (iOS)}` |
| `openUrl` | `{url}` http/https/mailto only | bool |
| `openSystemSettings` | `{page: app/overlay/notificationListener/notifications/battery/accessibility}` | bool (iOS opens the app's or its notification settings) |
| `getPermissions` | | `{overlay, notificationListener, notifications, microphone, audioCapture, mediaLibrary}` → `granted/notGranted/denied/restricted/unsupported/pending` |
| `requestPermission` | `{name}` | status string (shows the system prompt or settings page) |
| `exportTheme` | `{json, fileName}` | `saved` / `cancelled` (system file picker) |
| `importTheme` | | file text or null (≤ 1 MB) |
| `setKeepScreenOn` | `{on}` | bool. iOS: whether the screen may auto-lock while the light is on |

Event `beatborder/platform/permissions` (snapshot): the permissions map.

### `beatborder/settings`

`getAll` → every setting (Mac defaults overlaid with stored values; doubles stay doubles).
`set {key, value}` / `setMany {values}`; null removes a key (back to its default). Values: bool,
int, double, string. Event `beatborder/settings/events`: `{changes: {key: newValue}, origin}`
(`native`, `ui`, `overlay`, `app`), only keys that really changed.

Keys and defaults are the Mac's (`Settings.swift`), plus: `launchAtLogin` (Android: start on boot;
default false), `audioInput` (`playback` on Android = the music apps' own audio, `microphone` =
the room; iOS is always `microphone`), `miniPlayerX/Y` (Android mini player position, dp). Native
code acts on `enabled` (light on/off), `miniPlayer`, `mode` / `onboardingDone` / `musicSource` /
`audioInput` (Beat Sync), `hideFromCapture` (see below).

### `beatborder/glow`

`getState` → `{state: off/starting/on/stopping/needsOverlayPermission/blocked, inApp,
overlayEngineRunning, firstFrameRendered, windowAlpha, miniPlayerShown, frameRate}`;
`setFrameRate {fps}` (Android: the overlay window's preferred refresh rate; iOS: recorded only,
Flutter owns the display link); `setMiniPlayerAccent {color: ARGB int}` (Android native mini
player). Event `beatborder/glow/events` (snapshot).

`windowAlpha` is 0.8 on Android 12+: the system refuses to pass touches through an overlay more
opaque than `InputManager.getMaximumObscuringOpacityForTouch()` and clamps a click-through overlay
to it (verified: asking for 1.0 still gives 0.8). The renderer can brighten to compensate.

### `beatborder/display`

`get` → (event `beatborder/display/events`, snapshot, on rotation / resize / mode change):

| Key | Meaning |
|---|---|
| `widthPx`, `heightPx`, `devicePixelRatio`, `rotation` | Current orientation; rotation as Android's Surface.ROTATION_* (1 = camera on the left) |
| `refreshRate`, `maxRefreshRate`, `supportedRefreshRates` | Hz |
| `cornerRadii {topLeft, topRight, bottomRight, bottomLeft}` | px, in the current orientation |
| `cornerSource` | `system` (Android 12+ RoundedCorner), `table` (iOS model table), `estimate`, `none` |
| `cornerCurve` | `continuous` (iOS: draw like CALayerCornerCurve.continuous) or `circular` |
| `cutouts [{left, top, right, bottom}]` | px. Android 12+: bounds of the cut-out's own path (the camera hole/notch); iOS: notch or Dynamic Island |
| `cutoutBoundingRects` | Android's system bounding rects (padded to the status bar) |
| `cutoutKind` | `none`, `hole`, `pill`, `notch`, `cutout`, `island` |
| `safeInsets`, `hdr`, `wideColorGamut`, `edrHeadroom` (iOS) | |
| `appVsyncOffsetNs`, `presentationDeadlineNs`, `presentDelayNs` | Android: from Display and a median of Choreographer vsync callbacks (API 33+); iOS: `presentDelayNs` null |
| `windowAlpha` | see glow |
| `fullScreen` | false when an iPad window doesn't fill the screen (corners/cut-out don't apply) |
| `model` | iOS hardware model identifier |

### `beatborder/environment`

`get` → (event `beatborder/environment/events`, snapshot): `{reduceMotion, animationsDisabled,
dimFlashingLights?, powerSave, thermal: nominal/fair/serious/critical, thermalStatus?,
screenRecording?, screenOn, locked, appVisible}`. Android's reduce motion is "Remove animations"
(animator or transition scale 0); iOS uses Reduce Motion. `dimFlashingLights` is iOS's Dim Flashing
Lights (null on Android). `screenRecording`: Android 15+ `WindowManager.addScreenRecordingCallback`
(null before), iOS `sceneCaptureState` (recording, AirPlay mirroring).

### `beatborder/nowplaying`

`getState` → (event `beatborder/nowplaying/events`, snapshot): `{access, monitoring, activePlayer
(spotify/music), running, anythingPlaying, preferredPlayer?, installed[], players{id: {running,
playing}}, track?, artworkKey?, artwork? (PNG bytes), artworkIncluded, seek, trackChanged}`.
`track = {player, package, id, title, artist, album, isPlaying, durationMs, positionMs,
positionTimeNs, speed}`: the position was `positionMs` at `positionTimeNs` and advances at `speed`.
Artwork (≤ 600 px) is sent only when it changes and to a new listener; the Dart wrapper caches it.
`seek` / `trackChanged` follow the Mac's NowPlayingMonitor rules (a resume or a jump of more than
1 s; a new `player:id`).

`command {action: playPause/play/pause/next/previous/seek, positionMs?}` → `sent`, `opened` (no
session: opened the player instead, as the Mac does) or `unavailable`. `openPlayer` → bool.
`refresh`. Monitoring runs only while someone listens (Dart or the light).

### `beatborder/audio`

`getStatus` → (event `beatborder/audio/status`, snapshot): `{status, message?, input
(playback/microphone), player, latencyMs, latencyEstimated, outputLatencyMs, route, routeName,
sampleRate, chunkFrames, capturing, micHearsMusic?}`. Status is the Mac's tap status plus the
permission states: `off`, `waiting` (no music playing), `listening` (sound in the last 1.5 s),
`silent`, `denied` (capturing but only zeros while the player plays: the app forbids capture),
`failed`, `needsPermission`, `needsConsent` (Android screen-capture consent).

`latencyMs` is how much later than the captured sample the listener hears it: Android playback
capture = estimated output latency (below); microphone = 0. `requestAccess` (the welcome flow's
"Move with the beat", the Mac's `wantsAudio`) asks for whatever is missing and returns the status;
`configure {chunkFrames: 128..4096}` (default 256).

Event `beatborder/audio/pcm` (no snapshot): `{sampleRate, timeNs, frames: Float32List (mono),
seq, restart}`. `timeNs` = when the first frame was captured (monotonic clock). `restart` marks a
discontinuity (new capture or listener). Native only sends PCM while someone listens.

Capture runs only when the Mac would run its tap: light on, a mode that needs the beat
(musicSync, constellation, lumn), onboarding done or `requestAccess` called; and only while the
chosen music app is playing, stopping 5 s after it stops. Like the Mac's watchdog: zeros while the
player plays → one rebuild → `denied` → retry every 10 s; no data → rebuild.

## Mac feature → Android → iOS

✅ matching · ≈ closest equivalent · ✗ not possible

| Mac | Android | iOS |
|---|---|---|
| Glow around every screen edge, over all apps (click-through NSWindow per display) | ✅ Full-screen TYPE_APPLICATION_OVERLAY window (not touchable/focusable, layout in screen / no limits, cut-out mode always) with its own Flutter engine, kept alive by a foreground service. Reaches the corners and the camera cut-out (verified on the emulator). ≈ 80% window opacity (system rule for click-through overlays) | ≈ Inside BeatBorder only, full screen, around the real edge. iOS has no API to draw over other apps |
| Screen corner radius (CGDisplay / private) | ✅ `Display.getRoundedCorner` (API 31+); none before | ≈ Per-model table from Xcode's device profiles (no public API; `_displayCornerRadius` is private) |
| Notch avoidance (NSScreen.safeAreaInsets / auxiliary areas) | ✅ `DisplayCutout` path bounds (API 31+), bounding rects before | ≈ Notch / Dynamic Island per-model table, measured (see below) |
| Multiple displays (`displays` setting) | ✗ Single built-in display (no external-display overlay) | ✗ |
| HDR / EDR brightness | ✗ (`hdr: false`) | ≈ EDR headroom reported (`edrHeadroom`); Flutter renders SDR unless the renderer opts in |
| 120 Hz rendering, frame limit | ✅ `preferredRefreshRate` on the overlay window | ✅ CADisableMinimumFrameDurationOnPhone (ProMotion); `setFrameRate` recorded only |
| Music audio tap (Core Audio process tap on Spotify / Music) | ✅ AudioPlaybackCapture (MediaProjection) restricted by UID to Spotify / Apple Music per "Music from", float PCM at the device rate, first-sample timestamp from `AudioRecord.getTimestamp`. Needs the screen-capture consent dialog (every time on Android 14+). Apps can forbid capture (then `denied`; the microphone input is the fallback) | ≈ Microphone only (AVAudioSession playAndRecord + mixWithOthers, measurement mode, AVAudioEngine tap), with the user's permission. No API captures another app's audio |
| Output latency compensation (Core Audio device latency) | ≈ Estimate: 4 × framesPerBuffer / rate (10–40 ms) + route (speaker 30, wired 20, USB 25, HDMI 60, A2DP 200, BLE 100, hearing aid 80, cast 150 ms), updated on route changes. No public API reports the real figure | ✅ Not needed for the microphone (hears what the listener hears); `outputLatencyMs` = AVAudioSession.outputLatency |
| Now playing (AppleScript / MediaRemote for Spotify + Music) | ✅ NotificationListenerService + MediaSessionManager: title, artist, album, artwork, state, position + time, duration; Spotify and Apple Music for Android, filtered by "Music from" ("Automatic" = most recently started) | ≈ Apple Music only (MPMusicPlayerController.systemMusicPlayer, after Media & Apple Music access). ✗ Spotify: no public API (its App Remote SDK needs a Spotify developer client ID and sign-in) |
| Play / pause / skip / seek, "Open Spotify" | ✅ MediaController transport controls; launch intent | ✅ Apple Music; ≈ Spotify: open only (`spotify://`) |
| Menu bar toggle / shortcuts | ✅ Quick Settings tile, notification "Turn Light Off" action, app shortcut | ≈ Opening the app turns the light on (no Control Center control without a widget extension) |
| Launch at login | ✅ BOOT_COMPLETED (setting `launchAtLogin`) restarts the light | ✗ No such thing on iOS |
| Mini player window (floating, draggable) | ✅ Native 320 × 96 dp card in its own overlay window, draggable, position remembered (`miniPlayerX/Y`), close button, artwork with accent shadow, progress, transport, "Open …". Native because Android can't show one engine in two windows and a second engine per card isn't worth it | ≈ Drawn by Dart inside the app (`miniPlayerOverlay: false`) |
| Hide glow from screen recordings (sharingType = .none) | ≈ Android 15+: `screenRecording` flag, Dart hides the light while recording. ✗ FLAG_SECURE would black out the whole capture (verified) | ≈ `screenRecording` (sceneCaptureState), Dart hides the light. ✗ Excluding a window from capture |
| Reduce Motion, Low Power Mode, thermal state | ✅ Remove animations, Battery Saver, `PowerManager.currentThermalStatus` | ✅ Reduce Motion, Low Power Mode, ProcessInfo.thermalState; plus Dim Flashing Lights |
| Theme export / import (NSSavePanel / NSOpenPanel, .beatborder.json) | ✅ ACTION_CREATE_DOCUMENT / ACTION_OPEN_DOCUMENT | ✅ UIDocumentPicker (export / open) |
| Updater (GitHub releases) | ≈ `openUrl` to the release page (no self-update for a sideloaded APK) | ≈ `openUrl` (App Store / TestFlight update apps) |
| Dock icon / showInDock | ✗ | ✗ |
| Keep display awake | n/a (overlay; the screen still sleeps normally) | ✅ Idle timer off while the light is on (`setKeepScreenOn(false)` allows auto-lock) |

## Permissions (purpose strings in the Mac's wording)

Android (`AndroidManifest.xml`): SYSTEM_ALERT_WINDOW ("Display over other apps" — the light),
FOREGROUND_SERVICE (+ SPECIAL_USE, subtype "Draws BeatBorder's rim light around the screen edge
over other apps while the user has the light turned on.", MEDIA_PROJECTION, MICROPHONE), RECORD_AUDIO, POST_NOTIFICATIONS, RECEIVE_BOOT_COMPLETED,
DETECT_SCREEN_RECORDING, INTERNET; notification access via the listener service; package
visibility for Spotify and Apple Music.

iOS (`Info.plist`): NSMicrophoneUsageDescription "BeatBorder listens to the music playing around
you to pulse the screen glow on the beat. Audio is analysed live and never recorded or stored.";
NSAppleMusicUsageDescription "BeatBorder reads what Apple Music is playing (song, artist, album
art) and lets you play, pause and skip from BeatBorder."; LSApplicationQueriesSchemes music,
spotify. Bundle id `local.beatborder.app`, iOS 17+, display name BeatBorder.

## Android details

- `GlowService` (foreground; type specialUse, + mediaProjection after the capture consent or
  microphone while BeatBorder is in front, as Android 14 requires) owns the overlay window and its
  engine (from a `FlutterEngineGroup` shared with `MainActivity`, so the second engine is cheap).
  Light off: settings `enabled = false` → Dart fades (2.2 s, the Mac's fade) → window and engine
  torn down, service stopped. Launching BeatBorder from the launcher turns the light on (like
  opening the Mac app).
- `BridgeActivity` is an invisible trampoline so the overlay engine (no Activity) can show
  permission, capture-consent and file dialogs.
- Notification access for a sideloaded APK may need "Allow restricted settings" (Android 13+) in
  the app's info page before it can be granted.
- Capture consent: Android 14+ asks every session (the projection ends when the light turns off);
  before 14 the consent is reused.

## iOS details

- Corner radii (pt) from `DeviceCornerRadius` in `/Library/Developer/CoreSimulator/Profiles/
  DeviceTypes/*/capabilities.plist`: X/XS/11 Pro 39; XR/11 41.5; 12 mini/13 mini 44; 12–14, 16e,
  17e 47.33; 12–13 Pro Max, 14 Plus 53.33; 14 Pro–16 Plus 55; 16 Pro, 17 series, Air, 18 Pro
  62; Duo 8/59; iPads 18 / 21.5 / 25 / 30 / 47 by model. Apple's screens use continuous corners.
- Notches (pt, bounding box incl. the flared top, centred, from the top edge), measured from the
  profiles' sensor-housing artwork: X family 220.77 × 30; XR/11 241.08 × 32.96; 12/12 Pro
  218.89 × 31.63; 12 Pro Max 218.11 × 31.63; 12 mini 238.73 × 34; 13 mini 186.16 × 37.52;
  13/13 Pro/14/16e/17e 172.48 × 33.62; 13 Pro Max/14 Plus 172.13 × 33.62. (Checked on the 17e
  simulator: body 160 × 33.67 pt, matching the artwork.)
- Dynamic Island (pt), measured on iOS 27.3 simulators from `simctl io screenshot --mask=black`
  (the island is drawn there, not in plain screenshots): 14 Pro / 15 / 16 / 15 Pro Max
  125–125.33 × 36.67 at 11.33; 16 Pro / 17 / 17 Pro Max 125.33 × 36.67 at 14; Air 125.33 × 36.67
  at 20; 18 Pro / 18 Pro Max 94.67 × 36.67 at 14. The Duo (foldable) couldn't be captured and
  assumes the 18 Pro's island. Unknown models: estimated from the safe area.
- Beat Sync runs only in the foreground (no background audio mode; the light is in-app).

## Verification (this branch)

- `flutter analyze lib/platform`: clean. `flutter build apk --debug` and
  `flutter build ios --no-codesign --debug` / `--simulator`: build.
- Android emulator (API 35, Pixel 7 profile with punch-hole cut-out and 47–48 px corners): overlay
  over the launcher and other apps, reaching the corners and ringing the camera hole; touches pass
  through (tapped app icons and tabs under the light); FLAG_SECURE blacks out captures (so not
  used); rotation; notification + "Turn Light Off" (fade then teardown); Quick Settings tile and
  shortcut toggle; mini player; capture consent → FGS type mediaProjection; microphone input →
  PCM reaching the overlay engine's Dart (48 kHz, `silent` on the emulator's mute mic);
  notification-access grant propagating live; theme export / import through the system picker.
- iOS 27.3 simulator (iPhone 18 Pro, headless): app launch, full-screen in-app light following the
  62 pt continuous corners, ring around the measured Dynamic Island, every channel answering,
  permission grants propagating, Beat Sync state machine (`off` → `waiting` with permission and no
  music). Island sizes measured on nine simulator models.
- Not verified: real AudioPlaybackCapture of Spotify / Apple Music (not installable on the
  emulator; Spotify may forbid capture → `denied`); real media sessions; a physical phone
  (performance of two engines, OEM overlay restrictions, true corner/cut-out alignment);
  microphone capture on iOS (the simulator would use the Mac's microphone); iOS now playing with
  Apple Music (no Music app in the simulator); iOS rotation (simctl can't rotate headless);
  BOOT_COMPLETED restart.
