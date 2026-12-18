"""Portable BeatBorder themes, the macOS ``BeatBorderTheme`` (Sources/Theme.swift) on Linux.

A theme is a version-1 JSON file with camelCase keys. Only appearance and beat-feel values
travel; permissions, displays and login items stay on this computer. Reading follows the Mac's
``JSONDecoder``: every non-optional key must be present with the right JSON type
(``frameRateLimit``, ``resolution`` and ``hdr`` may be missing), unknown enum values are ignored
and numbers are clamped when applied. Export writes every key, pretty-printed with sorted keys
like the Mac's ``[.prettyPrinted, .sortedKeys]`` encoder.

Pure Python so it works without Qt and is covered by the Linux tests.
"""

from __future__ import annotations

import json
import math
import os
import tempfile
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

from .color import parse_color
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
DEFAULT_NAME = "My BeatBorder"

# Alert titles and texts, as ThemeIO shows them on the Mac.
EXPORT_FAILED_TITLE = "Couldn't export the theme"
READ_FAILED_TITLE = "Couldn't read that theme"
READ_FAILED_TEXT = "Choose a .beatborder.json file exported from BeatBorder."
NEWER_TITLE = "This theme needs a newer BeatBorder"
SAVE_PANEL_TITLE = "Export BeatBorder Theme"
OPEN_PANEL_TITLE = "Import BeatBorder Theme"

# Foundation's wording for DecodingError, so the alert reads the same.
_MISSING = "The data couldn\u2019t be read because it is missing."
_WRONG_FORMAT = "The data couldn\u2019t be read because it isn\u2019t in the correct format."

# key -> (JSON type, required)
_SCHEMA: Dict[str, Tuple[str, bool]] = {
    "version": ("int", True),
    "name": ("str", True),
    "mode": ("str", True),
    "colorSource": ("str", True),
    "colorStyle": ("str", True),
    "intensity": ("number", True),
    "thickness": ("number", True),
    "sensitivity": ("number", True),
    "quality": ("str", True),
    "frameRateLimit": ("str", False),
    "resolution": ("str", False),
    "equalizer": ("bool", True),
    "movingLights": ("bool", True),
    "reduceFlashing": ("bool", True),
    "whiteCoverAccents": ("bool", True),
    "syncOffset": ("number", True),
    "customA": ("str", True),
    "customB": ("str", True),
    "hdr": ("bool", False),
}


class ThemeError(ValueError):
    """A theme that can't be imported: ``title`` and ``message`` are the Mac alert's texts."""

    def __init__(self, title: str, message: str) -> None:
        super().__init__(message)
        self.title = title
        self.message = message


def from_settings(s: SettingsData, name: str = DEFAULT_NAME) -> Dict[str, Any]:
    """BeatBorderTheme(settings:name:)."""
    return {
        "version": THEME_VERSION,
        "name": name,
        "mode": s.mode,
        "colorSource": s.colorSource,
        "colorStyle": s.colorStyle,
        "intensity": float(s.intensity),
        "thickness": float(s.thickness),
        "sensitivity": float(s.sensitivity),
        "quality": s.quality,
        "frameRateLimit": FrameRateLimit.normalize(s.frameRateLimit),
        "resolution": RenderResolution.normalize(s.resolution),
        "equalizer": bool(s.equalizer),
        "movingLights": bool(s.movingLights),
        "reduceFlashing": bool(s.reduceFlashing),
        "whiteCoverAccents": bool(s.whiteCoverAccents),
        "syncOffset": float(s.syncOffset),
        "customA": s.customA,
        "customB": s.customB,
        "hdr": bool(s.hdr),
    }


def _number(value: float) -> str:
    """A Double the way JSONEncoder writes it: integral values without a fraction."""
    if math.isfinite(value) and float(value).is_integer() and abs(value) < 1e15:
        return str(int(value))
    return repr(float(value))


def to_json(theme: Dict[str, Any]) -> str:
    """JSONEncoder with [.prettyPrinted, .sortedKeys]: two-space indent and " : " separators."""
    lines = []
    keys = sorted(k for k, v in theme.items() if v is not None)
    for i, key in enumerate(keys):
        value = theme[key]
        if isinstance(value, bool):
            text = "true" if value else "false"
        elif isinstance(value, int):
            text = str(value)
        elif isinstance(value, float):
            text = _number(value)
        else:
            text = json.dumps(value, ensure_ascii=False).replace("/", "\\/")
        lines.append('  %s : %s%s' % (json.dumps(key), text, "," if i < len(keys) - 1 else ""))
    return "{\n" + "\n".join(lines) + "\n}"


def export_json(s: SettingsData, name: str = DEFAULT_NAME) -> str:
    return to_json(from_settings(s, name))


def _type_ok(value: Any, kind: str) -> bool:
    if kind == "bool":
        return isinstance(value, bool)
    if kind == "str":
        return isinstance(value, str)
    if kind == "int":
        if isinstance(value, bool):
            return False
        return isinstance(value, int) or (isinstance(value, float) and value.is_integer())
    if kind == "number":
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    return False


