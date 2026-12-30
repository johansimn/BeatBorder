import AppKit

/// How the rim light moves.
enum AnimationMode: String, CaseIterable {
    case musicSync, constellation, tide, flow, idle, still

    var title: String {
        switch self {
        case .musicSync: return "Music Sync"
        case .constellation: return "Constellation"
        case .tide: return "Tide"
        case .flow: return "Flow"
        case .idle: return "Calm"
        case .still: return "Still"
        }
    }

    var subtitle: String {
        switch self {
        case .musicSync: return "Pulses with the beat of what's playing"
        case .constellation: return "Stars link and twinkle around the rim with the beat"
        case .tide: return "Wide, soft album-color wash that swells to the beat"
        case .flow: return "Colors drift around the screen"
        case .idle: return "Slow, gentle breathing"
        case .still: return "A steady glow"
        }
    }

    /// Modes that listen to the music for beats (and need audio access).
    var needsBeat: Bool { self == .musicSync || self == .constellation || self == .tide }

    /// Laps per second of the travelling lights.
    var travelSpeed: Double {
        switch self {
        case .musicSync: return 0.045
        case .constellation: return 0.075
        case .tide: return 0.40
        case .flow: return 0.07
        case .idle: return 0.02
        case .still: return 0
        }
    }

    /// Revolutions of the color gradient around the screen per second.
    var flowSpeed: Double {
        switch self {
        case .musicSync: return 0.035
        case .constellation: return 0.018
        case .tide: return 0.47
        case .flow: return 0.06
        case .idle: return 0.012
        case .still: return 0
        }
    }
}

/// How album and effect colors are rendered around the screen.
enum ColorStyle: String, CaseIterable {
    case trueMatch, vibrant, trueNeutrals

    var title: String {
        switch self {
        case .trueMatch: return "True Match"
        case .vibrant: return "Vibrant"
        case .trueNeutrals: return "True Whites & Blacks"
        }
    }

    var subtitle: String {
        switch self {
        case .trueMatch: return "Faithful wide-gamut album colors without white haze"
        case .vibrant: return "Vivid, high-chroma color boost across the border"
        case .trueNeutrals: return "Faithful album colors with pure white and true black preserved exactly"
        }
    }
}

/// Where the glow colors come from.
enum ColorSource: String, CaseIterable {
    case album, custom, sunset, ocean, neon, aurora, mono, trueWhite, trueBlack

    var title: String {
        switch self {
        case .album: return "Album Art"
        case .custom: return "Custom Gradient"
        case .sunset: return "Sunset"
        case .ocean: return "Ocean"
        case .neon: return "Neon"
        case .aurora: return "Aurora"
        case .mono: return "Moonlight"
        case .trueWhite: return "True White"
        case .trueBlack: return "True Black"
        }
    }

    var preset: [NSColor]? {
        func c(_ hex: UInt32) -> NSColor { NSColor(hex: hex) }
        switch self {
        case .album, .custom: return nil
        case .sunset: return [c(0xFF5E62), c(0xFF9966), c(0xFFC371), c(0xFF4E8A)]
        case .ocean: return [c(0x00C6FF), c(0x0072FF), c(0x00F5D4), c(0x3A86FF)]
        case .neon: return [c(0xFF00E5), c(0x00F0FF), c(0x7B2FFF), c(0xFF2E63)]
        case .aurora: return [c(0x00FFA3), c(0x03E1FF), c(0xDC1FFF), c(0x00FF6A)]
        case .mono: return [c(0x9BB4FF), c(0x6E8EFF), c(0xC2D1FF), c(0x88A5FF)]
        case .trueWhite: return [c(0xFFFFFF)]
        case .trueBlack: return [c(0x000000)]
        }
    }
}

/// Rendering and analysis quality. Low saves battery, Extreme spares nothing.
enum Quality: String, CaseIterable {
    case low, normal, extreme

    var title: String {
        switch self {
        case .low: return "Battery Saver"
        case .normal: return "Balanced"
        case .extreme: return "Maximum"
        }
    }

    /// Frame rate while music drives the light (Extreme uses ProMotion when the display has it).
    var musicFrameRate: Float {
        switch self {
        case .low: return 30
        case .normal: return 60
        case .extreme: return 120
        }
    }

    /// Pixels per point for the glow. The light is soft, so Low renders at half resolution on Retina.
    func renderScale(backing: CGFloat) -> CGFloat { self == .low ? 1 : backing }

