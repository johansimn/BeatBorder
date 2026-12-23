import AppKit
import AVFoundation
import Metal
import SwiftUI

// Offline 4K media renderer for BeatBorder. It runs the app's real Metal glow shader
// (Sources/Shader.swift) over a realistic macOS desktop scene and writes 4K stills and 4K 60/120 fps clips.
//
// Usage:
//   render4k stills <outdir>
//   render4k diagrams <outdir>
//   render4k images <outdir>
//   render4k video hero <out.mp4> [bitrateMbps] [fps]
//   render4k video modes <out.mp4> [bitrateMbps] [fps]
//   render4k video tide <out.mp4> [bitrateMbps] [fps]
//   render4k video constellation <out.mp4> [bitrateMbps] [fps]
//   render4k bench

let vw = 3840
let vh = 2160
var fps: Int32 = 60
let beatPeriod = 60.0 / 128.0

// MARK: - OKLab palette rings

struct Lab {
    var L: Float
    var a: Float
    var b: Float
}

func srgbToLinear(_ c: Float) -> Float {
    c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
}

func linearToSrgb(_ c: Float) -> Float {
    let x = max(0, min(c, 1))
    return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1.0 / 2.4) - 0.055
}

func lab(_ hex: UInt32) -> Lab {
    let r = srgbToLinear(Float((hex >> 16) & 0xFF) / 255)
    let g = srgbToLinear(Float((hex >> 8) & 0xFF) / 255)
    let b = srgbToLinear(Float(hex & 0xFF) / 255)
    let l = pow(max(0.4813873939 * r + 0.4621125371 * g + 0.0565000705 * b, 0), 1.0 / 3.0)
    let m = pow(max(0.2288225632 * r + 0.6532215125 * g + 0.1179559252 * b, 0), 1.0 / 3.0)
    let s = pow(max(0.0839493105 * r + 0.2241824719 * g + 0.6918682323 * b, 0), 1.0 / 3.0)
    return Lab(
        L: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
        a: 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
        b: 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    )
}

func mixLab(_ x: Lab, _ y: Lab, _ t: Float) -> Lab {
    Lab(L: x.L + (y.L - x.L) * t, a: x.a + (y.a - x.a) * t, b: x.b + (y.b - x.b) * t)
}

func srgb(_ lab: Lab) -> (Float, Float, Float) {
    let l = lab.L + 0.3963377774 * lab.a + 0.2158037573 * lab.b
    let m = lab.L - 0.1055613458 * lab.a - 0.0638541728 * lab.b
    let s = lab.L - 0.0894841775 * lab.a - 1.2914855480 * lab.b
    let l3 = l * l * l, m3 = m * m * m, s3 = s * s * s
    let r = 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3
    let g = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3
    let b = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
    return (linearToSrgb(r), linearToSrgb(g), linearToSrgb(b))
}

func regularRing(_ colors: [UInt32], count: Int = 256) -> [Lab] {
    let labs = colors.map(lab)
    let n = labs.count
    return (0..<count).map { i in
        let f = Float(i) / Float(count) * Float(n)
        let i0 = Int(f) % n
        let i1 = (Int(f) + 1) % n
        let x = min(max((f - Float(Int(f)) - 0.25) / 0.5, 0), 1)
        let s = x * x * (3 - 2 * x)
        return mixLab(labs[i0], labs[i1], s)
    }
}

func tideRing(_ primary: UInt32, _ secondary: UInt32, count: Int = 256) -> [Lab] {
    let p = lab(primary), s = lab(secondary)
    return (0..<count).map { i in
        let f = Float(i) / Float(count)
        let d = min(f, 1 - f)
        let x = min(max((d - 0.26) / 0.08, 0), 1)
        let t = x * x * (3 - 2 * x)
        return mixLab(p, s, t)
    }
}

func lutBytes(_ ring: [Lab]) -> [Float16] {
    var out = [Float16](repeating: 0, count: ring.count * 4)
    for (i, entry) in ring.enumerated() {
        let (r, g, b) = srgb(entry)
        out[i * 4] = Float16(r)
        out[i * 4 + 1] = Float16(g)
        out[i * 4 + 2] = Float16(b)
        out[i * 4 + 3] = 1
    }
    return out
}

func mixRing(_ a: [Lab], _ b: [Lab], _ t: Float) -> [Lab] {
    zip(a, b).map { mixLab($0, $1, t) }
}

// MARK: - Shader uniforms (matches Sources/Overlay.swift)

struct GlowUniforms {
    var size = SIMD2<Float>()
    var origin = SIMD2<Float>()
    var stripSize = SIMD2<Float>()
    var thickness: Float = 0
    var corner: Float = 0
    var intensity: Float = 0
    var phase: Float = 0
    var clock: Float = 0
    var pulse: Float = 0
    var level: Float = 0
    var travel: Float = 0
    var edr: Float = 1
    var linearOut: Float = 0
    var frameIndex: Float = 0
    var streaks: Float = 0
    var accent: Float = 0
    var quality: Float = 0
    var notch = SIMD4<Float>()
    var bands = InlineArray<24, Float>(repeating: 0)
    var drop: Float = 0
    var eqAmount: Float = 0
    var proportionalAlbumColor: Float = 0
    var mode: Float = 0
}

// MARK: - Metal compositor