def parse(text: str) -> Dict[str, Any]:
    """Decode a theme like JSONDecoder().decode(BeatBorderTheme.self) and check its version.

    Raises ThemeError with the Mac alert's title and message."""
    try:
        raw = json.loads(text)
    except Exception:
        raise ThemeError(READ_FAILED_TITLE, READ_FAILED_TEXT + "\n\n" + _WRONG_FORMAT)
    if not isinstance(raw, dict):
        raise ThemeError(READ_FAILED_TITLE, READ_FAILED_TEXT + "\n\n" + _WRONG_FORMAT)
    theme: Dict[str, Any] = {}
    for key, (kind, required) in _SCHEMA.items():
        if key not in raw or raw[key] is None:
            if required:
                raise ThemeError(READ_FAILED_TITLE, READ_FAILED_TEXT + "\n\n" + _MISSING)
            theme[key] = None
            continue
        value = raw[key]
        if not _type_ok(value, kind):
            raise ThemeError(READ_FAILED_TITLE, READ_FAILED_TEXT + "\n\n" + _WRONG_FORMAT)
        if kind == "int":
            value = int(value)
        elif kind == "number":
            value = float(value)
        theme[key] = value
    if theme["version"] != THEME_VERSION:
        raise ThemeError(NEWER_TITLE, "The file uses theme version %d; this build understands version %d."
                         % (theme["version"], THEME_VERSION))
    return theme


def apply_theme(store: SettingsStore, theme: Dict[str, Any]) -> SettingsData:
    """BeatBorderTheme.apply(to:): unknown enum values are skipped, numbers clamped."""
    changes: Dict[str, Any] = {}
    if theme.get("mode") in AnimationMode.ALL:
        changes["mode"] = theme["mode"]
    if theme.get("colorSource") in ColorSource.ALL:
        changes["colorSource"] = theme["colorSource"]
    if theme.get("colorStyle") in ColorStyle.ALL:
        changes["colorStyle"] = theme["colorStyle"]
    if theme.get("quality") in Quality.ALL:
        changes["quality"] = theme["quality"]
    if theme.get("frameRateLimit") in FrameRateLimit.ALL:
        changes["frameRateLimit"] = theme["frameRateLimit"]
    if theme.get("resolution") in RenderResolution.ALL:
        changes["resolution"] = theme["resolution"]
    changes["intensity"] = min(max(float(theme["intensity"]), 0.2), 1.5)
    changes["thickness"] = min(max(float(theme["thickness"]), 20.0), 500.0)
    changes["sensitivity"] = min(max(float(theme["sensitivity"]), 0.0), 1.0)
    changes["syncOffset"] = min(max(float(theme["syncOffset"]), -100.0), 300.0)
    for key in ("equalizer", "movingLights", "reduceFlashing", "whiteCoverAccents"):
        changes[key] = bool(theme[key])
    for key in ("customA", "customB"):
        value = theme.get(key)
        if isinstance(value, str) and parse_color(value) is not None:
            changes[key] = value.strip()
    if isinstance(theme.get("hdr"), bool):
        changes["hdr"] = theme["hdr"]
    return store.update(**changes)


def safe_name(name: str) -> str:
    """ThemeIO.safeName: the file name offered in the save dialog."""
    trimmed = (name or "").strip()
    safe = trimmed.replace("/", "-").replace(":", "-")
    return safe if safe else "BeatBorder Theme"


def file_name(name: str = DEFAULT_NAME) -> str:
    return safe_name(name) + ".beatborder.json"


def export_file(path: str, s: SettingsData, name: str = DEFAULT_NAME) -> None:
    """Write atomically, like Data.write(to:options: .atomic). Raises OSError on failure."""
    target = Path(path)
    data = export_json(s, name)
    fd, tmp = tempfile.mkstemp(prefix=".beatborder-theme-", dir=str(target.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(data)
        os.replace(tmp, target)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def read_file(path: str) -> Dict[str, Any]:
    """ThemeIO.importTheme after the open panel. Raises ThemeError."""
    try:
        text = Path(path).read_text(encoding="utf-8")
    except UnicodeDecodeError:
        raise ThemeError(READ_FAILED_TITLE, READ_FAILED_TEXT + "\n\n" + _WRONG_FORMAT)
    except OSError:
        raise ThemeError(READ_FAILED_TITLE, READ_FAILED_TEXT + "\n\nThe file \u201c%s\u201d couldn\u2019t be opened."
                         % Path(path).name)
    return parse(text)


def import_file(path: str, store: SettingsStore) -> Tuple[bool, str, str]:
    """Read and apply a theme file. Returns (ok, alert title, alert message); a successful import
    is silent on the Mac, so both texts are empty then."""
    try:
        theme = read_file(path)
    except ThemeError as exc:
        return False, exc.title, exc.message
    apply_theme(store, theme)
    return True, "", ""
