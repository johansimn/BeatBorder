# BeatBorder

A glow around the edges of your Mac's (or PC's) screen that moves with your music. It listens to the sound your computer already plays — no microphone, no screen recording, nothing saved — and takes its colors from the album art of whatever's playing in Spotify or Apple Music.

[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square)](#download) [![Windows 10/11](https://img.shields.io/badge/Windows-10%20%2F%2011-2563eb?style=flat-square)](#windows-preview) [![Linux](https://img.shields.io/badge/Linux-preview-16a34a?style=flat-square)](#linux-preview) [![Latest release](https://img.shields.io/github/v/release/johansimn/BeatBorder?style=flat-square&label=release)](../../releases/latest)

https://github.com/user-attachments/assets/ac987573-404b-455d-a367-b0a095ea30e4

> **Every picture and clip on this page is a real screen recording of BeatBorder running on a MacBook Pro**, recorded at the display's full 3600 × 2338 and 60 fps with music playing in Spotify (the clips are scaled down to fit GitHub's 10 MB limit for videos). Nothing is rendered or mocked up. To keep the desktop clean, the recordings include only BeatBorder's light and the wallpaper; other windows, desktop icons and the Dock were left out. The notch at the top is the real one: BeatBorder lights around it.

**[Download for Mac](../../releases/latest)** · [See it](#see-it) · [Windows](#windows-preview) · [Linux](#linux-preview) · [Using it](#using-it) · [How it works](#how-it-works) · [Build](#build-from-source)

## See it

All six animation modes plus Equalizer Edges, one after another (34 s, silent):

https://github.com/user-attachments/assets/49638965-370d-49cc-86ac-cf194e573b65

▶ **[Full-resolution reel](../../releases/download/v1.3/BeatBorder-Screen-Modes.mp4)** (MP4, 3600 × 2338, 60 fps, 108 MB) · each mode on its own: [Music Sync](../../releases/download/v1.3/BeatBorder-Screen-musicSync.mp4) · [Lumn](../../releases/download/v1.3/BeatBorder-Screen-lumn.mp4) · [Constellation](../../releases/download/v1.3/BeatBorder-Screen-constellation.mp4) · [Equalizer Edges](../../releases/download/v1.3/BeatBorder-Screen-eq.mp4) · [Flow](../../releases/download/v1.3/BeatBorder-Screen-flow.mp4) · [Calm](../../releases/download/v1.3/BeatBorder-Screen-idle.mp4) · [Still](../../releases/download/v1.3/BeatBorder-Screen-still.mp4) · 🖼 **[Full-resolution stills](../../releases/download/v1.3/BeatBorder-Real-Stills.zip)** (ZIP, 16 MB)

### Up close

**Music Sync.** Kicks flash the rim, the bass swells it and the highs make it shimmer.

https://github.com/user-attachments/assets/97ee0224-0629-402e-bc07-1ad86a2df703

**Equalizer Edges.** Music Sync with the 24-band equalizer on: bass at the bottom, highs up around the notch.

https://github.com/user-attachments/assets/a184440a-25c8-4a92-8d7d-81ef3ea11c6d

**Constellation, close-up.** The top-right quarter of the screen, enlarged: album-coloured stars twinkle, flare and link up along the rim with the beat.

https://github.com/user-attachments/assets/6977383d-66d0-4e9b-97af-07e5d23a74a6

### Every mode

Click a picture for that mode's full-resolution 10-second clip.

<table>
<tr>
<td width="50%" valign="top"><a href="../../releases/download/v1.3/BeatBorder-Screen-musicSync.mp4"><img src="docs/media/real/beatborder-music-sync.jpg" alt="Music Sync mode, recorded live" width="100%"></a><br><strong>Music Sync</strong><br><sub>Pulses with the beat of what's playing.</sub></td>
<td width="50%" valign="top"><a href="../../releases/download/v1.3/BeatBorder-Screen-lumn.mp4"><img src="docs/media/real/beatborder-lumn.jpg" alt="Lumn mode, recorded live" width="100%"></a><br><strong>Lumn</strong><br><sub>A wide, soft two-colour wash from the album art (60 / 40) that fades in from the bezel and swells with each beat.</sub></td>
</tr>
<tr>
<td width="50%" valign="top"><a href="../../releases/download/v1.3/BeatBorder-Screen-constellation.mp4"><img src="docs/media/real/beatborder-constellation.jpg" alt="Constellation mode, recorded live" width="100%"></a><br><strong>Constellation</strong><br><sub>Stars link and twinkle around the rim with the beat. It's subtle on purpose and leaves the middle of the screen clear.</sub></td>
<td width="50%" valign="top"><a href="../../releases/download/v1.3/BeatBorder-Screen-eq.mp4"><img src="docs/media/real/beatborder-equalizer-edges.jpg" alt="Music Sync with Equalizer Edges, recorded live" width="100%"></a><br><strong>Equalizer Edges</strong><br><sub>An option for Music Sync: the whole rim becomes a 24-band equalizer.</sub></td>
</tr>
<tr>
<td width="50%" valign="top"><a href="../../releases/download/v1.3/BeatBorder-Screen-flow.mp4"><img src="docs/media/real/beatborder-flow.jpg" alt="Flow mode, recorded live" width="100%"></a><br><strong>Flow</strong><br><sub>The album colours drift slowly around the screen.</sub></td>
<td width="50%" valign="top"><a href="../../releases/download/v1.3/BeatBorder-Screen-idle.mp4"><img src="docs/media/real/beatborder-calm.jpg" alt="Calm mode, recorded live" width="100%"></a><br><strong>Calm</strong><br><sub>Slow, gentle breathing.</sub></td>
</tr>
<tr>
<td width="50%" valign="top"><a href="../../releases/download/v1.3/BeatBorder-Screen-still.mp4"><img src="docs/media/real/beatborder-still.jpg" alt="Still mode, recorded live" width="100%"></a><br><strong>Still</strong><br><sub>A steady glow.</sub></td>
<td width="50%" valign="top"><a href="../../releases/download/v1.3/BeatBorder-Screen-constellation.mp4"><img src="docs/media/real/beatborder-constellation-closeup.jpg" alt="Close-up of the top-right quarter in Constellation mode" width="100%"></a><br><strong>Constellation, close-up still</strong><br><sub>The top-right quarter of the Constellation frame above, at full resolution.</sub></td>
</tr>
</table>

<sub>The colours change from blue to gold partway through because Spotify moved on to the next song, and BeatBorder followed its album art.</sub>

## Download

**Homebrew (macOS):**

```sh
brew tap johansimn/beatborder https://github.com/johansimn/BeatBorder
brew install --cask johansimn/beatborder/beatborder
```

From a clone, `brew install --cask ./Casks/beatborder.rb` works too. The cask installs the ad-hoc signed zip from the matching GitHub release; verify it with [`docs/SIGNING.md`](docs/SIGNING.md).

**Direct:** grab **BeatBorder.zip** (and its `.sha256`) from the [latest release](../../releases/latest).

You need **macOS 26 (Tahoe) or newer** and the **Spotify desktop app** or **Apple Music**. See [`docs/INSTALL.md`](docs/INSTALL.md) for every install path and [`docs/SIGNING.md`](docs/SIGNING.md) for the exact code-signing and verification details.

1. Unzip it and drag **BeatBorder.app** into Applications.
2. Open it. macOS will say it can't check it for malware, because the build is ad-hoc signed and not notarized: it isn't from the App Store or a paid Apple developer account. Click Done, open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to BeatBorder. You only do this once. The exact verification commands are in [`docs/SIGNING.md`](docs/SIGNING.md).
3. The welcome window explains the two permissions and asks for each one when you press its
   button: reading your music app (for the song and its album colors) and System Audio Recording
   (BeatBorder listens to Spotify and Apple Music only, to find the beat; no microphone, no screen recording, nothing saved).

## Windows (preview)

BeatBorder also runs on **Windows 10 (version 2004 or newer) and Windows 11**, with the same
modes as macOS — Music Sync, Constellation, Lumn, Flow, Calm and Still — plus the Settings window,
Mini Player, Welcome flow, theme import/export, frame-rate and resolution presets, and the GitHub
auto-updater. Grab **BeatBorder-Windows-x64.zip** (or **-ARM64** for Snapdragon PCs) from the
[v1.3 release](../../releases/tag/v1.3), unzip it anywhere and run **BeatBorder.exe**.
SmartScreen may say "Windows protected your PC" because it isn't signed: click **More info → Run anyway**.

It lives in the tray next to the clock: click the icon to turn the light on or off. Right-click it for
the same menu as the Mac's menu bar icon (now playing with playback controls, Light On, Animation,
Colors, an inline Glow slider, the Beat Sync status, Check for Updates…, Settings… and Quit);
everything else is in Settings, laid out like the Mac's. It uses the same beat detector, light engine
and album colors as the Mac app. The song and cover come from Windows' media controls, and the beat
from a capture of Spotify's or Apple Music's own sound (nothing is recorded or saved). The current
build includes Lumn, True Match / Vibrant / True Whites & Blacks, white-cover accents, True White and
True Black presets, and ±5 ms beat timing controls. The output delay of your speakers or headphones
is measured and compensated automatically, Bluetooth included.

