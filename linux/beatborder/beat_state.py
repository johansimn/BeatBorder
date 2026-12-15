"""Thread-safe snapshots of what the audio analyser last heard (BeatState.swift / BeatState.cs)."""

from __future__ import annotations

import threading
import time
from dataclasses import dataclass, field
from typing import Callable, List, Optional, Tuple


class EventRing:
    """Fixed-size ring of timed events (kicks or accents), newest written last."""

    def __init__(self, count: int) -> None:
        self.capacity = count
        self.times: List[float] = [-100.0] * count
        self.strengths: List[float] = [0.0] * count
        self.written = 0

    def __len__(self) -> int:
        return self.capacity

    def add(self, time: float, strength: float) -> None:
        i = self.written % self.capacity
        self.times[i] = time
        self.strengths[i] = strength
        self.written += 1

    def remove_all(self) -> None:
        for i in range(self.capacity):
            self.times[i] = -100.0
            self.strengths[i] = 0.0

    def copy(self) -> "EventRing":
        r = EventRing(self.capacity)
        r.times = list(self.times)
        r.strengths = list(self.strengths)
        r.written = self.written
        return r

    def latest(self, before: float) -> Optional[Tuple[float, float]]:
        """The latest event that has happened by ``before`` (largest stamp <= time)."""
        best: Optional[Tuple[float, float]] = None
        for i in range(self.capacity):
            t = self.times[i]
            if t <= before and t > -99:
                if best is None or t > best[0]:
                    best = (t, self.strengths[i])
        return best

    def nearest(self, to: float, within: float) -> Optional[Tuple[float, float]]:
        best: Optional[Tuple[float, float]] = None
        best_gap = within
        for i in range(self.capacity):
            t = self.times[i]
            if t > -99:
                gap = abs(t - to)
                if gap < best_gap:
                    best_gap = gap
                    best = (t, self.strengths[i])
        return best

    def any_in(self, lo: float, hi: float) -> bool:
        return any(lo <= t <= hi for t in self.times)

    def events_after_written(self, seen: int) -> List[Tuple[float, float]]:
        """Return events added since ``seen`` (oldest first, limited to one ring)."""
        fresh = min(self.written - seen, self.capacity)
        out = []
        for k in range(min(fresh, self.capacity), 0, -1):
            i = (self.written - k) % self.capacity
            out.append((self.times[i], self.strengths[i]))
        return out


@dataclass
class BeatSnapshot:
    kicks: EventRing = field(default_factory=lambda: EventRing(32))
    accents: EventRing = field(default_factory=lambda: EventRing(48))
    period: float = 0.0
    grid_time: float = 0.0
    tempo_confidence: float = 0.0
    level: float = 0.0
    power: float = 0.0
    breath: float = 0.0
    last_sound_time: float = -100.0
    bands: List[float] = field(default_factory=lambda: [0.0] * 24)

    @property
    def beat_count(self) -> int:
        return self.kicks.written

    def beat(self, near: float, within: float) -> Optional[Tuple[float, float]]:
        return self.kicks.nearest(near, within)

    def latest_beat(self, before: float) -> Optional[Tuple[float, float]]:
        return self.kicks.latest(before)

    def copy(self) -> "BeatSnapshot":
        return BeatSnapshot(
            kicks=self.kicks.copy(),
            accents=self.accents.copy(),
            period=self.period,
            grid_time=self.grid_time,
            tempo_confidence=self.tempo_confidence,
            level=self.level,
            power=self.power,
            breath=self.breath,
            last_sound_time=self.last_sound_time,
            bands=list(self.bands),
        )


class BeatState:
    """Shared snapshot, mirroring BeatState.shared with a re-entrant lock."""

    def __init__(self) -> None:
        self._lock = threading.RLock()
        self._snapshot = BeatSnapshot()
        self._sound_start_listeners: List[Callable[[], None]] = []

    def reset(self) -> None:
        with self._lock:
            self._snapshot = BeatSnapshot()

    def update(self, body: Callable[[BeatSnapshot], None]) -> None:
        with self._lock:
            body(self._snapshot)

    @property
    def snapshot(self) -> BeatSnapshot:
        with self._lock:
            return self._snapshot.copy()

    def on_sound_start(self, listener: Callable[[], None]) -> None:
        self._sound_start_listeners.append(listener)

    def raise_sound_did_start(self) -> None:
        for listener in list(self._sound_start_listeners):
            try:
                listener()
            except Exception:
                pass


# The app uses one process-wide state. Tests may create an isolated BeatState instance.
shared = BeatState()
