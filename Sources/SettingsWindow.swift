import AppKit
import ServiceManagement
import SwiftUI

/// Mirrors `Settings` for SwiftUI: every binding writes straight through, and outside changes (the
/// menu, the Dock) refresh it.
@MainActor
final class SettingsModel: ObservableObject {
    @Published private(set) var tick = 0
    @Published var launchStatus = SMAppService.mainApp.status
    @Published var beatStatus = MusicAudioTap.Status.off
    @Published var latencyMs = 0
    @Published var palette: [NSColor] = []
    let player: NowPlayingMonitor
    let audio: MusicAudioTap
    private var timer: Timer?

    init(player: NowPlayingMonitor, audio: MusicAudioTap) {
        self.player = player
        self.audio = audio
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tick += 1
                self.palette = self.player.palette
            }
        }
        NotificationCenter.default.addObserver(forName: NowPlayingMonitor.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.palette = self?.player.palette ?? [] }
        }
        palette = player.palette
    }

    /// Status lines refresh while the window is open, and only then.
    func setVisible(_ visible: Bool) {
        timer?.invalidate()
        timer = nil
        guard visible else { return }
        refresh()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func refresh() {
        launchStatus = SMAppService.mainApp.status
        beatStatus = audio.status
        let audio = self.audio
        DispatchQueue.global(qos: .utility).async {
            let ms = Int((audio.detectedLatency * 1000).rounded())
            DispatchQueue.main.async { MainActor.assumeIsolated { self.latencyMs = ms } }
        }
    }

    func binding<T>(_ key: ReferenceWritableKeyPath<Settings, T>) -> Binding<T> {
        _ = tick
        return Binding(get: { Settings.shared[keyPath: key] }, set: { Settings.shared[keyPath: key] = $0 })
    }

    var isTranslocated: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            let alert = NSAlert()
            alert.messageText = on ? "BeatBorder couldn't be added to your login items" : "BeatBorder couldn't be removed from your login items"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Open Login Items Settings")
            if alert.runModal() == .alertSecondButtonReturn { SMAppService.openSystemSettingsLoginItems() }
        }
        launchStatus = SMAppService.mainApp.status
    }
}

/// The Settings window (⌘, or the menu's Settings…). Every option, reachable by keyboard and VoiceOver.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: SettingsModel
    private var window: NSWindow?

    init(player: NowPlayingMonitor, audio: MusicAudioTap) {
        model = SettingsModel(player: player, audio: audio)
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "BeatBorder Settings"
            w.isReleasedWhenClosed = false
            w.delegate = self
            let host = NSHostingView(rootView: SettingsView(model: model))
            w.contentView = host
            w.setContentSize(NSSize(width: 480, height: 720))
            w.center()
            w.setFrameAutosaveName("BeatBorderSettings")
            window = w
        }
        model.setVisible(true)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.setVisible(false)
        // Drop the SwiftUI tree so nothing keeps running while the window is closed.
        window?.contentView = nil
        window = nil
    }
}

private struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @AppStorage("hideStarPrompt") private var hideStarPrompt = false
    @AppStorage("autoCheckUpdates") private var autoCheckUpdates = true

    var body: some View {
        let s = Settings.shared
        Form {
            Section("General") {
                Toggle("Light on", isOn: model.binding(\.enabled))
                Picker("Music from", selection: model.binding(\.musicSource)) {
                    ForEach(MusicSource.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                launchAtLogin
                Toggle("Show in Dock", isOn: model.binding(\.showInDock))
                    .help("Click the Dock icon to turn the light on or off.")
                Toggle("Mini player", isOn: model.binding(\.miniPlayer))
            }

            Section("Light") {
                Picker("Animation", selection: model.binding(\.mode)) {
                    ForEach(AnimationMode.allCases, id: \.self) { m in
                        VStack(alignment: .leading) {
                            Text(m.title)
                            Text(m.subtitle).font(.caption).foregroundStyle(.secondary)
                        }.tag(m)
                    }
                }
                .pickerStyle(.inline)
                Picker("Colors", selection: model.binding(\.colorSource)) {
                    ForEach(ColorSource.allCases, id: \.self) { c in
                        HStack {
                            Swatch(colors: swatchColors(c))
                            Text(c.title)
                        }.tag(c)
                    }
                }
                Picker("Color match", selection: model.binding(\.colorStyle)) {
                    ForEach(ColorStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(s.colorStyle.subtitle).font(.caption).foregroundStyle(.secondary)
                if s.colorSource == .album && s.colorStyle == .trueMatch {
                    Toggle("Use accent colors on white covers", isOn: model.binding(\.whiteCoverAccents))
                        .help("Uses the cover’s accent colors across the rim when white covers most of the artwork.")
                }
                if s.colorSource == .custom {
                    ColorPicker("Gradient start", selection: colorBinding(\.customA), supportsOpacity: false)
                    ColorPicker("Gradient end", selection: colorBinding(\.customB), supportsOpacity: false)
                }
                LabeledSlider(title: "Glow", value: model.binding(\.intensity), range: 0.2...1.5) { "\(Int(($0 / 1.5 * 100).rounded())) %" }
                LabeledSlider(title: s.mode == .lumn ? "Thickness" : "Width", value: model.binding(\.thickness), range: 20...500) { "\(Int($0.rounded())) pt" }
                Toggle("Moving lights", isOn: model.binding(\.movingLights))
                    .disabled(s.mode == .lumn || s.mode == .constellation)
                    .help(s.mode == .lumn || s.mode == .constellation ? "Used by the neon modes." : "Bright lights that travel around the rim.")
                Toggle("Equalizer edges", isOn: model.binding(\.equalizer))
                    .disabled(s.mode == .lumn || s.mode == .constellation)
                    .help(s.mode == .lumn || s.mode == .constellation ? "Used by the neon modes." : "Bass at the bottom of the screen, highs at the top.")
            }

            Section("Performance") {
                Picker("Quality", selection: model.binding(\.quality)) {
                    ForEach(Quality.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text(qualityNote(s.quality)).font(.caption).foregroundStyle(.secondary)
                Picker("Frame rate", selection: model.binding(\.frameRateLimit)) {
                    ForEach(FrameRateLimit.allCases) { r in Text(r.title).tag(r) }
                }
                Text(frameRateNote(s.frameRateLimit)).font(.caption).foregroundStyle(.secondary)
                Picker("Resolution", selection: model.binding(\.resolution)) {
                    ForEach(RenderResolution.allCases) { r in Text(r.title).tag(r) }
                }
                Text(resolutionNote(s.resolution)).font(.caption).foregroundStyle(.secondary)
            }

            Section("Theme") {
                Text("Save your look as a small JSON file, or import one someone shared. Themes carry colors, animation, width, glow, quality, frame rate, resolution and beat feel; permissions and displays stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Export Theme…") { ThemeIO.export(BeatBorderTheme(settings: s)) }
                    Button("Import Theme…") {
                        if let theme = ThemeIO.importTheme() { theme.apply(to: s) }
                    }
                }
            }

            Section("Beat") {
                LabeledSlider(title: "Beat punch", value: model.binding(\.sensitivity), range: 0...1) { v in
                    v < 0.01 ? "No flashes" : "\(Int((v * 100).rounded())) %"
                }
                LabeledSlider(title: "Beat timing", value: model.binding(\.syncOffset), range: -100...300) { value in
                    let ms = Int(value.rounded())
                    if ms == 0 { return "Automatic" }
                    return "\(abs(ms)) ms \(ms < 0 ? "earlier" : "later")"
                }
                HStack {
                    Button("5 ms Earlier") { s.syncOffset = max(-100, (s.syncOffset / 5).rounded() * 5 - 5) }
                        .disabled(s.syncOffset <= -100)
                    Button("5 ms Later") { s.syncOffset = min(300, (s.syncOffset / 5).rounded() * 5 + 5) }
                        .disabled(s.syncOffset >= 300)
                    Button("Reset") { s.syncOffset = 0 }.disabled(s.syncOffset == 0)
                }
                Text(latencyNote).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(beatStatusText).foregroundStyle(.secondary)
                    Spacer()
                    if model.beatStatus == .denied {
                        Button("Open Privacy Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                        }
                    }
                }
            }

            Section("Displays") {
                Picker("Show on", selection: model.binding(\.displays)) {
                    ForEach(DisplayScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                let edr = NSScreen.screens.contains { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 }
                Toggle("HDR glow", isOn: model.binding(\.hdr))
                    .disabled(!edr)
                    .help(edr ? "Lets the glow get brighter than white on XDR and HDR displays. Uses more power."
                              : "No HDR-capable display connected.")
                Toggle("Hide glow in screen recordings", isOn: model.binding(\.hideFromCapture))
                    .help("Best effort: some recording apps capture every window regardless.")
            }

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $autoCheckUpdates)
                HStack {
                    Text("BeatBorder checks GitHub for a newer release once a day.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check for Updates…") { Updater.shared.checkForUpdates(manual: true) }
                }
            }

            Section {
                Toggle("Reduce flashing", isOn: model.binding(\.reduceFlashing))
            } header: {
                Text("Accessibility")
            } footer: {
                Text("The light never flashes more than three times a second. Reduce Flashing makes every change gentle; it's also on whenever Reduce Motion or Dim Flashing Lights is on in System Settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !hideStarPrompt {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "star")
                            .foregroundStyle(.secondary)
                        Link("Star BeatBorder on GitHub", destination: URL(string: "https://github.com/johansimn/BeatBorder")!)
                        Spacer()
                        Button("Dismiss") { hideStarPrompt = true }
                            .buttonStyle(.link)
                    }
                    .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 500)
    }

    @ViewBuilder private var launchAtLogin: some View {
        let status = model.launchStatus
        Toggle("Launch at login", isOn: Binding(get: { status == .enabled || status == .requiresApproval },
                                                set: { model.setLaunchAtLogin($0) }))
            .disabled(model.isTranslocated)
        if model.isTranslocated {
            Text("Move BeatBorder to your Applications folder to launch it at login.")
                .font(.caption).foregroundStyle(.secondary)
        } else if status == .requiresApproval {
            HStack {
                Text("Needs your approval in System Settings.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
            }
        }
    }

    private var latencyNote: String {
        let name = model.player.activePlayer.name
        if model.latencyMs > 0 {
            return "\(name)'s output delay of \(model.latencyMs) ms is compensated automatically. Use Beat Timing to move the flash earlier or later."
        }
        return "The output delay of your speakers or headphones is compensated automatically. Use Beat Timing to move the flash earlier or later."
    }

    private var beatStatusText: String {
        let app = model.player.activePlayer.name
        switch model.beatStatus {
        case .listening: return "Listening to \(app)"
        case .waiting: return "Waiting for music"
        case .silent: return "Ready"
        case .denied: return "Needs audio access"
        case .off: return Settings.shared.mode.needsBeat ? "Off" : "Off (choose Music Sync, Constellation or Lumn)"
        case .failed(let message): return message
        }
    }

    private func qualityNote(_ q: Quality) -> String {
        switch q {
        case .low: return "Lower shader detail and half-resolution Native rendering. Easiest on the battery."
        case .normal: return "Standard shader detail and beat analysis."
        case .extreme: return "16-bit Display P3 color, highest shader detail and fastest beat analysis."
        }
    }

    private func frameRateNote(_ r: FrameRateLimit) -> String {
        switch r {
        case .infinite: return "No software cap. Runs at your display's maximum refresh rate while the light moves; slow rest states stay low. Low Power Mode and thermal limits still apply."
        default: return "Caps the light at \(r.rawValue) fps while music plays, limited by your display. Low Power Mode and thermal limits still apply."
        }
    }

    private func resolutionNote(_ r: RenderResolution) -> String {
        switch r {
        case .native: return "Matches your display's Retina backing resolution."
        case .k4, .k5, .k6, .k8: return "Renders the glow at \(r.title) and supersamples on smaller displays when needed. Uses more GPU memory."
        default: return "Renders the glow at \(r.title) and scales the long edge to it."
        }
    }

    private func swatchColors(_ c: ColorSource) -> [NSColor] {
        switch c {
        case .album: return model.palette.isEmpty ? LightEngine.fallbackPalette : model.palette
        case .custom: return [Settings.shared.customA, Settings.shared.customB]
        default: return c.preset ?? []
        }
    }

    private func colorBinding(_ key: ReferenceWritableKeyPath<Settings, NSColor>) -> Binding<Color> {
        _ = model.tick
        return Binding(get: { Color(nsColor: Settings.shared[keyPath: key]) },
                       set: { Settings.shared[keyPath: key] = NSColor($0) })
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        LabeledContent {
            HStack {
                Slider(value: $value, in: range).labelsHidden()
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 64, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment: value = min(value + step, range.upperBound)
            case .decrement: value = max(value - step, range.lowerBound)
            @unknown default: break
            }
        }
    }
}

private struct Swatch: View {
    let colors: [NSColor]
    var body: some View {
        LinearGradient(colors: (colors.count == 1 ? colors + colors : colors).map { Color(nsColor: $0) },
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: 26, height: 12)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
