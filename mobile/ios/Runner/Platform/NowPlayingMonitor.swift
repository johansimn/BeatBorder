import Flutter
import MediaPlayer
import UIKit

/// beatborder/nowplaying on iOS: the Mac's NowPlayingMonitor, for Apple Music only.
///
/// iOS lets an app read and control the system Music app's player (MPMusicPlayerController
/// .systemMusicPlayer, after the user allows Media & Apple Music access). There is no public API
/// to read what another app such as Spotify is playing: Spotify's own iOS SDK (App Remote) needs a
/// Spotify developer client ID and a sign-in through the Spotify app, so with "Music from:
/// Spotify" BeatBorder shows the Mac's "Spotify isn't open" state and can only open Spotify.
final class NowPlayingMonitor: NSObject {
    static let shared = NowPlayingMonitor()

    private struct Track {
        let id: String
        let title: String
        let artist: String
        let album: String
        let isPlaying: Bool
        let durationMs: Int64
        let positionMs: Int64
        let positionAtNs: Int64
        let speed: Double

        func positionAt(_ ns: Int64) -> Int64 {
            guard isPlaying else { return positionMs }
            return positionMs + Int64(Double(ns - positionAtNs) / 1e6 * speed)
        }

        func same(_ o: Track?) -> Bool {
            guard let o else { return false }
            return id == o.id && title == o.title && artist == o.artist && album == o.album
                && isPlaying == o.isPlaying && durationMs == o.durationMs
        }

        var map: [String: Any] {
            [
                "player": "music", "package": "com.apple.Music", "id": id, "title": title, "artist": artist,
                "album": album, "isPlaying": isPlaying, "durationMs": durationMs, "positionMs": positionMs,
                "positionTimeNs": positionAtNs, "speed": speed,
            ]
        }
    }

    private let player = MPMusicPlayerController.systemMusicPlayer
    private var consumers = Set<String>()
    private var monitoring = false
    private var access = false
    private var track: Track?
    private var poll: Timer?
    private var artworkKey: String?
    private var artworkPng: Data?
    private var lastSentArtworkKey: String?
    private var lastPublishedTrackKey: String?
    private var artworkGeneration = 0

    static func accessStatus() -> String {
        switch MPMediaLibrary.authorizationStatus() {
        case .authorized: return "granted"
        case .denied: return "denied"
        case .restricted: return "restricted"
        default: return "notGranted"
        }
    }

    static func requestAccess(_ done: @escaping () -> Void) {
        MPMediaLibrary.requestAuthorization { _ in done() }
    }

