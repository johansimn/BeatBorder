# BeatBorder for Linux

An album-colored glow around the edges of your Linux desktop, ported 1:1 from the macOS
BeatBorder app. It reads the song and cover art from MPRIS (Spotify, Cider/Apple Music, and other
players), listens to the music app's own PulseAudio/PipeWire stream to find the beat, and draws
the same Constellation, Lumn and neon rim lighting as the Mac: the CPU rim raster is checked
against the Mac's Metal shader frame by frame (`tools/parity`).

![BeatBorder Linux Settings, Welcome and mini player](docs/ui-windows-linux.png)

![BeatBorder Linux Lumn, neon, flow and calm looks with presets](docs/preview-linux.png)

## Features

- **Animation modes:** Music Sync (beat-synced neon rim with equalizer edges, moving lights,
  accents and kick drops), **Constellation** (twinkling album-colored stars and links with a
  shooting star), **Lumn** (wide, soft two-color 60/40 album wash that swells with the beat),
  Flow, Calm and Still.
- **Themes and updates:** `.beatborder.json` themes in the Mac's exact format (same keys, sorted
  and pretty-printed like the Mac's encoder, Display P3 custom colors kept), read as strictly as
  the Mac reads them, with the Mac's alerts. Updates come from the latest GitHub release like on
  the Mac: an automatic check 4 s after launch at most once a day (silent when offline or up to
  date), and **Check for Updates…** with the release notes and **Install Update / Later / View
  Release**. Installing fast-forwards this git checkout and relaunches BeatBorder.
- **Colors:** True Match, Vibrant and **True Whites & Blacks** OKLab album palettes shaped with
  the same rules as the Mac and Windows apps (true white and true black are kept exact in the last
  mode). Includes the **Use accent colors on white covers** option for True Match, Custom gradient,
  and the built-in Sunset, Ocean, Neon, Aurora, Moonlight, True White and True Black presets.
- **Beat sync:** 24-band equalizer, tempo/phase lock, predictive beat grid, soft Lumn attack,
  WCAG 2.3.1 flash limiting (at most three flashes per second), Reduce Flashing, Beat Punch
  (0 disables flashes) and Beat Timing from -100 to +300 ms with 5 ms Earlier/Later steps.
- **Quality:** Battery Saver (half resolution, 30 fps, hop 512), Balanced (full resolution,
  60 fps target, hop 256) and Maximum (120 fps target where available, hop 128). Performance
  settings add frame-rate presets from 30 fps to 480 fps plus Infinite and resolution presets
  from 360p to 8K plus Display (Native); fresh defaults are Maximum, Infinite and Native. The
  CPU raster uses numpy when installed; very large HiDPI screens can render below the target
  rate. The engine still animates from display time, so motion stays smooth at the achieved rate.
- **Media:** MPRIS track title, artist, album, playing state, position, duration, album art and
  play/pause/previous/next controls through `playerctl`.
- **Tray menu:** the Mac's menu bar menu item for item: now playing with cover art (or
  "Open Spotify" / "<App> isn't playing anything"), previous/play/next, Light On, Animation and
  Colors (with subtitles and swatches), the inline Glow slider, the Beat Sync status line, Check
  for Updates…, Settings… and Quit. A left click on the tray icon turns the light on or off;
  everything else lives in Settings, as on the Mac.
- **Windows:** the Mac's 480-point grouped **Settings** form (General, Light, Performance, Theme,
  Beat, Displays, Updates, Accessibility and the GitHub star prompt, with the same controls,
  ranges, value formats and notes), the 520x560 first-run **Welcome** window with its two steps
  and launch-at-login switch, and the 320-point floating **Mini Player** with artwork, progress,
  transport buttons, a hover close button, a context menu and a remembered position. Colors
  follow the desktop's light or dark appearance.
- **Desktop integration:** click-through edge-strip overlay across all displays or the main
  display; launch at login (XDG autostart); Reduce Flashing also applies whenever the desktop
  turns animations off (GNOME `enable-animations`, KDE animation speed "instant"); the Power
  Saver profile (power-profiles-daemon) caps the light at 30 fps like Low Power Mode; opening
  BeatBorder again while it runs turns the light on and shows Settings; JSON settings that also
  import a Windows `settings.json`; `--diagnostics` and an offline `--preview` renderer.

## Requirements

- Linux desktop with Python 3.9 or newer.
- A compositor and **X11 / XWayland** for the click-through edge glow (see Wayland below).
- `playerctl` for MPRIS media info and controls.
- `parec` and `pactl` from PulseAudio utilities (or `pipewire-pulse`) for output-monitor audio
  capture.
- Python packages from `requirements-linux.txt` (installed automatically by `install.sh`):
  PyQt6, numpy, Pillow.

Debian/Ubuntu:

```sh
sudo apt install python3 python3-venv python3-pip python3-tk \
  playerctl pulseaudio-utils libxcb-cursor0 libegl1
```

Fedora:

```sh
sudo dnf install python3 python3-devel python3-tkinter playerctl pulseaudio-utils
```

