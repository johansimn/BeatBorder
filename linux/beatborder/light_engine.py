"""Animation state and beat envelope, ported from BeatBorder/Sources/LightEngine.swift and
windows/src/LightEngine.cs.

Times passed to :meth:`LightEngine.frame` are display times (when the frame reaches the glass).
Beats are stamped for when they are heard, so comparing the two puts flashes on the sound.
"""

from __future__ import annotations

import math
import threading
from typing import Callable, List, Optional, Sequence, Tuple

from .beat_state import BeatSnapshot, BeatState
from .color import OKLab, RGB, _clamp, hex_rgb, linear, smoothstep
from .light_frame import LightFrame
from .palette import Region, fallback_palette, ring
from . import settings as settings_module
from .settings import AnimationMode, ColorStyle, FrameRateLimit, Quality, SettingsData

LUT_SIZE = 256


class FlashGovernor:
    """Keeps the light within WCAG 2.3.1: at most three flashes in any one second."""

    def __init__(self) -> None:
        self.transitions: List[float] = []
        self.direction = 0
        self.high = 0.0
        self.low = 0.0
        self.started = False
        self.suppressing = False
        self.recent: List[Tuple[float, float]] = []

    @staticmethod
    def luminance(f: LightFrame, k: float = 1.0, palette_luminance: float = 1.0) -> float:
        if f.constellation:
            # Sparse stars and thin links: estimate the brightest local star cluster.
            star = 0.18 + 0.34 * f.pulse * k + 0.10 * f.level * k + 0.12 * f.drop * k
            v = min(max(star, 0.0), 1.0) * 0.62
            return linear(v) * palette_luminance
        if f.lumn:
            thr = 0.075 * (1 + 0.26 * f.pulse * k + 0.05 * f.level * k + 0.12 * f.drop * k)
            dl = 0.018
            cut = 1.0 - smoothstep(0.86, 1.42, dl / thr)
            thin = math.exp(-dl / (thr * 0.018))
            wash = math.exp(-max(dl - thr * 0.056, 0.0) / (thr * 0.071))
            halo = 0.06 * math.exp(-dl / (thr * 0.35))
            profile = cut * (0.90 * thin + 1.85 * wash + halo)
            drv = 0.62 + 0.95 * f.pulse * k + 0.16 * f.level * k + 0.25 * f.drop * k
            lumn_gain = profile * f.intensity * drv * 1.90
            a = 0.98 * (1.0 - math.exp(-lumn_gain * 1.85))
            v = min(1.0 - math.exp(-lumn_gain * 1.8), a)
            return linear(v) * palette_luminance
        d = 0.3
        beat_swell = 1 + 0.32 * f.pulse * k + 0.07 * f.level * k + 0.14 * f.drop * k
        near = math.exp(-d / (0.16 * beat_swell))
        haze = math.exp(-d / (0.42 * beat_swell))
        bloom = math.exp(-d / (0.7 * beat_swell)) * 0.14
        eq_max = max(f.eq) if f.eq else 0.0
        eq_gain = 1 + (0.3 + 1.4 * eq_max - 1) * f.eq_amount * k
        lw = f.streaks
        beat_wave = 1 + 0.28 * f.pulse * k
        extra = (0.55 * lw + 1.45 * f.pulse * k + 0.35 * f.level * k
                 + 0.85 * f.accent * lw * k + 1.1 * f.drop * k)
        drive = 0.28 + 1.85 * math.tanh(extra * 0.58)
        g = (near * 0.78 * beat_wave * eq_gain + haze * 0.30 + bloom) * f.intensity * drive
        v = 0.95 * (1.0 - math.exp(-g * 1.62))
        return linear(v) * palette_luminance

    @staticmethod
    def _scale(f: LightFrame, cap: float, weight: float) -> None:
        if FlashGovernor.luminance(f, 1.0, weight) <= cap:
            return
        lo, hi = 0.0, 1.0
        for _ in range(12):
            mid = (lo + hi) / 2
            if FlashGovernor.luminance(f, mid, weight) > cap:
                hi = mid
            else:
                lo = mid
        f.pulse *= lo
        f.accent *= lo
        f.drop *= lo
        f.level *= lo
        f.eq_amount *= lo

    def limit(self, f: LightFrame, now: float, lum: float, red: bool, gentle: bool) -> None:
        weight = 1.0 if red else lum
        step = 0.1
        self.transitions = [t for t in self.transitions if now - t < 1.0]
        if gentle:
            self.recent = [r for r in self.recent if now - r[0] < 1.0]
            if self.recent:
                self._scale(f, min(r[1] for r in self.recent) + 0.07, weight)
        b = self.luminance(f, 1.0, weight)
        if gentle:
            self.recent.append((now, b))
        if not self.started:
            self.started = True
            self.high = b
            self.low = b
        if self.direction == 1:
            self.high = max(self.high, b)
            if self.high - b >= step and b < 0.8:
                self.transitions.append(now)
                self.direction = -1
                self.low = b
        elif self.direction == -1:
            self.low = min(self.low, b)
            if self.suppressing and b - self.low < step * 0.95:
                self.suppressing = False
            if b - self.low >= step and self.low < 0.8:
                if self.suppressing or len(self.transitions) + 2 > 7:
                    self.suppressing = True
                    self._scale(f, self.low + step * 0.95, weight)
                else:
                    self.transitions.append(now)
                    self.direction = 1
                    self.high = b
        else:
            self.high = max(self.high, b)
            self.low = min(self.low, b)
            if self.high - self.low >= step and self.low < 0.8:
                self.transitions.append(now)
                if b >= self.high:
                    self.direction = 1
                    self.high = b
                else:
                    self.direction = -1
                    self.low = b


