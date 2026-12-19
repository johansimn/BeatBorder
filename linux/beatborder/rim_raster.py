"""CPU rim rasteriser: the Mac app's Metal shader (Shader.swift) restated for the CPU, kept in step
with windows/src/RimRaster.cs.

The display is covered by four edge strips sized to the deepest the light can reach. Everything
that depends only on the position around the rim (palette colour, travelling lights, equalizer,
flow, beat wave, drive) is computed once per perimeter pixel, everything that depends only on the
distance from the edge (tube, glow, haze, bloom) once per pixel row, and each pixel combines the
two through lookup tables. ``prepare(frame)`` builds the tables; ``render(strip)`` fills one strip
with premultiplied RGBA bytes (row-major, top-to-bottom). No GUI toolkit is needed, so the core is
tested here and the Qt overlay only copies bytes into a QImage.

numpy makes it fast enough for live use. The pure-Python path draws the same pixels (to within one
8-bit step of float rounding) on machines without numpy; ``use_numpy = False`` forces it.
"""

from __future__ import annotations

import math
from typing import List, Optional, Sequence, Tuple

try:  # Optional acceleration for real-time live rendering; the pure path below is equivalent.
    import numpy as _np
except Exception:  # pragma: no cover - exercised when numpy is absent
    _np = None

from .color import OKLab, _clamp
from .light_frame import LightFrame
from .settings import AnimationMode

CURVE_SIZE = 4096
CURVE_SCALE = 256.0
# The shader widens the near glow with the equalizer band (th * 0.16 * (1 + 0.25 * eq * eqAmount)),
# which depends on both the rim position and the depth: NEAR_LEVELS tables of that falloff, one per
# quantised band level, and a per-perimeter offset picking the table (as RimRaster.cs does).
NEAR_LEVELS = 33

_TAU = math.pi * 2.0
_RGB = Tuple[float, float, float]


def _build_curves():
    alpha = [0] * CURVE_SIZE
    alpha_f = [0.0] * CURVE_SIZE
    gain = [0.0] * CURVE_SIZE
    l_alpha = [0] * CURVE_SIZE
    l_alpha_f = [0.0] * CURVE_SIZE
    l_gain = [0.0] * CURVE_SIZE
    for i in range(CURVE_SIZE):
        g = i / CURVE_SCALE
        alpha_f[i] = 0.96 * (1 - math.exp(-g * 1.75)) * 255
        alpha[i] = int(_clamp(round(alpha_f[i]), 0, 255))
        gain[i] = 0.95 * (1 - math.exp(-g * 1.62))
        # Lumn's own curves (Shader.swift): 0.98 alpha, 1.0 gain, clamped to alpha so the
        # premultiplied colour never exceeds it.
        la = 0.98 * (1 - math.exp(-g * 1.85))
        l_alpha_f[i] = la * 255
        l_alpha[i] = int(_clamp(round(la * 255), 0, 255))
        l_gain[i] = min(1 - math.exp(-g * 1.8), la)
    return alpha, alpha_f, gain, l_alpha, l_alpha_f, l_gain


(_ALPHA_CURVE, _ALPHA_CURVE_F, _GAIN_CURVE,
 _LUMN_ALPHA_CURVE, _LUMN_ALPHA_CURVE_F, _LUMN_GAIN_CURVE) = _build_curves()
if _np is not None:
    _ALPHA_CURVE_NP = _np.asarray(_ALPHA_CURVE, dtype=_np.int32)
    _ALPHA_CURVE_F_NP = _np.asarray(_ALPHA_CURVE_F, dtype=_np.float32)
    _GAIN_CURVE_NP = _np.asarray(_GAIN_CURVE, dtype=_np.float32)
    _LUMN_ALPHA_CURVE_NP = _np.asarray(_LUMN_ALPHA_CURVE, dtype=_np.int32)
    _LUMN_ALPHA_CURVE_F_NP = _np.asarray(_LUMN_ALPHA_CURVE_F, dtype=_np.float32)
    _LUMN_GAIN_CURVE_NP = _np.asarray(_LUMN_GAIN_CURVE, dtype=_np.float32)


# ------------------------------------------------------------------------- shared shader helpers


def _csmooth(e0: float, e1: float, x: float) -> float:
    t = _clamp((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _cfrac(x: float) -> float:
    return x - math.floor(x)


def _chash2(x: int, y: int) -> Tuple[float, float]:
    """PCG 2D hash ported from Shader.swift's hash2 (32-bit unsigned wraparound), with the
    Constellation's +1024 cell offset."""
    mask = 0xFFFFFFFF
    vx = (x + 1024) & mask
    vy = (y + 1024) & mask
    vx = (vx * 1664525 + 1013904223) & mask
    vy = (vy * 1664525 + 1013904223) & mask
    vx = (vx + vy * 1664525) & mask
    vy = (vy + vx * 1664525) & mask
    vx ^= vx >> 16
    vy ^= vy >> 16
    vx = (vx + vy * 1664525) & mask
    vy = (vy + vx * 1664525) & mask
    vx ^= vx >> 16
    vy ^= vy >> 16
    return vx / 4294967295.0, vy / 4294967295.0


def _dither_noise(x: int, y: int, frame: int) -> float:
    """The shader's 8-bit dither: hash2(pixel + frame offsets) as a triangular value in -1...1
    steps (Shader.swift: (r.x + r.y - 1) / 255)."""
    mask = 0xFFFFFFFF
    vx = (x + frame * 7919) & mask
    vy = (y + frame * 104729) & mask
    vx = (vx * 1664525 + 1013904223) & mask
    vy = (vy * 1664525 + 1013904223) & mask
    vx = (vx + vy * 1664525) & mask
    vy = (vy + vx * 1664525) & mask
    vx ^= vx >> 16
    vy ^= vy >> 16
    vx = (vx + vy * 1664525) & mask
    vy = (vy + vx * 1664525) & mask
    vx ^= vx >> 16
    vy ^= vy >> 16
    return vx / 4294967295.0 + vy / 4294967295.0 - 1.0


def _np_dither_noise(xs, ys, frame: int):
    u = _np.uint32
    a, c = u(1664525), u(1013904223)
    vx = xs + u((frame * 7919) & 0xFFFFFFFF)
    vy = ys + u((frame * 104729) & 0xFFFFFFFF)
    vx = vx * a + c
    vy = vy * a + c
    vx += vy * a
    vy += vx * a
    vx ^= vx >> u(16)
    vy ^= vy >> u(16)
    vx += vy * a
    vy += vx * a
    vx ^= vx >> u(16)
    vy ^= vy >> u(16)
    inv = 1.0 / 4294967295.0
    return (vx.astype(_np.float32) * _np.float32(inv) + vy.astype(_np.float32) * _np.float32(inv)
            - _np.float32(1.0))


def _streak(pos: float, head: float, length: float) -> float:
    """A comet at `head` moving forwards: bright head, long tail (Shader.swift's streak)."""
    d = pos - head + 0.5
    d = d - math.floor(d) - 0.5
    return math.exp(-abs(d) / (length * 0.22 if d > 0.0 else length)) * (1.0 - _csmooth(0.38, 0.50, abs(d)))


def _np_smoothstep(e0: float, e1: float, x):
    t = _np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _np_streak(pos, head: float, length: float):
    d = pos - head + 0.5
    d = d - _np.floor(d) - 0.5
    ad = _np.abs(d)
    return _np.exp(-ad / _np.where(d > 0.0, length * 0.22, length)) * (1.0 - _np_smoothstep(0.38, 0.50, ad))


def _linear(c: float) -> float:
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def _gamma(c: float) -> float:
    c = _clamp(c, 0.0, 1.0)
    return 12.92 * c if c <= 0.0031308 else 1.055 * (c ** (1.0 / 2.4)) - 0.055


def _cbrt0(x: float) -> float:
    return x ** (1.0 / 3.0) if x > 0.0 else 0.0


def _p3_oklab(c: _RGB) -> _RGB:
    """Shader.swift's oklab(): the comet blend's OKLab, with the Display P3 matrix."""
    r, g, b = _linear(c[0]), _linear(c[1]), _linear(c[2])
    l = _cbrt0(0.4813873939 * r + 0.4621125371 * g + 0.0565000705 * b)
    m = _cbrt0(0.2288225632 * r + 0.6532215125 * g + 0.1179559252 * b)
    s = _cbrt0(0.0839493105 * r + 0.2241824719 * g + 0.6918682323 * b)
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)


def _from_p3_oklab(lab: _RGB) -> _RGB:
    """Shader.swift's fromOklab(), the inverse of _p3_oklab, gamma encoded and clamped."""
    L, A, B = lab
    l = L + 0.3963377774 * A + 0.2158037573 * B
    m = L - 0.1055613458 * A - 0.0638541728 * B
    s = L - 0.0894841775 * A - 1.2914855480 * B
    l, m, s = l * l * l, m * m * m, s * s * s
    return (_gamma(3.1275980365 * l - 2.2569789321 * m + 0.1293808914 * s),
            _gamma(-1.0908951434 * l + 2.4132402457 * m - 0.3223450984 * s),
            _gamma(-0.0260167007 * l - 0.5080943481 * m + 1.5341110270 * s))


def _np_p3_oklab(c):
    lin = _np.where(c <= 0.04045, c / 12.92, _np.power((_np.maximum(c, 0.0) + 0.055) / 1.055, 2.4))
    r, g, b = lin[..., 0], lin[..., 1], lin[..., 2]
    l = _np.cbrt(_np.maximum(0.4813873939 * r + 0.4621125371 * g + 0.0565000705 * b, 0.0))
    m = _np.cbrt(_np.maximum(0.2288225632 * r + 0.6532215125 * g + 0.1179559252 * b, 0.0))
    s = _np.cbrt(_np.maximum(0.0839493105 * r + 0.2241824719 * g + 0.6918682323 * b, 0.0))
    return _np.stack([0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                      1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                      0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s], axis=-1)


def _np_from_p3_oklab(lab):
    L, A, B = lab[..., 0], lab[..., 1], lab[..., 2]
    l = L + 0.3963377774 * A + 0.2158037573 * B
    m = L - 0.1055613458 * A - 0.0638541728 * B
    s = L - 0.0894841775 * A - 1.2914855480 * B
    l, m, s = l * l * l, m * m * m, s * s * s
    rgb = _np.stack([3.1275980365 * l - 2.2569789321 * m + 0.1293808914 * s,
                     -1.0908951434 * l + 2.4132402457 * m - 0.3223450984 * s,
                     -0.0260167007 * l - 0.5080943481 * m + 1.5341110270 * s], axis=-1)
    c = _np.clip(rgb, 0.0, 1.0)
    return _np.where(c <= 0.0031308, 12.92 * c, 1.055 * _np.power(c, 1.0 / 2.4) - 0.055)


def _rgb_at(ring: Sequence[_RGB], t: float) -> _RGB:
    """The shader's paletteAt: a linearly filtered, wrapping 256-texel ring of gamma sRGB."""
    n = len(ring)
    x = (t - math.floor(t)) * n
    i0 = int(x)
    if i0 >= n:
        i0 = 0
    i1 = (i0 + 1) % n
    f = x - i0
    a, b = ring[i0], ring[i1]
    return (a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f)


def _np_rgb_at(ring, t):
    n = ring.shape[0]
    x = (t - _np.floor(t)) * n
    i0 = _np.floor(x).astype(_np.int64)
    f = (x - i0)[..., None]
    i0 = _np.where(i0 >= n, 0, i0)
    i1 = (i0 + 1) % n
    return ring[i0] + (ring[i1] - ring[i0]) * f


def _lerp3(a: _RGB, b: _RGB, t: float) -> _RGB:
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)


