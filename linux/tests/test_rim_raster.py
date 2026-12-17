import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from beatborder.color import OKLab, hex_rgb
from beatborder.light_engine import LightEngine
from beatborder.light_frame import LightFrame
from beatborder import rim_raster
from beatborder.rim_raster import RimRaster
from beatborder.settings import AnimationMode, Quality


def frame_for(mode, lut, pulse=0.0):
    return LightFrame(
        lut=lut, intensity=0.9, thickness=14.0, phase=0.0, clock_value=1.5,
        pulse=pulse, level=0.4, travel=0.2, accent=0.2, streaks=1.0, drop=0.0,
        eq_amount=0.6 if mode != AnimationMode.LUMN else 0.0,
        eq=[0.5] * 24, quality=Quality.level(Quality.NORMAL), lumn=mode == AnimationMode.LUMN,
    )


class RimRasterTests(unittest.TestCase):
    def test_lumn_is_deeper_than_neon(self):
        a = RimRaster(160, 100, 1.0, 12.0, AnimationMode.LUMN)
        b = RimRaster(160, 100, 1.0, 12.0, AnimationMode.MUSIC_SYNC)
        self.assertGreater(a.depth, b.depth)
        self.assertEqual(a.strip_count() if hasattr(a, "strip_count") else len(a.strips), 4)
        for (x, y, w, h) in a.strips:
            self.assertGreaterEqual(x, 0)
            self.assertGreaterEqual(y, 0)
            self.assertLessEqual(x + w, a.W)
            self.assertLessEqual(y + h, a.H)

    def test_render_premultiplied_rgba_and_nonzero(self):
        lut = LightEngine._ring_colors([hex_rgb(0x7F5AF0), hex_rgb(0x2CB1FF), hex_rgb(0xFF6AD5)])
        f = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=0.4)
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
        x = w // 2
        off = x * 4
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

    @unittest.skipUnless(rim_raster._np is not None, "numpy is not installed")
    def test_numpy_raster_matches_pure_python(self):
        lut = LightEngine._ring_colors([hex_rgb(0x7F5AF0), hex_rgb(0x2CB1FF), hex_rgb(0xFF6AD5)])
        f = frame_for(AnimationMode.MUSIC_SYNC, lut, pulse=0.4)
        r = RimRaster(160, 100, 1.0, 12.0, AnimationMode.MUSIC_SYNC)
        r.prepare(f)
        accelerated = [r.render(i) for i in range(4)]
        tables = r._np_tables
        r._np_tables = None
        try:
            pure = [r.render(i) for i in range(4)]
        finally:
            r._np_tables = tables
        self.assertEqual(accelerated, pure)

    def test_small_multi_strip_dimensions(self):
        lut = LightEngine._ring_colors([hex_rgb(0x00FFA3), hex_rgb(0xDC1FFF)])
        f = frame_for(AnimationMode.FLOW, lut)
        r = RimRaster(120, 80, 1.0, 10.0, AnimationMode.FLOW)
        r.prepare(f)
        all_strips = r.render_all()
        self.assertEqual(len(all_strips), 4)
        for (x, y, w, h, rgba) in all_strips:
            self.assertEqual(len(rgba), w * h * 4)

    @unittest.skipUnless(rim_raster._np is not None, "numpy is not installed")
    def test_constellation_numpy_matches_pure_python_and_streaks_toggle(self):
        lut = LightEngine._ring_colors([hex_rgb(0x7F5AF0), hex_rgb(0x2CB1FF), hex_rgb(0xFF6AD5)])
        f = frame_for(AnimationMode.CONSTELLATION, lut, pulse=0.5)
        f.constellation = True
        r = RimRaster(160, 100, 1.0, 16.0, AnimationMode.CONSTELLATION)
        r.prepare(f)
        accel = [r.render(i) for i in range(4)]
        c_np = r._c_rim_np
        r._c_rim_np = None
        try:
            pure = [r.render(i) for i in range(4)]
        finally:
            r._c_rim_np = c_np
        self.assertEqual(accel, pure)
        f_off = frame_for(AnimationMode.CONSTELLATION, lut, pulse=0.5)
        f_off.constellation = True
        f_off.streaks = 0.0
        r.prepare(f_off)
        no_shoot = r.render(0)
        self.assertNotEqual(accel[0], no_shoot)


if __name__ == "__main__":
    unittest.main()
