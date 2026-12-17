import Accelerate
import AppKit
import Metal
import QuartzCore
import os

/// Shared Metal objects. The pipelines are compiled once from `glowShaderSource`.
@MainActor
final class GlowRenderer {
    static let shared = GlowRenderer()

    let device: MTLDevice
    let queue: MTLCommandQueue
    private var pipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private let library: MTLLibrary

    private init() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            fatalError("Metal is not available on this Mac")
        }
        self.device = device
        self.queue = queue
        do {
            library = try device.makeLibrary(source: glowShaderSource, options: nil)
        } catch {
            fatalError("Glow shader failed to compile: \(error)")
        }
        precondition(MemoryLayout<GlowUniforms>.size == 208 && MemoryLayout<GlowUniforms>.offset(of: \.bands) == 96,
                     "GlowUniforms no longer matches the shader's Uniforms")
    }

    func pipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let p = pipelines[format] { return p }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "glow_vertex")
        desc.fragmentFunction = library.makeFunction(name: "glow_fragment")
        desc.colorAttachments[0].pixelFormat = format
        guard let p = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        pipelines[format] = p
        return p
    }

}

/// Each display can have two GPU frames pending. Keep a separate three-slot ring per
/// display so a faster monitor never overwrites a slower monitor's in-flight palette.
@MainActor
private final class GlowPalette {
    // The palette ring as a 256×1 texture. Three of them, written in turn, so a frame the GPU is
    // still drawing never sees its colours change underneath it.
    private var luts: [MTLTexture] = []
    private var lutSlot = 0
    private var lutVersion = -1
    private var lutHalf = [UInt16](repeating: 0, count: LightEngine.lutSize * 4)

    init(device: MTLDevice) {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: LightEngine.lutSize,
                                                            height: 1, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        luts = (0..<3).compactMap { _ in device.makeTexture(descriptor: desc) }
    }

    /// The palette texture for this frame, uploaded only when the colours changed.
    func lut(for f: LightFrame) -> MTLTexture? {
        guard luts.count == 3, f.lut.count == LightEngine.lutSize else { return luts.first }
        if f.lutVersion != lutVersion {
            lutVersion = f.lutVersion
            lutSlot = (lutSlot + 1) % 3
            f.lut.withUnsafeBytes { src in
                lutHalf.withUnsafeMutableBytes { dst in
                    var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src.baseAddress!), height: 1,
                                          width: vImagePixelCount(LightEngine.lutSize * 4), rowBytes: src.count)
                    var d = vImage_Buffer(data: dst.baseAddress!, height: 1,
                                          width: vImagePixelCount(LightEngine.lutSize * 4), rowBytes: dst.count)
                    vImageConvert_PlanarFtoPlanar16F(&s, &d, 0)
                }
            }
            lutHalf.withUnsafeBytes {
                luts[lutSlot].replace(region: MTLRegionMake2D(0, 0, LightEngine.lutSize, 1), mipmapLevel: 0,
                                      withBytes: $0.baseAddress!, bytesPerRow: LightEngine.lutSize * 8)
            }
        }
        return luts[lutSlot]
    }
}

/// Mirrors the shader's `Uniforms` field for field (208 bytes; checked in `GlowRenderer.init`).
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
    var mode: Float = 0          // 0 = neon rim, 1 = Lumn ambient wash, 2 = Constellation
}

/// How long after the display link's target time a frame actually reaches the screen, measured
/// from Metal's presented handlers (they run on a Metal thread).
private final class PresentDelay: @unchecked Sendable {
    private struct Samples {
        var recent: [Double] = []
        var estimate: Double?
    }
    private let state = OSAllocatedUnfairLock(initialState: Samples())

    var value: Double? { state.withLock { $0.estimate } }

    func reset() { state.withLock { $0 = Samples() } }

    func add(_ sample: Double) {
        guard sample.isFinite, sample > -0.005, sample < 0.1 else { return }
        state.withLock {
            $0.recent.append(max(sample, 0))
            if $0.recent.count > 9 { $0.recent.removeFirst() }
            let median = $0.recent.sorted()[$0.recent.count / 2]
            $0.estimate = $0.estimate.map { $0 + 0.22 * (median - $0) } ?? median
        }
    }
}

