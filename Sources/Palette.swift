import AppKit
import simd

/// Turns album art into the light around the screen.
///
/// Extracts wide-gamut Display P3 pixels at dense/native resolution into perceptual OKLab micro-cells
/// so subtle color nuances and small vibrant accents survive, then shapes them for either
/// `ColorStyle.trueMatch` (faithful album colors), `ColorStyle.vibrant` (high-chroma P3 boost), or
/// `ColorStyle.trueNeutrals` (faithful colors with pure white and true black preserved exactly),
/// all free of milky white washout.
enum Palette {
    struct Region: Equatable {
        var lab: OKLab
        var share: Float
        var isWhite = false

        var color: NSColor { lab.nsColor }
    }

    static func extract(from image: NSImage, style: ColorStyle = .vibrant) -> [Region] {
        let analysed = analyse(image)
        return lights(from: analysed, style: style)
    }

    /// Analyses the artwork once and produces all three palettes so toggling Color Style updates
    /// instantaneously.
    static func extractBoth(from image: NSImage) -> (trueMatch: [Region], vibrant: [Region], trueNeutrals: [Region]) {
        let analysed = analyse(image)
        return (lights(from: analysed, style: .trueMatch),
                lights(from: analysed, style: .vibrant),
                lights(from: analysed, style: .trueNeutrals))
    }

    // MARK: Dense wide-gamut clustering

    private struct CellAccumulator {
        var sum = SIMD3<Float>.zero
        var weight: Float = 0
    }

    /// The cover's colour regions (deterministic weighted k-means in wide-gamut Display P3 OKLab),
    /// largest first. Samples every native pixel up to 640×640 (or 512 px max side for larger art)
    /// in 32-bit float `extendedLinearDisplayP3` so no P3 hues or nuances are clipped or dropped.
    static func analyse(_ image: NSImage) -> [Region] {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let srcW = max(cg.width, 1), srcH = max(cg.height, 1)
        let maxSrc = max(srcW, srcH)
        let width: Int
        let height: Int
        if maxSrc <= 640 {
            width = srcW
            height = srcH
        } else {
            let scale = 512.0 / Double(maxSrc)
            width = max(1, Int((Double(srcW) * scale).rounded()))
            height = max(1, Int((Double(srcH) * scale).rounded()))
        }

        let count = width * height
        var px = [Float](repeating: 0, count: count * 4)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue
            | CGImageByteOrderInfo.order32Host.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
              let ctx = CGContext(data: &px, width: width, height: height, bitsPerComponent: 32,
                                  bytesPerRow: width * 16, space: space, bitmapInfo: bitmapInfo) else { return [] }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Accumulate every pixel into a 32×32×32 perceptual OKLab micro-cell table preserving exact
        // weighted sums per cell (~0.03 OKLab step, zero quantization bias inside each cell).
        let bins = 32
        var grid = [CellAccumulator](repeating: CellAccumulator(), count: bins * bins * bins)
        var occupied: [Int] = []
        occupied.reserveCapacity(4096)

        px.withUnsafeBufferPointer { buf in
            for idx in 0..<count {
                let off = idx * 4
                let a = buf[off + 3]
                guard a > 0.05 else { continue }
                let invA = 1 / a
                let c = SIMD3(buf[off] * invA, buf[off + 1] * invA, buf[off + 2] * invA)
                let lab = OKLab(linearP3: c)
                guard lab.L.isFinite, lab.a.isFinite, lab.b.isFinite else { continue }
                let qL = min(max(Int(lab.L / 1.05 * Float(bins)), 0), bins - 1)
                let qA = min(max(Int((lab.a + 0.45) / 0.90 * Float(bins)), 0), bins - 1)
                let qB = min(max(Int((lab.b + 0.45) / 0.90 * Float(bins)), 0), bins - 1)
                let key = (qL << 10) | (qA << 5) | qB
                if grid[key].weight == 0 { occupied.append(key) }
                grid[key].sum += SIMD3(lab.L, lab.a, lab.b) * a
                grid[key].weight += a
            }
        }

        guard !occupied.isEmpty else { return [] }
        var points: [(OKLab, Float)] = []
        points.reserveCapacity(occupied.count)
        var total: Float = 0
        var mean = SIMD3<Float>.zero
        for key in occupied {
            let cell = grid[key]
            let m = cell.sum / cell.weight
            points.append((OKLab(L: m.x, a: m.y, b: m.z), cell.weight))
            mean += cell.sum
            total += cell.weight
        }
        guard total > 16 else { return [] }
        mean /= total

        // Deterministic k-means++ seeding (k = 24) preserves small vibrant highlights & subtle shades.
        let k = min(24, points.count)
        var centres: [OKLab] = [OKLab(L: mean.x, a: mean.y, b: mean.z)]
        var nearest = points.map { $0.0.distance(centres[0]) }
        while centres.count < k {
            var best = 0
            var bestScore: Float = -1
            for i in points.indices {
                let s = nearest[i] * nearest[i] * points[i].1
                if s > bestScore { bestScore = s; best = i }
            }
            guard bestScore > 1e-6 else { break }
            let chosen = points[best].0
            centres.append(chosen)
            for i in points.indices { nearest[i] = min(nearest[i], points[i].0.distance(chosen)) }
        }

        var assign = [Int](repeating: 0, count: points.count)
        for _ in 0..<14 {
            var sums = [SIMD3<Float>](repeating: .zero, count: centres.count)
            var weights = [Float](repeating: 0, count: centres.count)
            for (i, (p, w)) in points.enumerated() {
                var bi = 0
                var bd = Float.infinity
                for (j, c) in centres.enumerated() {
                    let d = p.distance(c)
                    if d < bd { bd = d; bi = j }
                }
                assign[i] = bi
                sums[bi] += SIMD3(p.L, p.a, p.b) * w
                weights[bi] += w
            }
            for j in centres.indices where weights[j] > 0 {
                let m = sums[j] / weights[j]
                centres[j] = OKLab(L: m.x, a: m.y, b: m.z)
            }
        }

        var shares = [Float](repeating: 0, count: centres.count)
        for (i, (_, w)) in points.enumerated() { shares[assign[i]] += w }
        return centres.indices
            .filter { shares[$0] > 0 }
            .map { Region(lab: centres[$0], share: shares[$0] / total) }
            .sorted { $0.share > $1.share }
    }