    /// Audio analysis hop in samples (detection latency is about one hop).
    var analysisHop: Int {
        switch self {
        case .low: return 512
        case .normal: return 256
        case .extreme: return 128
        }
    }

    /// 0, 1, 2 for the shader.
    var level: Float {
        switch self {
        case .low: return 0
        case .normal: return 1
        case .extreme: return 2
        }
    }
}

/// Frame-rate cap while music drives the light. `infinite` leaves the rate to the display.
enum FrameRateLimit: String, CaseIterable, Identifiable, Sendable {
    case fps30 = "30"
    case fps60 = "60"
    case fps75 = "75"
    case fps90 = "90"
    case fps100 = "100"
    case fps120 = "120"
    case fps144 = "144"
    case fps165 = "165"
    case fps180 = "180"
    case fps240 = "240"
    case fps360 = "360"
    case fps480 = "480"
    case infinite

    var id: String { rawValue }

    /// Fixed cap in frames per second, or nil for no software cap.
    var fps: Float? { self == .infinite ? nil : Float(rawValue) }

    var title: String { self == .infinite ? "Infinite" : "\(rawValue) fps" }
}

/// Resolution of the glow textures. `native` matches the display's backing resolution.
enum RenderResolution: String, CaseIterable, Identifiable, Sendable {
    case native
    case p360 = "360p"
    case p480 = "480p"
    case p720 = "720p"
    case p1080 = "1080p"
    case k2 = "2k"
    case k4 = "4k"
    case k5 = "5k"
    case k6 = "6k"
    case k8 = "8k"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .native: return "Display (Native)"
        case .p360: return "360p"
        case .p480: return "480p"
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .k2: return "2K"
        case .k4: return "4K"
        case .k5: return "5K"
        case .k6: return "6K"
        case .k8: return "8K"
        }
    }

    /// Landscape target size in pixels for fixed presets.
    var pixelSize: (width: CGFloat, height: CGFloat)? {
        switch self {
        case .native: return nil
        case .p360: return (640, 360)
        case .p480: return (854, 480)
        case .p720: return (1280, 720)
        case .p1080: return (1920, 1080)
        case .k2: return (2560, 1440)
        case .k4: return (3840, 2160)
        case .k5: return (5120, 2880)
        case .k6: return (6016, 3384)
        case .k8: return (7680, 4320)
        }
    }

    var targetLongEdge: CGFloat? {
        guard let size = pixelSize else { return nil }
        return max(size.width, size.height)
    }

    /// Pixels per point for the glow texture on a display with `logicalSize` points backed at
    /// `backing` pixels per point. Fixed presets scale the screen's long edge to the preset's
    /// long edge, supersampling when the preset is larger than the display backing. Native
    /// follows the display and keeps the quality setting's Low rule.
    func renderScale(logicalSize: CGSize, backing: CGFloat, quality: Quality) -> CGFloat {
        guard let target = targetLongEdge else { return quality.renderScale(backing: backing) }
        let logical = max(logicalSize.width, logicalSize.height, 1)
        let base = max(backing, 1)
        let requested = target / logical
        let maxScale = max(base * 4, 4)
        return min(max(requested, 0.125), maxScale)
    }
}

/// Which app's music drives the light.
enum MusicSource: String, CaseIterable {
    case automatic, spotify, appleMusic

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        }
    }
}

enum DisplayScope: String, CaseIterable {
    case all, main

    var title: String { self == .all ? "All Displays" : "Main Display Only" }
}

/// The values the renderer reads every frame, cached so a frame never touches UserDefaults.
struct RenderSettings {
    var enabled = true
    var mode = AnimationMode.tide
    var colorStyle = ColorStyle.vibrant
    var intensity = 1.057655125899281
    var thickness = 136.0881294964029
    var sensitivity = 1.0
    var quality = Quality.extreme
    var frameRateLimit = FrameRateLimit.infinite
    var resolution = RenderResolution.native
    var equalizer = true
    var movingLights = true
    var reduceFlashing = false
}

/// UserDefaults-backed settings. Every change posts `Settings.didChange`.
final class Settings {
    static let shared = Settings()
    static let didChange = Notification.Name("BeatBorderSettingsDidChange")

    private let d = UserDefaults.standard

    /// Snapshot of the per-frame values, refreshed on every change.
    private(set) var render = RenderSettings()

