"""Every text the Linux windows show, next to the Mac's (SettingsWindow.swift, Welcome.swift,
MiniPlayer.swift). Plain data, so tests can check it without Qt.

Texts are the Mac's word for word, except where the Mac names something only macOS has (the menu
bar, Low Power Mode, Retina, System Settings, Display P3 output): there the Linux equivalent is
named instead, the same way the Windows port does it.
"""

from __future__ import annotations

import math
from typing import Sequence

from .settings import AnimationMode, FrameRateLimit, Quality, RenderResolution

SETTINGS_TITLE = "BeatBorder Settings"
SETTINGS_SIZE = (480, 720)
SETTINGS_MIN_HEIGHT = 500

STAR_LINK = "Star BeatBorder on GitHub"
STAR_URL = "https://github.com/johansimn/BeatBorder"

SHOW_IN_DOCK_HELP = ("Linux has no Dock icon for BeatBorder: click the tray icon to turn the "
                     "light on or off.")
WHITE_COVER_HELP = "Uses the cover\u2019s accent colors across the rim when white covers most of the artwork."
HDR_HELP = "HDR glow is macOS-only."
HIDE_CAPTURE_HELP = "Best effort: some recording apps capture every window regardless."
HIDE_CAPTURE_NOTE = ("Not available on Linux: X11 and Wayland screen recorders capture every "
                     "window, so this setting only travels with your settings.")
UPDATES_CAPTION = "BeatBorder checks GitHub for a newer release once a day."
THEME_CAPTION = ("Save your look as a small JSON file, or import one someone shared. Themes carry "
                 "colors, animation, width, glow, quality, frame rate, resolution and beat feel; "
                 "displays and startup settings stay on this computer.")
REDUCE_FLASHING_FOOTER = ("The light never flashes more than three times a second. Reduce Flashing "
                          "makes every change gentle; it's also on whenever animations are turned "
                          "off in your desktop settings.")


def _round(x: float) -> int:
    return int(math.floor(x + 0.5) if x >= 0 else -math.floor(-x + 0.5))


def width_title(mode: str) -> str:
    return "Thickness" if mode == AnimationMode.LUMN else "Width"


def moving_lights_help(mode: str) -> str:
    return ("Show a shooting star along the rim." if mode == AnimationMode.CONSTELLATION
            else "Bright lights that travel around the rim.")


def equalizer_help(mode: str) -> str:
    return ("Used by the neon modes." if mode in (AnimationMode.LUMN, AnimationMode.CONSTELLATION)
            else "Bass at the bottom of the screen, highs at the top.")


def quality_note(q: str) -> str:
    if q == Quality.LOW:
        return ("Lower shader detail and half-resolution Native rendering on high-DPI displays. "
                "Easiest on the battery.")
    if q == Quality.NORMAL:
        return "Standard shader detail and beat analysis."
    return "Highest shader detail and fastest beat analysis. 16-bit Display P3 color is macOS-only."


def frame_rate_note(limit: str) -> str:
    if limit == FrameRateLimit.INFINITE:
        return ("No software cap. Runs at your display's maximum refresh rate while the light moves; "
                "slow rest states stay low. The Power Saver profile still applies.")
    return ("Caps the light at %s fps while music plays, limited by your display. The Power Saver "
            "profile still applies." % limit)


def resolution_note(r: str) -> str:
    if r == RenderResolution.NATIVE:
        return "Matches your display's native resolution."
    if r in (RenderResolution.K4, RenderResolution.K5, RenderResolution.K6, RenderResolution.K8):
        return ("Renders the glow at %s and supersamples on smaller displays when needed. Uses more "
                "CPU and memory." % RenderResolution.title(r))
    return "Renders the glow at %s and scales the long edge to it." % RenderResolution.title(r)


def time_text(seconds: float) -> str:
    """Mini player times: m:ss, or h:mm:ss from an hour."""
    s = int(math.floor(max(seconds, 0.0)))
    if s >= 3600:
        return "%d:%02d:%02d" % (s // 3600, s // 60 % 60, s % 60)
    return "%d:%02d" % (s // 60, s % 60)


def app_list(installed: Sequence[str]) -> str:
    return " and ".join(installed) if installed else "Spotify or Apple Music"


# ------------------------------------------------------------------------------------ welcome

WELCOME_TITLE = "Welcome to BeatBorder"
WELCOME_SUBTITLE = ("A neon glow around your screen in the colors of what's playing, moving with the "
                    "music. Two quick steps make it work.")
WELCOME_STEP1 = "See what's playing"
WELCOME_STEP2 = "Move with the beat"
WELCOME_LOGIN = "Open BeatBorder when I log in"
WELCOME_FOOTER = "Click the tray icon to turn the light on or off; right-click it for more."
WELCOME_SIZE = (520, 560)


def welcome_step1_detail(apps: str) -> str:
    return ("BeatBorder reads the song and its album art from %s, and lets you play, pause and "
            "skip from the tray." % apps)


def welcome_step2_detail(apps: str) -> str:
    return ("BeatBorder listens to %s only, live and in memory. Nothing is recorded or saved."
            % apps)


def welcome_no_player() -> str:
    return "Install Spotify or Cider (Apple Music), then come back."


def welcome_opening(name: str) -> str:
    return "Opening %s\u2026 press Allow again once it's open." % name


def welcome_press_play(app: str) -> str:
    return "Press play in %s and the light starts moving." % app
