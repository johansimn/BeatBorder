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
        self.assertEqual([(r.lab, r.share, r.is_white) for r in a[0]],
                         [(r.lab, r.share, r.is_white) for r in b[0]])

    def test_fallback_palette_hex(self):
        self.assertEqual([to_hex(c) for c in palette.fallback_palette()],
                         ["#7F5AF0", "#2CB1FF", "#FF6AD5"])


if __name__ == "__main__":
    unittest.main()
