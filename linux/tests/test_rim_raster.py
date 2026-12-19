import math
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from beatborder.color import OKLab, hex_rgb
from beatborder.light_engine import LightEngine
from beatborder.light_frame import LightFrame
from beatborder import rim_raster
from beatborder.rim_raster import NEAR_LEVELS, RimRaster
from beatborder.settings import AnimationMode, Quality

HAS_NUMPY = rim_raster._np is not None


def frame_for(mode, lut, pulse=0.0):
    return LightFrame(
        lut=lut, intensity=0.9, thickness=14.0, phase=0.0, clock_value=1.5,
        pulse=pulse, level=0.4, travel=0.2, accent=0.2, streaks=1.0, drop=0.0,
        eq_amount=0.6 if mode != AnimationMode.LUMN else 0.0,
        eq=[0.5] * 24, quality=Quality.level(Quality.NORMAL), lumn=mode == AnimationMode.LUMN,
        constellation=mode == AnimationMode.CONSTELLATION,
    )


def shader_rim_position(px, py, w, h, blend):
    """Shader.swift's rimPosition, written out directly."""
    P = 2.0 * (w + h)
    dist = (py, w - px, h - py, px)
    s = (px, w + py, w + h + (w - px), 2.0 * w + h + (h - py))
    nearest = min(dist)
    weights = [math.exp(-(d - nearest) / max(blend, 1.0)) for d in dist]
    a = math.atan2(sum(wt * math.sin(v / P * 2 * math.pi) for wt, v in zip(weights, s)),
                   sum(wt * math.cos(v / P * 2 * math.pi) for wt, v in zip(weights, s)))
    a = a / (2 * math.pi) + 1.0
    return a - math.floor(a)


def neon_lut():
    return LightEngine._ring_colors([hex_rgb(0x7F5AF0), hex_rgb(0x2CB1FF), hex_rgb(0xFF6AD5)])


def max_byte_difference(a, b):
    return max(abs(x - y) for x, y in zip(a, b))


