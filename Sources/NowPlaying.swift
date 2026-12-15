import AppKit
import CoreServices

/// The music apps BeatBorder follows.
enum PlayerKind: String, CaseIterable, Sendable {
    case spotify, music

    var bundleID: String { self == .spotify ? "com.spotify.client" : "com.apple.Music" }
    var name: String { self == .spotify ? "Spotify" : "Apple Music" }
    /// Distributed notification the app posts whenever playback changes.
    var notification: Notification.Name {
        Notification.Name(self == .spotify ? "com.spotify.client.PlaybackStateChanged" : "com.apple.Music.playerInfo")
    }
    /// Bundle IDs whose audio the tap listens to (helpers included).
    var audioBundleIDs: [String] { self == .spotify ? ["com.spotify.client", "com.spotify.client.helper"] : ["com.apple.Music"] }

    var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }

    var isRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { !$0.isTerminated }
    }
}

struct TrackInfo: Equatable {
    var player: PlayerKind
    var id: String
    var name: String
    var artist: String
    var album: String
    var artworkURL: URL?
    var isPlaying: Bool
    var duration: Double   // seconds
    var position: Double   // seconds, at `fetchedAt`
    var fetchedAt: Double  // CACurrentMediaTime()

    /// Playback position extrapolated to `now`.
    func position(at now: Double) -> Double {
        guard isPlaying else { return position }
        return min(position + (now - fetchedAt), duration)
    }

    static func == (a: TrackInfo, b: TrackInfo) -> Bool {
        a.player == b.player && a.id == b.id && a.isPlaying == b.isPlaying && a.name == b.name && a.artworkURL == b.artworkURL
    }
}

/// Watches Spotify and Apple Music: what's playing, its album art and palette, in whichever app is
/// in use (or the one picked in Settings).
///
/// Both apps are queried with raw Apple Events on a background queue, addressed by PID (so a poll can
/// never launch an app) with a 1 s timeout (so a busy app, or the first-run permission prompt, can't
/// stall the main thread and the light). Each app's distributed notification triggers an immediate
/// refresh; a poll is the safety net: every 2.5 s while something plays or the mini player shows,
/// every 15 s otherwise. Nothing is asked of an app until onboarding is done, and in Automatic mode
/// Apple Music is only asked once it's actually used (its permission prompt then makes sense).
@MainActor
final class NowPlayingMonitor {
    static let didChange = Notification.Name("BeatBorderNowPlayingDidChange")
    /// Posted when playback jumps (a seek) or resumes, so the beat tracker re-learns the phase.
    static let didSeek = Notification.Name("BeatBorderNowPlayingDidSeek")

    private struct PlayerState {
        var running = false
        var track: TrackInfo?
        var denied = false
        var lastPlaying: Double = -1        // when it was last seen playing
        var startedPlaying: Double = -1     // when it last went from not playing to playing
        var inFlight = false
        var again = false
        var wanted = false                  // allowed to be queried (permission policy)
    }

    private(set) var track: TrackInfo?
    private(set) var artwork: NSImage?
    private var palettes: (trueMatch: [Palette.Region], vibrant: [Palette.Region], trueNeutrals: [Palette.Region]) = ([], [], [])
    var albumPalette: [Palette.Region] {
        switch Settings.shared.colorStyle {
        case .trueMatch: return palettes.trueMatch
        case .vibrant: return palettes.vibrant
        case .trueNeutrals: return palettes.trueNeutrals
        }
    }
    var displayPalette: [Palette.Region] {
        if Settings.shared.colorStyle == .trueMatch {
            return Palette.accentPalette(for: albumPalette, enabled: Settings.shared.whiteCoverAccents)
        }
        return albumPalette
    }
    var palette: [NSColor] { displayPalette.map(\.color) }
    /// The app whose music drives the light right now.
    private(set) var activePlayer: PlayerKind = .spotify

    private var states: [PlayerKind: PlayerState] = [.spotify: PlayerState(), .music: PlayerState()]
    private let clients: [PlayerKind: PlayerClient] = [.spotify: PlayerClient(.spotify), .music: PlayerClient(.music)]
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    private var artworkTask: URLSessionDataTask?
    private var loadedArtworkKey: String?

    /// The active app is running.
    var isRunning: Bool { states[activePlayer]?.running ?? false }
    /// macOS refused to let us talk to the active app (Automation permission denied).
    var automationDenied: Bool { states[activePlayer]?.denied ?? false }
    /// Either app is playing.
    var anythingPlaying: Bool { states.values.contains { $0.track?.isPlaying == true } }

