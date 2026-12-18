import math
import os
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from beatborder.beat_detector import BeatDetector
from beatborder.beat_state import BeatState

SR = 48000


def synth_kicks(seconds=4.0, bpm=120.0, first=0.25, amp=0.9):
    """Kick-only synthetic song: pitch-swept sine with a short click, like beatbench Synth.swift."""
    n = int(seconds * SR)
    buf = [0.0] * n
    period = 60.0 / bpm
    t0 = first
    truth = []
    while t0 < seconds - 0.45:
        truth.append(t0)
        start = int(round(t0 * SR))
        phase = 0.0
        rng = (int(t0 * 1000) + 7) & 0xFFFFFFFF
        last = 0.0
        length = int(0.4 * SR)
        for i in range(length):
            if start + i >= n:
                break
            t = i / SR
            rng = (rng * 1664525 + 1013904223) & 0xFFFFFFFF
            noise = ((rng >> 11) & 0xFFFFF) / 0x80000 - 1.0
            hp = noise - last
            last = noise
            f = 50 + 110 * math.exp(-t / 0.03)
            phase += 2 * math.pi * f / SR
            env = min(t / 0.001, 1.0) * math.exp(-t / 0.28)
            buf[start + i] += amp * (env * math.sin(phase) + 0.25 * hp * math.exp(-t / 0.003))
        t0 += period
    return buf, truth


def synth_square_bass(seconds=1.0, freq=82.0, bpm=120.0):
    buf = [0.0] * int(seconds * SR)
    period = 60.0 / bpm
    t0 = 0.25
    while t0 < seconds - 0.25:
        start = int(t0 * SR)
        for i in range(int(0.2 * SR)):
            if start + i >= len(buf):
                break
            x = i / SR
            saw = 2 * (x * freq - math.floor(x * freq + 0.5))
            env = min(x / 0.008, 1.0) * (max((0.2 - x) / 0.02, 0.0) if x > 0.18 else 1.0)
            buf[start + i] += 0.35 * saw * env
        t0 += period
    return buf


class BeatDetectorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.state = BeatState()
        cls.detector = BeatDetector(cls.state)
        cls.detector.configure(SR, 512)
        cls.detector.set_latency(0.0285)
        cls.audio, cls.truth = synth_kicks(4.2)
        cls.t0 = 100.0
        cls.detector.process(cls.audio, cls.t0)

    def test_window_and_fft_scale_match_vdsp(self):
        # vDSP_hann_window(.., vDSP_HANN_NORM) peaks at 1.633 and vDSP_fft_zrip doubles the DFT:
        # magnitudes must match the Mac's for the absolute floors to behave the same.
        d = BeatDetector(BeatState())
        n = d.FFT_SIZE
        self.assertAlmostEqual(max(d.window), 2 * 1.6329932, places=5)
        self.assertAlmostEqual(d.window[n // 4], 2 * 0.8164966, places=5)
        d.configure(SR, 512)
        tone = [math.cos(2 * math.pi * 10 * i / n) for i in range(n)]
        d.process(tone * 2, 10.0)
        self.assertAlmostEqual(d.mags[10] / (n / 2), 2 * 0.8164966, delta=0.02)

    def test_detects_kicks_with_accurate_stamps(self):
        snap = self.state.snapshot
        kicks = [(t - self.t0 - 0.0285, s) for t, s in
                 zip(snap.kicks.times, snap.kicks.strengths) if t > self.t0]
        self.assertGreaterEqual(len(kicks), 5)
        matched = 0
        errors = []
        for tr in self.truth:
            best = min(kicks, key=lambda k: abs(k[0] - tr))
            if abs(best[0] - tr) <= 0.045:
                matched += 1
                errors.append(best[0] - tr)
        self.assertGreaterEqual(matched, len(self.truth) - 1)
        self.assertLess(abs(sorted(errors)[len(errors) // 2]), 0.015)
        self.assertTrue(all(0.2 <= s <= 1.0 for _, s in kicks))

    def test_latency_stamps_events_in_the_future(self):
        state_a = BeatState()
        a = BeatDetector(state_a)
        a.configure(SR, 512)
        a.set_latency(0.0)
        a.process(synth_kicks(1.5)[0], 100.0)
        state_b = BeatState()
        b = BeatDetector(state_b)
        b.configure(SR, 512)
        b.set_latency(0.2)
        b.process(synth_kicks(1.5)[0], 100.0)
        ka = [t for t in state_a.snapshot.kicks.times if t > 100]
        kb = [t for t in state_b.snapshot.kicks.times if t > 100]
        self.assertTrue(ka and kb)
        self.assertAlmostEqual((kb[-1] - ka[-1]), 0.2, delta=0.003)

    def test_tempo_lock_120_bpm(self):
        snap = self.state.snapshot
        self.assertGreater(snap.period, 0.25)
        self.assertLess(abs(snap.period - 0.5) / 0.5, 0.05)
        self.assertGreater(snap.tempo_confidence, 0.2)
        self.assertGreater(snap.grid_time, 0.0)

    def test_equalizer_bands_and_sound_time(self):
        state = BeatState()
        det = BeatDetector(state)
        det.configure(SR, 512)
        buf, _ = synth_kicks(1.0)
        det.process(buf[:int(0.60 * SR)], 50.0)
        snap = state.snapshot
        self.assertEqual(len(snap.bands), 24)
        self.assertGreater(max(snap.bands), 0.05)
        self.assertGreater(snap.last_sound_time, 50.4)
        self.assertGreater(snap.level, 0.0)
        self.assertGreaterEqual(snap.power, 0.0)

    def test_silence_gate_emits_nothing(self):
        state = BeatState()
        det = BeatDetector(state)
        det.configure(SR, 512)
        det.process([0.0] * (SR // 2), 10.0)
        snap = state.snapshot
        self.assertEqual(snap.beat_count, 0)
        self.assertTrue(all(v == 0.0 for v in snap.bands))
        self.assertEqual(snap.period, 0.0)

    def test_bass_line_does_not_invent_kicks(self):
        state = BeatState()
        det = BeatDetector(state)
        det.configure(SR, 512)
        # A smooth sustained 55 Hz bass tone has no kick onset and must not invent kicks.
        buf = [0.3 * math.sin(2 * math.pi * 55.0 * i / SR) * (0.6 + 0.4 * math.sin(2 * math.pi * 0.7 * i / SR)) for i in range(2 * SR)]
        det.process(buf, 10.0)
        snap = state.snapshot
        kicks = [t for t in snap.kicks.times if t > 10.0]
        self.assertLessEqual(len(kicks), 1)  # at most one start-up transient

    def test_reset_tempo_forgets_grid(self):
        state = BeatState()
        det = BeatDetector(state)
        det.configure(SR, 512)
        det.process(self.audio, 100.0)
        self.assertGreater(state.snapshot.period, 0.0)
        det.reset_tempo()
        det.process([0.0] * (SR // 2), 105.0)
        self.assertEqual(state.snapshot.period, 0.0)

    def test_hop_256_detects_same_kicks(self):
        state = BeatState()
        det = BeatDetector(state)
        det.configure(SR, 256)
        det.set_latency(0.0285)
        det.process(synth_kicks(2.0)[0], 100.0)
        kicks = [t - 100 - 0.0285 for t in state.snapshot.kicks.times if t > 100]
        self.assertGreaterEqual(len(kicks), 2)
        for k in kicks:
            self.assertLess(min(abs(k - t) for t in synth_kicks(2.0)[1]), 0.045)


if __name__ == "__main__":
    unittest.main()
