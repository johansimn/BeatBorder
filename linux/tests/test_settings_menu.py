import json
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from beatborder import applog, color
from beatborder.linux import audio, mpris
from beatborder.linux.controller import BeatBorderController
from beatborder import ui_text
from beatborder.menu_model import (
    build_menu, glow_label, menu_status_text, punch_label, settings_status_text, timing_label, tooltip,
    width_label,
)
from beatborder.settings import (
    AnimationMode, ColorSource, ColorStyle, DisplayScope, FrameRateLimit, MusicSource, Quality,
    RenderResolution, SettingsData, SettingsStore,
)


class SettingsParityTests(unittest.TestCase):
    def test_defaults_match_mac_and_windows(self):
        d = SettingsData()
        self.assertTrue(d.enabled)
        self.assertEqual(d.mode, AnimationMode.MUSIC_SYNC)
        self.assertEqual(d.colorSource, ColorSource.ALBUM)
        self.assertEqual(d.colorStyle, ColorStyle.VIBRANT)
        self.assertFalse(d.whiteCoverAccents)
        self.assertAlmostEqual(d.intensity, 0.85)
        self.assertAlmostEqual(d.thickness, 60.0)
        self.assertAlmostEqual(d.sensitivity, 0.6)
        self.assertEqual(d.displays, DisplayScope.ALL_DISPLAYS)
        self.assertEqual(d.customA, "#FF3CAC")
        self.assertEqual(d.customB, "#2B86C5")
        self.assertFalse(d.miniPlayer)
        self.assertAlmostEqual(d.syncOffset, 0.0)
        self.assertTrue(d.movingLights)
        self.assertTrue(d.equalizer)
        self.assertEqual(d.quality, Quality.EXTREME)
        self.assertEqual(d.frameRateLimit, FrameRateLimit.INFINITE)
        self.assertEqual(d.resolution, RenderResolution.NATIVE)
        self.assertTrue(d.autoCheckUpdates)
        self.assertFalse(d.reduceFlashing)
        self.assertEqual(d.musicSource, MusicSource.AUTOMATIC)

    def test_animation_metadata_matches_swift_and_csharp(self):
        self.assertEqual([AnimationMode.title(m) for m in AnimationMode.ALL],
                         ["Music Sync", "Constellation", "Lumn", "Flow", "Calm", "Still"])
        self.assertEqual(AnimationMode.subtitle(AnimationMode.MUSIC_SYNC), "Pulses with the beat of what's playing")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.CONSTELLATION), "Stars link and twinkle around the rim with the beat")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.LUMN), "Wide, soft album-color wash that swells to the beat")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.FLOW), "Colors drift around the screen")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.IDLE), "Slow, gentle breathing")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.STILL), "A steady glow")
        self.assertTrue(AnimationMode.needs_beat(AnimationMode.MUSIC_SYNC))
        self.assertTrue(AnimationMode.needs_beat(AnimationMode.CONSTELLATION))
        self.assertTrue(AnimationMode.needs_beat(AnimationMode.LUMN))
        self.assertEqual(AnimationMode.travel_speed(AnimationMode.CONSTELLATION), 0.075)
        self.assertEqual(AnimationMode.flow_speed(AnimationMode.CONSTELLATION), 0.018)
        for m in (AnimationMode.FLOW, AnimationMode.IDLE, AnimationMode.STILL):
            self.assertFalse(AnimationMode.needs_beat(m))
        self.assertEqual(AnimationMode.travel_speed(AnimationMode.LUMN), 0.40)
        self.assertEqual(AnimationMode.flow_speed(AnimationMode.LUMN), 0.47)
        self.assertEqual(AnimationMode.travel_speed(AnimationMode.MUSIC_SYNC), 0.045)
        self.assertEqual(AnimationMode.flow_speed(AnimationMode.MUSIC_SYNC), 0.035)

    def test_color_metadata_and_presets(self):
        self.assertEqual([ColorStyle.title(s) for s in ColorStyle.ALL],
                         ["True Match", "Vibrant", "True Whites & Blacks"])
        self.assertEqual(ColorStyle.subtitle(ColorStyle.TRUE_MATCH),
                         "Faithful wide-gamut album colors without white haze")
        self.assertEqual(ColorStyle.subtitle(ColorStyle.VIBRANT),
                         "Vivid, high-chroma color boost across the border")
        self.assertEqual(ColorStyle.subtitle(ColorStyle.TRUE_NEUTRALS),
                         "Faithful album colors with pure white and true black preserved exactly")
        self.assertEqual([ColorSource.title(c) for c in ColorSource.ALL],
                         ["Album Art", "Custom Gradient", "Sunset", "Ocean", "Neon", "Aurora", "Moonlight",
                          "True White", "True Black"])
        self.assertEqual([color.to_hex(c) for c in ColorSource.preset(ColorSource.TRUE_WHITE)], ["#FFFFFF"])
        self.assertEqual([color.to_hex(c) for c in ColorSource.preset(ColorSource.TRUE_BLACK)], ["#000000"])
        self.assertEqual([color.to_hex(c) for c in ColorSource.preset(ColorSource.SUNSET)],
                         ["#FF5E62", "#FF9966", "#FFC371", "#FF4E8A"])
        self.assertEqual([color.to_hex(c) for c in ColorSource.preset(ColorSource.OCEAN)],
                         ["#00C6FF", "#0072FF", "#00F5D4", "#3A86FF"])
        self.assertEqual([color.to_hex(c) for c in ColorSource.preset(ColorSource.NEON)],
                         ["#FF00E5", "#00F0FF", "#7B2FFF", "#FF2E63"])
        self.assertEqual([color.to_hex(c) for c in ColorSource.preset(ColorSource.AURORA)],
                         ["#00FFA3", "#03E1FF", "#DC1FFF", "#00FF6A"])
        self.assertEqual([color.to_hex(c) for c in ColorSource.preset(ColorSource.MONO)],
                         ["#9BB4FF", "#6E8EFF", "#C2D1FF", "#88A5FF"])
        self.assertIsNone(ColorSource.preset(ColorSource.ALBUM))
        self.assertIsNone(ColorSource.preset(ColorSource.CUSTOM))

    def test_quality_and_sources(self):
        self.assertEqual([Quality.title(q) for q in Quality.ALL], ["Battery Saver", "Balanced", "Maximum"])
        self.assertEqual([Quality.frame_rate(q) for q in Quality.ALL], [30.0, 60.0, 120.0])
        self.assertEqual([Quality.analysis_hop(q) for q in Quality.ALL], [512, 256, 128])
        self.assertEqual([Quality.level(q) for q in Quality.ALL], [0, 1, 2])
        self.assertEqual([MusicSource.title(m) for m in MusicSource.ALL], ["Automatic", "Spotify", "Apple Music"])
        self.assertEqual([DisplayScope.title(d) for d in DisplayScope.ALL], ["All Displays", "Main Display Only"])

    def test_settings_store_round_trip_clamps_and_migrates_windows_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "BeatBorder", "settings.json")
            store = SettingsStore(path)
            seen = []
            store.add_listener(lambda s: seen.append(s.mode))
            store.update(mode=AnimationMode.LUMN, intensity=9.0, thickness=1.0, sensitivity=-3.0,
                         syncOffset=999.0, colorStyle="bogus")
            s = store.current
            self.assertEqual(s.mode, AnimationMode.LUMN)
            self.assertEqual(s.intensity, 1.5)
            self.assertEqual(s.thickness, 20.0)
            self.assertEqual(s.sensitivity, 0.0)
            self.assertEqual(s.syncOffset, 300.0)
            self.assertEqual(s.colorStyle, ColorStyle.VIBRANT)
            self.assertEqual(seen, [AnimationMode.LUMN])
            # Reload from disk.
            reloaded = SettingsStore(path).current
            self.assertEqual(reloaded.mode, AnimationMode.LUMN)
            self.assertEqual(reloaded.intensity, 1.5)
            # Windows PascalCase settings.json migration.
            win = os.path.join(tmp, "win.json")
            with open(win, "w", encoding="utf-8") as f:
                json.dump({"Enabled": False, "Mode": "Lumn", "ColorStyle": "TrueMatch",
                           "Thickness": 120.0, "SyncOffset": 200.0, "WhiteCoverAccents": True,
                           "Intensity": 0.4, "Sensitivity": 0.3}, f)
            migrated = SettingsStore(win).current
            self.assertFalse(migrated.enabled)
            self.assertEqual(migrated.mode, AnimationMode.LUMN)
            self.assertEqual(migrated.colorStyle, ColorStyle.TRUE_MATCH)
            self.assertEqual(migrated.thickness, 120.0)
            self.assertEqual(migrated.syncOffset, 200.0)
            self.assertTrue(migrated.whiteCoverAccents)

    def test_parse_and_encode_colours(self):
        self.assertEqual(color.to_hex(color.parse_hex("#FF3CAC")), "#FF3CAC")
        self.assertIsNone(color.parse_hex("nope"))
        # Display P3 custom colours convert like CoreGraphics (in gamut) and gamut-map otherwise.
        self.assertEqual(color.to_hex(color.parse_color("p3:0.2,0.4,0.8")), "#1B68D3")
        self.assertEqual(color.to_hex(color.parse_color("p3:0.9,0.3,0.6")), "#F93B9B")
        red = color.parse_color("p3:1,0,0")
        self.assertGreater(red[0], 0.99)
        self.assertLess(max(red[1], red[2]), 0.25)
        self.assertIsNone(color.parse_color("p3:1,0"))
        self.assertIsNotNone(color.parse_color("p3:0.2,0.4,0.8"))
        lab = color.OKLab.from_srgb((0.5, 0.5, 0.5))
        self.assertAlmostEqual(lab.A, 0.0, places=5)
        self.assertAlmostEqual(lab.B, 0.0, places=5)
        self.assertAlmostEqual(lab.L, 0.5982, places=3)


