"""The full Linux desktop UI (PyQt6): tray menu, Settings, Welcome and Mini Player windows.

Layout mirrors BeatBorder's macOS SettingsView/WelcomeView/MiniPlayer and Windows tray menu:
General, Light, Beat, Displays, Accessibility sections; a 480x640 dark grouped settings window;
the 520x560 first-run welcome; and the 320x96 liquid-glass mini player. All menu labels come
from :mod:`beatborder.menu_model`, which is shared with parity tests.
"""

from __future__ import annotations

import os
import stat
import subprocess
import sys
import threading
from pathlib import Path
from typing import Callable, List, Optional

from PyQt6.QtCore import QObject, QPoint, QSize, Qt, QTimer, QUrl, pyqtSignal
from PyQt6.QtGui import QAction, QColor, QDesktopServices, QFont, QIcon, QLinearGradient, QPainter, QPixmap
from PyQt6.QtWidgets import (
    QApplication, QButtonGroup, QCheckBox, QColorDialog, QComboBox, QFileDialog, QFormLayout,
    QFrame, QGroupBox, QHBoxLayout, QLabel, QMainWindow, QMenu, QMessageBox, QProgressBar,
    QPushButton, QScrollArea, QSizePolicy, QSlider, QStyle, QSystemTrayIcon, QVBoxLayout,
    QWidget,
)

from .. import palette as palette_mod
from .. import theme as theme_mod
from .. import updater as updater_mod
from ..applog import ensure_log_dir, log
from ..color import rgb_bytes, to_hex
from ..menu_model import MenuEntry, build_menu
from ..settings import (
    AnimationMode, ColorSource, ColorStyle, DisplayScope, FrameRateLimit, MusicSource, Quality,
    RenderResolution, SettingsData,
)

APP_NAME = "BeatBorder"


# ---------------------------------------------------------------------------
# Signals from worker threads -> Qt main thread
# ---------------------------------------------------------------------------


class QtBridge(QObject):
    changed = pyqtSignal()
    artworkChanged = pyqtSignal()
    dispatch = pyqtSignal(object)
    checkUpdatesRequested = pyqtSignal()
    exportThemeRequested = pyqtSignal()
    importThemeRequested = pyqtSignal()


def _swatch_pixmap(colors, width: int = 26, height: int = 12) -> QPixmap:
    pm = QPixmap(width, height)
    pm.fill(Qt.GlobalColor.transparent)
    p = QPainter(pm)
    p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    if not colors:
        colors = [(0.5, 0.5, 0.5)]
    if len(colors) == 1:
        colors = [colors[0], colors[0]]
    grad = QLinearGradient(0, 0, width, 0)
    for i, c in enumerate(colors):
        r, g, b = rgb_bytes(c)
        grad.setColorAt(i / max(len(colors) - 1, 1), QColor(r, g, b))
    p.setBrush(grad)
    p.setPen(QColor(0, 0, 0, 40))
    p.drawRoundedRect(0, 0, width - 1, height - 1, 5, 5)
    p.end()
    return pm


def _tray_icon(on: bool = True) -> QIcon:
    size = 32
    pm = QPixmap(size, size)
    pm.fill(Qt.GlobalColor.transparent)
    p = QPainter(pm)
    p.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    rect = (4, 7, 24, 18)
    if on:
        p.setPen(QColor(0x7F, 0x5A, 0xF0, 110))
        from PyQt6.QtGui import QPen
        pen = QPen(QColor(0x7F, 0x5A, 0xF0, 110), 6)
        p.setPen(pen)
        p.drawRoundedRect(*rect, 4, 4)
        grad = QLinearGradient(0, 0, size, size)
        grad.setColorAt(0, QColor(0x2C, 0xB1, 0xFF))
        grad.setColorAt(1, QColor(0xFF, 0x6A, 0xD5))
        p.setPen(QPen(grad, 3))
        p.drawRoundedRect(*rect, 4, 4)
    else:
        p.setPen(QColor(150, 150, 150, 220))
        p.drawRoundedRect(*rect, 4, 4)
    p.end()
    return QIcon(pm)


def _autostart_path() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")) / "autostart" / "beatborder.desktop"


def starts_with_login() -> bool:
    return _autostart_path().exists()


def set_start_with_login(on: bool) -> None:
    path = _autostart_path()
    try:
        if on:
            path.parent.mkdir(parents=True, exist_ok=True)
            launcher = Path(__file__).resolve().parents[2] / "run.sh"
            exec_line = str(launcher) if launcher.exists() else "%s -m beatborder" % sys.executable
            path.write_text(
                "[Desktop Entry]\nType=Application\nName=BeatBorder\nComment=Album-colored rim light\n"
                "Exec=%s\nX-GNOME-Autostart-enabled=true\nTerminal=false\n" % exec_line,
                encoding="utf-8")
        elif path.exists():
            path.unlink()
    except Exception:
        pass


# ---------------------------------------------------------------------------
# Reusable controls
# ---------------------------------------------------------------------------


