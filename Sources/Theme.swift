import AppKit
import UniformTypeIdentifiers

/// A portable BeatBorder look. Export it from Settings, edit the JSON, or share it with someone
/// else and import it on their Mac. Only appearance and beat-feel values travel; permissions,
/// displays and login items stay on the Mac.
struct BeatBorderTheme: Codable {
    var version = 1
    var name = "My BeatBorder"
    var mode = AnimationMode.musicSync.rawValue
    var colorSource = ColorSource.album.rawValue
    var colorStyle = ColorStyle.vibrant.rawValue
    var intensity = 0.85
    var thickness = 60.0
    var sensitivity = 0.6
    var quality = Quality.extreme.rawValue
    var frameRateLimit: String?
    var resolution: String?
    var equalizer = true
    var movingLights = true
    var reduceFlashing = false
    var whiteCoverAccents = false
    var syncOffset = 0.0
    var customA = "#FF3CAC"
    var customB = "#2B86C5"
    var hdr: Bool?

    init() {}

    init(settings: Settings = .shared, name: String = "My BeatBorder") {
        self.name = name
        mode = settings.mode.rawValue
        colorSource = settings.colorSource.rawValue
        colorStyle = settings.colorStyle.rawValue
        intensity = settings.intensity
        thickness = settings.thickness
        sensitivity = settings.sensitivity
        quality = settings.quality.rawValue
        frameRateLimit = settings.frameRateLimit.rawValue
        resolution = settings.resolution.rawValue
        equalizer = settings.equalizer
        movingLights = settings.movingLights
        reduceFlashing = settings.reduceFlashing
        whiteCoverAccents = settings.whiteCoverAccents
        syncOffset = settings.syncOffset
        customA = settings.customA.encodedString
        customB = settings.customB.encodedString
        hdr = settings.hdr
    }

    /// Applies the theme, clamping values so a hand-edited file cannot make the light unusable.
    func apply(to settings: Settings = .shared) {
        if let m = AnimationMode(rawValue: mode) { settings.mode = m }
        if let c = ColorSource(rawValue: colorSource) { settings.colorSource = c }
        if let c = ColorStyle(rawValue: colorStyle) { settings.colorStyle = c }
        if let q = Quality(rawValue: quality) { settings.quality = q }
        if let raw = frameRateLimit, let f = FrameRateLimit(rawValue: raw) { settings.frameRateLimit = f }
        if let raw = resolution, let r = RenderResolution(rawValue: raw) { settings.resolution = r }
        settings.intensity = min(max(intensity, 0.2), 1.5)
        settings.thickness = min(max(thickness, 20), 500)
        settings.sensitivity = min(max(sensitivity, 0), 1)
        settings.syncOffset = min(max(syncOffset, -100), 300)
        settings.equalizer = equalizer
        settings.movingLights = movingLights
        settings.reduceFlashing = reduceFlashing
        settings.whiteCoverAccents = whiteCoverAccents
        if let c = NSColor(encodedString: customA) { settings.customA = c }
        if let c = NSColor(encodedString: customB) { settings.customB = c }
        if let hdr { settings.hdr = hdr }
    }
}

@MainActor
enum ThemeIO {
    static func export(_ theme: BeatBorderTheme) {
        let panel = NSSavePanel()
        panel.title = "Export BeatBorder Theme"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = safeName(theme.name) + ".beatborder.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(theme).write(to: url, options: .atomic)
        } catch {
            alert("Couldn't export the theme", error.localizedDescription)
        }
    }

    static func importTheme() -> BeatBorderTheme? {
        let panel = NSOpenPanel()
        panel.title = "Import BeatBorder Theme"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let theme = try JSONDecoder().decode(BeatBorderTheme.self, from: Data(contentsOf: url))
            guard theme.version == 1 else {
                alert("This theme needs a newer BeatBorder", "The file uses theme version \(theme.version); this build understands version 1.")
                return nil
            }
            return theme
        } catch {
            alert("Couldn't read that theme", "Choose a .beatborder.json file exported from BeatBorder.\n\n\(error.localizedDescription)")
            return nil
        }
    }

    private static func safeName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = trimmed.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return safe.isEmpty ? "BeatBorder Theme" : safe
    }

    private static func alert(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: "OK")
        a.runModal()
    }
}
