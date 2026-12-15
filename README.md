# BeatBorder

A glow around the edges of your Mac's (or PC's) screen. It takes its colors from the album art of whatever
you're playing in Spotify or Apple Music. In the neon modes, kicks flash it, the bass swells it, the
highs make it shimmer, and the whole rim works as an equalizer (bass at the bottom, highs up around
the notch). **Lumn** mode is the wide, soft two-color ambient wash: album colors at 60% / 40%, fading
smoothly inward from the bezel and swelling gently with each beat.

![BeatBorder neon rim light wrapping the MacBook notch with the Liquid Glass Mini Player](docs/media/beatborder-hero.png)

## Video Demo (turn sound on)

**Hero Walkthrough — Music Sync, OKLab Album Crossfades, Equalizer Edges & Windows 11 Preview** ([full 1080p MP4](../../releases/download/v1.2/BeatBorder-Hero-Demo.mp4))

https://github.com/user-attachments/assets/e1a56e1e-6b4a-41f3-a1b2-a08933c0189b

![BeatBorder live animated preview showing Music Sync and OKLab color crossfade](docs/media/beatborder-hero-demo.gif)

**Animation Modes & 24-Band Rim Equalizer (Music Sync vs Flow vs Calm vs Equalizer Edges)** ([full 1080p MP4](../../releases/download/v1.2/BeatBorder-Modes-and-Equalizer.mp4))

https://github.com/user-attachments/assets/a71c0899-31fb-4766-8170-52da805d9621

![BeatBorder animation modes and 24-band equalizer comparison](docs/media/beatborder-modes.gif)

## Download

Grab **BeatBorder.zip** from the [latest release](../../releases/latest).

You need **macOS 26 (Tahoe) or newer** and the **Spotify desktop app** or **Apple Music**.

1. Unzip it and drag **BeatBorder.app** into Applications.
2. Open it. macOS will say it can't check it for malware, because it isn't from the App Store or a
   paid Apple developer account. Click Done, open **System Settings → Privacy & Security**, scroll
   down and click **Open Anyway** next to BeatBorder. You only do this once.
3. The welcome window explains the two permissions and asks for each one when you press its
   button: reading your music app (for the song and its album colors) and System Audio Recording
   (BeatBorder listens to Spotify and Apple Music only, to find the beat; nothing is recorded or saved).

## Windows (preview)

BeatBorder also runs on **Windows 10 (version 2004 or newer) and Windows 11**, with the same
Lumn mode and beat-synced neon modes. Grab
**BeatBorder-Windows-x64.zip** (or **-ARM64** for Snapdragon PCs) from the
[Windows release](../../releases/tag/v1.2-windows), unzip it anywhere and run **BeatBorder.exe**.
SmartScreen may say "Windows protected your PC" because it isn't signed: click **More info → Run anyway**.

It lives in the tray next to the clock: click the icon to turn the light on or off, right-click it for
everything else (animation, colors, glow, width, beat punch, beat delay, quality, music source,
displays, moving lights, equalizer edges, Reduce Flashing, hide from screenshots, start with Windows).
It uses the same beat detector, light engine and album colors as the Mac app. The song and cover come
from Windows' media controls, and the beat from a capture of Spotify's or Apple Music's own sound
(nothing is recorded or saved). The current build includes Lumn, True Match / Vibrant / True Whites &
Blacks, white-cover accents, True White and True Black presets, and ±5 ms beat timing controls.
With Bluetooth headphones, set Beat Delay to +200 ms.

The Windows version is new and hasn't been tested on many PCs yet. The tray menu holds the settings;
the separate Settings and Mini Player windows and HDR glow are macOS-only. If something's off, the
log is under right-click → More → Open Log Folder.

![BeatBorder Windows 10 and 11 preview showing layered rim glow and system tray menu](docs/media/beatborder-windows-preview.png)

## Linux (preview)

BeatBorder for Linux lives in [`linux/`](linux/README.md). It reads the song and cover through MPRIS,
listens to the PulseAudio/PipeWire output monitor for beats, and draws the same Lumn and neon rim
looks in a click-through X11/XWayland overlay. It includes the tray menu, Settings, Welcome and Mini
Player windows, True Match / Vibrant / True Whites & Blacks palettes, True White and True Black
presets, the 24-band equalizer and 63 automated tests.

Native Wayland layer-shell, HDR glow, and live Linux audio/MPRIS/tray paths are not verified in this
workspace. See the Linux README for requirements, limitations and test commands.

## Using it

- **Click** the screen icon in the menu bar to turn the light on or off. Off really is off: nothing
  is drawn, no audio is analysed and no music app is asked anything.
