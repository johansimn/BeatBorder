"""Offline preview rendering: album colours, Tide/neon rims and a contact sheet.

This uses only the pure core, so it runs on macOS/Linux/CI without an X server. The launcher's
``preview`` command writes a PNG that documents the Linux port's look (same palettes, shader
curves and strip raster as the live overlay).
"""

from __future__ import annotations

import math
from typing import List, Optional, Sequence, Tuple

from .color import OKLab, RGB, _clamp, hex_rgb, rgb_bytes
from .imageio import write_png
from .light_engine import LightEngine
from .light_frame import LightFrame
from .palette import fallback_palette
from .rim_raster import RimRaster
from .settings import AnimationMode, ColorSource, Quality

# A tiny 5x7 bitmap font so the preview sheet carries captions without an external font library.
_FONT = {
    "A": ("01110", "10001", "10001", "11111", "10001", "10001", "10001"),
    "B": ("11110", "10001", "10001", "11110", "10001", "10001", "11110"),
    "C": ("01111", "10000", "10000", "10000", "10000", "10000", "01111"),
    "D": ("11110", "10001", "10001", "10001", "10001", "10001", "11110"),
    "E": ("11111", "10000", "10000", "11110", "10000", "10000", "11111"),
    "F": ("11111", "10000", "10000", "11110", "10000", "10000", "10000"),
    "G": ("01111", "10000", "10000", "10011", "10001", "10001", "01111"),
    "H": ("10001", "10001", "10001", "11111", "10001", "10001", "10001"),
    "I": ("11111", "00100", "00100", "00100", "00100", "00100", "11111"),
    "L": ("10000", "10000", "10000", "10000", "10000", "10000", "11111"),
    "M": ("10001", "11011", "10101", "10101", "10001", "10001", "10001"),
    "N": ("10001", "11001", "10101", "10011", "10001", "10001", "10001"),
    "O": ("01110", "10001", "10001", "10001", "10001", "10001", "01110"),
    "P": ("11110", "10001", "10001", "11110", "10000", "10000", "10000"),
    "R": ("11110", "10001", "10001", "11110", "10100", "10010", "10001"),
    "S": ("01111", "10000", "10000", "01110", "00001", "00001", "11110"),
    "T": ("11111", "00100", "00100", "00100", "00100", "00100", "00100"),
    "U": ("10001", "10001", "10001", "10001", "10001", "10001", "01110"),
    "V": ("10001", "10001", "10001", "10001", "10001", "01010", "00100"),
    "W": ("10001", "10001", "10001", "10101", "10101", "11011", "10001"),
    "X": ("10001", "10001", "01010", "00100", "01010", "10001", "10001"),
    "Y": ("10001", "10001", "01010", "00100", "00100", "00100", "00100"),
    "0": ("01110", "10001", "10011", "10101", "11001", "10001", "01110"),
    "1": ("00100", "01100", "00100", "00100", "00100", "00100", "01110"),
    "2": ("01110", "10001", "00001", "00110", "01000", "10000", "11111"),
    "3": ("11110", "00001", "00001", "01110", "00001", "00001", "11110"),
    "4": ("00010", "00110", "01010", "10010", "11111", "00010", "00010"),
    "5": ("11111", "10000", "11110", "00001", "00001", "10001", "01110"),
    "6": ("00110", "01000", "10000", "11110", "10001", "10001", "01110"),
    "7": ("11111", "00001", "00010", "00100", "01000", "01000", "01000"),
    "8": ("01110", "10001", "10001", "01110", "10001", "10001", "01110"),
    "9": ("01110", "10001", "10001", "01111", "00001", "00010", "01100"),
    " ": ("00000", "00000", "00000", "00000", "00000", "00000", "00000"),
    "/": ("00001", "00010", "00010", "00100", "01000", "01000", "10000"),
    "-": ("00000", "00000", "00000", "11111", "00000", "00000", "00000"),
    ".": ("00000", "00000", "00000", "00000", "00000", "00110", "00110"),
    ":": ("00000", "00110", "00110", "00000", "00110", "00110", "00000"),
}


