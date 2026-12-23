"""CPU rim rasteriser, ported from windows/src/RimRaster.cs (which mirrors Shader.swift).

The display is covered by four edge strips. ``prepare(frame)`` builds the per-row radial
profiles and per-perimeter-pixel palette/travel/equalizer tables; ``render(strip)`` fills one
strip with premultiplied RGBA bytes (row-major, top-to-bottom). No GUI toolkit is needed, so the
core is tested here and the Qt overlay only copies bytes into a QImage.
"""

from __future__ import annotations

import math
import threading
from typing import List, Tuple

try:  # Optional acceleration for real-time live rendering; the pure path below is identical.
    import numpy as _np
except Exception:  # pragma: no cover - exercised when numpy is absent
    _np = None

from .color import OKLab, _clamp, smoothstep
from .light_frame import LightFrame
from .settings import AnimationMode

CURVE_SIZE = 4096
CURVE_SCALE = 256.0


def _build_curves():
    alpha = [0] * CURVE_SIZE
    gain = [0.0] * CURVE_SIZE
    l_alpha = [0] * CURVE_SIZE
    l_gain = [0.0] * CURVE_SIZE
    for i in range(CURVE_SIZE):
        g = i / CURVE_SCALE
        alpha[i] = int(_clamp(round(0.96 * (1 - math.exp(-g * 1.75)) * 255), 0, 255))
        gain[i] = 0.95 * (1 - math.exp(-g * 1.62))
        la = 0.98 * (1 - math.exp(-g * 1.85))
        l_alpha[i] = int(_clamp(round(la * 255), 0, 255))
        l_gain[i] = min(1 - math.exp(-g * 1.8), la)
    return alpha, gain, l_alpha, l_gain


_ALPHA_CURVE, _GAIN_CURVE, _TIDE_ALPHA_CURVE, _TIDE_GAIN_CURVE = _build_curves()
if _np is not None:
    _ALPHA_CURVE_NP = _np.asarray(_ALPHA_CURVE, dtype=_np.uint8)
    _GAIN_CURVE_NP = _np.asarray(_GAIN_CURVE, dtype=_np.float32)
    _TIDE_ALPHA_CURVE_NP = _np.asarray(_TIDE_ALPHA_CURVE, dtype=_np.uint8)
    _TIDE_GAIN_CURVE_NP = _np.asarray(_TIDE_GAIN_CURVE, dtype=_np.float32)
else:  # pragma: no cover - exercised when numpy is absent
    _ALPHA_CURVE_NP = _GAIN_CURVE_NP = _TIDE_ALPHA_CURVE_NP = _TIDE_GAIN_CURVE_NP = None

_TAU = math.pi * 2.0


