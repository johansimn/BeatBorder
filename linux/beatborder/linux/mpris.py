"""MPRIS media info through ``playerctl`` (with pure, unit-testable parsers).

Linux music players expose MPRIS on the session D-Bus: Spotify, Cider (Apple Music), Rhythmbox,
etc. ``playerctl`` is the small, widely packaged command-line client used here. When it is not
installed the monitor reports a helpful status; the rest of BeatBorder keeps working.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import threading
import time
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from typing import Callable, List, Optional, Tuple

from .. import palette as palette_mod
from ..imageio import load_for_palette
from ..settings import MusicSource, SettingsData


@dataclass
class TrackInfo:
    app: str                  # "spotify", "appleMusic" or a display name for other MPRIS players
    app_name: str             # "Spotify", "Apple Music", or the player name
    title: str
    artist: str
    album: str = ""
    is_playing: bool = False
    duration: float = 0.0     # seconds
    position: float = 0.0     # seconds at position_stamp (monotonic)
    position_stamp: float = 0.0
    artwork_url: str = ""
    player: str = ""          # MPRIS bus name / playerctl name

    @property
    def key(self) -> str:
        return "%s|%s|%s|%s" % (self.player, self.title, self.artist, self.album)

    def position_at(self, now: Optional[float] = None) -> float:
        if now is None:
            now = time.monotonic()
        return self.position + (max(0.0, now - self.position_stamp) if self.is_playing else 0.0)


@dataclass
class SessionInfo:
    player: str
    app: str
    app_name: str
    is_playing: bool = False
    track: Optional[TrackInfo] = None


def _normalize_seconds(raw: str) -> float:
    """MPRIS lengths are microseconds; playerctl's ``position`` may already be seconds."""
    try:
        value = float(raw)
    except (TypeError, ValueError):
        return 0.0
    if value <= 0:
        return 0.0
    if value > 100000:
        return value / 1_000_000.0
    return value


def app_for_player(player: str) -> Tuple[str, str]:
    """Map an MPRIS bus name / playerctl name to (app id, display name)."""
    s = (player or "").lower()
    if "spotify" in s:
        return "spotify", "Spotify"
    if "apple" in s or "cider" in s or "itunes" in s or "music" in s:
        return "appleMusic", "Apple Music"
    # Keep other players usable: strip org.mpris.MediaPlayer2. and instance suffix.
    name = player or "Music"
    name = re.sub(r"^org\.mpris\.MediaPlayer2\.", "", name, flags=re.I)
    name = name.split(".")[0].replace("_", " ").strip() or "Music"
    return name, name[:1].upper() + name[1:]


def allowed_for_source(player: str, source: str, app: str = "") -> bool:
    if source == MusicSource.AUTOMATIC:
        return True
    aid, _ = app_for_player(player)
    aid = app or aid
    if source == MusicSource.SPOTIFY:
        return aid == "spotify"
    if source == MusicSource.APPLE_MUSIC:
        return aid == "appleMusic"
    return True


def parse_playerctl_metadata(text: str, player: str = "") -> Optional[TrackInfo]:
    """Parse one line of playerctl's tab-separated format.

    Format used: status, title, artist, album, mpris:length, mpris:artUrl, position.
    """
    line = text.strip("\r\n")
    if not line:
        return None
    parts = line.split("\t")
    while len(parts) < 7:
        parts.append("")
    status, title, artist, album, length, art, pos = parts[:7]
    if not title.strip():
        return None
    app, app_name = app_for_player(player)
    return TrackInfo(
        app=app,
        app_name=app_name,
        title=title.strip(),
        artist=artist.strip(),
        album=album.strip(),
        is_playing=status.strip().lower() == "playing",
        duration=_normalize_seconds(length),
        position=_normalize_seconds(pos),
        position_stamp=time.monotonic(),
        artwork_url=art.strip(),
        player=player,
    )


METADATA_FORMAT = "{{status}}\t{{title}}\t{{artist}}\t{{album}}\t{{mpris:length}}\t{{mpris:artUrl}}\t{{position}}"


