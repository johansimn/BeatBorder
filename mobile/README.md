# BeatBorder for Android and iOS (preview)

The phone version of BeatBorder, in Flutter. It runs the Mac app's beat detector, light engine, album
colours and shader (ported to Dart and GLSL and checked against the Mac's output), wrapped in the Mac's
own screens: the menu bar menu becomes the home screen, and Settings, Welcome and the Mini Player follow
`SettingsWindow.swift`, `Welcome.swift` and `MiniPlayer.swift` section for section, label for label.

- **Android** draws the light over every app from a click-through overlay window, with its own Flutter
  engine (`overlayMain`) doing the work while the light is on: it reads the song from the player's media
  session, listens to the player's own sound (AudioPlaybackCapture) and renders the frames. The app's
  screens run in a second engine (`main`) and share the settings with it.
- **iOS** can't draw over other apps, so the light is inside BeatBorder: the screen is black with the
  glow around its real edge and Dynamic Island, and the menu sits in a sheet you slide away. Songs come
  from Apple Music; the beat, if you allow it, from the microphone. The screen stays awake while the
  light is on.

## Layout

| Folder | What |
|---|---|
| `lib/core/` | Beat detector, light engine, album colours (OKLab), settings, themes, updater: ports of the Mac's Swift |
| `lib/render/`, `shaders/glow.frag` | The glow shader and its uniforms (`GlowView`) |
| `lib/platform/` | The channel to the native code, and a fake for tests (see [PLATFORM.md](PLATFORM.md)) |
| `lib/app/` | The app: `controller.dart` wires platform → core → frames; `light_layer.dart` puts the light on screen; `ui/` holds the screens |
| `android/`, `ios/` | Overlay window, mini player, Quick Settings tile, media sessions, audio capture; iOS light and microphone |

## Build and run

Flutter 3.50 or newer (the app uses the `cupertino_ui` package; there are no plugins, so no CocoaPods).

```sh
cd mobile
flutter test                          # 84 tests: core parity, renderer, screens, wiring
flutter analyze
flutter build apk --release           # build/app/outputs/flutter-apk/app-release.apk
flutter build ios --no-codesign --release
flutter build ios --simulator --debug
flutter run                           # on a connected phone, emulator or simulator
```

The Android build needs JDK 17 and the Android SDK; the iOS build needs Xcode. Sideloaded APKs aren't
signed for the Play Store; iOS needs your own signing team to run on a phone.

Two `--dart-define`s help on an emulator or simulator, where there's no music to hear:

- `BEATBORDER_DEMO_BPM=120` feeds the light a synthetic drum loop (shown as "Demo Beat") instead of
  captured sound; everything else is the real platform.
- `BEATBORDER_DEMO_SCREEN=settings` opens on Settings; `=light` opens with the controls slid away (iOS).

`test/ui_render_test.dart` renders Settings (480 × 2100 pt), Welcome (520 × 560) and the Mini Player
(320 × 96) at 2x, like the Mac's own renders, for side-by-side comparison:
`flutter test test/ui_render_test.dart --dart-define=UI_OUT=/tmp/ui` (uses SF Pro from macOS when present).
`tools/parity/run.sh <dir> flutter` (repository root) compares the shader's frames with the Mac's.

## Differences from the Mac

Both phones:

- Show in Dock, Show on (displays) and HDR glow are shown but off, each with a one-line reason; 16-bit
  Display P3 colour is macOS-only (Flutter renders 8-bit sRGB), so Maximum quality means the best shader
  and fastest analysis.
- Width is in points, with the Mac's 20 to 500 range, so saved widths and themes carry over unchanged.
  The default is 26 pt instead of the Mac's 60 pt, so the rim covers the same share of a phone
  screen as it does on a Mac (see `Settings.phoneDefaultThickness` and docs/PLATFORMS.md).
- Mac controls are small (16 pt switches, 24 pt buttons); they keep their look but take touches in a
  44 pt area. Narrow screens wrap captions and shrink a long segmented title instead of cutting it.
- Switches, radio buttons and default buttons use the accent colour (the Mac shows them grey in an
  inactive window).

Android:

- The light is a separate overlay window. Android limits click-through overlays to 80% opacity, which the
  shader compensates (`uAlphaGain`) so the glow keeps its brightness.
- Turning the light on or off: Quick Settings tile, the notification, or the home screen's header.
- The beat comes from the player's own sound with Android's "record or cast" consent each session
  (Android 14+); a player that forbids capture falls back to the microphone ("Listen to" in Settings).
- Output delay of Bluetooth headphones is estimated, not measured. Updates open the APK download or the
  release page; a sideloaded app can't install itself. Hide glow in screen recordings needs Android 15.
- Launch at login is "Launch at startup" (after a restart).

iOS:

- The light is only visible while BeatBorder is open (iOS has no overlays). Opening the app turns it on.
- Apple Music only: iOS has no public now-playing API for Spotify. The beat is heard through the
  microphone, so there's no output delay to compensate, and it's optional: without it the light breathes.
- Launch at login and the always-on-top mini player don't exist; the mini player floats over the light
  inside the app (drag it; tap shows the close button, long press the menu). Updates open the release page.

## What needs a real phone

Emulators and simulators show the screens, the overlay and the light with the demo beat, but not:
capture of a real player's sound and its consent dialog (Android), the microphone (iOS), Bluetooth
delay, real media sessions and Apple Music artwork, the camera cut-out and corner radius of each model,
ProMotion / 120 Hz pacing, Battery Saver and thermal throttling, and the screen-recording hide.
