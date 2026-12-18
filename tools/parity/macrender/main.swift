import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

// Renders parity frame specs (tools/parity/frames.py) with the Mac app's real Metal shader into
// premultiplied 8-bit RGBA PNGs. The Windows and Linux rasters render the same specs, and
// tools/parity/compare.py diffs the three. Usage: macrender <frames.json> <outdir>

struct Spec {
    let name: String
    let width: Int, height: Int
    let u: GlowUniforms
    let lut: [SIMD4<Float16>]
}

func loadSpecs(_ path: String) -> [Spec] {
    let data = try! Data(contentsOf: URL(fileURLWithPath: path))
    let root = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    let frames = root["frames"] as! [[String: Any]]
    return frames.map { f in
        func n(_ k: String, _ d: Double = 0) -> Float { Float((f[k] as? NSNumber)?.doubleValue ?? d) }
        let w = (f["width"] as! NSNumber).intValue, h = (f["height"] as! NSNumber).intValue
        let mode = f["mode"] as! String
        let modeValue: Float = mode == "lumn" ? 1 : (mode == "constellation" ? 2 : 0)
        let modeScale: Float = mode == "lumn" ? 1.5 : (mode == "constellation" ? 1.25 : 1.0)
        var u = GlowUniforms()
        u.size = SIMD2(Float(w), Float(h))
        u.origin = .zero
        u.stripSize = SIMD2(Float(w), Float(h))
        u.thickness = n("thickness", 60) * modeScale * n("scale", 1)
        u.corner = n("corner")
        u.intensity = n("intensity", 0.85)
        u.phase = n("phase")
        u.clock = n("clock")
        u.pulse = n("pulse")
        u.level = n("level")
        u.travel = n("travel")
        u.edr = 1
        u.linearOut = 0
        u.frameIndex = 0
        u.streaks = n("streaks", 1)
        u.accent = n("accent")
        u.quality = n("quality", 2)
        if let notch = f["notch"] as? [NSNumber], notch.count == 4 {
            u.notch = SIMD4(notch.map { $0.floatValue })
        }
        let eq = (f["eq"] as? [NSNumber]) ?? []
        for i in 0..<24 { u.bands[i] = i < eq.count ? eq[i].floatValue : 0 }
        u.drop = n("drop")
        u.eqAmount = n("eqAmount")
        u.proportionalAlbumColor = n("proportional")
        u.mode = modeValue
        let lut = (f["lut"] as! [[NSNumber]]).map { c in
            SIMD4<Float16>(Float16(c[0].floatValue), Float16(c[1].floatValue), Float16(c[2].floatValue), 1)
        }
        precondition(lut.count == 256, "lut must hold 256 stops")
        return Spec(name: f["name"] as! String, width: w, height: h, u: u, lut: lut)
    }
}

func writePNG(_ rgba: [UInt8], width: Int, height: Int, to url: URL) {
    let provider = CGDataProvider(data: Data(rgba) as CFData)!
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    precondition(CGImageDestinationFinalize(dest))
}

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: macrender <frames.json> <outdir>"); exit(2) }
guard let device = MTLCreateSystemDefaultDevice() else { print("macrender: no Metal device"); exit(1) }
let library = try! device.makeLibrary(source: glowShaderSource, options: nil)
let desc = MTLRenderPipelineDescriptor()
desc.vertexFunction = library.makeFunction(name: "glow_vertex")
desc.fragmentFunction = library.makeFunction(name: "glow_fragment")
desc.colorAttachments[0].pixelFormat = .rgba16Float
let pipeline = try! device.makeRenderPipelineState(descriptor: desc)
let queue = device.makeCommandQueue()!
let outDir = URL(fileURLWithPath: args[2], isDirectory: true)
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

for spec in loadSpecs(args[1]) {
    let lutTex = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba16Float, width: 256, height: 1, mipmapped: false))!
    spec.lut.withUnsafeBytes {
        lutTex.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 256 * 8)
    }
    let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: spec.width, height: spec.height, mipmapped: false)
    td.storageMode = .shared
    td.usage = .renderTarget
    let target = device.makeTexture(descriptor: td)!
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.colorAttachments[0].storeAction = .store
    var u = spec.u
    let cmd = queue.makeCommandBuffer()!
    let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
    enc.setRenderPipelineState(pipeline)
    withUnsafeBytes(of: &u) { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
    enc.setFragmentTexture(lutTex, index: 0)
    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    var px = [SIMD4<Float16>](repeating: .zero, count: spec.width * spec.height)
    px.withUnsafeMutableBytes {
        target.getBytes($0.baseAddress!, bytesPerRow: spec.width * 8,
                        from: MTLRegionMake2D(0, 0, spec.width, spec.height), mipmapLevel: 0)
    }
    var out = [UInt8](repeating: 0, count: spec.width * spec.height * 4)
    for i in px.indices {
        let p = SIMD4<Float>(px[i])
        for c in 0..<4 { out[i * 4 + c] = UInt8(max(0, min(255, (p[c] * 255).rounded()))) }
    }
    writePNG(out, width: spec.width, height: spec.height, to: outDir.appendingPathComponent("\(spec.name).png"))
}
print("macrender: wrote \(outDir.path)")
