"""What's playing, through MPRIS and ``playerctl`` (NowPlaying.swift's Linux counterpart).

Linux music players expose MPRIS on the session D-Bus: Spotify, Cider (Apple Music), Rhythmbox,
etc. ``playerctl`` is the small, widely packaged command-line client used here. Like the Mac app,
nothing is asked of the players until onboarding is done and while the light is off; a
``playerctl --follow`` stream stands in for the players' change notifications, and a poll is the
safety net: every 2.5 s while something plays or the mini player shows, every 15 s otherwise.
When ``playerctl`` is not installed the monitor reports a helpful status; the rest of BeatBorder
keeps working.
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
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

from .. import palette as palette_mod
from ..imageio import load_for_palette_rgba
from ..settings import MusicSource

SPOTIFY = "spotify"
APPLE_MUSIC = "appleMusic"
PLAYER_NAMES = {SPOTIFY: "Spotify", APPLE_MUSIC: "Apple Music"}

# Launchers for the two players BeatBorder knows by name (native, Flatpak and Snap packages).
# Apple Music on Linux is usually Cider.
DESKTOP_IDS = {
    SPOTIFY: ("spotify", "com.spotify.Client", "spotify_spotify", "spotify-client"),
    APPLE_MUSIC: ("cider", "Cider", "sh.cider.Cider", "sh.cider.genten", "cider-2", "cider_cider",
                  "apple-music", "apple-music-for-linux"),
}
BINARIES = {SPOTIFY: ("spotify",), APPLE_MUSIC: ("cider", "Cider")}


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
        """Playback position extrapolated to `now` (TrackInfo.position(at:))."""
        if now is None:
            now = time.monotonic()
        if not self.is_playing:
            return self.position
        pos = self.position + max(0.0, now - self.position_stamp)
        return min(pos, self.duration) if self.duration > 0 else pos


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
        return SPOTIFY, "Spotify"
    if "apple" in s or "cider" in s or "itunes" in s or "music" in s:
        return APPLE_MUSIC, "Apple Music"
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
        return aid == SPOTIFY
    if source == MusicSource.APPLE_MUSIC:
        return aid == APPLE_MUSIC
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
FOLLOW_FORMAT = "{{playerName}}\t{{status}}\t{{title}}\t{{artist}}\t{{mpris:artUrl}}"


def pick_session(sessions: List[SessionInfo], source: str, current_player: str = "",
                 started: Optional[Dict[str, float]] = None,
                 last_playing: Optional[Dict[str, float]] = None) -> Optional[SessionInfo]:
    """The player to follow (NowPlayingMonitor.chooseActive): the one chosen in Settings, or in
    Automatic the one playing (the most recently started if several are), else the one played
    last, else the one already followed, else whichever is running."""
    sessions = [s for s in sessions if allowed_for_source(s.player, source, s.app)]
    if not sessions:
        return None
    started = started or {}
    last_playing = last_playing or {}
    playing = [s for s in sessions if s.is_playing]
    if playing:
        if len(playing) == 1:
            return playing[0]
        best = max(started.get(s.player, -1.0) for s in playing)
        newest = [s for s in playing if started.get(s.player, -1.0) == best]
        for s in newest:
            if s.player == current_player:
                return s
        return newest[0]
    last = max(last_playing.get(s.player, -1.0) for s in sessions)
    if last > 0:
        recent = [s for s in sessions if last_playing.get(s.player, -1.0) == last]
        for s in recent:
            if s.player == current_player:
                return s
        return recent[0]
    for s in sessions:
        if s.player == current_player:
            return s
    return sessions[0]


def is_seek(old: Optional[TrackInfo], new: Optional[TrackInfo], now: float) -> bool:
    """A jump in position the clock can't explain is a seek; resuming counts too."""
    if old is None or new is None or old.key != new.key or not new.is_playing:
        return False
    if not old.is_playing:
        return True
    return abs(new.position - old.position_at(now)) > 1.0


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
            req = urllib.request.Request(url, headers={"User-Agent": "BeatBorder (Linux)"})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read(6 * 1024 * 1024)
    except Exception:
        return None
    return None


# ------------------------------------------------------------------------- installed players


