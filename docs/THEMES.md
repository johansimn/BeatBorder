# BeatBorder Themes

BeatBorder can export and import a look as a small JSON file. Share the file, edit the colors by hand, or open a pull request with your theme in [`docs/themes/`](themes/).

## Use a theme

1. Open **BeatBorder Settings** (⌘,).
2. Scroll to **Theme** and click **Import Theme…**.
3. Pick a `.beatborder.json` file. The settings apply immediately.
4. To share your current look, click **Export Theme…** and save the file.

Themes carry colors, animation mode, width, glow, quality, frame rate, resolution and beat feel. They do **not** carry permissions, display selection, HDR, hiding from capture, login items or other per-Mac settings.

## Example

Start with [`themes/constellation-ice.beatborder.json`](themes/constellation-ice.beatborder.json):

```json
{
  "version": 1,
  "name": "Constellation Ice",
  "mode": "constellation",
  "colorSource": "custom",
  "colorStyle": "vibrant",
  "intensity": 1.0,
  "thickness": 120,
  "sensitivity": 0.7,
  "quality": "extreme",
  "frameRateLimit": "infinite",
  "resolution": "native",
  "equalizer": false,
  "movingLights": false,
  "reduceFlashing": false,
  "whiteCoverAccents": false,
  "syncOffset": 0,
  "customA": "#7C5CFF",
  "customB": "#22D3EE",
  "hdr": false
}
```

## Fields

| Field | Values | Notes |
|---|---|---|
| `version` | `1` | Required. |
| `name` | string | Shown only as the suggested export filename. |
| `mode` | `musicSync`, `constellation`, `lumn`, `flow`, `idle`, `still` | Animation mode. |
| `colorSource` | `album`, `custom`, `sunset`, `ocean`, `neon`, `aurora`, `mono`, `trueWhite`, `trueBlack` | Use `custom` for `customA` / `customB`. |
| `colorStyle` | `trueMatch`, `vibrant`, `trueNeutrals` | Album color matching style. |
| `intensity` | `0.2`–`1.5` | Overall glow; clamped on import. |
| `thickness` | `20`–`500` | Rim reach in points; clamped on import. |
| `sensitivity` | `0`–`1` | Beat punch; `0` means no beat flashes. |
| `syncOffset` | `-100`–`300` | Fine beat timing in milliseconds. |
| `quality` | `low`, `normal`, `extreme` | Rendering and analysis quality. |
| `frameRateLimit` | `30`, `60`, `75`, `90`, `100`, `120`, `144`, `165`, `180`, `240`, `360`, `480`, `infinite` | Optional frame-rate cap. `infinite` uses the display's full refresh rate. |
| `resolution` | `native`, `360p`, `480p`, `720p`, `1080p`, `2k`, `4k`, `5k`, `6k`, `8k` | Optional render resolution cap. `native` uses the full display resolution. |
| `equalizer` | boolean | Neon modes only. |
| `movingLights` | boolean | Neon modes only. |
| `reduceFlashing` | boolean | Gentler light changes. |
| `whiteCoverAccents` | boolean | Use accents on mostly white album covers. |
| `customA`, `customB` | color string | `#RRGGBB`, or `p3:r,g,b` for Display P3 colors outside sRGB. |
| `hdr` | boolean | Optional; only applies on HDR-capable displays. |

## Share a theme

Put your `.beatborder.json` file in [`docs/themes/`](themes/) and open a pull request. Add a short note with a screenshot or video if you can. Do not include personal paths or settings you do not want to share.
