"""Portable BeatBorder themes, matching the macOS BeatBorderTheme and Windows ThemeIO JSON
schema (version 1, camelCase keys). Only appearance and beat-feel values travel; permissions,
displays and login items stay local.

Pure Python so it works without Qt and is covered by the Linux tests.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

from .color import encode_color, parse_hex
from .settings import (
    AnimationMode,
    ColorSource,
    ColorStyle,
    FrameRateLimit,
    Quality,
    RenderResolution,
    SettingsData,
    SettingsStore,
)

THEME_VERSION = 1

# Canonical camelCase keys and defaults, matching windows/src/Theme.cs and Sources/Theme.swift.
_DEFAULTS: Dict[str, Any] = {
    "version": THEME_VERSION,
    "name": "My BeatBorder",
    "mode": AnimationMode.MUSIC_SYNC,
    "colorSource": ColorSource.ALBUM,
    "colorStyle": ColorStyle.VIBRANT,
    "intensity": 0.85,
    "thickness": 60.0,
    "sensitivity": 0.6,
    "quality": Quality.EXTREME,
    "frameRateLimit": FrameRateLimit.INFINITE,
    "resolution": RenderResolution.NATIVE,
    "equalizer": True,
    "movingLights": True,
    "reduceFlashing": False,
    "whiteCoverAccents": False,
    "syncOffset": 0.0,
    "customA": "#FF3CAC",
    "customB": "#2B86C5",
    "hdr": None,
}

_LOWER_KEYS = {key.lower(): key for key in _DEFAULTS}


def _mode_key(mode: str) -> str:
    return mode if mode in AnimationMode.ALL else AnimationMode.MUSIC_SYNC


def _color_style_key(style: str) -> str:
    return style if style in ColorStyle.ALL else ColorStyle.VIBRANT


def _color_source_key(source: str) -> str:
    return source if source in ColorSource.ALL else ColorSource.ALBUM


def _quality_key(quality: str) -> str:
    return quality if quality in Quality.ALL else Quality.EXTREME


def from_settings(s: SettingsData, name: str = "My BeatBorder") -> Dict[str, Any]:
    """Build a version-1 theme dictionary from the current settings."""
    return {
        "version": THEME_VERSION,
        "name": name.strip() if isinstance(name, str) and name.strip() else "My BeatBorder",
        "mode": _mode_key(s.mode),
        "colorSource": _color_source_key(s.colorSource),
        "colorStyle": _color_style_key(s.colorStyle),
        "intensity": float(s.intensity),
        "thickness": float(s.thickness),
        "sensitivity": float(s.sensitivity),
        "quality": _quality_key(s.quality),
        "frameRateLimit": FrameRateLimit.normalize(s.frameRateLimit),
        "resolution": RenderResolution.normalize(s.resolution),
        "equalizer": bool(s.equalizer),
        "movingLights": bool(s.movingLights),
        "reduceFlashing": bool(s.reduceFlashing),
        "whiteCoverAccents": bool(s.whiteCoverAccents),
        "syncOffset": float(s.syncOffset),
        "customA": s.customA,
        "customB": s.customB,
    }


def to_json(theme: Dict[str, Any]) -> str:
    data = dict(theme)
    if data.get("hdr") is None:
        data.pop("hdr", None)
    return json.dumps(data, indent=2, ensure_ascii=False) + "\n"


def export_json(s: SettingsData, name: str = "My BeatBorder") -> str:
    return to_json(from_settings(s, name))


def parse(text: str) -> Dict[str, Any]:
    """Read a theme from JSON and validate its version. Raises ValueError on bad input."""
    try:
        raw = json.loads(text)
    except Exception as exc:
        raise ValueError("Not valid JSON: %s" % exc) from exc
    if not isinstance(raw, dict) or not raw:
        raise ValueError("Empty theme file.")
    values: Dict[str, Any] = {}
    for key, value in raw.items():
        canonical = _LOWER_KEYS.get(str(key).lower())
        if canonical is not None:
            values[canonical] = value
    try:
        version = int(values.get("version", THEME_VERSION))
    except Exception:
        version = -1
    if version != THEME_VERSION:
        raise ValueError(
            "The file uses theme version %s; this build understands version %s."
            % (values.get("version"), THEME_VERSION))
    theme = dict(_DEFAULTS)
    theme.update(values)
    theme["version"] = THEME_VERSION
    if not isinstance(theme.get("name"), str) or not theme["name"].strip():
        theme["name"] = "My BeatBorder"
    # Defaults for missing optional fields keep old/hand-edited theme files usable.
    for key in ("intensity", "thickness", "sensitivity", "syncOffset"):
        try:
            theme[key] = float(theme[key])
        except Exception:
            theme[key] = float(_DEFAULTS[key])
    for key in ("equalizer", "movingLights", "reduceFlashing", "whiteCoverAccents"):
        theme[key] = bool(theme.get(key, _DEFAULTS[key]))
    for key in ("mode", "colorSource", "colorStyle", "quality", "frameRateLimit",
                "resolution", "customA", "customB"):
        if not isinstance(theme.get(key), str):
            theme[key] = _DEFAULTS[key]
    return theme


def _parse_mode(raw: Optional[str]) -> Optional[str]:
    text = (raw or "").strip().lower().replace("_", "")
    return {
        "musicsync": AnimationMode.MUSIC_SYNC,
        "constellation": AnimationMode.CONSTELLATION,
        "lumn": AnimationMode.LUMN,
        "flow": AnimationMode.FLOW,
        "idle": AnimationMode.IDLE,
        "calm": AnimationMode.IDLE,
        "still": AnimationMode.STILL,
    }.get(text)


def _parse_color_style(raw: Optional[str]) -> Optional[str]:
    text = (raw or "").strip().lower().replace("_", "")
    return {
        "truematch": ColorStyle.TRUE_MATCH,
        "vibrant": ColorStyle.VIBRANT,
        "trueneutrals": ColorStyle.TRUE_NEUTRALS,
        "truewhitesblacks": ColorStyle.TRUE_NEUTRALS,
    }.get(text)


def _parse_color_source(raw: Optional[str]) -> Optional[str]:
    text = (raw or "").strip().lower().replace("_", "")
    return {
        "album": ColorSource.ALBUM,
        "albumart": ColorSource.ALBUM,
        "custom": ColorSource.CUSTOM,
        "customgradient": ColorSource.CUSTOM,
        "sunset": ColorSource.SUNSET,
        "ocean": ColorSource.OCEAN,
        "neon": ColorSource.NEON,
        "aurora": ColorSource.AURORA,
        "mono": ColorSource.MONO,
        "moonlight": ColorSource.MONO,
        "truewhite": ColorSource.TRUE_WHITE,
        "trueblack": ColorSource.TRUE_BLACK,
    }.get(text)


def _parse_quality(raw: Optional[str]) -> Optional[str]:
    text = (raw or "").strip().lower().replace("_", "")
    return {
        "low": Quality.LOW,
        "batterysaver": Quality.LOW,
        "normal": Quality.NORMAL,
        "balanced": Quality.NORMAL,
        "extreme": Quality.EXTREME,
        "maximum": Quality.EXTREME,
    }.get(text)


def apply_theme(store: SettingsStore, theme: Dict[str, Any]) -> SettingsData:
    """Apply a parsed theme to a SettingsStore, clamping values like Mac/Windows."""
    if int(theme.get("version", 0)) != THEME_VERSION:
        raise ValueError("Unsupported theme version.")
    changes: Dict[str, Any] = {}
    mode = _parse_mode(theme.get("mode"))
    if mode is not None:
        changes["mode"] = mode
    source = _parse_color_source(theme.get("colorSource"))
    if source is not None:
        changes["colorSource"] = source
    style = _parse_color_style(theme.get("colorStyle"))
    if style is not None:
        changes["colorStyle"] = style
    quality = _parse_quality(theme.get("quality"))
    if quality is not None:
        changes["quality"] = quality
    fps = FrameRateLimit.try_parse(theme.get("frameRateLimit"))
    if fps is not None:
        changes["frameRateLimit"] = fps
    resolution = RenderResolution.try_parse(theme.get("resolution"))
    if resolution is not None:
        changes["resolution"] = resolution
    try:
        changes["intensity"] = min(max(float(theme.get("intensity", 0.85)), 0.2), 1.5)
        changes["thickness"] = min(max(float(theme.get("thickness", 60.0)), 20.0), 500.0)
        changes["sensitivity"] = min(max(float(theme.get("sensitivity", 0.6)), 0.0), 1.0)
        changes["syncOffset"] = min(max(float(theme.get("syncOffset", 0.0)), -100.0), 300.0)
    except (TypeError, ValueError):
        pass
    for key in ("equalizer", "movingLights", "reduceFlashing", "whiteCoverAccents"):
        if key in theme:
            changes[key] = bool(theme[key])
    custom_a = parse_hex(theme.get("customA")) if isinstance(theme.get("customA"), str) else None
    if custom_a is not None:
        changes["customA"] = encode_color(custom_a).upper()
    custom_b = parse_hex(theme.get("customB")) if isinstance(theme.get("customB"), str) else None
    if custom_b is not None:
        changes["customB"] = encode_color(custom_b).upper()
    return store.update(**changes)


def export_file(path: str, s: SettingsData, name: str = "My BeatBorder") -> None:
    safe = name.strip() if isinstance(name, str) and name.strip() else "My BeatBorder"
    Path(path).write_text(export_json(s, safe), encoding="utf-8")


def import_file(path: str, store: SettingsStore) -> Tuple[bool, str, str]:
    """Read and apply a theme file. Returns (ok, user-facing message, theme name)."""
    try:
        theme = parse(Path(path).read_text(encoding="utf-8"))
        apply_theme(store, theme)
        return True, 'Imported "%s".' % theme["name"], str(theme["name"])
    except Exception as exc:
        return (False,
                "Couldn't read that theme. Choose a .beatborder.json file exported from BeatBorder.\n\n%s" % exc,
                "")
