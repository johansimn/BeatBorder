import Metal

// Compiles the app's Metal shader exactly as GlowRenderer does at launch. build.sh only type-checks
// the Swift around it, so this catches shader syntax / type errors before the app is opened.
guard let device = MTLCreateSystemDefaultDevice() else {
    print("shadercheck: no Metal device on this machine")
    exit(0)
}
do {
    let library = try device.makeLibrary(source: glowShaderSource, options: nil)
    guard library.makeFunction(name: "glow_vertex") != nil, library.makeFunction(name: "glow_fragment") != nil else {
        print("shadercheck: missing glow_vertex / glow_fragment")
        exit(1)
    }
    try renderCheck(device: device, library: library)
    print("shadercheck: OK (glow_vertex + glow_fragment compiled)")
} catch {
    print("shadercheck: FAILED\n\(error)")
    exit(1)
}