    func install() {
        Hub.shared.snapshots[.nowPlaying] = { [unowned self] in snapshot(includeArtwork: true, seek: false, trackChanged: false) }
        Hub.shared.watch(.nowPlaying) { [weak self] on in
            if on { self?.acquire("dart") } else { self?.release("dart") }
        }
        SettingsStore.shared.addListener { [weak self] changes, _ in
            if changes["musicSource"] != nil { self?.publish(seek: false) }
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(appActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(appInactive), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    func acquire(_ token: String) {
        consumers.insert(token)
        if !monitoring { start() }
    }

    func release(_ token: String) {
        consumers.remove(token)
        if consumers.isEmpty && monitoring { stop() }
    }

    /// Media & Apple Music access may have been granted or withdrawn.
    func accessChanged() {
        let now = NowPlayingMonitor.accessStatus() == "granted"
        guard now != access else { return }
        if monitoring {
            stop()
            start()
        } else {
            access = now
        }
        publish(seek: false)
    }

    private var activeIsSpotify: Bool { SettingsStore.shared.musicSource == "spotify" }

    private func start() {
        monitoring = true
        access = NowPlayingMonitor.accessStatus() == "granted"
        guard access else {
            publish(seek: false)
            return
        }
        player.beginGeneratingPlaybackNotifications()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(playerChanged), name: .MPMusicPlayerControllerPlaybackStateDidChange, object: player)
        nc.addObserver(self, selector: #selector(playerChanged), name: .MPMusicPlayerControllerNowPlayingItemDidChange, object: player)
        startPolling()
        update()
    }

    private func stop() {
        monitoring = false
        poll?.invalidate()
        poll = nil
        let nc = NotificationCenter.default
        nc.removeObserver(self, name: .MPMusicPlayerControllerPlaybackStateDidChange, object: player)
        nc.removeObserver(self, name: .MPMusicPlayerControllerNowPlayingItemDidChange, object: player)
        if access { player.endGeneratingPlaybackNotifications() }
    }

    /// The player sends no position updates, so a seek (or a skip the notifications miss) shows up
    /// only by polling, as the Mac polls Spotify and Music.
    private func startPolling() {
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.update() }
    }

    @objc private func appActive() {
        guard monitoring, access else { return }
        startPolling()
        update()
    }

    @objc private func appInactive() {
        poll?.invalidate()
        poll = nil
    }

    @objc private func playerChanged() { update() }

    private func read() -> Track? {
        guard access, let item = player.nowPlayingItem else { return nil }
        let state = player.playbackState
        let playing = state == .playing || state == .seekingForward || state == .seekingBackward
        let t = player.currentPlaybackTime
        let rate = Double(player.currentPlaybackRate)
        return Track(
            id: String(item.persistentID),
            title: item.title ?? "",
            artist: item.artist ?? "",
            album: item.albumTitle ?? "",
            isPlaying: playing,
            durationMs: item.playbackDuration.isFinite ? Int64(item.playbackDuration * 1000) : 0,
            positionMs: t.isFinite ? Int64(max(0, t) * 1000) : 0,
            positionAtNs: Clock.monotonicNs(),
            speed: playing ? (rate.isFinite && rate > 0 ? rate : 1) : 0)
    }

    private func update() {
        let old = track
        let new = read()
        let now = Clock.monotonicNs()
        // A jump in position the clock can't explain is a seek; resuming is a jump too.
        var seek = false
        if let o = old, let n = new, o.id == n.id {
            seek = (n.isPlaying && !o.isPlaying) || (n.isPlaying && abs(n.positionMs - o.positionAt(now)) > 1000)
        }
        let sameTrack = new == nil ? old == nil : new!.same(old)
        // Positions advance by themselves; report one only when it isn't where the clock says.
        let changed = !sameTrack || seek
        track = new
        if let n = new { loadArtwork(n) } else {
            artworkKey = nil
            artworkPng = nil
        }
        if changed { publish(seek: seek) }
    }

    private func loadArtwork(_ t: Track) {
        let key = "music:\(t.id)"
        guard key != artworkKey else { return }
        artworkKey = key
        artworkPng = nil
        artworkGeneration += 1
        let generation = artworkGeneration
        guard let art = player.nowPlayingItem?.artwork else { return }
        let size = CGSize(width: 600, height: 600)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let png = art.image(at: size)?.pngData()
            DispatchQueue.main.async {
                guard let self, generation == self.artworkGeneration, let png else { return }
                self.artworkPng = png
                self.publish(seek: false)
            }
        }
    }

    private func installed() -> [String] {
        var out: [String] = []
        if let u = URL(string: "music://"), UIApplication.shared.canOpenURL(u) { out.append("music") }
        if let u = URL(string: "spotify://"), UIApplication.shared.canOpenURL(u) { out.append("spotify") }
        return out
    }

    /// The Mac's preferredPlayer: the player "Open" and the transport controls go to.
    private func preferredPlayer() -> String? {
        let inst = installed()
        switch SettingsStore.shared.musicSource {
        case "spotify": return inst.contains("spotify") ? "spotify" : nil
        case "appleMusic": return inst.contains("music") ? "music" : nil
        default: return inst.contains("music") ? "music" : (inst.contains("spotify") ? "spotify" : nil)
        }
    }

    private func publish(seek: Bool) {
        let key = activeIsSpotify ? nil : track.map { "music:\($0.id)" }
        let trackChanged = key != lastPublishedTrackKey
        lastPublishedTrackKey = key
        Hub.shared.emit(.nowPlaying, snapshot(includeArtwork: false, seek: seek, trackChanged: trackChanged))
        MicCapture.shared.playerStateChanged()
    }

    var musicPlaying: Bool { monitoring && access && !activeIsSpotify && track?.isPlaying == true }

    private func snapshot(includeArtwork: Bool, seek: Bool, trackChanged: Bool) -> [String: Any] {
        let t = activeIsSpotify ? nil : track
        let artKey = t == nil ? nil : (artworkPng == nil ? nil : artworkKey)
        let sendArt = includeArtwork || artKey != lastSentArtworkKey
        if !includeArtwork { lastSentArtworkKey = artKey }
        let musicRunning = track != nil
        return [
            "access": NowPlayingMonitor.accessStatus(),
            "monitoring": monitoring,
            "activePlayer": activeIsSpotify ? "spotify" : "music",
            "running": activeIsSpotify ? false : musicRunning,
            "anythingPlaying": track?.isPlaying == true,
            "preferredPlayer": preferredPlayer() ?? NSNull(),
            "installed": installed(),
            "players": [
                "music": ["running": musicRunning, "playing": track?.isPlaying == true],
                "spotify": ["running": false, "playing": false],
            ],
            "track": t?.map ?? NSNull(),
            "artworkKey": artKey ?? NSNull(),
            "artwork": sendArt ? (artworkPng.map { FlutterStandardTypedData(bytes: $0) } ?? NSNull()) : NSNull(),
            "artworkIncluded": sendArt,
            "seek": seek,
            "trackChanged": trackChanged,
        ]
    }

    // MARK: Controls

    /// The Mac's NowPlayingMonitor.command: with nothing to control, open the player instead.
    func command(_ action: String, positionMs: Int64?) throws -> String {
        if activeIsSpotify || !access || player.nowPlayingItem == nil && action != "play" && action != "playPause" {
            return openPlayer() ? "opened" : "unavailable"
        }
        switch action {
        case "playPause": if track?.isPlaying == true { player.pause() } else { player.play() }
        case "play": player.play()
        case "pause": player.pause()
        case "next": player.skipToNextItem()
        case "previous": player.skipToPreviousItem()
        case "seek":
            guard let ms = positionMs else { throw PlatformError.badArgs("positionMs missing") }
            player.currentPlaybackTime = TimeInterval(ms) / 1000
        default: throw PlatformError.badArgs("Unknown command \(action)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            if self?.monitoring == true { self?.update() }
        }
        return "sent"
    }

    @discardableResult
    func openPlayer() -> Bool {
        guard let p = preferredPlayer(), let url = URL(string: p == "spotify" ? "spotify://" : "music://") else { return false }
        UIApplication.shared.open(url)
        return true
    }

    func handle(_ call: FlutterMethodCall, _ result: FlutterResult) throws -> Bool {
        switch call.method {
        case "getState": result(snapshot(includeArtwork: true, seek: false, trackChanged: false))
        case "command": result(try command(call.string("action") ?? "", positionMs: call.number("positionMs")?.int64Value))
        case "openPlayer": result(openPlayer())
        case "refresh":
            if monitoring { update() }
            result(nil)
        default: return false
        }
        return true
    }
}
