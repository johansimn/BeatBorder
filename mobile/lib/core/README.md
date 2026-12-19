# BeatBorder core (Dart)

Pure-Dart ports of the Mac app's light pipeline (`Sources/`), line by line with every constant.
No Flutter imports; the UI and platform layers feed it and draw what it returns (`lib/render/`).

| File | Ports | Notes |
|---|---|---|
| `settings.dart` | `Settings.swift` | Enums with the Mac's raw values, titles and subtitles; defaults; `Settings` over an injected `KeyValueStore` (`MemoryKeyValueStore`, `JsonKeyValueStore` for one JSON file); listeners and a `changes` stream. |
| `color_science.dart` | `ColorScience.swift`, `NSColor` helpers | OKLab/OKLCh, gamut mapping, `BBColor` (sRGB or Display P3, `#RRGGBB` / `p3:` encodings). |
| `palette.dart` | `Palette.swift` | Album palettes from RGBA pixels, the three colour styles, white-cover accents, the 256-stop ring, presets and custom colours made rim-ready. |
| `fft.dart` | vDSP (`vDSP_fft_zrip`, `vDSP_HANN_NORM`) | Same scaling as vDSP (2x DFT). |
| `beat_detector.dart`, `beat_state.dart` | `BeatDetector.swift`, `BeatState.swift` | Kicks, accents, tempo grid, levels, 24 bands. Hop per Quality; timestamps in seconds. |
| `light_engine.dart` | `LightEngine.swift` | `LightFrame` per display frame (all shader fields), flash governor (WCAG 2.3.1), frame-rate policy. System states come in through `PlatformConditions`. |
| `theme.dart` | `Theme.swift` | `.beatborder.json`: byte-identical encoding, the Mac's strict decoding, clamped `apply`. |
| `updater.dart` | `Updater.swift` (logic) | GitHub latest release, version compare, asset per platform, SHA-256 check, 24 h auto-check; network through an injected `UpdateFetch`. |
| `core.dart` | `main.swift` wiring | `BeatBorderCore`: palette choice, tempo/phase resets, latency, PCM in, frames out. |
| `numerics.dart` | — | Swift `Float` rounding (`f32`), stable sort, Swift's `max(by:)`/`min(by:)`. |

Where Swift's 32-bit `Float` decides something (palette analysis and every palette decision, the
kick-band filter that times kicks, bin constants, cusp stepping), the port computes in Float step
for step; elsewhere it uses doubles. Album analysis also reproduces CoreGraphics' 8-bit to linear
Display P3 conversion exactly, so palettes come out bit-identical to the Mac's (covers up to 640 px;
larger ones are scaled with an area average instead of CoreGraphics' resampler).

## Tests and fixtures

`test/` checks the ports against fixtures dumped from the Mac app's own Swift sources
(`tools/swiftdump`, which also renders small frames with the Metal shader for the shader test).
Regenerate them on a Mac with:

```sh
tools/swiftdump/dump.sh                 # all parts into mobile/test/fixtures
tools/swiftdump/dump.sh mobile/test/fixtures palette light   # only some
```

Parts: `settings color theme palette beat light glow`. The light dump needs Reduce Motion, Dim
Flashing Lights and Low Power Mode off. The full-size shader comparison is
`tools/parity/run.sh <outdir> flutter`.
