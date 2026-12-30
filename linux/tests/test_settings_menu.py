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
from beatborder.menu_model import build_menu, delay_label
from beatborder.settings import (
    AnimationMode, ColorSource, ColorStyle, DisplayScope, FrameRateLimit, MusicSource, Quality,
    RenderResolution, SettingsData, SettingsStore,
)


class SettingsParityTests(unittest.TestCase):
    def test_defaults_match_mac_and_windows(self):
        d = SettingsData()
        self.assertTrue(d.enabled)
        self.assertEqual(d.mode, AnimationMode.TIDE)
        self.assertEqual(d.colorSource, ColorSource.ALBUM)
        self.assertEqual(d.colorStyle, ColorStyle.VIBRANT)
        self.assertTrue(d.whiteCoverAccents)
        self.assertAlmostEqual(d.intensity, 1.057655125899281)
        self.assertAlmostEqual(d.thickness, 136.0881294964029)
        self.assertAlmostEqual(d.sensitivity, 1.0)
        self.assertEqual(d.displays, DisplayScope.ALL_DISPLAYS)
        self.assertEqual(d.customA, "#FF3CAC")
        self.assertEqual(d.customB, "#2B86C5")
        self.assertFalse(d.miniPlayer)
        self.assertAlmostEqual(d.syncOffset, -10.0)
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
                         ["Music Sync", "Constellation", "Tide", "Flow", "Calm", "Still"])
        self.assertEqual(AnimationMode.subtitle(AnimationMode.MUSIC_SYNC), "Pulses with the beat of what's playing")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.CONSTELLATION), "Stars link and twinkle around the rim with the beat")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.TIDE), "Wide, soft album-color wash that swells to the beat")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.FLOW), "Colors drift around the screen")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.IDLE), "Slow, gentle breathing")
        self.assertEqual(AnimationMode.subtitle(AnimationMode.STILL), "A steady glow")
        self.assertTrue(AnimationMode.needs_beat(AnimationMode.MUSIC_SYNC))
        self.assertTrue(AnimationMode.needs_beat(AnimationMode.CONSTELLATION))
        self.assertTrue(AnimationMode.needs_beat(AnimationMode.TIDE))
        self.assertEqual(AnimationMode.travel_speed(AnimationMode.CONSTELLATION), 0.075)
        self.assertEqual(AnimationMode.flow_speed(AnimationMode.CONSTELLATION), 0.018)
        for m in (AnimationMode.FLOW, AnimationMode.IDLE, AnimationMode.STILL):
            self.assertFalse(AnimationMode.needs_beat(m))
        self.assertEqual(AnimationMode.travel_speed(AnimationMode.TIDE), 0.40)
        self.assertEqual(AnimationMode.flow_speed(AnimationMode.TIDE), 0.47)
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
            store.update(mode=AnimationMode.TIDE, intensity=9.0, thickness=1.0, sensitivity=-3.0,
                         syncOffset=999.0, colorStyle="bogus")
            s = store.current
            self.assertEqual(s.mode, AnimationMode.TIDE)
            self.assertEqual(s.intensity, 1.5)
            self.assertEqual(s.thickness, 20.0)
            self.assertEqual(s.sensitivity, 0.0)
            self.assertEqual(s.syncOffset, 300.0)
            self.assertEqual(s.colorStyle, ColorStyle.VIBRANT)
            self.assertEqual(seen, [AnimationMode.TIDE])
            # Reload from disk.
            reloaded = SettingsStore(path).current
            self.assertEqual(reloaded.mode, AnimationMode.TIDE)
            self.assertEqual(reloaded.intensity, 1.5)
            # Windows PascalCase settings.json migration.
            win = os.path.join(tmp, "win.json")
            with open(win, "w", encoding="utf-8") as f:
                json.dump({"Enabled": False, "Mode": "Tide", "ColorStyle": "TrueMatch",
                           "Thickness": 120.0, "SyncOffset": 200.0, "WhiteCoverAccents": True,
                           "Intensity": 0.4, "Sensitivity": 0.3}, f)
            migrated = SettingsStore(win).current
            self.assertFalse(migrated.enabled)
            self.assertEqual(migrated.mode, AnimationMode.TIDE)
            self.assertEqual(migrated.colorStyle, ColorStyle.TRUE_MATCH)
            self.assertEqual(migrated.thickness, 120.0)
            self.assertEqual(migrated.syncOffset, 200.0)
            self.assertTrue(migrated.whiteCoverAccents)

    def test_parse_and_encode_colours(self):
        self.assertEqual(color.to_hex(color.parse_hex("#FF3CAC")), "#FF3CAC")
        self.assertIsNone(color.parse_hex("nope"))
        self.assertEqual(color.to_hex(color.parse_color("p3:0.2,0.4,0.8")), "#3366CC")
        self.assertIsNotNone(color.parse_color("p3:0.2,0.4,0.8"))
        lab = color.OKLab.from_srgb((0.5, 0.5, 0.5))
        self.assertAlmostEqual(lab.A, 0.0, places=5)
        self.assertAlmostEqual(lab.B, 0.0, places=5)
        self.assertAlmostEqual(lab.L, 0.5982, places=3)