    init() {
        let dnc = DistributedNotificationCenter.default()
        for kind in PlayerKind.allCases {
            dnc.addObserver(forName: kind.notification, object: nil, queue: .main) { [weak self] note in
                // Apple Music says what it's doing in the notification; a "Playing" is the user using
                // it, which is when asking for permission to read it makes sense.
                let playing = (note.userInfo?["Player State"] as? String) == "Playing"
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if kind == .music, playing { self.states[.music]?.wanted = true }
                    self.refresh(kind)
                }
            }
        }
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let kind = PlayerKind.allCases.first(where: { $0.bundleID == id }) else { return }
                    self?.refresh(kind)
                }
            }
        }
        // Apple Music is read without asking when permission was already given.
        clients[.music]?.permission(ask: false) { [weak self] status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if status == .granted { self?.states[.music]?.wanted = true; self?.refresh(.music) }
                }
            }
        }
        settingsChanged()
    }

    /// Only talk to the apps while the light is on and onboarding is done (or has reached the step
    /// that asks to read them).
    private var active: Bool { Settings.shared.enabled && (Settings.shared.onboardingDone || queryingAllowed) }
    private var queryingAllowed = false

    /// The welcome window asked for permission: start reading the apps now.
    func beginQuerying() {
        queryingAllowed = true
        timerInterval = -1
        updatePolling()
    }

    private func settingsChanged() {
        if Settings.shared.musicSource == .appleMusic { states[.music]?.wanted = true }
        let before = activePlayer
        updatePolling()
        chooseActive()
        if before != activePlayer { publishActive() }
    }

    /// Whether `kind` may be asked anything: not when the other app was picked in Settings, and
    /// Apple Music in Automatic only once it's in use or already allowed.
    private func allowed(_ kind: PlayerKind) -> Bool {
        switch (kind, Settings.shared.musicSource) {
        case (.spotify, .appleMusic), (.music, .spotify): return false
        case (.music, _): return states[.music]?.wanted == true
        default: return true
        }
    }

    /// Polls fast while something plays or the mini player shows, slowly otherwise.
    func updatePolling() {
        let interval: TimeInterval = !active ? 0 : (anythingPlaying || Settings.shared.miniPlayer ? 2.5 : 15)
        guard interval != timerInterval else { return }
        timer?.invalidate()
        timer = nil
        timerInterval = interval
        guard interval > 0 else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAll() }
        }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refreshAll()
    }

    func refreshAll() {
        for kind in PlayerKind.allCases { refresh(kind) }
    }

    func refresh(_ kind: PlayerKind) {
        guard active, var st = states[kind], allowed(kind) else { return }
        if !kind.isRunning {
            if st.running || st.track != nil { apply(kind, .success(nil)) }
            return
        }
        guard !st.inFlight else { st.again = true; states[kind] = st; return }
        st.inFlight = true
        states[kind] = st
        clients[kind]?.snapshot { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(kind, result) }
            }
        }
    }

    private func apply(_ kind: PlayerKind, _ result: Result<PlayerClient.Snapshot?, PlayerClient.Failure>) {
        guard var st = states[kind] else { return }
        st.inFlight = false
        let old = st.track
        var newTrack: TrackInfo?
        var running = true
        let now = CACurrentMediaTime()
        switch result {
        case .success(nil):
            running = false
        case .success(let snap?):
            if st.denied { log.notice("\(kind.name, privacy: .public) automation allowed") }
            st.denied = false
            if let t = snap.track {
                newTrack = TrackInfo(player: kind, id: t.id, name: t.name, artist: t.artist, album: t.album,
                                     artworkURL: t.artworkURL, isPlaying: snap.playing, duration: t.duration,
                                     position: snap.position, fetchedAt: now)
            }
        case .failure(.denied):
            if !st.denied { log.error("\(kind.name, privacy: .public) automation denied") }
            st.denied = true
            newTrack = old
        case .failure(.notRunning):
            running = false
        case .failure(let other):
            // Timeouts happen while the permission prompt is up; keep what we had.
            log.error("\(kind.name, privacy: .public) query failed: \(String(describing: other), privacy: .public)")
            newTrack = old
        }

        if newTrack?.isPlaying == true {
            if old?.isPlaying != true { st.startedPlaying = now }
            st.lastPlaying = now
        }
        // A jump in position the clock can't explain is a seek; resuming is a jump too.
        if let o = old, let n = newTrack, o.id == n.id, kind == activePlayer {
            let expected = o.position(at: now)
            if (n.isPlaying && !o.isPlaying) || (n.isPlaying && abs(n.position - expected) > 1.0) {
                NotificationCenter.default.post(name: Self.didSeek, object: self)
            }
        }
        if newTrack?.id != old?.id, let t = newTrack {
            log.notice("\(kind.name, privacy: .public) now playing: \(t.name, privacy: .public) — \(t.artist, privacy: .public)")
        }
        let changed = running != st.running || newTrack != old || newTrack?.position != old?.position
        st.running = running
        st.track = newTrack
        let again = st.again
        st.again = false
        states[kind] = st

        let activeBefore = activePlayer
        chooseActive()
        if changed || activeBefore != activePlayer { publishActive() }
        updatePolling()
        if again { refresh(kind) }
    }

    /// Picks the app to follow: the one chosen in Settings, or in Automatic the one playing (the most
    /// recently started if both are), else the one played last, else whichever is running.
    private func chooseActive() {
        switch Settings.shared.musicSource {
        case .spotify: activePlayer = .spotify
        case .appleMusic: activePlayer = .music
        case .automatic:
            let s = states[.spotify]!, m = states[.music]!
            let sp = s.track?.isPlaying == true, mp = m.track?.isPlaying == true
            if sp != mp { activePlayer = sp ? .spotify : .music }
            else if sp && mp { activePlayer = s.startedPlaying >= m.startedPlaying ? .spotify : .music }
            else if s.lastPlaying != m.lastPlaying { activePlayer = s.lastPlaying > m.lastPlaying ? .spotify : .music }
            else if s.running != m.running { activePlayer = s.running ? .spotify : .music }
            else if !PlayerKind.spotify.isInstalled && PlayerKind.music.isInstalled { activePlayer = .music }
        }
    }

    private func publishActive() {
        let st = states[activePlayer]!
        track = st.track
        let key = st.track.map { "\($0.player.rawValue):\($0.artworkURL?.absoluteString ?? $0.id)" }
        if let t = st.track, key != loadedArtworkKey {
            loadArtwork(for: t, key: key!)
        } else if st.track == nil, loadedArtworkKey != nil {
            artworkTask?.cancel()
            loadedArtworkKey = nil
            artwork = nil
            palettes = ([], [], [])
        }
        post()
    }

    private func loadArtwork(for t: TrackInfo, key: String) {
        artworkTask?.cancel()
        artworkTask = nil
        loadedArtworkKey = key
        let finish: @Sendable (Data?) -> Void = { [weak self] data in
            guard let data, let image = NSImage(data: data) else { return }
            let both = Palette.extractBoth(from: image)
            let active: [Palette.Region]
            switch Settings.shared.colorStyle {
            case .trueMatch: active = both.trueMatch
            case .vibrant: active = both.vibrant
            case .trueNeutrals: active = both.trueNeutrals
            }
            let shares = active.map { String(format: "%.0f%%", $0.share * 100) }.joined(separator: " ")
            log.notice("Album palette shares: \(shares, privacy: .public)")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.loadedArtworkKey == key else { return }
                    self.artwork = image
                    self.palettes = both
                    self.post()
                }
            }
        }
        switch t.player {
        case .spotify:
            guard let url = t.artworkURL else { return }
            artworkTask = URLSession.shared.dataTask(with: url) { data, _, _ in finish(data) }
            artworkTask?.resume()
        case .music:
            // Apple Music hands over the artwork itself (library and streaming tracks alike); no network.
            clients[.music]?.artwork(finish)
        }
    }

    private func post() {
        NotificationCenter.default.post(name: NowPlayingMonitor.didChange, object: self)
    }

    // MARK: Playback controls

    func playPause() { command(.playPause) }
    func next() { command(.next) }
    func previous() { command(.previous) }

    /// The app to open when nothing is running: the chosen one, else whichever is installed.
    var preferredPlayer: PlayerKind? {
        switch Settings.shared.musicSource {
        case .spotify: return PlayerKind.spotify.isInstalled ? .spotify : nil
        case .appleMusic: return .music
        case .automatic:
            if states[activePlayer]?.lastPlaying ?? -1 > 0, activePlayer.isInstalled { return activePlayer }
            return PlayerKind.spotify.isInstalled ? .spotify : (PlayerKind.music.isInstalled ? .music : nil)
        }
    }

    func openPlayer() {
        guard let kind = preferredPlayer,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: kind.bundleID) else { return }
        if kind == .music { states[.music]?.wanted = true }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func command(_ c: PlayerClient.Command) {
        let kind = activePlayer
        guard states[kind]?.running == true else { openPlayer(); return }
        clients[kind]?.send(c) { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.refresh(kind)
                    // Apps update their state a beat after the command.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self?.refresh(kind) }
                }
            }
        }
    }

    // MARK: Permission (onboarding)

    enum Permission: Sendable { case granted, denied, notAsked, notRunning, unknown }

    /// Asks macOS (and, the first time, the user) whether BeatBorder may read the app. Only works while
    /// the app is running. The answer arrives on the main queue.
    func requestPermission(for kind: PlayerKind, _ done: @escaping @MainActor (Permission) -> Void) {
        if kind == .music { states[.music]?.wanted = true }
        clients[kind]?.permission(ask: true) { status in
            DispatchQueue.main.async { MainActor.assumeIsolated { done(status) } }
        }
    }

    func permissionStatus(for kind: PlayerKind, _ done: @escaping @MainActor (Permission) -> Void) {
        clients[kind]?.permission(ask: false) { status in
            DispatchQueue.main.async { MainActor.assumeIsolated { done(status) } }
        }
    }
}

