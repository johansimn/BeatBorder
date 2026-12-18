"""Wiring between settings, music, audio analysis, palettes and the light engine.

This is the Linux counterpart of the Mac's AppDelegate (main.swift). It has no UI toolkit
dependency; the Qt/Tk front ends listen for changes.
"""

from __future__ import annotations

import math
import threading
import time
from typing import List, Optional

from .. import palette as palette_mod
from ..beat_state import BeatState
from ..light_engine import LightEngine
from ..menu_model import menu_status_text, settings_status_text
from .audio import AudioCapture
from .desktop import DesktopPreferences
from .mpris import MprisMonitor
from ..settings import AnimationMode, ColorSource, ColorStyle, Quality, SettingsStore, shared as shared_settings


def round_half_away(x: float) -> float:
    """Swift's ``rounded()``: halves go away from zero (Python's round() goes to even)."""
    return math.floor(x + 0.5) if x >= 0 else -math.floor(-x + 0.5)


def nudged_offset(current: float, delta_ms: float) -> float:
    """The Mac's 5 ms Earlier / Later: snap to 5 ms, step, clamp to -100...300."""
    return max(-100.0, min(300.0, round_half_away(current / 5.0) * 5.0 + delta_ms))


class BeatBorderController:
    def __init__(self, store: Optional[SettingsStore] = None, beat_state: Optional[BeatState] = None,
                 player: Optional[MprisMonitor] = None, audio: Optional[AudioCapture] = None,
                 desktop: Optional[DesktopPreferences] = None) -> None:
        self.store = store or shared_settings
        self.beat_state = beat_state or BeatState()
        self.desktop = desktop or DesktopPreferences()
        self.engine = LightEngine(settings_getter=lambda: self.store.current, beat_state=self.beat_state,
                                  reduce_motion=lambda: self.desktop.reduce_animation,
                                  energy_saver=lambda: self.desktop.power_saver)
        self.player = player or MprisMonitor(self.store)
        self.audio = audio or AudioCapture(self.beat_state)
        self._lock = threading.RLock()
        self._last_displays: Optional[str] = None
        self._last_track_key: Optional[str] = None
        self._listeners: List = []
        self._artwork_listeners: List = []
        # The welcome window has reached the step that asks to listen (welcome.wantsAudio).
        self.welcome_wants_audio = False
        self._settings_listener = lambda _s: self._on_settings()
        self.store.add_listener(self._settings_listener)
        self.player.on_change(self._on_player_changed)
        self.player.on_seek(self._on_player_seeked)
        self.beat_state.on_sound_start(self._on_sound_start)
        self._on_settings(initial=True)

    # ------------------------------------------------------------- notifications

    def add_listener(self, fn) -> None:
        self._listeners.append(fn)

    def add_artwork_listener(self, fn) -> None:
        """Called when the current track's artwork bytes/palette may have changed."""
        self._artwork_listeners.append(fn)

    def _notify(self) -> None:
        for fn in list(self._listeners):
            try:
                fn()
            except Exception:
                pass

    def _notify_artwork(self) -> None:
        for fn in list(self._artwork_listeners):
            try:
                fn()
            except Exception:
                pass

    # ------------------------------------------------------------------ lifecycle

    def launch(self) -> None:
        """applicationDidFinishLaunching: opening the app always means "light on", and someone
        upgrading (earlier preferences on disk) skips the welcome window."""
        changes = {}
        if not self.store.current.enabled:
            changes["enabled"] = True
        if not self.store.current.onboardingDone and getattr(self.store, "has_earlier_preferences", False):
            changes["onboardingDone"] = True
        if changes:
            self.store.update(**changes)

    def start(self) -> None:
        self.desktop.start()
        self.player.start()
        self._update_palette()
        self._update_audio()
        self._notify()

    def stop(self) -> None:
        self.audio.shutdown()
        self.player.stop()
        self.desktop.stop()

    # -------------------------------------------------------------------- events

    def _on_sound_start(self) -> None:
        offset_ms = self.store.current.syncOffset
        self.engine.stay_awake(time.monotonic() + 0.035 + offset_ms / 1000.0 + 0.5)
        self._notify()

    def _on_settings(self, initial: bool = False) -> None:
        s = self.store.current
        self._update_palette()
        self.audio.set_hop(Quality.analysis_hop(s.quality))
        self.audio.set_sync_offset(s.syncOffset)
        self._update_audio()
        if s.musicSource != getattr(self, "_last_source", s.musicSource):
            self.player.poll_soon()             # choose the player again right away
        self._last_source = s.musicSource
        self.player.update_polling()
        self._last_displays = s.displays
        if not initial:
            self._notify()

    def _on_player_changed(self) -> None:
        self._update_palette()
        track = self.player.track
        key = track.key if track is not None else None
        if key != self._last_track_key:
            self._last_track_key = key
            self.audio.detector.reset_tempo()
            self._notify_artwork()
        self._update_audio()
        self._notify()

    def _on_player_seeked(self) -> None:
        self.audio.detector.reset_phase()
        self._notify()

    def _update_audio(self) -> None:
        """Only capture audio while it's actually used, and never before the welcome asks."""
        s = self.store.current
        t = self.player.track
        self.audio.set_player(self.player.active_player_name, self.player.session_player,
                              bool(t is not None and t.is_playing))
        if s.enabled and AnimationMode.needs_beat(s.mode) and (s.onboardingDone or self.welcome_wants_audio):
            self.audio.start()
        else:
            self.audio.stop()

    def allow_audio(self) -> None:
        """The welcome window's "Move with the beat" step: start listening now."""
        self.welcome_wants_audio = True
        s = self.store.current
        if not AnimationMode.needs_beat(s.mode):
            self.store.update(mode=AnimationMode.MUSIC_SYNC)
        else:
            self._update_audio()

    # ------------------------------------------------------------------- palette

    def _album_regions(self) -> List[palette_mod.Region]:
        """NowPlayingMonitor.displayPalette for the current colour style."""
        s = self.store.current
        if s.colorStyle == ColorStyle.VIBRANT:
            raw = self.player.album_vibrant
        elif s.colorStyle == ColorStyle.TRUE_NEUTRALS:
            raw = self.player.album_true_neutrals
        else:
            raw = self.player.album_true_match
        if s.colorStyle == ColorStyle.TRUE_MATCH:
            return palette_mod.accent_palette(raw, s.whiteCoverAccents)
        return raw

    def display_palette(self) -> List:
        """The album colours as RGB (player.palette): swatches and the mini player's accent."""
        return [r.color for r in self._album_regions()]

    def _update_palette(self) -> None:
        s = self.store.current
        if s.mode == AnimationMode.LUMN:
            if s.colorSource == ColorSource.ALBUM:
                regions = self._album_regions()
                if regions:
                    self.engine.set_album_palette(regions)
                else:
                    self.engine.set_palette(self.engine.FALLBACK_PALETTE)
            elif s.colorSource == ColorSource.CUSTOM:
                self.engine.set_palette([self.store.custom_a_color(), self.store.custom_b_color()])
            else:
                self.engine.set_palette(ColorSource.preset(s.colorSource) or self.engine.FALLBACK_PALETTE)
            return
        if s.colorSource == ColorSource.ALBUM:
            regions = self._album_regions()
            if regions:
                self.engine.set_album_palette(regions)
            else:
                self.engine.set_palette(palette_mod.blendable(self.engine.FALLBACK_PALETTE, s.colorStyle))
        elif s.colorSource == ColorSource.CUSTOM:
            cols = [palette_mod.glowing(self.store.custom_a_color(), s.colorStyle),
                    palette_mod.glowing(self.store.custom_b_color(), s.colorStyle)]
            self.engine.set_palette(palette_mod.blendable(cols, s.colorStyle))
        else:
            base = ColorSource.preset(s.colorSource) or self.engine.FALLBACK_PALETTE
            self.engine.set_palette(palette_mod.blendable(base, s.colorStyle))

    # ------------------------------------------------------------------ status texts

    def status_text(self) -> str:
        """The menu's Beat Sync line."""
        return menu_status_text(self.audio.status, self.audio.message, self.player.active_player_name,
                                self.player.is_running, AnimationMode.needs_beat(self.store.current.mode))

    def settings_status_text(self) -> str:
        """The Beat section's status line in Settings."""
        return settings_status_text(self.audio.status, self.audio.message, self.player.active_player_name,
                                    AnimationMode.needs_beat(self.store.current.mode))

    def latency_note(self) -> str:
        ms = int(round_half_away(self.audio.detected_latency * 1000))
        if ms > 0:
            return ("%s's output delay of %d ms is compensated automatically. Use Beat Timing to move "
                    "the flash earlier or later." % (self.player.active_player_name, ms))
        return ("The output delay of your speakers or headphones is compensated automatically. "
                "Use Beat Timing to move the flash earlier or later.")

    # ------------------------------------------------------------------- actions

    def toggle_enabled(self) -> None:
        self.store.update(enabled=not self.store.current.enabled)

    def set_value(self, key: str, value) -> None:
        self.store.update(**{key: value})

    def toggle(self, key: str) -> None:
        self.store.update(**{key: not getattr(self.store.current, key)})

    def nudge_sync(self, delta_ms: float) -> None:
        """5 ms Earlier / Later, rounded to 5 ms and clamped like the Mac."""
        self.store.update(syncOffset=nudged_offset(self.store.current.syncOffset, delta_ms))

    def set_custom_color(self, slot: int, rgb) -> None:
        """A colour picked from the menu's pickers: the Mac switches to Custom Gradient as the
        picker opens; Settings' own pickers keep the colour source."""
        from ..color import encode_color
        if slot == 0:
            self.store.update(customA=encode_color(rgb))
        else:
            self.store.update(customB=encode_color(rgb))