def pick_session(sessions: List[SessionInfo], source: str, current_player: str = "") -> Optional[SessionInfo]:
    """Choose the player to follow: the playing one, preferring the current player."""
    sessions = [s for s in sessions if allowed_for_source(s.player, source, s.app)]
    if not sessions:
        return None
    playing = [s for s in sessions if s.is_playing]
    if playing:
        for s in playing:
            if s.player == current_player:
                return s
        return playing[0]
    for s in sessions:
        if s.player == current_player:
            return s
    return sessions[0]


def load_artwork(url: str, timeout: float = 8.0) -> Optional[bytes]:
    """Load artwork bytes from a file:// path or an http(s) URL."""
    if not url:
        return None
    try:
        if url.startswith("file://"):
            parsed = urllib.parse.urlparse(url)
            path = urllib.request.url2pathname(parsed.path)
            with open(path, "rb") as f:
                return f.read()
        if url.startswith("data:"):
            import base64
            head, _, payload = url.partition(",")
            return base64.b64decode(payload) if ";base64" in head else urllib.parse.unquote_to_bytes(payload)
        if url.startswith("http://") or url.startswith("https://"):
            req = urllib.request.Request(url, headers={"User-Agent": "BeatBorder/1.2 (Linux)"})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read(6 * 1024 * 1024)
    except Exception:
        return None
    return None


