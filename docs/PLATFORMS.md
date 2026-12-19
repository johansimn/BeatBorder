# BeatBorder on every platform

The macOS app (`Sources/`) is the reference. Windows (`windows/`, C# / .NET 8), Linux (`linux/`,
Python + Qt) and Android / iOS (`mobile/`, Flutter) follow it. This page lists every feature, effect
and setting of the Mac app and how each port matches it.

- ✅ **matches**: the same behaviour, constants and text.
- ≈ **closest equivalent**: the platform has no API for the Mac's way, so the nearest one is used.
- ✗ **not possible**: the platform has no way to do it. The setting is still shown, but disabled, with a reason.

## How parity is checked

- **The light.** `tools/parity/run.sh` renders the same light frames four ways: with the Mac's real
  Metal shader, the Windows raster, the Linux raster and the Flutter shader. It then diffs every
  pixel against the Mac. The frames cover all modes, beat and drop states, quality levels, widths
  and phone-shaped screens with corners and a notch. It fails above a mean of 2 steps or a 99th
  percentile of 6 steps (8-bit).

  | Port | Mean difference (8-bit steps) | 99th percentile |
  |---|---|---|
  | Windows | ≤ 0.94 | ≤ 3 |
  | Linux | ≤ 0.77 | ≤ 3 |
  | Flutter (Android, iOS) | ≤ 0.06 | ≤ 1 |

  The figures are for Maximum quality. Battery Saver and Balanced add a ±1-step dither on every
  platform (Flutter can't reproduce the Mac's exact integer noise, only its strength), so those
  frames score a mean of about 0.75 and a 99th percentile of 2 everywhere.
- **The engine.** `tools/swiftdump` runs the Mac's own Swift code and dumps palettes, beat
  detections and light frames. The Dart port reproduces them: palettes bit for bit, beats and frames
  to float rounding. The Windows and Linux ports carry their own parity tests.
- **The windows.** `tools/parity/macui.sh` draws the Mac's Settings, Welcome and Mini Player SwiftUI
  views offscreen. The Linux and Flutter windows are compared side by side with those renders.
  WinForms can't run on a Mac, so the Windows layout is checked by tests of its computed geometry.

## Light and effects

| Feature | macOS | Windows | Linux | Android | iOS |
|---|---|---|---|---|---|
| Glow around every screen edge, over all apps, click-through | ✅ | ✅ layered windows | ✅ X11 / XWayland overlay; ✗ native Wayland | ✅ full-screen overlay with its own engine; the system caps click-through overlays at 80% opacity, which the renderer compensates | ≈ inside BeatBorder only: iOS can't draw over other apps |
| Rounded screen corners and notch handled | ✅ | n/a (square screens) | n/a | ✅ system corner radius and camera cut-out | ✅ per-model corner radius, notch and Dynamic Island |
| Music Sync (beat flashes, bass swell, high shimmer) | ✅ | ✅ | ✅ | ✅ | ✅ beat heard through the microphone |
| Constellation (stars, links, shooting star) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Lumn (60/40 two-colour wash, beat swell) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Flow, Calm, Still | ✅ | ✅ | ✅ | ✅ | ✅ |
| Width 20 … 500 pt (default 60 pt) | ✅ | ✅ | ✅ | ✅ same range and units; default 26 pt for the same share of a phone screen | ✅ same; default 26 pt |
| Equalizer edges (24 bands, bass at the bottom) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Moving lights (comets; shooting star in Constellation) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Accent sparkle, drop burst, beat wave | ✅ | ✅ | ✅ | ✅ | ✅ |
| WCAG 2.3.1 flash limit (≤ 3 per second), Beat Punch 0 = no flashes | ✅ | ✅ | ✅ | ✅ | ✅ |
| Reduce Flashing, also on with the system setting | ✅ Reduce Motion / Dim Flashing Lights | ✅ "Show animations" off | ✅ GNOME / KDE animations off | ✅ "Remove animations" | ✅ Reduce Motion / Dim Flashing Lights |
| HDR glow (brighter than white) | ✅ XDR displays | ✗ layered windows are 8-bit sRGB | ✗ | ✗ | ✗ Flutter renders SDR |
| 16-bit Display P3 colour (Maximum) | ✅ | ✗ 8-bit sRGB, P3 colours gamut-mapped | ✗ same | ≈ sRGB | ≈ sRGB |
| Quality: Battery Saver / Balanced / Maximum (resolution, frame rate, analysis hop, dither) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Frame-rate presets 30 … 480 fps and Infinite | ✅ | ✅ | ✅ | ✅ up to the display's rate | ✅ up to 120 Hz ProMotion |
| Resolution presets 360p … 8K and Display (Native) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Low Power Mode and thermal caps | ✅ | ≈ Battery saver caps at 30 fps; no thermal signal | ≈ power-saver profile caps at 30 fps | ✅ Battery Saver, thermal status | ✅ Low Power Mode, thermal state |
| Draws nothing and stops analysing when off or nothing plays | ✅ | ✅ | ✅ | ✅ | ✅ |

## Music, beat and colours