The Windows version is new and hasn't been tested on many PCs yet. HDR glow is macOS-only. If
something's off, the log is under Settings → Updates → Open Log Folder.

## Linux (preview)

BeatBorder for Linux lives in [`linux/`](linux/README.md). It reads the song and cover through MPRIS,
listens to the PulseAudio/PipeWire output monitor for beats, and draws the same modes as macOS —
Music Sync, Constellation, Lumn, Flow, Calm and Still — in a click-through X11/XWayland overlay. It
includes the tray menu, Settings, Welcome and Mini Player windows, True Match / Vibrant / True Whites
& Blacks palettes, True White and True Black presets, the 24-band equalizer, theme import/export,
frame-rate and resolution presets, and the GitHub auto-updater.

Native Wayland layer-shell, HDR glow, and live Linux audio/MPRIS/tray paths are not verified in this
workspace. See the Linux README for requirements, limitations and test commands.

## Android and iOS (preview)

BeatBorder for phones lives in [`mobile/`](mobile/README.md), a Flutter app that runs the same beat
detector, light engine, album colors and shader as the Mac app, with the same modes — Music Sync,
Constellation, Lumn, Flow, Calm and Still — and the Mac's menu (as the home screen), Settings, Welcome
and Mini Player, theme import/export, frame-rate and resolution presets and the GitHub update check.

