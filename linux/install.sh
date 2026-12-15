#!/bin/sh
# Install BeatBorder for Linux dependencies into a local virtual environment and add a desktop entry.
# Needs: python3, python3-venv, pip; system audio/MPRIS tools: playerctl, parec/pactl
# (Debian/Ubuntu: python3-venv python3-pip playerctl pulseaudio-utils libxcb-cursor0;
#  Fedora: playerctl pulseaudio-utils python3-tkinter; PipeWire users usually already have pipewire-pulse).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$DIR"
PY="${PYTHON:-python3}"
VENV="${BEATBORDER_VENV:-$DIR/.venv}"
if ! "$PY" -m venv "$VENV" 2>/dev/null; then
  echo "Could not create a virtual environment. On Debian/Ubuntu install: sudo apt install python3-venv python3-pip" >&2
  exit 1
fi
"$VENV/bin/python" -m pip install --upgrade pip >/dev/null
"$VENV/bin/python" -m pip install -r requirements-linux.txt

# Install a desktop entry and icon for the current user. The launcher points at this folder,
# so keep the checkout where it is (or run install.sh again after moving it).
DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
"$VENV/bin/python" - "$DIR" "$DATA" "$VENV" <<'PY'
import sys
from pathlib import Path

directory = Path(sys.argv[1]).resolve()
data = Path(sys.argv[2]).expanduser()
venv = Path(sys.argv[3]).resolve()
apps = data / "applications"
icons = data / "icons" / "hicolor" / "scalable" / "apps"
apps.mkdir(parents=True, exist_ok=True)
icons.mkdir(parents=True, exist_ok=True)
icon = icons / "beatborder.svg"
icon.write_text((directory / "beatborder.svg").read_text(encoding="utf-8"), encoding="utf-8")

def quote(path: Path) -> str:
    text = str(path)
    if any(ch in text for ch in ' \t"\'\\'):
        return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'
    return text

entry = apps / "beatborder.desktop"
exec_line = quote(directory / "run.sh")
if venv != (directory / ".venv").resolve():
    exec_line = "env BEATBORDER_VENV=%s %s" % (quote(venv), exec_line)
entry.write_text(
    "[Desktop Entry]\n"
    "Type=Application\n"
    "Name=BeatBorder\n"
    "Comment=An album-colored glow around the edges of your screen\n"
    "Exec=%s\n"
    "Path=%s\n"
    "Icon=%s\n"
    "Terminal=false\n"
    "Categories=AudioVideo;Audio;Graphics;\n"
    "StartupNotify=false\n"
    "X-GNOME-Autostart-enabled=true\n" % (exec_line, directory, icon),
    encoding="utf-8",
)
print("Installed desktop entry:", entry)
PY
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$DATA/applications" >/dev/null 2>&1 || true
fi
"$VENV/bin/python" -m beatborder --diagnostics
echo
echo "Installed. Run:  ./run.sh   (or launch BeatBorder from your applications menu)"
echo "For the full edge overlay and tray, use an X11 session (or XWayland) with a compositor."