    private init() {
        d.register(defaults: [
            "enabled": true,
            "mode": AnimationMode.tide.rawValue,
            "colorSource": ColorSource.album.rawValue,
            "colorStyle": ColorStyle.vibrant.rawValue,
            "whiteCoverAccents": true,
            "intensity": 1.057655125899281,
            "thickness": 136.0881294964029,
            "sensitivity": 1.0,
            "displays": DisplayScope.all.rawValue,
            "hdr": true,
            "customA": NSColor(hex: 0xFF3CAC).hexString,
            "customB": NSColor(hex: 0x2B86C5).hexString,
            "miniPlayer": false,
            "syncOffset": -10.0,
            "hideFromCapture": false,
            "movingLights": true,
            "equalizer": true,
            "showInDock": true,
            "quality": Quality.extreme.rawValue,
            "frameRateLimit": FrameRateLimit.infinite.rawValue,
            "resolution": RenderResolution.native.rawValue,
            "reduceFlashing": false,
            "musicSource": MusicSource.automatic.rawValue,
        ])
        refreshRender()
    }

    private func refreshRender() {
        render = RenderSettings(enabled: enabled, mode: mode, colorStyle: colorStyle, intensity: intensity,
                                thickness: thickness, sensitivity: sensitivity, quality: quality,
                                frameRateLimit: frameRateLimit, resolution: resolution,
                                equalizer: equalizer, movingLights: movingLights, reduceFlashing: reduceFlashing)
    }

    private func changed() {
        refreshRender()
        NotificationCenter.default.post(name: Settings.didChange, object: self)
    }

    var enabled: Bool {
        get { d.bool(forKey: "enabled") }
        set { d.set(newValue, forKey: "enabled"); changed() }
    }

    var mode: AnimationMode {
        get { AnimationMode(rawValue: d.string(forKey: "mode") ?? "") ?? .musicSync }
        set { d.set(newValue.rawValue, forKey: "mode"); changed() }
    }

    var colorSource: ColorSource {
        get { ColorSource(rawValue: d.string(forKey: "colorSource") ?? "") ?? .album }
        set { d.set(newValue.rawValue, forKey: "colorSource"); changed() }
    }

    var colorStyle: ColorStyle {
        get { ColorStyle(rawValue: d.string(forKey: "colorStyle") ?? "") ?? .vibrant }
        set { d.set(newValue.rawValue, forKey: "colorStyle"); changed() }
    }

    var whiteCoverAccents: Bool {
        get { d.bool(forKey: "whiteCoverAccents") }
        set { d.set(newValue, forKey: "whiteCoverAccents"); changed() }
    }

    /// Overall brightness of the glow, 0.2 ... 1.5.
    var intensity: Double {
        get { d.double(forKey: "intensity") }
        set { d.set(newValue, forKey: "intensity"); changed() }
    }

    /// Glow reach in points, 20 ... 500.
    var thickness: Double {
        get { d.double(forKey: "thickness") }
        set { d.set(newValue, forKey: "thickness"); changed() }
    }

    /// How hard beats hit the light ("Beat Punch"), 0 ... 1. 0 means no beat flashes at all.
    /// It never changes which sounds count as beats.
    var sensitivity: Double {
        get { d.double(forKey: "sensitivity") }
        set { d.set(newValue, forKey: "sensitivity"); changed() }
    }

    var displays: DisplayScope {
        get { DisplayScope(rawValue: d.string(forKey: "displays") ?? "") ?? .all }
        set { d.set(newValue.rawValue, forKey: "displays"); changed() }
    }

    /// Render in extended dynamic range so the glow can exceed SDR white on XDR displays.
    var hdr: Bool {
        get { d.bool(forKey: "hdr") }
        set { d.set(newValue, forKey: "hdr"); changed() }
    }

    var miniPlayer: Bool {
        get { d.bool(forKey: "miniPlayer") }
        set { d.set(newValue, forKey: "miniPlayer"); changed() }
    }

    /// Extra delay applied to beats, in milliseconds, for outputs that under-report latency.
    var syncOffset: Double {
        get { d.double(forKey: "syncOffset") }
        set { d.set(newValue, forKey: "syncOffset"); changed() }
    }

    /// Bright lights in the album's colors that travel around the band.
    var movingLights: Bool {
        get { d.bool(forKey: "movingLights") }
        set { d.set(newValue, forKey: "movingLights"); changed() }
    }

    var quality: Quality {
        get { Quality(rawValue: d.string(forKey: "quality") ?? "") ?? .extreme }
        set { d.set(newValue.rawValue, forKey: "quality"); changed() }
    }

