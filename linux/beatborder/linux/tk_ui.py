"""Tkinter fallback front end, used when PyQt6 is not installed.

It runs the same engine, audio capture and MPRIS monitor and shows the live rim effect inside a
window with the core controls. The per-pixel click-through desktop overlay, tray menu and the
full 1:1 grouped Settings/Mini Player windows live in the PyQt6 front end (``qt_ui.py``).
"""

from __future__ import annotations

import sys
import time
import tkinter as tk
from tkinter import ttk
from typing import Optional

from .. import palette as palette_mod
from ..color import rgb_bytes
from ..settings import AnimationMode, ColorSource, ColorStyle, Quality


def _hex(c) -> str:
    r, g, b = rgb_bytes(c)
    return "#%02x%02x%02x" % (r, g, b)


class TkPreviewApp:
    def __init__(self, root: tk.Tk, controller) -> None:
        self.root = root
        self.controller = controller
        self.canvas: Optional[tk.Canvas] = None
        self._controls_guard = False
        root.title("BeatBorder for Linux")
        root.geometry("940x650")
        root.configure(bg="#14151c")
        root.protocol("WM_DELETE_WINDOW", self._quit)

        header = tk.Frame(root, bg="#14151c")
        header.pack(fill="x", padx=18, pady=(14, 8))
        tk.Label(header, text="BeatBorder", font=("Helvetica", 22, "bold"), fg="#f2f3f7", bg="#14151c").pack(side="left")
        self.status = tk.Label(header, text="", font=("Helvetica", 11), fg="#9ca1b2", bg="#14151c")
        self.status.pack(side="right")

        self.canvas = tk.Canvas(root, bg="#0b0c12", highlightthickness=0)
        self.canvas.pack(fill="both", expand=True, padx=18, pady=6)

        bar = tk.Frame(root, bg="#14151c")
        bar.pack(fill="x", padx=18, pady=(6, 12))
        self.enabled_var = tk.BooleanVar(value=controller.store.current.enabled)
        tk.Checkbutton(bar, text="Light on", variable=self.enabled_var, command=self._enabled_changed,
                       fg="#f2f3f7", bg="#14151c", selectcolor="#232633", activebackground="#14151c",
                       activeforeground="#f2f3f7").pack(side="left")
        tk.Label(bar, text="Animation", fg="#a2a6b5", bg="#14151c").pack(side="left", padx=(14, 4))
        self.mode_var = tk.StringVar()
        self.mode_combo = ttk.Combobox(bar, state="readonly", width=12, textvariable=self.mode_var,
                                       values=[AnimationMode.title(m) for m in AnimationMode.ALL])
        self.mode_combo.pack(side="left")
        self.mode_combo.bind("<<ComboboxSelected>>", self._mode_changed)
        tk.Label(bar, text="Colors", fg="#a2a6b5", bg="#14151c").pack(side="left", padx=(14, 4))
        self.source_var = tk.StringVar()
        self.source_combo = ttk.Combobox(bar, state="readonly", width=15, textvariable=self.source_var,
                                         values=[ColorSource.title(c) for c in ColorSource.ALL])
        self.source_combo.pack(side="left")
        self.source_combo.bind("<<ComboboxSelected>>", self._source_changed)
        tk.Label(bar, text="Color match", fg="#a2a6b5", bg="#14151c").pack(side="left", padx=(14, 4))
        self.style_var = tk.StringVar()
        self.style_combo = ttk.Combobox(bar, state="readonly", width=10, textvariable=self.style_var,
                                        values=[ColorStyle.title(c) for c in ColorStyle.ALL])
        self.style_combo.pack(side="left")
        self.style_combo.bind("<<ComboboxSelected>>", self._style_changed)
        self.note = tk.Label(root, text="Preview window mode. Install PyQt6 (./install.sh) for the click-through desktop rim, tray menu and full 1:1 windows.",
                             fg="#8f93a3", bg="#14151c", font=("Helvetica", 10))
        self.note.pack(fill="x", padx=18, pady=(0, 10))
        self._sync_controls()
        self._last = 0.0
        self._closing = False
        self.root.after(16, self._tick)

    def _sync_controls(self) -> None:
        self._controls_guard = True
        s = self.controller.store.current
        self.enabled_var.set(s.enabled)
        self.mode_var.set(AnimationMode.title(s.mode))
        self.source_var.set(ColorSource.title(s.colorSource))
        self.style_var.set(ColorStyle.title(s.colorStyle))
        self._controls_guard = False

    def _enabled_changed(self) -> None:
        if not self._controls_guard:
            self.controller.set_value("enabled", bool(self.enabled_var.get()))

    def _mode_changed(self, _=None) -> None:
        title = self.mode_var.get()
        for m in AnimationMode.ALL:
            if AnimationMode.title(m) == title:
                self.controller.set_value("mode", m)
                break

    def _source_changed(self, _=None) -> None:
        title = self.source_var.get()
        for c in ColorSource.ALL:
            if ColorSource.title(c) == title:
                self.controller.set_value("colorSource", c)
                break

    def _style_changed(self, _=None) -> None:
        title = self.style_var.get()
        for st in ColorStyle.ALL:
            if ColorStyle.title(st) == title:
                self.controller.set_value("colorStyle", st)
                break

    def _quit(self) -> None:
        self._closing = True
        self.controller.stop()
        self.root.destroy()

    def _tick(self) -> None:
        if self._closing:
            return
        now = time.monotonic()
        if now - self._last >= 1 / 30:
            self._last = now
            f = self.controller.engine.frame(now + 1 / 60)
            self._draw(f)
            self.status.configure(text=self.controller.status_text())
            self._sync_controls()
        self.root.after(16, self._tick)

    def _draw(self, f) -> None:
        c = self.canvas
        if c is None:
            return
        w = max(c.winfo_width(), 1)
        h = max(c.winfo_height(), 1)
        c.delete("all")
        c.create_rectangle(0, 0, w, h, fill="#090a11", outline="")
        lut = f.lut
        if not lut or f.intensity <= 0.001:
            return
        n = len(lut)
        bands = 18
        reach = max(18, min(h * 0.28, f.thickness * 1.35 * (1 + 0.25 * f.pulse)))
        # Four edge gradients, sampled from the same 256-stop OKLab ring as the live shader.
        def edge_color(pos: float, gain: float):
            idx = int((pos % 1.0) * n) % n
            rgb = lut[idx].srgb
            bg = (0.035, 0.039, 0.067)
            k = min(1.0, max(0.0, gain * f.intensity))
            return _hex(tuple(bg[i] + (rgb[i] - bg[i]) * k for i in range(3)))
        steps = max(24, w // 24)
        for side in range(4):
            length = w if side in (0, 2) else h
            count = steps if side in (0, 2) else max(12, h // 24)
            for i in range(count):
                t0, t1 = i / count, (i + 1) / count
                if side == 0:
                    pos = t0 * (w / (2 * (w + h)))
                    x0, y0, x1, y1 = t0 * w, 0, t1 * w + 1, reach
                elif side == 1:
                    pos = w / (2 * (w + h)) + t0 * (h / (2 * (w + h)))
                    x0, y0, x1, y1 = w - reach, t0 * h, w, t1 * h + 1
                elif side == 2:
                    pos = (w + h) / (2 * (w + h)) + (1 - t1) * (w / (2 * (w + h)))
                    x0, y0, x1, y1 = t0 * w, h - reach, t1 * w + 1, h
                else:
                    pos = (2 * w + h) / (2 * (w + h)) + (1 - t1) * (h / (2 * (w + h)))
                    x0, y0, x1, y1 = 0, t0 * h, reach, t1 * h + 1
                for b in range(8):
                    k = (1 - b / 8.0) ** 2.2
                    inset = (b / 8.0) * reach * 0.65
                    if side == 0:
                        c.create_rectangle(x0, inset, x1, inset + reach / 8 * 0.9, outline="", fill=edge_color(pos, k))
                    elif side == 1:
                        c.create_rectangle(w - inset - reach / 8 * 0.9, y0, w - inset, y1, outline="", fill=edge_color(pos, k))
                    elif side == 2:
                        c.create_rectangle(x0, h - inset - reach / 8 * 0.9, x1, h - inset, outline="", fill=edge_color(pos, k))
                    else:
                        c.create_rectangle(inset, y0, inset + reach / 8 * 0.9, y1, outline="", fill=edge_color(pos, k))


def run_tk(controller) -> int:
    try:
        root = tk.Tk()
    except tk.TclError as exc:
        print("BeatBorder: no display available (%s)." % exc, file=sys.stderr)
        print("Use the full Linux app with PyQt6, or run 'python3 -m beatborder --preview out.png'.", file=sys.stderr)
        return 1
    app = TkPreviewApp(root, controller)
    controller.start()
    root.mainloop()
    _ = app
    return 0
