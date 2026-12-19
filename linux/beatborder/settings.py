"""Settings and enum metadata, mirrored 1:1 from BeatBorder macOS Sources/Settings.swift and
windows/src/Settings.cs.

Menu labels, subtitles, preset colours, quality values and defaults match the Mac/Windows apps.
Settings are stored as JSON in ``$XDG_CONFIG_HOME/BeatBorder/settings.json`` (or
``~/.config/BeatBorder/settings.json``); ``BEATBORDER_CONFIG`` overrides the path for tests.
"""

from __future__ import annotations

import json
import os
import tempfile
import threading
from dataclasses import asdict, dataclass, fields
from pathlib import Path
from typing import Callable, Dict, Iterable, List, Optional

from .color import RGB, encode_color, hex_rgb, parse_color, parse_hex

# ---------------------------------------------------------------------------
# Enum-like string constants and their Mac/Windows display metadata
# ---------------------------------------------------------------------------


class AnimationMode:
    MUSIC_SYNC = "musicSync"
    CONSTELLATION = "constellation"
    LUMN = "lumn"
    FLOW = "flow"
    IDLE = "idle"       # shown as "Calm"
    STILL = "still"
    ALL = (MUSIC_SYNC, CONSTELLATION, LUMN, FLOW, IDLE, STILL)

    TITLES = {
        MUSIC_SYNC: "Music Sync",
        CONSTELLATION: "Constellation",
        LUMN: "Lumn",
        FLOW: "Flow",
        IDLE: "Calm",
        STILL: "Still",
    }
    SUBTITLES = {
        MUSIC_SYNC: "Pulses with the beat of what's playing",
        CONSTELLATION: "Stars link and twinkle around the rim with the beat",
        LUMN: "Wide, soft album-color wash that swells to the beat",
        FLOW: "Colors drift around the screen",
        IDLE: "Slow, gentle breathing",
        STILL: "A steady glow",
    }
    TRAVEL_SPEED = {MUSIC_SYNC: 0.045, CONSTELLATION: 0.075, LUMN: 0.40, FLOW: 0.07, IDLE: 0.02, STILL: 0.0}
    FLOW_SPEED = {MUSIC_SYNC: 0.035, CONSTELLATION: 0.018, LUMN: 0.47, FLOW: 0.06, IDLE: 0.012, STILL: 0.0}

    @classmethod
    def title(cls, mode: str) -> str:
        return cls.TITLES.get(mode, cls.TITLES[cls.MUSIC_SYNC])

    @classmethod
    def subtitle(cls, mode: str) -> str:
        return cls.SUBTITLES.get(mode, cls.SUBTITLES[cls.MUSIC_SYNC])

    @classmethod
    def needs_beat(cls, mode: str) -> bool:
        return mode in (cls.MUSIC_SYNC, cls.CONSTELLATION, cls.LUMN)

    @classmethod
    def travel_speed(cls, mode: str) -> float:
        return cls.TRAVEL_SPEED.get(mode, 0.0)

    @classmethod
    def flow_speed(cls, mode: str) -> float:
        return cls.FLOW_SPEED.get(mode, 0.0)


class ColorStyle:
    TRUE_MATCH = "trueMatch"
    VIBRANT = "vibrant"
    TRUE_NEUTRALS = "trueNeutrals"
    ALL = (TRUE_MATCH, VIBRANT, TRUE_NEUTRALS)
    TITLES = {
        TRUE_MATCH: "True Match",
        VIBRANT: "Vibrant",
        TRUE_NEUTRALS: "True Whites & Blacks",
    }
    SUBTITLES = {
        TRUE_MATCH: "Faithful wide-gamut album colors without white haze",
        VIBRANT: "Vivid, high-chroma color boost across the border",
        TRUE_NEUTRALS: "Faithful album colors with pure white and true black preserved exactly",
    }

    @classmethod
    def title(cls, style: str) -> str:
        return cls.TITLES.get(style, cls.TITLES[cls.VIBRANT])

    @classmethod
    def subtitle(cls, style: str) -> str:
        return cls.SUBTITLES.get(style, cls.SUBTITLES[cls.VIBRANT])