def _csmooth(e0: float, e1: float, x: float) -> float:
    t = _clamp((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _cfrac(x: float) -> float:
    return x - math.floor(x)


def _chash2(x: int, y: int) -> Tuple[float, float]:
    """PCG 2D hash ported from Shader.swift's hash2 (32-bit unsigned wraparound)."""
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


def _np_lut_rgb(lut: List[OKLab], positions):
    """Vectorised OKLab LUT lookup + sRGB conversion matching RimRaster._lut_at().srgb."""
    labs = _np.asarray([[c.L, c.A, c.B] for c in lut], dtype=_np.float64)
    n = len(lut)
    x = (positions - _np.floor(positions)) * n
    i0 = _np.floor(x).astype(_np.int64) % n
    i1 = (i0 + 1) % n
    t = x - _np.floor(x)
    lab = labs[i0] + (labs[i1] - labs[i0]) * t[..., None]
    L, A, B = lab[..., 0], lab[..., 1], lab[..., 2]
    l = L + 0.3963377774 * A + 0.2158037573 * B
    m = L - 0.1055613458 * A - 0.0638541728 * B
    s_ = L - 0.0894841775 * A - 1.2914855480 * B
    l3, m3, s3 = l * l * l, m * m * m, s_ * s_ * s_
    r = 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3
    g = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3
    b = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3

    def gamma(c):
        c = _np.clip(c, 0.0, 1.0)
        return _np.where(c <= 0.0031308, 12.92 * c, 1.055 * _np.power(c, 1.0 / 2.4) - 0.055)
    return _np.stack([gamma(r), gamma(g), gamma(b)], axis=-1)


def _np_smoothstep(e0: float, e1: float, x):
    t = _np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


class RimRaster:
    def __init__(self, width: int, height: int, scale: float, thickness_points: float,
                 mode: str = AnimationMode.MUSIC_SYNC) -> None:
        self.W = max(int(width), 4)
        self.H = max(int(height), 4)
        self.laid_out_thickness = thickness_points
        self.mode = mode
        self.tide = mode == AnimationMode.TIDE
        self.constellation = mode == AnimationMode.CONSTELLATION
        # Tide's ambient wash is 1.5x thicker than the neon rim, swells up to 1.43x on beats and
        # fades by 1.42x its swelled reach. Constellation is 1.25x thicker (matching Overlay) and
        # its reach/cut is 1.55x thickness. Strips cover the full worst case.
        self.thickness0 = thickness_points * scale * (1.5 if self.tide else (1.25 if self.constellation else 1.0))
        depth_factor = (1.42 * 1.43) if self.tide else ((1.55 * 1.55) if self.constellation else (1.55 * 1.35))
        self.depth = int(max(1, min(math.ceil(self.thickness0 * depth_factor) + 2, min(self.W, self.H) // 2)))
        self.perimeter = 2 * (self.W + self.H)
        self.strips: List[Tuple[int, int, int, int]] = [
            (0, 0, self.W, self.depth),
            (0, self.H - self.depth, self.W, self.depth),
            (0, self.depth, self.depth, max(self.H - 2 * self.depth, 1)),
            (self.W - self.depth, self.depth, self.depth, max(self.H - 2 * self.depth, 1)),
        ]
        blend = max(self.thickness0 * 0.6, 1.0)
        self._p_index: List[List[int]] = []
        self._row_index: List[List[int]] = []
        self._p_np: List[object] = []
        self._row_np: List[object] = []
        self._order_np: List[object] = []
        self._row_sorted_np: List[object] = []
        for (x0, y0, w, h) in self.strips:
            p = [0] * (w * h)
            r = [0] * (w * h)
            for j in range(h):
                py = y0 + j + 0.5
                base = j * w
                for i in range(w):
                    px = x0 + i + 0.5
                    d = min(min(py, self.H - py), min(px, self.W - px))
                    k = base + i
                    r[k] = min(int(d), self.depth)
                    p[k] = self._rim_index(px, py, blend)
            self._p_index.append(p)
            self._row_index.append(r)
            if _np is not None:
                p_np = _np.asarray(p, dtype=_np.int32)
                r_np = _np.asarray(r, dtype=_np.int32)
                self._p_np.append(p_np)
                self._row_np.append(r_np)
                order = _np.argsort(r_np, kind="stable")
                self._order_np.append(order)
                self._row_sorted_np.append(r_np[order])

        self._col_r = [0.0] * self.perimeter
        self._col_g = [0.0] * self.perimeter
        self._col_b = [0.0] * self.perimeter
        self._k_tube = [0.0] * self.perimeter
        self._k_near = [0.0] * self.perimeter
        self._drive = [0.0] * self.perimeter
        self._tube = [0.0] * (self.depth + 1)
        self._near = [0.0] * (self.depth + 1)
        self._haze_bloom = [0.0] * (self.depth + 1)
        self._max_row = 0
        self._light_labs = [OKLab(0, 0, 0) for _ in range(4)]
        self._np_tables = None
        # Constellation sprites, rebuilt each Prepare and rasterised additively over the rim band.
        self._stars: List[Tuple[float, float, float, float, float, float, float, float]] = []
        self._links: List[Tuple[float, float, float, float, float, float, float, float]] = []
        self._c_lut: List[OKLab] = []
        self._c_drive = self._c_pulse = self._c_level = self._c_drop = 0.0
        self._c_travel = self._c_accent = self._c_streaks = self._c_phase = self._c_intensity = self._c_reach = self._c_th = 0.0
        self._c_rim_np = None
        self._c_neb_np = None
        self._c_rim_pts = None
        self._c_neb_pts = None

    def _rim_index(self, px: float, py: float, blend: float) -> int:
        w, h, per = self.W, self.H, self.perimeter
        dist_t, dist_r, dist_b, dist_l = py, w - px, h - py, px
        nearest = min(dist_t, dist_r, dist_b, dist_l)
        corner = (px < self.depth or px > w - self.depth) and (py < self.depth or py > h - self.depth)
        if not corner:
            if nearest == dist_t:
                s = px
            elif nearest == dist_r:
                s = w + py
            elif nearest == dist_b:
                s = w + h + (w - px)
            else:
                s = 2 * w + h + (h - py)
        else:
            dist = (dist_t, dist_r, dist_b, dist_l)
            sv = (px, w + py, w + h + (w - px), 2 * w + h + (h - py))
            sin_sum = cos_sum = 0.0
            for i in range(4):
                weight = math.exp(-(dist[i] - nearest) / blend)
                ang = sv[i] / per * 2 * math.pi
                sin_sum += weight * math.sin(ang)
                cos_sum += weight * math.cos(ang)
            a = math.atan2(sin_sum, cos_sum) / (2 * math.pi)
            a -= math.floor(a)
            s = a * per
        idx = int(s) % per
        return idx + per if idx < 0 else idx

    # -------------------------------------------------------------- per-frame tables

    def prepare(self, f: LightFrame) -> None:
        if self.constellation:
            self._prepare_constellation(f)
            return
        self._prepare_rows(f)
        self._prepare_perimeter(f)
        if _np is not None:
            self._np_tables = (
                _np.asarray(self._tube, dtype=_np.float32),
                _np.asarray(self._near, dtype=_np.float32),
                _np.asarray(self._haze_bloom, dtype=_np.float32),
                _np.asarray(self._k_tube, dtype=_np.float32),
                _np.asarray(self._k_near, dtype=_np.float32),
                _np.asarray(self._drive, dtype=_np.float32),
                _np.asarray(self._col_r, dtype=_np.float32),
                _np.asarray(self._col_g, dtype=_np.float32),
                _np.asarray(self._col_b, dtype=_np.float32),
            )

    def _prepare_rows(self, f: LightFrame) -> None:
        q = f.quality
        self._max_row = 0
        if f.tide:
            th = max(self.thickness0 * (1 + 0.26 * f.pulse + 0.05 * f.level + 0.12 * f.drop), 1.0)
            cut_at = th * 1.42
            for k in range(self.depth + 1):
                d = k + 0.5
                if d > cut_at:
                    self._tube[k] = self._near[k] = self._haze_bloom[k] = 0.0
                    continue
                self._max_row = k + 1
                x = d / th
                cut = 1.0 - smoothstep(0.86, 1.42, x)
                self._tube[k] = math.exp(-d / (th * 0.018)) * cut
                self._near[k] = math.exp(-max(d - th * 0.056, 0.0) / (th * 0.071)) * cut
                self._haze_bloom[k] = 0.06 * math.exp(-d / (th * 0.35)) * cut
            return
        th2 = max(self.thickness0 * (1 + 0.32 * f.pulse + 0.07 * f.level + 0.14 * f.drop), 1.0)
        tube_w = max(th2 * 0.055, 1.5)
        cut_at = th2 * 1.35
        for k in range(self.depth + 1):
            d = k + 0.5
            if d > cut_at:
                self._tube[k] = self._near[k] = self._haze_bloom[k] = 0.0
                continue
            self._max_row = k + 1
            x = d / th2
            self._tube[k] = math.exp(-(d / tube_w) ** 2)
            self._near[k] = math.exp(-d / (th2 * 0.16)) * (1.0 - smoothstep(1.0, 1.35, x))
            haze = math.exp(-d / (th2 * 0.42)) * (1.0 - smoothstep(0.9, 1.3, x))
            bloom = 0.0
            if q >= 1:
                bloom = math.exp(-d / (th2 * 0.7)) * (0.16 if q == 2 else 0.12) * (1.0 - smoothstep(0.85, 1.3, x))
            self._haze_bloom[k] = haze * 0.30 + bloom

    @staticmethod
    def _lut_at(lut: List[OKLab], t: float) -> OKLab:
        n = len(lut)
        x = (t - math.floor(t)) * n
        i0 = int(x)
        if i0 >= n:
            i0 = 0
        i1 = (i0 + 1) % n
        return lut[i0].lerp(lut[i1], x - i0)

    @staticmethod
    def _streak(pos: float, head: float, length: float) -> float:
        d = pos - head + 0.5
        d = d - math.floor(d) - 0.5
        return math.exp(-abs(d) / (length * 0.22 if d > 0.0 else length)) * (1.0 - _csmooth(0.38, 0.50, abs(d)))

    def _prepare_perimeter(self, f: LightFrame) -> None:
        lut = f.lut
        if not lut:
            return
        per = self.perimeter
        if f.tide:
            intensity_l = f.intensity
            beat_drive = intensity_l * (0.62 + 0.95 * f.pulse + 0.16 * f.level + 0.25 * f.drop) * 1.90 * CURVE_SCALE
            for i in range(per):
                pos = (i + 0.5) / per
                rgb = self._lut_at(lut, pos + f.phase).srgb
                self._col_r[i] = rgb[0] * 255.0
                self._col_g[i] = rgb[1] * 255.0
                self._col_b[i] = rgb[2] * 255.0
                w3 = math.cos(2 * math.pi * 3.0 * (pos + f.travel))
                w6 = math.cos(2 * math.pi * (6.0 * pos + 8.0 * f.travel) + 0.8)
                lobe = _clamp(0.5 + 0.40 * w3 + 0.15 * w6, 0.0, 1.0)
                wash_w = 1.85 * (lobe ** 1.35)
                self._k_tube[i] = 0.90
                self._k_near[i] = wash_w
                self._drive[i] = beat_drive
            return

        count = _clamp(f.quality, 0, 2) + 2
        for k in range(count):
            self._light_labs[k] = self._lut_at(lut, k / count + 0.17)
        bottom_centre = (self.W + self.H + 0.5 * self.W) / (2.0 * (self.W + self.H))
        intensity = f.intensity
        for i in range(per):
            pos = (i + 0.5) / per
            col = self._lut_at(lut, pos + f.phase)
            lights = l_l = l_a = l_b = 0.0
            for k in range(count):
                head = f.travel + k / count
                head -= math.floor(head)
                s = self._streak(pos, head, 0.11)
                lights += s
                cl = self._light_labs[k]
                l_l += cl.L * s
                l_a += cl.A * s
                l_b += cl.B * s
            inv = 1.0 / max(lights, 1e-4)
            lw = _clamp(lights, 0.0, 1.0) * f.streaks
            spark = f.accent * lw
            if lw * 0.85 > 0.002:
                col = col.mix(OKLab(l_l * inv, l_a * inv, l_b * inv), lw * 0.85)
            rgb = col.srgb
            self._col_r[i] = rgb[0] * 255.0
            self._col_g[i] = rgb[1] * 255.0
            self._col_b[i] = rgb[2] * 255.0

            e = pos - bottom_centre + 0.5
            e = abs(e - math.floor(e) - 0.5) * 2.0
            fi = e * 23.0
            b0 = min(int(fi), 23)
            b1 = min(b0 + 1, 23)
            eq = f.eq[b0] + (f.eq[b1] - f.eq[b0]) * (fi - math.floor(fi))
            eq_gain = 1.0 + (0.3 + 1.4 * eq - 1.0) * f.eq_amount

            flow = 0.72 + 0.28 * (0.5 + 0.5 * math.sin((pos * 34 - f.clock_value * 0.9) * 2 * math.pi)) \
                * (0.6 + 0.4 * math.sin((pos * 9 + f.clock_value * 0.31) * 2 * math.pi))
            beat_wave = 1.0 + 0.28 * f.pulse * (0.55 + 0.45 * math.cos((pos - f.travel) * 2 * math.pi))
            extra = 0.55 * lw + 1.45 * f.pulse + 0.35 * f.level + 0.85 * spark + 1.1 * f.drop
            drv = 0.28 + 1.85 * math.tanh(extra * 0.58)
            self._k_tube[i] = 1.05 * flow * beat_wave * eq_gain
            self._k_near[i] = 0.78 * (0.78 + 0.22 * flow) * beat_wave * eq_gain
            self._drive[i] = intensity * drv * CURVE_SCALE

    # ---------------------------------------------------------------- rendering

    def render(self, strip: int) -> bytes:
        """Return one strip as premultiplied RGBA bytes, row-major top-to-bottom."""
        if self.constellation:
            return self._render_constellation(strip)
        _, _, width, height = self.strips[strip]
        if _np is not None and self._np_tables is not None and self._p_np:
            return self._render_numpy(strip, width, height)
        out = bytearray(width * height * 4)
        rows = self._max_row
        tube, near, haze = self._tube, self._near, self._haze_bloom
        k_tube, k_near, drive = self._k_tube, self._k_near, self._drive
        cr, cg, cb = self._col_r, self._col_g, self._col_b
        p_idx = self._p_index[strip]
        r_idx = self._row_index[strip]
        a_curve = _TIDE_ALPHA_CURVE if self.tide else _ALPHA_CURVE
        g_curve = _TIDE_GAIN_CURVE if self.tide else _GAIN_CURVE
        for j in range(height):
            base = j * width
            for i in range(width):
                k = base + i
                r = r_idx[k]
                if r >= rows:
                    continue
                p = p_idx[k]
                g = (tube[r] * k_tube[p] + near[r] * k_near[p] + haze[r]) * drive[p]
                gi = CURVE_SIZE - 1 if g >= CURVE_SIZE - 1 else int(g)
                if gi < 0:
                    continue
                a = a_curve[gi]
                if a == 0:
                    continue
                gain = g_curve[gi]
                red = int(cr[p] * gain + 0.5)
                green = int(cg[p] * gain + 0.5)
                blue = int(cb[p] * gain + 0.5)
                if red > a:
                    red = a
                if green > a:
                    green = a
                if blue > a:
                    blue = a
                off = k * 4
                out[off] = red
                out[off + 1] = green
                out[off + 2] = blue
                out[off + 3] = a
        return bytes(out)

    def _render_numpy(self, strip: int, width: int, height: int) -> bytes:
        tube, near, haze, k_tube, k_near, drive, cr, cg, cb = self._np_tables  # type: ignore[misc]
        p = self._p_np[strip]
        r = self._row_np[strip]
        rows = self._max_row
        # Rows are sorted once, so only the active prefix is evaluated each frame.
        order = self._order_np[strip]
        count = int(_np.searchsorted(self._row_sorted_np[strip], rows, side="left"))
        idx = order[:count]
        pa = p[idx]
        ra = r[idx]
        g = (tube[ra] * k_tube[pa] + near[ra] * k_near[pa] + haze[ra]) * drive[pa]
        gi = _np.clip(g.astype(_np.int32), 0, CURVE_SIZE - 1)
        a_curve = _TIDE_ALPHA_CURVE_NP if self.tide else _ALPHA_CURVE_NP
        g_curve = _TIDE_GAIN_CURVE_NP if self.tide else _GAIN_CURVE_NP
        alpha = a_curve[gi]
        gain = g_curve[gi]
        red = _np.minimum((cr[pa] * gain + 0.5).astype(_np.int32), alpha)
        green = _np.minimum((cg[pa] * gain + 0.5).astype(_np.int32), alpha)
        blue = _np.minimum((cb[pa] * gain + 0.5).astype(_np.int32), alpha)
        out = _np.zeros((height, width, 4), dtype=_np.uint8)
        flat = out.reshape(-1, 4)
        flat[idx, 0] = red.astype(_np.uint8)
        flat[idx, 1] = green.astype(_np.uint8)
        flat[idx, 2] = blue.astype(_np.uint8)
        flat[idx, 3] = alpha
        return out.tobytes()

    # ------------------------------------------------------------ constellation

    def _prepare_constellation(self, f: LightFrame) -> None:
        """Port of the Metal shader's Constellation branch: deterministic star cells, fine links,
        twinkle, beat swell, a shooting star and a faint dark veil inside the rim band."""
        self._stars.clear()
        self._links.clear()
        self._c_lut = list(f.lut)
        if not self._c_lut:
            self._c_rim_np = self._c_neb_np = None
            self._c_rim_pts = self._c_neb_pts = None
            return
        self._c_pulse = f.pulse
        self._c_level = f.level
        self._c_drop = f.drop
        self._c_travel = f.travel
        self._c_accent = f.accent
        self._c_streaks = f.streaks
        self._c_phase = f.phase
        self._c_intensity = f.intensity
        self._c_drive = f.intensity * (0.86 + 0.20 * f.level)
        th = self._c_th = max(self.thickness0 * (1 + 0.32 * f.pulse + 0.07 * f.level + 0.14 * f.drop), 1.0)
        c_reach = self._c_reach = th * 1.22
        cell = max(self.thickness0 * 0.50, 38.0)
        beat = 1.0 + 0.55 * f.pulse + 0.16 * f.level + 0.20 * f.drop
        clock = f.clock_value
        blend = max(self.thickness0 * 0.6, 1.0)
        limit = min(c_reach * 1.35, self.depth - 0.5)
        q = int(_clamp(f.quality, 0, 2))
        white = OKLab(1.0, 0.0, 0.0)
        W, H = self.W, self.H
        max_cx = int(math.ceil(W / cell)) + 1
        max_cy = int(math.ceil(H / cell)) + 1
        for cy in range(-1, max_cy + 1):
            for cx in range(-1, max_cx + 1):
                hx, hy = _chash2(cx, cy)
                if hx < 0.30:
                    continue
                drift_x = math.sin(clock * 0.07 + hy * _TAU) * cell * 0.10
                drift_y = math.cos(clock * 0.06 + hx * _TAU) * cell * 0.10
                sx = (cx + 0.16 + 0.68 * hx) * cell + drift_x
                sy = (cy + 0.16 + 0.68 * hy) * cell + drift_y
                ds = min(min(sy, H - sy), min(sx, W - sx))
                if ds < 0 or ds > limit:
                    continue
                fade = 1.0 - _csmooth(c_reach * 0.55, c_reach * 1.35, ds)
                tw = 0.58 + 0.42 * math.sin(clock * (0.7 + 1.4 * hx) + hy * _TAU + f.phase * _TAU)
                tw = 0.42 + 0.58 * max(tw, 0.0)
                pos = self._rim_index(sx, sy, blend) / self.perimeter
                wave = 0.72 + 0.28 * math.sin(pos * 12.5663706 - clock * 0.9 + hy * _TAU)
                col = self._lut_at(self._c_lut, _cfrac((sx + sy * 0.63) / (W + H) + f.phase))
                anchor = _csmooth(0.82, 0.98, hx)
                hot = col.lerp(white, 0.52 + 0.30 * anchor).srgb
                radius = (1.0 + 2.4 * hy) * (0.82 + 0.34 * tw) * (1.0 + 0.38 * f.pulse) * (1.0 + 1.6 * anchor)
                weight = fade * tw * beat * wave
                self._stars.append((sx, sy, radius, weight, anchor, hot[0], hot[1], hot[2]))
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
                    ndrift_x = math.sin(clock * 0.07 + nhy * _TAU) * cell * 0.10
                    ndrift_y = math.cos(clock * 0.06 + nhx * _TAU) * cell * 0.10
                    nx = (nx_cell + 0.16 + 0.68 * nhx) * cell + ndrift_x
                    ny = (ny_cell + 0.16 + 0.68 * nhy) * cell + ndrift_y
                    nds = min(min(ny, H - ny), min(nx, W - nx))
                    if nds < 0 or nds > limit:
                        continue
                    dx, dy = nx - sx, ny - sy
                    length = math.hypot(dx, dy)
                    if length > cell * 1.50:
                        continue
                    near_end = 1.0 - _csmooth(c_reach * 0.55, c_reach * 1.35, nds)
                    link_col = col.lerp(white, 0.35).srgb
                    alpha_base = (1.0 - length / (cell * 1.50)) * min(fade, near_end) * (0.28 + 0.26 * f.pulse + 0.10 * f.level)
                    self._links.append((sx, sy, nx, ny, alpha_base,
                                        link_col[0], link_col[1], link_col[2]))
        per = self.perimeter
        if _np is not None:
            pos_np = (_np.arange(per, dtype=_np.float64) + 0.5) / per
            self._c_rim_np = _np_lut_rgb(self._c_lut, pos_np + f.phase)
            self._c_neb_np = _np_lut_rgb(self._c_lut, pos_np + f.phase * 0.5)
            self._c_rim_pts = None
            self._c_neb_pts = None
        else:
            self._c_rim_np = None
            self._c_neb_np = None
            self._c_rim_pts = [self._lut_at(self._c_lut, (i + 0.5) / per + f.phase).srgb for i in range(per)]
            self._c_neb_pts = [self._lut_at(self._c_lut, (i + 0.5) / per + f.phase * 0.5).srgb for i in range(per)]

    @staticmethod
    def _add_pixel(out: bytearray, idx: int, r: float, g: float, b: float, a: float) -> None:
        off = idx * 4
        cur_a, cur_r, cur_g, cur_b = out[off + 3], out[off], out[off + 1], out[off + 2]
        na = min(255.0, cur_a + a * 255.0)
        nr = min(na, cur_r + r * 255.0)
        ng = min(na, cur_g + g * 255.0)
        nb = min(na, cur_b + b * 255.0)
        A = int(_clamp(round(na), 0, 255))
        R = min(A, int(_clamp(round(nr), 0, 255)))
        G = min(A, int(_clamp(round(ng), 0, 255)))
        B = min(A, int(_clamp(round(nb), 0, 255)))
        out[off] = R
        out[off + 1] = G
        out[off + 2] = B
        out[off + 3] = A

    @staticmethod
    def _np_add_pixels(patch, rr, gg, bb, aa) -> None:
        cur = patch.astype(_np.float64)
        cur_a, cur_r, cur_g, cur_b = cur[..., 3], cur[..., 0], cur[..., 1], cur[..., 2]
        na = _np.minimum(255.0, cur_a + aa * 255.0)
        nr = _np.minimum(na, cur_r + rr * 255.0)
        ng = _np.minimum(na, cur_g + gg * 255.0)
        nb = _np.minimum(na, cur_b + bb * 255.0)
        A = _np.clip(_np.rint(na), 0, 255).astype(_np.uint8)
        R = _np.minimum(A, _np.clip(_np.rint(nr), 0, 255).astype(_np.uint8))
        G = _np.minimum(A, _np.clip(_np.rint(ng), 0, 255).astype(_np.uint8))
        B = _np.minimum(A, _np.clip(_np.rint(nb), 0, 255).astype(_np.uint8))
        patch[..., 0] = R
        patch[..., 1] = G
        patch[..., 2] = B
        patch[..., 3] = A

    def _render_constellation(self, strip: int) -> bytes:
        if _np is not None and self._c_rim_np is not None and self._p_np:
            return self._render_constellation_numpy(strip)
        return self._render_constellation_pure(strip)

    def _render_constellation_numpy(self, strip: int) -> bytes:
        sx0, sy0, width, height = self.strips[strip]
        if not self._c_lut:
            return bytes(width * height * 4)
        p = self._p_np[strip]
        r = self._row_np[strip]
        drive = self._c_drive
        th = max(self._c_th, 1.0)
        neb_scale = max(self.thickness0 * 0.62, 1.0)
        tr = _cfrac(self._c_travel)
        band = _clamp(th * 0.028, 1.25, 5.0)
        shoot_col = self._lut_at(self._c_lut, _cfrac(tr + 0.12)).lerp(OKLab(1, 0, 0), 0.56).srgb
        shoot_base = (0.32 + 0.68 * self._c_accent) * self._c_streaks
        rim_k = 0.92 + 0.25 * self._c_pulse
        rim_a = 0.88 + 0.12 * self._c_pulse
        neb_k = 0.030 + 0.045 * self._c_pulse
        veil_k = 0.20 * min(1.0, self._c_intensity)
        d = r.astype(_np.float64) + 0.5
        pos = (p.astype(_np.float64) + 0.5) / self.perimeter
        arc = 0.5 + 0.5 * _np.cos(12.5663706 * (pos - tr))
        rim = _np.exp(-d / band) * (0.18 + 0.82 * arc)
        dd = pos - tr + 0.5
        dd = dd - _np.floor(dd) - 0.5
        abs_dd = _np.abs(dd)
        shoot_raw = (_np.exp(-abs_dd / _np.where(dd > 0.0, 0.105 * 0.22, 0.105))
                     * (1.0 - _np_smoothstep(0.38, 0.50, abs_dd))
                     * shoot_base * _np.exp(-d / (band * 2.4)))
        veil = veil_k * (1.0 - _np_smoothstep(0.0, th * 1.55, d))
        edge_fade_all = (1.0 - _np_smoothstep(1.20 * th, 1.55 * th, d)).reshape(height, width)
        rim_col = self._c_rim_np[p]
        neb_f = neb_k * _np.exp(-d / neb_scale)
        rr = rim_col[:, 0] * neb_f + rim_col[:, 0] * rim * rim_k + shoot_col[0] * shoot_raw * 0.85 + 0.010 * veil
        gg = rim_col[:, 1] * neb_f + rim_col[:, 1] * rim * rim_k + shoot_col[1] * shoot_raw * 0.85 + 0.012 * veil
        bb = rim_col[:, 2] * neb_f + rim_col[:, 2] * rim * rim_k + shoot_col[2] * shoot_raw * 0.85 + 0.030 * veil
        edge_flat = edge_fade_all.reshape(-1)
        aa = _np.clip((rim * rim_a + shoot_raw * 0.80 + 0.012) * drive + veil, 0.0, 1.0) * edge_flat
        red = _np.clip(rr * drive * edge_flat, 0.0, aa)
        green = _np.clip(gg * drive * edge_flat, 0.0, aa)
        blue = _np.clip(bb * drive * edge_flat, 0.0, aa)
        A = _np.clip(_np.rint(aa * 255.0), 0, 255).astype(_np.uint8)
        R = _np.minimum(A, _np.clip(_np.rint(red * 255.0), 0, 255).astype(_np.uint8))
        G = _np.minimum(A, _np.clip(_np.rint(green * 255.0), 0, 255).astype(_np.uint8))
        B = _np.minimum(A, _np.clip(_np.rint(blue * 255.0), 0, 255).astype(_np.uint8))
        out = _np.empty((height, width, 4), dtype=_np.uint8)
        out[..., 0] = R.reshape(height, width)
        out[..., 1] = G.reshape(height, width)
        out[..., 2] = B.reshape(height, width)
        out[..., 3] = A.reshape(height, width)
        if drive <= 0.0005:
            return out.tobytes()
        line_w = max(1.0, self.thickness0 * 0.009)
        x_limit = sx0 + width - 1
        y_limit = sy0 + height - 1
        for (x1, y1, x2, y2, alpha_base, lr, lg, lb) in self._links:
            if alpha_base <= 0.001:
                continue
            x0 = max(sx0, int(math.floor(min(x1, x2) - line_w * 3.0 - 1.0)))
            x1i = min(x_limit, int(math.ceil(max(x1, x2) + line_w * 3.0 + 1.0)))
            y0 = max(sy0, int(math.floor(min(y1, y2) - line_w * 3.0 - 1.0)))
            y1i = min(y_limit, int(math.ceil(max(y1, y2) + line_w * 3.0 + 1.0)))
            if x1i < x0 or y1i < y0:
                continue
            px = _np.arange(x0, x1i + 1, dtype=_np.float64)[None, :] + 0.5
            py = _np.arange(y0, y1i + 1, dtype=_np.float64)[:, None] + 0.5
            bax, bay = x2 - x1, y2 - y1
            pax, pay = px - x1, py - y1
            h = _np.clip((pax * bax + pay * bay) / max(bax * bax + bay * bay, 1e-4), 0.0, 1.0)
            dx, dy = pax - bax * h, pay - bay * h
            ld2 = dx * dx + dy * dy
            line = _np.exp(-ld2 / max(line_w * line_w, 1e-3))
            ef = edge_fade_all[y0 - sy0:y1i - sy0 + 1, x0 - sx0:x1i - sx0 + 1]
            la = _np.where(line >= 0.002, line * alpha_base * ef, 0.0)
            if not bool(_np.any(la >= 0.002)):
                continue
            self._np_add_pixels(out[y0 - sy0:y1i - sy0 + 1, x0 - sx0:x1i - sx0 + 1],
                                lr * la * drive, lg * la * drive, lb * la * drive, la * 0.55 * drive)
        for (sx, sy, rad, weight, anchor, sr, sg, sb) in self._stars:
            if weight <= 0.001:
                continue
            x0 = max(sx0, int(math.floor(sx - rad * 3.0)))
            x1i = min(x_limit, int(math.ceil(sx + rad * 3.0)))
            y0 = max(sy0, int(math.floor(sy - rad * 3.0)))
            y1i = min(y_limit, int(math.ceil(sy + rad * 3.0)))
            if x1i < x0 or y1i < y0:
                continue
            px = _np.arange(x0, x1i + 1, dtype=_np.float64)[None, :] + 0.5
            py = _np.arange(y0, y1i + 1, dtype=_np.float64)[:, None] + 0.5
            dx, dy = px - sx, py - sy
            d2 = dx * dx + dy * dy
            r2 = max(rad * rad, 1e-3)
            halo = _np.exp(-d2 / (r2 * 4.0))
            core = halo * halo * halo * halo
            denom = max(1.0, rad * 2.1)
            glint = (1.0 - _np_smoothstep(0.91, 1.08, _np.sqrt(_np.abs(dx) / denom) + _np.sqrt(_np.abs(dy) / denom))) * (0.36 + 0.62 * anchor)
            ef = edge_fade_all[y0 - sy0:y1i - sy0 + 1, x0 - sx0:x1i - sx0 + 1]
            sa = (core * 0.95 + halo * 0.32 + glint) * weight * ef
            sa = _np.where(sa >= 0.002, sa, 0.0)
            if not bool(_np.any(sa >= 0.002)):
                continue
            self._np_add_pixels(out[y0 - sy0:y1i - sy0 + 1, x0 - sx0:x1i - sx0 + 1],
                                sr * sa * drive, sg * sa * drive, sb * sa * drive, sa * 0.82 * drive)
        return out.tobytes()

    def _render_constellation_pure(self, strip: int) -> bytes:
        sx0, sy0, width, height = self.strips[strip]
        out = bytearray(width * height * 4)
        if not self._c_lut:
            return bytes(out)
        if self._c_rim_pts is None:
            if self._c_rim_np is not None:
                self._c_rim_pts = [tuple(c) for c in self._c_rim_np.tolist()]
                self._c_neb_pts = [tuple(c) for c in self._c_neb_np.tolist()]
            else:  # pragma: no cover - only when numpy is missing and prepare skipped
                per = self.perimeter
                self._c_rim_pts = [self._lut_at(self._c_lut, (i + 0.5) / per + self._c_phase).srgb for i in range(per)]
                self._c_neb_pts = [self._lut_at(self._c_lut, (i + 0.5) / per + self._c_phase * 0.5).srgb for i in range(per)]
        p_idx = self._p_index[strip]
        r_idx = self._row_index[strip]
        drive = self._c_drive
        th = max(self._c_th, 1.0)
        neb_scale = max(self.thickness0 * 0.62, 1.0)
        tr = _cfrac(self._c_travel)
        band = _clamp(th * 0.028, 1.25, 5.0)
        shoot_col = self._lut_at(self._c_lut, _cfrac(tr + 0.12)).lerp(OKLab(1, 0, 0), 0.56).srgb
        shoot_base = (0.32 + 0.68 * self._c_accent) * self._c_streaks
        rim_k = 0.92 + 0.25 * self._c_pulse
        rim_a = 0.88 + 0.12 * self._c_pulse
        neb_k = 0.030 + 0.045 * self._c_pulse
        veil_k = 0.20 * min(1.0, self._c_intensity)
        per = self.perimeter
        rim_pts = self._c_rim_pts
        for j in range(height):
            base = j * width
            for i in range(width):
                k = base + i
                p = p_idx[k]
                d = r_idx[k] + 0.5
                pos = (p + 0.5) / per
                arc = 0.5 + 0.5 * math.cos(12.5663706 * (pos - tr))
                rim = math.exp(-d / band) * (0.18 + 0.82 * arc)
                shoot_raw = self._streak(pos, tr, 0.105) * shoot_base * math.exp(-d / (band * 2.4))
                veil = veil_k * (1.0 - _csmooth(0.0, th * 1.55, d))
                edge_fade = 1.0 - _csmooth(1.20 * th, 1.55 * th, d)
                rim_col = rim_pts[p]
                neb_f = neb_k * math.exp(-d / neb_scale)
                r = rim_col[0] * neb_f + rim_col[0] * rim * rim_k + shoot_col[0] * shoot_raw * 0.85 + 0.010 * veil
                g = rim_col[1] * neb_f + rim_col[1] * rim * rim_k + shoot_col[1] * shoot_raw * 0.85 + 0.012 * veil
                b = rim_col[2] * neb_f + rim_col[2] * rim * rim_k + shoot_col[2] * shoot_raw * 0.85 + 0.030 * veil
                a = _clamp((rim * rim_a + shoot_raw * 0.80 + 0.012) * drive + veil, 0.0, 1.0) * edge_fade
                r = _clamp(r * drive * edge_fade, 0.0, a)
                g = _clamp(g * drive * edge_fade, 0.0, a)
                b = _clamp(b * drive * edge_fade, 0.0, a)
                A = int(_clamp(round(a * 255.0), 0, 255))
                R = min(A, int(_clamp(round(r * 255.0), 0, 255)))
                G = min(A, int(_clamp(round(g * 255.0), 0, 255)))
                B = min(A, int(_clamp(round(b * 255.0), 0, 255)))
                off = k * 4
                out[off] = R
                out[off + 1] = G
                out[off + 2] = B
                out[off + 3] = A
        if drive <= 0.0005:
            return bytes(out)
        line_w = max(1.0, self.thickness0 * 0.009)
        x_limit = sx0 + width - 1
        y_limit = sy0 + height - 1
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
                    idx = row + (px - sx0)
                    ef = 1.0 - _csmooth(1.20 * th, 1.55 * th, r_idx[idx] + 0.5)
                    if ef <= 0.001:
                        continue
                    pax, pay = px + 0.5 - x1, py + 0.5 - y1
                    h = _clamp((pax * bax + pay * bay) / max(bax * bax + bay * bay, 1e-4), 0.0, 1.0)
                    dx, dy = pax - bax * h, pay - bay * h
                    ld2 = dx * dx + dy * dy
                    line = math.exp(-ld2 / max(line_w * line_w, 1e-3))
                    if line < 0.002:
                        continue
                    la = line * alpha_base * ef
                    self._add_pixel(out, idx, lr * la * drive, lg * la * drive,
                                    lb * la * drive, la * 0.55 * drive)
        for (sx, sy, rad, weight, anchor, sr, sg, sb) in self._stars:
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
                    idx = row + (px - sx0)
                    ef = 1.0 - _csmooth(1.20 * th, 1.55 * th, r_idx[idx] + 0.5)
                    if ef <= 0.001:
                        continue
                    dx, dy = px + 0.5 - sx, py + 0.5 - sy
                    d2 = dx * dx + dy * dy
                    halo = math.exp(-d2 / (r2 * 4.0))
                    core = halo * halo * halo * halo
                    glint = (1.0 - _csmooth(0.91, 1.08, math.sqrt(abs(dx) / denom) + math.sqrt(abs(dy) / denom))) * (0.36 + 0.62 * anchor)
                    sa = (core * 0.95 + halo * 0.32 + glint) * weight * ef
                    if sa < 0.002:
                        continue
                    self._add_pixel(out, idx, sr * sa * drive, sg * sa * drive,
                                    sb * sa * drive, sa * 0.82 * drive)
        return bytes(out)

    def render_all(self) -> List[Tuple[int, int, int, int, bytes]]:
        """Return ``[(x, y, w, h, premultiplied RGBA), ...]`` for all four strips."""
        out = []
        for s, (x, y, w, h) in enumerate(self.strips):
            out.append((x, y, w, h, self.render(s)))
        return out
