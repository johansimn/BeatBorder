import Foundation
import Metal

// Offscreen pass using the application's uniform layout and strip geometry.
// Keep benchmark results independent of the desktop, music source and display refresh rate.
func renderCheck(device: MTLDevice, library: MTLLibrary) throws {
    let desc = MTLRenderPipelineDescriptor()
    desc.vertexFunction = library.makeFunction(name: "glow_vertex")
    desc.fragmentFunction = library.makeFunction(name: "glow_fragment")
    desc.colorAttachments[0].pixelFormat = .rgba16Float
    let pipeline = try device.makeRenderPipelineState(descriptor: desc)
    let queue = device.makeCommandQueue()!
    let palette = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba16Float, width: 256, height: 1, mipmapped: false))!
    let stops: [SIMD4<Float16>] = (0..<256).map { i in
        let f = Float(i) / 256
        return SIMD4(Float16(0.5 + 0.48 * cos(f * 2 * .pi)), Float16(f), Float16(1 - f), 1)
    }
    stops.withUnsafeBytes {
        palette.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: $0.count)
    }
    let width = 3840, height = 330
    let target = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
    target.storageMode = .shared
    target.usage = .renderTarget
    let texture = device.makeTexture(descriptor: target)!
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    var u = GlowUniforms()
    u.size = SIMD2(Float(width), 2160)
    u.stripSize = SIMD2(Float(width), Float(height))
    u.intensity = 0.89
    u.thickness = 115
    u.quality = 2
    u.pulse = 0.8
    u.streaks = 0.85
    u.accent = 0.7
    u.level = 0.75
    u.drop = 0.15
    u.clock = 3.0
    func render(_ phase: Float) -> Double {
        u.travel = phase
        u.phase = phase
        let cmd = queue.makeCommandBuffer()!
        let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
        enc.setRenderPipelineState(pipeline)
        withUnsafeBytes(of: &u) { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        enc.setFragmentTexture(palette, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        precondition(cmd.status == .completed)
        return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
    }
    func capture() -> [SIMD4<Float16>] {
        var pixels = [SIMD4<Float16>](repeating: .zero, count: width * height)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return pixels
    }
    var passed = true
    for mode in 0...2 {
        u.mode = Float(mode)
        _ = render(0)
        let times = (0..<17).map { render(Float($0) / 17) }.sorted()
        _ = render(1)
        let end = capture()
        _ = render(0)
        let start = capture()
        var maxDiff: Float = 0
        var bright: Float = 0
        for i in start.indices {
            let a = SIMD4<Float>(start[i]), b = SIMD4<Float>(end[i])
            let diff = ((a - b) * (a - b)).sum()
            if !diff.isFinite || a.w < 0 || a.w > 1 || a.max() > a.w + 0.001 { passed = false }
            maxDiff = max(maxDiff, diff)
            bright = max(bright, a.w)
        }
        let delta = sqrt(maxDiff)
        print(String(format: "Mode %d, 3840 x 330 strip, median %.3f ms GPU, max wrap delta %.6f", mode, times[8], delta))
        if delta > 0.004 || bright < 0.1 { passed = false }
    }
    if !passed { print("shadercheck: discontinuity or invalid pixel"); exit(1) }
}