class MenuParityTests(unittest.TestCase):
    """The tray menu is the Mac's StatusMenu, item for item."""

    @staticmethod
    def labels(entries):
        return ["---" if e.separator else e.label for e in entries]

    def test_menu_structure_matches_mac_status_menu(self):
        s = SettingsData(mode=AnimationMode.LUMN, enabled=True)
        entries = build_menu(s, track_title="Song", track_artist="Artist", has_track=True,
                             is_playing=True, player_running=True, active_app="Spotify",
                             audio_state="listening")
        self.assertEqual(self.labels(entries), [
            "Song", "", "---", "Light On", "Animation", "Colors", "Glow", "---",
            "Beat Sync: listening to Spotify", "---", "Check for Updates\u2026", "Settings\u2026",
            "Quit BeatBorder"])
        self.assertEqual(entries[0].kind, "nowPlaying")
        self.assertEqual(entries[0].subtitle, "Artist")
        self.assertFalse(entries[0].enabled)
        self.assertEqual(entries[1].kind, "controls")
        self.assertTrue(entries[1].value)
        light = entries[3]
        self.assertTrue(light.checked)
        self.assertEqual(light.shortcut, "L")
        self.assertEqual(entries[-2].shortcut, ",")
        self.assertEqual(entries[-1].shortcut, "Q")
        status = entries[8]
        self.assertEqual((status.kind, status.icon, status.enabled), ("status", "waveform", False))
        anim = next(e for e in entries if e.label == "Animation")
        self.assertEqual([c.label for c in anim.children],
                         ["Music Sync", "Constellation", "Lumn", "Flow", "Calm", "Still"])
        self.assertEqual([c.subtitle for c in anim.children], [AnimationMode.subtitle(m) for m in AnimationMode.ALL])
        self.assertTrue(next(c for c in anim.children if c.value[1] == AnimationMode.LUMN).checked)
        colors = next(e for e in entries if e.label == "Colors")
        self.assertEqual(self.labels(colors.children), [
            "True Match", "Vibrant", "True Whites & Blacks", "---", "Album Art", "---", "Custom Gradient",
            "---", "Sunset", "Ocean", "Neon", "Aurora", "Moonlight", "True White", "True Black", "---",
            "Pick Gradient Start Color\u2026", "Pick Gradient End Color\u2026"])
        self.assertEqual([c.subtitle for c in colors.children[:3]],
                         [ColorStyle.subtitle(st) for st in ColorStyle.ALL])
        self.assertEqual([c.swatch for c in colors.children if c.swatch][:3], ["album", "custom", "preset:sunset"])
        glow = next(e for e in entries if e.label == "Glow")
        self.assertEqual((glow.kind, glow.value), ("slider", ("intensity", 0.2, 1.5)))
        self.assertEqual(glow.subtitle, "57 %")
        # Linux-only extras moved to Settings, like the Mac.
        flat = [e.label for e in entries] + [c.label for e in entries for c in e.children]
        for gone in ("More", "Width", "Beat Punch", "Beat Delay", "Start with Linux", "Open Log Folder",
                     "Use Accent Colors on White Covers"):
            self.assertNotIn(gone, flat)

    def test_now_playing_row_without_a_track(self):
        s = SettingsData()
        running = build_menu(s, player_running=True, active_app="Spotify")
        self.assertEqual(running[0].label, "Spotify isn't playing anything")
        self.assertFalse(running[0].enabled)
        self.assertEqual(running[1].kind, "controls")
        closed = build_menu(s, open_app="Spotify")
        self.assertEqual((closed[0].label, closed[0].action), ("Open Spotify", "player.open"))
        self.assertTrue(closed[1].separator)
        nothing = build_menu(s)
        self.assertEqual(nothing[0].label, "Install Spotify or Apple Music to sync with music")
        self.assertFalse(nothing[0].enabled)

    def test_beat_sync_status_lines_match_mac(self):
        self.assertEqual(menu_status_text("listening", "", "Spotify", True, True), "Beat Sync: listening to Spotify")
        self.assertEqual(menu_status_text("waiting", "", "Spotify", True, True), "Beat Sync: press play in Spotify")
        self.assertEqual(menu_status_text("waiting", "", "Spotify", False, True), "Beat Sync: waiting for music")
        self.assertEqual(menu_status_text("silent", "", "Spotify", True, True), "Beat Sync: ready")
        self.assertEqual(menu_status_text("off", "", "Spotify", False, True), "Beat Sync: off")
        self.assertEqual(menu_status_text("off", "", "Spotify", False, False),
                         "Beat Sync: off (choose Music Sync, Constellation or Lumn)")
        self.assertEqual(menu_status_text("failed", "no device", "Spotify", False, True),
                         "Beat Sync unavailable: no device")
        self.assertEqual(settings_status_text("listening", "", "Apple Music", True), "Listening to Apple Music")
        self.assertEqual(settings_status_text("waiting", "", "Spotify", True), "Waiting for music")
        self.assertEqual(settings_status_text("silent", "", "Spotify", True), "Ready")
        self.assertEqual(settings_status_text("off", "", "Spotify", True), "Off")
        self.assertEqual(settings_status_text("off", "", "Spotify", False),
                         "Off (choose Music Sync, Constellation or Lumn)")
        self.assertEqual(settings_status_text("failed", "boom", "Spotify", True), "boom")
        failed = build_menu(SettingsData(), audio_state="failed", audio_message="x")
        self.assertEqual(next(e for e in failed if e.kind == "status").icon, "warning")
        self.assertEqual(tooltip(True), "BeatBorder is on \u2014 click to turn off, right-click for more")
        self.assertEqual(tooltip(False), "BeatBorder is off \u2014 click to turn on, right-click for more")

    def test_value_labels_round_like_swift(self):
        self.assertEqual(glow_label(0.85), "57 %")
        self.assertEqual(glow_label(1.5), "100 %")
        self.assertEqual(glow_label(0.2), "13 %")
        self.assertEqual(punch_label(0.0), "No flashes")
        self.assertEqual(punch_label(0.005), "No flashes")
        self.assertEqual(punch_label(0.6), "60 %")
        self.assertEqual(punch_label(0.125), "13 %")         # half away from zero, not to even
        self.assertEqual(timing_label(0.0), "Automatic")
        self.assertEqual(timing_label(-0.4), "Automatic")
        self.assertEqual(timing_label(-25.0), "25 ms earlier")
        self.assertEqual(timing_label(2.5), "3 ms later")
        self.assertEqual(width_label(60.0), "60 pt")
        self.assertEqual(width_label(20.5), "21 pt")

    def test_settings_texts_follow_the_mac(self):
        self.assertEqual(ui_text.SETTINGS_TITLE, "BeatBorder Settings")
        self.assertEqual(ui_text.SETTINGS_SIZE, (480, 720))
        self.assertEqual(ui_text.width_title(AnimationMode.LUMN), "Thickness")
        self.assertEqual(ui_text.width_title(AnimationMode.FLOW), "Width")
        self.assertEqual(ui_text.moving_lights_help(AnimationMode.CONSTELLATION), "Show a shooting star along the rim.")
        self.assertEqual(ui_text.moving_lights_help(AnimationMode.MUSIC_SYNC), "Bright lights that travel around the rim.")
        self.assertEqual(ui_text.equalizer_help(AnimationMode.LUMN), "Used by the neon modes.")
        self.assertEqual(ui_text.equalizer_help(AnimationMode.FLOW), "Bass at the bottom of the screen, highs at the top.")
        self.assertEqual(ui_text.quality_note(Quality.NORMAL), "Standard shader detail and beat analysis.")
        self.assertIn("Caps the light at 60 fps while music plays", ui_text.frame_rate_note("60"))
        self.assertTrue(ui_text.frame_rate_note("infinite").startswith("No software cap."))
        self.assertEqual(ui_text.resolution_note("720p"), "Renders the glow at 720p and scales the long edge to it.")
        self.assertTrue(ui_text.resolution_note("4k").startswith("Renders the glow at 4K and supersamples"))
        self.assertEqual(ui_text.time_text(81.9), "1:21")
        self.assertEqual(ui_text.time_text(3725), "1:02:05")
        self.assertEqual(ui_text.app_list([]), "Spotify or Apple Music")
        self.assertEqual(ui_text.app_list(["Spotify", "Apple Music"]), "Spotify and Apple Music")
        self.assertIn("Spotify and Apple Music only, live and in memory",
                      ui_text.welcome_step2_detail("Spotify and Apple Music"))


