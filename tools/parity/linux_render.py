#!/usr/bin/env python3
"""Renders the parity frame specs with the Linux port's rim raster (linux/beatborder/rim_raster.py).

Writes premultiplied 8-bit RGBA PNGs with the same layout as macrender. Needs Pillow (and numpy
for speed). Usage: linux_render.py <frames.json> <outdir>
"""

from __future__ import annotations

import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "linux"))

from PIL import Image  # noqa: E402

from beatborder.color import OKLab  # noqa: E402
from beatborder.light_frame import LightFrame  # noqa: E402
from beatborder.rim_raster import RimRaster  # noqa: E402


def render(spec) -> Image.Image:
    w, h = spec["width"], spec["height"]
    mode = spec["mode"]
    raster = RimRaster(w, h, spec.get("scale", 1.0), spec["thickness"], mode)
    f = LightFrame()
    f.lut = [OKLab.from_srgb(tuple(c)) for c in spec["lut"]]
    f.lut_version = 1
    f.intensity = spec["intensity"]
    f.thickness = spec["thickness"]
    f.phase = spec["phase"]
    f.clock_value = spec["clock"]
    f.pulse = spec["pulse"]
    f.level = spec["level"]
    f.travel = spec["travel"]
    f.accent = spec["accent"]
    f.streaks = spec["streaks"]
    f.drop = spec["drop"]
    f.eq_amount = spec["eqAmount"]
    f.eq = list(spec["eq"])
    f.quality = spec["quality"]
    f.lumn = mode == "lumn"
    f.constellation = mode == "constellation"
    if hasattr(f, "proportional_album_color"):
        f.proportional_album_color = bool(spec.get("proportional", 0))
    raster.prepare(f)
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    for (x, y, sw, sh, data) in raster.render_all():
        img.paste(Image.frombytes("RGBA", (sw, sh), bytes(data)), (x, y))
    return img


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    with open(argv[1]) as fh:
        specs = json.load(fh)["frames"]
    os.makedirs(argv[2], exist_ok=True)
    for spec in specs:
        render(spec).save(os.path.join(argv[2], spec["name"] + ".png"))
    print("linux_render: wrote", argv[2])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
