"""One frame of lighting parameters shared by every display (LightFrame.cs)."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import List

from .color import OKLab


@dataclass
class LightFrame:
    lut: List[OKLab] = field(default_factory=list)
    lut_version: int = 0
    intensity: float = 0.0
    thickness: float = 40.0
    phase: float = 0.0
    clock_value: float = 0.0
    pulse: float = 0.0
    level: float = 0.0
    travel: float = 0.0
    accent: float = 0.0
    streaks: float = 1.0
    drop: float = 0.0
    eq_amount: float = 0.0
    eq: List[float] = field(default_factory=lambda: [0.0] * 24)
    quality: int = 1
    lumn: bool = False
    constellation: bool = False
    # Album palettes hold each colour's share of the rim, so the travelling lights keep the band's
    # colour instead of carrying palette colours of their own (Overlay.swift's proportionalAlbumColor).
    proportional_album_color: bool = False

    def clone(self) -> "LightFrame":
        f = LightFrame(**{**self.__dict__})
        f.eq = list(self.eq)
        f.lut = list(self.lut)
        return f