Other distributions need the equivalent packages (`playerctl`, `parec`/`pactl`, Python venv and
Qt 6 X11 runtime libraries). On PipeWire desktops, `pipewire-pulse` provides `parec`/`pactl`
and works with the same monitor source.

## Install and run

```sh
cd BeatBorder/linux
./install.sh        # creates .venv, installs requirements, adds desktop entry + icon
./run.sh            # starts the tray app and edge overlay
```

Like the Mac, opening BeatBorder always turns the light on, and someone upgrading from an earlier
version (an existing settings file) skips the welcome window. Nothing is asked of the music
players or the audio system until the welcome window is done or reaches the step that needs it.

`install.sh` installs a desktop entry under `$XDG_DATA_HOME/applications/beatborder.desktop`
and an icon under `$XDG_DATA_HOME/icons/hicolor/scalable/apps/beatborder.svg`. The entry points
at this checkout, so keep the folder in place or run `install.sh` again after moving it.

Useful commands:

```sh
./run.sh --diagnostics              # check session, playerctl, parec/pactl, Qt and paths
./run.sh --preview docs/preview-linux.png
./run.sh --version
python3 -m beatborder --diagnostics # works without installing a venv too
```

If PyQt6 is not installed, `run.sh` falls back to a Tkinter preview window with the live rim
and core controls, and prints a note to run `./install.sh` for the desktop overlay, tray and full
windows. `install.sh` lets you choose `PYTHON=/path/to/python3` and
`BEATBORDER_VENV=/path/to/venv`; `run.sh` honours the same `BEATBORDER_VENV` variable, and the
installed desktop entry records a custom venv path.

Settings are stored in `$XDG_CONFIG_HOME/BeatBorder/settings.json` (normally
`~/.config/BeatBorder/settings.json`); set `BEATBORDER_CONFIG` to use another file. Logs are
written to `$XDG_DATA_HOME/BeatBorder/beatborder.log`.

## How it works

- **Core (platform-free):** `beatborder/color.py` (OKLab/OKLCh), `palette.py` (dense k-means++
  album analysis, True Match/Vibrant shaping, white-cover accents, ring blending),
  `beat_detector.py` (48 kHz FFT onset analysis, tempo/phase grid, 24 bands),
  `beat_state.py`, `light_engine.py` (beat envelope, predictions, flash governor, Lumn and
  neon frame state) and `rim_raster.py` (same four edge-strip raster as `Shader.swift` and
  `RimRaster.cs`, with the same Lumn and neon curves).
- **Linux adapters:** `linux/mpris.py` follows the MPRIS players through `playerctl` (a
  `--follow` stream for instant changes, polling every 2.5 s while something plays and every 15 s
  otherwise), picks the player like the Mac (the playing one, the most recently started, else
  the one played last), detects seeks, finds installed Spotify/Cider launchers for "Open <App>",
  and loads cover art from `file://`, `data:` or `http(s)` URLs (resampled in linear light with
  alpha weighting, like the Mac). `linux/audio.py` finds the player's playback stream with
  `pactl list sink-inputs` and records only that stream (`parec --monitor-stream`) as 48 kHz mono
  float32, measures the output sink's latency, and feeds `BeatDetector` without writing audio to
  disk. `linux/desktop.py` reads the desktop's animation and power-profile settings and writes the
  XDG autostart entry. `linux/controller.py` wires settings, player, audio and engine together
  like the Mac's app delegate.
- **UI:** `linux/qt_ui.py` implements the tray menu, Settings, Welcome, Mini Player and runtime;
  `menu_model.py` (the menu) and `ui_text.py` (every window text) are platform-free and shared
  with the tests;
  `linux/overlay.py` places four click-through Qt strip windows on each selected display and
  repaints them from `RimRaster` at the engine's requested frame rate.
- **Fallback:** `linux/tk_ui.py` is the no-PyQt6 preview window. `preview.py` and `imageio.py`
  render the offline PNG contact sheet and handle image loading without GUI toolkits.

## Linux desktop notes and limits

These are the places where Linux can't do what macOS does, and what BeatBorder does instead.

- **X11 vs Wayland:** the click-through overlay sets `X11BypassWindowManagerHint` and positions
  four frameless, always-on-top, input-transparent strip windows at screen edges. This works on
  X11 sessions and XWayland with a compositor. Native Wayland compositors generally do not let
  ordinary clients position always-on-top overlays without the `wlr-layer-shell` protocol;
  there the tray, settings and Mini Player still work, but a native Wayland layer-shell overlay
  is not implemented. Use an X11 session (or XWayland) for the full edge glow.
- **Tray instead of the menu bar:** Qt's `QSystemTrayIcon` uses StatusNotifier/AppIndicator
  where available. GNOME may need the AppIndicator/KStatusNotifierItem extension; the Settings
  window opens automatically when no system tray is available. Keyboard shortcuts shown in the
  menu (Ctrl+L, Ctrl+, and Ctrl+Q) work in the Settings window, since a tray has no app menu.
  There is no About panel.
- **Show in Dock:** Linux has no Dock icon for a tray app, so the switch is kept (its value
  travels with your settings) but disabled, with a note that the tray icon toggles the light.
