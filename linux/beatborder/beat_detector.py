"""Realtime kick tracker, a line-for-line port of BeatBorder/Sources/BeatDetector.swift and
windows/src/BeatDetector.cs.

Fed mono samples on the audio thread. Publishes beats, accents, loudness, 24 log-spaced
equalizer bands and a tempo grid into a ``BeatState``. All maths is identical to the Mac/Windows
reference so the Linux light hits at the same moment.
"""

from __future__ import annotations

import math
import threading
from typing import List, Optional, Sequence, Tuple

try:  # Optional acceleration; the pure-Python FFT below is the reference path.
    import numpy as _np
except Exception:  # pragma: no cover - exercised when numpy is absent
    _np = None

from .beat_state import BeatSnapshot, BeatState

TWO_PI = 2.0 * math.pi


def _round_away(x: float) -> int:
    """Math.Round(x, MidpointRounding.AwayFromZero)."""
    return int(math.floor(x + 0.5)) if x >= 0 else int(math.ceil(x - 0.5))


def _clamp(x: float, lo: float, hi: float) -> float:
    return lo if x < lo else hi if x > hi else x


def _finite(x: float) -> bool:
    return math.isfinite(x)


class BeatDetector:
    FFT_SIZE = 2048
    LOG2_N = 11
    BAND_COUNT = 24
    MAX_DELAY_SECONDS = 3.0
    REF_SHARE = 0.22
    K_MAD = 2.24
    FLOOR_SHARE = 0.55
    RATIO_GATE = 1.13
    ACCENT_MAD = 2.64
    ACCENT_FLOOR = 0.49
    REFRACTORY = 0.182
    BLOCK_SIZE = 64

    def __init__(self, beat_state: Optional[BeatState] = None) -> None:
        self.beat_state = beat_state
        n = self.FFT_SIZE
        # vDSP_hann_window(..., vDSP_HANN_NORM) is 0.8165 * (1 - cos), and vDSP_fft_zrip returns
        # twice the DFT: the window carries both factors so magnitudes match the Mac's exactly
        # (they matter against the detector's absolute floors while it warms up).
        self.window = [2.0 * 0.8164966 * (1.0 - math.cos(TWO_PI * i / n)) for i in range(n)]
        self._np_window = _np.asarray(self.window, dtype=_np.float64) if _np is not None else None
        self.tw_cos = [math.cos(-TWO_PI * i / n) for i in range(n // 2)]
        self.tw_sin = [math.sin(-TWO_PI * i / n) for i in range(n // 2)]
        self.bitrev = [0] * n
        for i in range(n):
            r = 0
            for b in range(self.LOG2_N):
                if i & (1 << b):
                    r |= 1 << (self.LOG2_N - 1 - b)
            self.bitrev[i] = r

        self._hop = 512
        self._sample_rate = 48000.0
        self._hop_seconds = 512.0 / 48000.0
        self.ring = [0.0] * n
        self.ring_write = 0
        self.pending = 0
        self.frame = [0.0] * n
        self.re = [0.0] * n
        self.im = [0.0] * n
        self.mags = [0.0] * (n // 2)

        self.prev_kick: List[float] = [0.0] * 64
        self.prev_mid: List[float] = [0.0] * 64
        self.prev_mid_self: List[float] = [0.0] * 64
        self.flux_lag = 1
        self.lag_slot = 0

        self.kick_lo, self.kick_hi = 2, 6
        self.mid_lo, self.mid_hi = 7, 26
        self.high_lo, self.high_hi = 64, 341
        self.full_lo, self.full_hi = 2, 64

        self.history: List[float] = [0.0] * 128
        self.accent_history: List[float] = [0.0] * 128
        self.prev_high: List[float] = [0.0] * 512
        self.high_peak = 1e-6
        self.accent_peak = 1e-6
        self.prev_accent = 0.0
        self.last_accent = -10.0
        self.history_count = 0
        self.history_index = 0
        self.scratch: List[float] = [0.0] * 128

        self.kick_peak = 1e-6
        self.kick_ref = 1e-9
        self.mid_peak = 1e-6
        self.flux_peak = 1e-6
        self.flux_ref = 1e-6
        self.kick_ratio_ref = 4.0
        self.prev_flux = 0.0
        self.last_beat = -10.0
        self.onset_window_end = 0.0
        self.onset_best_energy_share = 0.0
        self.onset_high_flux = 0.0
        self.loud_peak = 1e-4
        self.bass_average = 0.0
        self.breath = 0.0
        self.gate_open = False
        self.silent_since = 0.0
        self.hops_since_open = 10 ** 9

        # Onset timing: low-passed kick energy in 64-sample blocks.
        self.block_energy: List[float] = [0.0] * 128
        self.block_write = 0
        self.block_fill = 0
        self.block_acc = 0.0
        self.lp_b0 = self.lp_b1 = self.lp_b2 = self.lp_a1 = self.lp_a2 = 0.0
        self.lp_x1 = self.lp_x2 = self.lp_y1 = self.lp_y2 = 0.0
        self.detection_lag = 0.016

        self.band_ranges: List[Tuple[int, int]] = [(0, 0)] * self.BAND_COUNT
        self.band_peak: List[float] = [1e-6] * self.BAND_COUNT
        self.band_value: List[float] = [0.0] * self.BAND_COUNT
        self.band_floor: List[float] = [0.06] * self.BAND_COUNT

        self.delay_frames = 1
        self.band_history: List[float] = [0.0] * self.BAND_COUNT
        self.level_history: List[float] = [0.0]
        self.power_history: List[float] = [0.0]
        self.breath_history: List[float] = [0.0]
        self.confidence_history: List[float] = [0.0]
        self.sound_history: List[bool] = [False]
        self.history_write = 0

        self.env: List[float] = [0.0] * 2048
        self.env_length = 560
        self.env_write = 0
        self.env_filled = 0
        self.env_scratch: List[float] = [0.0] * 2048
        self.acf_input: List[float] = [0.0] * 2048
        self.comb_profile: List[float] = [0.0] * 512
        self.acf: List[float] = [0.0] * 512
        self.hops_since_tempo = 0
        self.period = 0.0
        self.confidence = 0.0
        self.grid_time = 0.0
        self.pending_period = 0.0
        self.pending_votes = 0
        self.stable_estimates = 0
        self.off_grid_phase = 0.0
        self.off_grid_run = 0

        self._latency = 0.0
        self._tempo_reset_requested = False
        self._phase_reset_requested = False
        self._flag_lock = threading.Lock()
        self.configure(48000.0, 512)

    # ------------------------------------------------------------------ API

    @property
    def hop_seconds(self) -> float:
        return self._hop_seconds

    def reset_tempo(self) -> None:
        with self._flag_lock:
            self._tempo_reset_requested = True

    def reset_phase(self) -> None:
        with self._flag_lock:
            self._phase_reset_requested = True

    def set_latency(self, seconds: float) -> None:
        self._latency = seconds

    def _take_reset(self, attr: str) -> bool:
        with self._flag_lock:
            value = getattr(self, attr)
            setattr(self, attr, False)
            return value

    def configure(self, rate: float, new_hop: int) -> None:
        self._sample_rate = rate if rate > 0 else 48000.0
        self._hop = new_hop
        self._hop_seconds = self._hop / self._sample_rate
        bin_hz = self._sample_rate / self.FFT_SIZE

        def b(hz: float) -> int:
            return max(1, min(self.FFT_SIZE // 2 - 1, _round_away(hz / bin_hz)))

        self.kick_lo = b(40)
        self.kick_hi = max(b(40) + 1, b(150))
        self.mid_lo = self.kick_hi + 1
        self.mid_hi = max(self.kick_hi + 2, b(600))
        self.high_lo = b(1500)
        self.high_hi = max(b(1500) + 1, b(8000))
        self.full_lo = b(40)
        self.full_hi = max(b(40) + 2, b(1500))
        for i in range(self.BAND_COUNT):
            f0 = 40.0 * (14000.0 / 40.0) ** (i / self.BAND_COUNT)
            f1 = 40.0 * (14000.0 / 40.0) ** ((i + 1) / self.BAND_COUNT)
            lo = b(f0)
            self.band_ranges[i] = (lo, max(lo, b(f1) - 1))
            self.band_peak[i] = 1e-6
            self.band_value[i] = 0.0
            centre = 40.0 * (14000.0 / 40.0) ** ((i + 0.5) / self.BAND_COUNT)
            self.band_floor[i] = 0.06 * min(1.0, 500.0 / centre)

        self.delay_frames = int(math.ceil(self.MAX_DELAY_SECONDS / self._hop_seconds)) + 1
        self.band_history = [0.0] * (self.delay_frames * self.BAND_COUNT)
        self.level_history = [0.0] * self.delay_frames
        self.power_history = [0.0] * self.delay_frames
        self.breath_history = [0.0] * self.delay_frames
        self.confidence_history = [0.0] * self.delay_frames
        self.sound_history = [False] * self.delay_frames
        self.history_write = 0

        env_count = int(math.ceil(6.0 / self._hop_seconds)) + 1
        self.env = [0.0] * env_count
        self.env_scratch = [0.0] * env_count
        self.acf_input = [0.0] * env_count
        self.comb_profile = [0.0] * (int(math.ceil(1.05 / self._hop_seconds)) + 2)
        self.acf = [0.0] * (4 * int(math.ceil(1.0 / self._hop_seconds)) + 8)
        self.bass_average = 0.0
        self.breath = 0.0
        self.loud_peak = 1e-4
        history_length = min(max(int(1.0 / self._hop_seconds), 16), 256)
        self.history = [0.0] * history_length
        self.accent_history = [0.0] * history_length
        self.scratch = [0.0] * history_length
        self.flux_lag = max(1, _round_away(0.0107 * self._sample_rate / self._hop))
        self.lag_slot = 0
        self.prev_high = [0.0] * ((self.high_hi - self.high_lo + 1) * self.flux_lag)
        self.high_peak = 1e-6
        self.accent_peak = 1e-6
        self.prev_accent = 0.0
        self.prev_kick = [0.0] * ((self.kick_hi - self.kick_lo + 1) * self.flux_lag)
        self.prev_mid = [0.0] * ((self.mid_hi - self.mid_lo + 1) * self.flux_lag)
        self.prev_mid_self = [0.0] * ((self.mid_hi - self.mid_lo + 1) * self.flux_lag)
        self.history_count = 0
        self.history_index = 0
        self.ring_write = 0
        self.pending = 0
        self.kick_peak = 1e-6
        self.mid_peak = 1e-6
        self.flux_peak = 1e-6
        self.flux_ref = 1e-6
        self.kick_ref = 1e-9
        self.prev_flux = 0.0
        self.gate_open = False
        self.silent_since = 0.0
        self.hops_since_open = 10 ** 9
        self.env_length = min(int(6.0 / self._hop_seconds), len(self.env))
        self.env_write = 0
        self.env_filled = 0
        self.hops_since_tempo = 0
        self.period = 0.0
        self.confidence = 0.0
        self.grid_time = 0.0
        self.pending_period = 0.0
        self.pending_votes = 0
        self.off_grid_run = 0

        self.block_energy = [0.0] * max(64, int(0.17 * self._sample_rate / self.BLOCK_SIZE))
        self.block_write = 0
        self.block_acc = 0.0
        self.block_fill = 0
        w0 = TWO_PI * 160.0 / self._sample_rate
        alpha = math.sin(w0) / (2.0 * 0.7071)
        a0 = 1.0 + alpha
        self.lp_b0 = (1.0 - math.cos(w0)) / 2.0 / a0
        self.lp_b1 = (1.0 - math.cos(w0)) / a0
        self.lp_b2 = self.lp_b0
        self.lp_a1 = -2.0 * math.cos(w0) / a0
        self.lp_a2 = (1.0 - alpha) / a0
        self.lp_x1 = self.lp_x2 = self.lp_y1 = self.lp_y2 = 0.0
        self.detection_lag = 0.5 * self._hop_seconds + 0.012

    # -------------------------------------------------------------- processing

    def process(self, samples: Sequence[float], buffer_start: float) -> None:
        sr = self._sample_rate
        for i, raw in enumerate(samples):
            x = float(raw) if _finite(float(raw)) else 0.0
            self.ring[self.ring_write] = x
            self.ring_write = (self.ring_write + 1) & (self.FFT_SIZE - 1)

            y = (self.lp_b0 * x + self.lp_b1 * self.lp_x1 + self.lp_b2 * self.lp_x2
                 - self.lp_a1 * self.lp_y1 - self.lp_a2 * self.lp_y2)
            self.lp_x2 = self.lp_x1
            self.lp_x1 = x
            self.lp_y2 = self.lp_y1
            self.lp_y1 = y if (_finite(y) and abs(y) < 1e6) else 0.0
            self.block_acc += self.lp_y1 * self.lp_y1
            self.block_fill += 1
            if self.block_fill == self.BLOCK_SIZE:
                self.block_energy[self.block_write] = self.block_acc
                self.block_write = (self.block_write + 1) % len(self.block_energy)
                self.block_acc = 0.0
                self.block_fill = 0

            self.pending += 1
            if self.pending >= self._hop:
                self.pending = 0
                self._analyse(buffer_start + (i + 1) / sr)

    def _e(self, back: int) -> float:
        n = len(self.block_energy)
        return self.block_energy[(self.block_write - 1 - back + 2 * n) % n]

    def _kick_start(self, time: float) -> float:
        n = len(self.block_energy)
        block_seconds = self.BLOCK_SIZE / self._sample_rate
        lookback = min(int(0.05 / block_seconds), n - 1)
        floor_span = min(int(0.06 / block_seconds), n - lookback - 1)
        peak_back = 0
        peak = 0.0
        for b in range(lookback):
            v = self._e(b)
            if v > peak:
                peak = v
                peak_back = b
        floor = float("inf")
        for b in range(peak_back, peak_back + max(1, floor_span)):
            floor = min(floor, self._e(b))
        fallback = time - self.detection_lag
        if not (peak > 2.5 * floor and peak > 1e-9):
            return fallback
        threshold = floor + 0.1 * (peak - floor)
        bb = peak_back
        k = peak_back + 1
        while k < peak_back + floor_span and k - bb <= 3:
            if self._e(k) > threshold:
                bb = k
            k += 1
        above = self._e(bb)
        below = self._e(bb + 1)
        frac = (threshold - below) / (above - below) if above > below else 0.0
        start = time - (bb + 1) * block_seconds + frac * block_seconds - 0.0015
        if not (start <= time and time - start < 0.08):
            return fallback
        self.detection_lag += 0.1 * ((time - start) - self.detection_lag)
        return start

    def _fft(self) -> None:
        n = self.FFT_SIZE
        re, im = self.re, self.im
        tw_cos, tw_sin = self.tw_cos, self.tw_sin
        size = 2
        while size <= n:
            half = size >> 1
            step = n // size
            for start in range(0, n, size):
                for j in range(half):
                    wr = tw_cos[j * step]
                    wi = tw_sin[j * step]
                    a = start + j
                    b = a + half
                    tr = re[b] * wr - im[b] * wi
                    ti = re[b] * wi + im[b] * wr
                    re[b] = re[a] - tr
                    im[b] = im[a] - ti
                    re[a] += tr
                    im[a] += ti
            size <<= 1

    def _analyse(self, time: float) -> None:
        if self._take_reset("_tempo_reset_requested"):
            self.env_filled = 0
            self.period = 0.0
            self.confidence = 0.0
            self.grid_time = 0.0
            self.pending_votes = 0
            self.off_grid_run = 0
            self.stable_estimates = 0
            self.kick_peak = 1e-6
            self.flux_peak = 1e-6
            self.flux_ref = 1e-6
            self.kick_ref = 1e-9
            self.mid_peak = 1e-6
            self.kick_ratio_ref = 4.0
            self.high_peak = 1e-6
            self.accent_peak = 1e-6
            self.loud_peak = 1e-4
            self.bass_average = 0.0
            self.breath = 0.0
            self.prev_flux = 0.0
            self.prev_accent = 0.0
            self.history_count = 0
            self.history_index = 0
            self.last_beat = -10.0
            self.last_accent = -10.0
            for i in range(self.BAND_COUNT):
                self.band_peak[i] = 1e-6
                self.band_value[i] = 0.0
        if self._take_reset("_phase_reset_requested"):
            self._forget_phase()

        n = self.FFT_SIZE
        tail = n - self.ring_write
        frame = self.frame
        frame[0:tail] = self.ring[self.ring_write:n]
        frame[tail:n] = self.ring[0:self.ring_write]

        hop = self._hop
        sq = 0.0
        for i in range(n - hop, n):
            sq += frame[i] * frame[i]
        rms = math.sqrt(sq / hop)
        db = 20.0 * math.log10(max(rms, 1e-9))
        if self.gate_open and db < -60:
            self.gate_open = False
            self.silent_since = time
        elif not self.gate_open and db > -50:
            self.gate_open = True
            self.hops_since_open = 0
            if self.silent_since > 0 and time - self.silent_since >= 0.25:
                self._forget_phase()
            if self.silent_since == 0 or time - self.silent_since >= 1.0:
                state = self.beat_state
                if state is not None:
                    state.raise_sound_did_start()

        if not self.gate_open:
            self.env[self.env_write] = 0.0
            self.env_write = (self.env_write + 1) % self.env_length
            self.env_filled = min(self.env_filled + 1, self.env_length)
            self.prev_flux = 0.0
            self.prev_accent = 0.0
            self._publish(time, 0.0, 0.0, None, None, False)
            return

        re, im, window, bitrev = self.re, self.im, self.window, self.bitrev
        mags = self.mags
        half = n // 2
        if _np is not None and self._np_window is not None:
            # Same Hann-windowed real FFT as the reference, vectorised for real-time use.
            spectrum = _np.fft.rfft(_np.asarray(frame, dtype=_np.float64) * self._np_window)
            values = _np.abs(spectrum[:half])
            values[0] = abs(spectrum[0].real)
            mags[:] = values.tolist()
        else:
            for i in range(n):
                r = bitrev[i]
                re[r] = frame[i] * window[i]
                im[r] = 0.0
            self._fft()
            for k in range(half):
                r = re[k]
                i = im[k]
                mags[k] = math.sqrt(r * r + i * i)
            mags[0] = abs(re[0])

        dt = self._hop_seconds
        loudest_peak = 1e-6
        for i in range(self.BAND_COUNT):
            lo0, hi0 = self.band_ranges[i]
            total = 0.0
            for k in range(lo0, hi0 + 1):
                total += mags[k]
            e = total / (hi0 - lo0 + 1)
            self.band_peak[i] = max(e, self.band_peak[i] * math.exp(-dt / 3.0))
            if self.band_peak[i] > loudest_peak:
                loudest_peak = self.band_peak[i]
            self.band_value[i] = e
        for i in range(self.BAND_COUNT):
            denom = max(self.band_peak[i], self.band_floor[i] * loudest_peak)
            self.band_value[i] = min(self.band_value[i] / denom, 1.0)

        kick_max = 0.0
        mid_max = 0.0
        bass_energy = 0.0
        full_energy = 0.0
        for k in range(self.kick_lo, self.kick_hi + 1):
            v = mags[k]
            if v > kick_max:
                kick_max = v
            bass_energy += v * v
        for k in range(self.mid_lo, self.mid_hi + 1):
            if mags[k] > mid_max:
                mid_max = mags[k]
        for k in range(self.full_lo, self.full_hi + 1):
            full_energy += mags[k] * mags[k]
        self.kick_peak = max(kick_max, self.kick_peak * math.exp(-dt / 6.0))
        self.mid_peak = max(mid_max, self.mid_peak * math.exp(-dt / 6.0))
        self.kick_ref = max(kick_max, self.kick_ref * math.exp(-dt / 30.0))
        kick_share = bass_energy / max(full_energy, 1e-12)

        kick_count = self.kick_hi - self.kick_lo + 1
        mid_count = self.mid_hi - self.mid_lo + 1
        high_count = self.high_hi - self.high_lo + 1
        kick_base = self.lag_slot * kick_count
        mid_base = self.lag_slot * mid_count
        high_base = self.lag_slot * high_count
        self.lag_slot = (self.lag_slot + 1) % self.flux_lag

        kick_flux = 0.0
        for j, k in enumerate(range(self.kick_lo, self.kick_hi + 1)):
            v = math.log(1.0 + 10.0 * mags[k] / self.kick_peak)
            d = v - self.prev_kick[kick_base + j]
            if d > 0:
                kick_flux += d
            self.prev_kick[kick_base + j] = v
        mid_flux = 0.0
        mid_flux_self = 0.0
        for j, k in enumerate(range(self.mid_lo, self.mid_hi + 1)):
            v = math.log(1.0 + 10.0 * mags[k] / self.kick_peak)
            d = v - self.prev_mid[mid_base + j]
            if d > 0:
                mid_flux += d
            self.prev_mid[mid_base + j] = v
            w = math.log(1.0 + 10.0 * mags[k] / self.mid_peak)
            d2 = w - self.prev_mid_self[mid_base + j]
            if d2 > 0:
                mid_flux_self += d2
            self.prev_mid_self[mid_base + j] = w
        fresh = self.hops_since_open < self.flux_lag
        if self.hops_since_open < 10 ** 9:
            self.hops_since_open += 1
        if fresh:
            kick_flux = 0.0
            mid_flux = 0.0
            mid_flux_self = 0.0
        lo = kick_flux / kick_count
        mid = mid_flux / mid_count
        mid_self = mid_flux_self / mid_count
        flux = kick_flux

        self.flux_peak = max(flux, self.flux_peak * math.exp(-dt / 3.0))
        self.flux_ref = max(flux, self.flux_ref * math.exp(-dt / 10.0))
        self.history[self.history_index] = flux
        self.history_index = (self.history_index + 1) % len(self.history)
        self.history_count = min(self.history_count + 1, len(self.history))
        median, mad = self._median_and_mad(self.history)
        threshold = max(max(median + self.K_MAD * mad, self.FLOOR_SHARE * self.flux_peak),
                        max(self.REF_SHARE * self.flux_ref, 0.02))

        high_max = 0.0
        for k in range(self.high_lo, self.high_hi + 1):
            if mags[k] > high_max:
                high_max = mags[k]
        self.high_peak = max(high_max, self.high_peak * math.exp(-dt / 6.0))
        high_flux = 0.0
        for j, k in enumerate(range(self.high_lo, self.high_hi + 1)):
            v = math.log(1.0 + 10.0 * mags[k] / self.high_peak)
            d = v - self.prev_high[high_base + j]
            if d > 0:
                high_flux += d
            self.prev_high[high_base + j] = v
        high_flux = 0.0 if fresh else high_flux / high_count
        self.accent_peak = max(high_flux, self.accent_peak * math.exp(-dt / 3.0))

        self.env[self.env_write] = (0.5 * flux / max(self.flux_peak, 1e-6)
                                    + 0.5 * high_flux / max(self.accent_peak, 1e-6))
        self.env_write = (self.env_write + 1) % self.env_length
        self.env_filled = min(self.env_filled + 1, self.env_length)
        self.hops_since_tempo += 1
        if self.hops_since_tempo * self._hop >= int(self._sample_rate / 2):
            self.hops_since_tempo = 0
            self._estimate_tempo(time)

        beat: Optional[Tuple[float, float]] = None
        accent: Optional[Tuple[float, float]] = None
        ratio = lo / max(mid_self, 1e-6)
        if flux > threshold and self.prev_flux <= threshold and time - self.last_beat > self.REFRACTORY and self.history_count > 8:
            self.onset_window_end = time + 0.03
            self.onset_best_energy_share = 0.0
            self.onset_high_flux = 0.0
        self.onset_best_energy_share = max(self.onset_best_energy_share, kick_share)
        self.onset_high_flux = max(self.onset_high_flux, high_flux / max(self.accent_peak, 1e-6))
        phase_now = self._phase_on_grid(time)
        on_beat_hint = (self.period > 0 and self.confidence > 0.55
                        and phase_now is not None and abs(phase_now) < 0.14 and flux > 0.65 * self.flux_peak)
        bass_note = (self.onset_best_energy_share > 0.85 and self.onset_high_flux < 0.15
                     and not on_beat_hint)
        has_kick_energy = (kick_max > 0.063 * self.kick_ref and self.onset_best_energy_share > 0.15
                           and not bass_note)
        if (time <= self.onset_window_end and flux > threshold and ratio >= self.RATIO_GATE
                and has_kick_energy):
            self.onset_window_end = 0.0
            k_ratio = lo / max(mid, 1e-6)
            self.kick_ratio_ref += 0.15 * (k_ratio - self.kick_ratio_ref)
            kickness = _clamp(k_ratio / max(self.kick_ratio_ref, 1.8), 0.45, 1.0)
            strength = _clamp(flux / self.flux_peak, 0.35, 1.0) * kickness
            start = self._kick_start(time)
            ph = self._phase_on_grid(start)
            early = self.period == 0 or self.hops_since_open * self._hop_seconds < 8
            if ph is not None and abs(ph) > 0.2:
                if flux < 0.85 * self.flux_peak and self.onset_best_energy_share > 0.8 and (self.confidence > 0.6 or early):
                    accent = (start, strength * 0.6)
                else:
                    beat = (start, strength * 0.8)
                    if flux >= 0.7 * self.flux_peak:
                        gap = abs(ph - self.off_grid_phase)
                        gap = min(gap, 1.0 - gap)
                        self.off_grid_run = self.off_grid_run + 1 if self.off_grid_run > 0 and gap < 0.08 else 1
                        self.off_grid_phase = ph
                        if self.off_grid_run >= 2:
                            self._forget_phase()
                            self._anchor_phase(start)
            elif ph is None and early and flux < 0.85 * self.flux_peak and self.onset_best_energy_share > 0.8:
                accent = (start, strength * 0.6)
            else:
                beat = (start, strength)
                self.off_grid_run = 0
                if ph is not None and abs(ph) < 0.12:
                    self.grid_time += 0.25 * ph * self.period
                elif self.period > 0 and self.grid_time == 0 and strength > 0.45:
                    self._anchor_phase(start)
            self.last_beat = time
            if beat is not None:
                self._add_kick_impulse(beat[0], time)
        self.prev_flux = flux

        self.accent_history[len(self.accent_history) - 1 if self.history_index == 0 else self.history_index - 1] = high_flux
        a_median, a_mad = self._median_and_mad(self.accent_history)
        a_threshold = max(max(a_median + self.ACCENT_MAD * a_mad, self.ACCENT_FLOOR * self.accent_peak), 1e-3)
        if (high_flux > a_threshold and self.prev_accent <= a_threshold
                and time - self.last_accent > 0.09 and self.history_count > 8):
            s = _clamp(high_flux / self.accent_peak, 0.3, 1.0)
            t = time - 0.5 * self._hop_seconds - 0.004
            accent = (accent[0], max(accent[1], s)) if accent is not None else (t, s)
            self.last_accent = time
        self.prev_accent = high_flux

        self.bass_average += (bass_energy - self.bass_average) * (1.0 - math.exp(-dt / 4.0))
        rel = bass_energy / max(self.bass_average, 1e-9)
        target = _clamp((rel - 0.7) / 1.3, 0.0, 1.0)
        tau = 0.02 if target > self.breath else 0.25
        self.breath += (target - self.breath) * (1.0 - math.exp(-dt / tau))

        self.loud_peak = max(rms, self.loud_peak * math.exp(-dt / 5.0))
        level = min(rms / max(self.loud_peak, 1e-5), 1.0)
        self._publish(time, level, rms * rms, beat, accent, True)

    def _add_kick_impulse(self, start: float, time: float) -> None:
        back = (time - start) / self._hop_seconds
        if not (back >= 0 and back + 2 < self.env_filled):
            return
        newest = (self.env_write - 1 + self.env_length) % self.env_length
        whole = int(back)
        frac = back - whole
        i0 = (newest - whole + self.env_length) % self.env_length
        i1 = (i0 - 1 + self.env_length) % self.env_length
        self.env[i0] += 1.0 - frac
        self.env[i1] += frac

    def _forget_phase(self) -> None:
        self.grid_time = 0.0
        self.env_filled = 0
        self.off_grid_run = 0

    def _anchor_phase(self, time: float) -> None:
        self.grid_time = time
        self.off_grid_run = 0

    def _phase_on_grid(self, time: float) -> Optional[float]:
        if not (self.period > 0 and self.confidence > 0.45 and self.grid_time > 0):
            return None
        beats = (time - self.grid_time) / self.period
        return float(beats - _round_away(beats))

    def _estimate_tempo(self, time: float) -> None:
        hop_seconds = self._hop_seconds
        n = self.env_filled
        if n < int(3.0 / hop_seconds):
            return
        start0 = (self.env_write - n + self.env_length) % self.env_length
        for i in range(n):
            self.env_scratch[i] = self.env[(start0 + i) % self.env_length]
        mean = sum(self.env_scratch[:n]) / n

        min_lag = max(2, int(math.floor(60.0 / 200.0 / hop_seconds)))
        max_lag = min(int(math.ceil(60.0 / 60.0 / hop_seconds)), n // 3, len(self.acf) // 2 - 1)
        if max_lag <= min_lag + 2:
            return

        for i in range(n):
            self.env_scratch[i] -= mean
        for i in range(n):
            a = self.env_scratch[max(i - 2, 0)]
            b = self.env_scratch[max(i - 1, 0)]
            c = self.env_scratch[i]
            d = self.env_scratch[min(i + 1, n - 1)]
            e = self.env_scratch[min(i + 2, n - 1)]
            self.acf_input[i] = 0.0625 * a + 0.25 * b + 0.375 * c + 0.25 * d + 0.0625 * e
        energy = sum(self.acf_input[i] * self.acf_input[i] for i in range(n)) / n
        if energy <= 1e-6:
            return
        upper_lag = min(4 * max_lag + 3, len(self.acf) - 1)
        for lag in range(min_lag, upper_lag + 1):
            if lag >= n:
                self.acf[lag] = 0.0
                continue
            v = 0.0
            for i in range(n - lag):
                v += self.acf_input[i + lag] * self.acf_input[i]
            self.acf[lag] = v / (n - lag) / energy

        usable = min(n - n // 4, len(self.acf))

        def r_at(lag: int, spread: int) -> float:
            v = 0.0
            for j in range(max(lag - spread, 0), min(lag + spread, usable - 1) + 1):
                if self.acf[j] > v:
                    v = self.acf[j]
            return v

        w2, w4, sigma = 0.5, 1.0, 0.9
        best = min_lag
        best_score = float("-inf")
        for lag in range(min_lag, max_lag + 1):
            bpm = 60.0 / (lag * hop_seconds)
            octaves = math.log2(bpm / 120.0) / sigma
            prior = math.exp(-0.5 * octaves * octaves)
            score = (self.acf[lag] + w2 * r_at(2 * lag, 1) + w4 * r_at(4 * lag, 2)) * prior
            if score > best_score:
                best_score = score
                best = lag
        lag_f = float(best)
        if min_lag < best < max_lag:
            a = self.acf[best - 1]
            b = self.acf[best]
            c = self.acf[best + 1]
            denom = a - 2 * b + c
            if b >= a and b >= c and denom < -1e-6:
                lag_f += _clamp(0.5 * (a - c) / denom, -0.5, 0.5)
        acf_period = lag_f * hop_seconds
        if not (acf_period > min_lag * hop_seconds * 0.95 and acf_period < max_lag * hop_seconds * 1.05):
            return
        acf_confidence = _clamp(self.acf[best], 0.0, 1.0)

        for i in range(n - 1, 0, -1):
            self.env_scratch[i] = max(self.env_scratch[i] - self.env_scratch[i - 1], 0.0)
        self.env_scratch[0] = 0.0

        best_period = acf_period
        best_offset = 0.0
        best_comb = float("-inf")
        for step in range(-16, 17):
            candidate = acf_period * (1 + step * 0.0025)
            period_hops = candidate / hop_seconds
            span = min(min(_round_away(period_hops), max_lag + 1), len(self.comb_profile))
            if span < 5:
                continue
            beats = max(1, min(12, int((n - 1 - span) / period_hops)))
            for j in range(span):
                total = 0.0
                for k in range(beats):
                    i = n - 1 - j - _round_away(k * period_hops)
                    if i >= 0:
                        total += self.env_scratch[i]
                self.comb_profile[j] = total
            for j in range(span):
                def c_at(o: int) -> float:
                    return self.comb_profile[(j + o + span) % span]
                smoothed = (c_at(-2) + 2 * c_at(-1) + 3 * c_at(0) + 2 * c_at(1) + c_at(2)) / 9.0
                if smoothed > best_comb:
                    best_comb = smoothed
                    best_period = candidate
                    best_offset = float(j)
        new_period = best_period
        if not (0.25 < new_period < 1.05):
            return

        if self.period > 0 and abs(new_period - self.period) / self.period < 0.02:
            self.stable_estimates = min(self.stable_estimates + 1, 12)
        else:
            self.stable_estimates = 0
        agreement = min(0.85, 0.08 * self.stable_estimates) if self.stable_estimates >= 6 else 0.0
        new_confidence = max(acf_confidence, agreement)
        if self.period == 0 or abs(new_period - self.period) / self.period < 0.04:
            self.period = new_period if self.period == 0 else self.period * 0.6 + new_period * 0.4
            self.pending_votes = 0
        elif abs(new_period - self.pending_period) / new_period < 0.04:
            self.pending_votes += 1
            if self.pending_votes >= 2:
                self.period = new_period
                self.grid_time = 0.0
                self.pending_votes = 0
        else:
            self.pending_period = new_period
            self.pending_votes = 1
        self.confidence = self.confidence * 0.6 + new_confidence * 0.4

        observed = time - best_offset * hop_seconds
        if self.grid_time == 0:
            self.grid_time = observed
        else:
            k = _round_away((observed - self.grid_time) / self.period)
            predicted = self.grid_time + k * self.period
            error = observed - predicted
            if error > self.period / 2:
                error -= self.period
            elif error < -self.period / 2:
                error += self.period
            self.grid_time = predicted + 0.2 * error

    def _median_and_mad(self, values: List[float]) -> Tuple[float, float]:
        count = min(self.history_count, len(values))
        if count <= 2:
            return 0.0, 0.0
        scratch = sorted(values[:count])
        median = scratch[count // 2]
        dev = sorted(abs(v - median) for v in scratch)
        return median, dev[count // 2]

    def _publish(self, time: float, level: float, power: float,
                 beat: Optional[Tuple[float, float]], accent: Optional[Tuple[float, float]],
                 sounding: bool) -> None:
        lat = self._latency
        nb = self.BAND_COUNT
        for i in range(nb):
            self.band_history[self.history_write * nb + i] = self.band_value[i] if sounding else 0.0
        self.level_history[self.history_write] = level
        self.power_history[self.history_write] = power
        self.breath_history[self.history_write] = self.breath if sounding else 0.0
        self.confidence_history[self.history_write] = self.confidence
        self.sound_history[self.history_write] = sounding
        back = _clamp(_round_away(lat / self._hop_seconds), 0, self.delay_frames - 1)
        read = (self.history_write - back + self.delay_frames) % self.delay_frames
        self.history_write = (self.history_write + 1) % self.delay_frames
        heard_at = time - back * self._hop_seconds + lat

        state = self.beat_state
        if state is None:
            return

        def apply(s: BeatSnapshot) -> None:
            s.level = self.level_history[read]
            s.power = self.power_history[read]
            s.breath = self.breath_history[read]
            s.tempo_confidence = self.confidence_history[read]
            s.period = self.period
            s.grid_time = self.grid_time + lat if self.grid_time > 0 else 0.0
            base = read * nb
            for i in range(nb):
                s.bands[i] = self.band_history[base + i]
            if self.sound_history[read]:
                s.last_sound_time = heard_at
            if beat is not None:
                s.kicks.add(beat[0] + lat, beat[1])
            if accent is not None:
                s.accents.add(accent[0] + lat, accent[1])

        state.update(apply)