final class GlowCompositor {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let background: MTLTexture
    let target: MTLTexture
    let readback: MTLTexture
    let lutTexture: MTLTexture
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw NSError(domain: "render4k", code: 1, userInfo: [NSLocalizedDescriptionKey: "Metal is not available"])
        }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: glowShaderSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "glow_vertex")
        desc.fragmentFunction = library.makeFunction(name: "glow_fragment")
        let ca = desc.colorAttachments[0]!
        ca.pixelFormat = .rgba8Unorm
        ca.isBlendingEnabled = true
        ca.rgbBlendOperation = .add
        ca.sourceRGBBlendFactor = .one
        ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
        ca.alphaBlendOperation = .add
        ca.sourceAlphaBlendFactor = .one
        ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: desc)

        let bgDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: vw, height: vh, mipmapped: false)
        bgDesc.usage = [.shaderRead]
        bgDesc.storageMode = .shared
        background = device.makeTexture(descriptor: bgDesc)!

        let targetDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: vw, height: vh, mipmapped: false)
        targetDesc.usage = [.shaderRead, .renderTarget]
        targetDesc.storageMode = .private
        target = device.makeTexture(descriptor: targetDesc)!

        let readDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: vw, height: vh, mipmapped: false)
        readDesc.usage = [.shaderRead]
        readDesc.storageMode = .shared
        readback = device.makeTexture(descriptor: readDesc)!

        let lutDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 256, height: 1, mipmapped: false)
        lutDesc.usage = .shaderRead
        lutDesc.storageMode = .shared
        lutTexture = device.makeTexture(descriptor: lutDesc)!
        precondition(MemoryLayout<GlowUniforms>.size == 208, "GlowUniforms no longer matches the shader")
    }

    func uploadBackground(_ image: CGImage) {
        var bytes = [UInt8](repeating: 0, count: vw * vh * 4)
        bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: vw, height: vh, bitsPerComponent: 8, bytesPerRow: vw * 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: vw, height: vh))
        }
        bytes.withUnsafeBytes { raw in
            background.replace(region: MTLRegionMake2D(0, 0, vw, vh), mipmapLevel: 0,
                               withBytes: raw.baseAddress!, bytesPerRow: vw * 4)
        }
    }

    func render(_ uniforms: inout GlowUniforms, lut: [Float16]) -> CGImage? {
        lut.withUnsafeBytes { raw in
            lutTexture.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0,
                               withBytes: raw.baseAddress!, bytesPerRow: 256 * 8)
        }
        guard let cmd = queue.makeCommandBuffer() else { return nil }
        if let blit = cmd.makeBlitCommandEncoder() {
            blit.copy(from: background, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: vw, height: vh, depth: 1),
                      to: target, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: pass) {
            enc.setRenderPipelineState(pipeline)
            withUnsafeBytes(of: &uniforms) { raw in
                enc.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 0)
            }
            enc.setFragmentTexture(lutTexture, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        if let blit = cmd.makeBlitCommandEncoder() {
            blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: vw, height: vh, depth: 1),
                      to: readback, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        if let error = cmd.error {
            fputs("metal error: \(error)\n", stderr)
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: vw * vh * 4)
        readback.getBytes(&bytes, bytesPerRow: vw * 4, from: MTLRegionMake2D(0, 0, vw, vh), mipmapLevel: 0)
        // Mask the physical notch over the glow, as the MacBook notch does.
        let nx0 = vw / 2 - 280, nx1 = vw / 2 + 280, nh = 66, nr = 26
        for y in 0..<nh {
            for x in nx0..<nx1 {
                var inside = true
                if y > nh - nr && (x < nx0 + nr || x > nx1 - nr) {
                    let cx = x < nx0 + nr ? nx0 + nr : nx1 - nr
                    let dx = Double(x - cx), dy = Double(y - (nh - nr))
                    if dx * dx + dy * dy > Double(nr * nr) { inside = false }
                }
                if inside {
                    let idx = (y * vw + x) * 4
                    bytes[idx] = 5
                    bytes[idx + 1] = 6
                    bytes[idx + 2] = 12
                    bytes[idx + 3] = 255
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: vw, height: vh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: vw * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}

// MARK: - Styles

enum RimMode { case neon, tide, constellation }

struct RimStyle {
    var mode: RimMode = .neon
    var paletteA: [UInt32] = [0x2B86C5, 0x7F5AF0, 0xFF3CAC, 0x2CB1FF]
    var paletteB: [UInt32]? = nil
    var tidePrimary: UInt32 = 0x7F5AF0
    var tideSecondary: UInt32 = 0x2CB1FF
    var eqAmount: Float = 0.35
    var streaks: Float = 1.0
    var pulseDepth: Float = 0.9
    var intensity: Float = 1.0
    var phaseSpeed: Double = 0.05
    var travelSpeed: Double = 0.045
    var dropStrength: Float = 0.25

    var mainRing: [Lab] {
        if mode == .tide { return tideRing(tidePrimary, tideSecondary) }
        return regularRing(paletteA)
    }
    var altRing: [Lab]? {
        paletteB.map { regularRing($0) }
    }
}

func makeUniforms(style: RimStyle, t: Double, duration: Double, trail: inout Int) -> GlowUniforms {
    let beatPhase = (t.truncatingRemainder(dividingBy: beatPeriod)) / beatPeriod
    let beatIndex = Int(floor(t / beatPeriod))
    let pulse = Float(exp(-beatPhase * 6.0)) * style.pulseDepth
    let accent: Float = (beatIndex % 2 == 1) ? Float(exp(-beatPhase * 10.0)) : 0
    let level = 0.45 + 0.15 * Float(sin(t * 0.7))
    let drop = style.dropStrength * Float(exp(-beatPhase * 2.2)) * (beatIndex % 8 == 0 ? 1 : 0)
    var eq = [Float](repeating: 0, count: 24)
    for i in 0..<24 {
        let f = Double(i) / 23.0
        let bass = max(0, 1 - f * 3.2)
        let mid = exp(-pow((f - 0.45) / 0.22, 2))
        let high = exp(-pow((f - 0.86) / 0.16, 2))
        let wave = 0.42 + 0.34 * sin(t * 3.2 + Double(i) * 0.5) + 0.24 * sin(t * 7.1 - Double(i) * 0.85)
        var v = 0.14 + 0.78 * max(0, wave) * (0.5 + 0.5 * max(bass, mid * 0.75, high * 0.65))
        v += (Double(pulse) * 0.5 + Double(accent) * 0.25) * (0.4 + 0.6 * bass)
        eq[i] = Float(min(max(v, 0), 1))
    }
    let fadeIn = min(1.0, t / 0.45)
    let fadeOut = min(1.0, max(0.0, (duration - t) / 0.45))
    let fade = Float(min(fadeIn, fadeOut))
    var u = GlowUniforms()
    u.size = SIMD2(Float(vw), Float(vh))
    u.origin = SIMD2(0, 0)
    u.stripSize = SIMD2(Float(vw), Float(vh))
    let mult: Float = style.mode == .tide ? 2.05 : (style.mode == .constellation ? 1.25 : 1.0)
    u.thickness = 176 * mult
    u.corner = 110
    u.intensity = style.intensity * fade
    u.phase = Float(t * style.phaseSpeed)
    u.clock = Float(t + 4.0)
    u.pulse = pulse
    u.level = level
    u.travel = Float((t * style.travelSpeed).truncatingRemainder(dividingBy: 1.0))
    u.edr = 1
    u.linearOut = 0
    u.frameIndex = Float(trail % 4096)
    u.streaks = style.streaks
    u.accent = accent
    u.quality = 1
    u.notch = SIMD4(Float(vw / 2 - 280), 0, 560, 66)
    for i in 0..<24 { u.bands[i] = eq[i] }
    u.drop = drop
    u.eqAmount = style.eqAmount
    u.proportionalAlbumColor = 0
    u.mode = style.mode == .tide ? 1 : (style.mode == .constellation ? 2 : 0)
    trail += 1
    return u
}

func crossfadeFactor(t: Double) -> Float {
    Float(0.5 - 0.5 * cos(2 * .pi * t / 6.0))
}

func lutFor(style: RimStyle, t: Double) -> [Float16] {
    guard let alt = style.altRing else { return lutBytes(style.mainRing) }
    return lutBytes(mixRing(style.mainRing, alt, crossfadeFactor(t: t)))
}

// MARK: - Realistic desktop scene

func desktopAsset(_ name: String, _ ext: String) -> NSImage? {
    let cwd = FileManager.default.currentDirectoryPath
    let candidates = [
        "\(cwd)/tools/render4k/assets/\(name).\(ext)",
        "\(cwd)/\(name).\(ext)",
        "\(cwd)/assets/\(name).\(ext)",
    ]
    for path in candidates {
        if let image = NSImage(contentsOfFile: path) { return image }
    }
    return nil
}

struct DesktopBackdrop {
    var title: String = "Afterglow"
    var artist: String = "Kairo & The Synths"
    var album: String = "Electric Blueprint"
    var badgeTitle: String = "Tide · 60/40 OKLab Wash"
    var badgeDetail: String = "Wide ambient wash that swells with each beat"
    var showEQ: Bool = false
    var fpsLabel: String = "4K · 60 FPS"
    var heroColors: [Color] = [Color(red: 0.35, green: 0.30, blue: 1.0), Color(red: 0.95, green: 0.30, blue: 0.65)]
}

struct RealWallpaper: View {
    var body: some View {
        ZStack {
            if let image = desktopAsset("wallpaper", "jpg") {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: CGFloat(vw), height: CGFloat(vh))
                    .clipped()
            } else {
                LinearGradient(colors: [Color(red: 0.035, green: 0.055, blue: 0.14), Color(red: 0.15, green: 0.12, blue: 0.24), Color(red: 0.03, green: 0.04, blue: 0.09)],
                               startPoint: .top, endPoint: .bottom)
            }
            // Keep the centre readable while letting the dusk wallpaper stay photographic.
            LinearGradient(colors: [Color.black.opacity(0.16), Color.clear, Color.black.opacity(0.10), Color.black.opacity(0.42)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color.clear, Color.black.opacity(0.30)], center: .center,
                           startRadius: CGFloat(vw) * 0.24, endRadius: CGFloat(vw) * 0.74)
        }
        .frame(width: CGFloat(vw), height: CGFloat(vh))
        .clipped()
    }
}

struct RealAlbumArt: View {
    let size: CGFloat
    var shadow: Bool = true

    var body: some View {
        Group {
            if let image = desktopAsset("album", "jpg") {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(colors: [Color(red: 0.25, green: 0.18, blue: 0.85), Color(red: 0.95, green: 0.30, blue: 0.60)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.045, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.045, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: max(1, size * 0.004))
        )
        .shadow(color: .black.opacity(shadow ? 0.55 : 0), radius: shadow ? size * 0.075 : 0,
                x: 0, y: shadow ? size * 0.035 : 0)
    }
}

struct DesktopMenuBar: View {
    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 30) {
                Image(systemName: "apple.logo")
                    .font(.system(size: 25, weight: .semibold))
                    .padding(.trailing, 4)
                Text("Music").fontWeight(.bold)
                Text("File")
                Text("Edit")
                Text("Song")
                Text("View")
                Text("Controls")
                Text("Window")
                Text("Help")
            }
            .padding(.leading, 40)

            Spacer()

            HStack(spacing: 26) {
                Text("Wed 16 Dec   9:41 PM")
                Image(systemName: "magnifyingglass")
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
                    .font(.system(size: 28, weight: .semibold))
            }
            .padding(.trailing, 40)
        }
        .font(.system(size: 24, weight: .medium))
        .foregroundStyle(.white.opacity(0.94))
        .frame(width: CGFloat(vw), height: 72)
        .background(Color.black.opacity(0.30))
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
        }
    }
}