    // MARK: Choosing and shaping light colors

    static func lights(from regions: [Region], style: ColorStyle = .vibrant) -> [Region] {
        var families: [Region] = []
        for region in regions.sorted(by: { $0.share > $1.share }) where region.share > 0 {
            if let i = families.firstIndex(where: { family in
                if family.lab.chroma < 0.032 || region.lab.chroma < 0.032 {
                    return family.lab.chroma < 0.032 && region.lab.chroma < 0.032
                        && abs(family.lab.L - region.lab.L) < 0.14
                }
                // Merge only very close hues (~12 deg) so nuanced warm/cool shades remain distinct.
                return hueGap(family.lab.hue, region.lab.hue) < 0.22
                    && abs(family.lab.L - region.lab.L) < 0.22
            }) {
                let share = families[i].share + region.share
                families[i].lab = families[i].lab.mix(region.lab, region.share / share)
                families[i].share = share
            } else {
                families.append(region)
            }
        }
        families.sort { $0.share > $1.share }
        guard let main = families.first else { return [] }

        var picked = [main]
        for family in families.dropFirst() {
            if picked.count < 12, family.share >= 0.004 {
                picked.append(family)
            } else if let i = picked.indices.min(by: { picked[$0].lab.distance(family.lab) < picked[$1].lab.distance(family.lab) }) {
                picked[i].share += family.share
            }
        }

        let chromatic = picked.filter { $0.lab.chroma >= 0.035 }
        let chromaticShare = chromatic.reduce(Float(0)) { $0 + $1.share }
        let dominantChromatic = chromatic.max(by: { $0.share < $1.share })

        if style == .vibrant {
            return shapeVibrant(picked: picked, chromatic: chromatic, chromaticShare: chromaticShare)
        }
        if style == .trueNeutrals {
            return shapeTrueNeutrals(picked: picked, chromaticShare: chromaticShare, dominantChromatic: dominantChromatic)
        }
        return shapeTrueMatch(picked: picked, chromaticShare: chromaticShare, dominantChromatic: dominantChromatic)
    }

    private static func shapeTrueMatch(picked: [Region], chromaticShare: Float, dominantChromatic: Region?) -> [Region] {
        var working = picked
        // Prevent large black/white borders from washing out the rim when the cover has color.
        if chromaticShare >= 0.04 {
            let neutralShare = 1 - chromaticShare
            if neutralShare > 0.25 {
                let neutralScale: Float = 0.20 / neutralShare
                let colorScale: Float = 0.80 / chromaticShare
                for i in working.indices {
                    working[i].share *= working[i].lab.chroma < 0.035 ? neutralScale : colorScale
                }
            }
        }

        let total = max(working.reduce(Float(0)) { $0 + $1.share }, 1e-6)
        working = sortAroundHueWheel(working)

        return working.map { region in
            let share = region.share / total
            let c = region.lab
            let isWhite = c.L >= 0.80 && c.chroma < 0.045
            return Region(lab: shapeFaithful(c, dominantChromatic: dominantChromatic, chromaticShare: chromaticShare),
                          share: share, isWhite: isWhite)
        }
    }