class SliderRow(QWidget):
    def __init__(self, title: str, minimum: float, maximum: float, value: float,
                 fmt: Callable[[float], str], on_change: Callable[[float], None]) -> None:
        super().__init__()
        self._min, self._max = minimum, maximum
        self._fmt = fmt
        self._on_change = on_change
        self._guard = False
        lay = QVBoxLayout(self)
        lay.setContentsMargins(0, 2, 0, 2)
        top = QHBoxLayout()
        self.label = QLabel(title)
        self.value_label = QLabel(fmt(value))
        self.value_label.setAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self.value_label.setMinimumWidth(88)
        self.value_label.setStyleSheet("color: #8f93a3; font-size: 11px;")
        top.addWidget(self.label)
        top.addStretch(1)
        top.addWidget(self.value_label)
        lay.addLayout(top)
        self.slider = QSlider(Qt.Orientation.Horizontal)
        self.slider.setRange(0, 1000)
        self.slider.setValue(self._to_slider(value))
        self.slider.valueChanged.connect(self._changed)
        lay.addWidget(self.slider)
        self.set_value(value)

    def _to_slider(self, value: float) -> int:
        return int(round((value - self._min) / (self._max - self._min) * 1000))

    def _from_slider(self, raw: int) -> float:
        return self._min + (self._max - self._min) * raw / 1000.0

    def set_value(self, value: float) -> None:
        self._guard = True
        self.slider.setValue(self._to_slider(value))
        self._guard = False
        self.value_label.setText(self._fmt(value))

    def _changed(self, raw: int) -> None:
        if self._guard:
            return
        value = self._from_slider(raw)
        self.value_label.setText(self._fmt(value))
        self._on_change(value)


# ---------------------------------------------------------------------------
# Settings window
# ---------------------------------------------------------------------------


