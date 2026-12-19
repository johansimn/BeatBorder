#!/usr/bin/env python3
"""Diffs each port's parity renders against the Mac's Metal shader renders.

Every render is a premultiplied RGBA PNG of the same frame spec. Each is composited over black
and over a mid-grey wallpaper tone, and compared with the Mac render pixel by pixel. Prints a table
(mean and 99th-percentile error in 8-bit steps over the lit pixels, and the share of lit pixels off
by more than 8 steps) and writes side-by-side sheets: Mac | port | 4x amplified difference, for
the top-left corner and the middle of the bottom edge.

Usage: compare.py <dir> <port> [<port> ...] [--sheets OUT] [--max-mean X] [--max-p99 Y]
       <dir> holds mac/ plus one folder per port (windows/, linux/, flutter/ ...).
Exits 1 when a frame exceeds --max-mean or --max-p99 (if given).
"""

from __future__ import annotations

import os
import sys

import numpy as np
from PIL import Image


def load(path):
    return np.asarray(Image.open(path).convert("RGBA"), dtype=np.float32) / 255.0


def over(img, bg):
    return img[..., :3] + bg * (1.0 - img[..., 3:4])


def stats(mac, port):
    errs = []
    for bg in (np.zeros(3, np.float32), np.full(3, 0.45, np.float32)):
        errs.append(np.abs(over(mac, bg) - over(port, bg)).max(axis=2) * 255.0)
    err = np.maximum(errs[0], errs[1])
    lit = (mac[..., 3] > 2 / 255) | (port[..., 3] > 2 / 255)
    if not lit.any():
        return 0.0, 0.0, 0.0, 0.0
    e = err[lit]
    return float(e.mean()), float(np.percentile(e, 99)), float((e > 8).mean() * 100), float(e.max())


def crop_regions(img, h, w, depth):
    c = min(depth, h // 2, w // 2)
    corner = img[:c * 2, :c * 2]
    mid = img[h - c:, w // 2 - c:w // 2 + c]
    return corner, mid


def sheet(mac, port, out):
    h, w = mac.shape[:2]
    alpha = np.maximum(mac[..., 3], port[..., 3])
    lit = np.where(alpha[: h // 2, w // 2] > 2 / 255)[0]
    depth = int(max(lit.max() + 1 if lit.size else 40, 40))
    bg = np.full(3, 0.10, np.float32)
    a, b = over(mac, bg), over(port, bg)
    diff = np.clip(np.abs(a - b) * 4.0, 0, 1)
    tiles = []
    for img in (a, b, diff):
        corner, mid = crop_regions(img, h, w, depth)
        tiles.append(np.concatenate([corner, np.full((corner.shape[0], 8, 3), 1.0, np.float32),
                                     np.pad(mid, ((0, corner.shape[0] - mid.shape[0]), (0, 0), (0, 0)))
                                     if mid.shape[0] <= corner.shape[0] else mid[:corner.shape[0]]], axis=1))
    width = max(t.shape[1] for t in tiles)
    tiles = [np.pad(t, ((0, 6), (0, width - t.shape[1]), (0, 0)), constant_values=1.0) for t in tiles]
    Image.fromarray((np.concatenate(tiles, axis=0) * 255).astype(np.uint8)).save(out)


def main(argv):
    args = [a for a in argv[1:]]
    sheets = None
    max_mean = max_p99 = None
    for flag in ("--sheets", "--max-mean", "--max-p99"):
        if flag in args:
            i = args.index(flag)
            val = args[i + 1]
            del args[i:i + 2]
            if flag == "--sheets":
                sheets = val
            elif flag == "--max-mean":
                max_mean = float(val)
            else:
                max_p99 = float(val)
    if len(args) < 2:
        print(__doc__)
        return 2
    root, ports = args[0], args[1:]
    names = sorted(n[:-4] for n in os.listdir(os.path.join(root, "mac")) if n.endswith(".png"))
    # Frames limited to some ports (e.g. phone screens with corners and a cut-out) are skipped for
    # the others.
    only = {}
    specs = os.path.join(root, "frames.json")
    if os.path.exists(specs):
        import json
        with open(specs) as fh:
            only = {f["name"]: f["ports"] for f in json.load(fh)["frames"] if "ports" in f}
    failed = False
    print(f"{'frame':22s} " + " ".join(f"{p + ' mean/p99/%>8/max':>30s}" for p in ports))
    for name in names:
        mac = load(os.path.join(root, "mac", name + ".png"))
        cells = []
        for p in ports:
            if name in only and p not in only[name]:
                cells.append(f"{'n/a':>30s}")
                continue
            path = os.path.join(root, p, name + ".png")
            if not os.path.exists(path):
                cells.append(f"{'missing':>30s}")
                failed = True
                continue
            img = load(path)
            if img.shape != mac.shape:
                cells.append(f"{'size ' + str(img.shape[:2]):>30s}")
                failed = True
                continue
            mean, p99, share, mx = stats(mac, img)
            bad = (max_mean is not None and mean > max_mean) or (max_p99 is not None and p99 > max_p99)
            failed |= bad
            cells.append(f"{mean:7.2f} {p99:7.1f} {share:6.2f}% {mx:5.0f}{' !' if bad else '  '}")
            if sheets:
                os.makedirs(os.path.join(sheets, p), exist_ok=True)
                sheet(mac, img, os.path.join(sheets, p, name + ".png"))
        print(f"{name:22s} " + " ".join(cells))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
