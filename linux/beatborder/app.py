"""Command line entry point and diagnostics for BeatBorder for Linux."""

from __future__ import annotations

import os
import platform
import shutil
import sys
from typing import List, Optional

from . import __version__


def diagnostics() -> int:
    print("BeatBorder for Linux %s" % __version__)
    print("Python: %s" % platform.python_version())
    print("System: %s %s" % (platform.system(), platform.release()))
    print("Session: wayland=%s x11=%s" % (os.environ.get("WAYLAND_DISPLAY", ""), os.environ.get("DISPLAY", "")))
    for tool, hint in (("playerctl", "MPRIS music info"), ("parec", "PulseAudio/PipeWire capture"),
                       ("pactl", "default sink lookup")):
        found = shutil.which(tool)
        print("  %-10s %s (%s)" % (tool, found or "missing", hint))
    for module, hint in (("PyQt6.QtWidgets", "desktop overlay, tray and 1:1 windows"),
                         ("numpy", "faster FFT and rim raster (optional)"),
                         ("PIL", "extra artwork formats (optional)"),
                         ("tkinter", "fallback preview window")):
        try:
            __import__(module)
            print("  %-15s ok (%s)" % (module, hint))
        except Exception:
            print("  %-15s missing (%s)" % (module, hint))
    print("Settings: %s" % _config_path())
    from .applog import log_dir
    print("Log folder: %s" % log_dir())
    return 0


def _config_path() -> str:
    from .settings import default_config_path
    return str(default_config_path())


def main(argv: Optional[List[str]] = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if "--version" in args:
        print("BeatBorder %s" % __version__)
        return 0
    if "--help" in args or "-h" in args:
        print("BeatBorder for Linux %s" % __version__)
        print("Usage: run.sh [--diagnostics | --preview [OUT.png] | --version]")
        print("Without flags it starts the tray app (PyQt6) or preview window (Tk fallback).")
        return 0
    if "--diagnostics" in args:
        return diagnostics()
    preview_index = None
    if "--preview" in args:
        preview_index = args.index("--preview")
    elif args and args[0] == "preview":
        preview_index = 0
    if preview_index is not None:
        from .preview import render_contact_sheet
        path = "docs/preview-linux.png"
        if preview_index + 1 < len(args) and not args[preview_index + 1].startswith("-"):
            path = args[preview_index + 1]
        w, h = render_contact_sheet(path)
        print("Wrote %s (%dx%d)" % (path, w, h))
        return 0

    from .applog import log
    log("Starting BeatBorder for Linux %s (Python %s, %s)" % (__version__, platform.python_version(), platform.platform()))
    from .linux.controller import BeatBorderController
    controller = BeatBorderController()
    try:
        import PyQt6.QtWidgets  # noqa: F401
        from .linux.qt_ui import run_qt
        return run_qt(controller)
    except ImportError:
        from .linux.tk_ui import run_tk
        print("BeatBorder: PyQt6 not found; using the preview window. Run ./install.sh for the full desktop overlay and tray.",
              file=sys.stderr)
        controller.launch()
        return run_tk(controller)
    except Exception as exc:
        print("BeatBorder: could not start the Qt desktop UI: %s" % exc, file=sys.stderr)
        log("Qt desktop UI failed: %r" % (exc,))
        from .linux.tk_ui import run_tk
        controller.launch()
        return run_tk(controller)