class MenuParityTests(unittest.TestCase):
    def test_menu_structure_matches_windows_tray(self):
        s = SettingsData(quality=Quality.EXTREME, mode=AnimationMode.TIDE, enabled=True)
        entries = build_menu(s, track_title="Song", track_artist="Artist", has_track=True,
                             is_playing=True, status="Beat Sync: listening to Spotify")
        labels = [e.label for e in entries]
        self.assertEqual(labels[:4], ["Song\nArtist", "\u23ee  Previous", "\u23f8  Pause", "\u23ed  Next"])
        self.assertIn("Animation", labels)
        self.assertIn("Colors", labels)
        self.assertIn("Glow", labels)
        self.assertIn("Width", labels)
        self.assertIn("Beat Punch", labels)
        self.assertIn("Beat Delay", labels)
        self.assertIn("More", labels)
        self.assertEqual(entries[-1].label, "Quit BeatBorder")
        self.assertIn("Beat Sync: listening to Spotify", labels)
        anim = next(e for e in entries if e.label == "Animation")
        self.assertEqual([c.value[1] for c in anim.children], list(AnimationMode.ALL))
        self.assertEqual(len(anim.children), 6)
        self.assertTrue(next(c for c in anim.children if c.value[1] == AnimationMode.TIDE).checked)
        self.assertIn("Tide \u2014 Wide, soft album-color wash that swells to the beat",
                      [c.label for c in anim.children])
        more = next(e for e in entries if e.label == "More")
        self.assertFalse(next(c for c in more.children if c.label == "Moving Lights").enabled)
        self.assertFalse(next(c for c in more.children if c.label == "Equalizer Edges").enabled)
        self.assertTrue(next(c for c in more.children if c.label == "Start with Linux").enabled)
        con_entries = build_menu(SettingsData(mode=AnimationMode.CONSTELLATION))
        con_more = next(e for e in con_entries if e.label == "More")
        self.assertTrue(next(c for c in con_more.children if c.label == "Moving Lights").enabled)
        self.assertFalse(next(c for c in con_more.children if c.label == "Equalizer Edges").enabled)
        colors = next(e for e in entries if e.label == "Colors")
        self.assertEqual([c.label for c in colors.children if c.action == "settings.set" and c.value[0] == "colorStyle"],
                         ["True Match", "Vibrant", "True Whites & Blacks"])
        self.assertEqual([c.label for c in colors.children if c.action == "color.pick"],
                         ["Pick Gradient Start Color\u2026", "Pick Gradient End Color\u2026"])

    def test_delay_labels_and_status(self):
        self.assertEqual(delay_label(0), "None")
        self.assertEqual(delay_label(50), "+50 ms")
        self.assertEqual(delay_label(-50), "\u221250 ms")
        self.assertEqual(delay_label(200), "+200 ms (Bluetooth headphones)")
        s = SettingsData(mode=AnimationMode.STILL, enabled=True)
        entries = build_menu(s)
        self.assertIn("Beat Sync: off (choose Music Sync, Constellation or Tide)", [e.label for e in entries])
        s = SettingsData(mode=AnimationMode.MUSIC_SYNC, enabled=False)
        self.assertIn("Beat Sync: off", [e.label for e in build_menu(s)])

    def test_white_cover_accents_and_timing_nudges_match_windows(self):
        s = SettingsData(colorSource=ColorSource.ALBUM, colorStyle=ColorStyle.TRUE_MATCH,
                         whiteCoverAccents=True, syncOffset=0)
        entries = build_menu(s)
        colors = next(e for e in entries if e.label == "Colors")
        accent = next(c for c in colors.children
                      if c.action == "settings.toggle" and c.value == "whiteCoverAccents")
        self.assertEqual(accent.label, "Use Accent Colors on White Covers")
        self.assertTrue(accent.checked)
        # Shown only for Album + True Match, like the Windows tray and Mac Settings.
        vib = SettingsData(colorSource=ColorSource.ALBUM, colorStyle=ColorStyle.VIBRANT)
        vcolors = next(e for e in build_menu(vib) if e.label == "Colors")
        self.assertFalse(any(c.value == "whiteCoverAccents" for c in vcolors.children))
        custom = SettingsData(colorSource=ColorSource.CUSTOM, colorStyle=ColorStyle.TRUE_MATCH)
        ccolors = next(e for e in build_menu(custom) if e.label == "Colors")
        self.assertFalse(any(c.value == "whiteCoverAccents" for c in ccolors.children))
        delay = next(e for e in entries if e.label == "Beat Delay")
        earlier = next(c for c in delay.children if c.label == "5 ms Earlier")
        later = next(c for c in delay.children if c.label == "5 ms Later")
        self.assertEqual((earlier.action, earlier.value), ("settings.nudge", -5))
        self.assertEqual((later.action, later.value), ("settings.nudge", 5))
        self.assertTrue(earlier.enabled and later.enabled)
        low = next(e for e in build_menu(SettingsData(syncOffset=-100)) if e.label == "Beat Delay")
        self.assertFalse(next(c for c in low.children if c.label == "5 ms Earlier").enabled)
        high = next(e for e in build_menu(SettingsData(syncOffset=300)) if e.label == "Beat Delay")
        self.assertFalse(next(c for c in high.children if c.label == "5 ms Later").enabled)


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
            self.assertEqual(store.current.syncOffset, -5.0)
            store.update(syncOffset=298.0)
            ctrl.nudge_sync(5)
            self.assertEqual(store.current.syncOffset, 300.0)
            store.update(syncOffset=-98.0)
            ctrl.nudge_sync(-5)
            self.assertEqual(store.current.syncOffset, -100.0)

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
                    mock.patch.object(mpris, "load_for_palette", return_value=(8, 8, bytes([255, 0, 0]) * 64)):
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