class ColorSource:
    ALBUM = "album"
    CUSTOM = "custom"
    SUNSET = "sunset"
    OCEAN = "ocean"
    NEON = "neon"
    AURORA = "aurora"
    MONO = "mono"
    TRUE_WHITE = "trueWhite"
    TRUE_BLACK = "trueBlack"
    ALL = (ALBUM, CUSTOM, SUNSET, OCEAN, NEON, AURORA, MONO, TRUE_WHITE, TRUE_BLACK)
    TITLES = {
        ALBUM: "Album Art",
        CUSTOM: "Custom Gradient",
        SUNSET: "Sunset",
        OCEAN: "Ocean",
        NEON: "Neon",
        AURORA: "Aurora",
        MONO: "Moonlight",
        TRUE_WHITE: "True White",
        TRUE_BLACK: "True Black",
    }
    PRESETS = {
        SUNSET: (0xFF5E62, 0xFF9966, 0xFFC371, 0xFF4E8A),
        OCEAN: (0x00C6FF, 0x0072FF, 0x00F5D4, 0x3A86FF),
        NEON: (0xFF00E5, 0x00F0FF, 0x7B2FFF, 0xFF2E63),
        AURORA: (0x00FFA3, 0x03E1FF, 0xDC1FFF, 0x00FF6A),
        MONO: (0x9BB4FF, 0x6E8EFF, 0xC2D1FF, 0x88A5FF),
        TRUE_WHITE: (0xFFFFFF,),
        TRUE_BLACK: (0x000000,),
    }

    @classmethod
    def title(cls, source: str) -> str:
        return cls.TITLES.get(source, cls.TITLES[cls.ALBUM])

    @classmethod
    def preset(cls, source: str) -> Optional[List[RGB]]:
        values = cls.PRESETS.get(source)
        if values is None:
            return None
        return [hex_rgb(v) for v in values]


class Quality:
    LOW = "low"
    NORMAL = "normal"
    EXTREME = "extreme"
    ALL = (LOW, NORMAL, EXTREME)
    TITLES = {LOW: "Battery Saver", NORMAL: "Balanced", EXTREME: "Maximum"}
    FRAME_RATES = {LOW: 30.0, NORMAL: 60.0, EXTREME: 120.0}
    HOPS = {LOW: 512, NORMAL: 256, EXTREME: 128}
    LEVELS = {LOW: 0, NORMAL: 1, EXTREME: 2}

    @classmethod
    def title(cls, quality: str) -> str:
        return cls.TITLES.get(quality, cls.TITLES[cls.NORMAL])

    @classmethod
    def frame_rate(cls, quality: str) -> float:
        return cls.FRAME_RATES.get(quality, 60.0)

    @classmethod
    def analysis_hop(cls, quality: str) -> int:
        return cls.HOPS.get(quality, 256)

    @classmethod
    def level(cls, quality: str) -> int:
        return cls.LEVELS.get(quality, 1)

    @classmethod
    def render_scale(cls, quality: str, backing: float) -> float:
        """Pixels per point for Native resolution; Low renders at half resolution on Retina."""
        return 1.0 if quality == cls.LOW else max(float(backing), 1.0)


class FrameRateLimit:
    """Frame-rate cap while music drives the light; ``infinite`` leaves it to the display."""

    INFINITE = "infinite"
    ALL = ("30", "60", "75", "90", "100", "120", "144", "165", "180", "240", "360", "480", INFINITE)
    TITLES = {key: ("Infinite" if key == "infinite" else "%s fps" % key) for key in ALL}

    @classmethod
    def title(cls, limit: str) -> str:
        return cls.TITLES.get(limit, cls.TITLES[cls.INFINITE])

    @classmethod
    def fps(cls, limit: str) -> Optional[float]:
        """Fixed cap in frames per second, or None for no software cap."""
        return None if limit == cls.INFINITE else float(limit)

    @classmethod
    def try_parse(cls, value) -> Optional[str]:
        if isinstance(value, bool) or value is None:
            return None
        if isinstance(value, (int, float)):
            text = str(int(value)) if float(value).is_integer() else str(value)
        elif isinstance(value, str):
            text = value.strip().lower()
        else:
            return None
        if not text:
            return None
        if text.startswith("fps"):
            text = text[3:]
        if text in ("infinite", "inf", "uncapped", "max"):
            return cls.INFINITE
        if text in cls.ALL:
            return text
        try:
            number = float(text)
        except ValueError:
            return None
        if number.is_integer() and str(int(number)) in cls.ALL:
            return str(int(number))
        return None

    @classmethod
    def normalize(cls, value) -> str:
        return cls.try_parse(value) or cls.INFINITE