/// Transparent, click-through view that draws the rim light with Metal. Only strips along the
/// screen edges (and around the notch) are rendered, each its own CAMetalLayer, so the GPU and the
/// window server only touch the pixels that can actually light up; the middle of the screen costs
/// nothing.
@MainActor
final class GlowView: NSView {
    private enum Edge: CaseIterable { case top, bottom, left, right, notch }

    private struct Strip {
        let edge: Edge
        let layer: CAMetalLayer
        var rect: CGRect = .zero   // points, top-left origin
    }

    private let palette = GlowPalette(device: GlowRenderer.shared.device)
    private var strips: [Strip] = []
    private var link: CADisplayLink?
    private var linkRate: Float = -1
    private var panelRate: Float = 60
    private var hdr = false
    private var quality = Settings.shared.quality
    private var resolution = Settings.shared.resolution
    private var visibleOnScreen = true
    private var laidOutThickness: Double = -1
    private var laidOutMode = AnimationMode.musicSync
    private var renderScale: CGFloat = 2
    private var frameIndex: UInt32 = 0
    private let presentDelay = PresentDelay()
    // Keep a stalled GPU from queuing up older glow envelopes ahead of the current beat.
    private let framesInFlight = OSAllocatedUnfairLock(initialState: 0)
    private let screenIsBuiltIn: Bool

