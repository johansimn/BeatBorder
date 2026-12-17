import AppKit

/// The menu bar icon and its menu. Clicking the icon turns the light on or off; right-click (or
/// Control/Option-click) opens the menu, which is rebuilt each time it opens. With VoiceOver on, a
/// click opens the menu (and "Show Menu" is offered as an accessibility action either way).
/// Everything beyond the essentials lives in the Settings window.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let player: NowPlayingMonitor
    private let audio: MusicAudioTap
    private let miniPlayer: MiniPlayerController
    private let openSettings: () -> Void
    private var editingColor: Int = 0

    init(player: NowPlayingMonitor, audio: MusicAudioTap, miniPlayer: MiniPlayerController, openSettings: @escaping () -> Void) {
        self.player = player
        self.audio = audio
        self.miniPlayer = miniPlayer
        self.openSettings = openSettings
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("BeatBorder")
            button.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "Show Menu") { [weak self] in self?.showMenu(); return true },
                NSAccessibilityCustomAction(name: "Turn Light On or Off") { Settings.shared.enabled.toggle(); return true },
            ])
        }
        menu.delegate = self
        menu.autoenablesItems = false
        updateIcon()
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateIcon() }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
        audio.retryIfDenied()
    }

    func menuDidClose(_ menu: NSMenu) {
        // Detach again so the next plain click toggles instead of opening the menu.
        item.menu = nil
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
            || event?.modifierFlags.contains(.option) == true
            || NSWorkspace.shared.isVoiceOverEnabled
        if wantsMenu {
            showMenu()
        } else {
            Settings.shared.enabled.toggle()
        }
    }

    func showMenu() {
        item.menu = menu
        item.button?.performClick(nil)
    }

    private func updateIcon() {
        let on = Settings.shared.enabled
        item.button?.image = AppIcon.menuBarImage(on: on)
        item.button?.setAccessibilityValue(on ? "Light on" : "Light off")
        item.button?.toolTip = on ? "BeatBorder is on — click to turn off, right-click for more"
                                  : "BeatBorder is off — click to turn on, right-click for more"
    }

    private func rebuild() {
        menu.removeAllItems()
        let s = Settings.shared

        menu.addItem(nowPlayingItem())
        if player.track != nil || player.isRunning { menu.addItem(controlsItem()) }
        menu.addItem(.separator())

        menu.addItem(toggle("Light On", s.enabled, key: "l") { Settings.shared.enabled.toggle() })

        let anim = NSMenu()
        for m in AnimationMode.allCases {
            let it = toggle(m.title, s.mode == m) { Settings.shared.mode = m }
            it.subtitle = m.subtitle
            anim.addItem(it)
        }
        menu.addItem(submenu("Animation", anim))

        let colors = NSMenu()
        for style in ColorStyle.allCases {
            let it = toggle(style.title, s.colorStyle == style) { Settings.shared.colorStyle = style }
            it.subtitle = style.subtitle
            colors.addItem(it)
        }
        colors.addItem(.separator())
        for c in ColorSource.allCases {
            let it = toggle(c.title, s.colorSource == c) { Settings.shared.colorSource = c }
            it.image = swatch(c == .album ? (player.palette.isEmpty ? LightEngine.fallbackPalette : player.palette)
                                : c == .custom ? [s.customA, s.customB] : c.preset ?? [])
            colors.addItem(it)
            if c == .custom || c == .album { colors.addItem(.separator()) }
        }
        colors.addItem(.separator())
        colors.addItem(action("Pick Gradient Start Color…") { [weak self] in self?.pickColor(0) })
        colors.addItem(action("Pick Gradient End Color…") { [weak self] in self?.pickColor(1) })
        menu.addItem(submenu("Colors", colors))
        menu.addItem(slider("Glow", value: s.intensity, range: 0.2...1.5,
                            format: { "\(Int(($0 / 1.5 * 100).rounded())) %" }) { Settings.shared.intensity = $0 })
        menu.addItem(.separator())

        menu.addItem(audioStatusItem())
        if player.automationDenied {
            menu.addItem(action("Allow BeatBorder to Read \(player.activePlayer.name)…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
            })
        }
        menu.addItem(.separator())
        menu.addItem(action("Check for Updates…") { Updater.shared.checkForUpdates(manual: true) })
        menu.addItem(action("Settings…", key: ",") { [weak self] in self?.openSettings() })
        let quit = NSMenuItem(title: "Quit BeatBorder", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    // MARK: Sections

    private func nowPlayingItem() -> NSMenuItem {
        let it = NSMenuItem()
        guard let t = player.track else {
            if player.isRunning {
                it.title = "\(player.activePlayer.name) isn't playing anything"
                it.isEnabled = false
            } else if let app = player.preferredPlayer {
                it.title = "Open \(app.name)"
                it.target = self
                it.action = #selector(runClosure(_:))
                it.representedObject = Closure { [weak self] in self?.player.openPlayer() }
            } else {
                it.title = "Install Spotify or Apple Music to sync with music"
                it.isEnabled = false
            }
            return it
        }
        let title = NSMutableAttributedString(string: t.name, attributes: [.font: NSFont.menuFont(ofSize: 13).bold])
        title.append(NSAttributedString(string: "\n\(t.artist)", attributes: [
            .font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        it.attributedTitle = title
        it.setAccessibilityLabel("Now playing: \(t.name) by \(t.artist)")
        if let art = player.artwork {
            let img = NSImage(size: NSSize(width: 34, height: 34), flipped: false) { rect in
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
                art.draw(in: rect)
                return true
            }
            it.image = img
        }
        it.isEnabled = false
        return it
    }

    private func controlsItem() -> NSMenuItem {
        let it = NSMenuItem()
        let playing = player.track?.isPlaying ?? false
        let specs: [(String, String, Selector)] = [
            ("backward.fill", "Previous Track", #selector(prev)),
            (playing ? "pause.fill" : "play.fill", playing ? "Pause" : "Play", #selector(playPause)),
            ("forward.fill", "Next Track", #selector(next)),
        ]
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 8
        for (i, spec) in specs.enumerated() {
            let b = NSButton(image: NSImage(systemSymbolName: spec.0, accessibilityDescription: spec.1)!, target: self, action: spec.2)
            b.isBordered = false
            b.bezelStyle = .regularSquare
            b.symbolConfiguration = .init(pointSize: i == 1 ? 17 : 14, weight: .semibold)
            b.setAccessibilityLabel(spec.1)
            b.toolTip = spec.1
            b.widthAnchor.constraint(equalToConstant: 38).isActive = true
            b.heightAnchor.constraint(equalToConstant: 30).isActive = true
            stack.addArrangedSubview(b)
        }
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 270, height: 34))
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        it.view = view
        return it
    }

    private func audioStatusItem() -> NSMenuItem {
        let it = NSMenuItem()
        it.isEnabled = false
        let app = player.activePlayer.name
        switch audio.status {
        case .listening:
            it.title = "Beat Sync: listening to \(app)"
            it.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        case .waiting:
            it.title = player.isRunning ? "Beat Sync: press play in \(app)" : "Beat Sync: waiting for music"
        case .silent:
            it.title = "Beat Sync: ready"
        case .denied:
            it.title = "Beat Sync needs audio access — Open Settings…"
            it.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            it.isEnabled = true
            it.target = self
            it.action = #selector(openAudioPrivacy)
        case .off:
            it.title = Settings.shared.mode.needsBeat ? "Beat Sync: off" : "Beat Sync: off (choose Music Sync, Constellation or Lumn)"
        case .failed(let message):
            it.title = "Beat Sync unavailable: \(message)"
            it.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        }
        return it
    }

    // MARK: Actions

    @objc private func prev() { player.previous() }
    @objc private func playPause() { player.playPause() }
    @objc private func next() { player.next() }

    @objc private func openAudioPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
    }

    private func pickColor(_ slot: Int) {
        editingColor = slot
        Settings.shared.colorSource = .custom
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.mode = .wheel
        panel.color = slot == 0 ? Settings.shared.customA : Settings.shared.customB
        panel.setTarget(self)
        panel.setAction(#selector(colorPicked(_:)))
        panel.title = slot == 0 ? "Gradient Start Color" : "Gradient End Color"
        NSApp.activate()
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    @objc private func colorPicked(_ panel: NSColorPanel) {
        if editingColor == 0 { Settings.shared.customA = panel.color } else { Settings.shared.customB = panel.color }
    }

    // MARK: Builders

    private final class Closure: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    @objc private func runClosure(_ sender: NSMenuItem) {
        (sender.representedObject as? Closure)?.run()
    }

    private func action(_ title: String, key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: #selector(runClosure(_:)), keyEquivalent: key)
        it.target = self
        it.representedObject = Closure(run)
        return it
    }

    private func toggle(_ title: String, _ on: Bool, key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
        let it = action(title, key: key, run)
        it.state = on ? .on : .off
        return it
    }

    private func submenu(_ title: String, _ sub: NSMenu) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.submenu = sub
        return it
    }

    private func slider(_ title: String, value: Double, range: ClosedRange<Double>,
                        format: ((Double) -> String)? = nil, _ onChange: @escaping (Double) -> Void) -> NSMenuItem {
        let it = NSMenuItem()
        it.view = SliderRow(title: title, value: value, range: range, format: format, onChange: onChange)
        return it
    }

    private func swatch(_ colors: [NSColor]) -> NSImage? {
        guard !colors.isEmpty else { return nil }
        return NSImage(size: NSSize(width: 26, height: 12), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            NSGradient(colors: colors.count == 1 ? colors + colors : colors)?.draw(in: path, angle: 0)
            NSColor.black.withAlphaComponent(0.15).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            return true
        }
    }
}

/// A labelled slider that lives inside a menu. Laid out with constraints so it mirrors in
/// right-to-left languages, and labelled for VoiceOver.
private final class SliderRow: NSView {
    private let onChange: (Double) -> Void
    private let format: ((Double) -> String)?
    private let slider: NSSlider
    private let valueLabel = NSTextField(labelWithString: "")

    init(title: String, value: Double, range: ClosedRange<Double>, format: ((Double) -> String)?,
         onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        self.format = format
        slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 270, height: 44))

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        valueLabel.textColor = .tertiaryLabelColor
        valueLabel.alignment = .right
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(changed)
        slider.setAccessibilityLabel(title)
        for v in [label, valueLabel, slider] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            valueLabel.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            slider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            slider.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
        ])
        updateValueLabel()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateValueLabel() {
        let text = format?(slider.doubleValue) ?? ""
        valueLabel.stringValue = text
        slider.setAccessibilityValueDescription(text.isEmpty ? nil : text)
    }

    @objc private func changed() {
        updateValueLabel()
        onChange(slider.doubleValue)
    }
}

private extension NSFont {
    var bold: NSFont { NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask) }
}