class RenderResolution:
    """Resolution of the glow textures. ``native`` matches the display's backing resolution."""

    NATIVE = "native"
    P360 = "360p"
    P480 = "480p"
    P720 = "720p"
    P1080 = "1080p"
    K2 = "2k"
    K4 = "4k"
    K5 = "5k"
    K6 = "6k"
    K8 = "8k"
    ALL = (NATIVE, P360, P480, P720, P1080, K2, K4, K5, K6, K8)
    TITLES = {
        NATIVE: "Display (Native)",
        P360: "360p",
        P480: "480p",
        P720: "720p",
        P1080: "1080p",
        K2: "2K",
        K4: "4K",
        K5: "5K",
        K6: "6K",
        K8: "8K",
    }
    PIXEL_SIZES = {
        P360: (640, 360),
        P480: (854, 480),
        P720: (1280, 720),
        P1080: (1920, 1080),
        K2: (2560, 1440),
        K4: (3840, 2160),
        K5: (5120, 2880),
        K6: (6016, 3384),
        K8: (7680, 4320),
    }

    @classmethod
    def title(cls, resolution: str) -> str:
        return cls.TITLES.get(resolution, cls.TITLES[cls.NATIVE])

    @classmethod
    def target_long_edge(cls, resolution: str) -> Optional[int]:
        size = cls.PIXEL_SIZES.get(resolution)
        return max(size) if size is not None else None

    @classmethod
    def render_scale(cls, resolution: str, logical_width: float, logical_height: float,
                     backing: float, quality: str) -> float:
        """Pixels per point for the glow texture on a logical-size display.

        Fixed presets scale the screen's long edge to the preset's long edge, supersampling
        when the preset is larger than the display backing. Native follows the display and
        keeps the quality setting's Low rule. Mirrors macOS RenderResolution.renderScale.
        """
        target = cls.target_long_edge(resolution)
        if target is None:
            return Quality.render_scale(quality, backing)
        logical = max(float(logical_width), float(logical_height), 1.0)
        base = max(float(backing), 1.0)
        requested = target / logical
        max_scale = max(base * 4.0, 4.0)
        return min(max(requested, 0.125), max_scale)

    @classmethod
    def try_parse(cls, value) -> Optional[str]:
        if not isinstance(value, str):
            return None
        text = value.strip().lower()
        if not text:
            return None
        aliases = {
            "native": cls.NATIVE, "display": cls.NATIVE, "display (native)": cls.NATIVE,
            "360p": cls.P360, "360": cls.P360, "p360": cls.P360,
            "480p": cls.P480, "480": cls.P480, "p480": cls.P480,
            "720p": cls.P720, "720": cls.P720, "p720": cls.P720,
            "1080p": cls.P1080, "1080": cls.P1080, "p1080": cls.P1080,
            "2k": cls.K2, "1440p": cls.K2, "k2": cls.K2,
            "4k": cls.K4, "2160p": cls.K4, "k4": cls.K4,
            "5k": cls.K5, "k5": cls.K5,
            "6k": cls.K6, "k6": cls.K6,
            "8k": cls.K8, "4320p": cls.K8, "k8": cls.K8,
        }
        return aliases.get(text)

    @classmethod
    def normalize(cls, value) -> str:
        return cls.try_parse(value) or cls.NATIVE


class MusicSource:
    AUTOMATIC = "automatic"
    SPOTIFY = "spotify"
    APPLE_MUSIC = "appleMusic"
    ALL = (AUTOMATIC, SPOTIFY, APPLE_MUSIC)
    TITLES = {AUTOMATIC: "Automatic", SPOTIFY: "Spotify", APPLE_MUSIC: "Apple Music"}

    @classmethod
    def title(cls, source: str) -> str:
        return cls.TITLES.get(source, cls.TITLES[cls.AUTOMATIC])