def _application_dirs() -> List[Path]:
    home = Path(os.path.expanduser("~"))
    data_home = Path(os.environ.get("XDG_DATA_HOME") or home / ".local" / "share")
    dirs = [data_home]
    dirs += [Path(p) for p in (os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share").split(":") if p]
    dirs += [data_home / "flatpak" / "exports" / "share", Path("/var/lib/flatpak/exports/share")]
    out = []
    for d in dirs:
        out.append(d / "applications")
    out.append(Path("/var/lib/snapd/desktop/applications"))
    return out


def find_player_app(kind: str) -> Optional[Tuple[str, str]]:
    """(desktop id or "", desktop file or binary path) for an installed Spotify / Apple Music."""
    for folder in _application_dirs():
        for desktop_id in DESKTOP_IDS.get(kind, ()):
            path = folder / (desktop_id + ".desktop")
            try:
                if path.is_file():
                    return desktop_id, str(path)
            except OSError:
                continue
    for binary in BINARIES.get(kind, ()):
        found = shutil.which(binary)
        if found:
            return "", found
    return None


def _exec_line(desktop_file: str) -> Optional[List[str]]:
    try:
        text = Path(desktop_file).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    in_entry = False
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("["):
            in_entry = line == "[Desktop Entry]"
            continue
        if in_entry and line.startswith("Exec="):
            import shlex
            try:
                args = shlex.split(line[5:])
            except ValueError:
                return None
            return [a for a in args if not re.fullmatch(r"%[fFuUdDnNickvm]", a)]
    return None


def launch_player_app(kind: str) -> bool:
    found = find_player_app(kind)
    if found is None:
        return False
    desktop_id, path = found
    commands: List[List[str]] = []
    if desktop_id:
        if shutil.which("gtk-launch"):
            commands.append(["gtk-launch", desktop_id])
        if shutil.which("gio"):
            commands.append(["gio", "launch", path])
        exec_args = _exec_line(path)
        if exec_args:
            commands.append(exec_args)
    else:
        commands.append([path])
    for cmd in commands:
        try:
            subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             stdin=subprocess.DEVNULL, start_new_session=True)
            return True
        except Exception:
            continue
    return False


class MprisMonitor:
    """Follows the MPRIS players in a background thread and publishes track/artwork/palette events."""

    def __init__(self, store, *, dispatch: Optional[Callable[[Callable[[], None]], None]] = None,
                 poll_interval: float = 0.75) -> None:
        self.store = store
        self._dispatch = dispatch or (lambda fn: fn())
        self._fallback_interval = poll_interval
        self._lock = threading.RLock()
        self._poll_lock = threading.Lock()
        self._stop = threading.Event()
        self._wake = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._follower: Optional[threading.Thread] = None
        self._follow_proc: Optional[subprocess.Popen] = None
        self._following = False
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
        self.anything_playing = False
        self._started: Dict[str, float] = {}
        self._last_playing: Dict[str, float] = {}
        self._tracks: Dict[str, Optional[TrackInfo]] = {}
        self._querying_allowed = False
        self._poll_now = True
        self._installed_cache: Dict[str, Tuple[float, bool]] = {}
        self._listeners: List[Callable[[], None]] = []
        self._seek_listeners: List[Callable[[], None]] = []

    @property
    def available(self) -> bool:
        return shutil.which("playerctl") is not None

    def on_change(self, fn: Callable[[], None]) -> None:
        self._listeners.append(fn)

    def on_seek(self, fn: Callable[[], None]) -> None:
        self._seek_listeners.append(fn)

    # ---------------------------------------------------------------- lifecycle and polling

    @property
    def active(self) -> bool:
        """Only talk to the players while the light is on and onboarding is done (or has reached
        the step that asks to read them)."""
        s = self.store.current
        return bool(s.enabled and (s.onboardingDone or self._querying_allowed))

    def begin_querying(self) -> None:
        """The welcome window's first step: start reading the players now."""
        self._querying_allowed = True
        self.poll_soon()

    def poll_interval(self) -> float:
        """Seconds between polls; 0 means don't poll (NowPlayingMonitor.updatePolling)."""
        if not self.active:
            return 0.0
        if not self._following:
            return self._fallback_interval
        return 2.5 if (self.anything_playing or self.store.current.miniPlayer) else 15.0

    def update_polling(self) -> None:
        """Settings changed: re-time the polling (a poll runs at once if it just became active)."""
        self._wake.set()

    def poll_soon(self) -> None:
        """Something changed in a player: read it now."""
        self._poll_now = True
        self._wake.set()

    def start(self) -> None:
        if self._thread is not None:
            return
        if not self.available:
            self.status = "Install playerctl to read MPRIS media controls"
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, name="BeatBorder MPRIS", daemon=True)
        self._thread.start()
        self._follower = threading.Thread(target=self._follow, name="BeatBorder MPRIS follow", daemon=True)
        self._follower.start()

    def stop(self) -> None:
        self._stop.set()
        self._wake.set()
        proc = self._follow_proc
        if proc is not None:
            try:
                proc.terminate()
            except Exception:
                pass
        for t in (self._thread, self._follower):
            if t is not None:
                t.join(timeout=2.0)
        self._thread = None
        self._follower = None

    def refresh(self) -> None:
        """Poll once now (safe to call from any thread)."""
        if not self._poll_lock.acquire(blocking=False):
            return
        try:
            self._poll_once()
        except Exception:
            self.status = "Media controls unavailable"
        finally:
            self._poll_lock.release()

    def _run(self) -> None:
        last_poll = -1e9
        was_active = False
        while not self._stop.is_set():
            interval = self.poll_interval()
            active = interval > 0
            if active and not was_active:
                self._poll_now = True
            was_active = active
            if active and (self._poll_now or time.monotonic() - last_poll >= interval):
                self._poll_now = False
                self.refresh()
                last_poll = time.monotonic()
                interval = self.poll_interval()
            wait = max(0.05, last_poll + interval - time.monotonic()) if interval > 0 else 1.0
            self._wake.wait(wait)
            self._wake.clear()

    def _follow(self) -> None:
        """``playerctl --follow`` prints a line whenever a player changes: an instant refresh,
        like the players' distributed notifications on the Mac."""
        cmd = ["playerctl", "--all-players", "--follow", "metadata", "--format", FOLLOW_FORMAT]
        failures = 0
        while not self._stop.is_set() and failures < 5:
            started = time.monotonic()
            try:
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                        stdin=subprocess.DEVNULL)
            except Exception:
                break
            self._follow_proc = proc
            self._following = True
            try:
                assert proc.stdout is not None
                for _line in proc.stdout:
                    if self._stop.is_set():
                        break
                    if self.active:
                        self.poll_soon()
            except Exception:
                pass
            finally:
                try:
                    proc.terminate()
                    proc.wait(timeout=1.0)
                except Exception:
                    pass
                self._follow_proc = None
            if self._stop.is_set():
                break
            failures = failures + 1 if time.monotonic() - started < 5 else 0
            self._stop.wait(2.0)
        self._following = False

    def _playerctl(self, args: List[str], timeout: float = 1.5) -> str:
        out = subprocess.run(["playerctl"] + args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=timeout, check=False)
        return out.stdout.decode("utf-8", "replace")

    # ------------------------------------------------------------------------------ polling

    def _poll_once(self) -> None:
        try:
            players = [p.strip() for p in self._playerctl(["-l"]).splitlines() if p.strip()]
        except Exception:
            players = []
        now = time.monotonic()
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
        # When each player started playing and was last seen playing, for the automatic choice.
        for sess in sessions:
            old = self._tracks.get(sess.player)
            if sess.is_playing:
                if old is None or not old.is_playing:
                    self._started[sess.player] = now
                self._last_playing[sess.player] = now
            self._tracks[sess.player] = sess.track
        for gone in [p for p in self._tracks if p not in players]:
            self._tracks.pop(gone, None)
        self.anything_playing = any(s.is_playing for s in sessions)
        s = self.store.current
        pick = pick_session(sessions, s.musicSource, self.session_player or "",
                            self._started, self._last_playing)
        if pick is None:
            art_changed = self._clear_artwork()
            changed = self.track is not None or self.session_player is not None
            self.track = None
            self.session_player = None
            self.session_app = None
            if changed or art_changed:
                self._notify_changed()
            return
        player_changed = pick.player != self.session_player
        self.session_player = pick.player
        self.session_app = pick.app_name
        track = pick.track
        if track is None:
            art_changed = self._clear_artwork()
            changed = self.track is not None or player_changed
            self.track = None
            if changed or art_changed:
                self._notify_changed()
            return

        if not player_changed and is_seek(self.track, track, now):
            self._notify_seek()

        old = self.track
        changed = (player_changed or old is None or old.key != track.key or old.is_playing != track.is_playing
                   or abs(old.position_at(now) - track.position) > 1.0)
        art_changed = False
        if track.key != self._artwork_key:
            art = load_artwork(track.artwork_url)
            loaded = False
            if art:
                try:
                    w, h, rgb, alpha = load_for_palette_rgba(art)
                    tm, vb, tn = palette_mod.extract_both_pixels(w, h, rgb, alpha)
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

    # ----------------------------------------------------------- players by name (Open <App>)

    @property
    def is_running(self) -> bool:
        """The followed player is running (it has an MPRIS session)."""
        return self.session_player is not None

    def is_installed(self, kind: str) -> bool:
        now = time.monotonic()
        cached = self._installed_cache.get(kind)
        if cached is not None and now - cached[0] < 10.0:
            return cached[1]
        found = find_player_app(kind) is not None
        self._installed_cache[kind] = (now, found)
        return found

    @property
    def active_player_name(self) -> str:
        """The app whose music drives the light (activePlayer.name)."""
        if self.session_app:
            return self.session_app
        source = self.store.current.musicSource
        if source == MusicSource.APPLE_MUSIC:
            return PLAYER_NAMES[APPLE_MUSIC]
        if source == MusicSource.SPOTIFY:
            return PLAYER_NAMES[SPOTIFY]
        last = None
        for player, stamp in sorted(self._last_playing.items(), key=lambda kv: kv[1]):
            last = player
        if last is not None:
            return app_for_player(last)[1]
        if not self.is_installed(SPOTIFY) and self.is_installed(APPLE_MUSIC):
            return PLAYER_NAMES[APPLE_MUSIC]
        return PLAYER_NAMES[SPOTIFY]

    def preferred_player(self) -> Optional[str]:
        """The app to open when nothing is running: the chosen one, else whichever is installed."""
        source = self.store.current.musicSource
        if source == MusicSource.SPOTIFY:
            return SPOTIFY if self.is_installed(SPOTIFY) else None
        if source == MusicSource.APPLE_MUSIC:
            return APPLE_MUSIC if self.is_installed(APPLE_MUSIC) else None
        last = None
        for player, stamp in sorted(self._last_playing.items(), key=lambda kv: kv[1]):
            last = player
        if last is not None:
            kind = app_for_player(last)[0]
            if kind in PLAYER_NAMES and self.is_installed(kind):
                return kind
        if self.is_installed(SPOTIFY):
            return SPOTIFY
        if self.is_installed(APPLE_MUSIC):
            return APPLE_MUSIC
        return None

    def preferred_player_name(self) -> Optional[str]:
        kind = self.preferred_player()
        return PLAYER_NAMES.get(kind) if kind else None

    def open_player(self) -> bool:
        kind = self.preferred_player()
        if kind is None:
            return False
        ok = launch_player_app(kind)
        threading.Timer(2.0, self.poll_soon).start()
        return ok

    # --------------------------------------------------------------------- playback controls

    def _control(self, action: str) -> None:
        if not self.available:
            return
        if self.session_player is None:
            # Nothing running: like the Mac, a transport button opens the player.
            self.open_player()
            return
        args = ["--player=" + self.session_player, action]
        try:
            subprocess.Popen(["playerctl"] + args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception:
            pass
        # Players update their state a beat after the command.
        self.poll_soon()
        threading.Timer(0.35, self.poll_soon).start()

    def play_pause(self) -> None:
        self._control("play-pause")

    def next(self) -> None:
        self._control("next")

    def previous(self) -> None:
        self._control("previous")
