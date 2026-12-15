"""Small pure-Python image helpers (PNG write/read, cover resampling).

The Linux port has no mandatory Pillow dependency. PNG is handled with the standard library so
preview rendering and tests work everywhere; the app's artwork loader can optionally use Pillow
or PyQt6 for JPEG/WebP when available.
"""

from __future__ import annotations

import binascii
import os
import struct
import zlib
from pathlib import Path
from typing import Optional, Tuple


def _chunk(tag: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", binascii.crc32(tag + data) & 0xFFFFFFFF)


def write_png(path: str, width: int, height: int, rgb: bytes) -> None:
    """Write an 8-bit RGB PNG from tightly packed RGB bytes."""
    stride = width * 3
    if len(rgb) < stride * height:
        raise ValueError("rgb buffer too small")
    raw = bytearray()
    for y in range(height):
        raw.append(0)
        raw.extend(rgb[y * stride:(y + 1) * stride])
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    data = (b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr)
            + _chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + _chunk(b"IEND", b""))
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def _paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def read_png(data: bytes) -> Tuple[int, int, bytes]:
    """Decode an 8-bit non-interlaced RGB/RGBA PNG to (width, height, RGB bytes)."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos = 8
    width = height = color_type = bit_depth = interlace = 0
    idat = bytearray()
    while pos + 8 <= len(data):
        length = struct.unpack(">I", data[pos:pos + 4])[0]
        tag = data[pos + 4:pos + 8]
        chunk = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if tag == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = struct.unpack(">IIBBBBB", chunk)
        elif tag == b"IDAT":
            idat.extend(chunk)
        elif tag == b"IEND":
            break
    if bit_depth != 8 or interlace != 0 or color_type not in (2, 6):
        raise ValueError("unsupported PNG format")
    channels = 3 if color_type == 2 else 4
    raw = zlib.decompress(bytes(idat))
    stride = width * channels
    out = bytearray()
    prev = bytearray(stride)
    off = 0
    for _ in range(height):
        filt = raw[off]
        off += 1
        row = bytearray(raw[off:off + stride])
        off += stride
        if filt == 1:
            for i in range(channels, stride):
                row[i] = (row[i] + row[i - channels]) & 0xFF
        elif filt == 2:
            for i in range(stride):
                row[i] = (row[i] + prev[i]) & 0xFF
        elif filt == 3:
            for i in range(stride):
                a = row[i - channels] if i >= channels else 0
                row[i] = (row[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif filt == 4:
            for i in range(stride):
                a = row[i - channels] if i >= channels else 0
                b = prev[i]
                c = prev[i - channels] if i >= channels else 0
                row[i] = (row[i] + _paeth(a, b, c)) & 0xFF
        elif filt != 0:
            raise ValueError("unsupported PNG filter")
        if channels == 3:
            out.extend(row)
        else:
            for i in range(0, stride, 4):
                out.extend(row[i:i + 3])
        prev = row
    return width, height, bytes(out)


def _resize_nearest(rgb: bytes, w: int, h: int, nw: int, nh: int) -> bytes:
    out = bytearray(nw * nh * 3)
    for y in range(nh):
        sy = min(h - 1, int((y + 0.5) * h / nh))
        row = sy * w * 3
        for x in range(nw):
            sx = min(w - 1, int((x + 0.5) * w / nw))
            si = row + sx * 3
            di = (y * nw + x) * 3
            out[di:di + 3] = rgb[si:si + 3]
    return bytes(out)


def load_rgb(source) -> Tuple[int, int, bytes]:
    """Load a path or bytes into RGB. Tries Pillow, PyQt6, then the built-in PNG decoder."""
    data: bytes
    if isinstance(source, (bytes, bytearray)):
        data = bytes(source)
    else:
        with open(source, "rb") as f:
            data = f.read()
    try:
        from PIL import Image  # type: ignore
        import io
        img = Image.open(io.BytesIO(data)).convert("RGB")
        return img.width, img.height, img.tobytes()
    except Exception:
        pass
    try:
        from PyQt6.QtGui import QImage  # type: ignore
        from PyQt6.QtCore import QBuffer, QIODevice  # type: ignore
        q = QImage()
        if q.loadFromData(data):
            q = q.convertToFormat(QImage.Format.Format_RGB888)
            w, h = q.width(), q.height()
            bpl = q.bytesPerLine()
            ptr = q.constBits()
            ptr.setsize(h * bpl)
            raw = bytes(ptr)
            if bpl == w * 3:
                return w, h, raw
            out = bytearray()
            for y in range(h):
                out.extend(raw[y * bpl:y * bpl + w * 3])
            return w, h, bytes(out)
    except Exception:
        pass
    w, h, rgb = read_png(data)
    return w, h, rgb


def load_for_palette(source, max_side: int = 640) -> Tuple[int, int, bytes]:
    """Load and resize like Palette.analyse: native up to 640 px, 512 px max side above."""
    w, h, rgb = load_rgb(source)
    longest = max(w, h)
    if longest <= max_side:
        return w, h, rgb
    scale = 512.0 / longest
    nw, nh = max(1, int(round(w * scale))), max(1, int(round(h * scale)))
    return nw, nh, _resize_nearest(rgb, w, h, nw, nh)