class DisplayScope:
    ALL_DISPLAYS = "all"
    MAIN = "main"
    ALL = (ALL_DISPLAYS, MAIN)
    TITLES = {ALL_DISPLAYS: "All Displays", MAIN: "Main Display Only"}

    @classmethod
    def title(cls, scope: str) -> str:
        return cls.TITLES.get(scope, cls.TITLES[cls.ALL_DISPLAYS])


class ColorMatch:
    """Alias used by the LyricScreen pair of names (True Match/Vibrant)."""

    ALL = ColorStyle.ALL


# ---------------------------------------------------------------------------
# Settings data
# ---------------------------------------------------------------------------


@dataclass
class SettingsData:
    enabled: bool = True
    mode: str = AnimationMode.MUSIC_SYNC
    colorSource: str = ColorSource.ALBUM
    colorStyle: str = ColorStyle.VIBRANT
    whiteCoverAccents: bool = False
    intensity: float = 0.85            # 0.2 ... 1.5
    thickness: float = 60.0            # 20 ... 500
    sensitivity: float = 0.6           # "Beat Punch", 0 ... 1
    displays: str = DisplayScope.ALL_DISPLAYS
    hdr: bool = False
    customA: str = "#FF3CAC"
    customB: str = "#2B86C5"
    miniPlayer: bool = False
    syncOffset: float = 0.0            # ms, extra delay (Bluetooth needs +150..250)
    hideFromCapture: bool = False
    movingLights: bool = True
    equalizer: bool = True
    showInDock: bool = True
    quality: str = Quality.EXTREME
    frameRateLimit: str = FrameRateLimit.INFINITE
    resolution: str = RenderResolution.NATIVE
    reduceFlashing: bool = False
    musicSource: str = MusicSource.AUTOMATIC
    onboardingDone: bool = False       # the welcome window was completed (or skipped on upgrade)
    autoCheckUpdates: bool = True
    hideStarPrompt: bool = False       # "Star BeatBorder on GitHub" was dismissed in Settings

    def copy(self) -> "SettingsData":
        return SettingsData(**asdict(self))


# PascalCase keys from the Windows settings.json, for people moving a config across.
_WINDOWS_KEYS = {name[0].upper() + name[1:]: name for name in (f.name for f in fields(SettingsData))}

# Keys whose presence means BeatBorder ran here before (Settings.hasEarlierPreferences): someone
# upgrading skips the welcome window, like on the Mac.
EARLIER_PREFERENCE_KEYS = ("mode", "colorSource", "intensity", "thickness", "sensitivity",
                           "quality", "enabled", "showInDock", "miniPlayer", "syncOffset")


def _normalize_enum_values(values: Dict[str, object]) -> None:
    """Accept both Mac/Linux camelCase values and Windows C# PascalCase enum names."""
    maps = {
        "mode": {k.lower(): v for k, v in ((m, m) for m in AnimationMode.ALL)},
        "colorStyle": {v.lower(): v for v in ColorStyle.ALL},
        "colorSource": {v.lower(): v for v in ColorSource.ALL},
        "quality": {v.lower(): v for v in Quality.ALL},
        "musicSource": {v.lower(): v for v in MusicSource.ALL},
        "displays": {v.lower(): v for v in DisplayScope.ALL},
    }
    for key, table in maps.items():
        raw = values.get(key)
        if isinstance(raw, str) and raw.lower() in table:
            values[key] = table[raw.lower()]
    if "mode" in values and isinstance(values["mode"], str) and values["mode"].lower() == "calm":
        values["mode"] = AnimationMode.IDLE
    if "frameRateLimit" in values:
        parsed_fps = FrameRateLimit.try_parse(values["frameRateLimit"])
        if parsed_fps is not None:
            values["frameRateLimit"] = parsed_fps
    if "resolution" in values:
        parsed_res = RenderResolution.try_parse(values["resolution"])
        if parsed_res is not None:
            values["resolution"] = parsed_res


