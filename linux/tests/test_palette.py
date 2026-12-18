import math
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from beatborder import color
from beatborder.color import OKLab, hex_rgb, hue_gap, to_hex
from beatborder import palette


def blocks(w, h, bg, rects):
    out = bytearray()
    for y in range(h):
        for x in range(w):
            c = bg
            for (x0, y0, x1, y1, col) in rects:
                if x0 <= x < x1 and y0 <= y < y1:
                    c = col
            out.extend(c)
    return bytes(out)


class PaletteTests(unittest.TestCase):
    def setUp(self):
        self.navy = blocks(24, 24, (11, 29, 48), [
            (4, 4, 20, 20, (29, 53, 79)),
            (16, 16, 22, 22, (128, 200, 80)),
        ])
        self.white = blocks(16, 16, (247, 247, 244), [(6, 7, 10, 8, (42, 42, 44))])

    def test_analyse_shares_sum_to_one_and_sorted(self):
        regions = palette.analyse_pixels(24, 24, self.navy)
        self.assertGreaterEqual(len(regions), 2)
        self.assertAlmostEqual(sum(r.share for r in regions), 1.0, places=5)
        self.assertEqual(regions, sorted(regions, key=lambda r: r.share, reverse=True))

    def test_true_neutrals_preserve_pure_white_and_black(self):
        regions = [
            palette.Region(OKLab(0.99, 0.0, 0.0), 0.30, True),
            palette.Region(OKLab(0.01, 0.0, 0.0), 0.25, False),
            palette.Region(OKLab.from_srgb((0.55, 0.20, 0.30)), 0.45, False),
        ]
        out = palette.lights(regions, "trueNeutrals")
        whites = [r for r in out if r.lab.L >= 0.99 and r.lab.chroma <= 1e-5]
        blacks = [r for r in out if r.lab.L <= 0.01 and r.lab.chroma <= 1e-5]
        self.assertEqual(len(whites), 1)
        self.assertEqual(len(blacks), 1)
        self.assertTrue(whites[0].is_white)
        self.assertEqual(to_hex(whites[0].lab.srgb), "#FFFFFF")
        self.assertEqual(to_hex(blacks[0].lab.srgb), "#000000")
        self.assertAlmostEqual(sum(r.share for r in out), 1.0, places=5)
        tm = palette.lights(regions, "trueMatch")
        colored = max(out, key=lambda r: r.share)
        tm_colored = max(tm, key=lambda r: r.share)
        self.assertLess(hue_gap(colored.lab.hue, tm_colored.lab.hue), 1e-4)

    def test_true_neutrals_monochrome_white_and_black_exact(self):
        white = palette.lights(palette.analyse_pixels(16, 16, blocks(16, 16, (255, 255, 255), [])), "trueNeutrals")
        self.assertEqual([to_hex(r.lab.srgb) for r in white], ["#FFFFFF"])
        both = palette.lights(palette.analyse_pixels(
            16, 16, blocks(16, 16, (255, 255, 255), [(8, 0, 16, 16, (0, 0, 0))])), "trueNeutrals")
        self.assertEqual(sorted(to_hex(r.lab.srgb) for r in both), ["#000000", "#FFFFFF"])
        self.assertTrue(all(r.lab.chroma <= 1e-5 for r in both))

    def test_true_match_monochrome_slate(self):
        regions = palette.analyse_pixels(16, 16, self.white)
        out = palette.lights(regions, "trueMatch")
        self.assertTrue(out)
        for r in out:
            self.assertGreaterEqual(r.lab.chroma, 0.034)
            self.assertGreaterEqual(r.lab.L, 0.25)
            self.assertLessEqual(r.lab.L, 0.57)
        # Truly monochrome artwork gets the cool slate hue (4.25 rad).
        self.assertLess(hue_gap(out[0].lab.hue, 4.25), 0.08)

    def test_true_match_keeps_navy_hue(self):
        regions = palette.analyse_pixels(24, 24, self.navy)
        out = palette.lights(regions, "trueMatch")
        raw = OKLab.from_srgb((29, 53, 79))
        self.assertTrue(out)
        self.assertLess(hue_gap(out[0].lab.hue, raw.hue), 0.12)
        self.assertAlmostEqual(sum(r.share for r in out), 1.0, places=5)

    def test_vibrant_monochrome_moonlight_and_companion(self):
        regions = palette.analyse_pixels(16, 16, self.white)
        out = palette.lights(regions, "vibrant")
        self.assertGreaterEqual(len(out), 1)
        # Monochrome Vibrant maps to moonlight-indigo / ice-blue hues (4.55 or 3.95 rad).
        for r in out:
            self.assertTrue(any(hue_gap(r.lab.hue, h) < 0.05 for h in (4.55, 3.95, 4.55 + 0.32, 3.95 + 0.32)))
            self.assertLessEqual(r.lab.L, 0.78 + 1e-4)
            self.assertGreaterEqual(r.lab.L, 0.42 - 1e-4)
        self.assertAlmostEqual(sum(r.share for r in out), 1.0, places=5)

    def test_vibrant_boosts_chroma(self):
        regions = palette.analyse_pixels(24, 24, self.navy)
        tm = palette.lights(regions, "trueMatch")
        vb = palette.lights(regions, "vibrant")
        self.assertGreaterEqual(max(r.lab.chroma for r in vb), max(r.lab.chroma for r in tm) - 0.02)

    def test_accent_palette_white_cover(self):
        regions = [
            palette.Region(OKLab(0.96, 0.0, 0.0), 0.80, True),
            palette.Region(OKLab(0.55, 0.15, 0.05), 0.15, False),
            palette.Region(OKLab(0.60, -0.10, 0.12), 0.05, False),
        ]
        out = palette.accent_palette(regions, True)
        self.assertEqual(len(out), 2)
        self.assertAlmostEqual(sum(r.share for r in out), 1.0, places=5)
        self.assertNotIn(True, [r.is_white for r in out])
        self.assertEqual(palette.accent_palette(regions, False), regions)
        # Not enough chroma -> keep the original palette.
        dull = [palette.Region(OKLab(0.3, 0.01, 0.01), 0.99, False),
                palette.Region(OKLab(0.96, 0, 0), 0.01, True)]
        self.assertEqual(palette.accent_palette(dull, True), dull)

    def test_ring_length_and_smooth_boundaries(self):
        regions = palette.lights(palette.analyse_pixels(24, 24, self.navy), "trueMatch")
        r = palette.ring(regions, 256)
        self.assertEqual(len(r), 256)
        if len(regions) > 1:
            # Neighbouring stops on the rim never jump far in OKLab.
            for i in range(256):
                self.assertLess(r[i].distance(r[(i + 1) % 256]), 0.12)

    def test_blendable_adds_midpoint_for_muddy_hues(self):
        cols = [hex_rgb(0xFF0000), hex_rgb(0x00FFFF)]
        out = palette.blendable(cols, "trueMatch")
        self.assertGreaterEqual(len(out), 3)
        self.assertLessEqual(len(out), 4)
        plain = [hex_rgb(0xFF0000), hex_rgb(0xFFFF00)]
        self.assertEqual(len(palette.blendable(plain, "trueMatch")), 2)

    def test_true_white_and_black_presets_and_helpers(self):
        self.assertEqual([to_hex(c) for c in palette.blendable([hex_rgb(0xFFFFFF), hex_rgb(0x000000)], "trueMatch")],
                         ["#FFFFFF", "#000000"])
        for style in ("trueMatch", "vibrant", "trueNeutrals"):
            self.assertEqual([to_hex(c) for c in palette.blendable(
                [hex_rgb(0xFFFFFF), hex_rgb(0x000000), hex_rgb(0xFF0000)], style)][:2],
                ["#FFFFFF", "#000000"])
            self.assertEqual(to_hex(palette.glowing(hex_rgb(0xFFFFFF), style)), "#FFFFFF")
            self.assertEqual(to_hex(palette.glowing(hex_rgb(0x000000), style)), "#000000")

    def test_glowing_lifts_dark_colours_without_changing_hue(self):
        dark = (0.05, 0.03, 0.08)
        for style, min_l in (("trueMatch", 0.26), ("vibrant", 0.36)):
            out = palette.glowing(dark, style)
            lab = OKLab.from_srgb(out)
            raw = OKLab.from_srgb(dark)
            self.assertGreaterEqual(lab.L, min_l - 0.01)
            self.assertLess(hue_gap(lab.hue, raw.hue), 0.08)

    def test_deterministic(self):
        a = palette.extract_both_pixels(24, 24, self.navy)
        b = palette.extract_both_pixels(24, 24, self.navy)
        self.assertEqual(len(a), 3)
        self.assertEqual([(r.lab, r.share, r.is_white) for r in a[0]],
                         [(r.lab, r.share, r.is_white) for r in b[0]])
        self.assertEqual([(r.lab, r.share, r.is_white) for r in a[2]],
                         [(r.lab, r.share, r.is_white) for r in b[2]])

    def test_transparent_pixels_are_weighted_by_alpha(self):
        # Half the cover is a fully transparent red: like the Mac, it must not count at all.
        rgb = blocks(16, 16, (20, 60, 200), [(0, 0, 8, 16, (255, 0, 0))])
        alpha = bytes((0 if x < 8 else 255) for y in range(16) for x in range(16))
        regions = palette.analyse_pixels(16, 16, rgb, alpha)
        self.assertEqual(len(regions), 1)
        self.assertLess(regions[0].lab.B, -0.1)                     # blue only
        half = bytes((128 if x < 8 else 255) for y in range(16) for x in range(16))
        weighted = palette.analyse_pixels(16, 16, rgb, half)
        red = max(weighted, key=lambda r: r.lab.A)
        self.assertAlmostEqual(red.share, 128 / (128 + 255), delta=0.01)

    def test_large_covers_are_resampled_like_the_mac(self):
        try:
            from PIL import Image
        except Exception:
            self.skipTest("Pillow is not installed")
        import io
        from beatborder.imageio import load_for_palette_rgba
        im = Image.new("RGB", (1024, 768))
        px = im.load()
        for y in range(768):
            for x in range(1024):
                px[x, y] = (255, 255, 255) if (x + y) % 2 else (0, 0, 0)
        buf = io.BytesIO()
        im.save(buf, "PNG")
        w, h, rgb, alpha = load_for_palette_rgba(buf.getvalue())
        self.assertEqual((w, h), (512, 384))
        self.assertIsNone(alpha)
        # Averaged in linear light, a fine black/white checkerboard is mid grey (~188), not a
        # random pick of black or white pixels.
        mid = rgb[(192 * 512 + 256) * 3]
        self.assertTrue(170 <= mid <= 200, mid)

    def test_fallback_palette_hex(self):
        self.assertEqual([to_hex(c) for c in palette.fallback_palette()],
                         ["#7F5AF0", "#2CB1FF", "#FF6AD5"])


if __name__ == "__main__":
    unittest.main()
