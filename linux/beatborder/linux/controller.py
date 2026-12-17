"""Wiring between settings, music, audio analysis, palettes and the light engine.

This is the Linux counterpart of TrayApp's update logic on Windows / main.swift on macOS.
It has no UI toolkit dependency; the Qt/Tk front ends listen for changes.
"""

from __future__ import annotations

import threading
import time
from typing import List, Optional

from .. import palette as palette_mod
from ..beat_state import BeatState
from ..light_engine import LightEngine
from .audio import AudioCapture
from .mpris import MprisMonitor
from ..settings import AnimationMode, ColorSource, ColorStyle, Quality, SettingsData, SettingsStore, shared as shared_settings


class BeatBorderController:
    def __init__(self, store: Optional[SettingsStore] = None, beat_state: Optional[BeatState] = None,
                 player: Optional[MprisMonitor] = None, audio: Optional[AudioCapture] = None) -> None:
        self.store = store or shared_settings
        self.beat_state = beat_state or BeatState()
        self.engine = LightEngine(settings_getter=lambda: self.store.current, beat_state=self.beat_state)
        self.player = player or MprisMonitor(self.store)
        self.audio = audio or AudioCapture(self.beat_state)
        self._lock = threading.RLock()
        self._last_displays: Optional[str] = None
        self._listeners: List = []
        self._artwork_listeners: List = []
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

    def start(self) -> None:
        self.audio.start()
        self.player.start()
        self._update_palette()
        self._update_audio()
        self._notify()

    def stop(self) -> None:
        self.audio.stop()
        self.player.stop()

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
        self.player.refresh()
        displays_changed = self._last_displays != s.displays
        self._last_displays = s.displays
        if not initial:
            self._notify()
        if displays_changed:
            self._notify()

    def _on_player_changed(self) -> None:
        self._update_palette()
        track = self.player.track
        key = track.key if track is not None else None
        if key != getattr(self, "_last_track_key", None):
            self._last_track_key = key
            self.audio.detector.reset_tempo()
            self._notify_artwork()
        self._update_audio()
        self._notify()

    def _on_player_seeked(self) -> None:
        self.audio.detector.reset_phase()
        self._notify()

    def _update_audio(self) -> None:
        s = self.store.current
        active = s.enabled and AnimationMode.needs_beat(s.mode)
        t = self.player.track
        app = (t.app_name if t is not None else self.player.session_app)
        self.audio.set_target(app, t.is_playing if t is not None else False, active)

    # ------------------------------------------------------------------- palette

    def _album_regions(self) -> List[palette_mod.Region]:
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

    # ----------------------------------------------------------------- menu utils

    def status_text(self) -> str:
        s = self.store.current
        if not AnimationMode.needs_beat(s.mode):
            return "Beat Sync: off (choose Music Sync, Constellation or Lumn)"
        if not s.enabled:
            return "Beat Sync: off"
        return self.audio.status

    def toggle_enabled(self) -> None:
        self.store.update(enabled=not self.store.current.enabled)

    def set_value(self, key: str, value) -> None:
        self.store.update(**{key: value})

    def toggle(self, key: str) -> None:
        self.store.update(**{key: not getattr(self.store.current, key)})

    def nudge_sync(self, delta_ms: float) -> None:
        """Move Beat Timing by 5 ms steps, rounded to 5 ms and clamped like Mac/Windows."""
        current = self.store.current.syncOffset
        stepped = round(current / 5.0) * 5.0 + delta_ms
        self.store.update(syncOffset=max(-100.0, min(300.0, stepped)))

    def set_custom_color(self, slot: int, rgb) -> None:
        from ..color import encode_color
        if slot == 0:
            self.store.update(colorSource=ColorSource.CUSTOM, customA=encode_color(rgb))
        else:
            self.store.update(colorSource=ColorSource.CUSTOM, customB=encode_color(rgb))
