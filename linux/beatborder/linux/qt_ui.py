"""The Linux desktop UI (PyQt6): tray menu, Settings, Welcome and Mini Player windows.

Each one is drawn after the Mac's: StatusMenu.swift (tray menu with the inline Glow slider,
playback controls and subtitles), SettingsWindow.swift (a 480-point grouped form), Welcome.swift
(520x560) and MiniPlayer.swift (a 320-point floating card). Colours follow the desktop's light or
dark appearance; texts come from :mod:`beatborder.ui_text` and :mod:`beatborder.menu_model`.
"""

from __future__ import annotations

import os
import sys
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, List, Optional, Sequence

from PyQt6.QtCore import (
    QByteArray, QEvent, QObject, QPoint, QPointF, QRect, QRectF, QSize, Qt, QTimer, QUrl,
    pyqtSignal,
)
from PyQt6.QtGui import (
    QAction, QBrush, QColor, QDesktopServices, QFont, QFontMetrics, QIcon, QImage, QKeySequence,
    QLinearGradient, QPainter, QPainterPath, QPalette, QPen, QPixmap, QShortcut,
)
from PyQt6.QtWidgets import (
    QAbstractButton, QApplication, QButtonGroup, QColorDialog, QComboBox, QFileDialog, QFrame,
    QHBoxLayout, QLabel, QMenu, QMessageBox, QPushButton, QRadioButton, QScrollArea, QSizePolicy,
    QSlider, QSystemTrayIcon, QVBoxLayout, QWidget, QWidgetAction,
)

from .. import theme as theme_mod
from .. import ui_text
from .. import updater as updater_mod
from ..applog import log
from ..color import rgb_bytes
from ..menu_model import (
    MenuEntry, build_menu, glow_label, punch_label, timing_label, tooltip, width_label,
)
from ..settings import (
    AnimationMode, ColorSource, ColorStyle, DisplayScope, FrameRateLimit, MusicSource, Quality,
    RenderResolution,
)
from . import desktop

APP_NAME = "BeatBorder"
ICON_PATH = Path(__file__).resolve().parents[2] / "beatborder.svg"


# ---------------------------------------------------------------------------
# Appearance: the Mac's grouped-form colours, light and dark
# ---------------------------------------------------------------------------


@dataclass
class Look:
    dark: bool
    window: QColor
    card: QColor
    separator: QColor
    text: QColor
    secondary: QColor
    tertiary: QColor
    control: QColor
    control_selected: QColor
    switch_off: QColor
    groove: QColor
    knob: QColor
    link: QColor
    accent: QColor
    orange: QColor
    green: QColor


def _is_dark(app: Optional[QApplication] = None) -> bool:
    forced = os.environ.get("BEATBORDER_APPEARANCE", "").lower()
    if forced in ("dark", "light"):
        return forced == "dark"
    app = app or QApplication.instance()
    try:
        scheme = app.styleHints().colorScheme()
        if scheme == Qt.ColorScheme.Dark:
            return True
        if scheme == Qt.ColorScheme.Light:
            return False
    except Exception:
        pass
    try:
        return app.palette().color(QPalette.ColorRole.Window).lightness() < 128
    except Exception:
        return False


def current_look() -> Look:
    dark = _is_dark()
    accent = None
    try:
        hl = QApplication.instance().palette().color(QPalette.ColorRole.Highlight)
        if hl.isValid() and hl.saturation() > 60:
            accent = hl
    except Exception:
        pass
    if dark:
        return Look(True, QColor(30, 30, 30), QColor(37, 37, 37), QColor(47, 47, 47),
                    QColor(255, 255, 255, 217), QColor(255, 255, 255, 140), QColor(255, 255, 255, 64),
                    QColor(54, 54, 54), QColor(80, 80, 80), QColor(67, 67, 67), QColor(58, 58, 58),
                    QColor(223, 223, 223), QColor(90, 154, 248), accent or QColor(10, 132, 255),
                    QColor(255, 159, 10), QColor(48, 209, 88))
    return Look(False, QColor(255, 255, 255), QColor(247, 247, 247), QColor(235, 235, 235),
                QColor(0, 0, 0, 217), QColor(0, 0, 0, 128), QColor(0, 0, 0, 64),
                QColor(228, 228, 228), QColor(200, 200, 200), QColor(213, 213, 213), QColor(223, 223, 223),
                QColor(255, 255, 255), QColor(43, 102, 211), accent or QColor(0, 122, 255),
                QColor(255, 149, 0), QColor(52, 199, 89))


def _state_path(store) -> Path:
    """Window positions live next to settings.json (the Mac's frame autosave names)."""
    return Path(store.path).parent / "window-state.json"


def _load_state(store) -> dict:
    import json
    try:
        data = json.loads(_state_path(store).read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _save_state(store, key: str, value) -> None:
    import json
    data = _load_state(store)
    data[key] = value
    try:
        path = _state_path(store)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data), encoding="utf-8")
    except Exception:
        pass


def _css(c: QColor) -> str:
    return "rgba(%d,%d,%d,%d)" % (c.red(), c.green(), c.blue(), c.alpha())


def _font(px: int, weight: QFont.Weight = QFont.Weight.Normal, mono_digits: bool = False) -> QFont:
    f = QFont(QApplication.font())
    f.setPixelSize(px)
    f.setWeight(weight)
    if mono_digits:
        f.setFeature(QFont.Tag("tnum"), 1) if hasattr(QFont, "Tag") else None
    return f


# ---------------------------------------------------------------------------
# Signals from worker threads to the Qt main thread
# ---------------------------------------------------------------------------


class QtBridge(QObject):
    changed = pyqtSignal()
    artworkChanged = pyqtSignal()
    dispatch = pyqtSignal(object)
    checkUpdatesRequested = pyqtSignal()
    exportThemeRequested = pyqtSignal()
    importThemeRequested = pyqtSignal()


# ---------------------------------------------------------------------------
# Small painted pieces: swatches, icons, glyphs
# ---------------------------------------------------------------------------


def _swatch_pixmap(colors, width: int = 26, height: int = 12) -> QPixmap:
    """The Mac's Swatch: a 26x12 capsule gradient with a hairline 15% black border."""
    ratio = 2
    pm = QPixmap(width * ratio, height * ratio)
    pm.setDevicePixelRatio(ratio)
    pm.fill(Qt.GlobalColor.transparent)
    if not colors:
        return pm
    if len(colors) == 1:
        colors = [colors[0], colors[0]]
    p = QPainter(pm)
    p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    grad = QLinearGradient(0, 0, width, 0)
    for i, c in enumerate(colors):
        r, g, b = rgb_bytes(c)
        grad.setColorAt(i / max(len(colors) - 1, 1), QColor(r, g, b))
    rect = QRectF(0.5, 0.5, width - 1, height - 1)
    p.setBrush(grad)
    p.setPen(QPen(QColor(0, 0, 0, 38), 0.5))
    p.drawRoundedRect(rect, height / 2, height / 2)
    p.end()
    return pm


def _tray_icon(on: bool = True) -> QIcon:
    """AppIcon.menuBarImage: a screen outline, solid with an inner frame when on, dashed when off."""
    desktop_name = os.environ.get("XDG_CURRENT_DESKTOP", "").lower()
    if "gnome" in desktop_name or "unity" in desktop_name or _is_dark():
        ink = QColor(255, 255, 255)
    else:
        ink = QColor(QApplication.instance().palette().color(QPalette.ColorRole.WindowText))
    icon = QIcon()
    for size in (16, 22, 24, 32, 48, 64):
        pm = QPixmap(size, size)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        s = size / 18.0
        screen = QRectF(2 * s, 3.5 * s, 14 * s, 11 * s)
        if on:
            p.setPen(QPen(ink, 2.2 * s))
            p.drawRoundedRect(screen, 3 * s, 3 * s)
            inner = screen.adjusted(2.6 * s, 2.6 * s, -2.6 * s, -2.6 * s)
            c = QColor(ink)
            c.setAlphaF(0.55)
            p.setPen(QPen(c, 0.8 * s))
            p.drawRoundedRect(inner, 1.2 * s, 1.2 * s)
        else:
            pen = QPen(ink, 1.2 * s)
            pen.setDashPattern([2.2 / 1.2, 1.6 / 1.2])
            p.setPen(pen)
            p.drawRoundedRect(screen.adjusted(0.5 * s, 0.5 * s, -0.5 * s, -0.5 * s), 2.5 * s, 2.5 * s)
        p.end()
        icon.addPixmap(pm)
    return icon


def _app_icon_pixmap(size: int) -> QPixmap:
    ratio = 2
    pm = QPixmap(size * ratio, size * ratio)
    pm.setDevicePixelRatio(ratio)
    pm.fill(Qt.GlobalColor.transparent)
    if ICON_PATH.exists():
        try:
            from PyQt6.QtSvg import QSvgRenderer
            r = QSvgRenderer(str(ICON_PATH))
            if r.isValid():
                p = QPainter(pm)
                p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
                r.render(p, QRectF(0, 0, size, size))
                p.end()
                return pm
        except Exception:
            pass
    # A dark tile holding a screen whose rim glows pink, violet and blue (AppIcon.dockImage).
    p = QPainter(pm)
    p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    tile = QRectF(size * 0.1, size * 0.1, size * 0.8, size * 0.8)
    p.setBrush(QColor(0x0B, 0x09, 0x12))
    p.setPen(Qt.PenStyle.NoPen)
    p.drawRoundedRect(tile, size * 0.18, size * 0.18)
    grad = QLinearGradient(0, 0, size, size)
    grad.setColorAt(0, QColor(0xFF, 0x3C, 0xAC))
    grad.setColorAt(0.5, QColor(0x7F, 0x5A, 0xF0))
    grad.setColorAt(1, QColor(0x2B, 0x86, 0xC5))
    p.setPen(QPen(QBrush(grad), size * 0.05))
    p.setBrush(Qt.BrushStyle.NoBrush)
    p.drawRoundedRect(tile.adjusted(size * 0.12, size * 0.16, -size * 0.12, -size * 0.16), size * 0.05, size * 0.05)
    p.end()
    return pm