struct DesktopWidget: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("WEDNESDAY")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .tracking(3.5)
                    .foregroundStyle(Color(red: 1.0, green: 0.46, blue: 0.50))
                Spacer()
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.36))
            }
            Text("16")
                .font(.system(size: 104, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .padding(.top, -6)
            HStack(spacing: 12) {
                Text("Clear").fontWeight(.semibold)
                Text("12°").foregroundStyle(.white.opacity(0.66))
            }
            .font(.system(size: 25, weight: .medium))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(width: 316, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 34, style: .continuous).fill(Color.black.opacity(0.34)))
        .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).stroke(.white.opacity(0.13), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.30), radius: 26, y: 10)
    }
}

private let systemIconCache = NSCache<NSString, NSImage>()

func systemAppIcon(_ path: String) -> NSImage? {
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    let key = path as NSString
    if let cached = systemIconCache.object(forKey: key) { return cached }
    let icon: NSImage
    if (path.hasSuffix(".icns") || path.hasSuffix(".png")), let loaded = NSImage(contentsOfFile: path) {
        icon = loaded
    } else {
        icon = NSWorkspace.shared.icon(forFile: path)
    }
    systemIconCache.setObject(icon, forKey: key)
    return icon
}

struct DesktopDockItem {
    let symbol: String
    let colors: [Color]
    let label: String
    let running: Bool
    let calendarDay: String?
    var appPath: String? = nil
}

struct DesktopDock: View {
    private let items: [DesktopDockItem] = [
        DesktopDockItem(symbol: "face.smiling.inverse", colors: [Color(red: 0.24, green: 0.66, blue: 1.0), Color(red: 0.12, green: 0.42, blue: 0.96)], label: "Finder", running: true, calendarDay: nil, appPath: "/System/Library/CoreServices/Finder.app/Contents/Resources/Finder.icns"),
        DesktopDockItem(symbol: "music.note", colors: [Color(red: 1.0, green: 0.36, blue: 0.52), Color(red: 0.94, green: 0.16, blue: 0.36)], label: "Music", running: true, calendarDay: nil, appPath: "/System/Applications/Music.app/Contents/Resources/AppIcon.icns"),
        DesktopDockItem(symbol: "safari.fill", colors: [Color(red: 0.32, green: 0.74, blue: 1.0), Color(red: 0.10, green: 0.44, blue: 0.96)], label: "Safari", running: true, calendarDay: nil, appPath: "/Applications/Safari.app/Contents/Resources/AppIconUpdated.icns"),
        DesktopDockItem(symbol: "message.fill", colors: [Color(red: 0.30, green: 0.87, blue: 0.44), Color(red: 0.06, green: 0.68, blue: 0.28)], label: "Messages", running: false, calendarDay: nil, appPath: "/System/Applications/Messages.app/Contents/Resources/AppIcon.icns"),
        DesktopDockItem(symbol: "envelope.fill", colors: [Color(red: 0.36, green: 0.68, blue: 1.0), Color(red: 0.12, green: 0.42, blue: 0.96)], label: "Mail", running: false, calendarDay: nil, appPath: "/System/Applications/Mail.app/Contents/Resources/ApplicationIcon.icns"),
        DesktopDockItem(symbol: "photo.fill", colors: [Color(red: 1.0, green: 0.80, blue: 0.34), Color(red: 0.98, green: 0.42, blue: 0.34)], label: "Photos", running: false, calendarDay: nil, appPath: "/System/Applications/Photos.app/Contents/Resources/AppIcon.icns"),
        DesktopDockItem(symbol: "", colors: [Color.white, Color(red: 0.94, green: 0.94, blue: 0.96)], label: "Calendar", running: false, calendarDay: "16", appPath: "/System/Applications/Calendar.app/Contents/Resources/AppIcon.icns"),
        DesktopDockItem(symbol: "note.text", colors: [Color(red: 1.0, green: 0.86, blue: 0.32), Color(red: 1.0, green: 0.74, blue: 0.12)], label: "Notes", running: false, calendarDay: nil, appPath: "/System/Applications/Notes.app/Contents/Resources/AppIcon.icns"),
        DesktopDockItem(symbol: "slider.horizontal.3", colors: [Color(red: 0.62, green: 0.62, blue: 0.70), Color(red: 0.38, green: 0.38, blue: 0.46)], label: "Settings", running: false, calendarDay: nil, appPath: "/System/Applications/System Settings.app/Contents/Resources/Settings.icns"),
    ]

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            ForEach(items.indices, id: \.self) { i in
                dockIcon(items[i])
            }
            Rectangle()
                .fill(.white.opacity(0.20))
                .frame(width: 2, height: 76)
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            dockIcon(DesktopDockItem(symbol: "trash.fill", colors: [Color(red: 0.72, green: 0.75, blue: 0.82), Color(red: 0.46, green: 0.50, blue: 0.58)], label: "Trash", running: false, calendarDay: nil, appPath: "/System/Library/CoreServices/Dock.app/Contents/Resources/s-trashempty@2x.png"))
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .background(
            RoundedRectangle(cornerRadius: 38, style: .continuous)
                .fill(Color(red: 0.10, green: 0.11, blue: 0.15).opacity(0.58))
        )
        .overlay(RoundedRectangle(cornerRadius: 38, style: .continuous).stroke(.white.opacity(0.17), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.38), radius: 34, y: 14)
    }

    func dockIcon(_ item: DesktopDockItem) -> some View {
        VStack(spacing: 5) {
            if let path = item.appPath, let icon = systemAppIcon(path) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 82, height: 82)
                    .shadow(color: .black.opacity(0.30), radius: 8, y: 4)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 21, style: .continuous)
                        .fill(LinearGradient(colors: item.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 82, height: 82)
                    RoundedRectangle(cornerRadius: 21, style: .continuous)
                        .fill(LinearGradient(colors: [.white.opacity(0.24), .clear], startPoint: .top, endPoint: .center))
                        .frame(width: 82, height: 82)
                    if let day = item.calendarDay {
                        VStack(spacing: 0) {
                            Text("DEC").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 82, height: 22)
                                .background(Color(red: 0.96, green: 0.24, blue: 0.22))
                            Text(day).font(.system(size: 38, weight: .bold)).foregroundStyle(.black.opacity(0.86))
                                .frame(width: 82, height: 56)
                        }
                        .frame(width: 82, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                        .offset(y: 1)
                    } else {
                        Image(systemName: item.symbol)
                            .font(.system(size: 38, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).stroke(.white.opacity(0.20), lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
            }
            Circle()
                .fill(.white.opacity(item.running ? 0.86 : 0))
                .frame(width: 6, height: 6)
        }
    }
}

