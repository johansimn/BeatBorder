"""PulseAudio / PipeWire capture of the music app, for the beat detector (AudioTap.swift on Linux).

Like the Mac's process tap, BeatBorder listens to the music app only: ``parec --monitor-stream``
records just the player's playback stream (found with ``pactl list sink-inputs``), as mono
float32 at 48 kHz. Nothing is written to disk; samples go straight into ``BeatDetector``. When
the player's stream can't be told apart (some sandboxed players don't name it), the default
output's monitor is used while the player says it's playing.

Capture runs only while it's wanted (light on, a beat mode, onboarding done) and the music app is
actually outputting sound; it stops 5 s after the music does. The status follows the Mac:
``listening`` (sound heard in the last 1.5 s), ``silent`` (the app outputs but is quiet),
``waiting`` (nothing playing), ``off`` and ``failed``. The output device's latency is measured
and compensated like the Mac's, plus the Beat Timing offset.
"""

from __future__ import annotations

import os
import re
import select
import shutil
import struct
import subprocess
import threading
import time
from dataclasses import dataclass, field
from typing import Callable, Dict, List, Optional, Sequence, Tuple

from ..beat_detector import BeatDetector
from ..beat_state import BeatState
from ..settings import Quality

SAMPLE_RATE = 48000
DEFAULT_LATENCY = 0.035

OFF = "off"
WAITING = "waiting"
LISTENING = "listening"
SILENT = "silent"
FAILED = "failed"

Runner = Callable[[List[str]], Optional[str]]


def capture_command(device: str, rate: int = SAMPLE_RATE, stream: Optional[int] = None) -> List[str]:
    """Command for parec: mono float32 PCM on stdout, low latency."""
    cmd = ["parec"]
    if stream is not None:
        cmd.append("--monitor-stream=%d" % stream)
    else:
        cmd.append("--device=" + device)
    cmd += [
        "--format=float32le",
        "--rate=" + str(rate),
        "--channels=1",
        "--latency-msec=20",
        "--client-name=BeatBorder",
        "--stream-name=BeatBorder beat detection",
    ]
    return cmd


def parse_default_sink(text: str) -> str:
    """Parse ``pactl get-default-sink`` (or ``pactl info`` output)."""
    line = text.strip().splitlines()[0].strip() if text.strip() else ""
    return line


def monitor_device(sink: str) -> str:
    if not sink:
        return "@DEFAULT_MONITOR@"
    return sink if sink.endswith(".monitor") else sink + ".monitor"


def decode_float32le(data: bytes, carry: bytes = b"") -> tuple:
    """Decode complete float32le samples; returns (samples, leftover_bytes)."""
    raw = carry + data
    usable = len(raw) - (len(raw) % 4)
    if usable <= 0:
        return [], raw
    samples = [unpacked[0] for unpacked in struct.iter_unpack("<f", raw[:usable])]
    return samples, raw[usable:]


@dataclass
class SinkInput:
    index: int
    sink: int = -1
    corked: bool = False
    props: Dict[str, str] = field(default_factory=dict)

    def names(self) -> List[str]:
        keys = ("application.name", "application.process.binary", "application.id",
                "application.icon_name", "node.name", "pipewire.access.portal.app_id",
                "application.flatpak.id")
        return [self.props[k].lower() for k in keys if self.props.get(k)]


def parse_sink_inputs(text: str) -> List[SinkInput]:
    """Parse ``pactl list sink-inputs`` (English or localized headers with ``#N``)."""
    out: List[SinkInput] = []
    cur: Optional[SinkInput] = None
    for raw in text.splitlines():
        line = raw.strip()
        head = re.match(r"^[^\s].*#(\d+)$", raw.rstrip())
        if head and not raw.startswith((" ", "\t")):
            cur = SinkInput(int(head.group(1)))
            out.append(cur)
            continue
        if cur is None:
            continue
        m = re.match(r'^([\w.\-]+) = "(.*)"$', line)
        if m:
            cur.props[m.group(1)] = m.group(2)
            continue
        if line.startswith("Sink:"):
            try:
                cur.sink = int(line.split(":", 1)[1].strip())
            except ValueError:
                pass
        elif line.startswith("Corked:"):
            cur.corked = line.split(":", 1)[1].strip().lower() in ("yes", "ja", "oui", "s\u00ed", "si", "1", "true")
    return out


def player_tokens(app: Optional[str], player: Optional[str]) -> List[str]:
    """Names a player's playback stream may carry."""
    tokens: List[str] = []
    a = (app or "").lower()
    if "spotify" in a:
        tokens += ["spotify"]
    if "apple" in a or "cider" in a:
        tokens += ["cider", "apple music", "apple-music"]
    p = (player or "").lower()
    p = re.sub(r"^org\.mpris\.mediaplayer2\.", "", p)
    base = p.split(".")[0].strip()
    if base and base not in tokens:
        tokens.append(base)
    return tokens


