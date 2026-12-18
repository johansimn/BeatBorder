"""Platform-free tray menu structure shared by the Linux tray UI and parity tests.

It is the Mac's StatusMenu item for item: the now-playing row (or "Open <App>"), the playback
controls, Light On, the Animation and Colors submenus, the inline Glow slider, the Beat Sync
status line, Check for Updates…, Settings… and Quit. Everything else lives in Settings, like on
the Mac.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, List, Optional

from .settings import AnimationMode, ColorSource, ColorStyle, SettingsData


@dataclass
class MenuEntry:
    label: str = ""
    action: str = ""                 # identifier understood by the tray UI
    value: Any = None
    checked: bool = False
    enabled: bool = True
    separator: bool = False
    subtitle: Optional[str] = None
    children: List["MenuEntry"] = field(default_factory=list)
    swatch: Optional[str] = None     # "album", "custom" or "preset:<name>"
    kind: str = "item"               # "item", "nowPlaying", "controls", "slider" or "status"
    shortcut: str = ""               # shown like the Mac's key equivalents (Ctrl on Linux)
    icon: str = ""                   # "waveform" or "warning" on the status line


def _item(label: str, action: str = "", value: Any = None, *, checked: bool = False,
          enabled: bool = True, subtitle: Optional[str] = None, swatch: Optional[str] = None,
          children: Optional[List[MenuEntry]] = None, kind: str = "item", shortcut: str = "",
          icon: str = "") -> MenuEntry:
    return MenuEntry(label=label, action=action, value=value, checked=checked, enabled=enabled,
                     subtitle=subtitle, swatch=swatch, children=children or [], kind=kind,
                     shortcut=shortcut, icon=icon)


def glow_label(value: float) -> str:
    """The Glow slider's value: 1.5 shows as 100 %."""
    return "%d %%" % int(_round(value / 1.5 * 100))


def punch_label(value: float) -> str:
    return "No flashes" if value < 0.01 else "%d %%" % int(_round(value * 100))


def timing_label(value: float) -> str:
    ms = int(_round(value))
    if ms == 0:
        return "Automatic"
    return "%d ms %s" % (abs(ms), "earlier" if ms < 0 else "later")


def width_label(value: float) -> str:
    return "%d pt" % int(_round(value))


def _round(x: float) -> float:
    """Swift's rounded(): halves away from zero."""
    import math
    return math.floor(x + 0.5) if x >= 0 else -math.floor(-x + 0.5)


def menu_status_text(state: str, message: str, app: str, player_running: bool, needs_beat: bool) -> str:
    """StatusMenu.audioStatusItem's title."""
    if state == "listening":
        return "Beat Sync: listening to %s" % app
    if state == "waiting":
        return "Beat Sync: press play in %s" % app if player_running else "Beat Sync: waiting for music"
    if state == "silent":
        return "Beat Sync: ready"
    if state == "failed":
        return "Beat Sync unavailable: %s" % message
    return "Beat Sync: off" if needs_beat else "Beat Sync: off (choose Music Sync, Constellation or Lumn)"


def settings_status_text(state: str, message: str, app: str, needs_beat: bool) -> str:
    """The Beat section's status line in Settings."""
    if state == "listening":
        return "Listening to %s" % app
    if state == "waiting":
        return "Waiting for music"
    if state == "silent":
        return "Ready"
    if state == "failed":
        return message
    return "Off" if needs_beat else "Off (choose Music Sync, Constellation or Lumn)"


def tooltip(enabled: bool) -> str:
    return ("BeatBorder is on \u2014 click to turn off, right-click for more" if enabled
            else "BeatBorder is off \u2014 click to turn on, right-click for more")


def build_menu(s: SettingsData, *, track_title: str = "", track_artist: str = "",
               has_track: bool = False, is_playing: bool = False, player_running: bool = False,
               active_app: str = "Spotify", open_app: Optional[str] = None,
               audio_state: str = "off", audio_message: str = "") -> List[MenuEntry]:
    entries: List[MenuEntry] = []

    # Now playing, or what to do about it.
    if has_track:
        entries.append(_item(track_title, subtitle=track_artist, enabled=False, kind="nowPlaying"))
    elif player_running:
        entries.append(_item("%s isn't playing anything" % active_app, enabled=False))
    elif open_app:
        entries.append(_item("Open %s" % open_app, "player.open"))
    else:
        entries.append(_item("Install Spotify or Apple Music to sync with music", enabled=False))
    if has_track or player_running:
        entries.append(_item("", "", is_playing, kind="controls"))
    entries.append(MenuEntry(separator=True))

    entries.append(_item("Light On", "settings.toggleEnabled", checked=s.enabled, shortcut="L"))

    anim = [_item(AnimationMode.title(m), "settings.set", ("mode", m), checked=s.mode == m,
                  subtitle=AnimationMode.subtitle(m))
            for m in AnimationMode.ALL]
    entries.append(_item("Animation", "submenu", children=anim))

    colors: List[MenuEntry] = []
    for style in ColorStyle.ALL:
        colors.append(_item(ColorStyle.title(style), "settings.set", ("colorStyle", style),
                            checked=s.colorStyle == style, subtitle=ColorStyle.subtitle(style)))
    colors.append(MenuEntry(separator=True))
    for c in ColorSource.ALL:
        swatch = ("album" if c == ColorSource.ALBUM else "custom" if c == ColorSource.CUSTOM
                  else "preset:" + c)
        colors.append(_item(ColorSource.title(c), "settings.set", ("colorSource", c),
                            checked=s.colorSource == c, swatch=swatch))
        if c in (ColorSource.CUSTOM, ColorSource.ALBUM):
            colors.append(MenuEntry(separator=True))
    colors.append(MenuEntry(separator=True))
    colors.append(_item("Pick Gradient Start Color\u2026", "color.pick", 0))
    colors.append(_item("Pick Gradient End Color\u2026", "color.pick", 1))
    entries.append(_item("Colors", "submenu", children=colors))

    entries.append(_item("Glow", "settings.slider", ("intensity", 0.2, 1.5), kind="slider",
                         subtitle=glow_label(s.intensity)))
    entries.append(MenuEntry(separator=True))

    status = menu_status_text(audio_state, audio_message, active_app, player_running,
                              AnimationMode.needs_beat(s.mode))
    icon = "waveform" if audio_state == "listening" else "warning" if audio_state == "failed" else ""
    entries.append(_item(status, enabled=False, kind="status", icon=icon))
    entries.append(MenuEntry(separator=True))
    entries.append(_item("Check for Updates\u2026", "updates.check"))
    entries.append(_item("Settings\u2026", "window.settings", shortcut=","))
    entries.append(_item("Quit BeatBorder", "app.quit", shortcut="Q"))
    return entries