- **Hide glow in screen recordings: unavailable.** X11 and Wayland screen recorders capture every
  window and offer no equivalent of macOS's window sharing type, so the setting is kept for
  parity but shown disabled and labelled "Not available on Linux" in Settings.
- **HDR glow:** disabled (macOS-only); the overlay renders 8-bit sRGB. Custom colors saved by the
  Mac as Display P3 (`p3:r,g,b`) are converted to sRGB, gamut-mapped in OKLab like the Mac does.
- **Audio capture scope:** BeatBorder records only the music player's own stream when PulseAudio
  or PipeWire names it (Spotify, Cider and most MPRIS players do). A player whose stream can't be
  told apart (some sandboxed packages) falls back to the default output's monitor while it says
  it's playing, which then includes other sounds. There are no audio permissions on Linux, so
  the Mac's "denied" state and its "Allow" prompts have no Linux counterpart; the welcome
  window's steps simply start reading the player and listening.
- **Timing:** the output sink's reported latency (`pactl list sinks`) is compensated
  automatically, like the Mac's device latency (35 ms when it can't be read). Bluetooth codecs
  can add delay PulseAudio doesn't report; use Beat Timing or the 5 ms Earlier/Later buttons.
- **Reduce Motion / Dim Flashing Lights / Low Power Mode / thermal state:** the desktop's
  "animations off" setting (GNOME, Cinnamon, Budgie and other GTK desktops; KDE's instant
  animation speed) stands in for Reduce Motion and Dim Flashing Lights, and power-profiles-daemon's
  Power Saver profile for Low Power Mode. Linux has no system-wide thermal state, so the Mac's
  60 fps cap under thermal pressure has no equivalent.
- **Updates:** the Mac replaces its app bundle with the release zip; Linux runs from this folder,
  so Install Update fast-forwards the git checkout and relaunches. A folder that isn't a clean
  git checkout says so and offers the release page instead.
- **Album art:** cover decoding uses Pillow, then Qt's image plugins, then the built-in PNG
  decoder. Keeping Pillow installed (as `install.sh` does) supports JPEG/WebP covers in all
  modes. When a new track has no cover, the previous cover and palettes are cleared.

## Tests

All platform-free tests run on any OS with Python 3.9+ (standard library only):

```sh
python3 -m unittest discover -s tests
```

The PyQt6 front-end tests run offscreen on macOS or Linux and skip automatically when PyQt6 is
not installed:

```sh
QT_QPA_PLATFORM=offscreen .venv/bin/python -m unittest discover -s tests -v
```

Covered areas: settings defaults, Mac keys and Windows-key migration, the Mac's menu structure,
status lines, tooltips and value labels, window texts, themes (Mac encoder output, strict
decoding and alerts), the GitHub release updater (versions, errors, 24 h stamp, prompt, git
install), launch at login, desktop animation/power-profile detection, player choice and seek
rules, per-app stream capture and latency parsing, audio status and onboarding gating, light
engine fade-in, prediction gate, palette settling and Lumn fallback, vDSP-scaled FFT magnitudes,
alpha-weighted and resampled album analysis, menu labels/checks/actions and color swatches, OKLab math and palette parity (True Match, Vibrant, True Whites & Blacks, exact
white/black presets and helpers, white-cover accents, fallback),
deterministic album clustering, synthetic kick detection and timing/latency stamps, tempo lock,
24-band output, light engine beat pulses, Lumn 60/40 ring and soft swell, flash limiting,
quality frame rates, rim raster invariants and premultiplied pixel output, PNG round-trip,
contact-sheet rendering, MPRIS parsing/session selection/stale-art clearing, `parec` command and
float decoder, controller timing nudges, XDG log writing, and offscreen Qt Settings/Welcome/Mini
Player/tray menu/overlay layout.

The core logic, palette extraction, rim raster, preview rendering and the Qt windows (offscreen)
were tested on macOS. The following Linux-only paths were **not** run on a real Linux desktop in
this workspace and need a Linux machine with X11, PulseAudio/PipeWire and MPRIS players:
`parec` capture against a live sink, `playerctl` against Spotify/Cider, actual `QSystemTrayIcon`
hosting, multi-monitor X11 window placement/click-through, Wayland behavior, and launch-at-login.

On this Mac (busy with other work at the time), one 2560x1440 frame at Maximum quality took about
16-18 ms for Music Sync with a 60 pt rim, 21-24 ms for Lumn, 44-48 ms for a 240 pt neon rim and
100-130 ms for Constellation (its star sprites are drawn per star), prepare and raster together;
a 1280x720 desktop is about four times faster. The pure-Python path is kept for machines without
numpy and is checked against the numpy path pixel for pixel.

## Artifact locations

- `beatborder/` — package and platform-free core.
- `beatborder/linux/` — Linux adapters and Qt/Tk front ends.
- `tests/` — automated test suite.
- `docs/` — preview renders.
- `beatborder.desktop`, `beatborder.svg`, `install.sh`, `run.sh` — launcher and desktop files.