def _draw_text(buf: bytearray, w: int, h: int, x: int, y: int, text: str, rgb: RGB, scale: int = 2) -> None:
    r, g, b = rgb_bytes(rgb)
    cx = x
    for ch in text.upper():
        glyph = _FONT.get(ch, _FONT[" "])
        for gy, row in enumerate(glyph):
            for gx, bit in enumerate(row):
                if bit == "1":
                    for oy in range(scale):
                        for ox in range(scale):
                            px, py = cx + gx * scale + ox, y + gy * scale + oy
                            if 0 <= px < w and 0 <= py < h:
                                off = (py * w + px) * 3
                                buf[off] = r
                                buf[off + 1] = g
                                buf[off + 2] = b
        cx += 6 * scale


def _background(w: int, h: int, tint: RGB) -> bytearray:
    buf = bytearray(w * h * 3)
    for y in range(h):
        for x in range(w):
            u = x / max(w - 1, 1)
            v = y / max(h - 1, 1)
            base = (
                0.035 + 0.075 * v + 0.025 * tint[0],
                0.040 + 0.070 * v + 0.026 * tint[1],
                0.060 + 0.085 * v + 0.036 * tint[2],
            )
            # subtle wallpaper glow and a soft vignette, like a dark desktop
            glow = max(0.0, 1.0 - math.hypot(u - 0.72, v - 0.25) * 1.3) ** 2 * 0.05
            vig = 1.0 - 0.35 * math.hypot(u - 0.5, v - 0.5)
            r, g, b = rgb_bytes((_clamp((base[0] + glow) * vig, 0, 1),
                                 _clamp((base[1] + glow) * vig, 0, 1),
                                 _clamp((base[2] + glow * 1.2) * vig, 0, 1)))
            off = (y * w + x) * 3
            buf[off] = r
            buf[off + 1] = g
            buf[off + 2] = b
    return buf


