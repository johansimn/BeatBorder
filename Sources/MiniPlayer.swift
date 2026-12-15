import AppKit
import SwiftUI

@MainActor
final class MiniPlayerModel: ObservableObject {
    @Published var track: TrackInfo?
    @Published var artwork: NSImage?
    @Published var accent: Color = .white
    @Published var playerRunning = false
    @Published var playerName = "Spotify"
    @Published var canOpen = true
    @Published var hovering = false
}

/// Small floating Liquid Glass now-playing card. Optional; toggled from Settings.
@MainActor
final class MiniPlayerController {
    private let player: NowPlayingMonitor
    private let model = MiniPlayerModel()
    private var panel: NSPanel?

    init(player: NowPlayingMonitor) {
        self.player = player
        NotificationCenter.default.addObserver(forName: NowPlayingMonitor.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sync()
                self?.applyVisibility()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepOnScreen() }
        }
        sync()
        applyVisibility()
    }

    private func sync() {
        model.track = player.track
        model.artwork = player.artwork
        model.playerRunning = player.isRunning
        model.playerName = (player.track?.player ?? player.preferredPlayer ?? player.activePlayer).name
        model.canOpen = player.preferredPlayer != nil
        model.accent = Color(nsColor: player.palette.first ?? .white)
    }

    /// Shown only while the light is on and the mini player is enabled. Hiding destroys the panel
    /// outright: a merely ordered-out SwiftUI window keeps its timeline (and the CPU) ticking.
    private func applyVisibility() {
        if Settings.shared.miniPlayer && Settings.shared.enabled {
            if panel == nil { panel = makePanel() }
            panel?.orderFrontRegardless()
        } else if let p = panel {
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
        }
    }

    /// After a display goes away, bring the player back onto a screen that exists.
    private func keepOnScreen() {
        guard let p = panel else { return }
        let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(p.frame.insetBy(dx: 40, dy: 30)) }
        if !onScreen, let screen = NSScreen.main {
            let v = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: v.maxX - p.frame.width - 20, y: v.maxY - p.frame.height - 24))
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 96),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.canHide = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.setAccessibilityLabel("BeatBorder mini player")
        let view = MiniPlayerView(model: model, player: player) { Settings.shared.miniPlayer = false }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        p.contentView = host
        if !p.setFrameUsingName("BeatBorderMiniPlayer"), let screen = NSScreen.main {
            let v = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: v.maxX - 340, y: v.maxY - 120))
        }
        p.setFrameAutosaveName("BeatBorderMiniPlayer")
        DispatchQueue.main.async { [weak self] in self?.keepOnScreen() }
        return p
    }
}

private struct MiniPlayerView: View {
    @ObservedObject var model: MiniPlayerModel
    let player: NowPlayingMonitor
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            artwork
            VStack(alignment: .leading, spacing: 4) {
                Text(model.track?.name ?? (model.playerRunning ? "Nothing playing" : "\(model.playerName) isn't open"))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(model.track?.artist ?? "BeatBorder")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if model.track != nil {
                    progress
                    controls
                } else if !model.playerRunning, model.canOpen {
                    Button("Open \(model.playerName)") { player.openPlayer() }
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
            .accessibilityElement(children: .contain)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(width: 320)
        .modifier(MiniPlayerChrome(accent: model.accent))
        .overlay(alignment: .topLeading) {
            if model.hovering {
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(6)
                .accessibilityLabel("Hide Mini Player")
                .transition(.opacity)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { model.hovering = h } }
        .contextMenu {
            Button("Hide Mini Player", action: close)
            if model.canOpen { Button("Open \(model.playerName)") { player.openPlayer() } }
        }
        .padding(1)
    }

    private var artwork: some View {
        Group {
            if let art = model.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: 70, height: 70)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: model.accent.opacity(0.45), radius: 10)
        .accessibilityHidden(true)
    }

    /// Ticks only while playing; a paused track shows a still bar and costs nothing.
    private var progress: some View {
        TimelineView(.animation(minimumInterval: 1, paused: model.track?.isPlaying != true)) { _ in
            progressBar
        }
    }

    private var progressBar: some View {
        let t = model.track
        let pos = t?.position(at: CACurrentMediaTime()) ?? 0
        let duration = t?.duration ?? 0
        let frac = duration > 0 ? pos / duration : 0
        return HStack(spacing: 6) {
            Text(format(pos)).monospacedDigit()
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.15))
                    Capsule().fill(model.accent).frame(width: g.size.width * min(max(frac, 0), 1))
                }
            }
            .frame(height: 4)
            Text(format(duration)).monospacedDigit()
        }
        .font(.system(size: 9, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(format(pos)) of \(format(duration))")
    }

    private var controls: some View {
        HStack(spacing: 18) {
            button("backward.fill", label: "Previous Track", size: 12) { player.previous() }
            let playing = model.track?.isPlaying == true
            button(playing ? "pause.fill" : "play.fill", label: playing ? "Pause" : "Play", size: 15) { player.playPause() }
            button("forward.fill", label: "Next Track", size: 12) { player.next() }
        }
        .padding(.top, 1)
    }

    private func button(_ symbol: String, label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: 22, height: 18)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private func format(_ s: Double) -> String {
        Duration.seconds(max(s, 0).rounded(.down)).formatted(.time(pattern: s >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

private struct MiniPlayerChrome: ViewModifier {
    let accent: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.tint(accent.opacity(0.18)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(accent.opacity(0.2), lineWidth: 1))
        }
    }
}