| Feature | macOS | Windows | Linux | Android | iOS |
|---|---|---|---|---|---|
| Song, artist, artwork from Spotify and Apple Music | ✅ | ✅ media controls (SMTC) | ✅ MPRIS (Spotify, Cider) | ✅ notification access + media sessions | ≈ Apple Music only; Spotify has no public now-playing API |
| Music from: Automatic / Spotify / Apple Music | ✅ | ✅ | ✅ | ✅ | ≈ Apple Music |
| Listens only to the music app's own sound | ✅ Core Audio process tap | ✅ per-process loopback, whole-system fallback | ✅ the player's PulseAudio / PipeWire stream, monitor fallback | ✅ AudioPlaybackCapture limited to the player (consent each session on Android 14+; an app that forbids capture falls back to the microphone) | ≈ microphone, opt-in; iOS can't capture another app's sound |
| Output delay compensated (speakers, AirPods / Bluetooth) | ✅ measured | ✅ measured from the default device, Bluetooth added | ✅ measured sink latency | ≈ estimated from the route; no API reports it | ✅ not needed for the microphone |
| Beat detector, tempo and phase lock, predicted beats | ✅ | ✅ | ✅ | ✅ same results as the Mac's code | ✅ |
| Beat timing −100 … +300 ms with 5 ms steps | ✅ | ✅ | ✅ | ✅ | ✅ |
| Album colours in OKLab: True Match, Vibrant, True Whites & Blacks; white-cover accents | ✅ | ✅ | ✅ | ✅ bit-identical to the Mac | ✅ |
| Presets (Sunset, Ocean, Neon, Aurora, Moonlight, True White, True Black) and Custom Gradient | ✅ | ✅ | ✅ | ✅ | ✅ |
| Song changes crossfade in OKLab | ✅ | ✅ | ✅ | ✅ | ✅ |

## App, windows and settings

| Feature | macOS | Windows | Linux | Android | iOS |
|---|---|---|---|---|---|
| Click the icon to toggle the light | ✅ menu bar / Dock | ✅ tray icon | ✅ tray icon | ≈ Quick Settings tile, notification action, app shortcut | ≈ opening the app turns it on |
| Menu: now playing, controls, Light On, Animation, Colors, Glow slider, Beat Sync status, updates, Settings | ✅ | ✅ item for item | ✅ item for item | ✅ home screen | ✅ home sheet over the light |
| Settings window (General, Light, Performance, Theme, Beat, Displays, Updates, Accessibility, Star) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Welcome window with the permission steps | ✅ | ✅ check steps (no permissions needed) | ✅ | ✅ overlay, notification access, audio capture | ✅ Apple Music, optional microphone |
| Mini player (floating, artwork, progress, controls) | ✅ | ✅ | ✅ | ✅ native floating card | ≈ a draggable card over the light inside the app |
| Launch at login | ✅ | ✅ | ✅ XDG autostart | ✅ restart on boot | ✗ |
| Show in Dock | ✅ | ✗ (tray) | ✗ (tray) | ✗ | ✗ |
| Show on all displays / main display only | ✅ | ✅ | ✅ | ✗ built-in screen only | ✗ |
| Hide glow in screen recordings | ✅ | ✅ excluded from capture | ✗ X11 / Wayland recorders capture every window | ≈ hidden while recording (Android 15+) | ≈ hidden while recording |
| Theme export / import (`.beatborder.json`, same schema) | ✅ | ✅ | ✅ byte-identical export | ✅ system file pickers | ✅ Files |
| Automatic update check (GitHub Releases, once a day) | ✅ installs in place | ✅ installs in place, SHA-256 checked | ✅ git fast-forward or release page | ≈ offers the APK download or the release page (a sideloaded app can't install itself) | ≈ opens the release page |
| Star BeatBorder on GitHub (dismissible) | ✅ | ✅ | ✅ | ✅ | ✅ |

## Phone notes

- Width uses the Mac's points and its 20 to 500 range, so saved widths and themes carry over
  unchanged. Only the default differs: 26 pt on phones instead of 60 pt. 26 pt covers the same share
  of a phone screen that 60 pt covers on a Mac: about 18% of the screen for the band itself,
  averaged over 13" to 16" MacBooks, and 25.5 to 27 pt on typical iPhones and Pixels. The rendered
  light agrees: Lumn lights 23.8% of an iPhone screen at 26 pt versus 23.0% of a 13" MacBook Air at
  60 pt, and Constellation 32.7% versus 35.2%. Windows and Linux keep 60 pt.
- Android's system caps a click-through overlay at 80% opacity. The shader's alpha gain brings the
  light back to the Mac's brightness wherever it isn't already fully opaque.

## What still needs real hardware

None of the things below could be run in this workspace. The builds and tests above passed on a Mac.

- **Windows:** WinForms rendering and DPI scaling, WASAPI latency figures, DWM frame timing, the
  updater's swap.
- **Linux:** a live PulseAudio / PipeWire capture, `playerctl` following a player, the tray on GNOME
  and KDE, and `gsettings` / `powerprofilesctl`.
- **Android:** capturing Spotify's or Apple Music's real audio, real media sessions, manufacturer
  overlay restrictions, and performance on a phone. The emulator verified the overlay, touch
  pass-through, cut-out, notification, tile, mini player, capture consent and theme files.
- **iOS:** the microphone beat and Apple Music now playing on an iPhone, and rotation. A headless
  simulator verified the light around the corners and the Dynamic Island, and the permission flow.
