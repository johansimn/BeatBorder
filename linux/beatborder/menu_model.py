"""Platform-free tray/menu structure shared by the Linux tray UI and parity tests.

Labels, subtitles and preset values mirror BeatBorder's Windows TrayApp menu and the Mac
StatusMenu; the Linux tray renders these entries with the same checks and actions.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, List, Optional

from .settings import (
    AnimationMode,
    ColorSource,
    ColorStyle,
    DisplayScope,
    FrameRateLimit,
    MusicSource,
    Quality,
    RenderResolution,
    SettingsData,
)

GLOW_CHOICES = (("Soft", 0.45), ("Medium", 0.85), ("Bright", 1.15), ("Brightest", 1.5))
WIDTH_CHOICES = (("Thin", 30.0), ("Medium", 60.0), ("Wide", 120.0), ("Very Wide", 240.0))
PUNCH_CHOICES = (("Off (no flashes)", 0.0), ("Soft", 0.3), ("Medium", 0.6), ("Hard", 1.0))
DELAY_CHOICES = (-50.0, 0.0, 50.0, 100.0, 150.0, 200.0, 250.0, 300.0)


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
    swatch: Optional[str] = None     # e.g. "album", "custom", "preset:<name>"


def _item(label: str, action: str, value: Any = None, *, checked: bool = False,
          enabled: bool = True, subtitle: Optional[str] = None, swatch: Optional[str] = None,
          children: Optional[List[MenuEntry]] = None) -> MenuEntry:
    return MenuEntry(label=label, action=action, value=value, checked=checked, enabled=enabled,
                     subtitle=subtitle, swatch=swatch, children=children or [])


def delay_label(value: float) -> str:
    if abs(value) < 0.01:
        return "None"
    sign = "+" if value > 0 else "\u2212"
    text = "%s%d ms" % (sign, abs(int(round(value))))
    if abs(value - 200) < 0.5:
        text += " (Bluetooth headphones)"
    return text


def build_menu(s: SettingsData, *, track_title: str = "", track_artist: str = "",
               has_track: bool = False, is_playing: bool = False, session_app: str = "",
               status: str = "", start_with_login: bool = False) -> List[MenuEntry]:
    entries: List[MenuEntry] = []
    if has_track:
        entries.append(_item("%s\n%s" % (track_title, track_artist), "", enabled=False))
        entries.append(_item("\u23ee  Previous", "player.previous"))
        entries.append(_item("\u23f8  Pause" if is_playing else "\u25b6  Play", "player.playPause"))
        entries.append(_item("\u23ed  Next", "player.next"))
    elif session_app:
        entries.append(_item("%s isn't playing anything" % session_app, "", enabled=False))
    else:
        entries.append(_item("Open Spotify or Apple Music to sync with music", "", enabled=False))
    entries.append(MenuEntry(separator=True))
    entries.append(_item("Light On", "settings.toggleEnabled", checked=s.enabled))

    anim = []
    for m in AnimationMode.ALL:
        anim.append(_item("%s \u2014 %s" % (AnimationMode.title(m), AnimationMode.subtitle(m)),
                          "settings.set", ("mode", m), checked=s.mode == m, subtitle=AnimationMode.subtitle(m)))
    entries.append(_item("Animation", "submenu", children=anim))

    colors = []
    for style in ColorStyle.ALL:
        colors.append(_item(ColorStyle.title(style), "settings.set", ("colorStyle", style),
                            checked=s.colorStyle == style, subtitle=ColorStyle.subtitle(style)))
    if s.colorSource == ColorSource.ALBUM and s.colorStyle == ColorStyle.TRUE_MATCH:
        colors.append(_item("Use Accent Colors on White Covers", "settings.toggle", "whiteCoverAccents",
                            checked=s.whiteCoverAccents))
    colors.append(MenuEntry(separator=True))
    for c in ColorSource.ALL:
        swatch = ("album" if c == ColorSource.ALBUM else "custom" if c == ColorSource.CUSTOM
                  else "preset:" + c)
        colors.append(_item(ColorSource.title(c), "settings.set", ("colorSource", c),
                            checked=s.colorSource == c, swatch=swatch))
        if c in (ColorSource.ALBUM, ColorSource.CUSTOM):
            colors.append(MenuEntry(separator=True))
    colors.append(MenuEntry(separator=True))
    colors.append(_item("Pick Gradient Start Color\u2026", "color.pick", 0))
    colors.append(_item("Pick Gradient End Color\u2026", "color.pick", 1))
    entries.append(_item("Colors", "submenu", children=colors))

    entries.append(_item("Glow", "submenu", children=[
        _item(name, "settings.set", ("intensity", v), checked=abs(s.intensity - v) < 0.01)
        for name, v in GLOW_CHOICES
    ]))
    entries.append(_item("Width", "submenu", children=[
        _item(name, "settings.set", ("thickness", v), checked=abs(s.thickness - v) < 0.5)
        for name, v in WIDTH_CHOICES
    ]))
    entries.append(_item("Beat Punch", "submenu", children=[
        _item(name, "settings.set", ("sensitivity", v), checked=abs(s.sensitivity - v) < 0.01)
        for name, v in PUNCH_CHOICES
    ]))
    delay = [
        _item(delay_label(v), "settings.set", ("syncOffset", v), checked=abs(s.syncOffset - v) < 0.5)
        for v in DELAY_CHOICES
    ]
    delay.append(MenuEntry(separator=True))
    delay.append(_item("5 ms Earlier", "settings.nudge", -5, enabled=s.syncOffset > -100))
    delay.append(_item("5 ms Later", "settings.nudge", 5, enabled=s.syncOffset < 300))
    entries.append(_item("Beat Delay", "submenu", children=delay))

    more = []
    more.append(_item("Quality", "submenu", children=[
        _item(Quality.title(q), "settings.set", ("quality", q), checked=s.quality == q)
        for q in Quality.ALL
    ]))
    more.append(_item("Frame Rate", "submenu", children=[
        _item(FrameRateLimit.title(fps), "settings.set", ("frameRateLimit", fps),
              checked=s.frameRateLimit == fps)
        for fps in FrameRateLimit.ALL
    ]))
    more.append(_item("Resolution", "submenu", children=[
        _item(RenderResolution.title(r), "settings.set", ("resolution", r), checked=s.resolution == r)
        for r in RenderResolution.ALL
    ]))
    more.append(_item("Music Source", "submenu", children=[
        _item(MusicSource.title(m), "settings.set", ("musicSource", m), checked=s.musicSource == m)
        for m in MusicSource.ALL
    ]))
    more.append(_item("Displays", "submenu", children=[
        _item(DisplayScope.title(d), "settings.set", ("displays", d), checked=s.displays == d)
        for d in DisplayScope.ALL
    ]))
    neon = s.mode not in (AnimationMode.TIDE, AnimationMode.CONSTELLATION)
    more.append(_item("Moving Lights", "settings.toggle", "movingLights",
                      checked=s.movingLights, enabled=s.mode != AnimationMode.TIDE))
    more.append(_item("Equalizer Edges", "settings.toggle", "equalizer",
                      checked=s.equalizer, enabled=neon))
    more.append(_item("Reduce Flashing", "settings.toggle", "reduceFlashing", checked=s.reduceFlashing))
    more.append(_item("Hide from Screenshots", "settings.toggle", "hideFromCapture",
                      checked=s.hideFromCapture))
    more.append(MenuEntry(separator=True))
    more.append(_item("Mini Player", "settings.toggle", "miniPlayer", checked=s.miniPlayer))
    more.append(_item("Check for Updates Automatically", "settings.toggle", "autoCheckUpdates",
                      checked=s.autoCheckUpdates))
    more.append(_item("Theme", "submenu", children=[
        _item("Export Theme\u2026", "theme.export"),
        _item("Import Theme\u2026", "theme.import"),
    ]))
    more.append(MenuEntry(separator=True))
    more.append(_item("Start with Linux", "autostart.toggle", checked=start_with_login))
    more.append(_item("Open Log Folder", "open.logFolder"))
    entries.append(_item("More", "submenu", children=more))

    entries.append(MenuEntry(separator=True))
    if not AnimationMode.needs_beat(s.mode):
        status_text = "Beat Sync: off (choose Music Sync, Constellation or Tide)"
    elif not s.enabled:
        status_text = "Beat Sync: off"
    else:
        status_text = status or "Beat Sync: waiting for music"
    entries.append(_item(status_text, "", enabled=False))
    entries.append(MenuEntry(separator=True))
    entries.append(_item("Check for Updates\u2026", "updates.check"))
    entries.append(_item("Settings\u2026", "window.settings"))
    entries.append(_item("Quit BeatBorder", "app.quit"))
    return entries