class SettingsWindow(QMainWindow):
    def __init__(self, controller, bridge: QtBridge) -> None:
        super().__init__()
        self.controller = controller
        self.bridge = bridge
        self.setWindowTitle("BeatBorder Settings")
        self.resize(480, 640)
        self.setMinimumSize(480, 500)
        self.setStyleSheet(_DARK_QSS)
        self._guard = False
        self._rows: List[Callable[[], None]] = []
        self._custom_row: Optional[QWidget] = None
        self._white_row: Optional[QWidget] = None
        self._moving_row: Optional[QWidget] = None
        self._eq_row: Optional[QWidget] = None
        self._status = QLabel("")
        self._latency = QLabel("")
        self._quality_note = QLabel("")
        self._color_style_note = QLabel("")

        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        body = QWidget()
        scroll.setWidget(body)
        self.setCentralWidget(scroll)
        root = QVBoxLayout(body)
        root.setContentsMargins(18, 16, 18, 20)
        root.setSpacing(14)

        # General
        g = self._group("General")
        self.enabled = self._check("Light on", "enabled")
        self.music_source = self._combo("Music from", "musicSource",
                                        [(MusicSource.title(m), m) for m in MusicSource.ALL])
        self.launch = self._check("Launch at login", None, dynamic=lambda: starts_with_login())
        self.launch.toggled.connect(self._toggle_launch)
        self.show_in_dock = self._check("Show in Dock / app list", "showInDock")
        self.mini_player = self._check("Mini player", "miniPlayer")

        # Light
        g = self._group("Light")
        self.mode = self._combo("Animation", "mode",
                                [(AnimationMode.title(m), m) for m in AnimationMode.ALL])
        self._mode_note = QLabel("")
        self._mode_note.setStyleSheet("color:#8f93a3;font-size:11px;")
        self._mode_note.setWordWrap(True)
        g.layout().addWidget(self._mode_note)
        self.color_source = self._combo("Colors", "colorSource",
                                        [(ColorSource.title(c), c) for c in ColorSource.ALL])
        for i, c in enumerate(ColorSource.ALL):
            sw = self.color_source.model().item(i)
            if c == ColorSource.ALBUM:
                colors = controller.player.album_vibrant and [r.color for r in controller.player.album_vibrant] or controller.engine.FALLBACK_PALETTE
            elif c == ColorSource.CUSTOM:
                colors = [controller.store.custom_a_color(), controller.store.custom_b_color()]
            else:
                colors = ColorSource.preset(c) or controller.engine.FALLBACK_PALETTE
            sw.setIcon(QIcon(_swatch_pixmap(colors)))
        self.color_style = self._combo("Color match", "colorStyle",
                                       [(ColorStyle.title(s), s) for s in ColorStyle.ALL])
        self._color_style_note = QLabel("")
        g.layout().addWidget(self._color_style_note)
        self._color_style_note.setStyleSheet("color:#8f93a3;font-size:11px;")
        self._color_style_note.setWordWrap(True)
        # White cover accent toggle (only meaningful for album + True Match)
        self.white_row = QWidget()
        wl = QHBoxLayout(self.white_row)
        wl.setContentsMargins(0, 0, 0, 0)
        self.white_accents = QCheckBox("Use accent colors on white covers")
        self.white_accents.setToolTip("Uses the cover's accent colors across the rim when white covers most of the artwork.")
        self.white_accents.toggled.connect(lambda on: self._set("whiteCoverAccents", on))
        wl.addWidget(self.white_accents)
        g.layout().addWidget(self.white_row)
        self.white_row.setVisible(False)

        self.custom_row = QWidget()
        cl = QHBoxLayout(self.custom_row)
        cl.setContentsMargins(0, 0, 0, 0)
        self.custom_a_btn = QPushButton("Gradient start")
        self.custom_b_btn = QPushButton("Gradient end")
        self.custom_a_btn.clicked.connect(lambda: self._pick_color(0))
        self.custom_b_btn.clicked.connect(lambda: self._pick_color(1))
        cl.addWidget(self.custom_a_btn)
        cl.addWidget(self.custom_b_btn)
        g.layout().addWidget(self.custom_row)
        self.custom_row.setVisible(False)

        self.glow_row = SliderRow("Glow", 0.2, 1.5, 0.85,
                                  lambda v: "%d %%" % round(v / 1.5 * 100),
                                  lambda v: self._set("intensity", v))
        g.layout().addWidget(self.glow_row)
        self.width_row = SliderRow("Width", 20, 500, 60,
                                   lambda v: "%d pt" % round(v),
                                   lambda v: self._set("thickness", v))
        g.layout().addWidget(self.width_row)
        self.moving = self._check("Moving lights", "movingLights")
        self.eq = self._check("Equalizer edges", "equalizer")
        g.layout().addWidget(self.moving)
        g.layout().addWidget(self.eq)

        # Beat
        g = self._group("Beat")
        self.punch = SliderRow("Beat punch", 0.0, 1.0, 0.6,
                               lambda v: "No flashes" if v < 0.01 else "%d %%" % round(v * 100),
                               lambda v: self._set("sensitivity", v))
        g.layout().addWidget(self.punch)
        self.timing = SliderRow("Beat timing", -100.0, 300.0, 0.0,
                                self._format_timing, lambda v: self._set("syncOffset", v))
        g.layout().addWidget(self.timing)
        btns = QHBoxLayout()
        for label, delta in (("5 ms Earlier", -5), ("5 ms Later", 5)):
            b = QPushButton(label)
            b.clicked.connect(lambda checked=False, d=delta: self._nudge(d))
            btns.addWidget(b)
        self.timing_reset = QPushButton("Reset")
        self.timing_reset.clicked.connect(lambda: self._set("syncOffset", 0.0))
        btns.addWidget(self.timing_reset)
        g.layout().addLayout(btns)
        g.layout().addWidget(self._latency)
        self._latency.setStyleSheet("color:#8f93a3;font-size:11px;")
        self._latency.setWordWrap(True)
        g.layout().addWidget(self._status)
        self._status.setStyleSheet("color:#8f93a3;font-size:11px;")

        # Performance
        g = self._group("Performance")
        self.quality = self._combo("Quality", "quality",
                                   [(Quality.title(q), q) for q in Quality.ALL])
        self._quality_note = QLabel("")
        g.layout().addWidget(self._quality_note)
        self._quality_note.setStyleSheet("color:#8f93a3;font-size:11px;")
        self._quality_note.setWordWrap(True)
        self.frame_rate = self._combo("Frame rate", "frameRateLimit",
                                      [(FrameRateLimit.title(k), k) for k in FrameRateLimit.ALL])
        self.resolution = self._combo("Resolution", "resolution",
                                      [(RenderResolution.title(r), r) for r in RenderResolution.ALL])
        self._performance_note = QLabel("")
        g.layout().addWidget(self._performance_note)
        self._performance_note.setStyleSheet("color:#8f93a3;font-size:11px;")
        self._performance_note.setWordWrap(True)

        # Displays
        g = self._group("Displays")
        self.displays = self._combo("Show on", "displays",
                                    [(DisplayScope.title(d), d) for d in DisplayScope.ALL])
        self.hdr = QCheckBox("HDR glow")
        self.hdr.setEnabled(False)
        self.hdr.setToolTip("HDR/XDR headroom is available on supported macOS displays; Linux desktops use SDR.")
        g.layout().addWidget(self.hdr)
        self.capture = self._check("Hide glow in screen recordings", "hideFromCapture")
        self.capture.setToolTip("Best effort: depends on the X11/Wayland compositor; some recorders capture every window.")

        # Accessibility
        g = self._group("Accessibility")
        self.reduce = self._check("Reduce flashing", "reduceFlashing")
        g.layout().addWidget(self.reduce)
        note = QLabel("The light never flashes more than three times a second. Reduce Flashing makes every change gentle.")
        note.setStyleSheet("color:#8f93a3;font-size:11px;")
        note.setWordWrap(True)
        g.layout().addWidget(note)

        # Updates and themes
        g = self._group("Updates")
        self.auto_update = self._check("Check for updates automatically", "autoCheckUpdates")
        update_buttons = QHBoxLayout()
        self.check_updates_btn = QPushButton("Check for Updates\u2026")
        self.check_updates_btn.clicked.connect(self.bridge.checkUpdatesRequested.emit)
        self.export_theme_btn = QPushButton("Export Theme\u2026")
        self.export_theme_btn.clicked.connect(self.bridge.exportThemeRequested.emit)
        self.import_theme_btn = QPushButton("Import Theme\u2026")
        self.import_theme_btn.clicked.connect(self.bridge.importThemeRequested.emit)
        update_buttons.addWidget(self.check_updates_btn)
        update_buttons.addWidget(self.export_theme_btn)
        update_buttons.addWidget(self.import_theme_btn)
        g.layout().addLayout(update_buttons)
        update_note = QLabel("Updates come from GitHub. In a git checkout, Check for Updates can pull the latest main; otherwise it opens the release page. Themes use the shared .beatborder.json format.")
        update_note.setStyleSheet("color:#8f93a3;font-size:11px;")
        update_note.setWordWrap(True)
        g.layout().addWidget(update_note)
        root.addStretch(1)

        bridge.changed.connect(self.refresh)
        self.refresh()
        self._timer = QTimer(self)
        self._timer.timeout.connect(self._poll_status)
        self._timer.start(1000)
        self.showEvent = self._on_show
        self.hideEvent = self._on_hide

    def _group(self, title: str) -> QGroupBox:
        gb = QGroupBox(title)
        lay = QVBoxLayout(gb)
        lay.setContentsMargins(12, 18, 12, 10)
        lay.setSpacing(6)
        self.centralWidget().widget().layout().addWidget(gb)
        return gb

    def _check(self, label: str, key: Optional[str], dynamic: Optional[Callable[[], bool]] = None) -> QCheckBox:
        cb = QCheckBox(label)
        if key is not None:
            cb.toggled.connect(lambda on, k=key: self._set(k, on))
        self._rows.append(lambda: cb.setChecked(dynamic() if dynamic else bool(getattr(self.controller.store.current, key))))  # type: ignore[arg-type]
        self._current_group_layout().addWidget(cb)
        return cb

    def _combo(self, label: str, key: str, items: List) -> QComboBox:
        row = QWidget()
        h = QHBoxLayout(row)
        h.setContentsMargins(0, 0, 0, 0)
        l = QLabel(label)
        l.setMinimumWidth(110)
        combo = QComboBox()
        combo.setSizeAdjustPolicy(QComboBox.SizeAdjustPolicy.AdjustToMinimumContentsLengthWithIcon)
        combo.setMinimumContentsLength(11)
        combo.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        for text, value in items:
            combo.addItem(text, value)
        combo.currentIndexChanged.connect(lambda _i, c=combo, k=key: None if self._guard else self._set(k, c.currentData()))
        h.addWidget(l)
        h.addWidget(combo, 1)
        self._rows.append(lambda: self._set_combo(combo, getattr(self.controller.store.current, key)))
        self._current_group_layout().addWidget(row)
        return combo

    def _current_group_layout(self) -> QVBoxLayout:
        scroll = self.centralWidget()
        body = scroll.widget()
        layout = body.layout()
        return layout.itemAt(layout.count() - 1).widget().layout()

    @staticmethod
    def _set_combo(combo: QComboBox, value) -> None:
        idx = combo.findData(value)
        if idx >= 0:
            combo.blockSignals(True)
            combo.setCurrentIndex(idx)
            combo.blockSignals(False)

    def _set(self, key: str, value) -> None:
        if self._guard:
            return
        self.controller.set_value(key, value)

    def _format_timing(self, value: float) -> str:
        ms = int(round(value))
        if ms == 0:
            return "Automatic"
        return "%d ms %s" % (abs(ms), "earlier" if ms < 0 else "later")

    def _nudge(self, delta: int) -> None:
        current = self.controller.store.current.syncOffset
        stepped = round(current / 5) * 5 + delta
        self.controller.set_value("syncOffset", max(-100, min(300, stepped)))

    def _pick_color(self, slot: int) -> None:
        from PyQt6.QtWidgets import QColorDialog
        cur = self.controller.store.custom_a_color() if slot == 0 else self.controller.store.custom_b_color()
        r, g, b = rgb_bytes(cur)
        color = QColorDialog.getColor(QColor(r, g, b), self, "Gradient %s Color" % ("Start" if slot == 0 else "End"))
        if color.isValid():
            self.controller.set_custom_color(slot, (color.redF(), color.greenF(), color.blueF()))

    def _toggle_launch(self, on: bool) -> None:
        set_start_with_login(on)
        self.refresh()

    def refresh(self) -> None:
        s = self.controller.store.current
        self._guard = True
        try:
            for row in self._rows:
                row()
            self.glow_row.set_value(s.intensity)
            self.width_row.set_value(s.thickness)
            self.punch.set_value(s.sensitivity)
            self.timing.set_value(s.syncOffset)
            self.white_row.setVisible(s.colorSource == ColorSource.ALBUM and s.colorStyle == ColorStyle.TRUE_MATCH)
            self.white_accents.setChecked(s.whiteCoverAccents)
            self.custom_row.setVisible(s.colorSource == ColorSource.CUSTOM)
            lumn = s.mode == AnimationMode.LUMN
            constellation = s.mode == AnimationMode.CONSTELLATION
            neon = not lumn and not constellation
            self.moving.setEnabled(not lumn)
            self.moving.setToolTip("Show a shooting star along the rim." if constellation else "Bright lights that travel around the rim.")
            self.eq.setEnabled(neon)
            self.width_row.label.setText("Thickness" if lumn else "Width")
            self._mode_note.setText(AnimationMode.subtitle(s.mode))
            self._color_style_note.setText(ColorStyle.subtitle(s.colorStyle))
            self._quality_note.setText({
                Quality.LOW: "Half-resolution glow and lighter analysis. Easiest on the battery.",
                Quality.NORMAL: "Full-resolution glow with balanced beat analysis.",
                Quality.EXTREME: "Fullest glow quality and fastest beat detection.",
            }.get(s.quality, ""))
            self._performance_note.setText(
                "%s \u00b7 %s. Infinite follows your display's refresh rate; fixed presets cap it."
                % (FrameRateLimit.title(s.frameRateLimit), RenderResolution.title(s.resolution)))
            self._latency.setText("BeatBorder applies a short capture delay and follows your active audio output. Use Beat Timing to move the flash earlier or later for Bluetooth speakers or headphones.")
            self.timing.slider.setEnabled(True)
            self.timing_reset.setEnabled(abs(s.syncOffset) > 0.01)
            self._poll_status()
        finally:
            self._guard = False

    def _poll_status(self) -> None:
        self._status.setText(self.controller.status_text())

    def _on_show(self, event) -> None:
        self._timer.start(1000)
        self.refresh()
        super().showEvent(event)

    def _on_hide(self, event) -> None:
        self._timer.stop()
        super().hideEvent(event)


