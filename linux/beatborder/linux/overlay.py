"""Linux desktop overlay using Qt (PyQt6): four click-through edge-strip windows per display.

The Qt overlay is the primary Linux target (X11 and Wayland sessions where the compositor allows
always-on-top tool windows). On Wayland, window managers often refuse absolute positioning for
ordinary clients; running the X11 session (or XWayland) gives the 1:1 edge behavior. The core
rasteriser stays platform-free and is shared with the preview renderer and tests.
"""

from __future__ import annotations

import math
import time
from typing import List, Optional, Tuple

from PyQt6.QtCore import Qt, QTimer
from PyQt6.QtGui import QGuiApplication, QImage, QPainter
from PyQt6.QtWidgets import QApplication, QWidget

from ..rim_raster import RimRaster
from ..settings import AnimationMode, DisplayScope, RenderResolution


class _StripWindow(QWidget):
    def __init__(self) -> None:
        super().__init__()
        flags = (Qt.WindowType.FramelessWindowHint | Qt.WindowType.WindowStaysOnTopHint
                 | Qt.WindowType.Tool | Qt.WindowType.WindowTransparentForInput
                 | Qt.WindowType.X11BypassWindowManagerHint)
        self.setWindowFlags(flags)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)
        self.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self._image: Optional[QImage] = None

    def set_image(self, image: Optional[QImage]) -> None:
        self._image = image
        self.update()

    def paintEvent(self, event) -> None:  # noqa: N802 - Qt override
        if self._image is None:
            return
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        p.drawImage(self.rect(), self._image)
        p.end()


class _MonitorRim:
    def __init__(self, screen, raster: RimRaster, scale: float, origin: Tuple[int, int],
                 refresh_rate: float = 60.0) -> None:
        self.screen = screen
        self.raster = raster
        self.scale = scale
        self.refresh_rate = max(float(refresh_rate or 60.0), 30.0)
        self.widgets: List[_StripWindow] = []
        ox, oy = origin
        for (x, y, w, h) in raster.strips:
            wgt = _StripWindow()
            gx = ox + round(x / scale)
            gy = oy + round(y / scale)
            gw = max(1, round(w / scale))
            gh = max(1, round(h / scale))
            wgt.setGeometry(gx, gy, gw, gh)
            self.widgets.append(wgt)

    def render(self, frame) -> None:
        self.raster.prepare(frame)
        for idx, wgt in enumerate(self.widgets):
            x, y, w, h = self.raster.strips[idx]
            rgba = self.raster.render(idx)
            img = QImage(rgba, w, h, w * 4, QImage.Format.Format_RGBA8888_Premultiplied).copy()
            wgt.set_image(img)

    def show(self, on: bool) -> None:
        for wgt in self.widgets:
            if on:
                wgt.show()
                wgt.raise_()
            else:
                wgt.hide()

    def close(self) -> None:
        for wgt in self.widgets:
            wgt.close()
            wgt.deleteLater()
        self.widgets.clear()


