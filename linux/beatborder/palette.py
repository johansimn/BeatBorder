"""Album-art palette extraction and shaping, ported from BeatBorder/Sources/Palette.swift and
windows/src/Palette.cs.

The input is a flat RGB byte buffer (the caller decodes/resizes artwork with whatever image
loader is available). The output regions are in sRGB OKLab; True Match stays faithful to the
cover, Vibrant boosts chroma, True Whites & Blacks keeps pure white/black exact, and Lumn uses
the exact two selected colours in a 60/40 ring.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Iterable, List, Optional, Sequence, Tuple

from .color import OKLab, RGB, _clamp, hex_rgb, hue_gap, smoothstep


@dataclass
class Region:
    lab: OKLab
    share: float
    is_white: bool = False

    @property
    def color(self) -> RGB:
        return self.lab.srgb


def _round_half_up(x: float) -> int:
    return int(math.floor(x + 0.5)) if x >= 0 else int(math.ceil(x - 0.5))


def analyse_pixels(width: int, height: int, rgb: Sequence[int],
                   alpha: Optional[Sequence[int]] = None) -> List[Region]:
    """Cluster a tightly packed RGB buffer (3 bytes per pixel), optionally with an alpha byte per
    pixel.

    Mirrors ``Palette.analyse``: pixels go into 32x32x32 OKLab micro-cells weighted by their
    alpha (nearly transparent ones are skipped), then deterministic weighted k-means++ (k <= 24,
    14 iterations) produces colour regions, largest first.
    """
    if width <= 0 or height <= 0:
        return []
    expected = width * height * 3
    if len(rgb) < expected:
        return []
    if alpha is not None and len(alpha) < width * height:
        alpha = None

    bins = 32
    sums = [[0.0, 0.0, 0.0] for _ in range(bins * bins * bins)]
    weights = [0.0] * (bins * bins * bins)
    occupied: List[int] = []

    # Local bindings keep the 640x640 hot loop as fast as pure Python allows.
    from_srgb = OKLab.from_srgb
    for i in range(width * height):
        weight = 1.0
        if alpha is not None:
            weight = alpha[i] / 255.0
            if weight <= 0.05:
                continue
        off = i * 3
        r = rgb[off] / 255.0
        g = rgb[off + 1] / 255.0
        b = rgb[off + 2] / 255.0
        lab = from_srgb((r, g, b))
        if not (math.isfinite(lab.L) and math.isfinite(lab.A) and math.isfinite(lab.B)):
            continue
        ql = min(max(int(lab.L / 1.05 * bins), 0), bins - 1)
        qa = min(max(int((lab.A + 0.45) / 0.90 * bins), 0), bins - 1)
        qb = min(max(int((lab.B + 0.45) / 0.90 * bins), 0), bins - 1)
        key = (ql << 10) | (qa << 5) | qb
        if weights[key] == 0.0:
            occupied.append(key)
        s = sums[key]
        s[0] += lab.L * weight
        s[1] += lab.A * weight
        s[2] += lab.B * weight
        weights[key] += weight

    if not occupied:
        return []
    points: List[Tuple[OKLab, float]] = []
    total = 0.0
    mean = [0.0, 0.0, 0.0]
    for key in occupied:
        w = weights[key]
        m = sums[key]
        points.append((OKLab(m[0] / w, m[1] / w, m[2] / w), w))
        mean[0] += m[0]
        mean[1] += m[1]
        mean[2] += m[2]
        total += w
    if total <= 16:
        return []
    mean = [v / total for v in mean]

    # Deterministic k-means++ seeding (k = 24) keeps small vivid highlights and subtle shades.
    k = min(24, len(points))
    centres: List[OKLab] = [OKLab(mean[0], mean[1], mean[2])]
    nearest = [lab.distance(centres[0]) for lab, _ in points]
    while len(centres) < k:
        best = 0
        best_score = -1.0
        for i, (lab, w) in enumerate(points):
            score = nearest[i] * nearest[i] * w
            if score > best_score:
                best_score = score
                best = i
        if best_score <= 1e-6:
            break
        chosen = points[best][0]
        centres.append(chosen)
        for i, (lab, _) in enumerate(points):
            d = lab.distance(chosen)
            if d < nearest[i]:
                nearest[i] = d

    assign = [0] * len(points)
    for _ in range(14):
        sums_c = [[0.0, 0.0, 0.0] for _ in centres]
        weights_c = [0.0] * len(centres)
        for i, (p, w) in enumerate(points):
            bi = 0
            bd = float("inf")
            for j, c in enumerate(centres):
                d = p.distance(c)
                if d < bd:
                    bd = d
                    bi = j
            assign[i] = bi
            sc = sums_c[bi]
            sc[0] += p.L * w
            sc[1] += p.A * w
            sc[2] += p.B * w
            weights_c[bi] += w
        for j, c in enumerate(centres):
            if weights_c[j] > 0:
                sc = sums_c[j]
                centres[j] = OKLab(sc[0] / weights_c[j], sc[1] / weights_c[j], sc[2] / weights_c[j])

    shares = [0.0] * len(centres)
    for i, (_, w) in enumerate(points):
        shares[assign[i]] += w
    regions = [Region(centres[j], shares[j] / total)
               for j in range(len(centres)) if shares[j] > 0]
    regions.sort(key=lambda r: r.share, reverse=True)
    return regions


def _shape_true_match(picked: List[Region], chromatic_share: float,
                      dominant_chromatic: Optional[Region]) -> List[Region]:
    working = [Region(r.lab, r.share, r.is_white) for r in picked]
    # Keep large black/white borders from washing out the rim when the cover has colour.
    if chromatic_share >= 0.04:
        neutral_share = 1.0 - chromatic_share
        if neutral_share > 0.25:
            neutral_scale = 0.20 / neutral_share
            color_scale = 0.80 / chromatic_share
            for r in working:
                r.share *= neutral_scale if r.lab.chroma < 0.035 else color_scale
    total = max(sum(r.share for r in working), 1e-6)
    working = sort_around_hue_wheel(working)

    out: List[Region] = []
    for region in working:
        share = region.share / total
        c = region.lab
        is_white = c.L >= 0.80 and c.chroma < 0.045
        if c.chroma < 0.035:
            if dominant_chromatic is not None and chromatic_share >= 0.04:
                h = dominant_chromatic.lab.hue
                if c.L < 0.35:
                    L = max(0.22, min(0.34, 0.18 + c.L * 0.42))
                    C = min(OKLab.max_chroma(L, h), max(c.chroma, 0.045))
                    color = OKLab.lch(L, C, h).gamut_mapped()
                else:
                    L = min(0.52, max(0.32, c.L * 0.56))
                    C = min(OKLab.max_chroma(L, h), max(c.chroma, 0.055))
                    color = OKLab.lch(L, C, h).gamut_mapped()
            else:
                # Truly monochrome artwork: clean cool slate instead of stark white glare.
                L = max(0.26, min(0.56, 0.22 + c.L * 0.38))
                color = OKLab.lch(L, max(c.chroma, 0.035), 4.25).gamut_mapped()
        else:
            h = c.hue
            L = c.L
            if L < 0.30:
                L = 0.24 + (L / 0.30) * 0.10
            if L > 0.78:
                L = 0.78 - (L - 0.78) * 0.40
            room = OKLab.max_chroma(L, h)
            C = min(room, max(c.chroma * 1.12, c.chroma))
            color = OKLab.lch(L, C, h).gamut_mapped()
        out.append(Region(color, share, is_white))
    return out


def _shape_true_neutrals(picked: List[Region], chromatic_share: float,
                         dominant_chromatic: Optional[Region]) -> List[Region]:
    """Faithful album colours, with near-white and near-black snapped to exact white/black."""
    working = [Region(r.lab, r.share, r.is_white) for r in picked]
    if chromatic_share >= 0.04:
        neutral_share = 1.0 - chromatic_share
        if neutral_share > 0.25:
            neutral_scale = 0.20 / neutral_share
            color_scale = 0.80 / chromatic_share
            for r in working:
                r.share *= neutral_scale if r.lab.chroma < 0.035 else color_scale
    total = max(sum(r.share for r in working), 1e-6)
    working = sort_around_hue_wheel(working)

    out: List[Region] = []
    for region in working:
        share = region.share / total
        c = region.lab
        is_white = c.L >= 0.80 and c.chroma < 0.045
        if c.L >= 0.92 and c.chroma <= 0.03:
            out.append(Region(OKLab(1.0, 0.0, 0.0), share, True))
            continue
        if c.L <= 0.08 and c.chroma <= 0.03:
            out.append(Region(OKLab(0.0, 0.0, 0.0), share, False))
            continue
        if c.chroma < 0.035:
            if dominant_chromatic is not None and chromatic_share >= 0.04:
                h = dominant_chromatic.lab.hue
                if c.L < 0.35:
                    L = max(0.22, min(0.34, 0.18 + c.L * 0.42))
                    C = min(OKLab.max_chroma(L, h), max(c.chroma, 0.045))
                    color = OKLab.lch(L, C, h).gamut_mapped()
                else:
                    L = min(0.52, max(0.32, c.L * 0.56))
                    C = min(OKLab.max_chroma(L, h), max(c.chroma, 0.055))
                    color = OKLab.lch(L, C, h).gamut_mapped()
            else:
                L = max(0.26, min(0.56, 0.22 + c.L * 0.38))
                color = OKLab.lch(L, max(c.chroma, 0.035), 4.25).gamut_mapped()
        else:
            h = c.hue
            L = c.L
            if L < 0.30:
                L = 0.24 + (L / 0.30) * 0.10
            if L > 0.78:
                L = 0.78 - (L - 0.78) * 0.40
            room = OKLab.max_chroma(L, h)
            C = min(room, max(c.chroma * 1.12, c.chroma))
            color = OKLab.lch(L, C, h).gamut_mapped()
        out.append(Region(color, share, is_white))
    return out


def _shape_vibrant(picked: List[Region], chromatic: List[Region],
                   chromatic_share: float) -> List[Region]:
    if chromatic_share >= 0.025 and chromatic:
        working = [Region(r.lab, r.share, False) for r in chromatic]
    else:
        # Monochrome cover: luminous moonlight-indigo tones.
        working = []
        for r in picked:
            L = max(0.42, min(0.68, 0.34 + r.lab.L * 0.38))
            hue = 4.55 if r.lab.L < 0.45 else 3.95
            C = min(OKLab.max_chroma(L, hue), 0.14)
            working.append(Region(OKLab.lch(L, C, hue).gamut_mapped(), r.share, False))

    working = [Region(r.lab, max(r.share, 1e-4) ** 0.65, False) for r in working]
    raw_total = max(sum(r.share for r in working), 1e-6)
    working = [Region(r.lab, r.share / raw_total, False) for r in working]
    working = sort_around_hue_wheel(working)

    shaped: List[Region] = []
    for region in working:
        c = region.lab
        if chromatic_share < 0.025:
            shaped.append(region)
            continue
        h = c.hue
        cusp = cusp_lightness(h)
        L = min(max(cusp + (c.L - cusp) * 0.22, 0.38), 0.78)
        room = OKLab.max_chroma(L, h)
        vivid = smoothstep(0.025, 0.12, c.chroma)
        C = min(room, max(c.chroma * 1.9, room * (0.72 + 0.26 * vivid)))
        shaped.append(Region(OKLab.lch(L, C, h).gamut_mapped(), region.share, False))

    if len(shaped) == 1:
        only = shaped[0]
        h2 = only.lab.hue + 0.32
        L2 = min(max(cusp_lightness(h2), 0.42), 0.78)
        C2 = OKLab.max_chroma(L2, h2) * 0.92
        shaped = [
            Region(only.lab, 0.68, False),
            Region(OKLab.lch(L2, C2, h2).gamut_mapped(), 0.32, False),
        ]
    return shaped


def lights(regions: List[Region], style: str = "vibrant") -> List[Region]:
    """Merge nearby colour families and shape them for ``trueMatch`` or ``vibrant``."""
    families: List[Region] = []
    for region in sorted(regions, key=lambda r: r.share, reverse=True):
        if region.share <= 0:
            continue
        found = -1
        for i, family in enumerate(families):
            if family.lab.chroma < 0.032 or region.lab.chroma < 0.032:
                if (family.lab.chroma < 0.032 and region.lab.chroma < 0.032
                        and abs(family.lab.L - region.lab.L) < 0.14):
                    found = i
                    break
            elif (hue_gap(family.lab.hue, region.lab.hue) < 0.22
                  and abs(family.lab.L - region.lab.L) < 0.22):
                found = i
                break
        if found >= 0:
            f = families[found]
            share = f.share + region.share
            f.lab = f.lab.mix(region.lab, region.share / share)
            f.share = share
        else:
            families.append(Region(region.lab, region.share, region.is_white))
    families.sort(key=lambda r: r.share, reverse=True)
    if not families:
        return []

    picked = [families[0]]
    for family in families[1:]:
        if len(picked) < 12 and family.share >= 0.004:
            picked.append(family)
        else:
            bi = 0
            bd = float("inf")
            for i, p in enumerate(picked):
                d = p.lab.distance(family.lab)
                if d < bd:
                    bd = d
                    bi = i
            picked[bi].share += family.share

    chromatic = [r for r in picked if r.lab.chroma >= 0.035]
    chromatic_share = sum(r.share for r in chromatic)
    dominant = max(chromatic, key=lambda r: r.share) if chromatic else None
    if style == "vibrant":
        return _shape_vibrant(picked, chromatic, chromatic_share)
    if style == "trueNeutrals":
        return _shape_true_neutrals(picked, chromatic_share, dominant)
    return _shape_true_match(picked, chromatic_share, dominant)


def sort_around_hue_wheel(regions: List[Region]) -> List[Region]:
    if not regions:
        return regions
    main = max(regions, key=lambda r: r.share)
    rest = [r for r in regions if r is not main]
    rest.sort(key=lambda r: _angle(main.lab.hue, r.lab.hue))
    return [main] + rest


def _angle(a: float, b: float) -> float:
    d = b - a
    while d < 0:
        d += 2 * math.pi
    return d


def accent_palette(regions: List[Region], enabled: bool) -> List[Region]:
    """Use the cover's accent colours when whites dominate (Mac/Windows white-cover option)."""
    if not enabled:
        return regions
    white_share = sum(r.share for r in regions if r.is_white)
    if white_share < 0.5:
        return regions
    accents = [r for r in regions if not r.is_white and r.lab.chroma >= 0.05]
    total = sum(r.share for r in accents)
    if total < 0.01:
        return regions
    return [Region(r.lab, r.share / total, False) for r in accents]