class LinuxAdapterTests(unittest.TestCase):
    def test_mpris_metadata_parser_and_app_mapping(self):
        line = "Playing\tBlinding Lights\tThe Weeknd\tAfter Hours\t201000000\thttps://i.scdn.co/image/abc\t12.5"
        t = mpris.parse_playerctl_metadata(line, "org.mpris.MediaPlayer2.spotify")
        self.assertIsNotNone(t)
        self.assertEqual(t.title, "Blinding Lights")
        self.assertEqual(t.artist, "The Weeknd")
        self.assertEqual(t.app, "spotify")
        self.assertEqual(t.app_name, "Spotify")
        self.assertTrue(t.is_playing)
        self.assertAlmostEqual(t.duration, 201.0)
        self.assertAlmostEqual(t.position, 12.5)
        self.assertEqual(t.artwork_url, "https://i.scdn.co/image/abc")
        self.assertEqual(mpris.app_for_player("org.mpris.MediaPlayer2.cider")[0], "appleMusic")
        self.assertEqual(mpris.app_for_player("org.mpris.MediaPlayer2.spotify")[1], "Spotify")
        self.assertIsNone(mpris.parse_playerctl_metadata("", "x"))
        self.assertEqual(mpris.parse_playerctl_metadata("Paused\tSong\tArtist\tAlbum\t250000000\t\t100", "x").duration, 250.0)

    def test_mpris_session_selection(self):
        t1 = mpris.TrackInfo("spotify", "Spotify", "A", "B", is_playing=False, player="spotify")
        t2 = mpris.TrackInfo("appleMusic", "Apple Music", "C", "D", is_playing=True, player="cider")
        sessions = [
            mpris.SessionInfo("spotify", "spotify", "Spotify", False, t1),
            mpris.SessionInfo("cider", "appleMusic", "Apple Music", True, t2),
        ]
        pick = mpris.pick_session(sessions, MusicSource.AUTOMATIC)
        self.assertEqual(pick.player, "cider")
        pick = mpris.pick_session(sessions, MusicSource.SPOTIFY)
        self.assertEqual(pick.player, "spotify")
        self.assertTrue(mpris.allowed_for_source("cider", MusicSource.APPLE_MUSIC))
        self.assertFalse(mpris.allowed_for_source("spotify", MusicSource.APPLE_MUSIC))
        self.assertTrue(mpris.allowed_for_source("org.mpris.MediaPlayer2.vlc", MusicSource.AUTOMATIC))

    def test_controller_nudge_sync_rounds_and_clamps(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = SettingsStore(os.path.join(tmp, "settings.json"))
            ctrl = BeatBorderController(store=store)
            ctrl.nudge_sync(5)
            self.assertEqual(store.current.syncOffset, 5.0)
            store.update(syncOffset=298.0)
            ctrl.nudge_sync(5)
            self.assertEqual(store.current.syncOffset, 300.0)
            store.update(syncOffset=-98.0)
            ctrl.nudge_sync(-5)
            self.assertEqual(store.current.syncOffset, -100.0)
            # Swift's rounded() takes halves away from zero (Python's round() would go to even).
            store.update(syncOffset=2.5)
            ctrl.nudge_sync(5)
            self.assertEqual(store.current.syncOffset, 10.0)
            store.update(syncOffset=-2.5)
            ctrl.nudge_sync(-5)
            self.assertEqual(store.current.syncOffset, -10.0)
            store.update(syncOffset=12.5)
            ctrl.nudge_sync(-5)
            self.assertEqual(store.current.syncOffset, 10.0)
            ctrl.stop()

    def test_launch_turns_the_light_on_and_upgrades_skip_the_welcome(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "settings.json")
            with open(path, "w", encoding="utf-8") as f:
                json.dump({"enabled": False, "intensity": 1.0}, f)
            store = SettingsStore(path)
            self.assertTrue(store.has_earlier_preferences)
            ctrl = BeatBorderController(store=store)
            ctrl.launch()
            self.assertTrue(store.current.enabled)
            self.assertTrue(store.current.onboardingDone)
            ctrl.stop()
            fresh = SettingsStore(os.path.join(tmp, "new.json"))
            self.assertFalse(fresh.has_earlier_preferences)
            ctrl = BeatBorderController(store=fresh)
            ctrl.launch()
            self.assertFalse(fresh.current.onboardingDone)
            ctrl.stop()

    def test_audio_waits_for_onboarding_or_the_welcome_audio_step(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = SettingsStore(os.path.join(tmp, "settings.json"))
            store.update(mode=AnimationMode.FLOW)
            ctrl = BeatBorderController(store=store)
            with mock.patch.object(ctrl.audio, "_ensure_thread"):
                ctrl._update_audio()
                self.assertEqual(ctrl.audio.status, "off")
                ctrl.allow_audio()                       # Welcome step 2 switches to Music Sync
                self.assertEqual(store.current.mode, AnimationMode.MUSIC_SYNC)
                self.assertEqual(ctrl.audio.status, "waiting")
                ctrl.welcome_wants_audio = False
                ctrl._update_audio()
                self.assertEqual(ctrl.audio.status, "off")
                store.update(onboardingDone=True)
                self.assertEqual(ctrl.audio.status, "waiting")
                store.update(enabled=False)
                self.assertEqual(ctrl.audio.status, "off")
                store.update(enabled=True, mode=AnimationMode.STILL)
                self.assertEqual(ctrl.audio.status, "off")
                self.assertEqual(ctrl.status_text(), "Beat Sync: off (choose Music Sync, Constellation or Lumn)")
                self.assertEqual(ctrl.settings_status_text(), "Off (choose Music Sync, Constellation or Lumn)")
            ctrl.stop()

    def test_mpris_follows_the_macs_player_choice_and_seek_rules(self):
        t = lambda p, playing: mpris.TrackInfo(*mpris.app_for_player(p), "T", "A", is_playing=playing, player=p)
        both = [mpris.SessionInfo("spotify", "spotify", "Spotify", True, t("spotify", True)),
                mpris.SessionInfo("cider", "appleMusic", "Apple Music", True, t("cider", True))]
        pick = mpris.pick_session(both, MusicSource.AUTOMATIC, "", started={"spotify": 5.0, "cider": 9.0})
        self.assertEqual(pick.player, "cider")           # both playing: the one started last
        idle = [mpris.SessionInfo("spotify", "spotify", "Spotify", False, t("spotify", False)),
                mpris.SessionInfo("cider", "appleMusic", "Apple Music", False, t("cider", False))]
        pick = mpris.pick_session(idle, MusicSource.AUTOMATIC, "", last_playing={"spotify": 20.0, "cider": 3.0})
        self.assertEqual(pick.player, "spotify")         # none playing: the one played last
        pick = mpris.pick_session(idle, MusicSource.AUTOMATIC, "cider")
        self.assertEqual(pick.player, "cider")           # otherwise keep following the same one
        old = mpris.TrackInfo("spotify", "Spotify", "T", "A", is_playing=True, duration=200, position=10.0,
                              position_stamp=100.0, player="spotify")
        same = mpris.TrackInfo("spotify", "Spotify", "T", "A", is_playing=True, duration=200, position=12.5,
                               position_stamp=102.5, player="spotify")
        self.assertFalse(mpris.is_seek(old, same, 102.5))
        jumped = mpris.TrackInfo("spotify", "Spotify", "T", "A", is_playing=True, duration=200, position=14.0,
                                 position_stamp=102.5, player="spotify")
        self.assertTrue(mpris.is_seek(old, jumped, 102.5))   # 1.5 s off the clock
        paused = mpris.TrackInfo("spotify", "Spotify", "T", "A", is_playing=False, position=10.0, player="spotify")
        self.assertTrue(mpris.is_seek(paused, same, 102.5))  # resuming re-learns the beat phase too
        self.assertAlmostEqual(old.position_at(105.0), 15.0)

    def test_mpris_polls_only_while_needed(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = SettingsStore(os.path.join(tmp, "settings.json"))
            mon = mpris.MprisMonitor(store)
            self.assertEqual(mon.poll_interval(), 0.0)    # before onboarding: nothing is asked
            mon.begin_querying()
            self.assertGreater(mon.poll_interval(), 0.0)
            mon._following = True
            self.assertEqual(mon.poll_interval(), 15.0)
            mon.anything_playing = True
            self.assertEqual(mon.poll_interval(), 2.5)
            store.update(enabled=False)
            self.assertEqual(mon.poll_interval(), 0.0)

    def test_mpris_open_player_names(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = SettingsStore(os.path.join(tmp, "settings.json"))
            mon = mpris.MprisMonitor(store)
            installed = {"spotify": False, "appleMusic": True}
            with mock.patch.object(mon, "is_installed", side_effect=lambda k: installed[k]):
                self.assertEqual(mon.preferred_player_name(), "Apple Music")
                self.assertEqual(mon.active_player_name, "Apple Music")
                installed["spotify"] = True
                self.assertEqual(mon.preferred_player_name(), "Spotify")
                store.update(musicSource=MusicSource.SPOTIFY)
                installed["spotify"] = False
                self.assertIsNone(mon.preferred_player_name())
            data = os.path.join(tmp, "data")
            os.makedirs(os.path.join(data, "applications"))
            with open(os.path.join(data, "applications", "com.spotify.Client.desktop"), "w") as f:
                f.write("[Desktop Entry]\nExec=flatpak run com.spotify.Client %U\n")
            with mock.patch.dict(os.environ, {"XDG_DATA_HOME": data, "XDG_DATA_DIRS": os.path.join(tmp, "none")}):
                found = mpris.find_player_app("spotify")
                self.assertEqual(found[0], "com.spotify.Client")
                self.assertEqual(mpris._exec_line(found[1]), ["flatpak", "run", "com.spotify.Client"])

    def test_mpris_clears_artwork_on_new_coverless_track_and_when_player_closes(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = SettingsStore(os.path.join(tmp, "settings.json"))
            changed = []
            mon = mpris.MprisMonitor(store, dispatch=lambda fn: fn())
            mon.on_change(lambda: changed.append(mon.track.key if mon.track else None))
            state = {"players": "spotify\n",
                     "meta": "Playing\tTrack A\tArtist\tAlbum\t200000000\thttps://x/a.jpg\t0"}

            def fake_playerctl(args, timeout=1.5):
                if args == ["-l"]:
                    return state["players"]
                if "metadata" in args:
                    return state["meta"]
                return ""

            mon._playerctl = fake_playerctl  # type: ignore[method-assign]
            with mock.patch.object(mpris, "load_artwork",
                                   side_effect=lambda url: b"cover" if url else None), \
                    mock.patch.object(mpris, "load_for_palette_rgba", return_value=(8, 8, bytes([255, 0, 0]) * 64, None)):
                mon._poll_once()
                self.assertEqual(mon.artwork_bytes, b"cover")
                self.assertIsNotNone(mon.track)
                self.assertTrue(mon.album_true_match)
                self.assertTrue(mon.album_vibrant)
                self.assertTrue(mon.album_true_neutrals)
                # Same player switches to a track with no cover: the old cover must disappear.
                state["meta"] = "Playing\tTrack B\tArtist\tAlbum\t200000000\t\t0"
                mon._poll_once()
                self.assertEqual(mon.track.title, "Track B")
                self.assertIsNone(mon.artwork_bytes)
                self.assertEqual(mon.album_true_match, [])
                self.assertEqual(mon.album_vibrant, [])
                self.assertEqual(mon.album_true_neutrals, [])
                # A new track with a cover, then the player quits: everything is cleared.
                state["meta"] = "Playing\tTrack C\tArtist\tAlbum\t200000000\thttps://x/c.jpg\t0"
                mon._poll_once()
                self.assertEqual(mon.artwork_bytes, b"cover")
                state["players"] = ""
                mon._poll_once()
                self.assertIsNone(mon.track)
                self.assertIsNone(mon.session_player)
                self.assertIsNone(mon.artwork_bytes)

    def test_audio_listens_to_the_players_stream_only(self):
        listing = """Sink Input #41
\tDriver: protocol-native.c
\tSink: 3
\tCorked: no
\tBuffer Latency: 23000 usec
\tProperties:
\t\tapplication.name = "Firefox"
\t\tapplication.process.binary = "firefox"
Sink Input #57
\tSink: 3
\tCorked: no
\tProperties:
\t\tapplication.name = "spotify"
\t\tapplication.process.binary = "spotify"
\t\tmedia.name = "Spotify"
Sink Input #60
\tSink: 3
\tCorked: yes
\tProperties:
\t\tapplication.name = "Cider"
"""
        inputs = audio.parse_sink_inputs(listing)
        self.assertEqual([si.index for si in inputs], [41, 57, 60])
        self.assertEqual(inputs[1].sink, 3)
        self.assertTrue(inputs[2].corked)
        stream = audio.find_player_stream(inputs, audio.player_tokens("Spotify", "spotify"))
        self.assertEqual(stream.index, 57)
        cider = audio.find_player_stream(inputs, audio.player_tokens("Apple Music", "cider"))
        self.assertEqual((cider.index, cider.corked), (60, True))
        self.assertIsNone(audio.find_player_stream(inputs, audio.player_tokens("Vlc", "vlc")))
        cmd = audio.capture_command("", stream=57)
        self.assertIn("--monitor-stream=57", cmd)
        self.assertFalse(any(a.startswith("--device=") for a in cmd))
        sinks = """Sink #3
\tState: RUNNING
\tName: alsa_output.usb
\tLatency: 41250 usec, configured 40000 usec
Sink #4
\tName: bluez_output.headset
\tLatency: 0 usec, configured 180000 usec
"""
        self.assertAlmostEqual(audio.parse_sink_latency(sinks, sink_index=3), 0.04125)
        self.assertAlmostEqual(audio.parse_sink_latency(sinks, sink_name="bluez_output.headset"), 0.18)
        self.assertIsNone(audio.parse_sink_latency(sinks, sink_index=9))

    def test_audio_status_follows_the_mac(self):
        from beatborder.beat_state import BeatState
        import time as _time
        state = BeatState()
        cap = audio.AudioCapture(state, run=lambda args: None)
        self.assertEqual(cap.status, "off")
        with mock.patch.object(cap, "_ensure_thread"):
            cap.start()
        self.assertEqual(cap.status, "waiting")
        cap._update_status(True)
        self.assertEqual(cap.status, "silent")              # the app outputs, but it's quiet
        state.update(lambda snap: setattr(snap, "last_sound_time", _time.monotonic()))
        cap._update_status(True)
        self.assertEqual(cap.status, "listening")
        cap.stop()
        self.assertEqual(cap.status, "off")

    def test_desktop_preferences_stand_in_for_reduce_motion_and_low_power(self):
        from beatborder.linux import desktop
        answers = {}
        run = lambda args: answers.get(args[0])
        with tempfile.TemporaryDirectory() as tmp:
            cfg = desktop.Path(tmp)
            self.assertFalse(desktop.reduced_animation(run, cfg))
            answers["gsettings"] = "false\n"
            self.assertTrue(desktop.reduced_animation(run, cfg))
            answers["gsettings"] = "true\n"
            (cfg / "kdeglobals").write_text("[General]\nfoo=1\n[KDE]\nAnimationDurationFactor=0\n")
            self.assertTrue(desktop.reduced_animation(run, cfg))
            (cfg / "kdeglobals").write_text("[KDE]\nAnimationDurationFactor=0.5\n")
            self.assertFalse(desktop.reduced_animation(run, cfg))
        self.assertFalse(desktop.power_saver(run))
        answers["powerprofilesctl"] = "power-saver\n"
        self.assertTrue(desktop.power_saver(run))
        answers["powerprofilesctl"] = "balanced\n"
        self.assertFalse(desktop.power_saver(run))
        del answers["powerprofilesctl"]
        answers["gdbus"] = "(<'power-saver'>,)"
        self.assertTrue(desktop.power_saver(run))
        prefs = desktop.DesktopPreferences(run=run)
        changed = []
        prefs.on_change(lambda: changed.append(True))
        self.assertTrue(prefs.refresh())
        self.assertTrue(prefs.power_saver)
        self.assertFalse(prefs.refresh())
        self.assertEqual(len(changed), 1)

    def test_launch_at_login_writes_an_xdg_autostart_entry(self):
        from beatborder.linux import desktop
        with tempfile.TemporaryDirectory() as tmp:
            path = desktop.Path(tmp) / "autostart" / "beatborder.desktop"
            self.assertFalse(desktop.launch_at_login_enabled(path))
            ok, _ = desktop.set_launch_at_login(True, path, ["/opt/Beat Border/run.sh"])
            self.assertTrue(ok)
            self.assertTrue(desktop.launch_at_login_enabled(path))
            self.assertEqual(desktop.exec_args(path), ["/opt/Beat Border/run.sh"])
            text = path.read_text()
            self.assertIn("[Desktop Entry]", text)
            self.assertIn("X-GNOME-Autostart-enabled=true", text)
            path.write_text(text.replace("X-GNOME-Autostart-enabled=true", "Hidden=true"))
            self.assertFalse(desktop.launch_at_login_enabled(path))
            ok, _ = desktop.set_launch_at_login(False, path)
            self.assertTrue(ok)
            self.assertFalse(path.exists())
            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": tmp}):
                self.assertEqual(desktop.autostart_path(), path)

    def test_audio_command_and_decoder(self):
        cmd = audio.capture_command("alsa_output.pci.monitor")
        self.assertEqual(cmd[0], "parec")
        self.assertIn("--device=alsa_output.pci.monitor", cmd)
        self.assertIn("--format=float32le", cmd)
        self.assertIn("--channels=1", cmd)
        self.assertEqual(audio.monitor_device("sink"), "sink.monitor")
        self.assertEqual(audio.monitor_device("sink.monitor"), "sink.monitor")
        self.assertEqual(audio.parse_default_sink("alsa_output.pci\n"), "alsa_output.pci")
        raw = b"".join(__import__("struct").pack("<f", v) for v in (0.0, 0.5, -0.25))
        samples, carry = audio.decode_float32le(raw[:2])
        self.assertEqual(samples, [])
        self.assertEqual(len(carry), 2)
        samples, carry = audio.decode_float32le(raw[2:10], carry)
        self.assertEqual(len(samples), 2)
        self.assertAlmostEqual(samples[0], 0.0)
        self.assertAlmostEqual(samples[1], 0.5)
        samples, carry = audio.decode_float32le(raw[10:], carry)
        self.assertEqual(len(samples), 1)
        self.assertAlmostEqual(samples[0], -0.25)
        self.assertEqual(carry, b"")


class AppLogTests(unittest.TestCase):
    def test_log_writes_under_xdg_data_home(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.dict(os.environ, {"XDG_DATA_HOME": tmp}):
                folder = applog.log_dir()
                self.assertTrue(str(folder).startswith(tmp))
                self.assertEqual(folder.name, "BeatBorder")
                applog.log("linux log test")
                self.assertTrue(applog.log_path().exists())
                self.assertIn("linux log test", applog.read_log())
                self.assertTrue(applog.ensure_log_dir().is_dir())


if __name__ == "__main__":
    unittest.main()