- **Right-click** it for the essentials: what's playing, animation, colors and glow.
- **Settings** (⌘, or the menu's Settings…) has everything else: music source, width, beat punch,
  beat delay, quality, moving lights, equalizer edges, displays, HDR, mini player, launch at login
  and Reduce Flashing. It works with the keyboard and VoiceOver.
- Keep it in the Dock (right-click → Options → Keep in Dock) and click the Dock icon to toggle too.

![BeatBorder macOS UI: Welcome window, Settings window, Menu bar, and Liquid Glass Mini Player](docs/media/beatborder-mac-ui.png)

**Music source.** Automatic follows whichever app is playing (the one that started last if both
are). You can also pin it to Spotify or Apple Music in Settings. In Automatic, BeatBorder asks to read
Apple Music only once you actually play something in it.

**Animation.** Music Sync pulses with the beat. With nothing playing for a few seconds it settles
into a still glow and stops drawing until the music comes back. **Lumn** draws the soft ambient wash
described above: two album colors split 60/40 around the rim, a thin always-lit rim and a wide soft
wash whose three broad lobes (plus a fine six-lobe ripple) travel around the screen, swelling wider
and brighter with each beat. It skips the equalizer, comets and accents. Flow drifts the colors
around the screen, Calm breathes slowly, and Still is a steady glow.

**Quality**

| | Battery Saver | Balanced | Maximum |
|---|---|---|---|
| Resolution | half | full Retina | full Retina, 16-bit color |
| Frame rate with music | 30 fps | 60 fps | 120 fps (ProMotion) |
| Beat detection step | 10.7 ms | 10.7 ms | 5.3 ms |

Paused or with nothing playing, Music Sync draws nothing at all; Flow runs at 30 fps and Calm at 20
fps in every quality. HDR (brighter than white on XDR displays) is a separate switch because it
raises the whole display's power use.

**Timing.** Beats are stamped at the moment each kick starts, and the delay of the device the music
really plays through (built-in speakers, AirPods, AirPlay) is read and followed automatically. When
the song has a steady beat the flash is fired from the tempo grid, so it lands on the beat instead
of a little after it. Beat Delay is only for fine-tuning.

**Flashing.** The light never flashes more than three times a second (the WCAG 2.3.1 limit), and
Beat Punch at 0 means no beat flashes at all. Reduce Flashing makes every change gentle; it is also
on whenever Reduce Motion or Dim Flashing Lights is on in System Settings.

## How it works

![BeatBorder audio-to-photons pipeline diagram](docs/media/beatborder-how-it-works.png)

- **Audio**: a private Core Audio process tap on Spotify and Apple Music only (macOS 26), analysed in
  memory with an FFT. Capture runs only while one of them is actually playing. Kicks come from
  spectral flux in the 40–150 Hz band against an adaptive threshold. A kick only counts when the kick
  band really carries energy (against the song's own kicks and the rest of the low and mid spectrum),
  so pads, plucks and breakdowns don't invent beats, and bass-line notes are told apart from kicks.
  Each kick is then timed in the waveform itself: the low-passed energy shows where it starts, to
  about a millisecond.
- **Tempo**: the autocorrelation of the onsets, scored with the half-bar and the bar so that 3:2 and
  octave misreadings lose, gives the beat period; a comb over the same onsets gives the phase. After
  a pause, a seek, or kicks that keep landing off the grid, the phase is re-learnt from the next kick.
- **Light**: kicks that repeat bar to bar, and every beat of a four-on-the-floor song, are predicted
  and fired on the frame closest to the beat. A late detection of a beat that already flashed only
  confirms it. Frames are timed for when they reach the screen, measured from Metal's presented
  handlers.
- **Song and colors**: Apple Events to the music app; album art from Spotify's CDN or straight from
  Apple Music. The cover is clustered in OKLab (a perceptual color space) into its real color regions,
  weighted by size and colorfulness, with small vivid accents kept. Each becomes light with its exact
  hue, at the lightness where the screen shows that hue most vividly, so deep blues stay deep, browns
  become amber rather than neon orange, and black-and-white covers get a soft tinted white. The rim
  gradient is built and blended in OKLab on the CPU and shown exactly as chosen, and song changes
  crossfade the whole rim in OKLab, without a jump when the palettes have different lengths.
- **Drawing**: a Metal shader that only touches strips along the screen edges and around the notch,
  with the frame rate dropped whenever nothing needs to move. Lumn mode ([trylumn.xyz](https://www.trylumn.xyz/))
  is built into the same engine: a two-color OKLab palette ring (60% primary, 40% secondary) feeds a
  thin rim (`0.90 × exp(-d / (0.018 × reach))`) and a wide shoulder wash weighted by three travelling
  lobes and a faster six-lobe ripple (`1.85 × lobe^1.35 × exp(-max(d - 0.056 × reach, 0) / (0.071 × reach))`),
  cut off at 1.42× reach. It is 1.5× the neon thickness, lights the full worst-case depth during beat
  swells, and uses a soft ~45 ms beat attack with beat-driven reach/brightness swell. It skips the
  equalizer, travelling lights and accents, so its CPU cost is lower than a full neon frame.

### Perceptual OKLab Album Color Matching

BeatBorder extracts wide-gamut Display P3 clusters in OKLab rather than forcing raw hue histograms into
blown-out neons — keeping deep blues deep, golds warm, and multi-color covers cleanly balanced:

![Comparison of old hue histogram extraction versus new perceptual OKLab album color clustering across 14 album covers](docs/media/beatborder-palette-comparison.png)

## Build from source

Windows: `dotnet publish windows/BeatBorder.Windows.csproj -c Release -r win-x64 --self-contained -p:PublishSingleFile=true`
(.NET 8 SDK; it builds on a Mac too). Windows parity tests:
`dotnet run --project windows/tests/BeatBorder.ParityTests.csproj -c Release`.

Linux: `cd linux && ./install.sh` (or `./run.sh`); tests: `python3 -m unittest discover -s tests`.

Mac:

Needs the Xcode Command Line Tools only.

```sh
./build.sh       # builds build/BeatBorder.app
./package.sh     # builds a universal (Apple silicon + Intel) dist/BeatBorder.zip
./beatbench.sh   # offline beat-sync bench (no audio permission needed); `./beatbench.sh check` fails on regressions
./beatbench.sh check -mode lumn   # Lumn mode: 60/40 ring, beat swell, flash limit
./tools/palettetest.sh              # True Match / Vibrant / True Whites & Blacks palette checks
./tools/shadercheck.sh             # compiles the Metal shader offline
```

`beatbench.sh` runs the app's real beat detector and light engine on synthetic songs and on the Apple
Loops installed with macOS, and reports kick accuracy, timing against the beat, tempo lock, flashes
per second and idle frame rates. Add `-quality extreme` for the 5.3 ms analysis step.