class MprisMonitor:
    """Polls ``playerctl`` in a background thread and publishes track/artwork/palette events."""

    def __init__(self, store, *, dispatch: Optional[Callable[[Callable[[], None]], None]] = None,
                 poll_interval: float = 0.75) -> None:
        self.store = store
        self._dispatch = dispatch or (lambda fn: fn())
        self._poll_interval = poll_interval
        self._lock = threading.RLock()
        self._poll_lock = threading.Lock()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._unsubscribe = threading.Event()
        self._artwork_bytes: Optional[bytes] = None
        self._artwork_key: Optional[str] = None
        self._album_tm: List[palette_mod.Region] = []
        self._album_vib: List[palette_mod.Region] = []
        self._album_tn: List[palette_mod.Region] = []
        self._art_lock = threading.RLock()
        self.track: Optional[TrackInfo] = None
        self.session_app: Optional[str] = None
        self.session_player: Optional[str] = None
        self.status = "Media controls unavailable"
        self._last_position: Optional[float] = None
        self._last_position_stamp = 0.0
        self._last_change_key: Optional[str] = None
        self._listeners: List[Callable[[], None]] = []
        self._seek_listeners: List[Callable[[], None]] = []

    @property
    def available(self) -> bool:
        return shutil.which("playerctl") is not None

    def on_change(self, fn: Callable[[], None]) -> None:
        self._listeners.append(fn)

    def on_seek(self, fn: Callable[[], None]) -> None:
        self._seek_listeners.append(fn)

    def start(self) -> None:
        if self._thread is not None:
            return
        if not self.available:
            self.status = "Install playerctl to read MPRIS media controls"
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, name="BeatBorder MPRIS", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        if self._thread is not None:
            self._thread.join(timeout=2.0)
            self._thread = None

    def refresh(self) -> None:
        """Poll once now (safe to call from any thread; UI calls it on a menu opening)."""
        if not self._poll_lock.acquire(blocking=False):
            return
        try:
            self._poll_once()
        except Exception:
            self.status = "Media controls unavailable"
        finally:
            self._poll_lock.release()

    def _run(self) -> None:
        while not self._stop.is_set():
            self.refresh()
            self._stop.wait(self._poll_interval)

    def _playerctl(self, args: List[str], timeout: float = 1.5) -> str:
        out = subprocess.run(["playerctl"] + args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=timeout, check=False)
        return out.stdout.decode("utf-8", "replace")

    def _poll_once(self) -> None:
        try:
            players = [p.strip() for p in self._playerctl(["-l"]).splitlines() if p.strip()]
        except Exception:
            players = []
        sessions: List[SessionInfo] = []
        for p in players:
            try:
                meta = self._playerctl(["--player=" + p, "metadata", "--format", METADATA_FORMAT])
            except Exception:
                continue
            t = parse_playerctl_metadata(meta, p)
            if t is None:
                aid, aname = app_for_player(p)
                sessions.append(SessionInfo(p, aid, aname, False, None))
            else:
                sessions.append(SessionInfo(p, t.app, t.app_name, t.is_playing, t))
        self.status = ""
        s = self.store.current
        pick = pick_session(sessions, s.musicSource, self.session_player or "")
        if pick is None:
            art_changed = self._clear_artwork()
            changed = self.track is not None or self.session_player is not None
            self.track = None
            self.session_player = None
            self.session_app = None
            self._last_position = None
            if changed or art_changed:
                self._notify_changed()
            return
        self.session_player = pick.player
        self.session_app = pick.app_name
        track = pick.track
        if track is None:
            art_changed = self._clear_artwork()
            changed = self.track is not None
            self.track = None
            if changed or art_changed:
                self._notify_changed()
            return

        # Detect a seek (position jump > 1.5 s from the extrapolated position).
        now = time.monotonic()
        if self.track is not None and self.track.player == track.player:
            if self._last_position is not None:
                expected = self._last_position + (
                    max(0.0, now - self._last_position_stamp) if self.track.is_playing else 0.0)
                if abs(track.position - expected) > 1.5:
                    self._notify_seek()
        self._last_position = track.position
        self._last_position_stamp = now

        old_key = self.track.key if self.track is not None else None
        changed = old_key != track.key or self.track is None or self.track.is_playing != track.is_playing
        art_changed = False
        if track.key != self._artwork_key:
            art = load_artwork(track.artwork_url)
            loaded = False
            if art:
                try:
                    w, h, rgb = load_for_palette(art)
                    tm, vb, tn = palette_mod.extract_both_pixels(w, h, rgb)
                    with self._art_lock:
                        self._artwork_key = track.key
                        self._artwork_bytes = art
                        self._album_tm = tm
                        self._album_vib = vb
                        self._album_tn = tn
                    loaded = True
                    art_changed = True
                except Exception:
                    pass
            # A new track with no artwork (or an unreadable cover) must not keep the last
            # track's colours on the rim.
            if not loaded:
                art_changed = self._clear_artwork() or art_changed
        self.track = track
        if changed or art_changed:
            self._notify_changed()

    def _notify_changed(self) -> None:
        for fn in list(self._listeners):
            self._dispatch(fn)

    def _notify_seek(self) -> None:
        for fn in list(self._seek_listeners):
            self._dispatch(fn)

    def _clear_artwork(self) -> bool:
        with self._art_lock:
            had = (self._artwork_bytes is not None or bool(self._album_tm)
                   or bool(self._album_vib) or bool(self._album_tn))
            self._artwork_key = None
            self._artwork_bytes = None
            self._album_tm = []
            self._album_vib = []
            self._album_tn = []
        return had

    @property
    def artwork_bytes(self) -> Optional[bytes]:
        with self._art_lock:
            return self._artwork_bytes

    @property
    def album_true_match(self) -> List[palette_mod.Region]:
        with self._art_lock:
            return list(self._album_tm)

    @property
    def album_vibrant(self) -> List[palette_mod.Region]:
        with self._art_lock:
            return list(self._album_vib)

    @property
    def album_true_neutrals(self) -> List[palette_mod.Region]:
        with self._art_lock:
            return list(self._album_tn)

    def _control(self, action: str) -> None:
        if not self.available:
            return
        player = self.session_player
        args = (["--player=" + player] if player else []) + [action]
        try:
            subprocess.Popen(["playerctl"] + args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception:
            pass

    def play_pause(self) -> None:
        self._control("play-pause")

    def next(self) -> None:
        self._control("next")

    def previous(self) -> None:
        self._control("previous")