def _blend_premultiplied(dst: bytearray, w: int, h: int, x0: int, y0: int, sw: int, sh: int, rgba: bytes) -> None:
    """Composite premultiplied RGBA over an opaque RGB buffer."""
    for j in range(sh):
        y = y0 + j
        if y < 0 or y >= h:
            continue
        for i in range(sw):
            x = x0 + i
            if x < 0 or x >= w:
                continue
            off = (j * sw + i) * 4
            a = rgba[off + 3]
            if a == 0:
                continue
            sr, sg, sb = rgba[off], rgba[off + 1], rgba[off + 2]
            doff = (y * w + x) * 3
            inv = 255 - a
            dst[doff] = min(255, sr + (dst[doff] * inv + 127) // 255)
            dst[doff + 1] = min(255, sg + (dst[doff + 1] * inv + 127) // 255)
            dst[doff + 2] = min(255, sb + (dst[doff + 2] * inv + 127) // 255)


def _frame_for(mode: str, colors: Sequence[RGB], pulse: float = 0.35) -> Tuple[LightFrame, List[OKLab]]:
    tide = mode == AnimationMode.TIDE
    constellation = mode == AnimationMode.CONSTELLATION
    neon = not tide and not constellation
    if tide:
        labs = [OKLab.from_srgb(c) for c in colors[:2]]
        lut = LightEngine.tide_ring(labs)
    else:
        lut = LightEngine._ring_colors(colors)
        if not colors:
            lut = LightEngine._ring_colors(fallback_palette())
    f = LightFrame(
        lut=lut,
        intensity=0.92,
        thickness=46.0,
        phase=0.08,
        clock_value=3.2,
        pulse=pulse,
        level=0.45,
        travel=0.16,
        accent=0.25 if not tide else 0.0,
        streaks=1.0 if neon else 0.0,
        drop=0.0,
        eq_amount=0.75 if neon else 0.0,
        eq=[0.25 + 0.55 * abs(math.sin(i * 0.7)) for i in range(24)],
        quality=Quality.level(Quality.NORMAL),
        tide=tide,
        constellation=constellation,
    )
    return f, lut


def render_panel(width: int, height: int, mode: str, colors: Sequence[RGB],
                 label: Optional[str] = None, pulse: float = 0.35) -> bytes:
    """Render one desktop-like panel with a rim glow and optional caption; returns RGB bytes."""
    if not colors:
        colors = fallback_palette()
    bg = _background(width, height, colors[0])
    f, _ = _frame_for(mode, colors, pulse)
    raster = RimRaster(width, height, 1.0, f.thickness, mode)
    raster.prepare(f)
    for (x, y, w, h, rgba) in raster.render_all():
        _blend_premultiplied(bg, width, height, x, y, w, h, rgba)
    if label:
        _draw_text(bg, width, height, 18, height - 30, label, (0.88, 0.90, 0.96), scale=2)
    return bytes(bg)


def render_contact_sheet(path: str) -> Tuple[int, int]:
    """Write the 2x2 Linux look preview sheet (Tide, Music Sync, Flow, Calm + palette swatches)."""
    panel_w, panel_h = 640, 400
    gap = 16
    sheet_w = panel_w * 2 + gap * 3
    sheet_h = panel_h * 2 + gap * 3 + 74
    sheet = bytearray([14, 15, 21] * (sheet_w * sheet_h))
    panels = [
        ("TIDE - TRUE MATCH - 60/40", AnimationMode.TIDE, [hex_rgb(0x6C3948), hex_rgb(0xE80012)]),
        ("MUSIC SYNC - SUNSET - VIBRANT", AnimationMode.MUSIC_SYNC, ColorSource.preset(ColorSource.SUNSET)),
        ("FLOW - OCEAN", AnimationMode.FLOW, ColorSource.preset(ColorSource.OCEAN)),
        ("CALM - AURORA", AnimationMode.IDLE, ColorSource.preset(ColorSource.AURORA)),
    ]
    for idx, (label, mode, colors) in enumerate(panels):
        rgb = render_panel(panel_w, panel_h, mode, colors, label=label)
        col = idx % 2
        row = idx // 2
        x0 = gap + col * (panel_w + gap)
        y0 = gap + row * (panel_h + gap)
        for y in range(panel_h):
            dst = ((y0 + y) * sheet_w + x0) * 3
            src = y * panel_w * 3
            sheet[dst:dst + panel_w * 3] = rgb[src:src + panel_w * 3]
    # Swatch strip at the bottom: all built-in colour presets.
    y0 = gap * 3 + panel_h * 2
    swatches = []
    for source in ColorSource.ALL:
        if source == ColorSource.ALBUM:
            swatches.append(("ALBUM", fallback_palette()))
        elif source == ColorSource.CUSTOM:
            swatches.append(("CUSTOM", [hex_rgb(0xFF3CAC), hex_rgb(0x2B86C5)]))
        else:
            swatches.append((ColorSource.title(source).upper(), ColorSource.preset(source) or fallback_palette()))
    sw = (sheet_w - gap * 2) // len(swatches)
    for i, (name, colors) in enumerate(swatches):
        x0 = gap + i * sw
        for x in range(sw - 6):
            t = x / max(sw - 7, 1)
            pos = t * (len(colors) - 1)
            i0 = min(int(pos), len(colors) - 2) if len(colors) > 1 else 0
            i1 = i0 + 1 if len(colors) > 1 else 0
            frac = pos - i0 if len(colors) > 1 else 0.0
            a, b = colors[i0], colors[i1]
            c = tuple(a[k] + (b[k] - a[k]) * frac for k in range(3))
            r, g, bl = rgb_bytes(c)
            for y in range(24):
                off = ((y0 + y) * sheet_w + x0 + x) * 3
                sheet[off] = r
                sheet[off + 1] = g
                sheet[off + 2] = bl
        _draw_text(sheet, sheet_w, sheet_h, x0 + 2, y0 + 32, name, (0.72, 0.75, 0.84), scale=1)
    write_png(path, sheet_w, sheet_h, bytes(sheet))
    return sheet_w, sheet_h