def find_player_stream(inputs: Sequence[SinkInput], tokens: Sequence[str]) -> Optional[SinkInput]:
    """The player's uncorked stream (its newest one if several)."""
    if not tokens:
        return None
    found = [si for si in inputs if any(t in n for n in si.names() for t in tokens)]
    playing = [si for si in found if not si.corked]
    pick = playing or found
    return max(pick, key=lambda si: si.index) if pick else None


def parse_sink_latency(text: str, sink_index: Optional[int] = None, sink_name: str = "") -> Optional[float]:
    """Seconds of output latency for a sink in ``pactl list sinks``: the measured value, or the
    configured one when the sink is idle."""
    blocks: List[Tuple[int, str, str]] = []
    index = -1
    name = ""
    lines: List[str] = []
    for raw in text.splitlines() + ["Sink #-1"]:
        head = re.match(r"^[^\s].*#(-?\d+)$", raw.rstrip())
        if head and not raw.startswith((" ", "\t")):
            if index >= 0:
                blocks.append((index, name, "\n".join(lines)))
            index = int(head.group(1))
            name = ""
            lines = []
            continue
        stripped = raw.strip()
        if stripped.startswith("Name:"):
            name = stripped.split(":", 1)[1].strip()
        lines.append(stripped)
    for idx, nm, body in blocks:
        if (sink_index is not None and idx == sink_index) or (sink_name and nm == sink_name):
            m = re.search(r"Latency:\s*([\d.]+)\s*usec(?:,\s*configured\s*([\d.]+)\s*usec)?", body)
            if not m:
                return None
            current = float(m.group(1))
            configured = float(m.group(2)) if m.group(2) else 0.0
            value = current if current > 0 else configured
            return value / 1_000_000.0 if value > 0 else None
    return None


def _run(args: List[str]) -> Optional[str]:
    if shutil.which(args[0]) is None:
        return None
    try:
        r = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=1.5, check=False)
    except Exception:
        return None
    if r.returncode != 0:
        return None
    return r.stdout.decode("utf-8", "replace")