struct MusicAppWindow: View {
    let backdrop: DesktopBackdrop
    private let accent = Color(red: 0.98, green: 0.36, blue: 0.56)
    private let trackList: [(String, String, String)] = [
        ("1", "Electric Blueprint", "3:52"),
        ("2", "Neon Harbour", "4:08"),
        ("3", "Afterglow", "3:48"),
        ("4", "Midnight Signals", "4:21"),
        ("5", "Paper Satellites", "3:35"),
        ("6", "Parallel Lines", "4:12"),
        ("7", "Slow Orbit", "5:02"),
        ("8", "Home Before Dawn", "4:46"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(.white.opacity(0.07)).frame(width: 1)
                mainPane
            }
        }
        .frame(width: 2440, height: 1340)
        .background(Color(red: 0.078, green: 0.080, blue: 0.098))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.15), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.60), radius: 58, x: 0, y: 28)
    }

    private var titleBar: some View {
        HStack(spacing: 20) {
            HStack(spacing: 16) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 20, height: 20)
                Circle().fill(Color(red: 0.99, green: 0.74, blue: 0.18)).frame(width: 20, height: 20)
                Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 20, height: 20)
            }
            HStack(spacing: 18) {
                Image(systemName: "sidebar.left").font(.system(size: 22, weight: .medium))
                Image(systemName: "chevron.left").font(.system(size: 22, weight: .semibold))
                Image(systemName: "chevron.right").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white.opacity(0.26))
            }
            .foregroundStyle(.white.opacity(0.62))
            Spacer()
            HStack(spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .medium))
                    Text("Search").font(.system(size: 21, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white.opacity(0.48))
                .padding(.horizontal, 16)
                .frame(width: 250, height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.07)))
                Image(systemName: "person.crop.circle").font(.system(size: 26, weight: .regular)).foregroundStyle(.white.opacity(0.62))
                Image(systemName: "line.3.horizontal").font(.system(size: 23, weight: .medium)).foregroundStyle(.white.opacity(0.62))
            }
        }
        .padding(.horizontal, 26)
        .frame(height: 68)
        .background(Color.white.opacity(0.025))
    }

    private func sideHeading(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 18, weight: .bold))
            .tracking(1.8)
            .foregroundStyle(.white.opacity(0.36))
            .padding(.leading, 14)
            .padding(.top, 22)
            .padding(.bottom, 8)
    }

    private func sideRow(_ symbol: String, _ title: String, selected: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(selected ? accent : accent.opacity(0.88))
                .frame(width: 28)
            Text(title)
                .font(.system(size: 25, weight: selected ? .bold : .medium))
                .foregroundStyle(.white.opacity(selected ? 1.0 : 0.82))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(selected ? accent.opacity(0.20) : Color.clear)
        )
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                if let icon = systemAppIcon("/System/Applications/Music.app/Contents/Resources/AppIcon.icns") {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 42, height: 42)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LinearGradient(colors: [Color(red: 1.0, green: 0.38, blue: 0.58), Color(red: 0.93, green: 0.14, blue: 0.36)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 42, height: 42)
                        Image(systemName: "music.note").font(.system(size: 23, weight: .bold)).foregroundStyle(.white)
                    }
                }
                Text("Apple Music")
                    .font(.system(size: 29, weight: .bold))
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 24)
            .padding(.bottom, 18)

            sideRow("house.fill", "Home")
            sideRow("square.grid.2x2.fill", "Browse")
            sideRow("dot.radiowaves.left.and.right", "Radio")

            sideHeading("Library")
            sideRow("clock.fill", "Recently Added")
            sideRow("music.mic", "Artists")
            sideRow("square.stack.fill", "Albums", selected: true)
            sideRow("music.note.list", "Songs")
            sideRow("guitars.fill", "Genres")

            sideHeading("Playlists")
            sideRow("heart.fill", "Favorite Songs")
            sideRow("moon.stars.fill", "Late Night Drive")
            sideRow("sparkles", "Electric Blueprint")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(width: 420, alignment: .leading)
        .background(Color.white.opacity(0.028))
    }

    private func capsuleButton(_ title: String, symbol: String, primary: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 20, weight: .bold))
            Text(title).font(.system(size: 24, weight: .semibold))
        }
        .foregroundStyle(primary ? Color.black.opacity(0.86) : Color.white.opacity(0.92))
        .padding(.horizontal, 26)
        .frame(height: 54)
        .background(Capsule().fill(primary ? Color.white.opacity(0.92) : Color.white.opacity(0.13)))
    }

    private var mainPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 40) {
                RealAlbumArt(size: 342)
                VStack(alignment: .leading, spacing: 12) {
                    Text("ALBUM")
                        .font(.system(size: 21, weight: .bold, design: .monospaced))
                        .tracking(4)
                        .foregroundStyle(.white.opacity(0.46))
                    Text(backdrop.album)
                        .font(.system(size: 76, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)
                    Text(backdrop.artist)
                        .font(.system(size: 39, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.84))
                    Text("Electronic · 2025 · 8 songs, 34 minutes")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.50))
                    HStack(spacing: 16) {
                        capsuleButton("Play", symbol: "play.fill", primary: true)
                        capsuleButton("Shuffle", symbol: "shuffle", primary: false)
                    }
                    .padding(.top, 10)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 40)
            .padding(.top, 34)
            .padding(.bottom, 22)

            Rectangle().fill(.white.opacity(0.07)).frame(height: 1).padding(.horizontal, 32)

            HStack(spacing: 0) {
                Text("#").frame(width: 44, alignment: .leading)
                Text("TITLE").frame(maxWidth: .infinity, alignment: .leading)
                Text("TIME").frame(width: 82, alignment: .trailing)
            }
            .font(.system(size: 19, weight: .semibold))
            .tracking(1.4)
            .foregroundStyle(.white.opacity(0.38))
            .padding(.horizontal, 54)
            .frame(height: 44)

            VStack(spacing: 0) {
                ForEach(trackList.indices, id: \.self) { i in
                    trackRow(trackList[i])
                }
            }
            .padding(.horizontal, 26)

            Spacer(minLength: 0)
            nowPlayingBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func trackRow(_ track: (String, String, String)) -> some View {
        let active = track.1 == backdrop.title
        return HStack(spacing: 0) {
            Group {
                if active {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(accent)
                } else {
                    Text(track.0)
                        .font(.system(size: 22, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.42))
                }
            }
            .frame(width: 44, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                Text(track.1)
                    .font(.system(size: 27, weight: active ? .bold : .medium))
                    .foregroundStyle(active ? accent : .white.opacity(0.93))
                Text(backdrop.artist)
                    .font(.system(size: 21, weight: .regular))
                    .foregroundStyle(.white.opacity(0.46))
            }
            Spacer(minLength: 0)
            if active {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(0..<5, id: \.self) { b in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(accent.opacity(0.88))
                            .frame(width: 4, height: CGFloat([11, 19, 15, 23, 12][b]))
                    }
                }
                .padding(.trailing, 26)
            }
            Text(track.2)
                .font(.system(size: 22, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.50))
                .frame(width: 82, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(active ? Color.white.opacity(0.075) : Color.clear)
        )
    }

    private var nowPlayingBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            HStack(spacing: 22) {
                RealAlbumArt(size: 72, shadow: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(backdrop.title)
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                    Text(backdrop.artist)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.52))
                }
                Spacer(minLength: 12)

                VStack(spacing: 8) {
                    HStack(spacing: 28) {
                        Image(systemName: "shuffle").font(.system(size: 21, weight: .semibold)).foregroundStyle(.white.opacity(0.54))
                        Image(systemName: "backward.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                        ZStack {
                            Circle().fill(.white.opacity(0.94)).frame(width: 50, height: 50)
                            Image(systemName: "pause.fill").font(.system(size: 20, weight: .heavy)).foregroundStyle(.black.opacity(0.86))
                        }
                        Image(systemName: "forward.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                        Image(systemName: "repeat").font(.system(size: 21, weight: .semibold)).foregroundStyle(.white.opacity(0.54))
                    }
                    HStack(spacing: 12) {
                        Text("1:24").font(.system(size: 16, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.44))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.16)).frame(height: 6)
                                Capsule().fill(.white.opacity(0.82)).frame(width: geo.size.width * 0.37, height: 6)
                            }
                            .frame(maxHeight: .infinity)
                        }
                        .frame(width: 390, height: 12)
                        Text("3:48").font(.system(size: 16, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.44))
                    }
                }
                Spacer(minLength: 12)

                HStack(spacing: 14) {
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 20, weight: .medium)).foregroundStyle(.white.opacity(0.58))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.16)).frame(height: 7)
                            Capsule().fill(.white.opacity(0.74)).frame(width: geo.size.width * 0.64, height: 7)
                        }
                        .frame(maxHeight: .infinity)
                    }
                    .frame(width: 140, height: 12)
                    Image(systemName: "quote.bubble").font(.system(size: 21, weight: .medium)).foregroundStyle(accent.opacity(0.9))
                    Image(systemName: "list.bullet").font(.system(size: 22, weight: .medium)).foregroundStyle(.white.opacity(0.62))
                }
            }
            .padding(.horizontal, 30)
            .frame(height: 112)
            .background(Color.white.opacity(0.025))
        }
    }
}