_WHITE = (1.0, 1.0, 1.0)


class RimRaster:
    def __init__(self, width: int, height: int, scale: float, thickness_points: float,
                 mode: str = AnimationMode.MUSIC_SYNC) -> None:
        self.W = max(int(width), 4)
        self.H = max(int(height), 4)
        self.laid_out_thickness = thickness_points
        self.mode = mode
        self.lumn = mode == AnimationMode.LUMN
        self.constellation = mode == AnimationMode.CONSTELLATION
        self.use_numpy = _np is not None
        # Lumn's ambient wash is 1.5x thicker than the neon rim, swells up to 1.43x on beats and
        # fades by 1.42x its swelled reach. Constellation is 1.25x thicker (matching Overlay) and
        # its reach/cut is 1.55x thickness. Strips cover the full worst case.
        self.thickness0 = thickness_points * scale * (1.5 if self.lumn else (1.25 if self.constellation else 1.0))
        depth_factor = (1.42 * 1.43) if self.lumn else ((1.55 * 1.55) if self.constellation else (1.55 * 1.35))
        self.depth = int(max(1, min(math.ceil(self.thickness0 * depth_factor) + 2, min(self.W, self.H) // 2)))
        self.perimeter = 2 * (self.W + self.H)
        self.strips: List[Tuple[int, int, int, int]] = [
            (0, 0, self.W, self.depth),
            (0, self.H - self.depth, self.W, self.depth),
            (0, self.depth, self.depth, max(self.H - 2 * self.depth, 1)),
            (self.W - self.depth, self.depth, self.depth, max(self.H - 2 * self.depth, 1)),
        ]
        # The shader blends the rim position over (swelled reach x 0.6), so it moves with the beat.
        # The layout holds it at rest plus the change at the largest swell, and each frame
        # interpolates along that range, so corners follow the beat without a new layout.
        self._blend_rest = max(self.thickness0 * 0.6, 1.0)
        self._blend_max = max(self.thickness0 * (1.43 if self.lumn else 1.53) * 0.6, 1.0)
        self._blend_t = 0.0
        self._dither = False
        self._frame_index = -1          # the first frame draws with index 0, like the parity harness
        self._layout()

        per = self.perimeter
        self._col_r = [0.0] * per
        self._col_g = [0.0] * per
        self._col_b = [0.0] * per
        self._k_tube = [0.0] * per
        self._k_near = [0.0] * per
        self._drive = [0.0] * per
        self._near_off = [0] * per
        self._tube = [0.0] * (self.depth + 1)
        self._near = [0.0] * (self.depth + 1)
        self._haze_bloom = [0.0] * (self.depth + 1)
        self._near_levels = 1
        self._max_row = 0
        self._np_tables = None
        self._prepared_numpy = False
        # The palette ring as gamma sRGB, sampled with linear filtering like the shader's texture.
        self._ring_src: Optional[list] = None
        self._ring_version = -1
        self._ring: List[_RGB] = []
        self._ring_np = None
        # Constellation: sprites rebuilt each prepare and drawn additively over the rim band.
        self._stars: List[Tuple[float, ...]] = []
        self._links: List[Tuple[float, ...]] = []
        self._c_ready = False
        self._c_tables = None

    # ------------------------------------------------------------------------------- layout

    def _rim_index(self, px: float, py: float, blend: float) -> int:
        """Position around the rim as a perimeter index, clockwise from the top-left corner: the
        shader's circular mean of the four sides' coordinates, weighted by closeness."""
        w, h, per = self.W, self.H, self.perimeter
        dist = (py, w - px, h - py, px)
        sv = (px, w + py, w + h + (w - px), 2 * w + h + (h - py))
        nearest = min(dist)
        cut = nearest + 30.0 * blend
        only = -1
        for i in range(4):
            if dist[i] <= cut:
                only = i if only == -1 else -2
        if only >= 0:
            # Every other side weighs less than e^-30: the mean is that side's own coordinate.
            s = sv[only]
        else:
            sin_sum = cos_sum = 0.0
            for i in range(4):
                if dist[i] > cut:
                    continue
                weight = math.exp(-(dist[i] - nearest) / blend)
                ang = sv[i] / per * _TAU
                sin_sum += weight * math.sin(ang)
                cos_sum += weight * math.cos(ang)
            a = math.atan2(sin_sum, cos_sum) / _TAU
            a -= math.floor(a)
            s = a * per
        return int(s) % per

    def _np_rim_index(self, x0: int, y0: int, w: int, h: int, blend: float):
        W, H, P = float(self.W), float(self.H), float(self.perimeter)
        px = (_np.arange(w, dtype=_np.float64) + (x0 + 0.5))[None, :]
        py = (_np.arange(h, dtype=_np.float64) + (y0 + 0.5))[:, None]
        dist = (py, W - px, H - py, px)
        ang = (px / P * _TAU, (W + py) / P * _TAU, (W + H + (W - px)) / P * _TAU,
               (2 * W + H + (H - py)) / P * _TAU)
        nearest = _np.minimum(_np.minimum(dist[0], dist[1]), _np.minimum(dist[2], dist[3]))
        s = _np.zeros((h, w))
        c = _np.zeros((h, w))
        for d, a in zip(dist, ang):
            weight = _np.exp(-(d - nearest) / blend)
            s += weight * _np.sin(a)
            c += weight * _np.cos(a)
        a = _np.arctan2(s, c) / _TAU
        a -= _np.floor(a)
        return (a * P).astype(_np.int64) % self.perimeter

    def _layout(self) -> None:
        per = self.perimeter
        self._lists = None
        self._sorted = []
        if _np is None:
            self._lists = []
            for (x0, y0, w, h) in self.strips:
                rows = [0] * (w * h)
                p0 = [0] * (w * h)
                delta = [0] * (w * h)
                for j in range(h):
                    py = y0 + j + 0.5
                    for i in range(w):
                        px = x0 + i + 0.5
                        k = j * w + i
                        d = min(py, self.H - py, px, self.W - px)
                        rows[k] = min(int(d), self.depth)
                        a = self._rim_index(px, py, self._blend_rest)
                        diff = self._rim_index(px, py, self._blend_max) - a
                        if diff > per // 2:
                            diff -= per
                        elif diff < -(per // 2):
                            diff += per
                        p0[k] = a
                        delta[k] = diff
                self._lists.append((rows, p0, delta))
            return
        for (x0, y0, w, h) in self.strips:
            px = (_np.arange(w, dtype=_np.float64) + (x0 + 0.5))[None, :]
            py = (_np.arange(h, dtype=_np.float64) + (y0 + 0.5))[:, None]
            d = _np.minimum(_np.minimum(py, self.H - py), _np.minimum(px, self.W - px))
            rows = _np.minimum(d.astype(_np.int64), self.depth).reshape(-1)
            p0 = self._np_rim_index(x0, y0, w, h, self._blend_rest).reshape(-1)
            diff = self._np_rim_index(x0, y0, w, h, self._blend_max).reshape(-1) - p0
            diff = _np.where(diff > per // 2, diff - per, _np.where(diff < -(per // 2), diff + per, diff))
            # Rows sorted once, so a frame only evaluates the pixels its light can reach.
            order = _np.argsort(rows, kind="stable").astype(_np.int32)
            delta_sorted = diff[order].astype(_np.int32)
            self._sorted.append({
                "order": order,
                "rows": rows[order].astype(_np.int32),
                "p0": p0[order].astype(_np.int32),
                "delta": delta_sorted,
                "moving": _np.flatnonzero(delta_sorted).astype(_np.int64),
                "xy": None,
            })

    def _strip_lists(self, strip: int):
        """(rows, p0, delta) for one strip in row-major order, for the pure-Python path."""
        if self._lists is None:
            self._lists = []
            for s, (x0, y0, w, h) in enumerate(self.strips):
                t = self._sorted[s]
                out = []
                for key in ("rows", "p0", "delta"):
                    arr = _np.empty(w * h, dtype=_np.int64)
                    arr[t["order"]] = t[key]
                    out.append(arr.tolist())
                self._lists.append(tuple(out))
        return self._lists[strip]

    def _pixel_index(self, p0: int, delta: int) -> int:
        if delta == 0 or self._blend_t <= 0.0:
            return p0
        p = p0 + int(round(delta * self._blend_t))
        per = self.perimeter
        if p < 0:
            p += per
        elif p >= per:
            p -= per
        return p

    def _np_active(self, strip: int, rows: int):
        """Sorted-order slice of the pixels in rows [0, rows): (order, rows, perimeter index)."""
        t = self._sorted[strip]
        count = int(_np.searchsorted(t["rows"], rows, side="left"))
        idx = t["order"][:count]
        ra = t["rows"][:count]
        pa = t["p0"][:count]
        moving = t["moving"]
        if self._blend_t > 0.0 and moving.size:
            k = moving[:int(_np.searchsorted(moving, count, side="left"))]
            if k.size:
                pa = pa.copy()
                v = pa[k] + _np.rint(t["delta"][k] * self._blend_t).astype(_np.int32)
                per = self.perimeter
                v = _np.where(v < 0, v + per, _np.where(v >= per, v - per, v))
                pa[k] = v
        return count, idx, ra, pa

    def _np_xy(self, strip: int, count: int):
        t = self._sorted[strip]
        if t["xy"] is None:
            x0, y0, w, _h = self.strips[strip]
            order = t["order"].astype(_np.int64)
            t["xy"] = ((order % w + x0).astype(_np.uint32), (order // w + y0).astype(_np.uint32))
        xs, ys = t["xy"]
        return xs[:count], ys[:count]

    # ------------------------------------------------------------------------ per-frame tables

    def _numpy_on(self) -> bool:
        return _np is not None and self.use_numpy

    def prepare(self, f: LightFrame) -> None:
        if f.lumn:
            swell = 1 + 0.26 * f.pulse + 0.05 * f.level + 0.12 * f.drop
        else:
            swell = 1 + 0.32 * f.pulse + 0.07 * f.level + 0.14 * f.drop
        blend_now = max(self.thickness0 * swell * 0.6, 1.0)
        span = self._blend_max - self._blend_rest
        self._blend_t = _clamp((blend_now - self._blend_rest) / span, 0.0, 1.0) if span > 0 else 0.0
        # 8-bit output on Battery Saver and Balanced gets the shader's +-1 step triangular dither
        # (Maximum renders 16-bit on the Mac and needs none).
        self._dither = int(f.quality) < 2
        self._frame_index = (self._frame_index + 1) % 4096
        self._prepared_numpy = self._numpy_on()
        self._refresh_ring(f)
        if self.constellation:
            self._prepare_constellation(f)
            return
        self._prepare_rows(f)
        self._prepare_perimeter(f)
        if self._prepared_numpy:
            self._np_tables = (
                _np.asarray(self._tube, dtype=_np.float32),
                _np.asarray(self._near, dtype=_np.float32),
                _np.asarray(self._haze_bloom, dtype=_np.float32),
                _np.asarray(self._k_tube, dtype=_np.float32),
                _np.asarray(self._k_near, dtype=_np.float32),
                _np.asarray(self._drive, dtype=_np.float32),
                _np.asarray(self._near_off, dtype=_np.int32),
                _np.asarray(self._col_r, dtype=_np.float32),
                _np.asarray(self._col_g, dtype=_np.float32),
                _np.asarray(self._col_b, dtype=_np.float32),
            )
        else:
            self._np_tables = None

    def _refresh_ring(self, f: LightFrame) -> None:
        """Converts the palette ring to gamma sRGB once per palette, for RGB texture filtering."""
        lut = f.lut
        if lut is self._ring_src and self._ring_version == f.lut_version and len(self._ring) == len(lut):
            return
        self._ring = [c.srgb for c in lut]
        self._ring_np = _np.asarray(self._ring, dtype=_np.float64).reshape(-1, 3) if _np is not None else None
        self._ring_src = lut
        self._ring_version = f.lut_version

    def _prepare_rows(self, f: LightFrame) -> None:
        q = int(f.quality)
        depth = self.depth
        if f.lumn:
            # Lumn's three radial bases: a thin always-lit rim, a plateau-and-shoulder wash core
            # (weighted around the rim by the travelling lobes), and a constant faint wide halo.
            th = max(self.thickness0 * (1 + 0.26 * f.pulse + 0.05 * f.level + 0.12 * f.drop), 1.0)
            cut_at = th * 1.42
            if self._prepared_numpy:
                d = _np.arange(depth + 1, dtype=_np.float64) + 0.5
                inside = d <= cut_at
                cut = 1.0 - _np_smoothstep(0.86, 1.42, d / th)
                self._tube = _np.where(inside, _np.exp(-d / (th * 0.018)) * cut, 0.0)
                self._near = _np.where(inside, _np.exp(-_np.maximum(d - th * 0.056, 0.0) / (th * 0.071)) * cut, 0.0)
                self._haze_bloom = _np.where(inside, 0.06 * _np.exp(-d / (th * 0.35)) * cut, 0.0)
                self._max_row = int(_np.count_nonzero(inside))
            else:
                tube = [0.0] * (depth + 1)
                near = [0.0] * (depth + 1)
                haze = [0.0] * (depth + 1)
                self._max_row = 0
                for k in range(depth + 1):
                    d = k + 0.5
                    if d > cut_at:
                        continue
                    self._max_row = k + 1
                    cut = 1.0 - _csmooth(0.86, 1.42, d / th)
                    tube[k] = math.exp(-d / (th * 0.018)) * cut
                    near[k] = math.exp(-max(d - th * 0.056, 0.0) / (th * 0.071)) * cut
                    haze[k] = 0.06 * math.exp(-d / (th * 0.35)) * cut
                self._tube, self._near, self._haze_bloom = tube, near, haze
            self._near_levels = 1
            return
        th2 = max(self.thickness0 * (1 + 0.32 * f.pulse + 0.07 * f.level + 0.14 * f.drop), 1.0)
        tube_w = max(th2 * 0.055, 1.5)
        cut_at = th2 * 1.35
        eq_amount = _clamp(f.eq_amount, 0.0, 1.0)
        levels = NEAR_LEVELS if eq_amount > 0.0 else 1
        self._near_levels = levels
        bloom_k = 0.16 if q == 2 else 0.12
        if self._prepared_numpy:
            d = _np.arange(depth + 1, dtype=_np.float64) + 0.5
            inside = d <= cut_at
            x = d / th2
            self._tube = _np.where(inside, _np.exp(-(d / tube_w) ** 2), 0.0)
            near_cut = _np.where(inside, 1.0 - _np_smoothstep(1.0, 1.35, x), 0.0)
            widen = 1.0 + 0.25 * eq_amount * _np.arange(levels, dtype=_np.float64)[:, None] / (NEAR_LEVELS - 1)
            self._near = (_np.exp(-d[None, :] / (th2 * 0.16 * widen)) * near_cut[None, :]).reshape(-1)
            haze = _np.exp(-d / (th2 * 0.42)) * (1.0 - _np_smoothstep(0.9, 1.3, x))
            bloom = (_np.exp(-d / (th2 * 0.7)) * bloom_k * (1.0 - _np_smoothstep(0.85, 1.3, x))) if q >= 1 else 0.0
            self._haze_bloom = _np.where(inside, haze * 0.30 + bloom, 0.0)
            self._max_row = int(_np.count_nonzero(inside))
            return
        stride = depth + 1
        tube = [0.0] * stride
        near = [0.0] * (levels * stride)
        haze_bloom = [0.0] * stride
        self._max_row = 0
        for k in range(stride):
            d = k + 0.5
            if d > cut_at:
                continue
            self._max_row = k + 1
            x = d / th2
            tube[k] = math.exp(-(d / tube_w) ** 2)
            near_cut = 1.0 - _csmooth(1.0, 1.35, x)
            for lv in range(levels):
                widen = 1.0 + 0.25 * eq_amount * lv / (NEAR_LEVELS - 1)
                near[lv * stride + k] = math.exp(-d / (th2 * 0.16 * widen)) * near_cut
            haze = math.exp(-d / (th2 * 0.42)) * (1.0 - _csmooth(0.9, 1.3, x))
            bloom = 0.0
            if q >= 1:
                bloom = math.exp(-d / (th2 * 0.7)) * bloom_k * (1.0 - _csmooth(0.85, 1.3, x))
            haze_bloom[k] = haze * 0.30 + bloom
        self._tube, self._near, self._haze_bloom = tube, near, haze_bloom

    def _prepare_perimeter(self, f: LightFrame) -> None:
        if not f.lut:
            return
        per = self.perimeter
        stride = self.depth + 1
        if f.lumn:
            # Lumn: the ring already holds the two-colour 60/40 gradient. The thin rim stays at
            # 0.90 everywhere; the plateau wash core is weighted by three travelling lobes (plus a
            # faster six-lobe ripple) chasing counterclockwise around the rim via f.travel.
            beat_drive = f.intensity * (0.62 + 0.95 * f.pulse + 0.16 * f.level + 0.25 * f.drop) * 1.90 * CURVE_SCALE
            if self._prepared_numpy:
                pos = (_np.arange(per, dtype=_np.float64) + 0.5) / per
                rgb = _np.clip(_np_rgb_at(self._ring_np, pos + f.phase), 0.0, 1.0) * 255.0
                w3 = _np.cos(_TAU * 3.0 * (pos + f.travel))
                w6 = _np.cos(_TAU * (6.0 * pos + 8.0 * f.travel) + 0.8)
                lobe = _np.clip(0.5 + 0.40 * w3 + 0.15 * w6, 0.0, 1.0)
                self._col_r, self._col_g, self._col_b = rgb[:, 0], rgb[:, 1], rgb[:, 2]
                self._k_tube = _np.full(per, 0.90)
                self._k_near = 1.85 * _np.power(lobe, 1.35)
                self._near_off = _np.zeros(per, dtype=_np.int32)
                self._drive = _np.full(per, beat_drive)
                return
            ring = self._ring
            col_r, col_g, col_b = [0.0] * per, [0.0] * per, [0.0] * per
            k_near = [0.0] * per
            for i in range(per):
                pos = (i + 0.5) / per
                c = _rgb_at(ring, pos + f.phase)
                col_r[i] = _clamp(c[0], 0.0, 1.0) * 255.0
                col_g[i] = _clamp(c[1], 0.0, 1.0) * 255.0
                col_b[i] = _clamp(c[2], 0.0, 1.0) * 255.0
                w3 = math.cos(_TAU * 3.0 * (pos + f.travel))
                w6 = math.cos(_TAU * (6.0 * pos + 8.0 * f.travel) + 0.8)
                lobe = _clamp(0.5 + 0.40 * w3 + 0.15 * w6, 0.0, 1.0)
                k_near[i] = 1.85 * (lobe ** 1.35)
            self._col_r, self._col_g, self._col_b = col_r, col_g, col_b
            self._k_tube = [0.90] * per
            self._k_near = k_near
            self._near_off = [0] * per
            self._drive = [beat_drive] * per
            return

        # Travelling lights: comets (2, 3 or 4 by quality) chasing each other around the screen.
        # Album palettes hold each colour's share of the rim, so there the comets keep the band's
        # colour and only brighten it (Overlay.swift's proportionalAlbumColor).
        count = int(_clamp(f.quality, 0, 2)) + 2
        proportional = bool(getattr(f, "proportional_album_color", False))
        bottom_centre = (self.W + self.H + 0.5 * self.W) / (2.0 * (self.W + self.H))
        eq_amount = _clamp(f.eq_amount, 0.0, 1.0)
        eq = list(f.eq) + [0.0] * max(0, 24 - len(f.eq))
        levels = self._near_levels
        if self._prepared_numpy:
            pos = (_np.arange(per, dtype=_np.float64) + 0.5) / per
            col = _np_rgb_at(self._ring_np, pos + f.phase)
            lights = _np.zeros(per)
            light_col = _np.zeros((per, 3))
            for k in range(count):
                head = f.travel + k / count
                head -= math.floor(head)
                s = _np_streak(pos, head, 0.11)
                lights += s
                if not proportional:
                    light_col += _np.asarray(_rgb_at(self._ring, k / count + 0.17))[None, :] * s[:, None]
            light_col /= _np.maximum(lights, 1e-4)[:, None]
            lw = _np.clip(lights, 0.0, 1.0) * f.streaks
            spark = f.accent * lw
            if not proportional:
                # Blend the comet into the band perceptually, in the shader's own OKLab.
                t = lw * 0.85
                blend = t > 0.002
                if _np.any(blend):
                    a = _np_p3_oklab(col[blend])
                    b = _np_p3_oklab(light_col[blend])
                    col[blend] = _np_from_p3_oklab(a + (b - a) * t[blend][:, None])
            col = _np.clip(col, 0.0, 1.0) * 255.0
            e = pos - bottom_centre + 0.5
            e = _np.abs(e - _np.floor(e) - 0.5) * 2.0
            fi = e * 23.0
            b0 = _np.minimum(fi.astype(_np.int64), 23)
            b1 = _np.minimum(b0 + 1, 23)
            eq_np = _np.asarray(eq[:24], dtype=_np.float64)
            eqv = eq_np[b0] + (eq_np[b1] - eq_np[b0]) * (fi - _np.floor(fi))
            eq_gain = 1.0 + (0.3 + 1.4 * eqv - 1.0) * eq_amount
            if levels > 1:
                near_off = (_np.rint(_np.clip(eqv, 0.0, 1.0) * (NEAR_LEVELS - 1)).astype(_np.int32) * stride)
            else:
                near_off = _np.zeros(per, dtype=_np.int32)
            flow = 0.72 + 0.28 * (0.5 + 0.5 * _np.sin((pos * 34 - f.clock_value * 0.9) * _TAU)) \
                * (0.6 + 0.4 * _np.sin((pos * 9 + f.clock_value * 0.31) * _TAU))
            beat_wave = 1.0 + 0.28 * f.pulse * (0.55 + 0.45 * _np.cos((pos - f.travel) * 2.0 * _TAU))
            extra = 0.55 * lw + 1.45 * f.pulse + 0.35 * f.level + 0.85 * spark + 1.1 * f.drop
            drv = 0.28 + 1.85 * _np.tanh(extra * 0.58)
            self._col_r, self._col_g, self._col_b = col[:, 0], col[:, 1], col[:, 2]
            self._k_tube = 1.05 * flow * beat_wave * eq_gain
            self._k_near = 0.78 * (0.78 + 0.22 * flow) * beat_wave * eq_gain
            self._near_off = near_off
            self._drive = f.intensity * drv * CURVE_SCALE
            return

        ring = self._ring
        light_rgb = [_rgb_at(ring, k / count + 0.17) for k in range(count)]
        col_r, col_g, col_b = [0.0] * per, [0.0] * per, [0.0] * per
        k_tube, k_near, drive = [0.0] * per, [0.0] * per, [0.0] * per
        near_off = [0] * per
        intensity = f.intensity
        for i in range(per):
            pos = (i + 0.5) / per
            col = _rgb_at(ring, pos + f.phase)
            lights = lr = lg = lb = 0.0
            for k in range(count):
                head = f.travel + k / count
                head -= math.floor(head)
                s = _streak(pos, head, 0.11)
                lights += s
                if not proportional:
                    c = light_rgb[k]
                    lr += c[0] * s
                    lg += c[1] * s
                    lb += c[2] * s
            inv = 1.0 / max(lights, 1e-4)
            lw = _clamp(lights, 0.0, 1.0) * f.streaks
            spark = f.accent * lw
            if not proportional and lw * 0.85 > 0.002:
                a = _p3_oklab(col)
                b = _p3_oklab((lr * inv, lg * inv, lb * inv))
                col = _from_p3_oklab(_lerp3(a, b, lw * 0.85))
            col_r[i] = _clamp(col[0], 0.0, 1.0) * 255.0
            col_g[i] = _clamp(col[1], 0.0, 1.0) * 255.0
            col_b[i] = _clamp(col[2], 0.0, 1.0) * 255.0

            # Equalizer edges: bass at the bottom centre, rising up both sides to the highs at the top.
            e = pos - bottom_centre + 0.5
            e = abs(e - math.floor(e) - 0.5) * 2.0
            fi = e * 23.0
            b0 = min(int(fi), 23)
            b1 = min(b0 + 1, 23)
            eqv = eq[b0] + (eq[b1] - eq[b0]) * (fi - math.floor(fi))
            eq_gain = 1.0 + (0.3 + 1.4 * eqv - 1.0) * eq_amount
            if levels > 1:
                near_off[i] = int(round(_clamp(eqv, 0.0, 1.0) * (NEAR_LEVELS - 1))) * stride

            flow = 0.72 + 0.28 * (0.5 + 0.5 * math.sin((pos * 34 - f.clock_value * 0.9) * _TAU)) \
                * (0.6 + 0.4 * math.sin((pos * 9 + f.clock_value * 0.31) * _TAU))
            beat_wave = 1.0 + 0.28 * f.pulse * (0.55 + 0.45 * math.cos((pos - f.travel) * 2.0 * _TAU))
            extra = 0.55 * lw + 1.45 * f.pulse + 0.35 * f.level + 0.85 * spark + 1.1 * f.drop
            drv = 0.28 + 1.85 * math.tanh(extra * 0.58)
            k_tube[i] = 1.05 * flow * beat_wave * eq_gain
            k_near[i] = 0.78 * (0.78 + 0.22 * flow) * beat_wave * eq_gain
            drive[i] = intensity * drv * CURVE_SCALE
        self._col_r, self._col_g, self._col_b = col_r, col_g, col_b
        self._k_tube, self._k_near, self._drive = k_tube, k_near, drive
        self._near_off = near_off

    # ------------------------------------------------------------------------------ rendering

    def render(self, strip: int) -> bytes:
        """Return one strip as premultiplied RGBA bytes, row-major top-to-bottom."""
        if self.constellation:
            return self._render_constellation(strip)
        _, _, width, height = self.strips[strip]
        if self._np_tables is not None and self._numpy_on():
            return self._render_numpy(strip, width, height)
        return self._render_pure(strip, width, height)

    def _render_pure(self, strip: int, width: int, height: int) -> bytes:
        out = bytearray(width * height * 4)
        x0, y0 = self.strips[strip][0], self.strips[strip][1]
        rows = self._max_row
        tube, near, haze = self._tube, self._near, self._haze_bloom
        k_tube, k_near, drive, near_off = self._k_tube, self._k_near, self._drive, self._near_off
        cr, cg, cb = self._col_r, self._col_g, self._col_b
        r_idx, p_idx, d_idx = self._strip_lists(strip)
        a_curve = _LUMN_ALPHA_CURVE if self.lumn else _ALPHA_CURVE
        af_curve = _LUMN_ALPHA_CURVE_F if self.lumn else _ALPHA_CURVE_F
        g_curve = _LUMN_GAIN_CURVE if self.lumn else _GAIN_CURVE
        dither = self._dither
        frame = self._frame_index
        for j in range(height):
            base = j * width
            for i in range(width):
                k = base + i
                r = r_idx[k]
                if r >= rows:
                    continue
                p = self._pixel_index(p_idx[k], d_idx[k])
                g = (tube[r] * k_tube[p] + near[near_off[p] + r] * k_near[p] + haze[r]) * drive[p]
                gi = CURVE_SIZE - 1 if g >= CURVE_SIZE - 1 else int(g)
                if gi < 0:
                    gi = 0
                gain = g_curve[gi]
                if dither:
                    n = _dither_noise(x0 + i, y0 + j, frame)
                    af = af_curve[gi] + n
                    a = 0 if af <= 0 else min(255, int(af + 0.5))
                    if a == 0:
                        continue
                    red = min(max(int(cr[p] * gain + n + 0.5), 0), a)
                    green = min(max(int(cg[p] * gain + n + 0.5), 0), a)
                    blue = min(max(int(cb[p] * gain + n + 0.5), 0), a)
                else:
                    a = a_curve[gi]
                    if a == 0:
                        continue
                    red = min(int(cr[p] * gain + 0.5), a)
                    green = min(int(cg[p] * gain + 0.5), a)
                    blue = min(int(cb[p] * gain + 0.5), a)
                off = k * 4
                out[off] = red
                out[off + 1] = green
                out[off + 2] = blue
                out[off + 3] = a
        return bytes(out)

    def _render_numpy(self, strip: int, width: int, height: int) -> bytes:
        tube, near, haze, k_tube, k_near, drive, near_off, cr, cg, cb = self._np_tables  # type: ignore[misc]
        count, idx, ra, pa = self._np_active(strip, self._max_row)
        out = _np.zeros(width * height, dtype="<u4")
        if count == 0:
            return out.tobytes()
        if self._near_levels > 1:
            near_term = near[near_off[pa] + ra]
        else:
            near_term = near[ra]
        g = (tube[ra] * k_tube[pa] + near_term * k_near[pa] + haze[ra]) * drive[pa]
        gi = _np.clip(g, 0, CURVE_SIZE - 1).astype(_np.int32)
        g_curve = _LUMN_GAIN_CURVE_NP if self.lumn else _GAIN_CURVE_NP
        gain = g_curve[gi]
        if self._dither:
            xs, ys = self._np_xy(strip, count)
            n = _np_dither_noise(xs, ys, self._frame_index)
            af = (_LUMN_ALPHA_CURVE_F_NP if self.lumn else _ALPHA_CURVE_F_NP)[gi] + n
            alpha = _np.where(af <= 0, 0, _np.minimum((af + 0.5).astype(_np.int32), 255))
            red = _np.clip((cr[pa] * gain + n + 0.5).astype(_np.int32), 0, alpha)
            green = _np.clip((cg[pa] * gain + n + 0.5).astype(_np.int32), 0, alpha)
            blue = _np.clip((cb[pa] * gain + n + 0.5).astype(_np.int32), 0, alpha)
        else:
            alpha = (_LUMN_ALPHA_CURVE_NP if self.lumn else _ALPHA_CURVE_NP)[gi]
            red = _np.minimum((cr[pa] * gain + 0.5).astype(_np.int32), alpha)
            green = _np.minimum((cg[pa] * gain + 0.5).astype(_np.int32), alpha)
            blue = _np.minimum((cb[pa] * gain + 0.5).astype(_np.int32), alpha)
        packed = (red.astype(_np.uint32) | (green.astype(_np.uint32) << 8)
                  | (blue.astype(_np.uint32) << 16) | (alpha.astype(_np.uint32) << 24))
        out[idx] = packed
        return out.tobytes()

    # -------------------------------------------------------------------------- constellation

    def _prepare_constellation(self, f: LightFrame) -> None:
        """The Metal shader's Constellation branch: deterministic star cells, fine links, twinkle,
        beat swell, a shooting star and a faint dark veil inside the rim band."""
        self._stars = []
        self._links = []
        self._c_ready = bool(f.lut)
        if not self._c_ready:
            return
        ring = self._ring
        W, H = self.W, self.H
        th = max(self.thickness0 * (1 + 0.32 * f.pulse + 0.07 * f.level + 0.14 * f.drop), 1.0)
        reach = th * 1.22
        cell = max(self.thickness0 * 0.50, 38.0)
        beat = 1.0 + 0.55 * f.pulse + 0.16 * f.level + 0.20 * f.drop
        clock = f.clock_value
        blend = max(th * 0.6, 1.0)
        limit = min(reach * 1.35, self.depth - 0.5)
        q = int(_clamp(f.quality, 0, 2))
        max_cx = int(math.ceil(W / cell)) + 1
        max_cy = int(math.ceil(H / cell)) + 1
        for cy in range(-1, max_cy + 1):
            for cx in range(-1, max_cx + 1):
                hx, hy = _chash2(cx, cy)
                if hx < 0.30:
                    continue
                sx = (cx + 0.16 + 0.68 * hx) * cell + math.sin(clock * 0.07 + hy * _TAU) * cell * 0.10
                sy = (cy + 0.16 + 0.68 * hy) * cell + math.cos(clock * 0.06 + hx * _TAU) * cell * 0.10
                ds = min(sy, H - sy, sx, W - sx)
                if ds < 0 or ds > limit:
                    continue
                fade = 1.0 - _csmooth(reach * 0.55, reach * 1.35, ds)
                tw = 0.58 + 0.42 * math.sin(clock * (0.7 + 1.4 * hx) + hy * _TAU + f.phase * _TAU)
                tw = 0.42 + 0.58 * max(tw, 0.0)
                pos = self._rim_index(sx, sy, blend) / self.perimeter
                wave = 0.72 + 0.28 * math.sin(pos * 12.5663706 - clock * 0.9 + hy * _TAU)
                col = _rgb_at(ring, _cfrac((sx + sy * 0.63) / (W + H) + f.phase))
                anchor = _csmooth(0.82, 0.98, hx)
                hot = _lerp3(col, _WHITE, 0.52 + 0.30 * anchor)
                radius = (1.0 + 2.4 * hy) * (0.82 + 0.34 * tw) * (1.0 + 0.38 * f.pulse) * (1.0 + 1.6 * anchor)
                # The glint (four cusps) is not modulated by the travelling wave in the shader.
                self._stars.append((sx, sy, radius, fade * tw * beat * wave, fade * tw * beat, anchor,
                                    hot[0], hot[1], hot[2]))
                if hy > 0.80:
                    continue
                connections = 1 if q < 1 else (3 if (hy < 0.38 and q >= 2) else 2)
                for k in range(connections):
                    side = (0 if hy < 0.5 else 1) if q < 1 else k
                    nx_cell = cx + (1 if side in (0, 2) else 0)
                    ny_cell = cy + (0 if side == 0 else (1 if side == 1 else (1 if hx < 0.65 else -1)))
                    nhx, nhy = _chash2(nx_cell, ny_cell)
                    if nhx < 0.30:
                        continue
                    nx = (nx_cell + 0.16 + 0.68 * nhx) * cell + math.sin(clock * 0.07 + nhy * _TAU) * cell * 0.10
                    ny = (ny_cell + 0.16 + 0.68 * nhy) * cell + math.cos(clock * 0.06 + nhx * _TAU) * cell * 0.10
                    nds = min(ny, H - ny, nx, W - nx)
                    if nds < 0 or nds > limit:
                        continue
                    length = math.hypot(nx - sx, ny - sy)
                    if length > cell * 1.50:
                        continue
                    near_end = 1.0 - _csmooth(reach * 0.55, reach * 1.35, nds)
                    link_col = _lerp3(col, _WHITE, 0.35)
                    alpha_base = (1.0 - length / (cell * 1.50)) * min(fade, near_end) * (0.28 + 0.26 * f.pulse + 0.10 * f.level)
                    self._links.append((sx, sy, nx, ny, alpha_base, link_col[0], link_col[1], link_col[2]))

        # The rim band, separable like the neon rim: per-row and per-perimeter terms.
        tr = _cfrac(f.travel)
        band = _clamp(self.thickness0 * 0.028, 1.25, 5.0)   # the shader uses the unswelled thickness
        neb_scale = max(self.thickness0 * 0.62, 1.0)
        neb_k = 0.030 + 0.045 * f.pulse
        veil_k = 0.20 * min(1.0, f.intensity)
        shoot_base = (0.32 + 0.68 * f.accent) * f.streaks
        per = self.perimeter
        depth = self.depth
        # Rows past 1.55 widths are faded out entirely.
        max_row = min(depth + 1, int(math.ceil(1.55 * th - 0.5)) + 1)
        c = {
            "band": band,
            "drive": f.intensity * (0.86 + 0.20 * f.level),
            "rim_k": 0.92 + 0.25 * f.pulse,
            "rim_a": 0.88 + 0.12 * f.pulse,
            "th": th,
            "max_row": max(max_row, 0),
            "shoot_col": _lerp3(_rgb_at(ring, tr + 0.12), _WHITE, 0.56),
        }
        if self._prepared_numpy:
            d = _np.arange(depth + 1, dtype=_np.float64) + 0.5
            pos = (_np.arange(per, dtype=_np.float64) + 0.5) / per
            rim_col = _np_rgb_at(self._ring_np, pos + f.phase)
            # One float32 row per term, so a pixel gathers its row and perimeter terms in two takes.
            c["rows_np"] = _np.stack([
                _np.exp(-d / band),
                _np.exp(-d / (band * 2.4)),
                veil_k * (1.0 - _np_smoothstep(0.0, th * 1.55, d)),
                1.0 - _np_smoothstep(1.20 * th, 1.55 * th, d),
                neb_k * _np.exp(-d / neb_scale),
            ]).astype(_np.float32)
            c["per_np"] = _np.stack([
                0.18 + 0.82 * (0.5 + 0.5 * _np.cos(12.5663706 * (pos - tr))),
                _np_streak(pos, tr, 0.105) * shoot_base,
                rim_col[:, 0], rim_col[:, 1], rim_col[:, 2],
            ]).astype(_np.float32)
        else:
            rows = range(depth + 1)
            c.update(
                rim_e=[math.exp(-(k + 0.5) / band) for k in rows],
                shoot_e=[math.exp(-(k + 0.5) / (band * 2.4)) for k in rows],
                veil=[veil_k * (1.0 - _csmooth(0.0, th * 1.55, k + 0.5)) for k in rows],
                edge=[1.0 - _csmooth(1.20 * th, 1.55 * th, k + 0.5) for k in rows],
                neb=[neb_k * math.exp(-(k + 0.5) / neb_scale) for k in rows],
                arc=[0.18 + 0.82 * (0.5 + 0.5 * math.cos(12.5663706 * ((i + 0.5) / per - tr))) for i in range(per)],
                shoot=[_streak((i + 0.5) / per, tr, 0.105) * shoot_base for i in range(per)],
                rim_col=[_rgb_at(ring, (i + 0.5) / per + f.phase) for i in range(per)],
            )
        self._c_tables = c

    def _edge_fade_at(self, px: int, py: int) -> float:
        d = min(py + 0.5, self.H - py - 0.5, px + 0.5, self.W - px - 0.5)
        row = min(int(d), self.depth)
        th = self._c_tables["th"]
        return 1.0 - _csmooth(1.20 * th, 1.55 * th, row + 0.5)

    def _render_constellation(self, strip: int) -> bytes:
        if not self._c_ready or self._c_tables is None:
            _, _, width, height = self.strips[strip]
            return bytes(width * height * 4)
        if self._prepared_numpy and self._numpy_on():
            return self._render_constellation_numpy(strip)
        return self._render_constellation_pure(strip)

    def _render_constellation_numpy(self, strip: int) -> bytes:
        sx0, sy0, width, height = self.strips[strip]
        c = self._c_tables
        drive = c["drive"]
        count, idx, ra, pa = self._np_active(strip, c["max_row"])
        out = _np.zeros(width * height, dtype="<u4")
        if count:
            f32 = _np.float32
            rim_e, shoot_e, veil, edge, neb = _np.take(c["rows_np"], ra, axis=1)
            arc, shoot_p, cr, cg, cb = _np.take(c["per_np"], pa, axis=1)
            rim = rim_e * arc
            shoot = shoot_p * shoot_e
            base = neb + rim * f32(c["rim_k"])
            sc = c["shoot_col"]
            sh = shoot * f32(0.85)
            k = edge * f32(drive * 255.0)
            # Alpha and colour in 8-bit steps.
            a = _np.clip((rim * f32(c["rim_a"]) + shoot * f32(0.80) + f32(0.012)) * f32(drive) + veil,
                         f32(0.0), f32(1.0)) * edge * f32(255.0)
            r = (cr * base + f32(sc[0]) * sh + f32(0.010) * veil) * k
            g = (cg * base + f32(sc[1]) * sh + f32(0.012) * veil) * k
            b = (cb * base + f32(sc[2]) * sh + f32(0.030) * veil) * k
            if self._dither:
                xs, ys = self._np_xy(strip, count)
                n = _np_dither_noise(xs, ys, self._frame_index)
                a = _np.clip(a + n, f32(0.0), f32(255.0))
                r += n
                g += n
                b += n
            _np.clip(r, f32(0.0), a, out=r)
            _np.clip(g, f32(0.0), a, out=g)
            _np.clip(b, f32(0.0), a, out=b)
            A = _np.rint(a).astype(_np.uint32)
            R = _np.minimum(A, _np.rint(r).astype(_np.uint32))
            G = _np.minimum(A, _np.rint(g).astype(_np.uint32))
            B = _np.minimum(A, _np.rint(b).astype(_np.uint32))
            out[idx] = R | (G << 8) | (B << 16) | (A << 24)
        px_out = out.view(_np.uint8).reshape(height, width, 4)
        if drive <= 0.0005:
            return out.tobytes()
        th = c["th"]
        x_limit = sx0 + width - 1
        y_limit = sy0 + height - 1
        W, H, depth = self.W, self.H, self.depth

        def edge_patch(x0: int, x1: int, y0: int, y1: int):
            px = _np.arange(x0, x1 + 1, dtype=_np.float64)[None, :] + 0.5
            py = _np.arange(y0, y1 + 1, dtype=_np.float64)[:, None] + 0.5
            d = _np.minimum(_np.minimum(py, H - py), _np.minimum(px, W - px))
            row = _np.minimum(d.astype(_np.int64), depth) + 0.5
            return px, py, 1.0 - _np_smoothstep(1.20 * th, 1.55 * th, row)

        line_w = max(1.0, self.thickness0 * 0.009)
        for (x1, y1, x2, y2, alpha_base, lr, lg, lb) in self._links:
            if alpha_base <= 0.001:
                continue
            x0 = max(sx0, int(math.floor(min(x1, x2) - line_w * 3.0 - 1.0)))
            x1i = min(x_limit, int(math.ceil(max(x1, x2) + line_w * 3.0 + 1.0)))
            y0 = max(sy0, int(math.floor(min(y1, y2) - line_w * 3.0 - 1.0)))
            y1i = min(y_limit, int(math.ceil(max(y1, y2) + line_w * 3.0 + 1.0)))
            if x1i < x0 or y1i < y0:
                continue
            px, py, ef = edge_patch(x0, x1i, y0, y1i)
            bax, bay = x2 - x1, y2 - y1
            pax, pay = px - x1, py - y1
            hh = _np.clip((pax * bax + pay * bay) / max(bax * bax + bay * bay, 1e-4), 0.0, 1.0)
            dx, dy = pax - bax * hh, pay - bay * hh
            line = _np.exp(-(dx * dx + dy * dy) / max(line_w * line_w, 1e-3))
            la = _np.where((line >= 0.002) & (ef > 0.001), line * alpha_base * ef, 0.0)
            if not bool(_np.any(la > 0.0)):
                continue
            self._np_add_pixels(px_out[y0 - sy0:y1i - sy0 + 1, x0 - sx0:x1i - sx0 + 1],
                                lr * la * drive, lg * la * drive, lb * la * drive, la * 0.55 * drive)
        for (sx, sy, rad, weight, glint_weight, anchor, sr, sg, sb) in self._stars:
            if weight <= 0.001:
                continue
            x0 = max(sx0, int(math.floor(sx - rad * 3.0)))
            x1i = min(x_limit, int(math.ceil(sx + rad * 3.0)))
            y0 = max(sy0, int(math.floor(sy - rad * 3.0)))
            y1i = min(y_limit, int(math.ceil(sy + rad * 3.0)))
            if x1i < x0 or y1i < y0:
                continue
            px, py, ef = edge_patch(x0, x1i, y0, y1i)
            dx, dy = px - sx, py - sy
            r2 = max(rad * rad, 1e-3)
            halo = _np.exp(-(dx * dx + dy * dy) / (r2 * 4.0))
            core = halo * halo * halo * halo
            denom = max(1.0, rad * 2.1)
            glint = (1.0 - _np_smoothstep(0.91, 1.08, _np.sqrt(_np.abs(dx) / denom) + _np.sqrt(_np.abs(dy) / denom))) * (0.36 + 0.62 * anchor)
            sa = ((core * 0.95 + halo * 0.32) * weight + glint * glint_weight) * ef
            sa = _np.where((sa >= 0.002) & (ef > 0.001), sa, 0.0)
            if not bool(_np.any(sa > 0.0)):
                continue
            self._np_add_pixels(px_out[y0 - sy0:y1i - sy0 + 1, x0 - sx0:x1i - sx0 + 1],
                                sr * sa * drive, sg * sa * drive, sb * sa * drive, sa * 0.82 * drive)
        return out.tobytes()

    @staticmethod
    def _np_add_pixels(patch, rr, gg, bb, aa) -> None:
        cur = patch.astype(_np.float64)
        na = _np.minimum(255.0, cur[..., 3] + aa * 255.0)
        nr = _np.minimum(na, cur[..., 0] + rr * 255.0)
        ng = _np.minimum(na, cur[..., 1] + gg * 255.0)
        nb = _np.minimum(na, cur[..., 2] + bb * 255.0)
        A = _np.clip(_np.rint(na), 0, 255).astype(_np.uint8)
        patch[..., 0] = _np.minimum(A, _np.clip(_np.rint(nr), 0, 255).astype(_np.uint8))
        patch[..., 1] = _np.minimum(A, _np.clip(_np.rint(ng), 0, 255).astype(_np.uint8))
        patch[..., 2] = _np.minimum(A, _np.clip(_np.rint(nb), 0, 255).astype(_np.uint8))
        patch[..., 3] = A

    @staticmethod
    def _add_pixel(out: bytearray, idx: int, r: float, g: float, b: float, a: float) -> None:
        off = idx * 4
        na = min(255.0, out[off + 3] + a * 255.0)
        nr = min(na, out[off] + r * 255.0)
        ng = min(na, out[off + 1] + g * 255.0)
        nb = min(na, out[off + 2] + b * 255.0)
        A = int(_clamp(round(na), 0, 255))
        out[off] = min(A, int(_clamp(round(nr), 0, 255)))
        out[off + 1] = min(A, int(_clamp(round(ng), 0, 255)))
        out[off + 2] = min(A, int(_clamp(round(nb), 0, 255)))
        out[off + 3] = A

    def _render_constellation_pure(self, strip: int) -> bytes:
        sx0, sy0, width, height = self.strips[strip]
        out = bytearray(width * height * 4)
        c = self._c_tables
        if "rows_np" in c:   # prepared by numpy, drawn by the pure path (tests)
            rows_np, per_np = c["rows_np"].astype(_np.float64), c["per_np"].astype(_np.float64)
            c = dict(c, rim_e=rows_np[0].tolist(), shoot_e=rows_np[1].tolist(), veil=rows_np[2].tolist(),
                     edge=rows_np[3].tolist(), neb=rows_np[4].tolist(), arc=per_np[0].tolist(),
                     shoot=per_np[1].tolist(), rim_col=per_np[2:].T.tolist())
        r_idx, p_idx, d_idx = self._strip_lists(strip)
        drive = c["drive"]
        max_row = c["max_row"]
        rim_e, shoot_e, veil_t, edge_t, neb_t = c["rim_e"], c["shoot_e"], c["veil"], c["edge"], c["neb"]
        arc_t, shoot_t, rim_cols = c["arc"], c["shoot"], c["rim_col"]
        sc = c["shoot_col"]
        rim_k, rim_a = c["rim_k"], c["rim_a"]
        dither = self._dither
        frame = self._frame_index
        for j in range(height):
            base_k = j * width
            for i in range(width):
                k = base_k + i
                ra = r_idx[k]
                if ra >= max_row:
                    continue
                p = self._pixel_index(p_idx[k], d_idx[k])
                rim = rim_e[ra] * arc_t[p]
                shoot = shoot_t[p] * shoot_e[ra]
                veil = veil_t[ra]
                edge = edge_t[ra]
                rc = rim_cols[p]
                base = neb_t[ra] + rim * rim_k
                sh = shoot * 0.85
                kk = drive * edge
                a = _clamp((rim * rim_a + shoot * 0.80 + 0.012) * drive + veil, 0.0, 1.0) * edge
                r = _clamp((rc[0] * base + sc[0] * sh + 0.010 * veil) * kk, 0.0, a)
                g = _clamp((rc[1] * base + sc[1] * sh + 0.012 * veil) * kk, 0.0, a)
                b = _clamp((rc[2] * base + sc[2] * sh + 0.030 * veil) * kk, 0.0, a)
                if dither:
                    n = _dither_noise(sx0 + i, sy0 + j, frame) / 255.0
                    a = _clamp(a + n, 0.0, 1.0)
                    r = _clamp(r + n, 0.0, a)
                    g = _clamp(g + n, 0.0, a)
                    b = _clamp(b + n, 0.0, a)
                A = int(_clamp(round(a * 255.0), 0, 255))
                off = k * 4
                out[off] = min(A, int(_clamp(round(r * 255.0), 0, 255)))
                out[off + 1] = min(A, int(_clamp(round(g * 255.0), 0, 255)))
                out[off + 2] = min(A, int(_clamp(round(b * 255.0), 0, 255)))
                out[off + 3] = A
        if drive <= 0.0005:
            return bytes(out)
        x_limit = sx0 + width - 1
        y_limit = sy0 + height - 1
        line_w = max(1.0, self.thickness0 * 0.009)
        for (x1, y1, x2, y2, alpha_base, lr, lg, lb) in self._links:
            if alpha_base <= 0.001:
                continue
            x0 = max(sx0, int(math.floor(min(x1, x2) - line_w * 3.0 - 1.0)))
            x1i = min(x_limit, int(math.ceil(max(x1, x2) + line_w * 3.0 + 1.0)))
            y0 = max(sy0, int(math.floor(min(y1, y2) - line_w * 3.0 - 1.0)))
            y1i = min(y_limit, int(math.ceil(max(y1, y2) + line_w * 3.0 + 1.0)))
            bax, bay = x2 - x1, y2 - y1
            for py in range(y0, y1i + 1):
                row = (py - sy0) * width
                for px in range(x0, x1i + 1):
                    ef = self._edge_fade_at(px, py)
                    if ef <= 0.001:
                        continue
                    pax, pay = px + 0.5 - x1, py + 0.5 - y1
                    hh = _clamp((pax * bax + pay * bay) / max(bax * bax + bay * bay, 1e-4), 0.0, 1.0)
                    dx, dy = pax - bax * hh, pay - bay * hh
                    line = math.exp(-(dx * dx + dy * dy) / max(line_w * line_w, 1e-3))
                    if line < 0.002:
                        continue
                    la = line * alpha_base * ef
                    self._add_pixel(out, row + (px - sx0), lr * la * drive, lg * la * drive,
                                    lb * la * drive, la * 0.55 * drive)
        for (sx, sy, rad, weight, glint_weight, anchor, sr, sg, sb) in self._stars:
            if weight <= 0.001:
                continue
            x0 = max(sx0, int(math.floor(sx - rad * 3.0)))
            x1i = min(x_limit, int(math.ceil(sx + rad * 3.0)))
            y0 = max(sy0, int(math.floor(sy - rad * 3.0)))
            y1i = min(y_limit, int(math.ceil(sy + rad * 3.0)))
            r2 = max(rad * rad, 1e-3)
            denom = max(1.0, rad * 2.1)
            for py in range(y0, y1i + 1):
                row = (py - sy0) * width
                for px in range(x0, x1i + 1):
                    ef = self._edge_fade_at(px, py)
                    if ef <= 0.001:
                        continue
                    dx, dy = px + 0.5 - sx, py + 0.5 - sy
                    halo = math.exp(-(dx * dx + dy * dy) / (r2 * 4.0))
                    core = halo * halo * halo * halo
                    glint = (1.0 - _csmooth(0.91, 1.08, math.sqrt(abs(dx) / denom) + math.sqrt(abs(dy) / denom))) * (0.36 + 0.62 * anchor)
                    sa = ((core * 0.95 + halo * 0.32) * weight + glint * glint_weight) * ef
                    if sa < 0.002:
                        continue
                    self._add_pixel(out, row + (px - sx0), sr * sa * drive, sg * sa * drive,
                                    sb * sa * drive, sa * 0.82 * drive)
        return bytes(out)

    def render_all(self) -> List[Tuple[int, int, int, int, bytes]]:
        """Return ``[(x, y, w, h, premultiplied RGBA), ...]`` for all four strips."""
        return [(x, y, w, h, self.render(s)) for s, (x, y, w, h) in enumerate(self.strips)]
