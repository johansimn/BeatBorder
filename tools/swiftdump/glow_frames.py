#!/usr/bin/env python3
"""Writes the small glow frame specs the Flutter shader test compares with the Mac's Metal renders
(mobile/test/fixtures/glow): a subset of tools/parity/frames.py at 192x108, plus its phone frames
scaled down to a sixth (corners, cut-out and pixel ratio included).

Usage: glow_frames.py <out.json>
"""

import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "parity"))

import frames  # noqa: E402

KEEP = ["neon-beat", "neon-q0", "lumn-beat", "constellation-beat", "phone-neon", "phone-lumn", "phone-constellation"]


def main(argv):
    out = []
    for f in frames.frames(192, 108):
        if f["name"] not in KEEP:
            continue
        if f["name"].startswith("phone-"):
            q = 1 / 6
            f["width"] = int(f["width"] * q)
            f["height"] = int(f["height"] * q)
            f["scale"] = f["scale"] * q
            f["corner"] = f["corner"] * q
            f["notch"] = [v * q for v in f["notch"]]
        f.pop("ports", None)
        f["lut"] = [[round(c, 5) for c in stop] for stop in f["lut"]]
        out.append(f)
    with open(argv[1], "w") as fh:
        json.dump({"frames": out}, fh, separators=(",", ":"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
