"""Small rotating application log in the XDG data folder.

The tray menu's "Open Log Folder" opens :func:`log_dir`. The log is plain text, capped at
about 2 MiB (one rotation), and never raises into the UI or audio threads.
"""

from __future__ import annotations

import datetime
import os
import threading
from pathlib import Path

_LOCK = threading.Lock()
_MAX_BYTES = 2 * 1024 * 1024


def log_dir() -> Path:
    base = os.environ.get("XDG_DATA_HOME") or os.path.join(os.path.expanduser("~"), ".local", "share")
    return Path(base) / "BeatBorder"


def log_path() -> Path:
    return log_dir() / "beatborder.log"


def log(message: str) -> None:
    try:
        with _LOCK:
            folder = log_dir()
            folder.mkdir(parents=True, exist_ok=True)
            target = folder / "beatborder.log"
            try:
                if target.exists() and target.stat().st_size > _MAX_BYTES:
                    target.replace(folder / "beatborder.log.old")
            except OSError:
                pass
            stamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
            with open(target, "a", encoding="utf-8") as f:
                f.write("%s  %s\n" % (stamp, str(message).rstrip("\n")))
    except Exception:
        pass


def ensure_log_dir() -> Path:
    folder = log_dir()
    try:
        folder.mkdir(parents=True, exist_ok=True)
    except OSError:
        pass
    return folder


def read_log() -> str:
    try:
        return log_path().read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""