def ring(regions: List[Region], count: int) -> List[OKLab]:
    """Render each region over its share of the rim with short perceptual boundary blends."""
    if not regions:
        return []
    if len(regions) == 1:
        c = regions[0].lab.gamut_mapped()
        return [c for _ in range(count)]
    segments = []
    start = 0.0
    for r in regions:
        segments.append((start, start + r.share))
        start += r.share
    first = regions[0]
    out: List[OKLab] = []
    for sample in range(count):
        x = (sample / count + first.share * 0.5) % 1.0
        idx = len(regions) - 1
        for i, (_, end) in enumerate(segments):
            if x < end:
                idx = i
                break
        nxt = (idx + 1) % len(regions)
        prev = (idx + len(regions) - 1) % len(regions)
        region = regions[idx]
        inset = min(0.042, min(region.share, regions[prev].share) * 0.32)
        outset = min(0.042, min(region.share, regions[nxt].share) * 0.32)
        from_start = x - segments[idx][0]
        to_end = segments[idx][1] - x
        if from_start < inset and inset > 0:
            out.append(regions[prev].lab.mix(region.lab, smoothstep(-inset, inset, from_start)).gamut_mapped())
        elif to_end < outset and outset > 0:
            out.append(region.lab.mix(regions[nxt].lab, smoothstep(-outset, outset, -to_end)).gamut_mapped())
        else:
            out.append(region.lab.gamut_mapped())
    return out


