# BeatBorder for Linux

An album-colored glow around the edges of your Linux desktop, ported 1:1 from the macOS and
Windows BeatBorder apps. It reads the song and cover art from MPRIS (Spotify, Cider/Apple Music,
and other players), listens to the output monitor of PulseAudio/PipeWire to find the beat, and
draws the same Tide and neon rim lighting as the Mac and Windows versions.

![BeatBorder Linux Settings, Welcome and mini player](docs/ui-windows-linux.png)

![BeatBorder Linux Tide, neon, flow and calm looks with presets](docs/preview-linux.png)

## Features

- **Animation modes:** Music Sync (beat-synced neon rim with equalizer edges, moving lights,
  accents and kick drops), **Constellation** (twinkling album-colored stars and links with a
  shooting star), **Tide** (wide, soft two-color 60/40 album wash that swells with the beat),
  Flow, Calm and Still.
- **Themes and updates:** JSON theme import/export with colors, modes, width, glow, quality,
  frame rate and resolution. The GitHub updater checks `main` from a git checkout; release builds
  open the release page for the new version.
- **Colors:** True Match, Vibrant and **True Whites & Blacks** OKLab album palettes shaped with
  the same rules as the Mac and Windows apps (true white and true black are kept exact in the last
  mode). Includes the **Use accent colors on white covers** option for True Match, Custom gradient,
  and the built-in Sunset, Ocean, Neon, Aurora, Moonlight, True White and True Black presets.
- **Beat sync:** 24-band equalizer, tempo/phase lock, predictive beat grid, soft Tide attack,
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
- **Windows/UI:** System tray icon with the full BeatBorder menu (same labels, checks, swatches
  and timing controls as the Windows tray), the 480x640 dark grouped **Settings** window, the
  520x560 first-run **Welcome** window, and the 320x96 translucent **Mini Player** with cover art,
  title, artist, elapsed/total time and transport buttons.
- **Desktop integration:** click-through edge-strip overlay across all displays or the main
  display, open at login (XDG autostart), open log folder, JSON settings with import of Windows
  PascalCase keys, single log file rotation, `--diagnostics` and an offline `--preview` renderer.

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
written to `$XDG_DATA_HOME/BeatBorder/beatborder.log` (menu: **More → Open Log Folder**).

## How it works

- **Core (platform-free):** `beatborder/color.py` (OKLab/OKLCh), `palette.py` (dense k-means++
  album analysis, True Match/Vibrant shaping, white-cover accents, ring blending),
  `beat_detector.py` (48 kHz FFT onset analysis, tempo/phase grid, 24 bands),
  `beat_state.py`, `light_engine.py` (beat envelope, predictions, flash governor, Tide and
  neon frame state) and `rim_raster.py` (same four edge-strip raster as `Shader.swift` and
  `RimRaster.cs`, with the same Tide and neon curves).
- **Linux adapters:** `linux/mpris.py` polls `playerctl` for MPRIS sessions and parses metadata;
  it loads cover art from `file://`, `data:` or `http(s)` URLs and extracts both palettes.
  `linux/audio.py` runs `parec` on the default sink's monitor (`<sink>.monitor` or
  `@DEFAULT_MONITOR@`) as 48 kHz mono float32 and feeds `BeatDetector` without writing audio
  to disk. `linux/controller.py` wires settings, player, audio and engine together.
- **UI:** `linux/qt_ui.py` implements the tray menu, Settings, Welcome, Mini Player and runtime;
  `menu_model.py` is the platform-free menu definition shared with the parity tests;
  `linux/overlay.py` places four click-through Qt strip windows on each selected display and
  repaints them from `RimRaster` at the engine's requested frame rate.
- **Fallback:** `linux/tk_ui.py` is the no-PyQt6 preview window. `preview.py` and `imageio.py`
  render the offline PNG contact sheet and handle image loading without GUI toolkits.

## Linux desktop notes and limits

- **X11 vs Wayland:** the click-through overlay sets `X11BypassWindowManagerHint` and positions
  four frameless, always-on-top, input-transparent strip windows at screen edges. This works on
  X11 sessions and XWayland with a compositor. Native Wayland compositors generally do not let
  ordinary clients position always-on-top overlays without the `wlr-layer-shell` protocol;
  there the tray, settings and Mini Player still work, but a native Wayland layer-shell overlay
  is not implemented. Use an X11 session (or XWayland) for the full edge glow.
- **Tray:** Qt's `QSystemTrayIcon` uses StatusNotifier/AppIndicator where available. GNOME may
  need the AppIndicator/KStatusNotifierItem extension; the Settings window opens automatically
  when no system tray is available. A left click toggles the light; the right-click menu mirrors
  the Windows tray.
- **Audio capture scope:** unlike the macOS per-app Core Audio tap, PulseAudio/PipeWire monitor
  capture records the monitor of the default output sink, so all sound played to that sink is
  analysed while the selected player is playing. Nothing is written to disk.
- **Album art:** cover decoding uses Pillow, then Qt's image plugins, then the built-in PNG
  decoder. Keeping Pillow installed (as `install.sh` does) supports JPEG/WebP covers in all
  modes. When a new track has no cover, the previous cover and palettes are cleared.
- **Timing:** Linux applies a 35 ms capture-path latency plus the user's Beat Timing offset;
  unlike macOS it cannot read per-device output latency automatically. Use the Beat Timing
  slider or the 5 ms Earlier/Later buttons for Bluetooth speakers or headphones.
- **Hide from screenshots / Show in Dock:** stored and exposed in the UI for parity; enforcing
  them depends on the X11/Wayland compositor and window manager and is best-effort. **HDR glow**
  is disabled on Linux because the overlay renders in SDR sRGB.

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

Covered areas: settings defaults and Windows-key migration, menu labels/checks/actions and color
swatches, OKLab math and palette parity (True Match, Vibrant, True Whites & Blacks, exact
white/black presets and helpers, white-cover accents, fallback),
deterministic album clustering, synthetic kick detection and timing/latency stamps, tempo lock,
24-band output, light engine beat pulses, Tide 60/40 ring and soft swell, flash limiting,
quality frame rates, rim raster invariants and premultiplied pixel output, PNG round-trip,
contact-sheet rendering, MPRIS parsing/session selection/stale-art clearing, `parec` command and
float decoder, controller timing nudges, XDG log writing, and offscreen Qt Settings/Welcome/Mini
Player/tray menu/overlay layout.

The core logic, palette extraction, rim raster, preview rendering and the Qt windows (offscreen)
were tested on macOS. The following Linux-only paths were **not** run on a real Linux desktop in
this workspace and need a Linux machine with X11, PulseAudio/PipeWire and MPRIS players:
`parec` capture against a live sink, `playerctl` against Spotify/Cider, actual `QSystemTrayIcon`
hosting, multi-monitor X11 window placement/click-through, Wayland behavior, and launch-at-login.

On this Mac, the numpy rim raster measured about 25 ms for all four strips at 2560x1440 with a
60 pt rim (about 40 fps); a 1280x720 desktop is comfortably faster. The pure-Python path is kept
for machines without numpy and is covered by the same pixel invariants.

## Artifact locations

- `beatborder/` — package and platform-free core.
- `beatborder/linux/` — Linux adapters and Qt/Tk front ends.
- `tests/` — automated test suite.
- `docs/` — preview renders.
- `beatborder.desktop`, `beatborder.svg`, `install.sh`, `run.sh` — launcher and desktop files.