class QtOverlayRenderer:
    """Paints the rim on every screen through click-through edge windows."""

    def __init__(self, engine, store) -> None:
        self.engine = engine
        self.store = store
        self.app = QApplication.instance() or QApplication([])
        self._monitors: List[_MonitorRim] = []
        self._timer = QTimer()
        self._timer.setSingleShot(True)
        self._timer.timeout.connect(self._tick)
        self._layout_requested = True
        self._running = False
        self._shown = False
        self._last_layout_key = None
        self._last_visible = False
        self._wake_requested = False
        self._screen_connections = []
        for name in ("screenAdded", "screenRemoved", "primaryScreenChanged"):
            signal = getattr(self.app, name, None)
            if signal is not None:
                try:
                    signal.connect(self._screen_topology_changed)
                except Exception:
                    pass

    def _screen_topology_changed(self, *_args) -> None:
        self.request_layout()

    def request_layout(self) -> None:
        self._layout_requested = True
        self.wake()

    def wake(self) -> None:
        self._wake_requested = True
        if self._running and not self._timer.isActive():
            self._timer.start(0)

    def start(self) -> None:
        if self._running:
            return
        self._running = True
        self._layout()
        self._timer.start(0)

    def stop(self) -> None:
        self._running = False
        self._timer.stop()
        for m in self._monitors:
            m.close()
        self._monitors.clear()

    def _layout(self) -> None:
        self._layout_requested = False
        for screen, slot in self._screen_connections:
            try:
                screen.geometryChanged.disconnect(slot)
            except Exception:
                pass
        self._screen_connections.clear()
        for m in self._monitors:
            m.close()
        self._monitors.clear()
        self._shown = False
        s = self.store.current
        primary = QGuiApplication.primaryScreen()
        primary_name = primary.name() if primary is not None else ""
        for screen in QGuiApplication.screens():
            slot = lambda *_args: self.request_layout()
            try:
                screen.geometryChanged.connect(slot)
                self._screen_connections.append((screen, slot))
            except Exception:
                pass
            if s.displays == DisplayScope.MAIN and screen.name() != primary_name:
                continue
            geo = screen.geometry()
            dpr = max(1.0, float(screen.devicePixelRatio()))
            render_scale = RenderResolution.render_scale(
                s.resolution, geo.width(), geo.height(), dpr, s.quality)
            w = max(4, int(round(geo.width() * render_scale)))
            h = max(4, int(round(geo.height() * render_scale)))
            try:
                raster = RimRaster(w, h, render_scale, float(s.thickness), s.mode)
                refresh = float(screen.refreshRate() or 60.0)
                self._monitors.append(_MonitorRim(screen, raster, render_scale,
                                                  (geo.x(), geo.y()), refresh))
            except Exception:
                continue
        self._last_layout_key = (s.displays, s.quality, s.resolution)
        if not self._last_visible:
            for m in self._monitors:
                m.show(False)

    def _panel_rate(self) -> float:
        """Highest display refresh rate in use; Infinite is paced to this like the Mac/Windows apps."""
        if not self._monitors:
            return 60.0
        return max(m.refresh_rate for m in self._monitors)

    def _tick(self) -> None:
        if not self._running:
            return
        frame_start = time.monotonic()
        wake_requested = self._wake_requested
        self._wake_requested = False
        s = self.store.current
        layout_changed = self._layout_requested or self._last_layout_key != (s.displays, s.quality, s.resolution)
        if layout_changed:
            self._layout()
        for m in self._monitors:
            if (abs(m.raster.laid_out_thickness - s.thickness) > 0.01
                    or m.raster.mode != s.mode):
                layout_changed = True
                self._layout()
                break
        # Frames reach the glass about one refresh after now.
        panel_rate = self._panel_rate()
        target_rate = self.engine.wanted_frame_rate
        paced = min(target_rate, panel_rate) if target_rate > 0 else 30.0
        lead = 1.0 / max(paced, 30.0)
        f = self.engine.frame(frame_start + lead)
        visible = bool(s.enabled or self.engine.master > 0)
        wanted = self.engine.wanted_frame_rate
        rate = min(wanted, panel_rate) if wanted > 0 else 0.0
        if visible:
            # A still/resting frame only needs repainting when something woke the overlay.
            if rate > 0 or wake_requested or layout_changed or not self._shown:
                for m in self._monitors:
                    m.render(f)
            if not self._shown:
                for m in self._monitors:
                    m.show(True)
                self._shown = True
            self._last_visible = True
        elif self._shown:
            for m in self._monitors:
                m.show(False)
            self._shown = False
            self._last_visible = False
        if not visible or rate <= 0:
            interval = 100
        else:
            interval = max(1, int(round(1000.0 / rate)))
            elapsed = time.monotonic() - frame_start
            if interval / 1000.0 < elapsed:
                interval = 1
        if self._running:
            self._timer.start(interval)