struct DesktopSceneView: View {
    let backdrop: DesktopBackdrop

    var body: some View {
        ZStack(alignment: .top) {
            RealWallpaper()
            DesktopWidget()
                .position(x: CGFloat(vw) - 234, y: 302)
            MusicAppWindow(backdrop: backdrop)
                .position(x: CGFloat(vw) / 2, y: 1130)
            VStack(spacing: 0) {
                Spacer()
                DesktopDock()
            }
            .padding(.bottom, 24)
            DesktopMenuBar()
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 26, bottomTrailingRadius: 26, topTrailingRadius: 0, style: .continuous)
                .fill(.black)
                .frame(width: 560, height: 66)
        }
        .frame(width: CGFloat(vw), height: CGFloat(vh))
        .clipped()
    }
}

// MARK: - Diagrams

struct BeatDiagramCard: View {
    let title: String
    let tag: String
    let accent: Color
    let bullets: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 18) {
                Capsule().fill(accent).frame(width: 180, height: 10)
                Text(tag).font(.system(size: 40, weight: .bold)).tracking(1.5).foregroundStyle(accent)
                Spacer()
            }
            Text(title)
                .font(.system(size: 78, weight: .heavy))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            VStack(spacing: 16) {
                ForEach(bullets.indices, id: \.self) { i in
                    HStack(alignment: .center, spacing: 18) {
                        Circle().fill(accent).frame(width: 16, height: 16)
                        Text(bullets[i].0)
                            .font(.system(size: 56, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 470, alignment: .leading)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(bullets[i].1)
                            .font(.system(size: 46, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.055)))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Color(red: 0.07, green: 0.085, blue: 0.15)))
        .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).stroke(accent.opacity(0.55), lineWidth: 4))
    }
}

struct BeatHowItWorksView: View {
    private let cyan = Color(red: 0.21, green: 0.78, blue: 1.0)
    private let purple = Color(red: 0.65, green: 0.49, blue: 1.0)
    private let pink = Color(red: 1.0, green: 0.37, blue: 0.64)
    private let green = Color(red: 0.31, green: 0.90, blue: 0.66)

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            VStack(alignment: .leading, spacing: 12) {
                Text("How BeatBorder Works")
                    .font(.system(size: 140, weight: .heavy))
                    .foregroundStyle(.white)
                Text("Private audio tap · beat timing · OKLab colors · one Metal shader")
                    .font(.system(size: 50, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
            }
            VStack(spacing: 30) {
                HStack(alignment: .top, spacing: 30) {
                    BeatDiagramCard(title: "1. Audio Tap", tag: "SPOTIFY + APPLE MUSIC ONLY", accent: cyan, bullets: [
                        ("Process tap", "Private Core Audio capture in memory."),
                        ("Live FFT", "Capture stops when the music stops."),
                        ("Permission first", "Asked only when you press the button."),
                    ])
                    BeatDiagramCard(title: "2. Beat & Tempo", tag: "SUB-MILLISECOND KICK TIMING", accent: purple, bullets: [
                        ("Kick detection", "40–150 Hz spectral flux + adaptive threshold."),
                        ("Tempo lock", "Autocorrelation + comb phase, bar-aware."),
                        ("Output latency", "Fired on the frame closest to the beat."),
                    ])
                }
                .frame(height: 640)
                HStack(alignment: .top, spacing: 30) {
                    BeatDiagramCard(title: "3. OKLab Colors", tag: "TRUE HUE AT PEAK LIGHTNESS", accent: pink, bullets: [
                        ("Album clusters", "Weighted by size and colorfulness."),
                        ("256-stop ring", "Blended in OKLab and crossfaded per song."),
                        ("True Match · Vibrant", "Deep blues stay deep. Browns turn amber."),
                    ])
                    BeatDiagramCard(title: "4. Metal Drawing", tag: "EDGE STRIPS + NOTCH · 120 FPS", accent: green, bullets: [
                        ("Edge strips", "Only edges and notch are drawn."),
                        ("Tide & Constellation", "Wide wash and linked star field."),
                        ("Safe flashing", "Never more than 3 flashes a second."),
                    ])
                }
                .frame(height: 640)
            }
            HStack(spacing: 16) {
                Text("Music Sync · Constellation · Tide · Flow · Calm · Still — same engine on macOS and the Windows/Linux previews")
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 24)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(red: 0.07, green: 0.085, blue: 0.15)))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 2))
        }
        .padding(.horizontal, 90)
        .padding(.vertical, 64)
        .frame(width: CGFloat(vw), height: CGFloat(vh), alignment: .center)
        .background(Color(red: 0.035, green: 0.045, blue: 0.085))
    }
}

