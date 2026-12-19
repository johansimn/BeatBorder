import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from beatborder import theme, updater
from beatborder.settings import AnimationMode, ColorSource, SettingsData, SettingsStore


def mac_theme(**changes):
    data = {
        "colorSource": "album", "colorStyle": "vibrant", "customA": "#FF3CAC", "customB": "#2B86C5",
        "equalizer": True, "frameRateLimit": "infinite", "hdr": False, "intensity": 0.85,
        "mode": "musicSync", "movingLights": True, "name": "My BeatBorder", "quality": "extreme",
        "reduceFlashing": False, "resolution": "native", "sensitivity": 0.6, "syncOffset": 0,
        "thickness": 60, "version": 1, "whiteCoverAccents": False,
    }
    data.update(changes)
    return data


class ThemeTests(unittest.TestCase):
    def test_export_matches_the_mac_encoder(self):
        s = SettingsData(mode=AnimationMode.LUMN, intensity=0.85, thickness=120.0, hdr=True,
                         customA="p3:1.00000,0.20000,0.10000")
        text = theme.export_json(s)
        # JSONEncoder [.prettyPrinted, .sortedKeys]: sorted keys, " : ", integral doubles bare,
        # every key written (hdr included), slashes escaped.
        lines = text.splitlines()
        self.assertEqual(lines[0], "{")
        self.assertEqual(lines[1], '  "colorSource" : "album",')
        self.assertIn('  "hdr" : true,', lines)
        self.assertIn('  "thickness" : 120,', lines)
        self.assertIn('  "intensity" : 0.85,', lines)
        self.assertIn('  "customA" : "p3:1.00000,0.20000,0.10000",', lines)
        self.assertEqual(lines[-1], "}")
        keys = [json.loads("{" + l.rstrip(",") + "}") for l in lines[1:-1]]
        names = [list(k)[0] for k in keys]
        self.assertEqual(names, sorted(names))
        self.assertEqual(len(names), 19)
        self.assertIn('"name" : "a\\/b"', theme.to_json({"name": "a/b"}))
        self.assertEqual(theme.file_name("My: Look/1"), "My- Look-1.beatborder.json")
        self.assertEqual(theme.file_name("  "), "BeatBorder Theme.beatborder.json")

    def test_import_applies_like_the_mac(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = SettingsStore(os.path.join(tmp, "settings.json"))
            data = mac_theme(mode="constellation", colorSource="bogus", intensity=9, thickness=1,
                             syncOffset=-500, customA="p3:0.2,0.4,0.8", hdr=True, frameRateLimit="75")
            path = os.path.join(tmp, "t.beatborder.json")
            Path(path).write_text(json.dumps(data))
            ok, title, message = theme.import_file(path, store)
            self.assertEqual((ok, title, message), (True, "", ""))      # success is silent
            s = store.current
            self.assertEqual(s.mode, AnimationMode.CONSTELLATION)
            self.assertEqual(s.colorSource, ColorSource.ALBUM)          # unknown values are skipped
            self.assertEqual((s.intensity, s.thickness, s.syncOffset), (1.5, 20.0, -100.0))
            self.assertEqual(s.customA, "p3:0.2,0.4,0.8")               # wide-gamut colours travel
            self.assertTrue(s.hdr)
            self.assertEqual(s.frameRateLimit, "75")
            # Optional keys may be missing.
            for key in ("frameRateLimit", "resolution", "hdr"):
                data.pop(key)
            Path(path).write_text(json.dumps(data))
            self.assertTrue(theme.import_file(path, store)[0])

    def test_bad_themes_get_the_macs_alerts(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = SettingsStore(os.path.join(tmp, "settings.json"))
            path = os.path.join(tmp, "t.json")
            Path(path).write_text(json.dumps(mac_theme(version=2)))
            ok, title, message = theme.import_file(path, store)
            self.assertFalse(ok)
            self.assertEqual(title, "This theme needs a newer BeatBorder")
            self.assertEqual(message, "The file uses theme version 2; this build understands version 1.")
            missing = mac_theme()
            missing.pop("equalizer")
            Path(path).write_text(json.dumps(missing))
            ok, title, message = theme.import_file(path, store)
            self.assertEqual(title, "Couldn't read that theme")
            self.assertTrue(message.startswith("Choose a .beatborder.json file exported from BeatBorder.\n\n"))
            self.assertIn("missing", message)
            Path(path).write_text(json.dumps(mac_theme(intensity="high")))
            self.assertIn("correct format", theme.import_file(path, store)[2])
            Path(path).write_text(json.dumps(mac_theme(Mode="lumn", mode=None)))
            self.assertFalse(theme.import_file(path, store)[0])         # keys are case-sensitive
            Path(path).write_text("not json")
            self.assertFalse(theme.import_file(path, store)[0])
            self.assertIn("couldn\u2019t be opened", theme.import_file(os.path.join(tmp, "none.json"), store)[2])
            self.assertEqual(store.current.mode, AnimationMode.MUSIC_SYNC)


class UpdaterTests(unittest.TestCase):
    def test_versions_compare_like_the_mac(self):
        self.assertTrue(updater.is_newer("v1.4", "1.3.0"))
        self.assertTrue(updater.is_newer("1.3.1", "1.3"))
        self.assertFalse(updater.is_newer("1.3", "1.3.0"))
        self.assertFalse(updater.is_newer("v1.2.9", "1.3"))
        self.assertTrue(updater.is_newer("2.0-beta", "1.9.9"))
        self.assertEqual(updater.display_version("v1.4.0"), "1.4.0")

    def test_check_uses_releases_latest_and_stamps_only_on_success(self):
        with tempfile.TemporaryDirectory() as tmp:
            stamp = Path(tmp) / "update-check.txt"
            calls = []

            def fetch(url):
                calls.append(url)
                return 200, {"tag_name": "v9.0", "html_url": "https://example/r", "assets": [],
                             "body": "x" * 4000}

            result = updater.check(fetch, current="1.3.0", stamp=stamp, now=1000.0)
            self.assertEqual(calls, [updater.LATEST_URL])
            self.assertTrue(calls[0].endswith("/releases/latest"))
            self.assertEqual(result.release.version, "9.0")
            self.assertEqual(updater.last_check(stamp), 1000.0)
            self.assertFalse(updater.is_due_for_auto_check(now=1000.0 + 3600, path=stamp))
            self.assertTrue(updater.is_due_for_auto_check(now=1000.0 + 86400, path=stamp))
            title, text = updater.prompt_texts(result.release, result.local)
            self.assertEqual(title, "BeatBorder 9.0 is available")
            self.assertTrue(text.startswith("You have 1.3.0.\n\n"))
            self.assertTrue(text.endswith("x\u2026"))
            self.assertEqual(len(text), len("You have 1.3.0.\n\n") + 3500 + 1)
            same = updater.check(lambda u: (200, {"tag_name": "1.3", "html_url": "h", "assets": []}),
                                 current="1.3.0", stamp=stamp, now=2000.0)
            self.assertIsNone(same.release)
            self.assertEqual(updater.up_to_date_text("1.3.0"), "You have the latest version (1.3.0).")
            for status, message in ((404, "No BeatBorder release was found on GitHub."),
                                    (403, "GitHub's request limit was reached. Try again later."),
                                    (429, "GitHub's request limit was reached. Try again later."),
                                    (500, "GitHub returned HTTP 500.")):
                with self.assertRaises(updater.UpdateError) as ctx:
                    updater.check(lambda u, s=status: (s, None), stamp=stamp, now=5000.0)
                self.assertEqual(str(ctx.exception), message)
            with self.assertRaises(updater.UpdateError) as ctx:
                updater.check(lambda u: (200, {"nope": 1}), stamp=stamp, now=5000.0)
            self.assertEqual(str(ctx.exception), "The release information from GitHub could not be read.")

            def offline(url):
                raise OSError("The Internet connection appears to be offline.")

            with self.assertRaises(updater.UpdateError):
                updater.check(offline, stamp=stamp, now=6000.0)
            self.assertEqual(updater.last_check(stamp), 2000.0)    # failures never stamp

    def setUp(self):
        from unittest import mock
        self._tmp = tempfile.TemporaryDirectory()
        self._env = mock.patch.dict(os.environ, {"XDG_DATA_HOME": self._tmp.name})
        self._env.start()

    def tearDown(self):
        self._env.stop()
        self._tmp.cleanup()

    def test_install_fast_forwards_a_clean_checkout(self):
        release = updater.Release(tag="v9.0")
        calls = []

        def git(args, repo):
            calls.append(args)
            if args[0] == "status":
                return 0, state["status"], ""
            return state["pull"]

        state = {"status": "", "pull": (0, "Updating", "")}
        ok, reason = updater.install(release, Path("/tmp/x"), git)
        self.assertTrue(ok)
        self.assertEqual(calls[-1], ["pull", "--ff-only", "--tags"])
        state["status"] = " M linux/beatborder/app.py\n"
        ok, reason = updater.install(release, Path("/tmp/x"), git)
        self.assertFalse(ok)
        self.assertIn("local changes", reason)
        title, text = updater.cannot_install_texts(release, reason)
        self.assertEqual(title, "BeatBorder 9.0 is ready")
        state["status"] = ""
        state["pull"] = (1, "", "fatal: Not possible to fast-forward, aborting.")
        ok, reason = updater.install(release, Path("/tmp/x"), git)
        self.assertFalse(ok)
        self.assertIn("fast-forward", reason)
        from unittest import mock
        with mock.patch.object(updater, "find_repo_dir", return_value=None):
            ok, reason = updater.install(release, None, git)
        self.assertFalse(ok)
        self.assertIn("isn't running from a git checkout", reason)


class SettingsKeyTests(unittest.TestCase):
    def test_mac_keys_and_dead_keys(self):
        d = SettingsData()
        self.assertFalse(d.hideStarPrompt)
        self.assertFalse(hasattr(d, "welcomeShown"))
        self.assertFalse(hasattr(d, "launchAtLogin"))
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "settings.json")
            Path(path).write_text(json.dumps({"welcomeShown": True, "launchAtLogin": True,
                                              "hideStarPrompt": True}))
            store = SettingsStore(path)
            self.assertTrue(store.current.hideStarPrompt)
            self.assertFalse(store.has_earlier_preferences)
            store.update(miniPlayer=True)
            saved = json.loads(Path(path).read_text())
            self.assertNotIn("welcomeShown", saved)
            self.assertTrue(saved["hideStarPrompt"])


if __name__ == "__main__":
    unittest.main()
