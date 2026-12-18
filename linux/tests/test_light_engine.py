import math
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from beatborder.beat_state import BeatState
from beatborder.color import OKLab, hex_rgb
from beatborder.light_engine import FlashGovernor, LightEngine
from beatborder.light_frame import LightFrame
from beatborder.palette import Region
from beatborder.settings import AnimationMode, ColorStyle, Quality, SettingsData, SettingsStore


class EngineHarness:
    def __init__(self, **overrides):
        import tempfile
        self.tmp = tempfile.TemporaryDirectory()
        self.store = SettingsStore(os.path.join(self.tmp.name, "settings.json"))
        data = SettingsData(**overrides)
        self.store.replace(data)
        self.state = BeatState()
        self.engine = LightEngine(settings_getter=lambda: self.store.current, beat_state=self.state)
        self.t = 100.0

    def close(self):
        self.tmp.cleanup()

    def frame(self, dt=1 / 60):
        self.t += dt
        return self.engine.frame(self.t)

    def kick(self, at=None, strength=0.9):
        at = self.t if at is None else at
        def apply(s):
            s.kicks.add(at, strength)
            s.last_sound_time = at
        self.state.update(apply)


class LightEngineTests(unittest.TestCase):
    def test_lumn_ring_is_60_40(self):
        ring = LightEngine.lumn_ring([OKLab.from_srgb(hex_rgb(0xFF0000)), OKLab.from_srgb(hex_rgb(0x0000FF))])
        self.assertEqual(len(ring), 256)
        p, s = ring[0], ring[128]
        primary_close = sum(1 for c in ring if c.distance(p) < c.distance(s))
        self.assertAlmostEqual(primary_close / len(ring), 0.60, delta=0.04)
        # Pure primary near the wrap, pure secondary at the opposite side.
        self.assertAlmostEqual(ring[0].L, p.L, places=4)
        self.assertAlmostEqual(ring[10].A, p.A, places=4)
        self.assertLess(ring[128].A, p.A - 0.1)

    def test_set_palette_and_album_palette_modes(self):
        h = EngineHarness(mode=AnimationMode.LUMN)
        try:
            h.engine.set_palette([hex_rgb(0xFF0000), hex_rgb(0x00FF00)])
            self.assertEqual(len(h.engine.lut_target), 256)
            # Album regions use the same Lumn ring; in neon mode the full palette ring is built.
            h.engine.set_album_palette([
                Region(OKLab.from_srgb(hex_rgb(0xFF0000)), 0.7),
                Region(OKLab.from_srgb(hex_rgb(0x0000FF)), 0.3),
            ])
            self.assertTrue(h.engine._balances_album_colors)
            h.store.update(mode=AnimationMode.MUSIC_SYNC)
            f = h.frame()
            self.assertFalse(f.lumn)
            self.assertEqual(len(h.engine.lut_target), 256)
        finally:
            h.close()

    def test_palette_crossfade_reaches_target(self):
        h = EngineHarness()
        try:
            h.frame()
            first = [c for c in h.engine.lut_now]
            h.engine.set_palette([hex_rgb(0x00FF00), hex_rgb(0xFF00FF)])
            v = h.engine.lut_version
            for _ in range(90):
                h.frame()
            self.assertGreater(h.engine.lut_version, v)
            self.assertGreater(max(a.distance(b) for a, b in zip(first, h.engine.lut_now)), 0.05)
            self.assertEqual(len(h.engine.lut_now), 256)
        finally:
            h.close()

    def test_beat_creates_pulse_and_decays(self):
        h = EngineHarness(sensitivity=0.8, mode=AnimationMode.MUSIC_SYNC)
        try:
            h.frame()
            h.kick(at=h.t, strength=1.0)
            f1 = h.frame()
            self.assertGreater(f1.pulse, 0.35)
            self.assertEqual(h.engine.wanted_frame_rate, 1000.0)
            for _ in range(30):
                f2 = h.frame()
            self.assertLess(f2.pulse, f1.pulse * 0.6)
        finally:
            h.close()

    def test_lumn_swell_is_soft_and_no_equalizer(self):
        h = EngineHarness(mode=AnimationMode.LUMN, equalizer=True, movingLights=True)
        try:
            h.frame()
            def apply(s):
                s.last_sound_time = h.t
                s.breath = 0.8
                s.level = 0.7
                s.bands = [0.8] * 24
                s.kicks.add(h.t, 1.0)
            h.state.update(apply)
            pulses = []
            for i in range(1, 45):
                f = h.frame()
                pulses.append(f.pulse)
            self.assertLess(pulses[0], 0.35)
            self.assertGreater(max(pulses[:5]), pulses[0])
            self.assertLess(pulses[-1], max(pulses[:5]))
            self.assertTrue(f.lumn)
            self.assertEqual(f.eq_amount, 0.0)
            self.assertLess(f.streaks, 0.4)
        finally:
            h.close()

    def test_constellation_shooting_star_follows_moving_lights(self):
        h = EngineHarness(mode=AnimationMode.CONSTELLATION, equalizer=True, movingLights=True)
        try:
            for _ in range(30):
                f = h.frame()
            self.assertTrue(f.constellation)
            self.assertEqual(f.eq_amount, 0.0)
            self.assertGreater(f.streaks, 0.5)
            h.store.update(movingLights=False)
            for _ in range(90):
                f = h.frame()
            self.assertLess(f.streaks, 0.1)
        finally:
            h.close()

    def test_punch_zero_stops_beat_flashes_but_keeps_music_alive(self):
        h = EngineHarness(sensitivity=0.0)
        try:
            h.frame()
            h.kick()
            max_pulse = 0.0
            for _ in range(20):
                max_pulse = max(max_pulse, h.frame().pulse)
            self.assertLess(max_pulse, 1e-6)
            self.assertTrue(h.engine.hearing_music)
        finally:
            h.close()

    def test_quality_and_idle_frame_rates(self):
        h = EngineHarness(mode=AnimationMode.STILL, quality=Quality.EXTREME)
        try:
            for _ in range(180):
                h.frame()
            self.assertEqual(h.engine.wanted_frame_rate, 0.0)
            h.store.update(mode=AnimationMode.FLOW)
            for i in range(400):
                h.frame()
            self.assertLessEqual(h.engine.wanted_frame_rate, 30.0)
            self.assertGreaterEqual(h.engine.wanted_frame_rate, 0.0)
        finally:
            h.close()

    def test_master_fades_when_disabled(self):
        h = EngineHarness(enabled=True)
        try:
            f = h.frame()
            self.assertGreater(f.intensity, 0.0)
            h.store.update(enabled=False)
            for _ in range(180):
                f = h.frame()
            self.assertLess(h.engine.master, 0.001)
            self.assertEqual(f.intensity, 0.0)
        finally:
            h.close()

    def test_flash_governor_limits_rate(self):
        gov = FlashGovernor()
        transitions = []
        prev_dir = 0
        t = 0.0
        # Try to flash 10 times a second; the governor must limit transitions to <= 7 in any 1 s.
        while t < 2.0:
            phase = int(t * 10) % 2
            f = LightFrame(intensity=1.0, pulse=1.0 if phase else 0.0, level=1.0, streaks=1.0,
                           eq_amount=1.0, eq=[1.0] * 24, lumn=False)
            gov.limit(f, t, 0.5, False, False)
            t += 1 / 120
        ts = sorted(gov.transitions)
        worst = 0
        for i in range(len(ts)):
            j = i
            while j < len(ts) and ts[j] - ts[i] <= 1.0:
                j += 1
            worst = max(worst, j - i)
        self.assertLessEqual(worst, 7)
        self.assertLessEqual(len(ts), 14)

    def test_flash_governor_gentle_is_smoother(self):
        gov = FlashGovernor()
        values = []
        t = 0.0
        base = None
        for i in range(240):
            phase = 1.0 if int(t * 8) % 2 else 0.0
            f = LightFrame(intensity=1.0, pulse=phase, level=0.5, streaks=1.0, eq=[0.5] * 24,
                           eq_amount=0.6, lumn=False)
            gov.limit(f, t, 0.6, False, True)
            v = FlashGovernor.luminance(f)
            values.append(v)
            t += 1 / 120
        self.assertLess(max(values) - min(values), 0.5)

    def test_system_energy_saver_caps_frame_rate(self):
        h = EngineHarness(quality=Quality.NORMAL)
        h.engine._energy_saver_fn = lambda: True
        try:
            h.frame()
            h.kick()
            f = h.frame()
            self.assertLessEqual(h.engine.wanted_frame_rate, 30.0)
        finally:
            h.close()

    def test_master_fades_in_from_zero_at_launch(self):
        h = EngineHarness(enabled=True)
        try:
            self.assertEqual(h.engine.master, 0.0)
            f = h.frame()
            self.assertGreater(f.intensity, 0.0)
            self.assertLess(f.intensity, 0.1 * h.store.current.intensity)
            self.assertEqual(h.engine.wanted_frame_rate, 1000.0)     # fading keeps frames coming
            for _ in range(240):
                f = h.frame()
            self.assertEqual(h.engine.master, 1.0)
            self.assertAlmostEqual(f.intensity, h.store.current.intensity)
        finally:
            h.close()

    def test_pattern_prediction_starts_at_tempo_confidence_0_2(self):
        h = EngineHarness(mode=AnimationMode.MUSIC_SYNC)
        try:
            h.frame()
            calls = []
            h.engine._predict_pattern = lambda limit: calls.append(limit)

            def tempo(confidence):
                def apply(snap):
                    snap.period = 0.5
                    snap.tempo_confidence = confidence
                    snap.last_sound_time = h.t + 1
                h.state.update(apply)

            tempo(0.3)
            h.frame()
            self.assertEqual(len(calls), 1)                  # Mac gate: > 0.2 (was 0.45 here)
            tempo(0.15)
            h.frame()
            self.assertEqual(len(calls), 1)
        finally:
            h.close()

    def test_settled_palette_is_not_rescanned(self):
        h = EngineHarness()
        try:
            for _ in range(5):
                h.frame()
            h.engine.set_palette([hex_rgb(0x00FF00), hex_rgb(0xFF00FF)])
            for _ in range(300):
                h.frame()
            self.assertFalse(h.engine._palette_moving)
            self.assertEqual(h.engine.lut_now, h.engine.lut_target)
            v = h.engine.lut_version
            for _ in range(10):
                h.frame()
            self.assertEqual(h.engine.lut_version, v)
            h.engine.set_palette([hex_rgb(0x0000FF)])
            h.frame()
            self.assertGreater(h.engine.lut_version, v)
        finally:
            h.close()

    def test_lumn_fallback_primary_is_the_macs_p3_violet(self):
        ring = LightEngine.lumn_ring([])
        c = ring[0]
        self.assertAlmostEqual(c.L, 0.62596, places=4)
        self.assertAlmostEqual(c.A, 0.06580, places=4)
        self.assertAlmostEqual(c.B, -0.22012, places=4)

    def test_desktop_reduced_animation_is_gentle_and_still(self):
        h = EngineHarness(mode=AnimationMode.MUSIC_SYNC, sensitivity=1.0)
        h.engine._reduce_motion_fn = lambda: True
        try:
            h.frame()
            travel = h.engine._travel
            h.kick(at=h.t, strength=1.0)
            f = h.frame()
            self.assertLess(f.pulse, 0.5)                    # Reduce Flashing's gentle attack
            for _ in range(30):
                h.frame()
            self.assertEqual(h.engine._travel, travel)       # nothing travels
        finally:
            h.close()


if __name__ == "__main__":
    unittest.main()
