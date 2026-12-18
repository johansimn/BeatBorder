import AppKit
import SwiftUI

// Renders the Mac app's own SwiftUI windows (Settings, Welcome, Mini Player) into PNGs without
// showing anything: the views sit in windows that are never ordered on screen, the process has no
// Dock icon, and its preferences live in their own domain (this binary's name), so neither the
// installed app's settings nor the music apps are touched. The ports' windows are compared
// against these renders. Usage: macui <outdir>  (built by tools/parity/macui.sh)

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.applicationIconImage = AppIcon.dockImage(on: true, size: 256)
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/beatborder-macui", isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

// Keep the harness from ever reading a music app: NowPlayingMonitor only polls once onboarding is done.
UserDefaults.standard.set(true, forKey: "enabled")   // as at launch; still inert while onboarding is not done
UserDefaults.standard.set(false, forKey: "onboardingDone")

@MainActor
func render<V: View>(_ view: V, size: NSSize, name: String, dark: Bool) {
    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    host.layoutSubtreeIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    window.close()
}

MainActor.assumeIsolated {
    let player = NowPlayingMonitor()
    let audio = MusicAudioTap()
    for dark in [true, false] {
        render(SettingsView(model: SettingsModel(player: player, audio: audio)), size: NSSize(width: 480, height: 2100),
               name: "settings", dark: dark)
        render(WelcomeView(model: WelcomeModel(player: player, audio: audio)), size: NSSize(width: 520, height: 560),
               name: "welcome", dark: dark)
        let mini = MiniPlayerModel()
        mini.track = TrackInfo(player: .spotify, id: "demo", name: "Midnight City", artist: "M83",
                               album: "Hurry Up, We're Dreaming", artworkURL: nil, isPlaying: true,
                               duration: 243, position: 81, fetchedAt: CACurrentMediaTime())
        mini.playerRunning = true
        if let cover = NSImage(contentsOfFile: "tools/render4k/assets/album.jpg") { mini.artwork = cover }
        render(MiniPlayerView(model: mini, player: player, close: {}), size: NSSize(width: 320, height: 96),
               name: "miniplayer", dark: dark)
    }
}
print("macui: wrote \(out.path)")