    init(frame: NSRect, builtIn: Bool) {
        screenIsBuiltIn = builtIn
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.isOpaque = false
        hdr = wantsHDR()
        for edge in Edge.allCases {
            let l = CAMetalLayer()
            l.device = GlowRenderer.shared.device
            l.isOpaque = false
            l.framebufferOnly = true
            l.presentsWithTransaction = false
            l.maximumDrawableCount = 3
            l.anchorPoint = .zero
            configure(l, hdr: hdr)
            layer?.addSublayer(l)
            strips.append(Strip(edge: edge, layer: l))
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// HDR only when asked for, and only on a display that can go brighter than white (XDR). It
    /// raises the whole display's power use, so it's never switched on implicitly.
    private func wantsHDR() -> Bool {
        guard Settings.shared.hdr, let screen = window?.screen else { return false }
        return screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1
    }

    private func configure(_ l: CAMetalLayer, hdr: Bool) {
        if hdr {
            l.pixelFormat = .rgba16Float
            l.wantsExtendedDynamicRangeContent = true
            l.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        } else if quality == .extreme {
            // 16-bit Display P3 colour: full Mac wide gamut and smooth falloff without dithering.
            l.pixelFormat = .rgba16Float
            l.wantsExtendedDynamicRangeContent = false
            l.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        } else {
            l.pixelFormat = .bgra8Unorm
            l.wantsExtendedDynamicRangeContent = false
            l.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        }
    }

    func applySettings() {
        let s = Settings.shared
        let oldQuality = quality
        if wantsHDR() != hdr || s.quality != quality {
            quality = s.quality
            hdr = wantsHDR()
            for strip in strips { configure(strip.layer, hdr: hdr) }
        }
        let qualityChanged = s.quality != oldQuality
        let resolutionChanged = s.resolution != resolution
        resolution = s.resolution
        if qualityChanged || resolutionChanged || s.thickness != laidOutThickness || s.mode != laidOutMode {
            layoutStrips()
        }
        wake()
    }

    /// The display's mode or arrangement changed: re-check HDR capability and the notch.
    func screenChanged() {
        presentDelay.reset()
        if wantsHDR() != hdr {
            hdr = wantsHDR()
            for strip in strips { configure(strip.layer, hdr: hdr) }
        }
        layoutStrips()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        linkRate = -1
        guard window != nil else { return }
        if wantsHDR() != hdr {
            hdr = wantsHDR()
            for strip in strips { configure(strip.layer, hdr: hdr) }
        }
        layoutStrips()
        let l = displayLink(target: self, selector: #selector(step(_:)))
        // .common keeps the light moving while a menu is open (menus run the event-tracking mode).
        l.add(to: .main, forMode: .common)
        link = l
        setRate(wakeRate())
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutStrips()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutStrips()
    }

    /// Sizes the strips to the deepest the light can reach (a beat-swollen border): the shader draws
    /// nothing beyond 1.35 × th, and th ≤ 1.53 × thickness. The top strip stops at that depth; the
    /// notch, which hangs lower, gets its own strip just around it.
    private func layoutStrips() {
        let W = bounds.width, H = bounds.height
        guard W > 0, H > 0 else { return }
        let layoutSettings = Settings.shared
        laidOutThickness = layoutSettings.thickness
        laidOutMode = layoutSettings.mode
        let backing = window?.backingScaleFactor ?? 2
        let scale = layoutSettings.resolution.renderScale(logicalSize: bounds.size, backing: backing, quality: quality)
        renderScale = scale
        panelRate = max(1, Float(window?.screen?.maximumFramesPerSecond ?? 60))
        // Lumn's ambient wash is 1.5× thicker than the neon rim, swells up to 1.43× on beats
        // (pulse + level + drop) and fades out by 1.42× its swelled reach. Give the strip the
        // full worst-case depth so the wash never hits a hard clipped edge.
        let depthFactor: CGFloat = laidOutMode == .lumn ? 1.5 * 1.42 * 1.43
            : laidOutMode == .constellation ? 1.25 * 1.55 * 1.55 : 1.55 * 1.35
        let depth = min(ceil(CGFloat(laidOutThickness) * depthFactor) + 2, min(W, H) / 2)
        let sideHeight = max(H - 2 * depth, 0)
        let notch = notchRect(scale: 1)
        let notchStrip: CGRect
        if notch.z > 0 {
            let x0 = max(CGFloat(notch.x) - depth, 0), x1 = min(CGFloat(notch.x + notch.z) + depth, W)
            let bottom = min(CGFloat(notch.w) + depth, H / 2)
            notchStrip = bottom > depth ? CGRect(x: x0, y: depth, width: x1 - x0, height: bottom - depth) : .zero
        } else {
            notchStrip = .zero
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in strips.indices {
            let r: CGRect
            switch strips[i].edge {
            case .top: r = CGRect(x: 0, y: 0, width: W, height: depth)
            case .bottom: r = CGRect(x: 0, y: H - depth, width: W, height: depth)
            case .left: r = CGRect(x: 0, y: depth, width: depth, height: sideHeight)
            case .right: r = CGRect(x: W - depth, y: depth, width: depth, height: sideHeight)
            case .notch: r = notchStrip
            }
            strips[i].rect = r
            let l = strips[i].layer
            // Layer coordinates have a bottom-left origin.
            l.frame = CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height)
            l.contentsScale = scale
            l.drawableSize = CGSize(width: max(r.width * scale, 1), height: max(r.height * scale, 1))
            l.isHidden = r.width < 1 || r.height < 1
        }
        CATransaction.commit()
        wake()
    }

    func setVisibleOnScreen(_ visible: Bool) {
        visibleOnScreen = visible
        if visible { wake() } else { link?.isPaused = true }
    }

    /// Something changed (settings, palette, display, sound started): make sure frames render.
    func wake() {
        guard visibleOnScreen, let link else { return }
        // Metadata updates can be frequent. Avoid a 120 -> 60 -> 120 Hz switch
        // and invalidating the compositor delay estimate for each update.
        let limit = min(panelRate, Settings.shared.frameRateLimit.fps ?? panelRate)
        if link.isPaused || linkRate <= 0 || linkRate > limit { setRate(wakeRate()) }
    }

    /// A starting rate that never exceeds an explicit frame-rate cap. The next engine frame picks
    /// the real rate (Infinite lets the display run at its maximum refresh rate).
    private func wakeRate() -> Float {
        min(Settings.shared.frameRateLimit.fps ?? 60, 60)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private func setRate(_ rate: Float) {
        guard let link else { return }
        if rate <= 0 {
            link.isPaused = true
            linkRate = 0
            return
        }
        link.isPaused = !visibleOnScreen
        let requested = min(rate, panelRate)
        guard requested != linkRate else { return }
        linkRate = requested
        presentDelay.reset()
        link.preferredFrameRateRange = CAFrameRateRange(minimum: requested, maximum: requested, preferred: requested)
    }

    @objc private func step(_ link: CADisplayLink) {
        let engine = LightEngine.shared
        // The frame is shown at (about) the link's target time plus the compositor's delay, which is
        // measured from Metal's presented handlers. Animating for that moment puts the flash on the beat.
        let target = link.targetTimestamp
        let refresh = max(link.targetTimestamp - link.timestamp, 1.0 / 240)
        let shown = target + (presentDelay.value ?? refresh)
        let f = engine.frame(at: shown)
        // Never pause with the previous frame still on screen after a dropped
        // draw. Retry a settled fade once a GPU slot is available.
        let submitted = draw(f, target: target)
        if submitted || engine.wantedFrameRate > 0 { setRate(engine.wantedFrameRate) }
    }

    /// Notch rectangle in screen points times `scale` (top-left origin), or zero.
    private func notchRect(scale: CGFloat) -> SIMD4<Float> {
        guard let screen = window?.screen, screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return .zero }
        let x = (left.maxX - screen.frame.minX) * scale
        let w = (right.minX - left.maxX) * scale
        let h = screen.safeAreaInsets.top * scale
        guard w > 0 else { return .zero }
        return SIMD4(Float(x), 0, Float(w), Float(h))
    }

    private func uniforms(for f: LightFrame, scale: CGFloat) -> GlowUniforms {
        var u = GlowUniforms()
        u.proportionalAlbumColor = LightEngine.shared.balancesAlbumColors ? 1 : 0
        u.size = SIMD2(Float(bounds.width * scale), Float(bounds.height * scale))
        u.thickness = f.thickness * (f.lumn ? 1.5 : (f.constellation ? 1.25 : 1.0)) * Float(scale)
        u.corner = Float((screenIsBuiltIn ? 11 : 0) * scale)
        u.mode = f.lumn ? 1 : (f.constellation ? 2 : 0)
        u.intensity = f.intensity
        u.phase = f.phase
        u.clock = f.clock
        u.pulse = f.pulse
        u.level = f.level
        u.travel = f.travel
        let headroom = window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1
        u.edr = hdr ? Float(min(max(headroom, 1), 4)) : 1
        u.linearOut = hdr ? 1 : 0
        u.frameIndex = Float(frameIndex % 4096)
        u.streaks = f.streaks
        u.accent = f.accent
        u.quality = quality.level
        u.notch = notchRect(scale: scale)
        u.bands = f.eq
        u.drop = f.drop
        u.eqAmount = f.eqAmount
        return u
    }

    private func draw(_ f: LightFrame, target: Double) -> Bool {
        let admitted = framesInFlight.withLock { count -> Bool in
            guard count < 2 else { return false }
            count += 1
            return true
        }
        guard admitted else { return false }
        let inFlight = framesInFlight
        var committed = false
        defer { if !committed { inFlight.withLock { $0 -= 1 } } }
        guard let cmd = GlowRenderer.shared.queue.makeCommandBuffer(),
              let lut = palette.lut(for: f),
              let format = strips.first?.layer.pixelFormat,
              let pipeline = GlowRenderer.shared.pipeline(for: format) else { return false }
        frameIndex &+= 1
        let scale = renderScale
        var u = uniforms(for: f, scale: scale)
        var drawables: [CAMetalDrawable] = []
        drawables.reserveCapacity(strips.count)

        for strip in strips where !strip.layer.isHidden {
            let l = strip.layer
            // Present a complete rim, or keep the previous one if a drawable is unavailable.
            guard let drawable = l.nextDrawable() else { return false }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return false }
            if f.intensity > 0.0005 {
                u.origin = SIMD2(Float(strip.rect.minX * scale), Float(strip.rect.minY * scale))
                u.stripSize = SIMD2(Float(l.drawableSize.width), Float(l.drawableSize.height))
                enc.setRenderPipelineState(pipeline)
                withUnsafeBytes(of: &u) { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
                enc.setFragmentTexture(lut, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            enc.endEncoding()
            if drawables.isEmpty {
                let delay = presentDelay
                drawable.addPresentedHandler { d in
                    if d.presentedTime > 0 { delay.add(d.presentedTime - target) }
                }
            }
            drawables.append(drawable)
        }
        guard !drawables.isEmpty else { return false }
        for d in drawables { cmd.present(d) }
        cmd.addCompletedHandler { _ in inFlight.withLock { $0 -= 1 } }
        committed = true
        cmd.commit()
        return true
    }
}

/// Borderless, transparent, click-through window covering one display, Dock included. It sits just
/// below the menu bar, which is transparent on macOS 26, so the light shows behind the menu bar
/// (and around the notch) while menu titles and icons stay readable on top.
private let overlayLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)

@MainActor
final class OverlayWindow: NSWindow {
    let glow: GlowView

    init(screen: NSScreen) {
        glow = GlowView(frame: NSRect(origin: .zero, size: screen.frame.size),
                        builtIn: CGDisplayIsBuiltin(screen.displayID) != 0)
        // No `screen:` argument, so contentRect is in global coordinates.
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        canHide = false   // the Dock click hides the app to return focus; the light must stay
        animationBehavior = .none
        level = overlayLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        sharingType = Settings.shared.hideFromCapture ? .none : .readOnly
        contentView = glow
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Keeps one overlay window per selected display and rebuilds them when displays change.
@MainActor
final class OverlayController {
    private var windows: [CGDirectDisplayID: OverlayWindow] = [:]
    private var lastScope = Settings.shared.displays
    private var teardownWork: DispatchWorkItem?
    private var locked = false

    init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        nc.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        nc.addObserver(forName: NowPlayingMonitor.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wakeAll() }
        }
        // A light resting while nothing played wakes the moment sound comes back.
        nc.addObserver(forName: BeatState.soundDidStart, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Captured now, heard up to 3 s later (AirPlay): keep drawing until it arrives.
                LightEngine.shared.stayAwake(until: CACurrentMediaTime() + 3.5)
                self?.wakeAll()
            }
        }
        nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let w = note.object as? OverlayWindow else { return }
                w.glow.setVisibleOnScreen(self?.locked == false && w.occlusionState.contains(.visible))
            }
        }
        // Entering or leaving a fullscreen Space can drop us behind; re-assert right away and once
        // the transition animation has settled.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reassert()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.reassert() }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        // Nothing to see on the lock screen: stop drawing until unlocked.
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setLocked(true) }
        }
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setLocked(false) }
        }
        rebuild()
    }

    private func setLocked(_ value: Bool) {
        locked = value
        for w in windows.values { w.glow.setVisibleOnScreen(!value && w.occlusionState.contains(.visible)) }
    }

    private func wantedScreens() -> [NSScreen] {
        // NSScreen.screens[0] is always the display with the menu bar.
        Settings.shared.displays == .main ? Array(NSScreen.screens.prefix(1)) : NSScreen.screens
    }

    private func settingsChanged() {
        if Settings.shared.enabled {
            teardownWork?.cancel()
            teardownWork = nil
            if windows.isEmpty { rebuild() }
        } else if !windows.isEmpty && teardownWork == nil {
            // Let the light fade out, then remove the windows entirely: off means nothing drawn.
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !Settings.shared.enabled else { return }
                    self.teardownWork = nil
                    self.removeAll()
                }
            }
            teardownWork = work
            // The fade has a 0.3 s time constant; remove the windows only once it has fully finished.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
        }
        if Settings.shared.displays != lastScope {
            lastScope = Settings.shared.displays
            rebuild()
        }
        let sharing: NSWindow.SharingType = Settings.shared.hideFromCapture ? .none : .readOnly
        for w in windows.values {
            if w.sharingType != sharing { w.sharingType = sharing }
            w.glow.applySettings()
        }
    }

    private func wakeAll() {
        for w in windows.values { w.glow.wake() }
    }

    private func reassert() {
        for w in windows.values {
            w.level = overlayLevel
            w.orderFrontRegardless()
        }
    }

    private func removeAll() {
        for w in windows.values {
            w.glow.stop()
            w.orderOut(nil)
            w.contentView = nil
        }
        windows.removeAll()
    }

    func rebuild() {
        guard Settings.shared.enabled else { removeAll(); return }
        let screens = wantedScreens()
        let wanted = Set(screens.map(\.displayID))
        for (id, w) in windows where !wanted.contains(id) {
            w.glow.stop()
            w.orderOut(nil)
            w.contentView = nil
            windows[id] = nil
        }
        for screen in screens {
            if let w = windows[screen.displayID] {
                if w.frame != screen.frame { w.setFrame(screen.frame, display: true) }
                w.glow.screenChanged()
            } else {
                let w = OverlayWindow(screen: screen)
                windows[screen.displayID] = w
                if locked { w.glow.setVisibleOnScreen(false) }
                w.orderFrontRegardless()
            }
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