def _glyph(kind: str, size: float, color: QColor) -> QPixmap:
    """SF Symbols stand-ins: backward.fill, forward.fill, play.fill, pause.fill, music.note,
    xmark.circle.fill, star, waveform, exclamationmark.triangle, power, checkmark."""
    ratio = 2
    box = int(size * 1.6) + 2
    pm = QPixmap(box * ratio, box * ratio)
    pm.setDevicePixelRatio(ratio)
    pm.fill(Qt.GlobalColor.transparent)
    p = QPainter(pm)
    p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    p.setPen(Qt.PenStyle.NoPen)
    p.setBrush(color)
    c = box / 2.0
    h = size * 0.78

    def tri(x0: float, pointing_right: bool, w: float) -> None:
        path = QPainterPath()
        if pointing_right:
            path.moveTo(x0, c - h / 2)
            path.lineTo(x0 + w, c)
            path.lineTo(x0, c + h / 2)
        else:
            path.moveTo(x0 + w, c - h / 2)
            path.lineTo(x0, c)
            path.lineTo(x0 + w, c + h / 2)
        path.closeSubpath()
        p.drawPath(path)

    if kind in ("forward", "backward"):
        w = h * 0.62
        x = c - w
        tri(x, kind == "forward", w)
        tri(x + w * 0.92, kind == "forward", w)
    elif kind == "play":
        w = h * 0.86
        tri(c - w * 0.42, True, w)
    elif kind == "pause":
        bw = h * 0.28
        gap = h * 0.22
        p.drawRoundedRect(QRectF(c - gap / 2 - bw, c - h / 2, bw, h), bw * 0.25, bw * 0.25)
        p.drawRoundedRect(QRectF(c + gap / 2, c - h / 2, bw, h), bw * 0.25, bw * 0.25)
    elif kind == "note":
        stem_x = c + size * 0.18
        p.drawEllipse(QRectF(c - size * 0.38, c + size * 0.05, size * 0.42, size * 0.32))
        p.drawRect(QRectF(stem_x - size * 0.06, c - size * 0.42, size * 0.09, size * 0.62))
        path = QPainterPath()
        path.moveTo(stem_x - size * 0.06, c - size * 0.42)
        path.lineTo(stem_x + size * 0.32, c - size * 0.30)
        path.lineTo(stem_x + size * 0.32, c - size * 0.14)
        path.lineTo(stem_x - size * 0.06, c - size * 0.26)
        path.closeSubpath()
        p.drawPath(path)
    elif kind == "xmark":
        p.drawEllipse(QPointF(c, c), size / 2, size / 2)
        pen = QPen(QColor(255, 255, 255, 230) if color.lightness() < 128 else QColor(0, 0, 0, 200), size * 0.11)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        p.setPen(pen)
        d = size * 0.17
        p.drawLine(QPointF(c - d, c - d), QPointF(c + d, c + d))
        p.drawLine(QPointF(c - d, c + d), QPointF(c + d, c - d))
    elif kind == "star":
        import math
        path = QPainterPath()
        for i in range(10):
            r = size * 0.5 if i % 2 == 0 else size * 0.22
            a = -math.pi / 2 + i * math.pi / 5
            pt = QPointF(c + r * math.cos(a), c + r * math.sin(a))
            path.moveTo(pt) if i == 0 else path.lineTo(pt)
        path.closeSubpath()
        p.setBrush(Qt.BrushStyle.NoBrush)
        pen = QPen(color, max(size * 0.09, 1.0))
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        p.setPen(pen)
        p.drawPath(path)
    elif kind == "waveform":
        pen = QPen(color, max(size * 0.11, 1.2))
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        p.setPen(pen)
        heights = (0.25, 0.55, 0.85, 0.45, 0.7, 0.3)
        step = size * 0.17
        x0 = c - step * (len(heights) - 1) / 2
        for i, hh in enumerate(heights):
            x = x0 + i * step
            p.drawLine(QPointF(x, c - size * hh / 2), QPointF(x, c + size * hh / 2))
    elif kind == "warning":
        path = QPainterPath()
        path.moveTo(c, c - size * 0.45)
        path.lineTo(c + size * 0.5, c + size * 0.42)
        path.lineTo(c - size * 0.5, c + size * 0.42)
        path.closeSubpath()
        p.drawPath(path)
        p.setBrush(QColor(0, 0, 0, 200) if color.lightness() > 128 else QColor(255, 255, 255, 220))
        p.drawRect(QRectF(c - size * 0.05, c - size * 0.18, size * 0.1, size * 0.34))
        p.drawEllipse(QPointF(c, c + size * 0.28), size * 0.06, size * 0.06)
    elif kind == "power":
        pen = QPen(color, size * 0.13)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        p.setPen(pen)
        p.setBrush(Qt.BrushStyle.NoBrush)
        r = size * 0.42
        p.drawArc(QRectF(c - r, c - r + size * 0.05, 2 * r, 2 * r), 125 * 16, 290 * 16)
        p.drawLine(QPointF(c, c - size * 0.5), QPointF(c, c))
    elif kind == "checkmark":
        pen = QPen(color, size * 0.16)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        p.setPen(pen)
        p.setBrush(Qt.BrushStyle.NoBrush)
        path = QPainterPath()
        path.moveTo(c - size * 0.38, c + size * 0.02)
        path.lineTo(c - size * 0.1, c + size * 0.3)
        path.lineTo(c + size * 0.4, c - size * 0.32)
        p.drawPath(path)
    p.end()
    return pm


