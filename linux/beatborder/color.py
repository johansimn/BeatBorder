"""OKLab / OKLCh colour science, ported from BeatBorder/Sources/ColorScience.swift and
windows/src/ColorScience.cs.

Linux desktops are sRGB, so every gamut here is sRGB, exactly like the Windows port. This module
uses only the standard library and mirrors the reference maths step for step.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Iterable, Optional, Tuple

RGB = Tuple[float, float, float]


def _clamp(x: float, lo: float, hi: float) -> float:
    return lo if x < lo else hi if x > hi else x


@dataclass(frozen=True)
class OKLab:
    """Perceptual OKLab colour. Field names match the C# port (L, A, B)."""

    L: float
    A: float
    B: float

    @staticmethod
    def from_srgb(c: RGB) -> "OKLab":
        return OKLab.from_linear_srgb((linear(c[0]), linear(c[1]), linear(c[2])))

    @staticmethod
    def from_linear_srgb(c: RGB) -> "OKLab":
        r, g, b = c
        l = _cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        m = _cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        s = _cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return OKLab(
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
        )

    @property
    def linear_rgb(self) -> RGB:
        l = self.L + 0.3963377774 * self.A + 0.2158037573 * self.B
        m = self.L - 0.1055613458 * self.A - 0.0638541728 * self.B
        s = self.L - 0.0894841775 * self.A - 1.2914855480 * self.B
        l3, m3, s3 = l * l * l, m * m * m, s * s * s
        return (
            4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
            -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
            -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3,
        )

    @property
    def in_gamut(self) -> bool:
        r, g, b = self.linear_rgb
        return (-0.0005 <= r <= 1.0005) and (-0.0005 <= g <= 1.0005) and (-0.0005 <= b <= 1.0005)

    @property
    def srgb(self) -> RGB:
        r, g, b = self.linear_rgb
        return (gamma(r), gamma(g), gamma(b))

    @property
    def chroma(self) -> float:
        return math.hypot(self.A, self.B)

    @property
    def hue(self) -> float:
        return math.atan2(self.B, self.A)

    @staticmethod
    def lch(l: float, c: float, h: float) -> "OKLab":
        return OKLab(l, c * math.cos(h), c * math.sin(h))

    def gamut_mapped(self) -> "OKLab":
        if self.in_gamut:
            return self
        lo, hi, h = 0.0, self.chroma, self.hue
        for _ in range(18):
            mid = (lo + hi) / 2
            if OKLab.lch(self.L, mid, h).in_gamut:
                lo = mid
            else:
                hi = mid
        return OKLab.lch(self.L, lo, h)

    @staticmethod
    def max_chroma(l: float, h: float) -> float:
        lo, hi = 0.0, 0.4
        for _ in range(16):
            mid = (lo + hi) / 2
            if OKLab.lch(l, mid, h).in_gamut:
                lo = mid
            else:
                hi = mid
        return lo

    def distance(self, o: "OKLab") -> float:
        return math.sqrt((self.L - o.L) ** 2 + (self.A - o.A) ** 2 + (self.B - o.B) ** 2)

    def mix(self, o: "OKLab", t: float) -> "OKLab":
        """Perceptual blend; hue travels the short way round so chroma does not sag."""
        c0, c1 = self.chroma, o.chroma
        if c0 < 0.02 or c1 < 0.02:
            return OKLab(self.L + (o.L - self.L) * t,
                         self.A + (o.A - self.A) * t,
                         self.B + (o.B - self.B) * t)
        dh = o.hue - self.hue
        if dh > math.pi:
            dh -= 2 * math.pi
        elif dh < -math.pi:
            dh += 2 * math.pi
        return OKLab.lch(self.L + (o.L - self.L) * t, c0 + (c1 - c0) * t, self.hue + dh * t)

    def lerp(self, o: "OKLab", t: float) -> "OKLab":
        """Component-wise blend, for interpolating neighbouring palette stops."""
        return OKLab(self.L + (o.L - self.L) * t, self.A + (o.A - self.A) * t, self.B + (o.B - self.B) * t)