On **Android** the light glows around the screen over every app, wrapping the camera cut-out; it reads
the song and cover from Spotify or Apple Music and listens to the player's own sound for the beat. On
**iOS** the light shines inside BeatBorder only (iOS doesn't let apps draw over others), around the
real screen edge and the Dynamic Island, with Apple Music's songs and the beat heard through the
microphone if you allow it.

Not on the phones: HDR glow, 16-bit Display P3, Show in Dock and multiple displays; on iOS also Spotify
and launch at login. The phone versions are new and have only run on an emulator and a simulator so far.

## Using it

- **Click** the screen icon in the menu bar to turn the light on or off. Off really is off: nothing
  is drawn, no audio is analysed and no music app is asked anything.
- **Right-click** it for the essentials: what's playing, animation, colors and glow.
- **Settings** (⌘, or the menu's Settings…) has everything else: music source, width, beat punch,
  beat delay, quality, moving lights, equalizer edges, displays, HDR, mini player, launch at login
  and Reduce Flashing. It works with the keyboard and VoiceOver.
- Keep it in the Dock (right-click → Options → Keep in Dock) and click the Dock icon to toggle too.

**Music source.** Automatic follows whichever app is playing (the one that started last if both
are). You can also pin it to Spotify or Apple Music in Settings. In Automatic, BeatBorder asks to read
Apple Music only once you actually play something in it.

**Animation.** Music Sync pulses with the beat. With nothing playing for a few seconds it settles
into a still glow and stops drawing until the music comes back. **Constellation** fills the rim with twinkling album-colored stars joined by fine constellation lines; the stars drift slowly, brighten in a wave around the edge, flare and multiply their links with each beat, and one shooting star circles the screen. It uses the same system-audio beat detection, skips the equalizer, lets Moving lights toggle the shooting star, and leaves the middle of the screen clear. **Lumn** draws the soft ambient wash
described above: two album colors split 60/40 around the rim, a thin always-lit rim and a wide soft
wash whose three broad lobes (plus a fine six-lobe ripple) travel around the screen, swelling wider
and brighter with each beat. It skips the equalizer, comets and accents. Flow drifts the colors
around the screen, Calm breathes slowly, and Still is a steady glow.

**Quality**

| | Battery Saver | Balanced | Maximum |
|---|---|---|---|
| Glow detail | half | full Retina | full Retina, 16-bit color |
| Default frame rate with music | 30 fps | 60 fps | 120 fps (ProMotion) |
| Beat detection step | 10.7 ms | 10.7 ms | 5.3 ms |

**Frame rate and resolution.** Settings → Performance adds frame-rate presets (30, 60, 75, 90, 100,
120, 144, 165, 180, 240, 360 and 480 fps, plus Infinite for the display's full refresh rate) and
resolution presets (360p, 480p, 720p, 1080p, 2K, 4K, 5K, 6K, 8K and Display (Native)). New installs
start at Maximum quality, Infinite and Display (Native), so they use the best quality and frame rate
the display can show.

Paused or with nothing playing, Music Sync draws nothing at all; Flow runs at 30 fps and Calm at 20
fps in every quality. HDR (brighter than white on XDR displays) is a separate switch because it
raises the whole display's power use.

**Updates.** BeatBorder checks GitHub Releases once a day and can install a newer version in place.
Use **Check for Updates…** in the menu or Settings → Updates to check at any time.

**Timing.** Beats are stamped at the moment each kick starts, and the delay of the device the music
really plays through (built-in speakers, AirPods, AirPlay) is read and followed automatically. When
the song has a steady beat the flash is fired from the tempo grid, so it lands on the beat instead
of a little after it. Beat Delay is only for fine-tuning.

**Flashing.** The light never flashes more than three times a second (the WCAG 2.3.1 limit), and
Beat Punch at 0 means no beat flashes at all. Reduce Flashing makes every change gentle; it is also
on whenever Reduce Motion or Dim Flashing Lights is on in System Settings.

## Themes and community looks

Settings → **Theme** can export your current look as a `.beatborder.json` file and import one someone shared. Themes carry colors, animation mode, width, glow, quality, frame rate, resolution and beat feel; permissions and display settings stay on each Mac. The schema and a ready-to-edit example are in [`docs/THEMES.md`](docs/THEMES.md) and [`docs/themes/constellation-ice.beatborder.json`](docs/themes/constellation-ice.beatborder.json). To share a look, add your JSON file under `docs/themes/` and open a pull request.

A small, dismissible **Star BeatBorder on GitHub** link sits at the bottom of Settings. Click **Dismiss** and it stays hidden.

## How it works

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
- **Constellation drawing**: the same Metal shader uses mode 2. Each screen cell holds one deterministic star; stars drift on the music clock, twinkle, cross-flare when they are anchors, and link to close right/down neighbours when their hashes agree. A faint dark veil inside the rim keeps the stars readable on bright wallpapers. The beat adds a soft ~45 ms pulse to star size, brightness and link strength; when Moving lights is on, a single shooting star travels around the perimeter on the same clock. It skips the equalizer, and uses about the same strip layout as the neon modes.

### Perceptual OKLab Album Color Matching

BeatBorder extracts wide-gamut Display P3 clusters in OKLab rather than forcing raw hue histograms into
blown-out neons, keeping deep blues deep, golds warm, and multi-color covers cleanly balanced.

## Build from source

Windows: `dotnet publish windows/BeatBorder.Windows.csproj -c Release -r win-x64 --self-contained -p:PublishSingleFile=true`
(.NET 8 SDK; it builds on a Mac too). Windows parity tests:
`dotnet run --project windows/tests/BeatBorder.ParityTests.csproj -c Release`.

Android and iOS: `cd mobile && flutter build apk --release` or `flutter build ios --release` (Flutter 3.50+);
tests: `flutter test`. See [mobile/README.md](mobile/README.md).

How every Mac feature, effect and setting carries over to Windows, Linux, Android and iOS, and how
that is checked against the Mac: [`docs/PLATFORMS.md`](docs/PLATFORMS.md).

Linux: `cd linux && ./install.sh` (or `./run.sh`); tests: `QT_QPA_PLATFORM=offscreen python3 -m unittest discover -s tests` (63 tests, including the numpy raster parity check when numpy is installed).

Mac:

Needs the Xcode Command Line Tools only.

```sh
./build.sh       # builds build/BeatBorder.app
./package.sh     # builds a universal (Apple silicon + Intel) dist/BeatBorder.zip and .sha256
./beatbench.sh   # offline beat-sync bench (no audio permission needed); `./beatbench.sh check` fails on regressions
./beatbench.sh check -mode lumn   # Lumn mode: 60/40 ring, beat swell, flash limit
./beatbench.sh check -mode constellation   # Constellation: look flag, beat swell, wake, flash limit
./tools/palettetest.sh              # True Match / Vibrant / True Whites & Blacks palette checks
./tools/shadercheck.sh             # compiles the Metal shader offline
./tools/render4k.sh images /tmp/beat-4k   # offline 4K renders of the shader (not used on this page)
```

`beatbench.sh` runs the app's real beat detector and light engine on synthetic songs and on the Apple
Loops installed with macOS, and reports kick accuracy, timing against the beat, tempo lock, flashes
per second and idle frame rates. Add `-quality extreme` for the 5.3 ms analysis step.