def cusp_lightness(h: float) -> float:
    best, best_c = 0.7, 0.0
    L = 0.32
    while L <= 0.97 + 1e-9:
        c = OKLab.max_chroma(L, h)
        if c > best_c:
            best_c, best = c, L
        L += 0.02
    return best


def blendable(colours: Iterable[RGB], style: str = "trueMatch") -> List[RGB]:
    """Make a preset/custom gradient rim-ready without reordering it."""
    labs: List[OKLab] = []
    for c in colours:
        lab = OKLab.from_srgb(c)
        if lab.L >= 0.97 and lab.chroma <= 0.012:
            labs.append(OKLab(1.0, 0.0, 0.0))
            continue
        if lab.L <= 0.03 and lab.chroma <= 0.012:
            labs.append(OKLab(0.0, 0.0, 0.0))
            continue
        if style != "vibrant":
            labs.append(lab.gamut_mapped())
            continue
        if lab.chroma < 0.035:
            L = max(0.48, min(0.68, lab.L * 0.68))
            labs.append(OKLab.lch(L, 0.14, 4.18).gamut_mapped())
            continue
        h = lab.hue
        cusp = cusp_lightness(h)
        L = min(max(cusp + (lab.L - cusp) * 0.32, 0.38), 0.78)
        room = OKLab.max_chroma(L, h)
        labs.append(OKLab.lch(L, min(room, max(lab.chroma * 1.4, room * 0.90)), h).gamut_mapped())
    if len(labs) <= 1:
        return [r.srgb for r in labs]
    out: List[OKLab] = []
    for i, c in enumerate(labs):
        out.append(c)
        nxt = labs[(i + 1) % len(labs)]
        muddy = hue_gap(c.hue, nxt.hue) > 1.6 and c.chroma > 0.05 and nxt.chroma > 0.05
        if muddy and len(out) + (len(labs) - i - 1) + 1 <= 12:
            out.append(c.mix(nxt, 0.5).gamut_mapped())
    return [r.srgb for r in out]