def clamp_settings(s: SettingsData) -> SettingsData:
    s.intensity = min(max(float(s.intensity), 0.2), 1.5)
    s.thickness = min(max(float(s.thickness), 20.0), 500.0)
    s.sensitivity = min(max(float(s.sensitivity), 0.0), 1.0)
    s.syncOffset = min(max(float(s.syncOffset), -100.0), 300.0)
    if s.mode not in AnimationMode.ALL:
        s.mode = AnimationMode.MUSIC_SYNC
    if s.colorStyle not in ColorStyle.ALL:
        s.colorStyle = ColorStyle.VIBRANT
    if s.colorSource not in ColorSource.ALL:
        s.colorSource = ColorSource.ALBUM
    if s.quality not in Quality.ALL:
        s.quality = Quality.EXTREME
    s.frameRateLimit = FrameRateLimit.normalize(s.frameRateLimit)
    s.resolution = RenderResolution.normalize(s.resolution)
    s.autoCheckUpdates = bool(s.autoCheckUpdates)
    if s.musicSource not in MusicSource.ALL:
        s.musicSource = MusicSource.AUTOMATIC
    if s.displays not in DisplayScope.ALL:
        s.displays = DisplayScope.ALL_DISPLAYS
    return s


def default_config_path() -> Path:
    override = os.environ.get("BEATBORDER_CONFIG")
    if override:
        return Path(override)
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    return Path(base) / "BeatBorder" / "settings.json"


class SettingsStore:
    """Thread-safe settings store. Published snapshots are never mutated again."""

    def __init__(self, path: Optional[Path] = None) -> None:
        self._path = Path(path) if path is not None and str(path) else default_config_path()
        self._lock = threading.RLock()
        self._listeners: List[Callable[[SettingsData], None]] = []
        self.has_earlier_preferences = False
        self._current = self._load()

    @property
    def path(self) -> Path:
        return self._path

    @property
    def current(self) -> SettingsData:
        with self._lock:
            return self._current

    def _load(self) -> SettingsData:
        try:
            if self._path.exists():
                raw = json.loads(self._path.read_text(encoding="utf-8"))
                if isinstance(raw, dict):
                    known = {f.name for f in fields(SettingsData)}
                    values = {}
                    for key, value in raw.items():
                        name = key if key in known else _WINDOWS_KEYS.get(key)
                        if name in known:
                            values[name] = value
                    self.has_earlier_preferences = any(k in values for k in EARLIER_PREFERENCE_KEYS)
                    _normalize_enum_values(values)
                    data = SettingsData(**{**asdict(SettingsData()), **values})
                    return clamp_settings(data)
        except Exception:
            pass
        return SettingsData()

    def update(self, **changes) -> SettingsData:
        with self._lock:
            copy = self._current.copy()
            for key, value in changes.items():
                if hasattr(copy, key):
                    setattr(copy, key, value)
            clamp_settings(copy)
            self._current = copy
            self._save(copy)
            listeners = list(self._listeners)
        for listener in listeners:
            try:
                listener(copy)
            except Exception:
                pass
        return copy

    def replace(self, data: SettingsData) -> SettingsData:
        with self._lock:
            copy = clamp_settings(data.copy())
            self._current = copy
            self._save(copy)
            listeners = list(self._listeners)
        for listener in listeners:
            try:
                listener(copy)
            except Exception:
                pass
        return copy

    def reset(self) -> SettingsData:
        return self.replace(SettingsData())

    def _save(self, data: SettingsData) -> None:
        try:
            self._path.parent.mkdir(parents=True, exist_ok=True)
            text = json.dumps(asdict(data), indent=2, sort_keys=False) + "\n"
            fd, tmp = tempfile.mkstemp(prefix=".settings-", dir=str(self._path.parent))
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as f:
                    f.write(text)
                os.replace(tmp, self._path)
            finally:
                if os.path.exists(tmp):
                    os.unlink(tmp)
        except Exception:
            pass

    def add_listener(self, listener: Callable[[SettingsData], None]) -> None:
        self._listeners.append(listener)

    def custom_a_color(self) -> RGB:
        return parse_color(self.current.customA) or SYSTEM_PINK

    def custom_b_color(self) -> RGB:
        return parse_color(self.current.customB) or SYSTEM_BLUE


# NSColor.systemPink / .systemBlue (light appearance), the Mac's fallbacks for unreadable colours.
SYSTEM_PINK = hex_rgb(0xFF2D55)
SYSTEM_BLUE = hex_rgb(0x007AFF)


# Process-wide store. Tests should construct SettingsStore(tmp_path) instead of touching it.
shared = SettingsStore()
