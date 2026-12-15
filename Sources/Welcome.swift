import AppKit
import ServiceManagement
import SwiftUI

/// First-run welcome: explains the two permissions before macOS asks for them, asks for each one
/// only when you press its button, and shows whether it worked. Nothing is asked of Spotify, Apple
/// Music or the audio system until then.
@MainActor
final class WelcomeWindowController: NSObject, NSWindowDelegate {
    private let model: WelcomeModel
    private var window: NSWindow?
    private let done: () -> Void

    /// The audio step has been reached, so capture may start.
    var wantsAudio: Bool { model.audioRequested }

    init(player: NowPlayingMonitor, audio: MusicAudioTap, done: @escaping () -> Void) {
        self.done = done
        model = WelcomeModel(player: player, audio: audio)
        super.init()
        model.finish = { [weak self] in self?.finish() }
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = NSHostingView(rootView: WelcomeView(model: model))
            w.center()
            window = w
        }
        model.startPolling()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Closing the window counts as done: BeatBorder asks again in context if something's missing.
        finish(closing: true)
    }

    private func finish(closing: Bool = false) {
        guard window != nil else { return }
        model.stopPolling()
        Settings.shared.onboardingDone = true
        let w = window
        window = nil
        if !closing { w?.close() }
        w?.contentView = nil
        done()
    }
}

@MainActor
final class WelcomeModel: ObservableObject {
    enum Step: Equatable { case idle, working, done, problem(String) }

    @Published var playerStep = Step.idle
    @Published var audioStep = Step.idle
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var audioRequested = false
    var finish: () -> Void = {}

    let player: NowPlayingMonitor
    let audio: MusicAudioTap
    private var timer: Timer?

    init(player: NowPlayingMonitor, audio: MusicAudioTap) {
        self.player = player
        self.audio = audio
    }

    var installedPlayers: [PlayerKind] { PlayerKind.allCases.filter(\.isInstalled) }

    func startPolling() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        guard audioRequested else { return }
        switch audio.status {
        case .listening: audioStep = .done
        case .denied: audioStep = .problem("macOS didn't allow it. Turn on BeatBorder in System Settings → Privacy & Security → Screen & System Audio Recording.")
        case .failed(let message): audioStep = .problem(message)
        case .waiting, .silent:
            if case .working = audioStep { audioStep = .problem("Allowed? Press play in \(player.activePlayer.name) and the light starts moving.") }
        case .off: break
        }
    }

    /// Step 1: ask to read the music app(s) that are running; open one if none is.
    func allowPlayer() {
        player.beginQuerying()
        let running = installedPlayers.filter(\.isRunning)
        guard !running.isEmpty else {
            if installedPlayers.isEmpty {
                playerStep = .problem("Install Spotify or use Apple Music, then come back.")
            } else {
                player.openPlayer()
                playerStep = .problem("Opening \(player.preferredPlayer?.name ?? "your music app")… press Allow again once it's open.")
            }
            return
        }
        playerStep = .working
        var remaining = running.count
        var granted = false, denied = false
        for kind in running {
            player.requestPermission(for: kind) { [weak self] status in
                guard let self else { return }
                if status == .granted { granted = true } else if status == .denied { denied = true }
                remaining -= 1
                guard remaining == 0 else { return }
                if granted {
                    self.playerStep = .done
                    self.player.refreshAll()
                } else if denied {
                    self.playerStep = .problem("macOS didn't allow it. Turn on BeatBorder in System Settings → Privacy & Security → Automation.")
                } else {
                    self.playerStep = .problem("No answer yet. Try again, or allow it in System Settings → Privacy & Security → Automation.")
                }
            }
        }
    }

    /// Step 2: start listening, which brings up macOS's System Audio Recording prompt.
    func allowAudio() {
        audioRequested = true
        audioStep = .working
        if Settings.shared.mode != .musicSync { Settings.shared.mode = .musicSync }
        // settingsChanged starts the tap now that the audio step is reached.
        NotificationCenter.default.post(name: Settings.didChange, object: Settings.shared)
        audio.start()
        audio.requestAccess()
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            log.error("Launch at login: \(error.localizedDescription, privacy: .public)")
        }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}

private struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text("Welcome to BeatBorder").font(.system(size: 26, weight: .bold))
                Text("A neon glow around your screen in the colors of what's playing, moving with the music. Two quick permissions make it work.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            StepRow(number: 1, title: "See what's playing",
                    detail: "BeatBorder reads the song and its album art from \(appList), and lets you play, pause and skip from the menu bar.",
                    step: model.playerStep, buttonTitle: "Allow") { model.allowPlayer() }

            StepRow(number: 2, title: "Move with the beat",
                    detail: "BeatBorder listens to \(appList) only, live and in memory. Nothing is recorded or saved. macOS calls this System Audio Recording.",
                    step: model.audioStep, buttonTitle: "Allow") { model.allowAudio() }

            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "power").font(.system(size: 15, weight: .semibold)).frame(width: 28, height: 28)
                    .background(.quaternary, in: Circle())
                    .accessibilityHidden(true)
                Toggle("Open BeatBorder when I log in", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    .toggleStyle(.switch)
                Spacer()
            }

            Spacer(minLength: 0)
            HStack {
                Text("Click the menu bar icon to turn the light on or off; right-click it for more.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { model.finish() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .padding(32)
        .frame(width: 520, height: 560)
    }

    private var appList: String {
        let names = model.installedPlayers.map(\.name)
        return names.isEmpty ? "Spotify or Apple Music" : names.joined(separator: " and ")
    }
}

private struct StepRow: View {
    let number: Int
    let title: String
    let detail: String
    let step: WelcomeModel.Step
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(step == .done ? Color.green.opacity(0.2) : Color.secondary.opacity(0.15))
                if step == .done {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.green)
                } else {
                    Text("\(number)").font(.system(size: 13, weight: .semibold))
                }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if case .problem(let message) = step {
                    Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            switch step {
            case .done: Text("Allowed").foregroundStyle(.secondary)
            case .working: ProgressView().controlSize(.small)
            default: Button(buttonTitle, action: action)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number): \(title)")
    }
}