def _cbrt(x: float) -> float:
    if x >= 0:
        return x ** (1.0 / 3.0)
    return -((-x) ** (1.0 / 3.0))


def linear(x: float) -> float:
    return x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4


def gamma(x: float) -> float:
    c = _clamp(x, 0.0, 1.0)
    return 12.92 * c if c <= 0.0031308 else 1.055 * (c ** (1.0 / 2.4)) - 0.055


def hue_gap(a: float, b: float) -> float:
    """Smallest angle between two hues (radians, 0...pi)."""
    d = abs(a - b) % (2 * math.pi)
    if d > math.pi:
        d = 2 * math.pi - d
    return d


def smoothstep(e0: float, e1: float, x: float) -> float:
    if e1 == e0:
        return 0.0 if x < e0 else 1.0
    t = _clamp((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def hex_rgb(value: int) -> RGB:
    return (((value >> 16) & 0xFF) / 255.0, ((value >> 8) & 0xFF) / 255.0, (value & 0xFF) / 255.0)


def parse_hex(text: Optional[str]) -> Optional[RGB]:
    if not text:
        return None
    s = text.strip().lstrip("#")
    if len(s) != 6:
        return None
    try:
        return hex_rgb(int(s, 16))
    except ValueError:
        return None


def to_hex(c: RGB) -> str:
    r = int(round(_clamp(c[0], 0.0, 1.0) * 255))
    g = int(round(_clamp(c[1], 0.0, 1.0) * 255))
    b = int(round(_clamp(c[2], 0.0, 1.0) * 255))
    return "#%02X%02X%02X" % (r, g, b)


# Linear Display P3 -> linear sRGB (D65), as CoreGraphics converts.
_P3_TO_SRGB = (
    (1.2249401763, -0.2249401763, 0.0),
    (-0.0420569547, 1.0420569547, 0.0),
    (-0.0196375546, -0.0786360456, 1.0982736002),
)


def p3_to_srgb(p3: RGB) -> RGB:
    """Display P3 (gamma-encoded) to sRGB (gamma-encoded); out-of-gamut colours keep their
    hue and lightness and lose only the chroma sRGB can't show."""
    lin = [linear(_clamp(v, 0.0, 1.0)) for v in p3]
    out = tuple(sum(_P3_TO_SRGB[r][k] * lin[k] for k in range(3)) for r in range(3))
    if all(-1e-6 <= v <= 1.0 + 1e-6 for v in out):
        return tuple(gamma(_clamp(v, 0.0, 1.0)) for v in out)  # type: ignore[return-value]
    return OKLab.from_linear_srgb(out).gamut_mapped().srgb  # type: ignore[arg-type]


def parse_color(text: Optional[str]) -> Optional[RGB]:
    """Parse ``#RRGGBB`` and the Mac app's ``p3:r,g,b`` encoding of wide-gamut custom colours
    (NSColor(encodedString:)); P3 colours are converted to the sRGB the Linux overlay shows."""
    if not text:
        return None
    text = text.strip()
    if text.startswith("p3:"):
        parts = text[3:].split(",")
        if len(parts) != 3:
            return None
        try:
            vals = [float(p) for p in parts]
        except ValueError:
            return None
        if not all(math.isfinite(v) for v in vals):
            return None
        return p3_to_srgb((vals[0], vals[1], vals[2]))
    return parse_hex(text)


def encode_color(c: RGB) -> str:
    return to_hex(c)


def rgb_bytes(c: RGB) -> Tuple[int, int, int]:
    return tuple(int(round(_clamp(v, 0.0, 1.0) * 255)) for v in c)  # type: ignore[return-value]


def mix_rgb(a: RGB, b: RGB, t: float) -> RGB:
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)