    /// True Match's faithful shaping for one region: neutral borders are tinted toward the cover's
    /// dominant hue and chromatic regions keep their hue without pastel washout.
    private static func shapeFaithful(_ c: OKLab, dominantChromatic: Region?, chromaticShare: Float) -> OKLab {
        if c.chroma < 0.035 {
            // Keep neutral borders tinted in the cover's dominant hue so effects avoid chalky white haze.
            if let tint = dominantChromatic, chromaticShare >= 0.04 {
                let h = tint.lab.hue
                if c.L < 0.35 {
                    let L = max(0.22, min(0.34, 0.18 + c.L * 0.42))
                    let C = min(OKLab.maxChroma(L: L, h: h, gamut: .displayP3), max(c.chroma, 0.045))
                    return OKLab.lch(L, C, h).gamutMapped(.displayP3)
                } else {
                    let L = min(0.52, max(0.32, c.L * 0.56))
                    let C = min(OKLab.maxChroma(L: L, h: h, gamut: .displayP3), max(c.chroma, 0.055))
                    return OKLab.lch(L, C, h).gamutMapped(.displayP3)
                }
            } else {
                // Truly monochrome artwork: clean cool slate instead of stark white glare.
                let L = max(0.26, min(0.56, 0.22 + c.L * 0.38))
                return OKLab.lch(L, max(c.chroma, 0.035), 4.25).gamutMapped(.displayP3)
            }
        }
        // Faithful album color in Display P3: preserve hue and richness without washing out to white.
        let h = c.hue
        var L = c.L
        if L < 0.30 { L = 0.24 + (L / 0.30) * 0.10 }
        if L > 0.78 { L = 0.78 - (L - 0.78) * 0.40 }
        let room = OKLab.maxChroma(L: L, h: h, gamut: .displayP3)
        let C = min(room, max(c.chroma * 1.12, c.chroma))
        return OKLab.lch(L, C, h).gamutMapped(.displayP3)
    }

    /// True Whites & Blacks: faithful album colors, with near-white and near-black regions snapped
    /// to exact pure white / pure black instead of being tinted or lifted.
    private static func shapeTrueNeutrals(picked: [Region], chromaticShare: Float, dominantChromatic: Region?) -> [Region] {
        var working = picked
        if chromaticShare >= 0.04 {
            let neutralShare = 1 - chromaticShare
            if neutralShare > 0.25 {
                let neutralScale: Float = 0.20 / neutralShare
                let colorScale: Float = 0.80 / chromaticShare
                for i in working.indices {
                    working[i].share *= working[i].lab.chroma < 0.035 ? neutralScale : colorScale
                }
            }
        }
        let total = max(working.reduce(Float(0)) { $0 + $1.share }, 1e-6)
        working = sortAroundHueWheel(working)
        return working.map { region in
            let share = region.share / total
            let c = region.lab
            let isWhite = c.L >= 0.80 && c.chroma < 0.045
            if c.L >= 0.92 && c.chroma <= 0.03 {
                return Region(lab: OKLab(L: 1, a: 0, b: 0), share: share, isWhite: true)
            }
            if c.L <= 0.08 && c.chroma <= 0.03 {
                return Region(lab: OKLab(L: 0, a: 0, b: 0), share: share, isWhite: false)
            }
            return Region(lab: shapeFaithful(c, dominantChromatic: dominantChromatic, chromaticShare: chromaticShare),
                          share: share, isWhite: isWhite)
        }
    }