# ---------------------------------------------------------------------------
# Welcome window
# ---------------------------------------------------------------------------


class WelcomeWindow(QMainWindow):
    def __init__(self, controller, done: Callable[[], None]) -> None:
        super().__init__()
        self.controller = controller
        self._done = done
        self.setWindowTitle("Welcome to BeatBorder")
        self.setFixedSize(520, 560)
        self.setStyleSheet(_DARK_QSS)
        root = QWidget()
        self.setCentralWidget(root)
        lay = QVBoxLayout(root)
        lay.setContentsMargins(32, 30, 32, 26)
        lay.setSpacing(18)

        icon = QLabel()
        icon.setPixmap(_tray_icon(True).pixmap(56, 56))
        lay.addWidget(icon)
        title = QLabel("Welcome to BeatBorder")
        title.setStyleSheet("font-size: 26px; font-weight: 700;")
        lay.addWidget(title)
        sub = QLabel("A neon glow around your screen in the colors of what's playing, moving with the music. Two quick setup steps make it work.")
        sub.setWordWrap(True)
        sub.setStyleSheet("color:#a2a6b5;")
        lay.addWidget(sub)

        self.step1 = self._step(lay, "1", "See what's playing",
                                "BeatBorder reads the song and album art through MPRIS and lets you play, pause and skip from the tray.",
                                "Check media controls", self._check_player)
        self.step2 = self._step(lay, "2", "Move with the beat",
                                "BeatBorder listens to your output monitor (PulseAudio or PipeWire) in memory only. Nothing is recorded or saved.",
                                "Check audio capture", self._check_audio)
        self.launch = QCheckBox("Open BeatBorder when I log in")
        self.launch.setChecked(starts_with_login())
        self.launch.toggled.connect(set_start_with_login)
        lay.addWidget(self.launch)
        lay.addStretch(1)
        bottom = QHBoxLayout()
        hint = QLabel("Click the tray icon to turn the light on or off; right-click it for more.")
        hint.setStyleSheet("color:#8f93a3; font-size:11px;")
        hint.setWordWrap(True)
        done_btn = QPushButton("Done")
        done_btn.setDefault(True)
        done_btn.clicked.connect(self.finish)
        bottom.addWidget(hint, 1)
        bottom.addWidget(done_btn)
        lay.addLayout(bottom)

    def _step(self, lay, number: str, title: str, detail: str, button: str, action) -> QLabel:
        row = QHBoxLayout()
        badge = QLabel(number)
        badge.setFixedSize(28, 28)
        badge.setAlignment(Qt.AlignmentFlag.AlignCenter)
        badge.setStyleSheet("background:#2a2d3c;border-radius:14px;font-weight:600;")
        col = QVBoxLayout()
        t = QLabel(title)
        t.setStyleSheet("font-weight:600;")
        d = QLabel(detail)
        d.setWordWrap(True)
        d.setStyleSheet("color:#a2a6b5;")
        status = QLabel("")
        status.setStyleSheet("color:#8f93a3; font-size:11px;")
        col.addWidget(t)
        col.addWidget(d)
        col.addWidget(status)
        btn = QPushButton(button)
        btn.clicked.connect(lambda: action(status))
        row.addWidget(badge, 0, Qt.AlignmentFlag.AlignTop)
        row.addLayout(col, 1)
        row.addWidget(btn, 0, Qt.AlignmentFlag.AlignTop)
        lay.addLayout(row)
        return status

    def _check_player(self, status: QLabel) -> None:
        if not self.controller.player.available:
            status.setText("Install playerctl to read MPRIS media controls: sudo apt install playerctl")
            return
        self.controller.player.refresh()
        t = self.controller.player.track
        status.setText("Media controls work: %s \u2014 %s" % (t.title, t.artist) if t else "Connected. Press play in Spotify or another MPRIS player.")

    def _check_audio(self, status: QLabel) -> None:
        if self.controller.store.current.mode not in (
                AnimationMode.MUSIC_SYNC, AnimationMode.CONSTELLATION, AnimationMode.LUMN):
            self.controller.set_value("mode", AnimationMode.MUSIC_SYNC)
        self.controller.audio.start()
        status.setText(self.controller.audio.status)

    def finish(self) -> None:
        self.controller.set_value("onboardingDone", True)
        self.close()
        self._done()

    def closeEvent(self, event) -> None:  # noqa: N802
        self.controller.set_value("onboardingDone", True)
        super().closeEvent(event)