private func fourCC(_ s: StaticString) -> FourCharCode {
    s.withUTF8Buffer { $0.reduce(0) { ($0 << 8) | FourCharCode($1) } }
}

/// Raw Apple Events to one music app, confined to its own serial queue.
final class PlayerClient: @unchecked Sendable {
    struct Track { var id, name, artist, album: String; var artworkURL: URL?; var duration: Double }
    struct Snapshot { var playing: Bool; var position: Double; var track: Track? }
    enum Failure: Error { case notRunning, denied, timeout, other(Int) }
    enum Command { case playPause, next, previous }

    let kind: PlayerKind
    private let queue: DispatchQueue
    private var cached: Track?

    private static let options = NSAppleEventDescriptor.SendOptions([.waitForReply])

    init(_ kind: PlayerKind) {
        self.kind = kind
        queue = DispatchQueue(label: "local.beatborder.player.\(kind.rawValue)", qos: .utility)
    }

    private var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: kind.bundleID)
            .first { !$0.isTerminated }?.processIdentifier
    }

    /// `nil` snapshot means the app isn't running.
    func snapshot(_ done: @escaping @Sendable (Result<Snapshot?, Failure>) -> Void) {
        queue.async { [self] in
            guard let pid else { done(.success(nil)); return }
            do { done(.success(try snapshot(pid: pid))) } catch let f as Failure { done(.failure(f)) } catch { done(.failure(.other(0))) }
        }
    }

    func send(_ command: Command, then: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            if let pid {
                let eventClass = fourCC(kind == .spotify ? "spfy" : "hook")
                let id: FourCharCode
                switch command {
                case .playPause: id = fourCC("PlPs")
                case .next: id = fourCC("Next")
                case .previous: id = fourCC("Prev")
                }
                let ev = NSAppleEventDescriptor(eventClass: eventClass, eventID: id,
                                                targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                                returnID: AEReturnID(kAutoGenerateReturnID),
                                                transactionID: AETransactionID(kAnyTransactionID))
                _ = try? Self.checked { try ev.sendEvent(options: Self.options, timeout: 2) }
            }
            then()
        }
    }

    /// The current track's artwork as image data (Apple Music only).
    func artwork(_ done: @escaping @Sendable (Data?) -> Void) {
        queue.async { [self] in
            guard let pid else { done(nil); return }
            let target = NSAppleEventDescriptor(processIdentifier: pid)
            let current = property(fourCC("pTrk"), of: .null())
            let art = element(fourCC("cArt"), index: 1, of: current)
            let reply = try? get(target, property(fourCC("pRaw"), of: art), timeout: 3)
            done(reply?.data)
        }
    }

    func permission(ask: Bool, _ done: @escaping @Sendable (NowPlayingMonitor.Permission) -> Void) {
        queue.async { [self] in
            let target = NSAppleEventDescriptor(bundleIdentifier: kind.bundleID)
            guard let desc = target.aeDesc else { done(.unknown); return }
            let status = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
            switch status {
            case noErr: done(.granted)
            case OSStatus(errAEEventNotPermitted): done(.denied)
            case OSStatus(errAEEventWouldRequireUserConsent): done(.notAsked)
            case OSStatus(procNotFound): done(.notRunning)
            default: done(.unknown)
            }
        }
    }

    private func snapshot(pid: pid_t) throws -> Snapshot {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        let app = NSAppleEventDescriptor.null()
        let state = try get(target, property(fourCC("pPlS"), of: app)).enumCodeValue
        let position = (try? get(target, property(fourCC("pPos"), of: app)).doubleValue) ?? 0
        let current = property(fourCC("pTrk"), of: app)
        let idCode = fourCC(kind == .spotify ? "ID  " : "pPIS")
        guard let id = try? get(target, property(idCode, of: current)).stringValue, !id.isEmpty,
              state != fourCC("kPSS") else {
            return Snapshot(playing: false, position: position, track: nil)
        }
        if cached?.id != id {
            // Metadata only changes with the track, so fetch it only then.
            func text(_ code: StaticString) -> String { (try? get(target, property(fourCC(code), of: current)).stringValue) ?? "" }
            var url: URL?
            var duration = 0.0
            if kind == .spotify {
                var art = text("aUrl")
                // Spotify sometimes hands out http:// artwork links, which App Transport Security blocks.
                if art.hasPrefix("http://") { art = "https://" + art.dropFirst(7) }
                url = URL(string: art).flatMap { $0.scheme == "https" ? $0 : nil }
                duration = Double((try? get(target, property(fourCC("pDur"), of: current)).int32Value) ?? 0) / 1000
            } else {
                duration = (try? get(target, property(fourCC("pDur"), of: current)).doubleValue) ?? 0
            }
            cached = Track(id: id, name: text("pnam"), artist: text("pArt"), album: text("pAlb"),
                           artworkURL: url, duration: duration)
        }
        // Apple Music's fast-forward and rewind count as playing.
        let playing = state == fourCC("kPSP") || state == fourCC("kPSF") || state == fourCC("kPSR")
        return Snapshot(playing: playing, position: position, track: cached)
    }

    private func property(_ code: FourCharCode, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let spec = NSAppleEventDescriptor.record().coerce(toDescriptorType: DescType(typeObjectSpecifier))!
        spec.setDescriptor(NSAppleEventDescriptor(typeCode: DescType(cProperty)), forKeyword: AEKeyword(keyAEDesiredClass))
        spec.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        spec.setDescriptor(NSAppleEventDescriptor(enumCode: DescType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        spec.setDescriptor(NSAppleEventDescriptor(typeCode: code), forKeyword: AEKeyword(keyAEKeyData))
        return spec
    }

    private func element(_ cls: FourCharCode, index: Int32, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let spec = NSAppleEventDescriptor.record().coerce(toDescriptorType: DescType(typeObjectSpecifier))!
        spec.setDescriptor(NSAppleEventDescriptor(typeCode: cls), forKeyword: AEKeyword(keyAEDesiredClass))
        spec.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        spec.setDescriptor(NSAppleEventDescriptor(enumCode: DescType(formAbsolutePosition)), forKeyword: AEKeyword(keyAEKeyForm))
        spec.setDescriptor(NSAppleEventDescriptor(int32: index), forKeyword: AEKeyword(keyAEKeyData))
        return spec
    }

    private func get(_ target: NSAppleEventDescriptor, _ spec: NSAppleEventDescriptor, timeout: TimeInterval = 1) throws -> NSAppleEventDescriptor {
        let ev = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData),
                                        targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                        transactionID: AETransactionID(kAnyTransactionID))
        ev.setParam(spec, forKeyword: AEKeyword(keyDirectObject))
        let reply = try Self.checked { try ev.sendEvent(options: Self.options, timeout: timeout) }
        guard let value = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { throw Failure.other(-1728) }
        return value
    }

    /// `sendEvent` can either throw or return a reply carrying an error number.
    private static func checked(_ send: () throws -> NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        let reply: NSAppleEventDescriptor
        do { reply = try send() } catch let e as NSError { throw failure(e.code) }
        if let n = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, n != 0 { throw failure(Int(n)) }
        return reply
    }

    private static func failure(_ code: Int) -> Failure {
        switch code {
        case -600, -609: return .notRunning
        case -1743: return .denied
        // -1744 means "would need the user's consent": not asked yet, so not denied.
        case -1712, -1744: return .timeout
        default: return .other(code)
        }
    }
}