    /// Cap for the active frame rate. Infinite leaves it to the display's maximum refresh rate.
    var frameRateLimit: FrameRateLimit {
        get { FrameRateLimit(rawValue: d.string(forKey: "frameRateLimit") ?? "") ?? .infinite }
        set { d.set(newValue.rawValue, forKey: "frameRateLimit"); changed() }
    }

    /// Resolution of the glow textures: the display's native backing or a fixed preset.
    var resolution: RenderResolution {
        get { RenderResolution(rawValue: d.string(forKey: "resolution") ?? "") ?? .native }
        set { d.set(newValue.rawValue, forKey: "resolution"); changed() }
    }

    /// Show a Dock icon that toggles the light when clicked (and can be kept in the Dock).
    var showInDock: Bool {
        get { d.bool(forKey: "showInDock") }
        set { d.set(newValue, forKey: "showInDock"); changed() }
    }

    /// The spectrum shapes the rim: bass at the bottom, highs at the top.
    var equalizer: Bool {
        get { d.bool(forKey: "equalizer") }
        set { d.set(newValue, forKey: "equalizer"); changed() }
    }

    /// Keep the glow out of screenshots and screen recordings.
    var hideFromCapture: Bool {
        get { d.bool(forKey: "hideFromCapture") }
        set { d.set(newValue, forKey: "hideFromCapture"); changed() }
    }

    /// Gentler light changes: no strobing, softer beats (also on with the system's Reduce Motion or
    /// Dim Flashing Lights).
    var reduceFlashing: Bool {
        get { d.bool(forKey: "reduceFlashing") }
        set { d.set(newValue, forKey: "reduceFlashing"); changed() }
    }

    var musicSource: MusicSource {
        get { MusicSource(rawValue: d.string(forKey: "musicSource") ?? "") ?? .automatic }
        set { d.set(newValue.rawValue, forKey: "musicSource"); changed() }
    }

    /// Preferences from an earlier version exist (so permissions were granted back then).
    var hasEarlierPreferences: Bool {
        let domain = d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "local.beatborder.app") ?? [:]
        return !Set(domain.keys).isDisjoint(with: ["mode", "colorSource", "intensity", "thickness", "sensitivity",
                                                   "quality", "enabled", "showInDock", "miniPlayer", "syncOffset"])
    }

    /// The welcome window has been completed (or skipped for someone upgrading).
    var onboardingDone: Bool {
        get { d.bool(forKey: "onboardingDone") }
        set { d.set(newValue, forKey: "onboardingDone"); changed() }
    }

    var customA: NSColor {
        get { NSColor(encodedString: d.string(forKey: "customA") ?? "") ?? .systemPink }
        set { d.set(newValue.encodedString, forKey: "customA"); changed() }
    }

    var customB: NSColor {
        get { NSColor(encodedString: d.string(forKey: "customB") ?? "") ?? .systemBlue }
        set { d.set(newValue.encodedString, forKey: "customB"); changed() }
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }

    convenience init?(hexString: String) {
        let s = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }

    convenience init?(encodedString: String) {
        if encodedString.hasPrefix("p3:") {
            let parts = encodedString.dropFirst(3).split(separator: ",").compactMap { Double($0) }
            guard parts.count == 3 else { return nil }
            self.init(displayP3Red: CGFloat(parts[0]), green: CGFloat(parts[1]), blue: CGFloat(parts[2]), alpha: 1)
            return
        }
        self.init(hexString: encodedString)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int((c.redComponent * 255).rounded())
        let g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    /// Preserves Display P3 wide-gamut coordinates when outside sRGB, falling back to `#RRGGBB`.
    var encodedString: String {
        if let ext = usingColorSpace(.extendedSRGB),
           ext.redComponent < -0.001 || ext.redComponent > 1.001
           || ext.greenComponent < -0.001 || ext.greenComponent > 1.001
           || ext.blueComponent < -0.001 || ext.blueComponent > 1.001,
           let p3 = usingColorSpace(.displayP3) {
            return String(format: "p3:%.5f,%.5f,%.5f", p3.redComponent, p3.greenComponent, p3.blueComponent)
        }
        return hexString
    }

    /// sRGB components as a SIMD vector.
    var rgb: SIMD3<Float> {
        let c = usingColorSpace(.sRGB) ?? usingColorSpace(.extendedSRGB) ?? self
        return SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
    }

    /// Display P3 components as a SIMD vector without sRGB gamut clipping.
    var p3: SIMD3<Float> {
        if let c = usingColorSpace(.displayP3) {
            return SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
        }
        return rgb
    }
}