    private static func shapeVibrant(picked: [Region], chromatic: [Region], chromaticShare: Float) -> [Region] {
        var working: [Region]
        if chromaticShare >= 0.025, !chromatic.isEmpty {
            // Drop neutral black/grey/white regions so the border bursts with the cover's real hues.
            working = chromatic
        } else {
            // Purely monochrome cover in Vibrant mode: sleek luminous moonlight-indigo tones.
            working = picked.map { r in
                let L = max(0.42, min(0.68, 0.34 + r.lab.L * 0.38))
                let hue: Float = r.lab.L < 0.45 ? 4.55 : 3.95   // deep violet-indigo / ice cyan-blue
                let C = min(OKLab.maxChroma(L: L, h: hue, gamut: .displayP3), 0.14)
                return Region(lab: OKLab.lch(L, C, hue).gamutMapped(.displayP3), share: r.share, isWhite: false)
            }
        }

        // Sub-linear share compression gives vibrant accent details generous presence on the rim.
        working = working.map { Region(lab: $0.lab, share: powf(max($0.share, 1e-4), 0.65), isWhite: false) }
        let rawTotal = max(working.reduce(Float(0)) { $0 + $1.share }, 1e-6)
        working = working.map { Region(lab: $0.lab, share: $0.share / rawTotal, isWhite: false) }
        working = sortAroundHueWheel(working)

        var shaped: [Region] = working.map { region in
            let c = region.lab
            if chromaticShare < 0.025 { return region }
            let h = c.hue
            let cusp = cuspLightness(h, gamut: .displayP3)
            let L = min(max(cusp + (c.L - cusp) * 0.22, 0.38), 0.78)
            let room = OKLab.maxChroma(L: L, h: h, gamut: .displayP3)
            let vivid = smoothstep(0.025, 0.12, c.chroma)
            let C = min(room, max(c.chroma * 1.9, room * (0.72 + 0.26 * vivid)))
            return Region(lab: OKLab.lch(L, C, h).gamutMapped(.displayP3), share: region.share, isWhite: false)
        }

        // Single-hue cover: add a vivid harmonic companion so the border stays dynamic & colorful.
        if shaped.count == 1, let only = shaped.first {
            let h2 = only.lab.hue + 0.32
            let cusp2 = cuspLightness(h2, gamut: .displayP3)
            let L2 = min(max(cusp2, 0.42), 0.78)
            let C2 = OKLab.maxChroma(L: L2, h: h2, gamut: .displayP3) * 0.92
            shaped = [
                Region(lab: only.lab, share: 0.68, isWhite: false),
                Region(lab: OKLab.lch(L2, C2, h2).gamutMapped(.displayP3), share: 0.32, isWhite: false),
            ]
        }
        return shaped
    }

    private static func sortAroundHueWheel(_ regions: [Region]) -> [Region] {
        guard let main = regions.max(by: { $0.share < $1.share }) else { return regions }
        let rest = regions.filter { $0 != main }.sorted {
            angle(from: main.lab.hue, to: $0.lab.hue) < angle(from: main.lab.hue, to: $1.lab.hue)
        }
        return [main] + rest
    }

    static func accentPalette(for regions: [Region], enabled: Bool) -> [Region] {
        guard enabled, regions.filter(\.isWhite).reduce(0, { $0 + $1.share }) >= 0.5 else { return regions }
        let accents = regions.filter { !$0.isWhite && $0.lab.chroma >= 0.05 }
        let total = accents.reduce(Float(0)) { $0 + $1.share }
        guard total >= 0.01 else { return regions }
        return accents.map { Region(lab: $0.lab, share: $0.share / total) }
    }

    /// Render each region over its share of the rim. Each boundary gets a short, symmetric
    /// transition sized to the smaller neighbor, leaving the center of each accent visible.
    static func ring(_ regions: [Region], count: Int) -> [OKLab] {
        guard let first = regions.first else { return [] }
        guard regions.count > 1 else { return Array(repeating: first.lab.gamutMapped(.displayP3), count: count) }
        var start: Float = 0
        let segments = regions.map { region -> (start: Float, end: Float) in
            defer { start += region.share }
            return (start, start + region.share)
        }
        return (0..<count).map { sample in
            // Start in the center of the main color, so texture wrapping falls on a steady band.
            let x = (Float(sample) / Float(count) + first.share * 0.5).truncatingRemainder(dividingBy: 1)
            let i = segments.firstIndex { x < $0.end } ?? regions.count - 1
            let next = (i + 1) % regions.count
            let previous = (i + regions.count - 1) % regions.count
            let region = regions[i]
            let inset = min(0.042, min(region.share, regions[previous].share) * 0.32)
            let outset = min(0.042, min(region.share, regions[next].share) * 0.32)
            let fromStart = x - segments[i].start
            let toEnd = segments[i].end - x
            if fromStart < inset, inset > 0 {
                return regions[previous].lab.mix(region.lab, smoothstep(-inset, inset, fromStart)).gamutMapped(.displayP3)
            }
            if toEnd < outset, outset > 0 {
                return region.lab.mix(regions[next].lab, smoothstep(-outset, outset, -toEnd)).gamutMapped(.displayP3)
            }
            return region.lab.gamutMapped(.displayP3)
        }
    }