struct BeatOKLabView: View {
    private let palettes: [[Color]] = [
        [Color(red: 0.18, green: 0.65, blue: 1.0), Color(red: 0.42, green: 0.34, blue: 1.0), Color(red: 0.76, green: 0.34, blue: 1.0)],
        [Color(red: 1.0, green: 0.55, blue: 0.22), Color(red: 1.0, green: 0.78, blue: 0.32), Color(red: 0.72, green: 0.34, blue: 0.82)],
        [Color(red: 0.14, green: 0.80, blue: 0.72), Color(red: 0.24, green: 0.48, blue: 0.98), Color(red: 0.55, green: 0.36, blue: 1.0)],
        [Color(red: 0.98, green: 0.30, blue: 0.52), Color(red: 0.98, green: 0.58, blue: 0.34), Color(red: 0.62, green: 0.32, blue: 0.96)],
        [Color(red: 0.30, green: 0.32, blue: 0.98), Color(red: 0.24, green: 0.68, blue: 1.0), Color(red: 0.56, green: 0.48, blue: 1.0)],
        [Color(red: 0.98, green: 0.68, blue: 0.30), Color(red: 0.98, green: 0.36, blue: 0.60), Color(red: 0.58, green: 0.30, blue: 0.95)],
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Perceptual OKLab Album Colors")
                    .font(.system(size: 140, weight: .heavy))
                    .foregroundStyle(.white)
                Text("Clustered in OKLab · blended per stop · shown exactly as chosen")
                    .font(.system(size: 50, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
            }
            HStack(alignment: .top, spacing: 28) {
                stepCard(number: "01", title: "Album Art", text: "Read the cover and cluster it in OKLab.", accent: Color(red: 0.21, green: 0.78, blue: 1.0))
                stepCard(number: "02", title: "Real Color Regions", text: "Weight by area and colorfulness. Keep vivid accents.", accent: Color(red: 0.65, green: 0.49, blue: 1.0))
                stepCard(number: "03", title: "True Hue", text: "Show each hue at its most vivid lightness.", accent: Color(red: 1.0, green: 0.37, blue: 0.64))
                stepCard(number: "04", title: "256-Stop Ring", text: "Blend in OKLab. Sample as one Metal texture.", accent: Color(red: 0.31, green: 0.90, blue: 0.66))
            }
            .frame(height: 720)
            VStack(alignment: .leading, spacing: 20) {
                Text("Sample Album Palettes → 256-Stop Rim Rings")
                    .font(.system(size: 56, weight: .heavy)).foregroundStyle(.white)
                ForEach(palettes.indices.prefix(4), id: \.self) { i in
                    HStack(spacing: 26) {
                        HStack(spacing: 12) {
                            ForEach(palettes[i].indices, id: \.self) { j in
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(palettes[i][j])
                                    .frame(width: 170, height: 108)
                            }
                        }
                        Image(systemName: "arrow.right")
                            .font(.system(size: 42, weight: .bold))
                            .foregroundStyle(.white.opacity(0.45))
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(LinearGradient(colors: palettes[i] + [palettes[i][0]], startPoint: .leading, endPoint: .trailing))
                            .frame(height: 108)
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 3))
                    }
                }
            }
            .padding(.horizontal, 38)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color(red: 0.07, green: 0.085, blue: 0.15)))
            .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 2))
        }
        .padding(.horizontal, 90)
        .padding(.vertical, 56)
        .frame(width: CGFloat(vw), height: CGFloat(vh), alignment: .center)
        .background(Color(red: 0.035, green: 0.045, blue: 0.085))
    }

    func stepCard(number: String, title: String, text: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(number).font(.system(size: 82, weight: .bold, design: .monospaced)).foregroundStyle(accent)
            Capsule().fill(accent).frame(width: 170, height: 10)
            Text(title)
                .font(.system(size: 72, weight: .heavy))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.65)
            Text(text)
                .font(.system(size: 48, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineSpacing(6)
                .lineLimit(3)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                ForEach(0..<6, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(accent.opacity(0.20 + 0.13 * Double((i * 2 + (Int(number) ?? 1)) % 4)))
                        .frame(height: 64)
                }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Color(red: 0.07, green: 0.085, blue: 0.15)))
        .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).stroke(accent.opacity(0.55), lineWidth: 4))
    }
}

struct ModesMontageView: View {
    let images: [CGImage]
    let titles: [String]
    let details: [String]

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.06, blue: 0.14), Color(red: 0.03, green: 0.04, blue: 0.09)], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("BEATBORDER").font(.system(size: 30, weight: .bold, design: .monospaced)).tracking(5).foregroundStyle(Color(red: 0.64, green: 0.76, blue: 1.0))
                        Text("Animation Modes & 24-Band Rim Equalizer").font(.system(size: 78, weight: .heavy)).foregroundStyle(.white)
                        Text("Music Sync · Flow · Calm · Equalizer Edges — rendered from the real Metal shader at 4K 60 fps")
                            .font(.system(size: 28, weight: .medium)).foregroundStyle(.white.opacity(0.66))
                    }
                    Spacer()
                    Text("4K · 60 FPS").font(.system(size: 27, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.52))
                }
                VStack(spacing: 24) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 26) {
                            ForEach(0..<2, id: \.self) { col in
                                let idx = row * 2 + col
                                ZStack(alignment: .bottomLeading) {
                                    Image(nsImage: NSImage(cgImage: images[idx], size: NSSize(width: vw, height: vh)))
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 1814, height: 896)
                                        .clipped()
                                    LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(titles[idx]).font(.system(size: 44, weight: .heavy)).foregroundStyle(.white)
                                        Text(details[idx]).font(.system(size: 25, weight: .medium)).foregroundStyle(.white.opacity(0.78))
                                    }
                                    .padding(26)
                                }
                                .frame(width: 1814, height: 896)
                                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 2))
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 93)
            .padding(.top, 42)
            .padding(.bottom, 40)
        }
        .frame(width: CGFloat(vw), height: CGFloat(vh))
    }
}

// MARK: - Writers and renderers

func writePNG(_ image: CGImage, to path: String) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "render4k", code: 2, userInfo: [NSLocalizedDescriptionKey: "PNG encode failed"])
    }
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

func writeJPEG(_ image: CGImage, to path: String, quality: CGFloat = 0.9) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
        throw NSError(domain: "render4k", code: 2, userInfo: [NSLocalizedDescriptionKey: "JPEG encode failed"])
    }
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

@MainActor func renderView<V: View>(_ view: V) -> CGImage? {
    let renderer = ImageRenderer(content: view.frame(width: CGFloat(vw), height: CGFloat(vh)).environment(\.colorScheme, .dark))
    renderer.scale = 1
    return renderer.cgImage
}

final class VideoWriter {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    var frameIndex: Int64 = 0

