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
    from unittest import mock
    from PyQt6.QtCore import Qt
    from PyQt6.QtGui import QColor
    from PyQt6.QtWidgets import QApplication, QLabel, QWidgetAction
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

    def test_settings_window_matches_the_mac_form(self):
        bridge = qt_ui.QtBridge()
        self.controller.add_listener(bridge.changed.emit)
        win = qt_ui.SettingsWindow(self.controller, bridge)
        win.show()
        self.app.processEvents()
        self.assertEqual(win.windowTitle(), "BeatBorder Settings")
        self.assertEqual((win.width(), win.height()), (480, 720))
        self.assertEqual(win.minimumHeight(), 500)
        self.assertEqual(win.maximumWidth(), 480)
        headers = [l.text() for l in win.scroll.widget().findChildren(QLabel)
                   if l.font().bold() and l.text() in ("General", "Light", "Performance", "Theme", "Beat",
                                                       "Displays", "Updates", "Accessibility")]
        self.assertEqual(headers, ["General", "Light", "Performance", "Theme", "Beat", "Displays",
                                   "Updates", "Accessibility"])
        self.assertTrue(win.white_row.isVisibleTo(win))
        self.assertFalse(win.custom_row.isVisibleTo(win))
        self.assertEqual(win.mode.currentData(), AnimationMode.MUSIC_SYNC)
        self.assertEqual(win.style_caption.label.text(), ColorStyle.subtitle(ColorStyle.TRUE_MATCH))
        # Lumn: moving lights and equalizer disable, Width becomes Thickness.
        win.mode.setCurrentIndex(win.mode.findData(AnimationMode.LUMN))
        self.app.processEvents()
        self.assertEqual(self.store.current.mode, AnimationMode.LUMN)
        self.assertFalse(win.moving.isEnabled())
        self.assertFalse(win.eq.isEnabled())
        self.assertEqual(win.width_row.label.text(), "Thickness")
        self.assertEqual(win.eq_row.toolTip(), "Used by the neon modes.")
        # Constellation: moving lights (the shooting star) on, equalizer still off.
        win.mode.setCurrentIndex(win.mode.findData(AnimationMode.CONSTELLATION))
        self.app.processEvents()
        self.assertTrue(win.moving.isEnabled())
        self.assertFalse(win.eq.isEnabled())
        self.assertEqual(win.width_row.label.text(), "Width")
        self.assertEqual(win.moving_row.toolTip(), "Show a shooting star along the rim.")
        # Custom colours show the two colour wells; white-cover accents need Album + True Match.
        win.color_source.setCurrentIndex(win.color_source.findData(ColorSource.CUSTOM))
        self.app.processEvents()
        self.assertTrue(win.custom_row.isVisibleTo(win))
        self.assertTrue(win.custom_row_b.isVisibleTo(win))
        self.assertFalse(win.white_row.isVisibleTo(win))
        win.color_style.changed.emit(ColorStyle.VIBRANT)
        self.assertEqual(self.store.current.colorStyle, ColorStyle.VIBRANT)
        # Sliders write through with the Mac's value labels.
        qt_ui._slider_set(win.glow_row.slider, 1.5)
        win.glow_row._changed(0)
        self.assertAlmostEqual(self.store.current.intensity, 1.5)
        self.assertEqual(win.glow_row.value_label.text(), "100 %")
        # 5 ms buttons snap, step and disable at the ends; Reset only when there's an offset.
        self.app.processEvents()
        self.assertFalse(win.reset_btn.isEnabled())
        win.later_btn.click()
        self.app.processEvents()
        self.assertEqual(self.store.current.syncOffset, 5.0)
        self.assertTrue(win.reset_btn.isEnabled())
        self.assertEqual(win.timing_row.value_label.text(), "5 ms later")
        self.store.update(syncOffset=300.0)
        self.app.processEvents()
        self.assertFalse(win.later_btn.isEnabled())
        self.store.update(syncOffset=-100.0)
        self.app.processEvents()
        self.assertFalse(win.earlier_btn.isEnabled())
        win.reset_btn.click()
        self.assertEqual(self.store.current.syncOffset, 0.0)
        # Unavailable on Linux: kept, but disabled and explained.
        self.assertFalse(win.capture_row.isEnabled())
        self.assertIn("Not available on Linux", win.capture_note.label.text())
        self.assertFalse(win.hdr_row.isEnabled())
        self.assertFalse(win.dock_row.isEnabled())
        self.assertEqual(win.beat_status.label.text(), self.controller.settings_status_text())
        self.store.update(mode=AnimationMode.STILL)
        self.app.processEvents()
        self.assertEqual(win.beat_status.label.text(), "Off (choose Music Sync, Constellation or Lumn)")
        # The GitHub star prompt goes away for good with Dismiss.
        self.assertTrue(win.star_box.isVisibleTo(win))
        win.star_dismiss.click()
        self.app.processEvents()
        self.assertTrue(self.store.current.hideStarPrompt)
        self.assertFalse(win.star_box.isVisibleTo(win))
        win.white_accents.setChecked(True)
        self.assertTrue(self.store.current.whiteCoverAccents)
        pix = win.grab()
        self.assertFalse(pix.isNull())
        win.close()

    def test_welcome_follows_the_mac_steps(self):
        done = []
        self.store.update(onboardingDone=False, mode=AnimationMode.FLOW)
        welcome = qt_ui.WelcomeWindow(self.controller, lambda: done.append(True))
        welcome.show()
        self.app.processEvents()
        pix = welcome.grab()
        self.assertEqual((pix.width(), pix.height()), (520, 560))
        self.assertEqual(welcome.step1.title.text(), "See what's playing")
        self.assertEqual(welcome.step2.title.text(), "Move with the beat")
        self.assertTrue(welcome.step1.button.isVisibleTo(welcome))
        with mock.patch.object(self.controller.audio, "_ensure_thread"):
            welcome.allow_audio()
        self.assertEqual(self.store.current.mode, AnimationMode.MUSIC_SYNC)
        self.assertEqual(welcome.step2.step, qt_ui.StepRow.WORKING)
        self.assertEqual(self.controller.audio.status, "waiting")
        welcome.poll()
        self.assertEqual(welcome.step2.step, qt_ui.StepRow.PROBLEM)
        self.assertIn("and the light starts moving.", welcome.step2.problem.text())
        self.controller.audio.state = "listening"
        welcome.poll()
        self.assertEqual(welcome.step2.step, qt_ui.StepRow.DONE)
        self.assertTrue(welcome.step2.allowed.isVisibleTo(welcome))
        welcome.finish()
        self.assertTrue(done)                       # Done only finishes: no Settings window
        self.assertTrue(self.store.current.onboardingDone)

    def test_mini_player_states(self):
        from beatborder.linux import mpris
        mini = qt_ui.MiniPlayer(self.controller)
        player = self.controller.player
        player._installed_cache = {"spotify": (time.monotonic() + 1e9, True),
                                   "appleMusic": (time.monotonic() + 1e9, False)}
        mini.refresh()
        mini.show()
        self.app.processEvents()
        self.assertEqual(mini.title.text(), "Spotify isn't open")
        self.assertEqual(mini.artist.text(), "BeatBorder")
        self.assertTrue(mini.open_wrap.isVisibleTo(mini))
        self.assertEqual(mini.open_btn.text(), "Open Spotify")
        self.assertFalse(mini.progress_row.isVisibleTo(mini))
        player.session_player = "spotify"
        player.session_app = "Spotify"
        mini.refresh()
        self.assertEqual(mini.title.text(), "Nothing playing")
        self.assertFalse(mini.open_wrap.isVisibleTo(mini))
        player.track = mpris.TrackInfo("spotify", "Spotify", "Midnight City", "M83", is_playing=False,
                                       duration=243.0, position=81.4, player="spotify")
        mini.refresh()
        self.app.processEvents()
        self.assertEqual(mini.title.text(), "Midnight City")
        self.assertTrue(mini.progress_row.isVisibleTo(mini))
        self.assertTrue(mini.controls.isVisibleTo(mini))
        self.assertEqual((mini.elapsed.text(), mini.remaining.text()), ("1:21", "4:03"))
        self.assertEqual(mini.play_btn.kind, "play")
        self.assertEqual(mini.width(), 322)
        self.assertLessEqual(abs(mini.height() - 96), 2)
        mini._hide_player()
        self.assertFalse(self.store.current.miniPlayer)
        mini.grab().save(os.path.join(self.tmp.name, "mini.png"))
        mini.close()

    def test_tray_runtime_menu_matches_the_mac(self):
        runtime = qt_ui.BeatBorderQtRuntime(self.controller, self.app, auto_check=False)
        try:
            runtime._rebuild_menu()
            entries = runtime._menu_entries
            self.assertEqual(runtime.tray.toolTip(),
                             "BeatBorder is on \u2014 click to turn off, right-click for more")
            texts = [a.text() for a in runtime.menu.actions() if not a.isSeparator()]
            self.assertIn("Light On", texts)
            self.assertIn("Animation", texts)
            self.assertIn("Colors", texts)
            self.assertEqual(texts[-3:], ["Check for Updates\u2026", "Settings\u2026", "Quit BeatBorder"])
            glow = [a for a in runtime.menu.actions() if isinstance(a, QWidgetAction)
                    and isinstance(a.defaultWidget(), qt_ui._MenuSlider)]
            self.assertEqual(len(glow), 1)
            slider = glow[0].defaultWidget()
            self.assertEqual(slider.label.text(), "Glow")
            self.assertEqual(slider.value_label.text(), "57 %")
            qt_ui._slider_set(slider.slider, 1.5)
            slider._changed(0)
            self.assertAlmostEqual(self.store.current.intensity, 1.5)
            # Picking a gradient colour switches to Custom Gradient right away, like the Mac.
            colors = next(e for e in entries if e.label == "Colors")
            pick = next(c for c in colors.children if c.action == "color.pick")
            runtime._handle(pick)
            self.assertEqual(self.store.current.colorSource, ColorSource.CUSTOM)
            self.assertEqual(runtime._color_dialog.windowTitle(), "Gradient Start Color")
            runtime._color_dialog.setCurrentColor(QColor(10, 20, 30))
            self.assertEqual(self.store.current.customA, "#0A141E")
            runtime._color_dialog.hide()
            lumn = next(c for c in next(e for e in entries if e.label == "Animation").children
                        if c.value == ("mode", AnimationMode.LUMN))
            runtime._handle(lumn)
            self.assertEqual(self.store.current.mode, AnimationMode.LUMN)
            runtime._handle(next(e for e in entries if e.action == "settings.toggleEnabled"))
            self.assertFalse(self.store.current.enabled)
            self.app.processEvents()
            self.assertEqual(runtime.tray.toolTip(),
                             "BeatBorder is off \u2014 click to turn on, right-click for more")
            runtime.reopen()                       # opening BeatBorder again: light on + Settings
            self.assertTrue(self.store.current.enabled)
            self.assertTrue(runtime.settings_window.isVisible())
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
            self.store.update(thickness=120.0, mode=AnimationMode.LUMN)
            overlay._tick()
            self.app.processEvents()
            self.assertAlmostEqual(overlay._monitors[0].raster.laid_out_thickness, 120.0)
            self.assertTrue(overlay._monitors[0].raster.lumn)
            # Turning the light off fades out, then hides the overlay windows.
            self.store.update(enabled=False)
            deadline = time.monotonic() + 5.0       # the fade takes about 2 s (tau 0.3 s)
            while overlay._shown and time.monotonic() < deadline:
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