    /// The colour as light in wide-gamut Display P3: same hue, at the lightness where the screen
    /// shows that hue most vividly without lifting dark colors into pastel white.
    static func light(_ c: OKLab, gamut: ColorGamut = .displayP3) -> OKLab {
        let h = c.hue
        let cusp = cuspLightness(h, gamut: gamut)
        let L = min(max(cusp + (c.L - cusp) * 0.22, 0.38), 0.88)
        let room = OKLab.maxChroma(L: L, h: h, gamut: gamut)
        let vivid = smoothstep(0.03, 0.14, c.chroma)
        let C = min(room, max(c.chroma * 1.85, room * (0.55 + 0.42 * vivid)))
        return OKLab.lch(L, C, h).gamutMapped(gamut)
    }

    /// The lightness at which hue h reaches its largest displayable chroma in `gamut`.
    static func cuspLightness(_ h: Float, gamut: ColorGamut = .displayP3) -> Float {
        var best: Float = 0.7, bestC: Float = 0
        var L: Float = 0.32
        while L <= 0.97 {
            let c = OKLab.maxChroma(L: L, h: h, gamut: gamut)
            if c > bestC { bestC = c; best = L }
            L += 0.02
        }
        return best
    }

    /// Exact pure white / pure black from a user pick or preset, kept unchanged in every color style.
    private static func pureNeutral(_ lab: OKLab) -> OKLab? {
        if lab.L >= 0.97 && lab.chroma <= 0.012 { return OKLab(L: 1, a: 0, b: 0) }
        if lab.L <= 0.03 && lab.chroma <= 0.012 { return OKLab(L: 0, a: 0, b: 0) }
        return nil
    }

    /// Any palette (preset, custom gradient) made rim-ready without reordering it: a perceptual
    /// in-between colour wherever two neighbours would meet in a grey RGB blend, with optional
    /// Vibrant P3 boost. Pure white and pure black are never tinted or lifted.
    static func blendable(_ colours: [NSColor], style: ColorStyle = .trueMatch) -> [NSColor] {
        let labs = colours.map { c -> OKLab in
            let lab = OKLab(nsColor: c)
            if let neutral = pureNeutral(lab) { return neutral }
            guard style == .vibrant else { return lab.gamutMapped(.displayP3) }
            if lab.chroma < 0.035 {
                // Give neutral presets (e.g. Moonlight) a sleek cool-indigo glow instead of white haze.
                let L = max(0.48, min(0.68, lab.L * 0.68))
                return OKLab.lch(L, 0.14, 4.18).gamutMapped(.displayP3)
            }
            let h = lab.hue
            let cusp = cuspLightness(h, gamut: .displayP3)
            let L = min(max(cusp + (lab.L - cusp) * 0.32, 0.38), 0.78)
            let room = OKLab.maxChroma(L: L, h: h, gamut: .displayP3)
            return OKLab.lch(L, min(room, max(lab.chroma * 1.4, room * 0.90)), h).gamutMapped(.displayP3)
        }
        guard labs.count > 1 else { return labs.map(\.nsColor) }
        var out: [OKLab] = []
        for (i, c) in labs.enumerated() {
            out.append(c)
            let next = labs[(i + 1) % labs.count]
            let muddy = hueGap(c.hue, next.hue) > 1.6 && c.chroma > 0.05 && next.chroma > 0.05
            if muddy, out.count + (labs.count - i - 1) + 1 <= 12 {
                out.append(c.mix(next, 0.5).gamutMapped(.displayP3))
            }
        }
        return out.map(\.nsColor)
    }

    /// A colour someone picked, lifted just enough to read as light without washing deep colors into pastel.
    /// Pure white and pure black stay exactly as chosen in every style.
    static func glowing(_ colour: NSColor, style: ColorStyle = .trueMatch) -> NSColor {
        let c = OKLab(nsColor: colour)
        if let neutral = pureNeutral(c) { return neutral.nsColor }
        let minL: Float = style == .vibrant ? 0.36 : 0.26
        if c.L >= minL && style == .trueMatch { return c.gamutMapped(.displayP3).nsColor }
        let L = max(c.L, minL)
        if style == .vibrant, c.chroma >= 0.03 {
            let room = OKLab.maxChroma(L: L, h: c.hue, gamut: .displayP3)
            let C = min(room, max(c.chroma * 1.3, room * 0.75))
            return OKLab.lch(L, C, c.hue).gamutMapped(.displayP3).nsColor
        }
        return OKLab.lch(L, c.chroma, c.hue).gamutMapped(.displayP3).nsColor
    }

    private static func angle(from a: Float, to b: Float) -> Float {
        var d = b - a
        while d < 0 { d += 2 * .pi }
        return d
    }

    private static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