class AudioCapture:
    def __init__(self, beat_state: Optional[BeatState] = None, detector: Optional[BeatDetector] = None,
                 run: Runner = _run) -> None:
        self.beat_state = beat_state or BeatState()
        self.detector = detector or BeatDetector(self.beat_state)
        self._run_cmd = run
        self._lock = threading.RLock()
        self._stop = threading.Event()
        self._wake = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._requested = False
        self._app: Optional[str] = None
        self._player: Optional[str] = None
        self._player_playing = False
        self._player_changed = time.monotonic()
        self._wanted_hop = Quality.analysis_hop(Quality.NORMAL)
        self._sync_offset_ms = 0.0
        self._restart = False
        self._proc: Optional[subprocess.Popen] = None
        self._outputting = False
        self._quiet_since: Optional[float] = None
        self.device_latency = 0.0
        self.state = OFF
        self.message = ""
        self.listening_to: Optional[str] = None

    # ---------------------------------------------------------------------- control

    @property
    def status(self) -> str:
        return self.state

    @property
    def detected_latency(self) -> float:
        """The output delay compensated automatically, in seconds (0 when not measured)."""
        return self.device_latency

    def start(self) -> None:
        """Capture is wanted: listen whenever the music app plays."""
        with self._lock:
            if self._requested:
                return
            self._requested = True
            if self.state == OFF:
                self.state = WAITING
        self._ensure_thread()
        self._wake.set()

    def stop(self) -> None:
        """Capture isn't wanted (light off, a mode without beats, or before onboarding)."""
        with self._lock:
            self._requested = False
            self._restart = True
            self.state = OFF
            self.message = ""
        self._wake.set()

    def shutdown(self) -> None:
        self.stop()
        self._stop.set()
        self._wake.set()
        proc = self._proc
        if proc is not None:
            try:
                proc.terminate()
            except Exception:
                pass
        if self._thread is not None:
            self._thread.join(timeout=2.0)
            self._thread = None

    def set_player(self, app: Optional[str], player: Optional[str], playing: bool) -> None:
        with self._lock:
            if player != self._player:
                self._restart = True
            if playing != self._player_playing:
                self._player_changed = time.monotonic()
            self._app = app
            self._player = player
            self._player_playing = playing
        self._wake.set()

    def set_hop(self, hop: int) -> None:
        if hop == self._wanted_hop:
            return
        with self._lock:
            self._wanted_hop = hop
            self._restart = True
        self._wake.set()

    def set_sync_offset(self, milliseconds: float) -> None:
        with self._lock:
            self._sync_offset_ms = milliseconds
        self.detector.set_latency(self._latency() + milliseconds / 1000.0)

    def _latency(self) -> float:
        return self.device_latency if self.device_latency > 0 else DEFAULT_LATENCY

    def _ensure_thread(self) -> None:
        if self._thread is not None:
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, name="BeatBorder audio", daemon=True)
        self._thread.start()

    # ------------------------------------------------------------------- the stream

    def _find_stream(self) -> Tuple[Optional[SinkInput], bool]:
        """(the player's stream, whether the player is outputting sound)."""
        with self._lock:
            tokens = player_tokens(self._app, self._player)
            playing = self._player_playing
        text = self._run_cmd(["pactl", "list", "sink-inputs"])
        if text is None:
            return None, playing
        stream = find_player_stream(parse_sink_inputs(text), tokens)
        if stream is None:
            return None, playing
        return stream, not stream.corked

    def _measure_latency(self, stream: Optional[SinkInput]) -> None:
        text = self._run_cmd(["pactl", "list", "sinks"])
        latency = None
        if text is not None:
            if stream is not None and stream.sink >= 0:
                latency = parse_sink_latency(text, sink_index=stream.sink)
            else:
                default = self._run_cmd(["pactl", "get-default-sink"]) or ""
                latency = parse_sink_latency(text, sink_name=parse_default_sink(default))
        self.device_latency = latency or 0.0
        self.detector.set_latency(self._latency() + self._sync_offset_ms / 1000.0)

    def _update_status(self, outputting: bool) -> None:
        now = time.monotonic()
        snap = self.beat_state.snapshot
        heard = now - snap.last_sound_time < 1.5 + self._latency() + self._sync_offset_ms / 1000.0
        with self._lock:
            if not self._requested:
                self.state = OFF
            elif heard:
                self.state = LISTENING
            else:
                self.state = SILENT if outputting else WAITING

    def _loop(self) -> None:
        while not self._stop.is_set():
            with self._lock:
                requested = self._requested
            if not requested:
                self._wake.wait(1.0)
                self._wake.clear()
                continue
            if shutil.which("parec") is None and self._run_cmd is _run:
                with self._lock:
                    if self._requested:
                        self.state = FAILED
                        self.message = "parec isn't installed (pulseaudio-utils or pipewire-pulse)"
                self._wake.wait(5.0)
                self._wake.clear()
                continue
            stream, outputting = self._find_stream()
            self._outputting = outputting
            self._update_status(outputting)
            if not outputting:
                self._wake.wait(1.0)
                self._wake.clear()
                continue
            with self._lock:
                self._restart = False
                hop = self._wanted_hop
            try:
                self._capture(stream, hop)
            except Exception as exc:
                with self._lock:
                    if self._requested:
                        self.state = FAILED
                        self.message = str(exc)[:120] or "capture stopped"
                self._wake.wait(5.0)
                self._wake.clear()

    def _capture(self, stream: Optional[SinkInput], hop: int) -> None:
        self._measure_latency(stream)
        if stream is not None:
            cmd = capture_command("", stream=stream.index)
        else:
            sink = parse_default_sink(self._run_cmd(["pactl", "get-default-sink"]) or "")
            cmd = capture_command(monitor_device(sink))
        self.detector.configure(float(SAMPLE_RATE), hop)
        self.detector.set_latency(self._latency() + self._sync_offset_ms / 1000.0)
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
        self._proc = proc
        with self._lock:
            self.listening_to = self._app
            self.message = ""
        carry = b""
        last_tick = time.monotonic()
        quiet_since: Optional[float] = None
        try:
            assert proc.stdout is not None
            while not self._stop.is_set():
                with self._lock:
                    if self._restart or not self._requested:
                        break
                # A suspended sink delivers nothing: wait in short slices so a stop or a status
                # check is never stuck behind a blocking read.
                ready, _, _ = select.select([proc.stdout], [], [], 0.25)
                if ready:
                    chunk = os.read(proc.stdout.fileno(), 4096)
                    if not chunk:
                        raise RuntimeError("the audio capture stopped")
                    samples, carry = decode_float32le(chunk, carry)
                    if samples:
                        now = time.monotonic()
                        self.detector.process(samples, now - len(samples) / float(SAMPLE_RATE))
                now = time.monotonic()
                if now - last_tick >= 1.0:
                    last_tick = now
                    current, outputting = self._find_stream()
                    if current is not None and stream is not None and current.index != stream.index:
                        break      # the player opened a new stream (track change, new device)
                    self._outputting = outputting
                    self._update_status(outputting)
                    if outputting:
                        quiet_since = None
                    elif quiet_since is None:
                        quiet_since = now
                    elif now - quiet_since > 5.0:
                        # Give a track change or a short pause a few seconds before going quiet.
                        break
        finally:
            try:
                proc.terminate()
                proc.wait(timeout=0.8)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass
            self._proc = None
            with self._lock:
                self.listening_to = None
        self._update_status(self._outputting)
