#!/usr/bin/env python3
"""Writes the parity frame specs: one light frame per case, rendered by every port.

Each spec is a light frame as LightEngine hands it to the renderer (mode, thickness in points,
beat envelopes, equalizer bands, quality) plus the 256-stop palette ring as gamma-encoded sRGB.
The Mac renderer (macrender.swift, the app's Metal shader), the Windows raster (RimRaster.cs via
the parity tests' `render` command), the Linux raster (rim_raster.py) and the Flutter shader all
draw the same specs, and compare.py diffs them against the Mac.

Usage: frames.py <out.json> [--size WxH]
"""

from __future__ import annotations

import json
import math
import sys


def _to_linear(c: float) -> float:
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def _to_gamma(c: float) -> float:
    c = min(max(c, 0.0), 1.0)
    return c * 12.92 if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055


def oklab(rgb):
    r, g, b = (_to_linear(x) for x in rgb)
    l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
    m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
    s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
    l, m, s = (math.copysign(abs(x) ** (1 / 3), x) for x in (l, m, s))
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)


def from_oklab(lab):
    L, a, b = lab
    l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3
    m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3
    s = (L - 0.0894841775 * a - 1.2914855480 * b) ** 3
    return tuple(_to_gamma(x) for x in (
        4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))


def hexrgb(h: int):
    return ((h >> 16) / 255.0, ((h >> 8) & 255) / 255.0, (h & 255) / 255.0)


def ring(hexes, hold=0.55):
    """256 stops: each colour holds part of its stretch, OKLab blends in between (wraps)."""
    labs = [oklab(hexrgb(h)) for h in hexes]
    n = len(labs)
    out = []
    for i in range(256):
        t = i / 256 * n
        k = int(t) % n
        f = t - int(t)
        f = 0.0 if f < hold else (f - hold) / (1 - hold)
        f = f * f * (3 - 2 * f)
        a, b = labs[k], labs[(k + 1) % n]
        lab = tuple(a[j] + (b[j] - a[j]) * f for j in range(3))
        out.append([round(c, 6) for c in from_oklab(lab)])
    return out


ALBUM = [0xE8463C, 0xF2B33D, 0x2F7DE1, 0x9B4BD8]       # a four-colour cover
LUMN = [0xFF5E62] * 3 + [0x3A86FF] * 2                 # Lumn's 60 / 40 two-colour ring
EQ = [max(0.0, min(1.0, 0.95 - 0.035 * i + 0.25 * math.sin(i * 0.9))) for i in range(24)]


def frames(width: int, height: int):
    base = dict(width=width, height=height, thickness=60, intensity=0.85, phase=0.13, clock=12.5,
                pulse=0.0, level=0.25, travel=0.31, accent=0.0, streaks=1.0, drop=0.0, eqAmount=0.0,
                eq=[0.0] * 24, quality=2, proportional=0, corner=0, lut=ring(ALBUM))
    cases = [
        ("neon-rest", dict(mode="musicSync")),
        ("neon-beat", dict(mode="musicSync", pulse=0.9, level=0.7, accent=0.6, eqAmount=1.0, eq=EQ)),
        ("neon-drop", dict(mode="musicSync", pulse=0.5, level=0.9, drop=0.8, eqAmount=1.0, eq=EQ)),
        ("neon-q0", dict(mode="musicSync", quality=0, pulse=0.4)),
        ("neon-q1", dict(mode="musicSync", quality=1, pulse=0.4)),
        ("neon-proportional", dict(mode="musicSync", proportional=1, pulse=0.3)),
        ("neon-thin", dict(mode="musicSync", thickness=20, pulse=0.6)),
        ("neon-wide", dict(mode="musicSync", thickness=200, pulse=0.6, eqAmount=1.0, eq=EQ)),
        ("flow", dict(mode="musicSync", streaks=0.7, level=0.35, travel=0.62, phase=0.4)),
        ("calm", dict(mode="musicSync", streaks=0.35, level=0.55, intensity=0.7)),
        ("still", dict(mode="musicSync", streaks=0.0, level=0.0, clock=0.0)),
        ("lumn-rest", dict(mode="lumn", lut=ring(LUMN, hold=0.8))),
        ("lumn-beat", dict(mode="lumn", pulse=1.0, level=0.7, drop=0.3, travel=0.77, lut=ring(LUMN, hold=0.8))),
        ("lumn-wide", dict(mode="lumn", thickness=180, pulse=0.5, lut=ring(LUMN, hold=0.8))),
        ("constellation-rest", dict(mode="constellation", streaks=1.0)),
        ("constellation-beat", dict(mode="constellation", pulse=0.95, level=0.6, accent=0.8, clock=31.2, travel=0.55)),
        ("constellation-q0", dict(mode="constellation", quality=0, pulse=0.3)),
        ("constellation-wide", dict(mode="constellation", thickness=160, pulse=0.4, clock=7.0)),
    ]
    out = []
    for name, over in cases:
        f = dict(base)
        f.update(over)
        f["name"] = name
        out.append(f)
    out += phone_frames(base)
    return out


# Phone-shaped frames: portrait screens with rounded display corners and a camera cut-out (the
# shader's notch: a box hanging from the top edge down to the cut-out's bottom). Only renderers
# that draw corners and cut-outs take part ("ports"; compare.py skips the others): the Flutter
# port. Sizes in pixels; "scale" is the device pixel ratio (thickness is in points/dp).
ANDROID = dict(width=1080, height=2400, scale=2.625, corner=120, notch=[505, 0, 70, 100])   # punch-hole
IPHONE = dict(width=1170, height=2532, scale=3.0, corner=141, notch=[271, 0, 628, 99])      # notch


def phone_frames(base):
    cases = [
        ("phone-neon", ANDROID, dict(mode="musicSync", pulse=0.5, level=0.6, accent=0.4, eqAmount=1.0, eq=EQ)),
        ("phone-neon-q1", IPHONE, dict(mode="musicSync", quality=1, pulse=0.3, travel=0.05)),
        ("phone-lumn", IPHONE, dict(mode="lumn", pulse=0.6, level=0.5, travel=0.12, lut=ring(LUMN, hold=0.8))),
        ("phone-constellation", ANDROID, dict(mode="constellation", pulse=0.7, level=0.5, accent=0.5, clock=18.3,
                                              travel=0.02)),
    ]
    out = []
    for name, screen, over in cases:
        f = dict(base)
        f.update(screen)
        f.update(over)
        f["name"] = name
        f["ports"] = ["flutter"]
        out.append(f)
    return out


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    w, h = 1280, 720
    if "--size" in argv:
        w, h = (int(x) for x in argv[argv.index("--size") + 1].split("x"))
    with open(argv[1], "w") as fh:
        json.dump({"frames": frames(w, h)}, fh)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
