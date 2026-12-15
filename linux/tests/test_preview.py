import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from beatborder import imageio, preview
from beatborder.color import hex_rgb
from beatborder.settings import AnimationMode


class PreviewTests(unittest.TestCase):
    def test_png_round_trip(self):
        rgb = bytes([255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255])
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "x.png")
            imageio.write_png(path, 2, 2, rgb)
            with open(path, "rb") as f:
                w, h, out = imageio.read_png(f.read())
            self.assertEqual((w, h), (2, 2))
            self.assertEqual(out, rgb)

    def test_panel_render_has_dark_centre_and_lit_edges(self):
        rgb = preview.render_panel(220, 140, AnimationMode.LUMN,
                                   [hex_rgb(0xFF0000), hex_rgb(0x0000FF)])
        self.assertEqual(len(rgb), 220 * 140 * 3)
        def pixel(x, y):
            off = (y * 220 + x) * 3
            return rgb[off], rgb[off + 1], rgb[off + 2]
        centre = pixel(110, 70)
        top_edge = pixel(110, 0)
        self.assertLess(sum(centre), 90)
        self.assertGreater(sum(top_edge), sum(centre))

    def test_contact_sheet(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "sheet.png")
            w, h = preview.render_contact_sheet(path)
            self.assertGreater(w, 1000)
            self.assertGreater(h, 700)
            with open(path, "rb") as f:
                data = f.read()
            rw, rh, rgb = imageio.read_png(data)
            self.assertEqual((rw, rh), (w, h))
            self.assertEqual(len(rgb), w * h * 3)
            self.assertGreater(len(set(rgb)), 20)


if __name__ == "__main__":
    unittest.main()