class GlyphButton(QAbstractButton):
    """A borderless symbol button (Mac's plain-style buttons around SF Symbols)."""

    def __init__(self, kind: str, size: float, box: QSize, color: QColor, tip: str = "",
                 parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.kind = kind
        self.glyph_size = size
        self.color = color
        self.setFixedSize(box)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        if tip:
            self.setToolTip(tip)
            self.setAccessibleName(tip)
        self._down = False

    def set_kind(self, kind: str, tip: str = "") -> None:
        self.kind = kind
        if tip:
            self.setToolTip(tip)
            self.setAccessibleName(tip)
        self.update()

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        color = QColor(self.color)
        if self.isDown():
            color.setAlphaF(color.alphaF() * 0.6)
        pm = _glyph(self.kind, self.glyph_size, color)
        w = pm.width() / pm.devicePixelRatio()
        h = pm.height() / pm.devicePixelRatio()
        p.drawPixmap(QPointF((self.width() - w) / 2, (self.height() - h) / 2), pm)
        p.end()


# ---------------------------------------------------------------------------
# Form controls drawn after the Mac's
# ---------------------------------------------------------------------------


class Switch(QAbstractButton):
    """The Mac's switch-style Toggle."""

    def __init__(self, look: Look, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.look = look
        self.setCheckable(True)
        self.setFixedSize(38, 22)
        self.setCursor(Qt.CursorShape.PointingHandCursor)

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        if not self.isEnabled():
            p.setOpacity(0.45)
        track = QRectF(1, 2, 36, 18)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(self.look.accent if self.isChecked() else self.look.switch_off)
        p.drawRoundedRect(track, 9, 9)
        knob_w, knob_h = 22.0, 14.0
        x = track.right() - 2 - knob_w if self.isChecked() else track.left() + 2
        knob = QRectF(x, track.top() + 2, knob_w, knob_h)
        p.setBrush(QColor(0, 0, 0, 40))
        p.drawRoundedRect(knob.translated(0, 0.6), 7, 7)
        p.setBrush(QColor(255, 255, 255))
        p.drawRoundedRect(knob, 7, 7)
        p.end()


class PopupButton(QComboBox):
    """A Picker in a grouped form: the value right-aligned next to an up/down chevron capsule."""

    def __init__(self, look: Look, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.look = look
        self.setFont(_font(13))
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setSizeAdjustPolicy(QComboBox.SizeAdjustPolicy.AdjustToContents)
        self.setIconSize(QSize(26, 12))

    def sizeHint(self) -> QSize:  # noqa: N802
        fm = QFontMetrics(self.font())
        widest = max([fm.horizontalAdvance(self.itemText(i)) for i in range(self.count())] or [40])
        icon = 34 if any(not self.itemIcon(i).isNull() for i in range(self.count())) else 0
        return QSize(widest + icon + 34, 24)

    def minimumSizeHint(self) -> QSize:  # noqa: N802
        return self.sizeHint()

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        if not self.isEnabled():
            p.setOpacity(0.45)
        r = self.rect()
        chev = QRectF(r.right() - 22, (r.height() - 18) / 2, 18, 18)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(self.look.control)
        p.drawRoundedRect(chev, 5, 5)
        pen = QPen(self.look.text, 1.3)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        p.setPen(pen)
        cx, cy = chev.center().x(), chev.center().y()
        p.drawPolyline([QPointF(cx - 3, cy - 1.8), QPointF(cx, cy - 4.6), QPointF(cx + 3, cy - 1.8)])
        p.drawPolyline([QPointF(cx - 3, cy + 1.8), QPointF(cx, cy + 4.6), QPointF(cx + 3, cy + 1.8)])
        p.setFont(self.font())
        p.setPen(self.look.text)
        fm = QFontMetrics(self.font())
        text = self.currentText()
        tw = fm.horizontalAdvance(text)
        right = chev.left() - 8
        p.drawText(QRectF(right - tw, 0, tw, r.height()), Qt.AlignmentFlag.AlignVCenter, text)
        icon = self.itemIcon(self.currentIndex()) if self.currentIndex() >= 0 else QIcon()
        if not icon.isNull():
            pm = icon.pixmap(QSize(26, 12))
            p.drawPixmap(QPointF(right - tw - 8 - 26, (r.height() - 12) / 2), pm)
        p.end()


class Segmented(QWidget):
    """A segmented Picker."""

    changed = pyqtSignal(object)

    def __init__(self, look: Look, items: Sequence, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.look = look
        self.items = list(items)        # (title, value)
        self.index = 0
        self.setFixedHeight(24)
        self.setFont(_font(13))
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)

    def set_value(self, value) -> None:
        for i, (_t, v) in enumerate(self.items):
            if v == value:
                self.index = i
        self.update()

    def value(self):
        return self.items[self.index][1]

    def _rects(self) -> List[QRectF]:
        n = max(len(self.items), 1)
        w = self.width() / n
        return [QRectF(i * w, 0, w, self.height()) for i in range(n)]

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802
        for i, r in enumerate(self._rects()):
            if r.contains(event.position()):
                if i != self.index:
                    self.index = i
                    self.update()
                    self.changed.emit(self.items[i][1])
                break

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(self.look.control)
        p.drawRoundedRect(QRectF(self.rect()), 7, 7)
        rects = self._rects()
        sel = rects[self.index].adjusted(1, 1, -1, -1)
        p.setBrush(self.look.control_selected)
        p.drawRoundedRect(sel, 6, 6)
        p.setFont(self.font())
        p.setPen(self.look.text)
        for (title, _v), r in zip(self.items, rects):
            p.drawText(r, Qt.AlignmentFlag.AlignCenter, title)
        p.end()


def _slider(look: Look, minimum: float, maximum: float, steps: int = 1000) -> QSlider:
    s = QSlider(Qt.Orientation.Horizontal)
    s.setRange(0, steps)
    s.setProperty("bb_min", minimum)
    s.setProperty("bb_max", maximum)
    s.setStyleSheet(
        "QSlider { background: transparent; min-height: 22px; }"
        "QSlider::groove:horizontal { height: 4px; border-radius: 2px; background: %s; }"
        "QSlider::sub-page:horizontal { height: 4px; border-radius: 2px; background: %s; }"
        "QSlider::add-page:horizontal { height: 4px; border-radius: 2px; background: %s; }"
        "QSlider::handle:horizontal { width: 22px; height: 16px; margin: -6px 0; border-radius: 8px;"
        " background: %s; border: 1px solid rgba(0,0,0,40); }"
        "QSlider::handle:horizontal:disabled { background: %s; }"
        % (_css(look.groove), _css(look.accent), _css(look.groove), _css(look.knob), _css(look.control)))
    return s


def _slider_value(s: QSlider) -> float:
    lo, hi = float(s.property("bb_min")), float(s.property("bb_max"))
    return lo + (hi - lo) * s.value() / float(s.maximum())


def _slider_set(s: QSlider, value: float) -> None:
    lo, hi = float(s.property("bb_min")), float(s.property("bb_max"))
    raw = int(round((min(max(value, lo), hi) - lo) / (hi - lo) * s.maximum())) if hi > lo else 0
    if s.value() != raw and not s.isSliderDown():
        s.blockSignals(True)
        s.setValue(raw)
        s.blockSignals(False)


class MacButton(QPushButton):
    """A bordered push button (the form's default button style)."""

    def __init__(self, text: str, look: Look, large: bool = False, parent: Optional[QWidget] = None) -> None:
        super().__init__(text, parent)
        self.look = look
        self.setFont(_font(13))
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        h = 28 if large else 24
        pad = 14 if large else 12
        self.setFixedHeight(h)
        radius = h // 2 if large else 6
        self.setStyleSheet(
            "QPushButton { background: %s; color: %s; border: none; border-radius: %dpx; padding: 0 %dpx; }"
            "QPushButton:pressed { background: %s; }"
            "QPushButton:disabled { color: %s; }"
            % (_css(look.control), _css(look.text), radius, pad, _css(look.control_selected),
               _css(look.tertiary)))


class LinkButton(QPushButton):
    def __init__(self, text: str, look: Look, px: int = 10, parent: Optional[QWidget] = None) -> None:
        super().__init__(text, parent)
        self.setFont(_font(px))
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFlat(True)
        self.setStyleSheet("QPushButton { color: %s; border: none; background: transparent; padding: 0; }"
                           % _css(look.link))


class ColorWell(QAbstractButton):
    """ColorPicker's well: a rounded swatch of the colour."""

    def __init__(self, look: Look, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.look = look
        self.color = QColor(255, 255, 255)
        self.setFixedSize(44, 22)
        self.setCursor(Qt.CursorShape.PointingHandCursor)

    def set_color(self, c: QColor) -> None:
        self.color = c
        self.update()

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(self.look.control)
        p.drawRoundedRect(QRectF(self.rect()), 6, 6)
        p.setBrush(self.color)
        p.setPen(QPen(QColor(0, 0, 0, 40), 0.5))
        p.drawRoundedRect(QRectF(self.rect()).adjusted(3, 3, -3, -3), 4, 4)
        p.end()


class Spinner(QWidget):
    """ProgressView(): a small indeterminate spinner."""

    def __init__(self, look: Look, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.look = look
        self.setFixedSize(18, 18)
        self._angle = 0
        self._timer = QTimer(self)
        self._timer.timeout.connect(self._tick)
        self._timer.start(80)

    def _tick(self) -> None:
        self._angle = (self._angle + 1) % 8
        self.update()

    def paintEvent(self, event) -> None:  # noqa: N802
        import math
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        c = QPointF(9, 9)
        for i in range(8):
            col = QColor(self.look.secondary)
            col.setAlphaF(0.15 + 0.85 * (((i - self._angle) % 8) / 7.0))
            pen = QPen(col, 1.8)
            pen.setCapStyle(Qt.PenCapStyle.RoundCap)
            p.setPen(pen)
            a = i * math.pi / 4
            p.drawLine(QPointF(c.x() + 4 * math.cos(a), c.y() + 4 * math.sin(a)),
                       QPointF(c.x() + 7.5 * math.cos(a), c.y() + 7.5 * math.sin(a)))
        p.end()


# ---------------------------------------------------------------------------
# The grouped form (Form { Section { … } }.formStyle(.grouped))
# ---------------------------------------------------------------------------


class Card(QFrame):
    """A section's rounded card. Rows are separated by hairlines, inset like the Mac's."""

    def __init__(self, look: Look) -> None:
        super().__init__()
        self.look = look
        self.rows: List[QWidget] = []
        self.lay = QVBoxLayout(self)
        self.lay.setContentsMargins(0, 0, 0, 0)
        self.lay.setSpacing(0)

    def add(self, row: QWidget) -> QWidget:
        self.rows.append(row)
        self.lay.addWidget(row)
        return row

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(self.look.card)
        p.drawRoundedRect(QRectF(self.rect()), 10, 10)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, False)
        p.setPen(QPen(self.look.separator, 1))
        first = True
        for row in self.rows:
            if not row.isVisibleTo(self):
                continue
            if not first:
                y = row.geometry().top()
                p.drawLine(10, y, self.width() - 11, y)
            first = False
        p.end()


class Row(QWidget):
    """One form row: a label on the left and an optional control on the right."""

    def __init__(self, look: Look, title: str = "", control: Optional[QWidget] = None,
                 min_height: int = 38) -> None:
        super().__init__()
        self.look = look
        self.lay = QHBoxLayout(self)
        self.lay.setContentsMargins(10, 0, 10, 0)
        self.lay.setSpacing(8)
        self.setMinimumHeight(min_height)
        self.label = QLabel(title)
        self.label.setFont(_font(13))
        self.label.setStyleSheet("color: %s;" % _css(look.text))
        if title:
            self.lay.addWidget(self.label)
        self.lay.addStretch(1)
        if control is not None:
            self.lay.addWidget(control, 0, Qt.AlignmentFlag.AlignVCenter)
        self.control = control

    def changeEvent(self, event) -> None:  # noqa: N802
        if event.type() == QEvent.Type.EnabledChange:
            self.label.setStyleSheet("color: %s;" % _css(self.look.text if self.isEnabled() else self.look.tertiary))
        super().changeEvent(event)


class CaptionRow(QWidget):
    """Text(...).font(.caption).foregroundStyle(.secondary) as its own row."""

    def __init__(self, look: Look, text: str = "", px: int = 10, color: Optional[QColor] = None) -> None:
        super().__init__()
        lay = QVBoxLayout(self)
        lay.setContentsMargins(10, 11, 10, 11)
        self.label = QLabel(text)
        self.label.setWordWrap(True)
        self.label.setFont(_font(px))
        self.label.setStyleSheet("color: %s;" % _css(color or look.secondary))
        lay.addWidget(self.label)

    def set_text(self, text: str) -> None:
        if self.label.text() != text:
            self.label.setText(text)


class SliderRow(QWidget):
    """LabeledSlider: title, slider, and a 64-point monospaced value on the right."""

    def __init__(self, look: Look, title: str, minimum: float, maximum: float,
                 fmt: Callable[[float], str], on_change: Callable[[float], None]) -> None:
        super().__init__()
        self.fmt = fmt
        self.on_change = on_change
        lay = QHBoxLayout(self)
        lay.setContentsMargins(10, 0, 10, 0)
        lay.setSpacing(8)
        self.setMinimumHeight(38)
        self.label = QLabel(title)
        self.label.setFont(_font(13))
        self.label.setStyleSheet("color: %s;" % _css(look.text))
        self.slider = _slider(look, minimum, maximum)
        self.slider.setFixedWidth(160)
        self.slider.setAccessibleName(title)
        self.value_label = QLabel("")
        self.value_label.setFont(_font(13, mono_digits=True))
        self.value_label.setStyleSheet("color: %s;" % _css(look.secondary))
        self.value_label.setMinimumWidth(64)
        self.value_label.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        lay.addWidget(self.label)
        lay.addStretch(1)
        lay.addWidget(self.slider)
        lay.addWidget(self.value_label)
        self.slider.valueChanged.connect(self._changed)

    def _changed(self, _raw: int) -> None:
        v = _slider_value(self.slider)
        self.value_label.setText(self.fmt(v))
        self.on_change(v)

    def set_value(self, v: float) -> None:
        _slider_set(self.slider, v)
        self.value_label.setText(self.fmt(v))


def _section(look: Look, title: Optional[str]) -> (QWidget, Card):
    box = QWidget()
    lay = QVBoxLayout(box)
    lay.setContentsMargins(0, 0, 0, 0)
    lay.setSpacing(11)
    if title:
        header = QLabel(title)
        header.setFont(_font(13, QFont.Weight.Bold))
        header.setStyleSheet("color: %s; padding-left: 8px;" % _css(look.text))
        lay.addWidget(header)
    card = Card(look)
    lay.addWidget(card)
    return box, card


# ---------------------------------------------------------------------------
# Settings window
# ---------------------------------------------------------------------------


class SettingsWindow(QWidget):
    def __init__(self, controller, bridge: QtBridge) -> None:
        super().__init__()
        self.controller = controller
        self.store = controller.store
        self.bridge = bridge
        self.look = look = current_look()
        self._updating = False
        self._color_dialog: Optional[QColorDialog] = None
        self.setWindowTitle(ui_text.SETTINGS_TITLE)
        self.setWindowIcon(QIcon(_app_icon_pixmap(64)))
        self.setFixedWidth(ui_text.SETTINGS_SIZE[0])
        self.setMinimumHeight(ui_text.SETTINGS_MIN_HEIGHT)
        self.setMaximumHeight(16777215)
        self.resize(*ui_text.SETTINGS_SIZE)
        self.setAutoFillBackground(True)
        pal = self.palette()
        pal.setColor(QPalette.ColorRole.Window, look.window)
        self.setPalette(pal)

        outer = QVBoxLayout(self)
        outer.setContentsMargins(0, 0, 0, 0)
        self.scroll = QScrollArea()
        self.scroll.setWidgetResizable(True)
        self.scroll.setFrameShape(QFrame.Shape.NoFrame)
        self.scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        # A slim scroller in the right margin, like macOS's overlay scroll bars: the cards keep
        # their 20-point margins.
        handle = QColor(look.text)
        handle.setAlphaF(0.3)
        self.scroll.setStyleSheet(
            "QScrollArea { background: %s; border: none; }"
            "QScrollBar:vertical { background: transparent; width: 8px; margin: 2px 1px 2px 0; }"
            "QScrollBar::handle:vertical { background: %s; border-radius: 3px; min-height: 30px; }"
            "QScrollBar::add-line:vertical, QScrollBar::sub-line:vertical { height: 0; }"
            "QScrollBar::add-page:vertical, QScrollBar::sub-page:vertical { background: transparent; }"
            % (_css(look.window), _css(handle)))
        outer.addWidget(self.scroll)
        content = QWidget()
        content.setAutoFillBackground(True)
        content.setPalette(pal)
        self.scroll.setWidget(content)
        form = QVBoxLayout(content)
        form.setContentsMargins(20, 20, 12, 28)
        form.setSpacing(30)
        self.form = form

        self._build_general(form)
        self._build_light(form)
        self._build_performance(form)
        self._build_theme(form)
        self._build_beat(form)
        self._build_displays(form)
        self._build_updates(form)
        self._build_accessibility(form)
        self._build_star(form)
        form.addStretch(1)

        self._status_timer = QTimer(self)
        self._status_timer.timeout.connect(self._refresh_status)
        bridge.changed.connect(self._on_changed)
        for key, fn in (("Ctrl+W", self.close), ("Ctrl+Q", QApplication.instance().quit),
                        ("Ctrl+L", self.controller.toggle_enabled)):
            QShortcut(QKeySequence(key), self, activated=fn)
        self.refresh()

    # ----------------------------------------------------------------- sections

    def _switch(self, key: Optional[str]) -> Switch:
        sw = Switch(self.look)
        if key:
            sw.setAccessibleName(key)
            sw.toggled.connect(lambda on, k=key: self._set(k, bool(on)))
        return sw

    def _popup(self, key: str, items: Sequence) -> PopupButton:
        combo = PopupButton(self.look)
        for item in items:
            if len(item) == 3:
                combo.addItem(item[2], item[0], item[1])
            else:
                combo.addItem(item[0], item[1])
        combo.currentIndexChanged.connect(lambda _i, k=key, c=combo: self._set(k, c.currentData()))
        return combo

    def _build_general(self, form) -> None:
        box, card = _section(self.look, "General")
        self.enabled = self._switch("enabled")
        card.add(Row(self.look, "Light on", self.enabled))
        self.music_source = self._popup("musicSource", [(MusicSource.title(m), m) for m in MusicSource.ALL])
        card.add(Row(self.look, "Music from", self.music_source))
        self.launch = Switch(self.look)
        self.launch.toggled.connect(self._toggle_launch)
        card.add(Row(self.look, "Launch at login", self.launch))
        self.dock = self._switch(None)
        self.dock.setEnabled(False)
        self.dock_row = card.add(Row(self.look, "Show in Dock", self.dock))
        self.dock_row.setToolTip(ui_text.SHOW_IN_DOCK_HELP)
        self.dock_row.setEnabled(False)
        self.mini = self._switch("miniPlayer")
        card.add(Row(self.look, "Mini player", self.mini))
        form.addWidget(box)

    def _build_light(self, form) -> None:
        look = self.look
        box, card = _section(look, "Light")
        anim = QWidget()
        alay = QVBoxLayout(anim)
        alay.setContentsMargins(10, 9, 10, 10)
        alay.setSpacing(9)
        title = QLabel("Animation")
        title.setFont(_font(13))
        title.setStyleSheet("color: %s;" % _css(look.text))
        alay.addWidget(title)
        self.mode_group = QButtonGroup(self)
        self.mode_buttons = {}
        radio_css = (
            "QRadioButton { color: %s; spacing: 7px; }"
            "QRadioButton::indicator { width: 14px; height: 14px; border-radius: 7px; background: %s;"
            " border: 1px solid %s; }"
            "QRadioButton::indicator:checked { background: qradialgradient(cx:0.5, cy:0.5, radius:0.5,"
            " fx:0.5, fy:0.5, stop:0 white, stop:0.34 white, stop:0.4 %s, stop:1 %s); border: 1px solid %s; }"
            % (_css(look.text), _css(look.control), _css(look.tertiary), _css(look.accent),
               _css(look.accent), _css(look.accent)))
        for m in AnimationMode.ALL:
            item = QWidget()
            il = QVBoxLayout(item)
            il.setContentsMargins(0, 0, 0, 0)
            il.setSpacing(0)
            rb = QRadioButton(AnimationMode.title(m))
            rb.setFont(_font(13))
            rb.setStyleSheet(radio_css)
            sub = QLabel(AnimationMode.subtitle(m))
            sub.setFont(_font(10))
            sub.setStyleSheet("color: %s; padding-left: 21px;" % _css(look.secondary))
            il.addWidget(rb)
            il.addWidget(sub)
            alay.addWidget(item)
            self.mode_group.addButton(rb)
            self.mode_buttons[m] = rb
            rb.toggled.connect(lambda on, mode=m: on and self._set("mode", mode))
        card.add(anim)
        self.mode = _ModeProxy(self)

        self.color_source = self._popup("colorSource", [
            (ColorSource.title(c), c, QIcon(_swatch_pixmap(self._swatch_colors(c))))
            for c in ColorSource.ALL])
        card.add(Row(look, "Colors", self.color_source))

        match = QWidget()
        ml = QVBoxLayout(match)
        ml.setContentsMargins(10, 9, 10, 9)
        ml.setSpacing(8)
        ml_title = QLabel("Color match")
        ml_title.setFont(_font(13))
        ml_title.setStyleSheet("color: %s;" % _css(look.text))
        self.color_style = Segmented(look, [(ColorStyle.title(c), c) for c in ColorStyle.ALL])
        self.color_style.changed.connect(lambda v: self._set("colorStyle", v))
        ml.addWidget(ml_title)
        ml.addWidget(self.color_style)
        card.add(match)
        self.style_caption = card.add(CaptionRow(look))

        self.white_accents = self._switch("whiteCoverAccents")
        self.white_row = card.add(Row(look, "Use accent colors on white covers", self.white_accents))
        self.white_row.setToolTip(ui_text.WHITE_COVER_HELP)

        self.custom_a = ColorWell(look)
        self.custom_a.clicked.connect(lambda: self._pick_color(0))
        self.custom_b = ColorWell(look)
        self.custom_b.clicked.connect(lambda: self._pick_color(1))
        self.custom_row = card.add(Row(look, "Gradient start", self.custom_a))
        self.custom_row_b = card.add(Row(look, "Gradient end", self.custom_b))

        self.glow_row = card.add(SliderRow(look, "Glow", 0.2, 1.5, glow_label,
                                           lambda v: self._set("intensity", v)))
        self.width_row = card.add(SliderRow(look, "Width", 20.0, 500.0, width_label,
                                            lambda v: self._set("thickness", v)))
        self.moving = self._switch("movingLights")
        self.moving_row = card.add(Row(look, "Moving lights", self.moving))
        self.eq = self._switch("equalizer")
        self.eq_row = card.add(Row(look, "Equalizer edges", self.eq))
        form.addWidget(box)

    def _build_performance(self, form) -> None:
        look = self.look
        box, card = _section(look, "Performance")
        self.quality = self._popup("quality", [(Quality.title(q), q) for q in Quality.ALL])
        card.add(Row(look, "Quality", self.quality))
        self.quality_note = card.add(CaptionRow(look))
        self.fps = self._popup("frameRateLimit", [(FrameRateLimit.title(f), f) for f in FrameRateLimit.ALL])
        card.add(Row(look, "Frame rate", self.fps))
        self.fps_note = card.add(CaptionRow(look))
        self.resolution = self._popup("resolution", [(RenderResolution.title(r), r) for r in RenderResolution.ALL])
        card.add(Row(look, "Resolution", self.resolution))
        self.resolution_note = card.add(CaptionRow(look))
        form.addWidget(box)

    def _build_theme(self, form) -> None:
        look = self.look
        box, card = _section(look, "Theme")
        card.add(CaptionRow(look, ui_text.THEME_CAPTION))
        buttons = QWidget()
        bl = QHBoxLayout(buttons)
        bl.setContentsMargins(10, 10, 10, 10)
        bl.setSpacing(8)
        self.export_theme_btn = MacButton("Export Theme\u2026", look)
        self.export_theme_btn.clicked.connect(self.bridge.exportThemeRequested.emit)
        self.import_theme_btn = MacButton("Import Theme\u2026", look)
        self.import_theme_btn.clicked.connect(self.bridge.importThemeRequested.emit)
        bl.addWidget(self.export_theme_btn)
        bl.addWidget(self.import_theme_btn)
        bl.addStretch(1)
        card.add(buttons)
        form.addWidget(box)

    def _build_beat(self, form) -> None:
        look = self.look
        box, card = _section(look, "Beat")
        self.punch_row = card.add(SliderRow(look, "Beat punch", 0.0, 1.0, punch_label,
                                            lambda v: self._set("sensitivity", v)))
        self.timing_row = card.add(SliderRow(look, "Beat timing", -100.0, 300.0, timing_label,
                                             lambda v: self._set("syncOffset", v)))
        buttons = QWidget()
        bl = QHBoxLayout(buttons)
        bl.setContentsMargins(10, 10, 10, 10)
        bl.setSpacing(8)
        self.earlier_btn = MacButton("5 ms Earlier", look)
        self.earlier_btn.clicked.connect(lambda: self._nudge(-5))
        self.later_btn = MacButton("5 ms Later", look)
        self.later_btn.clicked.connect(lambda: self._nudge(5))
        self.reset_btn = MacButton("Reset", look)
        self.reset_btn.clicked.connect(lambda: self._set("syncOffset", 0.0))
        for b in (self.earlier_btn, self.later_btn, self.reset_btn):
            bl.addWidget(b)
        bl.addStretch(1)
        card.add(buttons)
        self.latency_note = card.add(CaptionRow(look))
        self.beat_status = card.add(CaptionRow(look, px=13))
        form.addWidget(box)

    def _build_displays(self, form) -> None:
        look = self.look
        box, card = _section(look, "Displays")
        self.displays = self._popup("displays", [(DisplayScope.title(d), d) for d in DisplayScope.ALL])
        card.add(Row(look, "Show on", self.displays))
        self.hdr = self._switch("hdr")
        self.hdr_row = card.add(Row(look, "HDR glow", self.hdr))
        self.hdr_row.setEnabled(False)
        self.hdr_row.setToolTip(ui_text.HDR_HELP)
        self.capture = self._switch("hideFromCapture")
        self.capture_row = card.add(Row(look, "Hide glow in screen recordings", self.capture))
        self.capture_row.setEnabled(False)
        self.capture_row.setToolTip(ui_text.HIDE_CAPTURE_HELP)
        self.capture_note = card.add(CaptionRow(look, ui_text.HIDE_CAPTURE_NOTE))
        form.addWidget(box)

    def _build_updates(self, form) -> None:
        look = self.look
        box, card = _section(look, "Updates")
        self.auto_update = self._switch("autoCheckUpdates")
        card.add(Row(look, "Check for updates automatically", self.auto_update))
        row = QWidget()
        rl = QHBoxLayout(row)
        rl.setContentsMargins(10, 8, 10, 8)
        rl.setSpacing(12)
        cap = QLabel(ui_text.UPDATES_CAPTION)
        cap.setWordWrap(True)
        cap.setFont(_font(10))
        cap.setStyleSheet("color: %s;" % _css(look.secondary))
        self.check_updates_btn = MacButton("Check for Updates\u2026", look)
        self.check_updates_btn.clicked.connect(self.bridge.checkUpdatesRequested.emit)
        rl.addWidget(cap, 1)
        rl.addWidget(self.check_updates_btn, 0, Qt.AlignmentFlag.AlignVCenter)
        card.add(row)
        form.addWidget(box)

    def _build_accessibility(self, form) -> None:
        look = self.look
        box, card = _section(look, "Accessibility")
        self.reduce = self._switch("reduceFlashing")
        card.add(Row(look, "Reduce flashing", self.reduce))
        footer = QLabel(ui_text.REDUCE_FLASHING_FOOTER)
        footer.setWordWrap(True)
        footer.setFont(_font(10))
        footer.setStyleSheet("color: %s; padding: 0 10px;" % _css(look.secondary))
        box.layout().addWidget(footer)
        form.addWidget(box)

    def _build_star(self, form) -> None:
        look = self.look
        box, card = _section(look, None)
        row = QWidget()
        rl = QHBoxLayout(row)
        rl.setContentsMargins(10, 9, 10, 9)
        rl.setSpacing(8)
        star = QLabel()
        star.setPixmap(_glyph("star", 10, look.secondary))
        self.star_link = LinkButton(ui_text.STAR_LINK, look)
        self.star_link.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(ui_text.STAR_URL)))
        self.star_dismiss = LinkButton("Dismiss", look)
        self.star_dismiss.clicked.connect(lambda: self._set("hideStarPrompt", True))
        rl.addWidget(star)
        rl.addWidget(self.star_link)
        rl.addStretch(1)
        rl.addWidget(self.star_dismiss)
        card.add(row)
        self.star_box = box
        form.addWidget(box)

    # ------------------------------------------------------------------ helpers

    def _swatch_colors(self, c: str):
        if c == ColorSource.ALBUM:
            pal = self.controller.display_palette()
            return pal if pal else self.controller.engine.FALLBACK_PALETTE
        if c == ColorSource.CUSTOM:
            return [self.store.custom_a_color(), self.store.custom_b_color()]
        return ColorSource.preset(c) or []

    def _set(self, key: str, value) -> None:
        if self._updating:
            return
        if getattr(self.store.current, key) != value:
            self.controller.set_value(key, value)

    def _nudge(self, delta: int) -> None:
        self.controller.nudge_sync(float(delta))

    def _toggle_launch(self, on: bool) -> None:
        if self._updating:
            return
        ok, message = desktop.set_launch_at_login(bool(on))
        if not ok:
            box = QMessageBox(self)
            box.setIcon(QMessageBox.Icon.Warning)
            box.setWindowTitle(APP_NAME)
            box.setText("BeatBorder couldn't be added to your login items" if on
                        else "BeatBorder couldn't be removed from your login items")
            box.setInformativeText(message)
            box.exec()
        self.refresh()

    def _pick_color(self, slot: int) -> None:
        """ColorPicker: a live colour panel; the colour source stays as it is."""
        cur = self.store.custom_a_color() if slot == 0 else self.store.custom_b_color()
        r, g, b = rgb_bytes(cur)
        dlg = QColorDialog(QColor(r, g, b), self)
        dlg.setWindowTitle("Gradient start" if slot == 0 else "Gradient end")
        dlg.currentColorChanged.connect(
            lambda c, s=slot: self.controller.set_custom_color(s, (c.redF(), c.greenF(), c.blueF())))
        dlg.colorSelected.connect(
            lambda c, s=slot: self.controller.set_custom_color(s, (c.redF(), c.greenF(), c.blueF())))
        self._color_dialog = dlg
        dlg.open()

    @staticmethod
    def _set_combo(combo: QComboBox, value) -> None:
        idx = combo.findData(value)
        if idx >= 0 and combo.currentIndex() != idx:
            combo.blockSignals(True)
            combo.setCurrentIndex(idx)
            combo.blockSignals(False)
            combo.update()

    @staticmethod
    def _set_checked(button: QAbstractButton, on: bool) -> None:
        if button.isChecked() != on:
            button.blockSignals(True)
            button.setChecked(on)
            button.blockSignals(False)
            button.update()

    # ------------------------------------------------------------------ refresh

    def refresh(self) -> None:
        s = self.store.current
        self._updating = True
        try:
            self._set_checked(self.enabled, s.enabled)
            self._set_combo(self.music_source, s.musicSource)
            self._set_checked(self.launch, desktop.launch_at_login_enabled())
            self._set_checked(self.dock, s.showInDock)
            self._set_checked(self.mini, s.miniPlayer)
            rb = self.mode_buttons.get(s.mode)
            if rb is not None and not rb.isChecked():
                self.mode_group.blockSignals(True)
                rb.blockSignals(True)
                rb.setChecked(True)
                rb.blockSignals(False)
                self.mode_group.blockSignals(False)
            for i, c in enumerate(ColorSource.ALL):
                self.color_source.setItemIcon(i, QIcon(_swatch_pixmap(self._swatch_colors(c))))
            self._set_combo(self.color_source, s.colorSource)
            self.color_style.set_value(s.colorStyle)
            self.style_caption.set_text(ColorStyle.subtitle(s.colorStyle))
            self.white_row.setVisible(s.colorSource == ColorSource.ALBUM and s.colorStyle == ColorStyle.TRUE_MATCH)
            self._set_checked(self.white_accents, s.whiteCoverAccents)
            custom = s.colorSource == ColorSource.CUSTOM
            self.custom_row.setVisible(custom)
            self.custom_row_b.setVisible(custom)
            self.custom_a.set_color(QColor(*rgb_bytes(self.store.custom_a_color())))
            self.custom_b.set_color(QColor(*rgb_bytes(self.store.custom_b_color())))
            self.glow_row.set_value(s.intensity)
            self.width_row.label.setText(ui_text.width_title(s.mode))
            self.width_row.set_value(s.thickness)
            self._set_checked(self.moving, s.movingLights)
            self.moving_row.setEnabled(s.mode != AnimationMode.LUMN)
            self.moving.setEnabled(s.mode != AnimationMode.LUMN)
            self.moving_row.setToolTip(ui_text.moving_lights_help(s.mode))
            self._set_checked(self.eq, s.equalizer)
            neon = s.mode not in (AnimationMode.LUMN, AnimationMode.CONSTELLATION)
            self.eq_row.setEnabled(neon)
            self.eq.setEnabled(neon)
            self.eq_row.setToolTip(ui_text.equalizer_help(s.mode))
            self._set_combo(self.quality, s.quality)
            self.quality_note.set_text(ui_text.quality_note(s.quality))
            self._set_combo(self.fps, s.frameRateLimit)
            self.fps_note.set_text(ui_text.frame_rate_note(s.frameRateLimit))
            self._set_combo(self.resolution, s.resolution)
            self.resolution_note.set_text(ui_text.resolution_note(s.resolution))
            self.punch_row.set_value(s.sensitivity)
            self.timing_row.set_value(s.syncOffset)
            self.earlier_btn.setEnabled(s.syncOffset > -100)
            self.later_btn.setEnabled(s.syncOffset < 300)
            self.reset_btn.setEnabled(s.syncOffset != 0)
            self._set_combo(self.displays, s.displays)
            self._set_checked(self.hdr, s.hdr)
            self._set_checked(self.capture, s.hideFromCapture)
            self._set_checked(self.auto_update, s.autoCheckUpdates)
            self._set_checked(self.reduce, s.reduceFlashing)
            self.star_box.setVisible(not s.hideStarPrompt)
            self._refresh_status()
        finally:
            self._updating = False
        for card in self.findChildren(Card):
            card.update()

    def _on_changed(self) -> None:
        if self.isVisible():
            self.refresh()

    def _refresh_status(self) -> None:
        self.latency_note.set_text(self.controller.latency_note())
        self.beat_status.set_text(self.controller.settings_status_text())

    def showEvent(self, event) -> None:  # noqa: N802
        self.refresh()
        self._status_timer.start(1000)      # status lines refresh while the window is open
        super().showEvent(event)

    def hideEvent(self, event) -> None:  # noqa: N802
        self._status_timer.stop()
        super().hideEvent(event)

    def closeEvent(self, event) -> None:  # noqa: N802
        _save_state(self.store, "settingsGeometry", bytes(self.saveGeometry().toBase64()).decode("ascii"))
        super().closeEvent(event)

    def present(self) -> None:
        if not self.isVisible():
            geo = _load_state(self.store).get("settingsGeometry")
            if not (isinstance(geo, str) and self.restoreGeometry(QByteArray.fromBase64(geo.encode("ascii")))):
                screen = QApplication.primaryScreen()
                if screen is not None:
                    area = screen.availableGeometry()
                    self.move(area.center().x() - self.width() // 2, area.center().y() - self.height() // 2)
        self.show()
        self.raise_()
        self.activateWindow()


class _ModeProxy:
    """Lets tests (and the old API) read and set the animation radio group like a combo box."""

    def __init__(self, win: SettingsWindow) -> None:
        self.win = win

    def currentData(self):  # noqa: N802
        for m, rb in self.win.mode_buttons.items():
            if rb.isChecked():
                return m
        return None

    def findData(self, value):  # noqa: N802
        return list(AnimationMode.ALL).index(value) if value in AnimationMode.ALL else -1

    def setCurrentIndex(self, index: int) -> None:  # noqa: N802
        self.win.mode_buttons[AnimationMode.ALL[index]].setChecked(True)


# ---------------------------------------------------------------------------
# Welcome window
# ---------------------------------------------------------------------------


class StepRow(QWidget):
    IDLE, WORKING, DONE, PROBLEM = "idle", "working", "done", "problem"

    def __init__(self, look: Look, number: int, title: str, detail: str, action: Callable[[], None]) -> None:
        super().__init__()
        self.look = look
        self.number = number
        self.step = self.IDLE
        lay = QHBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(14)
        self.badge = QLabel()
        self.badge.setFixedSize(28, 28)
        lay.addWidget(self.badge, 0, Qt.AlignmentFlag.AlignTop)
        col = QVBoxLayout()
        col.setSpacing(4)
        self.title = QLabel(title)
        self.title.setFont(_font(13, QFont.Weight.Bold))
        self.title.setStyleSheet("color: %s;" % _css(look.text))
        self.detail = QLabel(detail)
        self.detail.setWordWrap(True)
        self.detail.setFont(_font(13))
        self.detail.setStyleSheet("color: %s;" % _css(look.secondary))
        self.problem = QLabel("")
        self.problem.setWordWrap(True)
        self.problem.setFont(_font(12))
        self.problem.setStyleSheet("color: %s;" % _css(look.orange))
        self.problem.hide()
        col.addWidget(self.title)
        col.addWidget(self.detail)
        col.addWidget(self.problem)
        lay.addLayout(col, 1)
        lay.addSpacing(12)
        self.button = MacButton("Allow", look)
        self.button.clicked.connect(action)
        self.allowed = QLabel("Allowed")
        self.allowed.setFont(_font(13))
        self.allowed.setStyleSheet("color: %s;" % _css(look.secondary))
        self.spinner = Spinner(look)
        for w in (self.button, self.allowed, self.spinner):
            lay.addWidget(w, 0, Qt.AlignmentFlag.AlignTop)
        self.set_step(self.IDLE)

    def set_step(self, step: str, message: str = "") -> None:
        self.step = step
        self.button.setVisible(step in (self.IDLE, self.PROBLEM))
        self.allowed.setVisible(step == self.DONE)
        self.spinner.setVisible(step == self.WORKING)
        self.problem.setVisible(step == self.PROBLEM)
        self.problem.setText(message)
        self._paint_badge()

    def _paint_badge(self) -> None:
        pm = QPixmap(56, 56)
        pm.setDevicePixelRatio(2)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        done = self.step == self.DONE
        fill = QColor(self.look.green) if done else QColor(128, 128, 128)
        fill.setAlphaF(0.2 if done else 0.15)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(fill)
        p.drawEllipse(QRectF(0, 0, 28, 28))
        if done:
            g = _glyph("checkmark", 13, self.look.green)
            gw = g.width() / g.devicePixelRatio()
            p.drawPixmap(QPointF((28 - gw) / 2, (28 - gw) / 2), g)
        else:
            p.setPen(self.look.text)
            p.setFont(_font(13, QFont.Weight.DemiBold))
            p.drawText(QRectF(0, 0, 28, 28), Qt.AlignmentFlag.AlignCenter, str(self.number))
        p.end()
        self.badge.setPixmap(pm)


class WelcomeWindow(QWidget):
    def __init__(self, controller, done: Callable[[], None]) -> None:
        super().__init__()
        self.controller = controller
        self.store = controller.store
        self._done = done
        self._finished = False
        self.audio_requested = False
        self.look = look = current_look()
        self.setWindowTitle("Welcome to BeatBorder")
        self.setWindowIcon(QIcon(_app_icon_pixmap(64)))
        self.setFixedSize(*ui_text.WELCOME_SIZE)
        self.setAutoFillBackground(True)
        pal = self.palette()
        pal.setColor(QPalette.ColorRole.Window, look.window)
        self.setPalette(pal)

        lay = QVBoxLayout(self)
        lay.setContentsMargins(32, 32, 32, 32)
        lay.setSpacing(22)
        header = QVBoxLayout()
        header.setSpacing(6)
        icon = QLabel()
        icon.setPixmap(_app_icon_pixmap(56))
        icon.setFixedSize(56, 56)
        title = QLabel(ui_text.WELCOME_TITLE)
        title.setFont(_font(26, QFont.Weight.Bold))
        title.setStyleSheet("color: %s;" % _css(look.text))
        subtitle = QLabel(ui_text.WELCOME_SUBTITLE)
        subtitle.setWordWrap(True)
        subtitle.setFont(_font(13))
        subtitle.setStyleSheet("color: %s;" % _css(look.secondary))
        header.addWidget(icon)
        header.addWidget(title)
        header.addWidget(subtitle)
        lay.addLayout(header)

        apps = ui_text.app_list(self.installed_players())
        self.step1 = StepRow(look, 1, ui_text.WELCOME_STEP1, ui_text.welcome_step1_detail(apps), self.allow_player)
        self.step2 = StepRow(look, 2, ui_text.WELCOME_STEP2, ui_text.welcome_step2_detail(apps), self.allow_audio)
        lay.addWidget(self.step1)
        lay.addWidget(self.step2)

        login = QHBoxLayout()
        login.setSpacing(14)
        power = QLabel()
        pm = QPixmap(56, 56)
        pm.setDevicePixelRatio(2)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setPen(Qt.PenStyle.NoPen)
        quaternary = QColor(look.text)
        quaternary.setAlphaF(0.1)
        p.setBrush(quaternary)
        p.drawEllipse(QRectF(0, 0, 28, 28))
        g = _glyph("power", 13, look.text)
        gw = g.width() / g.devicePixelRatio()
        p.drawPixmap(QPointF((28 - gw) / 2, (28 - gw) / 2), g)
        p.end()
        power.setPixmap(pm)
        power.setFixedSize(28, 28)
        login_label = QLabel(ui_text.WELCOME_LOGIN)
        login_label.setFont(_font(13))
        login_label.setStyleSheet("color: %s;" % _css(look.text))
        self.launch = Switch(look)
        self.launch.setChecked(desktop.launch_at_login_enabled())
        self.launch.toggled.connect(self._set_launch)
        login.addWidget(power, 0, Qt.AlignmentFlag.AlignVCenter)
        login.addWidget(login_label, 0, Qt.AlignmentFlag.AlignVCenter)
        login.addWidget(self.launch, 0, Qt.AlignmentFlag.AlignVCenter)
        login.addStretch(1)
        lay.addLayout(login)
        lay.addStretch(1)

        footer = QHBoxLayout()
        note = QLabel(ui_text.WELCOME_FOOTER)
        note.setFont(_font(10))
        note.setStyleSheet("color: %s;" % _css(look.secondary))
        self.done_button = MacButton("Done", look, large=True)
        self.done_button.setDefault(True)
        self.done_button.clicked.connect(self.finish)
        footer.addWidget(note, 1)
        footer.addWidget(self.done_button)
        lay.addLayout(footer)
        QShortcut(QKeySequence(Qt.Key.Key_Return), self, activated=self.finish)

        self._timer = QTimer(self)
        self._timer.timeout.connect(self.poll)

    def installed_players(self) -> List[str]:
        from .mpris import APPLE_MUSIC, PLAYER_NAMES, SPOTIFY
        return [PLAYER_NAMES[k] for k in (SPOTIFY, APPLE_MUSIC) if self.controller.player.is_installed(k)]

    def showEvent(self, event) -> None:  # noqa: N802
        self._timer.start(500)
        super().showEvent(event)

    def present(self) -> None:
        screen = QApplication.primaryScreen()
        if screen is not None and not self.isVisible():
            area = screen.availableGeometry()
            self.move(area.center().x() - self.width() // 2, area.center().y() - self.height() // 2)
        self.show()
        self.raise_()
        self.activateWindow()

    def poll(self) -> None:
        """Every 0.5 s while the audio step is in progress, like WelcomeModel.poll."""
        if not self.audio_requested:
            return
        audio = self.controller.audio
        state = audio.status
        if state == "listening":
            self.step2.set_step(StepRow.DONE)
        elif state == "failed":
            self.step2.set_step(StepRow.PROBLEM, audio.message)
        elif state in ("waiting", "silent"):
            if self.step2.step == StepRow.WORKING:
                self.step2.set_step(StepRow.PROBLEM,
                                    ui_text.welcome_press_play(self.controller.player.active_player_name))

    def _check_audio(self, _label=None) -> None:
        self.poll()

    def allow_player(self) -> None:
        """Step 1: start reading the players; open one if none is running."""
        player = self.controller.player
        player.begin_querying()
        if player.available:
            player.refresh()
        if player.is_running:
            self.step1.set_step(StepRow.DONE)
            return
        if not self.installed_players():
            self.step1.set_step(StepRow.PROBLEM, ui_text.welcome_no_player())
            return
        name = player.preferred_player_name() or "your music app"
        player.open_player()
        self.step1.set_step(StepRow.PROBLEM, ui_text.welcome_opening(name))

    def allow_audio(self) -> None:
        """Step 2: start listening."""
        self.audio_requested = True
        self.step2.set_step(StepRow.WORKING)
        self.controller.allow_audio()

    def _set_launch(self, on: bool) -> None:
        desktop.set_launch_at_login(bool(on))
        self.launch.blockSignals(True)
        self.launch.setChecked(desktop.launch_at_login_enabled())
        self.launch.blockSignals(False)

    def finish(self) -> None:
        if self._finished:
            return
        self._finished = True
        self._timer.stop()
        self.store.update(onboardingDone=True)
        self.hide()
        self._done()

    def closeEvent(self, event) -> None:  # noqa: N802
        # Closing the window counts as done, like on the Mac.
        self.finish()
        super().closeEvent(event)


# ---------------------------------------------------------------------------
# Mini player
# ---------------------------------------------------------------------------


class _Progress(QWidget):
    def __init__(self, look: Look) -> None:
        super().__init__()
        self.look = look
        self.fraction = 0.0
        self.accent = QColor(255, 255, 255)
        self.setFixedHeight(4)

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setPen(Qt.PenStyle.NoPen)
        track = QColor(self.look.text)
        track.setAlphaF(0.15)
        p.setBrush(track)
        p.drawRoundedRect(QRectF(self.rect()), 2, 2)
        w = self.width() * min(max(self.fraction, 0.0), 1.0)
        if w > 0:
            p.setBrush(self.accent)
            p.drawRoundedRect(QRectF(0, 0, w, self.height()), 2, 2)
        p.end()


class MiniPlayer(QWidget):
    """The floating now-playing card (MiniPlayerView)."""

    def __init__(self, controller) -> None:
        super().__init__(None, Qt.WindowType.Tool | Qt.WindowType.FramelessWindowHint
                         | Qt.WindowType.WindowStaysOnTopHint)
        self.controller = controller
        self.look = look = current_look()
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)
        self.setWindowTitle("BeatBorder mini player")
        self.setAccessibleName("BeatBorder mini player")
        self.setFixedWidth(322)
        self._drag: Optional[QPoint] = None
        self._art_key = None
        self._hovering = False
        self.accent = QColor(255, 255, 255)

        outer = QHBoxLayout(self)
        outer.setContentsMargins(13, 13, 13, 13)
        outer.setSpacing(12)
        self.art = QLabel()
        self.art.setFixedSize(70, 70)
        outer.addWidget(self.art, 0, Qt.AlignmentFlag.AlignVCenter)
        col = QVBoxLayout()
        col.setSpacing(4)
        col.setContentsMargins(0, 0, 0, 0)
        self.title = QLabel("")
        self.title.setFont(_font(13, QFont.Weight.DemiBold))
        self.title.setStyleSheet("color: %s;" % _css(look.text))
        self.artist = QLabel("")
        self.artist.setFont(_font(11))
        self.artist.setStyleSheet("color: %s;" % _css(look.secondary))
        col.addWidget(self.title)
        col.addWidget(self.artist)

        self.progress_row = QWidget()
        pl = QHBoxLayout(self.progress_row)
        pl.setContentsMargins(0, 0, 0, 0)
        pl.setSpacing(6)
        self.elapsed = QLabel("0:00")
        self.remaining = QLabel("0:00")
        for lab in (self.elapsed, self.remaining):
            lab.setFont(_font(9, QFont.Weight.Medium, mono_digits=True))
            lab.setStyleSheet("color: %s;" % _css(look.secondary))
        self.bar = _Progress(look)
        pl.addWidget(self.elapsed)
        pl.addWidget(self.bar, 1, Qt.AlignmentFlag.AlignVCenter)
        pl.addWidget(self.remaining)
        col.addWidget(self.progress_row)

        self.controls = QWidget()
        cl = QHBoxLayout(self.controls)
        cl.setContentsMargins(0, 1, 0, 0)
        cl.setSpacing(18)
        self.prev_btn = GlyphButton("backward", 12, QSize(22, 18), look.text, "Previous Track")
        self.play_btn = GlyphButton("play", 15, QSize(22, 18), look.text, "Play")
        self.next_btn = GlyphButton("forward", 12, QSize(22, 18), look.text, "Next Track")
        self.prev_btn.clicked.connect(controller.player.previous)
        self.play_btn.clicked.connect(controller.player.play_pause)
        self.next_btn.clicked.connect(controller.player.next)
        for b in (self.prev_btn, self.play_btn, self.next_btn):
            cl.addWidget(b)
        cl.addStretch(1)
        col.addWidget(self.controls)

        self.open_btn = MacButton("Open Spotify", look)
        self.open_btn.setFont(_font(11))
        self.open_btn.clicked.connect(controller.player.open_player)
        open_wrap = QHBoxLayout()
        open_wrap.setContentsMargins(0, 2, 0, 0)
        open_wrap.addWidget(self.open_btn)
        open_wrap.addStretch(1)
        self.open_wrap = QWidget()
        self.open_wrap.setLayout(open_wrap)
        col.addWidget(self.open_wrap)
        outer.addLayout(col, 1)

        self.close_btn = GlyphButton("xmark", 14, QSize(18, 18), look.secondary, "Hide Mini Player", self)
        self.close_btn.move(6, 6)
        self.close_btn.clicked.connect(self._hide_player)
        self.close_btn.hide()

        self._tick = QTimer(self)
        self._tick.timeout.connect(self._update_progress)
        self.refresh()

    # ----------------------------------------------------------------- state

    def _hide_player(self) -> None:
        self.controller.set_value("miniPlayer", False)

    def refresh(self) -> None:
        player = self.controller.player
        t = player.track
        running = player.is_running
        from .mpris import PLAYER_NAMES
        name = (t.app_name if t is not None else None) or player.preferred_player_name() or player.active_player_name
        can_open = player.preferred_player() is not None
        pal = self.controller.display_palette()
        r, g, b = rgb_bytes(pal[0]) if pal else (255, 255, 255)
        self.accent = QColor(r, g, b)
        self.bar.accent = self.accent
        if t is not None:
            self.title.setText(t.title)
            self.artist.setText(t.artist or "BeatBorder")
        else:
            self.title.setText("Nothing playing" if running else "%s isn't open" % name)
            self.artist.setText("BeatBorder")
        self._elide(self.title)
        self._elide(self.artist)
        has_track = t is not None
        self.progress_row.setVisible(has_track)
        self.controls.setVisible(has_track)
        self.open_wrap.setVisible(not has_track and not running and can_open)
        self.open_btn.setText("Open %s" % name)
        self.player_name = name
        self.can_open = can_open
        if has_track:
            playing = t.is_playing
            self.play_btn.set_kind("pause" if playing else "play", "Pause" if playing else "Play")
            if playing and not self._tick.isActive():
                self._tick.start(1000)
            elif not playing:
                self._tick.stop()
        else:
            self._tick.stop()
        self._update_progress()
        self._update_art()
        self.adjustSize()
        self.update()

    def _elide(self, label: QLabel) -> None:
        full = label.text()
        fm = QFontMetrics(label.font())
        label.setText(fm.elidedText(full, Qt.TextElideMode.ElideRight, 196))
        label.setToolTip(full if label.text() != full else "")

    def _update_progress(self) -> None:
        t = self.controller.player.track
        if t is None:
            return
        pos = t.position_at()
        self.elapsed.setText(ui_text.time_text(pos))
        self.remaining.setText(ui_text.time_text(t.duration))
        self.bar.fraction = pos / t.duration if t.duration > 0 else 0.0
        self.bar.update()

    def _update_art(self) -> None:
        art = self.controller.player.artwork_bytes
        key = (id(art), self.accent.rgb())
        if key == self._art_key:
            return
        self._art_key = key
        size = 70
        pm = QPixmap(size * 2, size * 2)
        pm.setDevicePixelRatio(2)
        pm.fill(Qt.GlobalColor.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        path = QPainterPath()
        path.addRoundedRect(QRectF(0, 0, size, size), 12, 12)
        p.setClipPath(path)
        cover = QPixmap()
        if art and cover.loadFromData(art):
            scaled = cover.scaled(size * 2, size * 2, Qt.AspectRatioMode.KeepAspectRatioByExpanding,
                                  Qt.TransformationMode.SmoothTransformation)
            scaled.setDevicePixelRatio(2)
            sx = (scaled.width() / 2 - size) / 2
            sy = (scaled.height() / 2 - size) / 2
            p.drawPixmap(QPointF(-sx, -sy), scaled)
        else:
            quaternary = QColor(self.look.text)
            quaternary.setAlphaF(0.1)
            p.fillRect(QRectF(0, 0, size, size), quaternary)
            g = _glyph("note", 22, self.look.secondary)
            gw = g.width() / g.devicePixelRatio()
            p.drawPixmap(QPointF((size - gw) / 2, (size - gw) / 2), g)
        p.end()
        self.art.setPixmap(pm)

    # -------------------------------------------------------------- painting

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        rect = QRectF(self.rect()).adjusted(1, 1, -1, -1)
        # Glass: the window colour, translucent, tinted 18% with the album accent.
        base = QColor(40, 40, 40, 214) if self.look.dark else QColor(246, 246, 246, 214)
        tint = QColor(self.accent)
        r = base.red() + (tint.red() - base.red()) * 0.18
        g = base.green() + (tint.green() - base.green()) * 0.18
        b = base.blue() + (tint.blue() - base.blue()) * 0.18
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(int(r), int(g), int(b), base.alpha()))
        p.drawRoundedRect(rect, 22, 22)
        stroke = QColor(self.accent)
        stroke.setAlphaF(0.2)
        p.setPen(QPen(stroke, 1))
        p.setBrush(Qt.BrushStyle.NoBrush)
        p.drawRoundedRect(rect.adjusted(0.5, 0.5, -0.5, -0.5), 21.5, 21.5)
        # The artwork's accent shadow.
        glow = QColor(self.accent)
        art = QRectF(self.art.geometry())
        for i in range(10, 0, -1):
            glow.setAlphaF(0.45 * 0.12 * (1 - i / 11.0))
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(glow)
            p.drawRoundedRect(art.adjusted(-i, -i, i, i), 12 + i, 12 + i)
        p.end()

    # -------------------------------------------------------------- behaviour

    def enterEvent(self, event) -> None:  # noqa: N802
        self._hovering = True
        self.close_btn.show()
        self.close_btn.raise_()
        super().enterEvent(event)

    def leaveEvent(self, event) -> None:  # noqa: N802
        self._hovering = False
        self.close_btn.hide()
        super().leaveEvent(event)

    def contextMenuEvent(self, event) -> None:  # noqa: N802
        menu = QMenu(self)
        menu.addAction("Hide Mini Player", self._hide_player)
        if self.can_open:
            menu.addAction("Open %s" % self.player_name, self.controller.player.open_player)
        menu.exec(event.globalPos())

    def mousePressEvent(self, event) -> None:  # noqa: N802
        if event.button() == Qt.MouseButton.LeftButton:
            self._drag = event.globalPosition().toPoint() - self.frameGeometry().topLeft()
            handle = self.windowHandle()
            if handle is not None and handle.startSystemMove():
                self._drag = None
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event) -> None:  # noqa: N802
        if self._drag is not None:
            self.move(event.globalPosition().toPoint() - self._drag)
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802
        self._drag = None
        self.save_position()
        super().mouseReleaseEvent(event)

    def moveEvent(self, event) -> None:  # noqa: N802
        if self.isVisible():
            self.save_position()
        super().moveEvent(event)

    def save_position(self) -> None:
        _save_state(self.controller.store, "miniPlayerPosition", [self.pos().x(), self.pos().y()])

    def place(self) -> None:
        """Remembered position, else the top-right corner (v.maxX - 340, 24 below the top);
        brought back onto a screen that exists."""
        saved = _load_state(self.controller.store).get("miniPlayerPosition")
        screens = QApplication.screens()
        if isinstance(saved, list) and len(saved) == 2 and all(isinstance(v, int) for v in saved):
            pos = QPoint(saved[0], saved[1])
            frame = QRect(pos, self.size()).adjusted(40, 30, -40, -30)
            if any(sc.availableGeometry().intersects(frame) for sc in screens):
                self.move(pos)
                return
        screen = QApplication.primaryScreen()
        if screen is not None:
            v = screen.availableGeometry()
            self.move(v.x() + v.width() - 340, v.y() + 24)


# ---------------------------------------------------------------------------
# Tray menu rows (custom views like the Mac's NSMenuItem.view)
# ---------------------------------------------------------------------------


class _MenuRow(QWidget):
    """A menu item with a title, an optional subtitle and a check mark, highlighted on hover."""

    triggered = pyqtSignal()

    def __init__(self, look: Look, title: str, subtitle: str = "", checked: bool = False,
                 swatch: Optional[QPixmap] = None, enabled: bool = True) -> None:
        super().__init__()
        self.look = look
        self.title = title
        self.subtitle = subtitle
        self.checked = checked
        self.swatch = swatch
        self.hover = False
        self.setEnabled(enabled)
        self.setMouseTracking(True)
        self.setMinimumWidth(240)
        self.setFixedHeight(38 if subtitle else 22)
        self.setAccessibleName(title + (". " + subtitle if subtitle else ""))

    def enterEvent(self, event) -> None:  # noqa: N802
        self.hover = True
        self.update()

    def leaveEvent(self, event) -> None:  # noqa: N802
        self.hover = False
        self.update()

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802
        if self.isEnabled() and self.rect().contains(event.position().toPoint()):
            self.triggered.emit()

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        pal = QApplication.instance().palette()
        text = pal.color(QPalette.ColorRole.Text)
        if self.hover and self.isEnabled():
            p.setPen(Qt.PenStyle.NoPen)
            p.setBrush(pal.color(QPalette.ColorRole.Highlight))
            p.drawRoundedRect(QRectF(self.rect()).adjusted(4, 1, -4, -1), 5, 5)
            text = pal.color(QPalette.ColorRole.HighlightedText)
        sub = QColor(text)
        sub.setAlphaF(0.6)
        if self.checked:
            g = _glyph("checkmark", 10, text)
            p.drawPixmap(QPointF(8, (22 - g.height() / g.devicePixelRatio()) / 2), g)
        x = 26
        if self.swatch is not None:
            p.drawPixmap(QPointF(x, (self.height() - 12) / 2), self.swatch)
            x += 32
        p.setPen(text)
        p.setFont(_font(13))
        if self.subtitle:
            p.drawText(QRectF(x, 3, self.width() - x - 12, 18), Qt.AlignmentFlag.AlignVCenter, self.title)
            p.setPen(sub)
            p.setFont(_font(11))
            p.drawText(QRectF(x, 20, self.width() - x - 12, 15), Qt.AlignmentFlag.AlignVCenter, self.subtitle)
        else:
            p.drawText(QRectF(x, 0, self.width() - x - 12, self.height()), Qt.AlignmentFlag.AlignVCenter, self.title)
        p.end()

    def sizeHint(self) -> QSize:  # noqa: N802
        fm = QFontMetrics(_font(13))
        fs = QFontMetrics(_font(11))
        w = 26 + (32 if self.swatch is not None else 0) + max(fm.horizontalAdvance(self.title),
                                                               fs.horizontalAdvance(self.subtitle)) + 24
        return QSize(max(w, 240), self.height())


class _NowPlayingRow(QWidget):
    """Bold 13 pt title over an 11 pt grey artist, with 34x34 artwork (radius 6)."""

    def __init__(self, title: str, artist: str, art: Optional[bytes]) -> None:
        super().__init__()
        self.title = title
        self.artist = artist
        self.cover: Optional[QPixmap] = None
        if art:
            pm = QPixmap()
            if pm.loadFromData(art):
                self.cover = pm.scaled(68, 68, Qt.AspectRatioMode.KeepAspectRatioByExpanding,
                                       Qt.TransformationMode.SmoothTransformation)
        self.setFixedHeight(44)
        self.setAccessibleName("Now playing: %s by %s" % (title, artist))

    def sizeHint(self) -> QSize:  # noqa: N802
        fm = QFontMetrics(_font(13, QFont.Weight.Bold))
        fs = QFontMetrics(_font(11))
        return QSize(max(270, 60 + max(fm.horizontalAdvance(self.title), fs.horizontalAdvance(self.artist)) + 16), 44)

    def paintEvent(self, event) -> None:  # noqa: N802
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        pal = QApplication.instance().palette()
        text = pal.color(QPalette.ColorRole.Text)
        x = 26
        if self.cover is not None:
            path = QPainterPath()
            rect = QRectF(x, 5, 34, 34)
            path.addRoundedRect(rect, 6, 6)
            p.save()
            p.setClipPath(path)
            p.drawPixmap(rect, self.cover, QRectF(0, 0, self.cover.width(), self.cover.height()))
            p.restore()
            x += 42
        p.setPen(text)
        p.setFont(_font(13, QFont.Weight.Bold))
        p.drawText(QRectF(x, 5, self.width() - x - 12, 18), Qt.AlignmentFlag.AlignVCenter, self.title)
        sub = QColor(text)
        sub.setAlphaF(0.55)
        p.setPen(sub)
        p.setFont(_font(11))
        p.drawText(QRectF(x, 23, self.width() - x - 12, 15), Qt.AlignmentFlag.AlignVCenter, self.artist)
        p.end()


class _ControlsRow(QWidget):
    """270x34: previous, play/pause, next (38x30 each, 8 apart, 14/17 pt symbols)."""

    def __init__(self, player, playing: bool) -> None:
        super().__init__()
        self.setFixedSize(270, 34)
        text = QApplication.instance().palette().color(QPalette.ColorRole.Text)
        lay = QHBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(8)
        lay.addStretch(1)
        self.prev = GlyphButton("backward", 14, QSize(38, 30), text, "Previous Track")
        self.play = GlyphButton("pause" if playing else "play", 17, QSize(38, 30), text,
                                "Pause" if playing else "Play")
        self.next = GlyphButton("forward", 14, QSize(38, 30), text, "Next Track")
        self.prev.clicked.connect(player.previous)
        self.play.clicked.connect(player.play_pause)
        self.next.clicked.connect(player.next)
        for b in (self.prev, self.play, self.next):
            lay.addWidget(b)
        lay.addStretch(1)


class _MenuSlider(QWidget):
    """SliderRow (270x44): an 11 pt label, a 10 pt value and a small slider."""

    def __init__(self, title: str, value: float, minimum: float, maximum: float,
                 fmt: Callable[[float], str], on_change: Callable[[float], None]) -> None:
        super().__init__()
        self.fmt = fmt
        self.on_change = on_change
        self.setFixedSize(270, 44)
        pal = QApplication.instance().palette()
        text = pal.color(QPalette.ColorRole.Text)
        secondary = QColor(text)
        secondary.setAlphaF(0.55)
        tertiary = QColor(text)
        tertiary.setAlphaF(0.3)
        self.label = QLabel(title, self)
        self.label.setFont(_font(11, QFont.Weight.Medium))
        self.label.setStyleSheet("color: %s;" % _css(secondary))
        self.label.move(20, 6)
        self.label.adjustSize()
        self.value_label = QLabel("", self)
        self.value_label.setFont(_font(10, mono_digits=True))
        self.value_label.setStyleSheet("color: %s;" % _css(tertiary))
        self.value_label.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.value_label.setGeometry(150, 6, 270 - 18 - 150, self.label.height())
        self.slider = _slider(current_look(), minimum, maximum)
        self.slider.setParent(self)
        self.slider.setGeometry(18, 6 + self.label.height() + 2, 270 - 18 - 16, 20)
        self.slider.setAccessibleName(title)
        _slider_set(self.slider, value)
        self.value_label.setText(fmt(value))
        self.slider.valueChanged.connect(self._changed)

    def _changed(self, _raw: int) -> None:
        v = _slider_value(self.slider)
        self.value_label.setText(self.fmt(v))
        self.on_change(v)


# ---------------------------------------------------------------------------
# The app: tray icon, windows, updates, themes
# ---------------------------------------------------------------------------


class BeatBorderQtRuntime(QObject):
    def __init__(self, controller, app: QApplication, auto_check: bool = True) -> None:
        super().__init__()
        self.controller = controller
        self.app = app
        self.store = controller.store
        self._alive = True
        self._update_busy = False
        self._menu_entries: List[MenuEntry] = []
        self._color_dialog: Optional[QColorDialog] = None
        self._editing_color = 0
        self.bridge = QtBridge()
        self.bridge.changed.connect(self._refresh)
        self.bridge.dispatch.connect(lambda fn: fn())
        self.bridge.checkUpdatesRequested.connect(self._check_updates_interactive)
        self.bridge.exportThemeRequested.connect(self._export_theme)
        self.bridge.importThemeRequested.connect(self._import_theme)
        controller.add_listener(self.bridge.changed.emit)
        controller.add_artwork_listener(self.bridge.artworkChanged.emit)
        controller.player._dispatch = self.bridge.dispatch.emit
        controller.desktop.on_change(self.bridge.changed.emit)

        self.settings_window = SettingsWindow(controller, self.bridge)
        self.welcome_window: Optional[WelcomeWindow] = None
        self.mini_player = MiniPlayer(controller)
        self.overlay = None
        try:
            from .overlay import QtOverlayRenderer
            self.overlay = QtOverlayRenderer(controller.engine, self.store)
            self.overlay.start()
        except Exception as exc:
            print("BeatBorder: desktop overlay unavailable: %s" % exc, file=sys.stderr)

        self.tray = QSystemTrayIcon(_tray_icon(self.store.current.enabled), self)
        self.tray.setToolTip(tooltip(self.store.current.enabled))
        self.menu = QMenu()
        self.menu.aboutToShow.connect(self._rebuild_menu)
        self.tray.setContextMenu(self.menu)
        self.tray.activated.connect(self._on_tray_activated)
        self.tray.show()

        self._mini_timer = QTimer(self)
        self._mini_timer.timeout.connect(self._update_visibility)
        self._mini_timer.start(1000)
        self._rebuild_menu()
        if not self.store.current.onboardingDone:
            self._show_welcome()
        elif not QSystemTrayIcon.isSystemTrayAvailable():
            self.settings_window.present()
        self.bridge.artworkChanged.connect(self.mini_player.refresh)
        self._update_visibility()
        headless = os.environ.get("QT_QPA_PLATFORM", "").lower() == "offscreen"
        if auto_check and not headless:
            # Automatic update check: at most once a day, silent when offline or up to date.
            QTimer.singleShot(int(updater_mod.AUTO_CHECK_DELAY_SECONDS * 1000), self._auto_update_check)

    # ----------------------------------------------------------------- windows

    def _show_welcome(self) -> None:
        if self.welcome_window is None:
            self.welcome_window = WelcomeWindow(self.controller, self._welcome_done)
        self.welcome_window.present()

    def _welcome_done(self) -> None:
        self.welcome_window = None
        self.controller.welcome_wants_audio = False
        self._refresh()

    def show_settings(self) -> None:
        self.settings_window.present()

    def reopen(self) -> None:
        """BeatBorder was opened again while running: like the Mac's reopen from Finder or
        Spotlight, the light turns on (never off) and Settings opens."""
        if self.welcome_window is not None:
            self.welcome_window.present()
            return
        if not self.store.current.enabled:
            self.store.update(enabled=True)
        self.show_settings()

    def _on_tray_activated(self, reason) -> None:
        if reason == QSystemTrayIcon.ActivationReason.Trigger:
            self.controller.toggle_enabled()

    def _refresh(self) -> None:
        s = self.store.current
        self.tray.setIcon(_tray_icon(s.enabled))
        self.tray.setToolTip(tooltip(s.enabled))
        if self.overlay is not None:
            self.overlay.wake()
        self.mini_player.refresh()
        self._update_visibility()

    def _update_visibility(self) -> None:
        """Shown only while the light is on and the mini player is enabled."""
        s = self.store.current
        show = s.miniPlayer and s.enabled
        if show and not self.mini_player.isVisible():
            self.mini_player.refresh()
            self.mini_player.place()
            self.mini_player.show()
        elif not show and self.mini_player.isVisible():
            self.mini_player.hide()
        elif show:
            self.mini_player.refresh()

    # ------------------------------------------------------------ tray menu

    def _rebuild_menu(self) -> None:
        player = self.controller.player
        if player.available and player.active:
            player.refresh()
        t = player.track
        s = self.store.current
        entries = build_menu(
            s,
            track_title=t.title if t else "", track_artist=t.artist if t else "",
            has_track=t is not None, is_playing=bool(t and t.is_playing),
            player_running=player.is_running, active_app=player.active_player_name,
            open_app=player.preferred_player_name(),
            audio_state=self.controller.audio.status, audio_message=self.controller.audio.message,
        )
        self.menu.clear()
        self._populate(self.menu, entries)
        self._menu_entries = entries

    def _populate(self, menu: QMenu, entries: List[MenuEntry]) -> None:
        look = current_look()
        for e in entries:
            if e.separator:
                menu.addSeparator()
                continue
            if e.children:
                sub = menu.addMenu(e.label)
                self._populate(sub, e.children)
                continue
            if e.kind == "nowPlaying":
                act = QWidgetAction(menu)
                act.setDefaultWidget(_NowPlayingRow(e.label, e.subtitle or "", self.controller.player.artwork_bytes))
                act.setEnabled(False)
                menu.addAction(act)
                continue
            if e.kind == "controls":
                act = QWidgetAction(menu)
                act.setDefaultWidget(_ControlsRow(self.controller.player, bool(e.value)))
                menu.addAction(act)
                continue
            if e.kind == "slider":
                key, lo, hi = e.value
                act = QWidgetAction(menu)
                act.setDefaultWidget(_MenuSlider(e.label, float(getattr(self.store.current, key)), lo, hi,
                                                 glow_label, lambda v, k=key: self.controller.set_value(k, v)))
                menu.addAction(act)
                continue
            if e.subtitle or e.swatch or menu is not self.menu:
                swatch = _swatch_pixmap(self._swatch_colors(e.swatch)) if e.swatch else None
                row = _MenuRow(look, e.label, e.subtitle or "", e.checked, swatch, e.enabled)
                act = QWidgetAction(menu)
                act.setDefaultWidget(row)
                row.triggered.connect(lambda entry=e, m=menu: (self._close_menus(m), self._handle(entry)))
                act.triggered.connect(lambda checked=False, entry=e: self._handle(entry))
                menu.addAction(act)
                continue
            act = QAction(e.label, menu)
            if e.icon:
                act.setIcon(QIcon(_glyph(e.icon, 12, QApplication.instance().palette().color(QPalette.ColorRole.Text))))
            if e.checked or e.action == "settings.toggleEnabled":
                act.setCheckable(True)
                act.setChecked(e.checked)
            if e.shortcut:
                act.setShortcut(QKeySequence("Ctrl+" + e.shortcut))
                act.setShortcutVisibleInContextMenu(True)
            act.setEnabled(e.enabled)
            if e.enabled and e.action:
                act.triggered.connect(lambda checked=False, entry=e: self._handle(entry))
            menu.addAction(act)

    def _close_menus(self, menu: QMenu) -> None:
        w: Optional[QWidget] = menu
        while isinstance(w, QMenu):
            w.hide()
            w = w.parentWidget()
        self.menu.hide()

    def _swatch_colors(self, spec: Optional[str]):
        if spec == "album":
            pal = self.controller.display_palette()
            return pal if pal else self.controller.engine.FALLBACK_PALETTE
        if spec == "custom":
            return [self.store.custom_a_color(), self.store.custom_b_color()]
        if spec and spec.startswith("preset:"):
            return ColorSource.preset(spec.split(":", 1)[1]) or []
        return []

    def _handle(self, entry: MenuEntry) -> None:
        action = entry.action
        if action == "settings.set":
            key, value = entry.value
            self.controller.set_value(key, value)
        elif action == "settings.toggle":
            self.controller.toggle(entry.value)
        elif action == "settings.toggleEnabled":
            self.controller.toggle_enabled()
        elif action == "settings.nudge":
            self.controller.nudge_sync(float(entry.value))
        elif action == "player.open":
            self.controller.player.open_player()
        elif action == "player.playPause":
            self.controller.player.play_pause()
        elif action == "player.next":
            self.controller.player.next()
        elif action == "player.previous":
            self.controller.player.previous()
        elif action == "color.pick":
            self._pick_color(int(entry.value))
        elif action == "updates.check":
            self._check_updates_interactive()
        elif action == "window.settings":
            self.show_settings()
        elif action == "app.quit":
            self.app.quit()

    def _pick_color(self, slot: int) -> None:
        """Pick Gradient Start/End Color…: switches to Custom Gradient right away and opens a
        live colour panel titled like the Mac's."""
        self._editing_color = slot
        self.controller.set_value("colorSource", ColorSource.CUSTOM)
        cur = self.store.custom_a_color() if slot == 0 else self.store.custom_b_color()
        if self._color_dialog is None:
            dlg = QColorDialog()
            dlg.setOption(QColorDialog.ColorDialogOption.NoButtons, True)
            dlg.currentColorChanged.connect(
                lambda c: self.controller.set_custom_color(self._editing_color, (c.redF(), c.greenF(), c.blueF())))
            self._color_dialog = dlg
        dlg = self._color_dialog
        dlg.blockSignals(True)
        dlg.setCurrentColor(QColor(*rgb_bytes(cur)))
        dlg.blockSignals(False)
        dlg.setWindowTitle("Gradient Start Color" if slot == 0 else "Gradient End Color")
        dlg.show()
        dlg.raise_()
        dlg.activateWindow()

    # ------------------------------------------------------- updates and themes

    def _auto_update_check(self) -> None:
        if not self._alive or not self.store.current.autoCheckUpdates:
            return
        if not updater_mod.is_due_for_auto_check():
            return
        self._start_update_check(manual=False)

    def _check_updates_interactive(self) -> None:
        self._start_update_check(manual=True)

    def _start_update_check(self, manual: bool) -> None:
        if self._update_busy:
            return
        self._update_busy = True

        def work() -> None:
            result = None
            error = None
            try:
                result = updater_mod.check()
            except Exception as exc:
                error = exc
                updater_mod.log_auto_check_error(exc)

            def finish() -> None:
                self._update_busy = False
                if self._alive:
                    self._handle_update_result(result, error, manual)

            self.bridge.dispatch.emit(finish)

        threading.Thread(target=work, daemon=True, name="BeatBorderUpdateCheck").start()

    def _alert(self, title: str, text: str, buttons: Sequence[str] = ("OK",),
               icon: QMessageBox.Icon = QMessageBox.Icon.NoIcon) -> int:
        box = QMessageBox()
        box.setWindowTitle(APP_NAME)
        box.setIcon(icon)
        box.setIconPixmap(_app_icon_pixmap(64)) if icon == QMessageBox.Icon.NoIcon else None
        box.setText("<b>%s</b>" % title.replace("&", "&amp;").replace("<", "&lt;"))
        box.setInformativeText(text)
        made = [box.addButton(b, QMessageBox.ButtonRole.AcceptRole if i == 0 else QMessageBox.ButtonRole.RejectRole
                              if b == updater_mod.LATER_BUTTON else QMessageBox.ButtonRole.ActionRole)
                for i, b in enumerate(buttons)]
        box.setDefaultButton(made[0])
        box.exec()
        clicked = box.clickedButton()
        return made.index(clicked) if clicked in made else -1

    def _handle_update_result(self, result, error, manual: bool) -> None:
        if error is not None:
            if manual:
                self._alert(updater_mod.CHECK_FAILED_TITLE, str(error), icon=QMessageBox.Icon.Warning)
            return
        if result is None:
            return
        if result.release is None:
            if manual:
                self._alert(updater_mod.UP_TO_DATE_TITLE, updater_mod.up_to_date_text(result.local))
            return
        release = result.release
        title, text = updater_mod.prompt_texts(release, result.local)
        choice = self._alert(title, text, (updater_mod.INSTALL_BUTTON, updater_mod.LATER_BUTTON,
                                           updater_mod.VIEW_BUTTON))
        if choice == 2:
            QDesktopServices.openUrl(QUrl(release.url))
            return
        if choice != 0:
            return
        ok, reason = updater_mod.install(release)
        if ok:
            self._relaunch()
            return
        title, text = updater_mod.cannot_install_texts(release, reason)
        if self._alert(title, text, (updater_mod.VIEW_BUTTON, updater_mod.LATER_BUTTON)) == 0:
            QDesktopServices.openUrl(QUrl(release.url))

    def _relaunch(self) -> None:
        """The Mac's installer reopens the new app after this one quits."""
        import subprocess
        try:
            subprocess.Popen(desktop.launch_command(), start_new_session=True, stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             env=dict(os.environ, BEATBORDER_WAIT_FOR=str(os.getpid())))
        except Exception as exc:
            log("Relaunch after update failed: %s" % exc)
        QTimer.singleShot(350, self.app.quit)

    def _export_theme(self) -> None:
        suggested = os.path.join(os.path.expanduser("~"), theme_mod.file_name(theme_mod.DEFAULT_NAME))
        path, _selected = QFileDialog.getSaveFileName(
            self.settings_window, theme_mod.SAVE_PANEL_TITLE, suggested, "JSON (*.json)")
        if not path:
            return
        try:
            theme_mod.export_file(path, self.store.current, theme_mod.DEFAULT_NAME)
        except Exception as exc:
            self._alert(theme_mod.EXPORT_FAILED_TITLE, getattr(exc, "strerror", None) or str(exc))

    def _import_theme(self) -> None:
        path, _selected = QFileDialog.getOpenFileName(
            self.settings_window, theme_mod.OPEN_PANEL_TITLE, os.path.expanduser("~"), "JSON (*.json)")
        if not path:
            return
        ok, title, message = theme_mod.import_file(path, self.store)
        if not ok:
            self._alert(title, message)

    def shutdown(self) -> None:
        self._alive = False
        if self.overlay is not None:
            self.overlay.stop()
        self.controller.stop()
        self.tray.hide()


# ---------------------------------------------------------------------------
# Entry point: one BeatBorder per session
# ---------------------------------------------------------------------------


def _server_name() -> str:
    return "BeatBorder-%d" % os.getuid() if hasattr(os, "getuid") else "BeatBorder"


def _wait_for_previous() -> None:
    """After an update, the new copy waits for the old one to quit."""
    pid = os.environ.pop("BEATBORDER_WAIT_FOR", "")
    if not pid.isdigit():
        return
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        try:
            os.kill(int(pid), 0)
        except OSError:
            return
        time.sleep(0.2)


def run_qt(controller) -> int:
    _wait_for_previous()
    app = QApplication.instance() or QApplication(sys.argv[:1])
    app.setApplicationName(APP_NAME)
    app.setApplicationDisplayName(APP_NAME)
    app.setDesktopFileName("beatborder")
    app.setQuitOnLastWindowClosed(False)

    # One BeatBorder per session: opening it again turns the light on and shows Settings.
    server = None
    try:
        from PyQt6.QtNetwork import QLocalServer, QLocalSocket
        sock = QLocalSocket()
        sock.connectToServer(_server_name())
        if sock.waitForConnected(300):
            sock.write(b"reopen\n")
            sock.waitForBytesWritten(300)
            sock.disconnectFromServer()
            return 0
        QLocalServer.removeServer(_server_name())
        server = QLocalServer()
        server.listen(_server_name())
    except ImportError:
        server = None

    controller.launch()
    runtime = BeatBorderQtRuntime(controller, app)

    if server is not None:
        def on_connection() -> None:
            conn = server.nextPendingConnection()
            if conn is not None:
                conn.disconnectFromServer()
                runtime.reopen()

        server.newConnection.connect(on_connection)
        app.aboutToQuit.connect(server.close)
    controller.start()
    app.aboutToQuit.connect(runtime.shutdown)
    # Let Ctrl+C in a terminal reach Qt's event loop promptly; SIGTERM quits cleanly too.
    import signal
    signal.signal(signal.SIGINT, lambda *_args: app.quit())
    signal.signal(signal.SIGTERM, lambda *_args: app.quit())
    wake = QTimer()
    wake.timeout.connect(lambda: None)
    wake.start(250)
    return app.exec()
