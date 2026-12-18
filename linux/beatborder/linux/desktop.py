"""Desktop preferences and login items: the Linux counterparts of the Mac's OS tie-ins.

* Reduced animation: GNOME's ``org.gnome.desktop.interface enable-animations`` set to false (also
  what Cinnamon, Budgie and others follow through GTK), or KDE Plasma's animation speed set to
  instant (``AnimationDurationFactor=0`` in kdeglobals). It plays the part of the Mac's Reduce
  Motion and Dim Flashing Lights: Reduce Flashing is in effect and the lights stop travelling.
* Power saver: power-profiles-daemon (or tuned-ppd) reporting the ``power-saver`` profile plays
  the part of Low Power Mode and caps the light at 30 fps.
* Launch at login: an XDG autostart entry in ``~/.config/autostart`` (SMAppService on the Mac).

Preferences are read on a background thread every couple of seconds, so the render loop only
reads two cached booleans.
"""

from __future__ import annotations

import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
from pathlib import Path
from typing import Callable, List, Optional, Tuple

Runner = Callable[[List[str]], Optional[str]]


def _run(args: List[str]) -> Optional[str]:
    """Run a short command and return its stdout, or None when it isn't there or fails."""
    if shutil.which(args[0]) is None:
        return None
    try:
        out = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2.0, check=False)
    except Exception:
        return None
    if out.returncode != 0:
        return None
    return out.stdout.decode("utf-8", "replace")


def _config_home() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config"))


def _kde_animation_factor(config_home: Optional[Path] = None) -> Optional[float]:
    path = (config_home or _config_home()) / "kdeglobals"
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    group = ""
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("[") and line.endswith("]"):
            group = line[1:-1]
            continue
        if group == "KDE" and line.startswith("AnimationDurationFactor"):
            _, _, value = line.partition("=")
            try:
                return float(value.strip())
            except ValueError:
                return None
    return None


def reduced_animation(run: Runner = _run, config_home: Optional[Path] = None) -> bool:
    """The desktop asks apps to keep animation to a minimum."""
    gnome = run(["gsettings", "get", "org.gnome.desktop.interface", "enable-animations"])
    if gnome is not None and gnome.strip().lower() == "false":
        return True
    factor = _kde_animation_factor(config_home)
    if factor is not None and factor <= 0.0:
        return True
    return False


def power_saver(run: Runner = _run, platform_profile: Path = Path("/sys/firmware/acpi/platform_profile")) -> bool:
    """power-profiles-daemon (or tuned-ppd) is in its power-saver profile."""
    profile = run(["powerprofilesctl", "get"])
    if profile is not None:
        return profile.strip() == "power-saver"
    for service, path in (("org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles"),
                          ("net.hadess.PowerProfiles", "/net/hadess/PowerProfiles")):
        reply = run(["gdbus", "call", "--system", "--dest", service, "--object-path", path,
                     "--method", "org.freedesktop.DBus.Properties.Get", service, "ActiveProfile"])
        if reply is not None:
            return "power-saver" in reply
    return False


class DesktopPreferences:
    """Caches the desktop's reduced-animation and power-saver states, refreshed in the background."""

    def __init__(self, interval: float = 2.0, run: Runner = _run) -> None:
        self.interval = interval
        self._run = run
        self.reduce_animation = False
        self.power_saver = False
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._listeners: List[Callable[[], None]] = []

    def on_change(self, fn: Callable[[], None]) -> None:
        self._listeners.append(fn)

    def refresh(self) -> bool:
        """Read both states now; True when either changed."""
        try:
            ra = reduced_animation(self._run)
        except Exception:
            ra = False
        try:
            ps = power_saver(self._run)
        except Exception:
            ps = False
        changed = ra != self.reduce_animation or ps != self.power_saver
        self.reduce_animation = ra
        self.power_saver = ps
        if changed:
            for fn in list(self._listeners):
                try:
                    fn()
                except Exception:
                    pass
        return changed

    def start(self) -> None:
        if self._thread is not None:
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, name="BeatBorder desktop prefs", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        if self._thread is not None:
            self._thread.join(timeout=1.0)
            self._thread = None

    def _loop(self) -> None:
        while not self._stop.is_set():
            self.refresh()
            self._stop.wait(self.interval)


# ------------------------------------------------------------------------------ launch at login


def autostart_path() -> Path:
    return _config_home() / "autostart" / "beatborder.desktop"


def _desktop_quote(arg: str) -> str:
    """Quote one Exec= argument per the Desktop Entry spec."""
    if arg and not re.search(r'[\s"\'\\`$<>~|&;*?#()]', arg):
        return arg
    escaped = arg.replace("\\", "\\\\").replace('"', '\\"').replace("`", "\\`").replace("$", "\\$")
    return '"%s"' % escaped


def launch_command() -> List[str]:
    """How this BeatBorder is started: run.sh in the app folder, else ``python -m beatborder``."""
    launcher = Path(__file__).resolve().parents[2] / "run.sh"
    if launcher.exists():
        return [str(launcher)]
    return [sys.executable, "-m", "beatborder"]


def launch_at_login_enabled(path: Optional[Path] = None) -> bool:
    target = path or autostart_path()
    try:
        text = target.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return False
    for line in text.splitlines():
        key, _, value = line.partition("=")
        key = key.strip()
        if key == "Hidden" and value.strip().lower() == "true":
            return False
        if key == "X-GNOME-Autostart-enabled" and value.strip().lower() == "false":
            return False
    return True


def set_launch_at_login(on: bool, path: Optional[Path] = None,
                        command: Optional[List[str]] = None) -> Tuple[bool, str]:
    """Add or remove the autostart entry. Returns (ok, error message)."""
    target = path or autostart_path()
    try:
        if on:
            target.parent.mkdir(parents=True, exist_ok=True)
            exec_line = " ".join(_desktop_quote(a) for a in (command or launch_command()))
            target.write_text(
                "[Desktop Entry]\n"
                "Type=Application\n"
                "Name=BeatBorder\n"
                "Comment=A neon rim light that moves with your music.\n"
                "Exec=%s\n"
                "Icon=beatborder\n"
                "Terminal=false\n"
                "X-GNOME-Autostart-enabled=true\n" % exec_line,
                encoding="utf-8")
        elif target.exists():
            target.unlink()
        return True, ""
    except OSError as exc:
        return False, exc.strerror or str(exc)


def exec_args(path: Optional[Path] = None) -> Optional[List[str]]:
    """The autostart entry's command line, for tests and diagnostics."""
    target = path or autostart_path()
    try:
        for line in target.read_text(encoding="utf-8").splitlines():
            if line.startswith("Exec="):
                return shlex.split(line[5:])
    except (OSError, ValueError):
        return None
    return None