    init(path: String, bitrateMbps: Int) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrateMbps * 1_000_000,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoMaxKeyFrameIntervalKey: NSNumber(value: Int(fps) * 2),
            AVVideoExpectedSourceFrameRateKey: NSNumber(value: fps),
            AVVideoAllowFrameReorderingKey: true,
        ]
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: vw,
            AVVideoHeightKey: vh,
            AVVideoCompressionPropertiesKey: compression,
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: vw,
            kCVPixelBufferHeightKey as String: vh,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "render4k", code: 3, userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter start failed"])
        }
        writer.startSession(atSourceTime: .zero)
    }

    func append(_ image: CGImage) throws {
        while !input.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.002)
        }
        guard let pool = adaptor.pixelBufferPool else {
            throw NSError(domain: "render4k", code: 4, userInfo: [NSLocalizedDescriptionKey: "No pixel buffer pool"])
        }
        var pbOut: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOut)
        guard status == kCVReturnSuccess, let pb = pbOut else {
            throw NSError(domain: "render4k", code: 5, userInfo: [NSLocalizedDescriptionKey: "Pixel buffer create failed \(status)"])
        }
        CVPixelBufferLockBaseAddress(pb, [])
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let ctx = CGContext(
                data: base, width: vw, height: vh, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: vw, height: vh))
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let pts = CMTime(value: frameIndex, timescale: fps)
        if !adaptor.append(pb, withPresentationTime: pts) {
            throw writer.error ?? NSError(domain: "render4k", code: 6, userInfo: [NSLocalizedDescriptionKey: "append failed at frame \(frameIndex)"])
        }
        frameIndex += 1
    }

    func finish() throws {
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if writer.status != .completed {
            throw writer.error ?? NSError(domain: "render4k", code: 7, userInfo: [NSLocalizedDescriptionKey: "writer status \(writer.status.rawValue)"])
        }
    }
}

let defaultBackdrop = DesktopBackdrop()

func neonMusicSync() -> RimStyle {
    RimStyle(mode: .neon, paletteA: [0x2B86C5, 0x7F5AF0, 0xFF3CAC, 0x2CB1FF],
             paletteB: [0xFF7A3D, 0xFFC857, 0x7F5AF0, 0x18C29C],
             eqAmount: 0.35, streaks: 1.0, pulseDepth: 0.9, phaseSpeed: 0.05, travelSpeed: 0.055, dropStrength: 0.25)
}

func neonFlow() -> RimStyle {
    RimStyle(mode: .neon, paletteA: [0x2B86C5, 0x7F5AF0, 0xFF3CAC, 0x2CB1FF],
             paletteB: [0x18C29C, 0x2CB1FF, 0x7F5AF0, 0xFF6AD5],
             eqAmount: 0.15, streaks: 1.15, pulseDepth: 0.18, phaseSpeed: 0.11, travelSpeed: 0.075, dropStrength: 0)
}

func neonCalm() -> RimStyle {
    RimStyle(mode: .neon, paletteA: [0x2B86C5, 0x4C6FFF, 0x7F5AF0],
             eqAmount: 0.10, streaks: 0.22, pulseDepth: 0.20, intensity: 0.78, phaseSpeed: 0.022, travelSpeed: 0.02, dropStrength: 0)
}

func neonEqualizer() -> RimStyle {
    RimStyle(mode: .neon, paletteA: [0x2B86C5, 0x7F5AF0, 0xFF3CAC, 0x2CB1FF],
             eqAmount: 1.0, streaks: 0.55, pulseDepth: 0.55, phaseSpeed: 0.045, travelSpeed: 0.045, dropStrength: 0.1)
}

func tideStyle(primary: UInt32 = 0x7F5AF0, secondary: UInt32 = 0x22D3EE) -> RimStyle {
    RimStyle(mode: .tide, tidePrimary: primary, tideSecondary: secondary,
             eqAmount: 0, streaks: 0, pulseDepth: 0.90, intensity: 1.06, phaseSpeed: 0.04, travelSpeed: 0.40, dropStrength: 0.15)
}

// A beat peak gives the Tide wash its widest, brightest swell for hero stills.
let beatPeakT = beatPeriod * 10.0

@MainActor func stillImage(compositor: GlowCompositor, backdrop: DesktopBackdrop, style: RimStyle, at time: Double) -> CGImage? {
    guard let bg = renderView(DesktopSceneView(backdrop: backdrop)) else { return nil }
    compositor.uploadBackground(bg)
    var trail = Int(time * 60)
    var uniforms = makeUniforms(style: style, t: time, duration: time + 100, trail: &trail)
    return compositor.render(&uniforms, lut: lutFor(style: style, t: time))
}

@MainActor func renderStills(_ outDir: String) throws {
    let comp = try GlowCompositor()
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

    let heroBackdrop = DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                    badgeTitle: "Tide · 60/40 OKLab Wash",
                                    badgeDetail: "Wide ambient wash that swells with each beat")
    guard let hero = stillImage(compositor: comp, backdrop: heroBackdrop, style: tideStyle(), at: beatPeakT) else { return }
    try writePNG(hero, to: "\(outDir)/beatborder-hero-4k.png")
    try writeJPEG(hero, to: "\(outDir)/beatborder-hero-4k.jpg")
    print("wrote beatborder-hero-4k.png and .jpg")

    let constellationBackdrop = DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                             badgeTitle: "Constellation · 120 FPS",
                                             badgeDetail: "Linked stars twinkle, flare and pulse around the rim",
                                             fpsLabel: "4K · 120 FPS")
    var constellationStyle = RimStyle(mode: .constellation, paletteA: [0x7F5AF0, 0xFF5CC8, 0x38BDF8, 0xA78BFA],
                                      eqAmount: 0, streaks: 0, pulseDepth: 0.75, intensity: 1.0, phaseSpeed: 0.035, travelSpeed: 0.075, dropStrength: 0.2)
    constellationStyle.paletteB = nil
    guard let constellation = stillImage(compositor: comp, backdrop: constellationBackdrop, style: constellationStyle, at: 4.0) else { return }
    try writePNG(constellation, to: "\(outDir)/beatborder-constellation-4k.png")
    print("wrote beatborder-constellation-4k.png")

    let tideBackdrop = DesktopBackdrop(title: "Neon Harbour", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                    badgeTitle: "Tide · 60/40 OKLab Wash",
                                    badgeDetail: "Wide ambient wash that swells with each beat")
    guard let tide = stillImage(compositor: comp, backdrop: tideBackdrop, style: tideStyle(primary: 0xFF5C8A, secondary: 0xFFB454), at: beatPeakT - 0.18) else { return }
    try writePNG(tide, to: "\(outDir)/beatborder-tide-4k.png")
    try writeJPEG(tide, to: "\(outDir)/beatborder-tide-4k.jpg")
    print("wrote beatborder-tide-4k.png and .jpg")

    let eqBackdrop = DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                  badgeTitle: "Equalizer Edges · 24-Band Rim",
                                  badgeDetail: "Bass at the bottom · mids on the sides · highs around the notch",
                                  showEQ: true)
    guard let eq = stillImage(compositor: comp, backdrop: eqBackdrop, style: neonEqualizer(), at: 4.6) else { return }
    try writePNG(eq, to: "\(outDir)/beatborder-equalizer-4k.png")
    try writeJPEG(eq, to: "\(outDir)/beatborder-equalizer-4k.jpg")
    print("wrote beatborder-equalizer-4k.png and .jpg")

    let modeDefs: [(String, String, DesktopBackdrop, RimStyle)] = [
        ("Music Sync", "Beat punches, comets and drop bursts",
         DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                      badgeTitle: "Music Sync", badgeDetail: "Beat punches, comets and drop bursts"), neonMusicSync()),
        ("Flow", "Colors and comets drift around the screen",
         DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                      badgeTitle: "Flow", badgeDetail: "Colors and comets drift around the screen"), neonFlow()),
        ("Calm", "Slow, gentle breathing ambient light",
         DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                      badgeTitle: "Calm", badgeDetail: "Slow, gentle breathing ambient light"), neonCalm()),
        ("Equalizer Edges", "Bass at the bottom · mids on the sides · highs around the notch",
         DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                      badgeTitle: "Equalizer Edges", badgeDetail: "Bass bottom · mids sides · highs around the notch", showEQ: true), neonEqualizer()),
    ]
    var images: [CGImage] = []
    for item in modeDefs {
        if let img = stillImage(compositor: comp, backdrop: item.2, style: item.3, at: 4.6) { images.append(img) }
    }
    if images.count == 4, let montage = renderView(ModesMontageView(images: images, titles: modeDefs.map(\.0), details: modeDefs.map(\.1))) {
        try writePNG(montage, to: "\(outDir)/beatborder-modes-4k.png")
        try writeJPEG(montage, to: "\(outDir)/beatborder-modes-4k.jpg")
        print("wrote beatborder-modes-4k.png and .jpg")
    }
}