# ---------------------------------------------------------------------------
# Mini player
# ---------------------------------------------------------------------------


class MiniPlayer(QWidget):
    def __init__(self, controller) -> None:
        super().__init__()
        self.controller = controller
        self.setWindowFlags(Qt.WindowType.FramelessWindowHint | Qt.WindowType.WindowStaysOnTopHint | Qt.WindowType.Tool)
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setFixedSize(320, 96)
        self._drag = None
        root = QWidget(self)
        root.setObjectName("miniRoot")
        root.setGeometry(2, 2, 316, 92)
        self._root = root
        lay = QHBoxLayout(root)
        lay.setContentsMargins(12, 12, 12, 12)
        lay.setSpacing(12)
        self.art = QLabel()
        self.art.setFixedSize(70, 70)
        self.art.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.art.setStyleSheet("background:#232633;border-radius:12px;color:#8f93a3;font-size:20px;")
        lay.addWidget(self.art)
        col = QVBoxLayout()
        col.setSpacing(3)
        self.title = QLabel("Nothing playing")
        self.title.setStyleSheet("font-weight:600;font-size:13px;color:#f2f3f7;")
        self.artist = QLabel("BeatBorder")
        self.artist.setStyleSheet("color:#a2a6b5;font-size:11px;")
        col.addWidget(self.title)
        col.addWidget(self.artist)
        self.pos = QLabel("0:00")
        self.pos.setStyleSheet("color:#8f93a3;font-size:9px;")
        col.addWidget(self.pos)
        controls = QHBoxLayout()
        controls.setSpacing(14)
        prev = QPushButton("\u23ee")
        play = QPushButton("\u25b6")
        nxt = QPushButton("\u23ed")
        for b in (prev, play, nxt):
            b.setFlat(True)
            b.setStyleSheet("QPushButton{border:none;color:#f2f3f7;font-size:15px;padding:0;} QPushButton:hover{color:#9bdcff;}")
            b.setFixedSize(24, 20)
        prev.clicked.connect(controller.player.previous)
        play.clicked.connect(controller.player.play_pause)
        nxt.clicked.connect(controller.player.next)
        self.play_btn = play
        controls.addWidget(prev)
        controls.addWidget(play)
        controls.addWidget(nxt)
        controls.addStretch(1)
        col.addLayout(controls)
        lay.addLayout(col, 1)
        self._timer = QTimer(self)
        self._timer.timeout.connect(self.refresh)
        self._timer.start(1000)
        self.refresh()

    def mousePressEvent(self, event) -> None:  # noqa: N802
        if event.button() == Qt.MouseButton.LeftButton:
            self._drag = event.globalPosition().toPoint() - self.frameGeometry().topLeft()
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event) -> None:  # noqa: N802
        if self._drag is not None and event.buttons() & Qt.MouseButton.LeftButton:
            self.move(event.globalPosition().toPoint() - self._drag)
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802
        self._drag = None
        super().mouseReleaseEvent(event)

    def refresh(self) -> None:
        s = self.controller.store.current
        t = self.controller.player.track
        accent = (0.4, 0.7, 1.0)
        try:
            regions = self._album_regions()
            if regions:
                accent = regions[0].color
        except Exception:
            pass
        r, g, b = rgb_bytes(accent)
        self._root.setStyleSheet(
            "#miniRoot{background:rgba(24,26,36,225);border:1px solid rgba(%d,%d,%d,80);border-radius:22px;}"
            "#miniRoot QLabel{background:transparent;border:none;}"
            "#miniRoot QPushButton{background:transparent;border:none;color:#f2f3f7;font-size:15px;padding:0;}"
            % (r, g, b))
        if t is None:
            self.title.setText("Nothing playing")
            self.artist.setText("%s isn't playing" % (self.controller.player.session_app or "Spotify or Apple Music"))
            self.pos.setText("")
            self.art.setPixmap(QPixmap())
            self.art.setText("\u266b")
            return
        self.title.setText(t.title)
        self.artist.setText(t.artist or "BeatBorder")
        art = self.controller.player.artwork_bytes
        if art:
            pm = QPixmap()
            if pm.loadFromData(art):
                self.art.setText("")
                self.art.setPixmap(pm.scaled(70, 70, Qt.AspectRatioMode.KeepAspectRatioByExpanding,
                                             Qt.TransformationMode.SmoothTransformation))
        else:
            self.art.setPixmap(QPixmap())
            self.art.setText("\u266b")
        pos = t.position_at()
        dur = t.duration
        fmt = lambda x: "%d:%02d" % (int(max(x, 0)) // 60, int(max(x, 0)) % 60)
        self.pos.setText(("%s / %s" % (fmt(pos), fmt(dur))) if dur > 0 else fmt(pos))
        self.play_btn.setText("\u23f8" if t.is_playing else "\u25b6")

    def _album_regions(self):
        s = self.controller.store.current
        if s.colorStyle == ColorStyle.VIBRANT:
            raw = self.controller.player.album_vibrant
        elif s.colorStyle == ColorStyle.TRUE_NEUTRALS:
            raw = self.controller.player.album_true_neutrals
        else:
            raw = self.controller.player.album_true_match
        if s.colorStyle == ColorStyle.TRUE_MATCH:
            return palette_mod.accent_palette(raw, s.whiteCoverAccents)
        return raw


# ---------------------------------------------------------------------------
# Runtime
# ---------------------------------------------------------------------------

_DARK_QSS = """
QMainWindow, QWidget { background: #14151c; color: #f2f3f7; font-size: 13px; }
QScrollArea, QScrollArea > QWidget > QWidget { background: #14151c; }
QGroupBox { border: 1px solid #2a2d3a; border-radius: 10px; margin-top: 10px; padding-top: 8px; font-weight: 600; }
QGroupBox::title { subcontrol-origin: margin; left: 12px; padding: 0 4px; color: #c8cbd7; }
QComboBox, QPushButton { background: #232633; border: 1px solid #333747; border-radius: 6px; padding: 5px 9px; color: #f2f3f7; }
QComboBox:hover, QPushButton:hover { background: #2b2f40; }
QComboBox QAbstractItemView { background: #232633; selection-background-color: #3b5bdb; }
QCheckBox { spacing: 8px; }
QSlider::groove:horizontal { height: 4px; background: #333747; border-radius: 2px; }
QSlider::handle:horizontal { background: #f2f3f7; width: 14px; margin: -5px 0; border-radius: 7px; }
QSlider::sub-page:horizontal { background: #7c8cff; border-radius: 2px; }
QMenu { background: #20222d; color: #f2f3f7; border: 1px solid #333747; padding: 5px; }
QMenu::item { padding: 5px 22px 5px 12px; border-radius: 4px; }
QMenu::item:selected { background: #3b5bdb; }
QMenu::item:disabled { color: #707484; }
QMenu::separator { height: 1px; background: #333747; margin: 4px 8px; }
"""


class BeatBorderQtRuntime(QObject):
    def __init__(self, controller, app: QApplication, auto_check: bool = True) -> None:
        super().__init__()
        self.controller = controller
        self.app = app
        self.store = controller.store
        self._alive = True
        self._update_busy = False
        self.bridge = QtBridge()
        self.bridge.changed.connect(self._refresh)
        self.bridge.dispatch.connect(lambda fn: fn())
        self.bridge.checkUpdatesRequested.connect(self._check_updates_interactive)
        self.bridge.exportThemeRequested.connect(self._export_theme)
        self.bridge.importThemeRequested.connect(self._import_theme)
        controller.add_listener(self.bridge.changed.emit)
        controller.add_artwork_listener(self.bridge.artworkChanged.emit)
        controller.player._dispatch = self.bridge.dispatch.emit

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
        self.tray.setToolTip("BeatBorder")
        self.menu = QMenu()
        self.menu.aboutToShow.connect(self._rebuild_menu)
        self.tray.setContextMenu(self.menu)
        self.tray.activated.connect(self._on_tray_activated)
        self.tray.show()

        self._mini_timer = QTimer(self)
        self._mini_timer.timeout.connect(self._update_visibility)
        self._mini_timer.start(400)
        self._rebuild_menu()
        if not self.store.current.onboardingDone:
            self._show_welcome()
        elif not QSystemTrayIcon.isSystemTrayAvailable():
            self.settings_window.show()
        self.bridge.artworkChanged.connect(self.mini_player.refresh)
        headless = os.environ.get("QT_QPA_PLATFORM", "").lower() == "offscreen"
        if auto_check and not headless and self.store.current.autoCheckUpdates:
            QTimer.singleShot(2500, self._auto_update_check)

    def _show_welcome(self) -> None:
        if self.welcome_window is None:
            self.welcome_window = WelcomeWindow(self.controller, self.settings_window.show)
        self.welcome_window.show()
        self.welcome_window.raise_()

    def _on_tray_activated(self, reason) -> None:
        if reason == QSystemTrayIcon.ActivationReason.Trigger:
            self.controller.toggle_enabled()

    def _refresh(self) -> None:
        s = self.store.current
        self.tray.setIcon(_tray_icon(s.enabled))
        self.tray.setToolTip("BeatBorder is on \u2014 click to turn off" if s.enabled
                             else "BeatBorder is off \u2014 click to turn on")
        if self.overlay is not None:
            self.overlay.wake()
        self.settings_window.refresh()
        self.mini_player.refresh()
        self._update_visibility()

    def _update_visibility(self) -> None:
        s = self.store.current
        show = s.miniPlayer and s.enabled
        if show and not self.mini_player.isVisible():
            geo = self.app.primaryScreen().availableGeometry()
            self.mini_player.move(geo.x() + geo.width() - 340, geo.y() + 24)
            self.mini_player.show()
        elif not show and self.mini_player.isVisible():
            self.mini_player.hide()
        if self.welcome_window is not None and s.onboardingDone and self.welcome_window.isVisible():
            self.welcome_window.hide()

    # ------------------------------------------------------------ tray menu

    def _rebuild_menu(self) -> None:
        if self.controller.player.available:
            self.controller.player.refresh()
        t = self.controller.player.track
        s = self.store.current
        entries = build_menu(
            s,
            track_title=t.title if t else "", track_artist=t.artist if t else "",
            has_track=t is not None, is_playing=bool(t and t.is_playing),
            session_app=self.controller.player.session_app or "",
            status=self.controller.audio.status,
            start_with_login=starts_with_login(),
        )
        self.menu.clear()
        self._populate(self.menu, entries)
        self._menu_entries = entries
        if t is not None:
            art = self.controller.player.artwork_bytes
            actions = self.menu.actions()
            if art and actions:
                pm = QPixmap()
                if pm.loadFromData(art):
                    actions[0].setIcon(QIcon(pm.scaled(32, 32, Qt.AspectRatioMode.KeepAspectRatioByExpanding,
                                                       Qt.TransformationMode.SmoothTransformation)))

    def _populate(self, menu: QMenu, entries: List[MenuEntry]) -> None:
        for e in entries:
            if e.separator:
                menu.addSeparator()
                continue
            if e.children:
                sub = menu.addMenu(e.label)
                self._populate(sub, e.children)
                continue
            act = QAction(e.label, menu)
            if e.swatch:
                colors = self._swatch_colors(e.swatch)
                if colors:
                    act.setIcon(QIcon(_swatch_pixmap(colors)))
            if e.checked:
                act.setCheckable(True)
                act.setChecked(True)
            act.setEnabled(e.enabled)
            if e.enabled and e.action:
                act.triggered.connect(lambda checked=False, entry=e: self._handle(entry))
            menu.addAction(act)

    def _swatch_colors(self, spec: str):
        s = self.store.current
        if spec == "album":
            regions = self._album_regions()
            return [r.color for r in regions] if regions else self.controller.engine.FALLBACK_PALETTE
        if spec == "custom":
            return [self.store.custom_a_color(), self.store.custom_b_color()]
        if spec.startswith("preset:"):
            return ColorSource.preset(spec.split(":", 1)[1]) or self.controller.engine.FALLBACK_PALETTE
        return None

    def _album_regions(self):
        s = self.store.current
        if s.colorStyle == ColorStyle.VIBRANT:
            raw = self.controller.player.album_vibrant
        elif s.colorStyle == ColorStyle.TRUE_NEUTRALS:
            raw = self.controller.player.album_true_neutrals
        else:
            raw = self.controller.player.album_true_match
        return palette_mod.accent_palette(raw, s.whiteCoverAccents)

    # ------------------------------------------------------- updates and themes

    def _auto_update_check(self) -> None:
        if not self._alive or not self.store.current.autoCheckUpdates:
            return
        if not updater_mod.is_due_for_auto_check():
            return
        updater_mod.mark_checked()
        self._start_update_check(automatic=True)

    def _check_updates_interactive(self) -> None:
        self._start_update_check(automatic=False)

    def _start_update_check(self, automatic: bool) -> None:
        if self._update_busy:
            return
        self._update_busy = True

        def work() -> None:
            info = None
            error = None
            try:
                info = updater_mod.check_for_update(self.store,
                                                    repo_dir=updater_mod.find_repo_dir())
            except Exception as exc:
                error = exc
                updater_mod.log_auto_check_error(exc)

            def finish() -> None:
                self._update_busy = False
                if not self._alive:
                    return
                self._handle_update_result(info, error, automatic)

            self.bridge.dispatch.emit(finish)

        threading.Thread(target=work, daemon=True, name="BeatBorderUpdateCheck").start()

    def _handle_update_result(self, info, error, automatic: bool) -> None:
        parent = self.settings_window
        if error is not None:
            if not automatic:
                QMessageBox.warning(parent, "BeatBorder Updates",
                                    "Couldn't check for updates.\n\n%s" % error)
            return
        if info is None or not info.available:
            if not automatic:
                QMessageBox.information(
                    parent, "BeatBorder Updates",
                    info.message if info is not None
                    else "BeatBorder %s is up to date." % updater_mod.current_version())
            return
        if automatic:
            if hasattr(self, "tray"):
                try:
                    self.tray.showMessage("BeatBorder Updates", info.message,
                                          QSystemTrayIcon.MessageIcon.Information, 6000)
                except Exception:
                    pass
            return
        notes = (info.notes or "").strip()
        if len(notes) > 700:
            notes = notes[:700].rstrip() + "\u2026"
        if info.kind == "git" and info.can_install:
            text = ("New BeatBorder changes are available on GitHub main.\n\n%s\n\n"
                    "Update now? BeatBorder will pull the latest changes; restart it afterwards." % notes)
            answer = QMessageBox.question(
                parent, "BeatBorder Updates", text,
                QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
                QMessageBox.StandardButton.Yes)
            if answer != QMessageBox.StandardButton.Yes:
                return
            ok, message = updater_mod.install_git_update()
            if ok:
                QMessageBox.information(parent, "BeatBorder Updates", message)
            else:
                QMessageBox.warning(parent, "BeatBorder Updates", message)
            return
        text = ("BeatBorder %s is available.\n\n%s\n\nOpen GitHub to download it?"
                % ((info.version or info.tag or "update"), notes or "A new version is ready."))
        answer = QMessageBox.question(
            parent, "BeatBorder Updates", text,
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            QMessageBox.StandardButton.Yes)
        if answer == QMessageBox.StandardButton.Yes and info.url:
            QDesktopServices.openUrl(QUrl(info.url))

    def _export_theme(self) -> None:
        parent = self.settings_window
        suggested = os.path.join(os.path.expanduser("~"), "My BeatBorder.beatborder.json")
        path, _selected = QFileDialog.getSaveFileName(
            parent, "Export BeatBorder Theme", suggested,
            "BeatBorder Theme (*.beatborder.json);;JSON (*.json)")
        if not path:
            return
        if not path.lower().endswith(".json"):
            path += ".beatborder.json"
        try:
            theme_mod.export_file(path, self.store.current, "My BeatBorder")
            QMessageBox.information(parent, "BeatBorder Themes", "Theme saved to:\n%s" % path)
        except Exception as exc:
            QMessageBox.warning(parent, "BeatBorder Themes",
                                "Couldn't export the theme.\n\n%s" % exc)

    def _import_theme(self) -> None:
        parent = self.settings_window
        path, _selected = QFileDialog.getOpenFileName(
            parent, "Import BeatBorder Theme", os.path.expanduser("~"),
            "BeatBorder Theme (*.beatborder.json);;JSON (*.json)")
        if not path:
            return
        ok, message, _name = theme_mod.import_file(path, self.store)
        if ok:
            QMessageBox.information(parent, "BeatBorder Themes", message)
        else:
            QMessageBox.warning(parent, "BeatBorder Themes", message)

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
        elif action == "player.playPause":
            self.controller.player.play_pause()
        elif action == "player.next":
            self.controller.player.next()
        elif action == "player.previous":
            self.controller.player.previous()
        elif action == "color.pick":
            self._pick_color(entry.value)
        elif action == "autostart.toggle":
            set_start_with_login(not starts_with_login())
            self._rebuild_menu()
        elif action == "open.logFolder":
            folder = ensure_log_dir()
            log("Opened log folder from tray menu")
            QDesktopServices.openUrl(QUrl.fromLocalFile(str(folder)))
        elif action == "updates.check":
            self._check_updates_interactive()
        elif action == "theme.export":
            self._export_theme()
        elif action == "theme.import":
            self._import_theme()
        elif action == "window.settings":
            self.settings_window.show()
            self.settings_window.raise_()
            self.settings_window.activateWindow()
        elif action == "app.quit":
            self.app.quit()

    def _pick_color(self, slot: int) -> None:
        cur = self.store.custom_a_color() if slot == 0 else self.store.custom_b_color()
        r, g, b = rgb_bytes(cur)
        color = QColorDialog.getColor(QColor(r, g, b), self.settings_window,
                                      "Gradient %s Color" % ("Start" if slot == 0 else "End"))
        if color.isValid():
            self.controller.set_custom_color(slot, (color.redF(), color.greenF(), color.blueF()))

    def shutdown(self) -> None:
        self._alive = False
        if self.overlay is not None:
            self.overlay.stop()
        self.controller.stop()
        self.tray.hide()


def run_qt(controller) -> int:
    app = QApplication.instance() or QApplication(sys.argv[:1])
    app.setApplicationName(APP_NAME)
    app.setQuitOnLastWindowClosed(False)
    runtime = BeatBorderQtRuntime(controller, app)
    controller.start()
    app.aboutToQuit.connect(runtime.shutdown)
    # Let Ctrl+C in a terminal reach Qt's event loop promptly.
    import signal
    signal.signal(signal.SIGINT, lambda *_args: app.quit())
    wake = QTimer()
    wake.timeout.connect(lambda: None)
    wake.start(250)
    return app.exec()