class RimRasterTests(unittest.TestCase):
    def test_lumn_is_deeper_than_neon(self):
        a = RimRaster(160, 100, 1.0, 12.0, AnimationMode.LUMN)
        b = RimRaster(160, 100, 1.0, 12.0, AnimationMode.MUSIC_SYNC)
        self.assertGreater(a.depth, b.depth)
        self.assertEqual(len(a.strips), 4)
        for (x, y, w, h) in a.strips:
            self.assertGreaterEqual(x, 0)
            self.assertGreaterEqual(y, 0)
            self.assertLessEqual(x + w, a.W)
            self.assertLessEqual(y + h, a.H)

    def test_render_premultiplied_rgba_and_nonzero(self):
        f = frame_for(AnimationMode.MUSIC_SYNC, neon_lut(), pulse=0.4)
        r = RimRaster(160, 100, 1.0, 12.0, AnimationMode.MUSIC_SYNC)
        r.prepare(f)
        total_nonzero = 0
        for idx, (x, y, w, h) in enumerate(r.strips):
            rgba = r.render(idx)
            self.assertEqual(len(rgba), w * h * 4)
            for off in range(0, len(rgba), 4):
                red, green, blue, alpha = rgba[off], rgba[off + 1], rgba[off + 2], rgba[off + 3]
                self.assertLessEqual(red, alpha)
                self.assertLessEqual(green, alpha)
                self.assertLessEqual(blue, alpha)
                if alpha:
                    total_nonzero += 1
        self.assertGreater(total_nonzero, 500)
        self.assertEqual(r.render(0), r.render(0))

    def test_lumn_60_40_ring_colours_around_edges(self):
        lut = LightEngine.lumn_ring([OKLab.from_srgb(hex_rgb(0xFF0000)), OKLab.from_srgb(hex_rgb(0x0000FF))])
        f = frame_for(AnimationMode.LUMN, lut, pulse=0.3)
        r = RimRaster(160, 100, 1.0, 12.0, AnimationMode.LUMN)
        r.prepare(f)
        # Top strip pixel at the top edge, centre x: perimeter position is in the primary (red) zone.
        top = r.render(0)
        w = r.strips[0][2]
        off = (w // 2) * 4
        self.assertGreater(top[off], top[off + 2])
        # Bottom strip centre is opposite (secondary blue zone).
        bottom = r.render(1)
        b_off = ((r.strips[1][3] - 1) * r.strips[1][2] + r.strips[1][2] // 2) * 4
        self.assertGreater(bottom[b_off + 2], bottom[b_off])

    def test_quality_and_mode_change_look(self):
        lut = LightEngine._ring_colors([hex_rgb(0xFF5E62), hex_rgb(0x00C6FF), hex_rgb(0xFFC371)])

        def brightness(quality):
            f = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=0.2)
            f.quality = quality
            r = RimRaster(80, 60, 0.5, 10.0, AnimationMode.MUSIC_SYNC)
            r.prepare(f)
            data = r.render(0)
            return sum(data[3::4])
        low, normal, extreme = brightness(0), brightness(1), brightness(2)
        self.assertGreater(low, 0)
        self.assertGreater(extreme, 0)
        self.assertNotEqual(low, normal)
        self.assertNotEqual(normal, extreme)

    def test_depth_floor_and_minimum_size(self):
        r = RimRaster(2, 2, 1.0, 60.0, AnimationMode.LUMN)
        self.assertEqual(r.W, 4)
        self.assertEqual(r.H, 4)
        self.assertGreaterEqual(r.depth, 1)
        self.assertLessEqual(r.depth, 2)

    def test_small_multi_strip_dimensions(self):
        lut = LightEngine._ring_colors([hex_rgb(0x00FFA3), hex_rgb(0xDC1FFF)])
        f = frame_for(AnimationMode.FLOW, lut)
        r = RimRaster(120, 80, 1.0, 10.0, AnimationMode.FLOW)
        r.prepare(f)
        all_strips = r.render_all()
        self.assertEqual(len(all_strips), 4)
        for (x, y, w, h, rgba) in all_strips:
            self.assertEqual(len(rgba), w * h * 4)

    # ------------------------------------------------------------------ numpy vs pure Python

    def _compare_paths(self, mode, f, size=(160, 100), thickness=12.0):
        fast = RimRaster(size[0], size[1], 1.0, thickness, mode)
        slow = RimRaster(size[0], size[1], 1.0, thickness, mode)
        slow.use_numpy = False
        fast.prepare(f)
        slow.prepare(f)
        for i in range(4):
            a, b = fast.render(i), slow.render(i)
            self.assertEqual(len(a), len(b))
            self.assertLessEqual(max_byte_difference(a, b), 1, "strip %d" % i)
        return fast, slow

    @unittest.skipUnless(HAS_NUMPY, "numpy is not installed")
    def test_numpy_raster_matches_pure_python(self):
        f = frame_for(AnimationMode.MUSIC_SYNC, neon_lut(), pulse=0.4)
        f.quality = 2
        self._compare_paths(AnimationMode.MUSIC_SYNC, f)
        f.proportional_album_color = True
        self._compare_paths(AnimationMode.MUSIC_SYNC, f)

    @unittest.skipUnless(HAS_NUMPY, "numpy is not installed")
    def test_numpy_dither_matches_pure_python(self):
        f = frame_for(AnimationMode.MUSIC_SYNC, neon_lut(), pulse=0.7)
        f.quality = 0
        self._compare_paths(AnimationMode.MUSIC_SYNC, f)
        lumn = frame_for(AnimationMode.LUMN, LightEngine.lumn_ring([OKLab(0.6, 0.2, 0.05), OKLab(0.5, -0.05, -0.2)]), 0.6)
        lumn.quality = 1
        self._compare_paths(AnimationMode.LUMN, lumn)

    @unittest.skipUnless(HAS_NUMPY, "numpy is not installed")
    def test_constellation_numpy_matches_pure_python_and_streaks_toggle(self):
        f = frame_for(AnimationMode.CONSTELLATION, neon_lut(), pulse=0.5)
        fast, _slow = self._compare_paths(AnimationMode.CONSTELLATION, f, thickness=16.0)
        f.quality = 0
        self._compare_paths(AnimationMode.CONSTELLATION, f, thickness=16.0)
        f.quality = 2
        fast.prepare(f)
        with_shoot = fast.render(0)
        f_off = frame_for(AnimationMode.CONSTELLATION, neon_lut(), pulse=0.5)
        f_off.quality = 2
        f_off.streaks = 0.0
        fast.prepare(f_off)
        self.assertNotEqual(with_shoot, fast.render(0))

    @unittest.skipUnless(HAS_NUMPY, "numpy is not installed")
    def test_layout_without_numpy_matches(self):
        f = frame_for(AnimationMode.MUSIC_SYNC, neon_lut(), pulse=0.9)
        f.quality = 0
        fast = RimRaster(120, 90, 1.0, 14.0, AnimationMode.MUSIC_SYNC)
        saved = rim_raster._np
        rim_raster._np = None
        try:
            slow = RimRaster(120, 90, 1.0, 14.0, AnimationMode.MUSIC_SYNC)
            slow.prepare(f)
            slow_strips = [slow.render(i) for i in range(4)]
        finally:
            rim_raster._np = saved
        fast.prepare(f)
        for i in range(4):
            self.assertLessEqual(max_byte_difference(fast.render(i), slow_strips[i]), 1)

    # ------------------------------------------------------------------- shader parity rules

    def test_rim_position_is_the_shader_circular_mean_everywhere(self):
        r = RimRaster(300, 200, 1.0, 40.0, AnimationMode.LUMN)
        blend = r._blend_rest
        for (px, py) in ((10.5, 3.5), (r.depth + 0.5, 2.5), (r.depth + 6.5, 30.5), (150.5, 40.5),
                         (299.5, 199.5), (5.5, 120.5), (r.depth - 0.5, r.depth - 0.5)):
            expected = shader_rim_position(px, py, r.W, r.H, blend) * r.perimeter
            got = r._rim_index(px, py, blend)
            d = abs(got - int(expected))
            self.assertLessEqual(min(d, r.perimeter - d), 1, (px, py))
        # No seam where the old corner squares ended: neighbours along the top edge stay close.
        row = [r._rim_index(x + 0.5, 20.5, blend) for x in range(r.depth - 8, r.depth + 8)]
        for a, b in zip(row, row[1:]):
            self.assertLessEqual(abs(b - a), 3)

    def test_rim_position_follows_the_beat_swell(self):
        lut = neon_lut()
        r = RimRaster(240, 160, 1.0, 30.0, AnimationMode.MUSIC_SYNC)
        rest = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=0.0)
        rest.level = 0.0
        r.prepare(rest)
        self.assertEqual(r._blend_t, 0.0)
        loud = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=1.0)
        loud.level, loud.drop = 1.0, 1.0
        r.prepare(loud)
        self.assertAlmostEqual(r._blend_t, 1.0)
        # A corner pixel moves to where the shader puts it at the largest swell.
        rows, p0, delta = r._strip_lists(0)
        k = 6 * r.strips[0][2] + 20                      # (20.5, 6.5) in the top strip
        swelled = r._pixel_index(p0[k], delta[k])
        expected = r._rim_index(20.5, 6.5, r._blend_max)
        self.assertLessEqual(abs(swelled - expected), 1)
        self.assertNotEqual(p0[k], swelled)

    def test_neon_beat_wave_has_two_lobes_per_lap(self):
        lut = neon_lut()
        r = RimRaster(200, 120, 1.0, 12.0, AnimationMode.MUSIC_SYNC)
        base = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=0.0)
        base.eq_amount = 0.0
        r.prepare(base)
        quiet = list(r._k_tube)
        beat = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=1.0)
        beat.eq_amount = 0.0
        r.prepare(beat)
        loud = list(r._k_tube)
        per = r.perimeter
        at = lambda t: int(((t % 1.0) * per))
        for t in (beat.travel, beat.travel + 0.5):           # cos((pos - travel) * 4 pi) peaks twice
            self.assertAlmostEqual(loud[at(t)] / quiet[at(t)], 1.28, places=2)
        for t in (beat.travel + 0.25, beat.travel + 0.75):
            self.assertAlmostEqual(loud[at(t)] / quiet[at(t)], 1.028, places=2)

    def test_album_palettes_keep_the_band_colour_under_the_comets(self):
        lut = neon_lut()
        r = RimRaster(200, 120, 1.0, 12.0, AnimationMode.MUSIC_SYNC)
        f = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=0.5)
        f.quality = 2
        f.proportional_album_color = True
        r.prepare(f)
        per = r.perimeter
        head = int(f.travel * per)                         # a comet head sits at f.travel
        band = rim_raster._rgb_at([c.srgb for c in lut], (head + 0.5) / per + f.phase)
        self.assertAlmostEqual(r._col_r[head], band[0] * 255.0, places=3)
        self.assertAlmostEqual(r._col_b[head], band[2] * 255.0, places=3)
        f.proportional_album_color = False
        r.prepare(f)
        self.assertGreater(abs(r._col_r[head] - band[0] * 255.0) + abs(r._col_b[head] - band[2] * 255.0), 2.0)

    def test_engine_marks_album_palettes_proportional(self):
        from beatborder.palette import Region
        engine = LightEngine()
        self.assertFalse(engine.frame(1.0).proportional_album_color)
        engine.set_album_palette([Region(OKLab(0.6, 0.15, 0.05), 0.6), Region(OKLab(0.5, -0.1, -0.15), 0.4)])
        self.assertTrue(engine.frame(1.1).proportional_album_color)

    def test_equalizer_widens_the_near_glow(self):
        lut = neon_lut()
        r = RimRaster(200, 120, 1.0, 20.0, AnimationMode.MUSIC_SYNC)
        f = frame_for(AnimationMode.MUSIC_SYNC, lut)
        f.eq_amount = 1.0
        r.prepare(f)
        stride = r.depth + 1
        self.assertEqual(len(r._near), NEAR_LEVELS * stride)
        th = r.thickness0 * (1 + 0.07 * f.level)
        k = 8
        expected_wide = math.exp(-(k + 0.5) / (th * 0.16 * 1.25))
        self.assertAlmostEqual(r._near[(NEAR_LEVELS - 1) * stride + k], expected_wide, places=6)
        self.assertGreater(r._near[(NEAR_LEVELS - 1) * stride + k], r._near[k])
        # A loud band picks the widest table, a silent one the narrowest.
        f.eq = [1.0] * 24
        r.prepare(f)
        self.assertEqual(r._near_off[0], (NEAR_LEVELS - 1) * stride)
        f.eq = [0.0] * 24
        r.prepare(f)
        self.assertEqual(r._near_off[0], 0)

    def test_comet_blend_uses_the_shader_p3_oklab(self):
        c = (0.8, 0.3, 0.1)
        lab = rim_raster._p3_oklab(c)
        back = rim_raster._from_p3_oklab(lab)
        for x, y in zip(c, back):
            self.assertAlmostEqual(x, y, places=6)
        # White is L = 1 with no chroma in the P3 matrices too.
        w = rim_raster._p3_oklab((1.0, 1.0, 1.0))
        self.assertAlmostEqual(w[0], 1.0, places=4)
        self.assertAlmostEqual(w[1], 0.0, places=4)

    def test_battery_saver_and_balanced_dither(self):
        lut = neon_lut()
        for quality, dithered in ((0, True), (1, True), (2, False)):
            r = RimRaster(160, 100, 1.0, 12.0, AnimationMode.MUSIC_SYNC)
            f = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=0.3)
            f.quality = quality
            r.prepare(f)
            first = r.render(0)
            r.prepare(f)
            second = r.render(0)
            self.assertEqual(first != second, dithered, quality)
            if dithered:
                self.assertLessEqual(max_byte_difference(first, second), 2)
        noise = [rim_raster._dither_noise(x, y, 3) for x in range(40) for y in range(40)]
        self.assertTrue(all(-1.0 <= n <= 1.0 for n in noise))
        self.assertAlmostEqual(sum(noise) / len(noise), 0.0, delta=0.05)
        if HAS_NUMPY:
            np = rim_raster._np
            xs = np.arange(40, dtype=np.uint32).repeat(40)
            ys = np.tile(np.arange(40, dtype=np.uint32), 40)
            fast = rim_raster._np_dither_noise(xs, ys, 3)
            for a, b in zip(fast.tolist(), noise):
                self.assertAlmostEqual(a, b, places=5)

    def test_constellation_follows_the_shader(self):
        ring = [OKLab.from_srgb((0.2, 0.4, 0.8))] * 256
        f = frame_for(AnimationMode.CONSTELLATION, ring, pulse=0.8)
        r = RimRaster(400, 300, 1.0, 40.0, AnimationMode.CONSTELLATION)
        r.prepare(f)
        self.assertTrue(r._stars)
        self.assertTrue(r._links)
        th = r.thickness0 * (1 + 0.32 * f.pulse + 0.07 * f.level)
        clock = f.clock_value
        for (sx, sy, radius, weight, glint_weight, anchor, cr, cg, cb) in r._stars:
            # Stars mix toward white in RGB, and their glint ignores the travelling wave.
            t = 0.52 + 0.30 * anchor
            self.assertAlmostEqual(cr, 0.2 + 0.8 * t, places=4)
            self.assertAlmostEqual(cb, 0.8 + 0.2 * t, places=4)
            pos = r._rim_index(sx, sy, max(th * 0.6, 1.0)) / r.perimeter
            self.assertGreater(glint_weight, 0.0)
            ratio = weight / glint_weight
            self.assertGreaterEqual(ratio, 0.72 - 0.281)
            self.assertLessEqual(ratio, 0.72 + 0.281)
            self.assertGreaterEqual(pos, 0.0)
        for link in r._links:
            self.assertAlmostEqual(link[5], 0.2 + 0.8 * 0.35, places=4)
        # The rim band follows the unswelled thickness.
        self.assertAlmostEqual(r._c_tables["band"], max(1.25, min(5.0, r.thickness0 * 0.028)))
        shoot = r._c_tables["shoot_col"]
        self.assertAlmostEqual(shoot[0], 0.2 + 0.8 * 0.56, places=4)


if __name__ == "__main__":
    unittest.main()
