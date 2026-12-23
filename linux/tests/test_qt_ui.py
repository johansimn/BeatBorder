"""Offscreen tests for the PyQt6 front end (skipped when PyQt6 is not installed).

Run with QT_QPA_PLATFORM=offscreen (set below) so no desktop session is needed.
"""

import os
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

try:
    from PyQt6.QtCore import Qt
    from PyQt6.QtWidgets import QApplication
    from beatborder.linux import overlay as overlay_mod
    from beatborder.linux import qt_ui
    from beatborder.linux.controller import BeatBorderController
    from beatborder.menu_model import build_menu
    from beatborder.settings import (
        AnimationMode, ColorSource, ColorStyle, Quality, SettingsData, SettingsStore,
    )
    HAVE_QT = True
except Exception:  # pragma: no cover - normal system Python without PyQt6
    HAVE_QT = False


@unittest.skipUnless(HAVE_QT, "PyQt6 is not installed")
class QtFrontEndTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = SettingsStore(os.path.join(self.tmp.name, "settings.json"))
        self.store.replace(SettingsData(
            mode=AnimationMode.MUSIC_SYNC, colorSource=ColorSource.ALBUM,
            colorStyle=ColorStyle.TRUE_MATCH, onboardingDone=True,
        ))
        self.controller = BeatBorderController(store=self.store)

    def tearDown(self):
        self.controller.stop()
        self.app.processEvents()
        self.tmp.cleanup()

    def test_settings_window_binds_controls_and_swatches(self):
        bridge = qt_ui.QtBridge()
        self.controller.add_listener(bridge.changed.emit)
        win = qt_ui.SettingsWindow(self.controller, bridge)
        win.show()
        self.app.processEvents()
        self.assertTrue(win.white_row.isVisibleTo(win))
        self.assertFalse(win.custom_row.isVisibleTo(win))
        self.assertEqual(win.mode.currentData(), AnimationMode.MUSIC_SYNC)
        # Change mode to Tide: moving lights / equalizer disable, thickness label changes.
        win.mode.setCurrentIndex(win.mode.findData(AnimationMode.TIDE))
        self.app.processEvents()
        self.assertEqual(self.store.current.mode, AnimationMode.TIDE)
        self.assertFalse(win.moving.isEnabled())
        self.assertFalse(win.eq.isEnabled())
        self.assertEqual(win.width_row.label.text(), "Thickness")
        # Change mode to Constellation: moving lights enables (shooting star), equalizer stays disabled.
        win.mode.setCurrentIndex(win.mode.findData(AnimationMode.CONSTELLATION))
        self.app.processEvents()
        self.assertTrue(win.moving.isEnabled())
        self.assertFalse(win.eq.isEnabled())
        self.assertEqual(win.width_row.label.text(), "Width")
        # Colors -> Custom shows the two gradient buttons; True Match + Album hides white accents.
        win.color_source.setCurrentIndex(win.color_source.findData(ColorSource.CUSTOM))
        self.app.processEvents()
        self.assertTrue(win.custom_row.isVisibleTo(win))
        self.assertFalse(win.white_row.isVisibleTo(win))
        win.color_style.setCurrentIndex(win.color_style.findData(ColorStyle.VIBRANT))
        self.assertEqual(self.store.current.colorStyle, ColorStyle.VIBRANT)
        # 5 ms buttons round and clamp.
        win._nudge(5)
        self.assertEqual(self.store.current.syncOffset, 5.0)
        win._nudge(-5)
        self.assertEqual(self.store.current.syncOffset, 0.0)
        win.white_accents.setChecked(True)
        self.assertTrue(self.store.current.whiteCoverAccents)
        self.store.update(whiteCoverAccents=False)
        win.refresh()
        self.assertFalse(win.white_accents.isChecked())
        pix = win.grab()
        self.assertFalse(pix.isNull())
        self.assertEqual((pix.width(), pix.height()), (480, 640))
        win.close()

    def test_welcome_and_mini_player_render(self):
        done = []
        welcome = qt_ui.WelcomeWindow(self.controller, lambda: done.append(True))
        welcome.show()
        self.app.processEvents()
        pix = welcome.grab()
        self.assertEqual((pix.width(), pix.height()), (520, 560))
        welcome._check_audio(welcome.step2)
        self.assertTrue(welcome.step2.text())
        welcome.finish()
        self.assertTrue(done)
        self.assertTrue(self.store.current.onboardingDone)
        mini = qt_ui.MiniPlayer(self.controller)
        mini.show()
        self.app.processEvents()
        self.assertIn("Nothing playing", mini.title.text())
        self.assertEqual(mini.width(), 320)
        self.assertEqual(mini.height(), 96)
        mini.grab().save(os.path.join(self.tmp.name, "mini.png"))
        mini.close()

    def test_tray_runtime_menu_actions_and_artwork_placeholder(self):
        runtime = qt_ui.BeatBorderQtRuntime(self.controller, self.app)
        try:
            runtime._rebuild_menu()
            flat = []

            def walk(entries):
                for e in entries:
                    flat.append(e)
                    walk(e.children)

            walk(runtime._menu_entries)
            accent = next(e for e in flat if e.label == "Use Accent Colors on White Covers")
            runtime._handle(accent)
            self.assertTrue(self.store.current.whiteCoverAccents)
            later = next(e for e in flat if e.label == "5 ms Later")
            runtime._handle(later)
            self.assertEqual(self.store.current.syncOffset, 5.0)
            earlier = next(e for e in flat if e.label == "5 ms Earlier")
            runtime._handle(earlier)
            self.assertEqual(self.store.current.syncOffset, 0.0)
            self.assertTrue(self.store.current.equalizer)
            runtime._handle(next(e for e in flat if e.action == "settings.toggle" and e.value == "equalizer"))
            self.assertFalse(self.store.current.equalizer)
            # Disabled moving/equalizer entries in Tide still cannot be toggled by the menu handler?
            # The handler is defensive only through UI state; menu_model marks them disabled.
            self.store.update(mode=AnimationMode.TIDE)
            runtime._rebuild_menu()
            tide_entries = []
            walk_l = runtime._menu_entries

            def flat2(entries):
                for e in entries:
                    tide_entries.append(e)
                    flat2(e.children)

            flat2(walk_l)
            self.assertFalse(next(e for e in tide_entries if e.action == "settings.toggle"
                                  and e.value == "movingLights").enabled)
        finally:
            runtime._mini_timer.stop()
            runtime.shutdown()
            runtime.settings_window.close()
            runtime.mini_player.close()
            self.app.processEvents()

    def test_overlay_renders_offscreen_and_follows_settings(self):
        if not QApplication.screens():
            self.skipTest("offscreen QPA exposed no screens")
        overlay = overlay_mod.QtOverlayRenderer(self.controller.engine, self.store)
        overlay.start()
        try:
            self.app.processEvents()
            self.assertGreaterEqual(len(overlay._monitors), 1)
            monitor = overlay._monitors[0]
            self.assertEqual(len(monitor.widgets), 4)
            overlay.wake()
            overlay._tick()
            self.app.processEvents()
            self.assertTrue(overlay._shown)
            # Thickness and mode changes rebuild the rim raster and keep it shown.
            self.store.update(thickness=120.0, mode=AnimationMode.TIDE)
            overlay._tick()
            self.app.processEvents()
            self.assertAlmostEqual(overlay._monitors[0].raster.laid_out_thickness, 120.0)
            self.assertTrue(overlay._monitors[0].raster.tide)
            # Turning the light off fades out, then hides the overlay windows.
            self.store.update(enabled=False)
            for _ in range(80):
                overlay._tick()
                time.sleep(0.01)
            self.app.processEvents()
            self.assertFalse(overlay._shown)
        finally:
            overlay.stop()
            self.app.processEvents()

    def test_qt_ui_runtime_does_not_require_playerctl(self):
        # The diagnostics and tray menu must work even when MPRIS or parec is missing.
        from beatborder import app
        self.assertEqual(app.main(["--diagnostics"]), 0)


if __name__ == "__main__":
    unittest.main()