def glowing(colour: RGB, style: str = "trueMatch") -> RGB:
    """A user-picked colour lifted just enough to read as light. Pure white/black stay exact."""
    c = OKLab.from_srgb(colour)
    if c.L >= 0.97 and c.chroma <= 0.012:
        return (1.0, 1.0, 1.0)
    if c.L <= 0.03 and c.chroma <= 0.012:
        return (0.0, 0.0, 0.0)
    min_l = 0.36 if style == "vibrant" else 0.26
    if c.L >= min_l and style == "trueMatch":
        return c.gamut_mapped().srgb
    L = max(c.L, min_l)
    if style == "vibrant" and c.chroma >= 0.03:
        room = OKLab.max_chroma(L, c.hue)
        C = min(room, max(c.chroma * 1.3, room * 0.75))
        return OKLab.lch(L, C, c.hue).gamut_mapped().srgb
    return OKLab.lch(L, c.chroma, c.hue).gamut_mapped().srgb


def fallback_palette() -> List[RGB]:
    return [hex_rgb(0x7F5AF0), hex_rgb(0x2CB1FF), hex_rgb(0xFF6AD5)]


def extract_both_pixels(width: int, height: int, rgb: Sequence[int],
                        alpha: Optional[Sequence[int]] = None) -> Tuple[List[Region], List[Region], List[Region]]:
    analysed = analyse_pixels(width, height, rgb, alpha)
    return (lights(analysed, "trueMatch"),
            lights(analysed, "vibrant"),
            lights(analysed, "trueNeutrals"))