class LightEngine:
    FALLBACK_PALETTE = fallback_palette()
    LUT_SIZE = LUT_SIZE

    def __init__(self, settings_getter: Optional[Callable[[], SettingsData]] = None,
                 beat_state: Optional[BeatState] = None,
                 reduce_motion: Optional[Callable[[], bool]] = None,
                 energy_saver: Optional[Callable[[], bool]] = None) -> None:
        self._settings = settings_getter or (lambda: settings_module.shared.current)
        self._beat_state = beat_state or BeatState()
        self._reduce_motion_fn = reduce_motion or (lambda: False)
        self._energy_saver_fn = energy_saver or (lambda: False)

        self._palette_lock = threading.RLock()
        self._target_colors: List[RGB] = []
        self._album_palette: List[Region] = []
        self._ring_mode = AnimationMode.MUSIC_SYNC
        self._balances_album_colors = False
        self._lut_target: List[OKLab] = []
        self._palette_luminance = 0.6
        self._palette_is_red = False
        self._lut_now: List[OKLab] = []
        self._palette_moving = False
        self.lut_version = 0

        self._last_time = 0.0
        self._phase = 0.0
        self._travel = 0.0
        self._clock = 0.0
        self._color_step = 0.0
        self._color_step_target = 0.0
        self._streaks = 1.0
        self._level = 0.0
        self._master = 0.0          # fades the whole light in at launch, like the Mac
        self._kick = 0.0
        self._tempo = 0.0
        self._eq = [0.0] * 24
        self._eq_slow = [0.0] * 24
        self._eq_amount = 0.0
        self._short_power = 0.0
        self._long_power = 0.0
        self._music_since = -1.0
        self._last_music = -100.0
        self._last_drop = -100.0
        self._drop = 0.0
        self._rest = 1.0
        self._awake_until = 0.0

        self._attack_time = -100.0
        self._attack_strength = 0.0
        self._last_kick_seen = -100.0
        self._kick_strength = 0.7
        self._last_grid_index = float("nan")
        self._grid_hits = 0
        self._grid_hit_count = 0
        self._grid_miss_run = 0
        self._smoothed_pulse = 0.0
        self._predicted_up_to = 0.0
        self._pending_pattern: Optional[float] = None
        self._pattern_misses = 0

        self._flash = FlashGovernor()
        self._beat = BeatSnapshot()
        self._frame = LightFrame()
        self._reduce_motion = False
        self._energy_saver = False
        self._system_checked = -100.0

        self.wanted_frame_rate = 60.0
        self.hearing_music = False

        self.set_palette(self.FALLBACK_PALETTE)
        with self._palette_lock:
            self._lut_now = list(self._lut_target)
            self._palette_moving = False
            self.lut_version = 1

    # -------------------------------------------------------------- properties

    @property
    def master(self) -> float:
        return self._master

    @property
    def lut_now(self) -> List[OKLab]:
        return self._lut_now

    @property
    def lut_target(self) -> List[OKLab]:
        return self._lut_target

    @property
    def palette_luminance(self) -> float:
        return self._palette_luminance

    @property
    def palette_is_red(self) -> bool:
        return self._palette_is_red

    # -------------------------------------------------------------- palette API

    def stay_awake(self, time: float) -> None:
        if time > self._awake_until:
            self._awake_until = time

    def set_palette(self, palette: Sequence[RGB]) -> None:
        p = list(palette)
        if not p:
            p = list(self.FALLBACK_PALETTE)
        p = p[:6]
        mode = self._settings().mode
        with self._palette_lock:
            if not self._balances_album_colors and p == self._target_colors and self._ring_mode == mode:
                return
            self._balances_album_colors = False
            self._album_palette = []
            self._target_colors = p
            self._ring_mode = mode
            self._set_ring(self._current_ring())

    def set_album_palette(self, palette: Sequence[Region]) -> None:
        if not palette:
            return
        mode = self._settings().mode
        with self._palette_lock:
            if self._balances_album_colors and list(palette) == self._album_palette and self._ring_mode == mode:
                return
            self._balances_album_colors = True
            self._album_palette = list(palette)
            self._ring_mode = mode
            self._set_ring(self._current_ring())

    def _current_ring(self) -> List[OKLab]:
        if self._balances_album_colors:
            if self._ring_mode == AnimationMode.LUMN:
                return self.lumn_ring([r.lab for r in self._album_palette])
            return ring(self._album_palette, self.LUT_SIZE)
        if self._ring_mode == AnimationMode.LUMN:
            return self.lumn_ring([OKLab.from_srgb(c) for c in self._target_colors])
        return self._ring_colors(self._target_colors)

    # OKLab(displayP3: (0.5, 0.4, 1)), Lumn's primary when there are no colours at all.
    LUMN_FALLBACK = OKLab(0.6259620005297033, 0.06579912453062092, -0.22012165872495926)

    @staticmethod
    def lumn_ring(labs: Sequence[OKLab]) -> List[OKLab]:
        """Lumn's two-colour gradient: primary 60% / secondary 40%, smooth OKLab transitions."""
        primary = labs[0] if labs else LightEngine.LUMN_FALLBACK
        secondary = labs[1] if len(labs) > 1 else primary
        out: List[OKLab] = []
        for i in range(LUT_SIZE):
            f = i / LUT_SIZE
            d = min(f, 1.0 - f)
            x = _clamp((d - 0.26) / 0.08, 0.0, 1.0)
            out.append(primary.mix(secondary, x * x * (3 - 2 * x)))
        return out

    @staticmethod
    def _ring_colors(colors: Sequence[RGB]) -> List[OKLab]:
        labs = [OKLab.from_srgb(c) for c in colors]
        n = len(labs)
        out: List[OKLab] = []
        for i in range(LUT_SIZE):
            f = i / LUT_SIZE * n
            i0 = int(f) % n
            i1 = (int(f) + 1) % n
            x = _clamp((f - int(f) - 0.25) / 0.5, 0.0, 1.0)
            out.append(labs[i0].mix(labs[i1], x * x * (3 - 2 * x)))
        return out

    def _set_ring(self, lut_ring: List[OKLab]) -> None:
        self._lut_target = lut_ring
        self._palette_moving = True
        lin = [c.linear_rgb for c in lut_ring]
        self._palette_luminance = sum(0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] for c in lin) / max(len(lin), 1)
        self._palette_is_red = any((c[0] / max(c[0] + c[1] + c[2], 1e-4)) >= 0.8 for c in lin)

    # ----------------------------------------------------------------- frame

    def _grid_hit_rate(self) -> float:
        if self._grid_hit_count < 4:
            return 0.0
        return float(bin(self._grid_hits & 0xFF).count("1")) / min(self._grid_hit_count, 8)

    def _record_grid_hit(self, hit: bool) -> None:
        self._grid_hits = ((self._grid_hits << 1) | (1 if hit else 0)) & 0xFF
        self._grid_hit_count += 1
        self._grid_miss_run = 0 if hit else self._grid_miss_run + 1

    def frame(self, now: float) -> LightFrame:
        if self._last_time != 0 and now <= self._last_time:
            return self._frame
        dt = 1.0 / 60 if self._last_time == 0 or now - self._last_time > 0.25 else now - self._last_time
        self._last_time = now

        s = self._settings()
        mode = s.mode
        if now - self._system_checked > 1:
            self._system_checked = now
            self._reduce_motion = bool(self._reduce_motion_fn())
            self._energy_saver = bool(self._energy_saver_fn())
        # The desktop's "reduce animation" preference stands in for both Reduce Motion and Dim
        # Flashing Lights on the Mac: it makes every change gentle and stops the travelling lights.
        gentle = s.reduceFlashing or self._reduce_motion

        if mode != self._ring_mode:
            with self._palette_lock:
                self._ring_mode = mode
                self._set_ring(self._current_ring())

        with self._palette_lock:
            target = self._lut_target
            palette_lum = self._palette_luminance
            palette_red = self._palette_is_red

        # Song-to-song crossfade of the whole rim, stop by stop in OKLab. A settled ring is reused
        # for the rest of a track; during a fade only the stops that still differ are re-mapped.
        colors_moving = False
        with self._palette_lock:
            if self._palette_moving:
                color_rate = 1.0 - math.exp(-dt / 0.3)
                self._palette_moving = False
                if len(self._lut_now) != len(target):
                    self._lut_now = list(self._lut_now[:len(target)]) + list(target[len(self._lut_now):])
                changed = False
                for i in range(len(target)):
                    a = self._lut_now[i]
                    b = target[i]
                    if a == b:
                        continue
                    if abs(a.L - b.L) + abs(a.A - b.A) + abs(a.B - b.B) < 0.002:
                        self._lut_now[i] = b
                    else:
                        self._lut_now[i] = a.mix(b, color_rate)
                        self._palette_moving = True
                    changed = True
                if changed:
                    self.lut_version += 1
            colors_moving = self._palette_moving

        fade_target = 1.0 if s.enabled else 0.0
        self._master += (fade_target - self._master) * (1.0 - math.exp(-dt / 0.3))
        if abs(self._master - fade_target) < 0.001:
            self._master = fade_target

        beat = self._beat_state.snapshot
        self._beat = beat
        if not math.isfinite(beat.level):
            beat.level = 0.0
        if not math.isfinite(beat.breath):
            beat.breath = 0.0
        if not math.isfinite(beat.power):
            beat.power = 0.0
        punch = float(s.sensitivity)
        punch_gain = min(punch / 0.3, 1.0)
        extreme = s.quality == Quality.EXTREME
        lumn = mode == AnimationMode.LUMN
        constellation = mode == AnimationMode.CONSTELLATION
        pulse = 0.0
        accent = 0.0
        target_level = 0.0
        self.hearing_music = AnimationMode.needs_beat(mode) and now - beat.last_sound_time < 1.0
        if not self.hearing_music:
            self._tempo = 0.0

        if self.hearing_music:
            self._last_music = now
            t = now
            ahead = 0.5 * min(dt, 1.0 / 30.0)
            base_decay = (0.085 + 0.045 * punch) if extreme else (0.11 + 0.055 * punch)
            active_period = beat.period if beat.tempo_confidence > 0.45 and beat.period > 0.25 else self._tempo
            decay = (min(base_decay, min(0.24, max(0.08, active_period * 0.32)))
                     if active_period > 0 else base_decay)
            if lumn:
                decay = min(0.26, max(0.12, decay * 1.3))

            grid_ok = beat.tempo_confidence > 0.45 and beat.period > 0.25 and beat.grid_time > 0
            if grid_ok:
                index = math.floor((t + ahead - beat.grid_time) / beat.period)
                g = beat.grid_time + index * beat.period
                if index != self._last_grid_index:
                    if math.isfinite(self._last_grid_index):
                        self._record_grid_hit(beat.kicks.nearest(g - beat.period, 0.07) is not None)
                    self._last_grid_index = index
                    predicting = beat.tempo_confidence > 0.6 and self._grid_hit_rate() >= 0.75 and self._grid_miss_run < 2
                    if predicting and abs(g - self._attack_time) > 0.07:
                        self._attack_time = g
                        self._attack_strength = self._kick_strength
                        self._kick = min(self._kick + 0.38 * self._attack_strength * (0.6 + punch) * punch_gain, 1.2)
                        self._color_step_target += (0.045 + 0.06 * self._attack_strength) * (0.6 + punch) * punch_gain
            else:
                self._grid_hits = 0
                self._grid_hit_count = 0
                self._grid_miss_run = 0
                self._last_grid_index = float("nan")
            if beat.tempo_confidence > 0.2 and beat.period > 0.25 and self._pattern_misses < 2:
                self._predict_pattern(t + ahead)
            if self._pending_pattern is not None and t - self._pending_pattern > 0.12:
                if beat.kicks.nearest(self._pending_pattern, 0.07) is None:
                    self._pattern_misses += 1
                else:
                    self._pattern_misses = 0
                self._pending_pattern = None
            d = beat.latest_beat(t + ahead)
            if d is not None and d[0] > self._last_kick_seen:
                self._last_kick_seen = d[0]
                self._kick_strength += 0.25 * (d[1] - self._kick_strength)
                if self._pattern_misses >= 2 and self._pattern_repeats(d[0]):
                    self._pattern_misses = 0
                if abs(d[0] - self._attack_time) > 0.07 and d[0] > self._attack_time:
                    self._attack_time = d[0]
                    self._attack_strength = d[1]
                    self._kick = min(self._kick + 0.55 * d[1] * (0.6 + punch) * punch_gain, 1.2)
                    self._color_step_target += ((0.05 + 0.08 * d[1]) * (0.6 + punch) * punch_gain
                                               * (1.4 if extreme else 1.0))
            if t + ahead >= self._attack_time and t - self._attack_time < 1:
                since = max(t - self._attack_time, 0.0)
                peak = min((0.62 if extreme else 0.54) + 0.78 * self._attack_strength * (0.65 + 0.55 * punch), 1.0) * punch_gain
                pulse = peak * math.exp(-since / decay)

            self._tempo = beat.period if beat.tempo_confidence > 0.45 and beat.period > 0.25 else 0.0
            if not lumn:
                a = beat.accents.latest(t)
                if a is not None and t - a[0] < 0.6:
                    accent = a[1] * math.exp(-(t - a[0]) / 0.11)
            target_level = 0.5 * beat.breath + 0.5 * beat.level * beat.level

            # Lumn's ambient wash and the Constellation star field do not use the 24-band
            # equalizer; skip those 24 smoothed followers.
            if not lumn and not constellation:
                up = 1.0 - math.exp(-dt / (0.008 if extreme else 0.02))
                down = 1.0 - math.exp(-dt / (0.09 if extreme else 0.14))
                slow = 1.0 - math.exp(-dt / 0.25)
                for i in range(24):
                    v = beat.bands[i] if math.isfinite(beat.bands[i]) else 0.0
                    self._eq_slow[i] += (v - self._eq_slow[i]) * slow
                    if extreme and not gentle:
                        v = min(v + 1.2 * max(v - self._eq_slow[i], 0.0), 1.0)
                    self._eq[i] += (v - self._eq[i]) * (up if v > self._eq[i] else down)

            if self._music_since < 0:
                self._music_since = now
                self._short_power = beat.power
                self._long_power = beat.power
            self._short_power += (beat.power - self._short_power) * (1.0 - math.exp(-dt / 0.4))
            self._long_power += (beat.power - self._long_power) * (1.0 - math.exp(-dt / 6.0))
            rise = 10.0 * math.log10(max(self._short_power, 1e-9) / max(self._long_power, 1e-9))
            if now - self._music_since > 4 and rise > 4 and now - self._last_drop > 8 and not gentle:
                self._drop = 1.0
                self._last_drop = now
        elif mode != AnimationMode.STILL and not self._reduce_motion:
            rate = 0.09 if mode == AnimationMode.IDLE else 0.18
            target_level = (0.5 + 0.5 * math.sin(now * 2 * math.pi * rate)) * 0.5

        resting = AnimationMode.needs_beat(mode) and not self.hearing_music and now - self._last_music > 8
        self._rest += ((1.0 if resting else 0.0) - self._rest) * (1.0 - math.exp(-dt / (0.8 if resting else 0.15)))
        if resting and self._rest > 0.995:
            self._rest = 1.0
        if not resting and self._rest < 0.005:
            self._rest = 0.0
        target_level += (0.22 - target_level) * self._rest
        motion = 1.0 - self._rest

        if not self.hearing_music or lumn or constellation:
            fall = 1.0 - math.exp(-dt / 0.3)
            for i in range(24):
                self._eq[i] -= self._eq[i] * fall
                self._eq_slow[i] -= self._eq_slow[i] * fall
            if lumn or constellation:
                self._eq_amount = 0.0
            if not self.hearing_music:
                self._music_since = -1.0
        self._drop *= math.exp(-dt / 1.2)
        sounding = self.hearing_music and now - beat.last_sound_time < 0.15
        if not lumn and not constellation:
            self._eq_amount += ((1.0 if s.equalizer and sounding else 0.0) - self._eq_amount) * (
                1.0 - math.exp(-dt / (0.5 if sounding else 0.12)))
        if self._eq_amount < 0.001:
            self._eq_amount = 0.0
        self._color_step += (self._color_step_target - self._color_step) * (1.0 - math.exp(-dt / 0.12))
        if self._color_step_target > 1000:
            self._color_step_target -= 1000
            self._color_step -= 1000

        level_tau = 0.03 if target_level > self._level else 0.18
        self._level += (target_level - self._level) * (1.0 - math.exp(-dt / level_tau))
        self._kick *= math.exp(-dt / 0.35)
        if self._kick < 0.001:
            self._kick = 0.0

        speed = 0.0 if self._reduce_motion else (AnimationMode.flow_speed(mode) + self._kick * (0.08 if (lumn or constellation) else 0.15)) * motion
        self._phase = (self._phase + dt * speed) % 1.0
        if lumn or constellation:
            # Lumn has no comets, but its travelling glow lobes use travel. Constellation uses the
            # same travel clock for its shooting star and star-field drift (plus the music clock for
            # twinkle and drift, sped up by kicks).
            travel_speed = 0.0 if self._reduce_motion else (AnimationMode.travel_speed(mode) + self._kick * 0.20 + self._drop * 0.15) * motion
            self._travel = (self._travel + dt * travel_speed) % 1.0
            if constellation:
                star_rate = 0.0 if self._reduce_motion else (0.9 + self._kick * 1.4 + self._drop * 0.5) * motion
                self._clock += dt * star_rate
        else:
            base_travel = (1.0 / self._tempo) / 48.0 if self._tempo > 0 else AnimationMode.travel_speed(mode)
            travel_speed = 0.0 if self._reduce_motion else (base_travel + self._kick * 0.5 + self._drop * 0.5) * motion
            self._travel = (self._travel + dt * travel_speed) % 1.0
            highs = sum(self._eq[16:24]) / 8.0
            flow_rate = ((1.0 / self._tempo) / 0.9 / 2.0) if (extreme and self._tempo > 0) else (1.0 + 1.8 * highs * self._eq_amount)
            if mode != AnimationMode.STILL and not self._reduce_motion:
                self._clock += dt * flow_rate * motion
        streaks_target = 1.0 if (s.movingLights and not lumn) else 0.0
        self._streaks += (streaks_target - self._streaks) * (1.0 - math.exp(-dt / 0.4))

        if gentle:
            a = 1.0 - math.exp(-dt / 0.07)
            self._smoothed_pulse += (pulse - self._smoothed_pulse) * (a if pulse > self._smoothed_pulse else 1.0)
            pulse = self._smoothed_pulse
        elif lumn or constellation:
            # Lumn and Constellation breathe in over ~45 ms so beats swell rather than flash.
            a = 1.0 - math.exp(-dt / 0.045)
            self._smoothed_pulse += (pulse - self._smoothed_pulse) * (a if pulse > self._smoothed_pulse else 1.0)
            pulse = self._smoothed_pulse
        else:
            self._smoothed_pulse = pulse

        f = LightFrame(
            lut=self._lut_now,
            lut_version=self.lut_version,
            intensity=s.intensity * self._master,
            thickness=s.thickness,
            phase=(self._phase + self._color_step) % 1.0,
            clock_value=self._clock % 10000.0,
            pulse=pulse,
            level=self._level,
            travel=self._travel,
            accent=accent,
            streaks=self._streaks,
            drop=self._drop,
            eq_amount=0.0 if (lumn or constellation) else self._eq_amount * (1.0 if extreme else 0.5 + 0.5 * punch),
            eq=list(self._eq),
            quality=Quality.level(s.quality),
            lumn=lumn,
            constellation=constellation,
            proportional_album_color=self._balances_album_colors,
        )
        # Photosensitivity: never more than three flashes a second (WCAG 2.3.1).
        self._flash.limit(f, now, palette_lum, palette_red, gentle)
        self._frame = f

        fading = self._master != fade_target
        # Chosen cap; Infinite leaves it to the display (the overlay paces to the monitor).
        limit_fps = FrameRateLimit.fps(s.frameRateLimit)
        max_rate = 1000.0 if limit_fps is None else limit_fps
        breathing = not self.hearing_music and mode != AnimationMode.STILL and not self._reduce_motion and self._rest < 1
        settling = (self._eq_amount > 0.003 or self._kick > 0.003 or self._drop > 0.01 or f.pulse > 0.003
                    or f.accent > 0.003
                    or (not breathing and abs(self._level - target_level) > 0.003)
                    or abs(self._streaks - (1.0 if s.movingLights and not lumn else 0.0)) > 0.003
                    or abs(self._color_step_target - self._color_step) > 0.001
                    or (0 < self._rest < 1))
        if (self.hearing_music or fading or colors_moving or settling or now < self._awake_until):
            self.wanted_frame_rate = max_rate
        elif self._master == 0 or mode == AnimationMode.STILL or self._reduce_motion or self._rest == 1:
            self.wanted_frame_rate = 0.0
        else:
            self.wanted_frame_rate = min(max_rate, 30.0 if mode == AnimationMode.FLOW else 20.0)
        if self._energy_saver:
            self.wanted_frame_rate = min(self.wanted_frame_rate, 30.0)
        return f

    def _pattern_repeats(self, k: float) -> bool:
        beat = self._beat
        for bars in (4.0, 2.0):
            L = bars * beat.period
            if beat.kicks.nearest(k - L, 0.035) is not None and beat.kicks.nearest(k - 2 * L, 0.035) is not None:
                return True
        return False

    def _predict_pattern(self, limit: float) -> None:
        beat = self._beat
        start = max(self._predicted_up_to, limit - 0.1)
        self._predicted_up_to = limit
        due: Optional[Tuple[float, float]] = None
        for i in range(beat.kicks.capacity):
            k = beat.kicks.times[i]
            if k <= -99:
                continue
            for bars in (4.0, 2.0):
                L = bars * beat.period
                p = k + L
                if not (p > start and p <= limit):
                    continue
                if beat.kicks.nearest(k - L, 0.035) is not None and (due is None or p < due[0]):
                    due = (p, beat.kicks.strengths[i])
        if due is None or not (abs(due[0] - self._attack_time) > 0.07 and due[0] > self._attack_time):
            return
        self._attack_time = due[0]
        self._attack_strength = due[1]
        self._pending_pattern = due[0]
