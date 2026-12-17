import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var overlays: OverlayController!
    private var player: NowPlayingMonitor!
    private let audio = MusicAudioTap()
    private var miniPlayer: MiniPlayerController!
    private var menu: StatusMenu!
    private var settingsWindow: SettingsWindowController!
    private var welcome: WelcomeWindowController?
    private var sigterm: DispatchSourceSignal?
    private var lastTrackKey: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opening the app (from the Dock, Finder or at login) always means "light on".
        if !Settings.shared.enabled { Settings.shared.enabled = true }
        // Someone upgrading already granted everything: no welcome window for them.
        if !Settings.shared.onboardingDone, Settings.shared.hasEarlierPreferences { Settings.shared.onboardingDone = true }
        NSApp.mainMenu = makeMainMenu()
        player = NowPlayingMonitor()
        miniPlayer = MiniPlayerController(player: player)
        overlays = OverlayController()
        settingsWindow = SettingsWindowController(player: player, audio: audio)
        menu = StatusMenu(player: player, audio: audio, miniPlayer: miniPlayer) { [weak self] in self?.showSettings() }

        let center = NotificationCenter.default
        center.addObserver(forName: NowPlayingMonitor.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playerChanged() }
        }
        center.addObserver(forName: NowPlayingMonitor.didSeek, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.audio.resetPhase() }
        }
        center.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        // Allowed audio access in System Settings and came back: try again right away.
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.audio.retryIfDenied() }
        }
        settingsChanged()

        if !Settings.shared.onboardingDone { showWelcome() }

        // Automatic update check: at most once a day, silent when offline or up to date.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            MainActor.assumeIsolated { Updater.shared.autoCheckIfDue() }
        }

        // A tap left behind in coreaudiod outlives the process, so tear it down on `kill` too.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        sigterm = source
    }

    func applicationWillTerminate(_ notification: Notification) {
        audio.stopNow()
    }

    /// Clicking the Dock icon toggles the light and hands focus straight back to whatever you were
    /// using. Opening BeatBorder any other way (Spotlight, Finder, Launchpad) while it runs turns the
    /// light on, never off.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if welcome != nil { welcome?.show(); return false }
        let pid = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let fromDock = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier } == "com.apple.dock"
        if fromDock {
            Settings.shared.enabled.toggle()
            DispatchQueue.main.async { NSApp.hide(nil) }
        } else {
            if !Settings.shared.enabled { Settings.shared.enabled = true }
            showSettings()
        }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        let on = Settings.shared.enabled
        m.addItem(withTitle: on ? "Turn Light Off" : "Turn Light On", action: #selector(toggleLight), keyEquivalent: "").target = self
        m.addItem(withTitle: "Settings…", action: #selector(showSettingsAction), keyEquivalent: "").target = self
        return m
    }

    @objc private func toggleLight() { Settings.shared.enabled.toggle() }
    @objc private func showSettingsAction() { showSettings() }
    @objc private func checkForUpdatesAction() { Updater.shared.checkForUpdates(manual: true) }

    private func showSettings() {
        settingsWindow.show()
    }

    private func showWelcome() {
        let w = WelcomeWindowController(player: player, audio: audio) { [weak self] in
            self?.welcome = nil
            self?.settingsChanged()
        }
        welcome = w
        w.show()
    }

    @objc private func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "A neon rim light that moves with your music.",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
        ])
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let app = NSMenu()
        app.addItem(withTitle: "About BeatBorder", action: #selector(showAbout), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettingsAction), keyEquivalent: ",").target = self
        app.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdatesAction), keyEquivalent: "").target = self
        app.addItem(withTitle: "Turn Light On or Off", action: #selector(toggleLight), keyEquivalent: "l").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide BeatBorder", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit BeatBorder", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app
        // Standard Edit menu so ⌘C/⌘V/⌘W work in the Settings window's fields.
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        return main
    }

    private var lastDockState: (shown: Bool, on: Bool)?

    private func updateDock() {
        let s = Settings.shared
        let state = (shown: s.showInDock, on: s.enabled)
        if lastDockState?.shown != state.shown {
            NSApp.setActivationPolicy(state.shown ? .regular : .accessory)
        }
        if state.shown, lastDockState?.on != state.on || lastDockState?.shown != state.shown {
            NSApp.applicationIconImage = AppIcon.dockImage(on: state.on, size: 256)
        }
        lastDockState = state
    }

    private func playerChanged() {
        updatePalette()
        let t = player.track
        let key = t.map { "\($0.player.rawValue):\($0.id)" }
        if key != lastTrackKey {
            lastTrackKey = key
            audio.resetTempo()
        }
        audio.setPlayerPlaying(t?.isPlaying ?? false)
    }

    private func settingsChanged() {
        let s = Settings.shared
        updateDock()
        updatePalette()
        audio.setAnalysisHop(s.quality.analysisHop)
        audio.setSyncOffset(milliseconds: s.syncOffset)
        // Only capture audio while it's actually used (and never before the welcome window asks).
        if s.enabled && s.mode.needsBeat && (s.onboardingDone || welcome?.wantsAudio == true) { audio.start() } else { audio.stop() }
        player.updatePolling()
    }

    private func updatePalette() {
        let s = Settings.shared
        // Lumn takes the selected two colors exactly as chosen: 60% primary, 40% secondary. The
        // neon palette helpers add midpoints and lift dark colors, which would turn Lumn's two
        // colors pastel and shift its hues.
        if s.mode == .lumn {
            switch s.colorSource {
            case .album:
                if player.albumPalette.isEmpty { LightEngine.shared.setPalette(LightEngine.fallbackPalette) }
                else { LightEngine.shared.setAlbumPalette(player.displayPalette) }
            case .custom:
                LightEngine.shared.setPalette([s.customA, s.customB])
            default:
                LightEngine.shared.setPalette(s.colorSource.preset ?? LightEngine.fallbackPalette)
            }
            return
        }
        switch s.colorSource {
        case .album:
            if player.albumPalette.isEmpty {
                LightEngine.shared.setPalette(Palette.blendable(LightEngine.fallbackPalette, style: s.colorStyle))
            } else {
                LightEngine.shared.setAlbumPalette(player.displayPalette)
            }
        case .custom:
            // Your own colours, lifted just enough to glow without washing deep colors to pastel.
            let cols = [s.customA, s.customB].map { Palette.glowing($0, style: s.colorStyle) }
            LightEngine.shared.setPalette(Palette.blendable(cols, style: s.colorStyle))
        default:
            let preset = s.colorSource.preset ?? LightEngine.fallbackPalette
            LightEngine.shared.setPalette(Palette.blendable(preset, style: s.colorStyle))
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(Settings.shared.showInDock ? .regular : .accessory)
    app.run()
}
