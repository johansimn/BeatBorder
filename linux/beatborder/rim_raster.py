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


_ALPHA_CURVE, _GAIN_CURVE, _LUMN_ALPHA_CURVE, _LUMN_GAIN_CURVE = _build_curves()
if _np is not None:
    _ALPHA_CURVE_NP = _np.asarray(_ALPHA_CURVE, dtype=_np.uint8)
    _GAIN_CURVE_NP = _np.asarray(_GAIN_CURVE, dtype=_np.float32)
    _LUMN_ALPHA_CURVE_NP = _np.asarray(_LUMN_ALPHA_CURVE, dtype=_np.uint8)
    _LUMN_GAIN_CURVE_NP = _np.asarray(_LUMN_GAIN_CURVE, dtype=_np.float32)
else:  # pragma: no cover - exercised when numpy is absent
    _ALPHA_CURVE_NP = _GAIN_CURVE_NP = _LUMN_ALPHA_CURVE_NP = _LUMN_GAIN_CURVE_NP = None


class RimRaster:
    def __init__(self, width: int, height: int, scale: float, thickness_points: float,
                 mode: str = AnimationMode.MUSIC_SYNC) -> None:
        self.W = max(int(width), 4)
        self.H = max(int(height), 4)
        self.laid_out_thickness = thickness_points
        self.mode = mode
        self.lumn = mode == AnimationMode.LUMN
        # Lumn's ambient wash is 1.5x thicker than the neon rim, swells up to 1.43x on beats and
        # fades by 1.42x its swelled reach. Strips cover the full worst case.
        self.thickness0 = thickness_points * scale * (1.5 if self.lumn else 1.0)
        worst = self.thickness0 * ((1.42 * 1.43) if self.lumn else (1.55 * 1.35))
        self.depth = int(max(1, min(math.ceil(worst) + 2, min(self.W, self.H) // 2)))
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
        if f.lumn:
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
        tail = math.exp(-max(-d, 0.0) / length)
        nose = math.exp(-max(d, 0.0) / (length * 0.22))
        return tail * nose

    def _prepare_perimeter(self, f: LightFrame) -> None:
        lut = f.lut
        if not lut:
            return
        per = self.perimeter
        if f.lumn:
            intensity_l = f.intensity
            beat_drive = intensity_l * (0.62 + 0.95 * f.pulse + 0.16 * f.level + 0.25 * f.drop) * 1.90 * CURVE_SCALE
            for i in range(per):
                pos = (i + 0.5) / per
                rgb = self._lut_at(lut, pos + f.phase).srgb
                self._col_r[i] = rgb[0] * 255.0
                self._col_g[i] = rgb[1] * 255.0
                self._col_b[i] = rgb[2] * 255.0
                w3 = math.cos(2 * math.pi * 3.0 * (pos + f.travel))
                w6 = math.cos(2 * math.pi * 6.0 * (pos + 1.25 * f.travel) + 0.8)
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
        a_curve = _LUMN_ALPHA_CURVE if self.lumn else _ALPHA_CURVE
        g_curve = _LUMN_GAIN_CURVE if self.lumn else _GAIN_CURVE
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
        a_curve = _LUMN_ALPHA_CURVE_NP if self.lumn else _ALPHA_CURVE_NP
        g_curve = _LUMN_GAIN_CURVE_NP if self.lumn else _GAIN_CURVE_NP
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

    def render_all(self) -> List[Tuple[int, int, int, int, bytes]]:
        """Return ``[(x, y, w, h, premultiplied RGBA), ...]`` for all four strips."""
        out = []
        for s, (x, y, w, h) in enumerate(self.strips):
            out.append((x, y, w, h, self.render(s)))
        return out
