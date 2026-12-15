"""PulseAudio / PipeWire monitor capture for the Linux beat detector.

Uses ``parec`` (provided by pulseaudio-utils and pipewire-pulse) to read the default output's
monitor source as mono float32 at 48 kHz. Nothing is written to disk: samples go straight into
``BeatDetector``. Capture runs only while a music app is playing and BeatBorder needs beats.
"""

from __future__ import annotations

import shutil
import struct
import subprocess
import threading
import time
from typing import List, Optional, Sequence

from ..beat_detector import BeatDetector
from ..beat_state import BeatState
from ..settings import Quality

SAMPLE_RATE = 48000


def capture_command(device: str, rate: int = SAMPLE_RATE) -> List[str]:
    """Command for parec: mono float32 PCM on stdout, low latency."""
    return [
        "parec",
        "--device=" + device,
        "--format=float32le",
        "--rate=" + str(rate),
        "--channels=1",
        "--latency-msec=20",
        "--client-name=BeatBorder",
        "--stream-name=BeatBorder beat detection",
    ]


def parse_default_sink(text: str) -> str:
    """Parse ``pactl get-default-sink`` (or ``pactl info`` output)."""
    line = text.strip().splitlines()[0].strip() if text.strip() else ""
    if line:
        return line
    return ""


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


class AudioCapture:
    def __init__(self, beat_state: Optional[BeatState] = None, detector: Optional[BeatDetector] = None) -> None:
        self.beat_state = beat_state or BeatState()
        self.detector = detector or BeatDetector(self.beat_state)
        self._lock = threading.RLock()
        self._stop = threading.Event()
        self._wake = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._target_app: Optional[str] = None
        self._target_playing = False
        self._wanted_hop = Quality.analysis_hop(Quality.NORMAL)
        self._sync_offset_ms = 0.0
        self._restart = False
        self.status = "Beat Sync: waiting for music"
        self._proc: Optional[subprocess.Popen] = None
        self._stopped_playing_at = -100.0
        self._listening_name: Optional[str] = None

    def start(self) -> None:
        if self._thread is not None:
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, name="BeatBorder audio", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._wake.set()
        if self._thread is not None:
            self._thread.join(timeout=2.0)
            self._thread = None

    def set_target(self, app: Optional[str], playing: bool, active: bool) -> None:
        with self._lock:
            new_app = app if active else None
            if new_app != self._target_app:
                self._restart = True
            if self._target_playing and not playing:
                self._stopped_playing_at = time.monotonic()
            self._target_app = new_app
            self._target_playing = playing and active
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
        # Process loopback/parec taps before the device buffer, so it is heard a little later.
        self.detector.set_latency(0.035 + milliseconds / 1000.0)

    def _should_listen(self) -> Optional[str]:
        with self._lock:
            if self._target_app is None:
                return None
            if self._target_playing or time.monotonic() - self._stopped_playing_at < 5.0:
                return self._target_app
            return None

    def _keep_going(self, app: str) -> bool:
        with self._lock:
            return (not self._stop.is_set() and not self._restart
                    and self._should_listen() == app)

    def _default_sink(self) -> str:
        for args in (["pactl", "get-default-sink"], ["pactl", "info"]):
            try:
                r = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                   timeout=1.5, check=False)
                text = r.stdout.decode("utf-8", "replace")
                if args[1] == "info":
                    for line in text.splitlines():
                        if line.strip().startswith("Default Sink:"):
                            return line.split(":", 1)[1].strip()
                else:
                    sink = parse_default_sink(text)
                    if sink:
                        return sink
            except Exception:
                continue
        return ""

    def _run(self) -> None:
        while not self._stop.is_set():
            app = self._should_listen()
            if app is None:
                self.status = "Beat Sync: waiting for music"
                self._wake.wait(1.0)
                self._wake.clear()
                continue
            with self._lock:
                self._restart = False
                hop = self._wanted_hop
                name = app
            if shutil.which("parec") is None:
                self.status = "Beat Sync unavailable: install parec (pulseaudio-utils or pipewire-pulse)"
                self._wake.wait(2.0)
                self._wake.clear()
                continue
            try:
                self._capture(name, hop)
            except Exception as exc:
                self.status = "Beat Sync: retrying\u2026 (%s)" % str(exc)[:80]
                self._wake.wait(1.5)
                self._wake.clear()

    def _capture(self, app_name: str, hop: int) -> None:
        sink = self._default_sink()
        device = monitor_device(sink)
        cmd = capture_command(device)
        self.detector.configure(float(SAMPLE_RATE), hop)
        self.detector.set_latency(0.035 + self._sync_offset_ms / 1000.0)
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
        self._proc = proc
        self._listening_name = app_name
        self.status = "Beat Sync: listening to %s" % app_name
        carry = b""
        started = time.monotonic()
        try:
            assert proc.stdout is not None
            while self._keep_going(app_name) and not self._stop.is_set():
                chunk = proc.stdout.read(4096)
                if not chunk:
                    break
                samples, carry = decode_float32le(chunk, carry)
                if samples:
                    now = time.monotonic()
                    start = now - len(samples) / float(SAMPLE_RATE)
                    self.detector.process(samples, start)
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
            self._listening_name = None
            _ = started