@MainActor func renderDiagrams(_ outDir: String) throws {
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    if let how = renderView(BeatHowItWorksView()) {
        try writePNG(how, to: "\(outDir)/beatborder-how-it-works-4k.png")
        print("wrote beatborder-how-it-works-4k.png")
    }
    if let lab = renderView(BeatOKLabView()) {
        try writePNG(lab, to: "\(outDir)/beatborder-oklab-4k.png")
        print("wrote beatborder-oklab-4k.png")
    }
}

struct VideoSection {
    let duration: Double
    let style: RimStyle
    let backdrop: DesktopBackdrop
}

@MainActor func makeVideo(path: String, sections: [VideoSection], bitrateMbps: Int) throws {
    let comp = try GlowCompositor()
    let writer = try VideoWriter(path: path, bitrateMbps: bitrateMbps)
    let total = sections.reduce(0) { $0 + $1.duration }
    var elapsed = 0.0
    var trail = 0
    for section in sections {
        guard let bg = renderView(DesktopSceneView(backdrop: section.backdrop)) else {
            throw NSError(domain: "render4k", code: 8, userInfo: [NSLocalizedDescriptionKey: "background render failed"])
        }
        comp.uploadBackground(bg)
        let frames = Int((section.duration * Double(fps)).rounded())
        for f in 0..<frames {
            let local = Double(f) / Double(fps)
            let global = elapsed + local
            var uniforms = makeUniforms(style: section.style, t: global, duration: total, trail: &trail)
            guard let img = comp.render(&uniforms, lut: lutFor(style: section.style, t: global)) else {
                throw NSError(domain: "render4k", code: 9, userInfo: [NSLocalizedDescriptionKey: "frame render failed"])
            }
            try writer.append(img)
        }
        elapsed += section.duration
        print(String(format: "  rendered %@ (%.0fs)", section.backdrop.badgeTitle, section.duration))
    }
    try writer.finish()
    let duration = Double(writer.frameIndex) / Double(fps)
    print(String(format: "wrote %@  %.1fs  %d frames  %d fps", path, duration, writer.frameIndex, fps))
}

func sections(for video: String) -> [VideoSection] {
    switch video {
    case "hero":
        return [VideoSection(duration: 9.0, style: tideStyle(),
                             backdrop: DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                                    badgeTitle: "Tide · 60/40 OKLab Wash",
                                                    badgeDetail: "Wide ambient wash that swells with each beat"))]
    case "tide":
        return [VideoSection(duration: 8.0, style: tideStyle(),
                             backdrop: DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                                    badgeTitle: "Tide · 60/40 OKLab Wash",
                                                    badgeDetail: "Wide ambient wash that swells with each beat"))]
    case "modes":
        return [
            VideoSection(duration: 3.2, style: neonMusicSync(),
                         backdrop: DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                                badgeTitle: "Music Sync", badgeDetail: "Beat punches, comets and drop bursts")),
            VideoSection(duration: 3.2, style: neonFlow(),
                         backdrop: DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                                badgeTitle: "Flow", badgeDetail: "Colors and comets drift around the screen")),
            VideoSection(duration: 3.2, style: neonCalm(),
                         backdrop: DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                                badgeTitle: "Calm", badgeDetail: "Slow, gentle breathing ambient light")),
            VideoSection(duration: 3.2, style: neonEqualizer(),
                         backdrop: DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                                badgeTitle: "Equalizer Edges", badgeDetail: "Bass bottom · mids sides · highs around the notch", showEQ: true)),
        ]
    case "constellation":
        var style = RimStyle(mode: .constellation, paletteA: [0x7F5AF0, 0xFF5CC8, 0x38BDF8, 0xA78BFA],
                             eqAmount: 0, streaks: 0, pulseDepth: 0.75, intensity: 1.0, phaseSpeed: 0.035, travelSpeed: 0.075, dropStrength: 0.2)
        style.paletteB = nil
        return [VideoSection(duration: 8.0, style: style,
                             backdrop: DesktopBackdrop(title: "Afterglow", artist: "Kairo & The Synths", album: "Electric Blueprint",
                                                    badgeTitle: "Constellation · 120 FPS",
                                                    badgeDetail: "Linked stars twinkle, flare and pulse around the rim",
                                                    fpsLabel: "4K · 120 FPS"))]
    default:
        return []
    }
}

// MARK: - Entry point

let args = CommandLine.arguments
MainActor.assumeIsolated {
    do {
        guard args.count >= 2 else {
            print("usage: render4k stills <outdir> | diagrams <outdir> | images <outdir> | video hero|modes|tide|constellation <out.mp4> [mbps] [fps] | bench")
            exit(2)
        }
        switch args[1] {
        case "stills":
            guard args.count >= 3 else { exit(2) }
            try renderStills(args[2])
        case "diagrams":
            guard args.count >= 3 else { exit(2) }
            try renderDiagrams(args[2])
        case "images":
            guard args.count >= 3 else { exit(2) }
            try renderStills(args[2])
            try renderDiagrams(args[2])
        case "video":
            guard args.count >= 4 else { exit(2) }
            let name = args[2]
            let secs = sections(for: name)
            guard !secs.isEmpty else { exit(2) }
            let mbps = args.count > 4 ? Int(args[4]) ?? 24 : 24
            if args.count > 5, let f = Int32(args[5]), f > 0 { fps = f }
            try makeVideo(path: args[3], sections: secs, bitrateMbps: mbps)
        case "bench":
            let comp = try GlowCompositor()
            let bg = renderView(DesktopSceneView(backdrop: defaultBackdrop))!
            comp.uploadBackground(bg)
            let t0 = Date()
            var trail = 0
            for i in 0..<8 {
                let t = 4.0 + Double(i) / Double(fps)
                var u = makeUniforms(style: neonMusicSync(), t: t, duration: 100, trail: &trail)
                let img = comp.render(&u, lut: lutFor(style: neonMusicSync(), t: t))
                if img == nil { print("frame \(i) failed") }
            }
            print(String(format: "%.1f ms/frame", Date().timeIntervalSince(t0) / 8 * 1000))
        default:
            exit(2)
        }
    } catch {
        fputs("error: \(error)\n", stderr)
        exit(1)
    }
}
