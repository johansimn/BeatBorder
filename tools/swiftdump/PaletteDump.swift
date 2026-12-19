import AppKit
import ImageIO
import UniformTypeIdentifiers

// Album palettes: Palette.analyse on the exact RGBA bytes saved as covers/*.png (sRGB, straight
// alpha), then lights(from:style:) for every colour style, the white-cover accent palette and the
// 256-stop rings. Written to palette.json.

private struct Cover {
    let name: String
    let width: Int, height: Int
    var rgba: [UInt8]
}

private func cgImage(_ c: Cover) -> CGImage {
    let provider = CGDataProvider(data: Data(c.rgba) as CFData)!
    return CGImage(width: c.width, height: c.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: c.width * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func writePNG(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    precondition(CGImageDestinationFinalize(dest))
}

private func synthetic(_ name: String, _ w: Int, _ h: Int, _ pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> Cover {
    var px = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let (r, g, b, a) = pixel(x, y)
            let o = (y * w + x) * 4
            px[o] = r; px[o + 1] = g; px[o + 2] = b; px[o + 3] = a
        }
    }
    return Cover(name: name, width: w, height: h, rgba: px)
}

private func hex(_ v: UInt32) -> (UInt8, UInt8, UInt8, UInt8) {
    (UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255), 255)
}

/// The real album art, scaled to 200 px in 8-bit sRGB (small enough to commit, below the 640 px
/// limit so Palette.analyse samples it 1:1).
private func albumCover(_ path: String) -> Cover {
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let w = 200, h = 200
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    for i in 0..<(w * h) { px[i * 4 + 3] = 255 }
    return Cover(name: "album", width: w, height: h, rgba: px)
}

private func region(_ r: Palette.Region) -> J { .a([.f(r.lab.L), .f(r.lab.a), .f(r.lab.b), .f(r.share), .b(r.isWhite)]) }
/// Rings at 1e-6 (the Dart test's ring tolerance is 5e-6), to keep the fixtures small.
private func ring(_ labs: [OKLab]) -> J {
    func r(_ x: Float) -> J { .d((Double(x) * 1e6).rounded() / 1e6) }
    return .a(labs.map { .a([r($0.L), r($0.a), r($0.b)]) })
}

@MainActor
func dumpPalette(_ dir: URL, albumPath: String) {
    let coversDir = dir.appendingPathComponent("covers", isDirectory: true)
    try? FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true)
    var covers: [Cover] = [albumCover(albumPath)]
    covers.append(synthetic("twoColour", 96, 96) { x, _ in x < 58 ? hex(0xD7263D) : hex(0x1B98E0) })
    covers.append(synthetic("blackWhite", 96, 96) { _, y in y < 44 ? hex(0x0A0A0A) : (y < 52 ? hex(0x808080) : hex(0xF5F5F5)) })
    covers.append(synthetic("whiteAccent", 128, 128) { x, y in
        if x >= 20 && x < 44 && y >= 20 && y < 44 { return hex(0xFF7A00) }
        if x >= 90 && x < 102 && y >= 80 && y < 92 { return hex(0x00A6A6) }
        return hex(0xFBFBF8)
    })
    covers.append(synthetic("manyColours", 128, 128) { x, y in
        let k = Double((x / 16) + (y / 16) * 8)
        let shade = Double(x % 16 + y % 16) / 60
        func ch(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v * (0.75 + shade)).rounded()))) }
        return (ch(128 + 120 * sin(k * 0.7)), ch(128 + 120 * sin(k * 1.3 + 2)), ch(128 + 120 * sin(k * 2.1 + 4)), 255)
    })
    covers.append(synthetic("greyscale", 64, 64) { x, y in
        let v = UInt8((Double(x + y) / 126 * 255).rounded())
        return (v, v, v, 255)
    })
    covers.append(synthetic("singleHue", 64, 64) { x, y in
        let t = Double(x + 2 * y) / 189
        return (UInt8((30 + 60 * t).rounded()), UInt8((90 + 120 * t).rounded()), UInt8((40 + 70 * t).rounded()), 255)
    })
    covers.append(synthetic("alphaBadge", 64, 64) { x, y in
        let dx = Double(x) + 0.5 - 32, dy = Double(y) + 0.5 - 32
        let r = (dx * dx + dy * dy).squareRoot()
        let a = max(0, min(1, (24 - r) / 2 + 0.5))
        if r < 7 { return (0xFF, 0xD0, 0x00, 255) }
        return (0x7B, 0x2F, 0xFF, UInt8((a * 255).rounded()))
    })

    var out: [J] = []
    for cover in covers {
        let cg = cgImage(cover)
        writePNG(cg, to: coversDir.appendingPathComponent(cover.name + ".png"))
        let image = NSImage(cgImage: cg, size: NSSize(width: cover.width, height: cover.height))
        let regions = Palette.analyse(image)
        var styles: [(String, J)] = []
        for style in ColorStyle.allCases {
            let lights = Palette.lights(from: regions, style: style)
            let accent = Palette.accentPalette(for: lights, enabled: true)
            styles.append((style.rawValue, .o([
                ("lights", .a(lights.map(region))),
                ("accent", .a(accent.map(region))),
                ("ring", ring(Palette.ring(lights, count: LightEngine.lutSize))),
                ("accentRing", accent == lights ? .null : ring(Palette.ring(accent, count: LightEngine.lutSize))),
            ])))
        }
        // extract(from:) and extractBoth(from:) are analyse + lights; check them once.
        let both = Palette.extractBoth(from: image)
        precondition(both.vibrant == Palette.lights(from: regions, style: .vibrant))
        precondition(Palette.extract(from: image, style: .trueMatch) == Palette.lights(from: regions, style: .trueMatch))
        out.append(.o([("name", .s(cover.name)), ("width", .i(cover.width)), ("height", .i(cover.height)),
                       ("regions", .a(regions.map(region))), ("styles", .o(styles))]))
    }
    J.a(out).write(to: dir.appendingPathComponent("palette.json"), breakDepth: 3)
}
