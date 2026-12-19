import AVFoundation
import Flutter
import UIKit

/// beatborder/audio on iOS: Beat Sync through the microphone.
///
/// The Mac taps Spotify's and Apple Music's own audio output. iOS has no way for an app to
/// capture another app's audio, so BeatBorder listens to the room instead, with the user's
/// permission: an AVAudioSession in playAndRecord + mixWithOthers (the music keeps playing, on the
/// speaker or the Bluetooth device it was on), measurement mode (no voice processing or automatic
/// gain), and an AVAudioEngine input tap. With headphones on the microphone can't hear the music,
/// which `micHearsMusic` reports.
///
/// Like the Mac's tap, it runs only while it's wanted (light on, a beat mode, past onboarding or
/// asked for in it) and music is playing (AVAudioSession.isOtherAudioPlaying, which covers Spotify
/// too), stops 5 s after the music does, and only while BeatBorder is in the foreground (iOS stops
/// background recording without a background audio mode, and the light is in-app anyway).
///
/// PCM: mono float32 at the hardware rate, `timeNs` = when the chunk's first sample reached the
/// microphone, on the monotonic clock (Clock): the buffer's host time minus the input latency.
final class MicCapture: NSObject {
    static let shared = MicCapture()

    private let S: Int64 = 1_000_000_000
    private var engine: AVAudioEngine?
    private(set) var status = "off"
    private var message: String?
    private var accessWanted = false
    private var chunkFrames = 256
    private var sampleRate = 48000
    private var pendingStop: DispatchWorkItem?
    private var watchdog: Timer?
    private var poll: Timer?
    private var builtAtNs: Int64 = 0
    private var rebuilds = 0
    private var lastFailRetryNs: Int64 = 0

    // Shared with the tap's thread.
    private let lock = NSLock()
    private var lastBufferNs: Int64 = 0
    private var lastSoundNs: Int64 = 0
    private var pcmListening = false
    private var seq = 0
    private var restart = true
    private var inputLatencyNs: Int64 = 0

    static func permissionStatus() -> String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return "granted"
        case .denied: return "denied"
        default: return "notGranted"
        }
    }

    static func requestPermission(_ done: @escaping () -> Void) {
        AVAudioApplication.requestRecordPermission { _ in done() }
    }

    func install() {
        Hub.shared.snapshots[.audioStatus] = { [unowned self] in statusMap() }
        Hub.shared.watch(.pcm) { [weak self] on in
            guard let self else { return }
            lock.lock(); pcmListening = on; restart = true; lock.unlock()
        }
        SettingsStore.shared.addListener { [weak self] changes, _ in
            let keys: Set<String> = ["enabled", "mode", "onboardingDone", "audioInput", "musicSource"]
            if !keys.isDisjoint(with: changes.keys) { self?.reevaluate() }
        }
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        nc.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: session)
        nc.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: session)
        nc.addObserver(self, selector: #selector(servicesReset), name: AVAudioSession.mediaServicesWereResetNotification, object: session)
        nc.addObserver(self, selector: #selector(appStateChanged), name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(appStateChanged), name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(appStateChanged), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    // MARK: State machine

    /// The Mac's rule (main.swift): enabled, a mode that needs the beat, and onboarding done or the
    /// welcome flow asked for audio. Plus: BeatBorder is on screen.
    private func wanted() -> Bool {
        let s = SettingsStore.shared
        return s.bool("enabled") && s.modeNeedsBeat && (s.bool("onboardingDone") || accessWanted)
            && UIApplication.shared.applicationState != .background
    }

    private func musicPlaying() -> Bool {
        AVAudioSession.sharedInstance().isOtherAudioPlaying || NowPlayingMonitor.shared.musicPlaying
    }

    /// The welcome flow reached "Move with the beat" (the Mac's wantsAudio).
    func accessRequested() {
        accessWanted = true
        reevaluate()
    }

    func playerStateChanged() { reevaluate() }

    /// Re-decides what should run. Cheap when nothing changes.
    func reevaluate() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.reevaluate() }
            return
        }
        guard wanted() else {
            stopPolling()
            stopCapture()
            setStatus("off")
            return
        }
        startPolling()
        switch MicCapture.permissionStatus() {
        case "notGranted":
            stopCapture()
            setStatus("needsPermission", "Allow the microphone so BeatBorder can hear the music playing around you.")
            return
        case "denied":
            stopCapture()
            setStatus("denied", "Microphone access for BeatBorder is off. Turn it on in Settings to sync with the beat.")
            return
        default: break
        }
        if musicPlaying() {
            pendingStop?.cancel()
            pendingStop = nil
            if engine == nil { build() }
        } else if engine != nil {
            // The Mac keeps listening 5 s after the music stops, so a pause doesn't tear it down.
            if pendingStop == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    pendingStop = nil
                    if !musicPlaying() {
                        stopCapture()
                        setStatus("waiting")
                    }
                }
                pendingStop = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
            }
        } else {
            setStatus("waiting")
        }
    }

    /// isOtherAudioPlaying has no notification; check it every second while capture is wanted.
    private func startPolling() {
        guard poll == nil else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Capturing without music, or music without capture: time to decide again.
            if (engine == nil) == musicPlaying() { reevaluate() }
        }
    }

    private func stopPolling() {
        poll?.invalidate()
        poll = nil
    }

    // MARK: Engine

    private func build() {
        stopCapture()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .allowBluetoothA2DP, .defaultToSpeaker])
            try? session.setPreferredIOBufferDuration(Double(chunkFrames) / 48000)
            try session.setActive(true)
        } catch {
            fail("Couldn't start the microphone: \(error.localizedDescription)")
            return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            fail("No microphone is available.")
            return
        }
        sampleRate = Int(format.sampleRate)
        lock.lock()
        inputLatencyNs = Int64(session.inputLatency * 1e9)
        restart = true
        lastBufferNs = 0
        lock.unlock()
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(chunkFrames), format: format) { [weak self] buffer, when in
            self?.process(buffer, when)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(configurationChanged), name: .AVAudioEngineConfigurationChange, object: engine)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            fail("Couldn't start the microphone: \(error.localizedDescription)")
            return
        }
        self.engine = engine
        builtAtNs = Clock.monotonicNs()
        setStatus("silent")
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func fail(_ msg: String) {
        stopCapture()
        setStatus("failed", msg)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.status == "failed" { self?.reevaluate() }
        }
    }

    private func stopCapture() {
        pendingStop?.cancel()
        pendingStop = nil
        watchdog?.invalidate()
        watchdog = nil
        guard let e = engine else { return }
        engine = nil
        NotificationCenter.default.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: e)
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The tap's thread. Splits the buffer into chunks of `chunkFrames` and posts them to Dart.
    private func process(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) {
        let n = Int(buffer.frameLength)
        guard n > 0, let data = buffer.floatChannelData else { return }
        let channels = Int(buffer.format.channelCount)
        let rate = buffer.format.sampleRate
        var mono = [Float](repeating: 0, count: n)
        var peak: Float = 0
        for i in 0..<n {
            var v: Float = 0
            for c in 0..<channels { v += data[c][i] }
            v /= Float(channels)
            mono[i] = v
            peak = max(peak, abs(v))
        }
        let now = Clock.monotonicNs()
        lock.lock()
        let latency = inputLatencyNs
        let listening = pcmListening
        lastBufferNs = now
        if peak > 1e-4 { lastSoundNs = now }
        lock.unlock()
        let start = (when.isHostTimeValid ? Clock.monotonicNs(hostTime: when.hostTime) : now - Int64(Double(n) / rate * 1e9)) - latency
        guard listening else { return }
        let chunk = chunkFrames
        var chunks: [[String: Any]] = []
        var offset = 0
        while offset < n {
            let end = min(offset + chunk, n)
            let bytes = mono[offset..<end].withUnsafeBufferPointer { Data(buffer: $0) }
            lock.lock()
            let s = seq
            seq += 1
            let r = restart
            restart = false
            lock.unlock()
            chunks.append([
                "sampleRate": Int(rate),
                "timeNs": start + Int64(Double(offset) / rate * 1e9),
                "frames": FlutterStandardTypedData(float32: bytes),
                "seq": s,
                "restart": r,
            ])
            offset = end
        }
        DispatchQueue.main.async {
            for c in chunks { Hub.shared.emit(.pcm, c) }
        }
    }

    /// Once a second while capturing: listening / silent, and the Mac's watchdog (no buffers for a
    /// while: rebuild once, then report failure and retry every 10 s).
    private func tick() {
        guard engine != nil else { return }
        let now = Clock.monotonicNs()
        lock.lock()
        let lastBuffer = lastBufferNs, lastSound = lastSoundNs
        lock.unlock()
        let stalled = now - builtAtNs > 3 * S && now - max(lastBuffer, builtAtNs) > 5 * S / 2
        if stalled {
            if rebuilds < 1 {
                rebuilds += 1
                build()
            } else if status != "failed" {
                setStatus("failed", "The microphone stopped sending sound.")
                lastFailRetryNs = now
            } else if now - lastFailRetryNs > 10 * S {
                lastFailRetryNs = now
                build()
                setStatus("failed", "The microphone stopped sending sound.")
            }
            return
        }
        if now - lastBuffer < S { rebuilds = 0 }
        setStatus(now - lastSound < 3 * S / 2 ? "listening" : (musicPlaying() ? "silent" : "waiting"))
    }

    // MARK: System events

    @objc private func interrupted(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        DispatchQueue.main.async {
            if type == .began {
                self.stopCapture()
                self.setStatus("waiting")
            } else {
                self.reevaluate()
            }
        }
    }

    @objc private func routeChanged() {
        DispatchQueue.main.async { self.emitStatus() }
    }

    @objc private func configurationChanged() {
        DispatchQueue.main.async {
            guard self.engine != nil else { return }
            self.build()
        }
    }

    @objc private func servicesReset() {
        DispatchQueue.main.async {
            self.engine = nil
            self.reevaluate()
        }
    }

    @objc private func appStateChanged() {
        DispatchQueue.main.async { self.reevaluate() }
    }

    // MARK: Status

    private func setStatus(_ s: String, _ msg: String? = nil) {
        guard s != status || msg != message else { return }
        status = s
        message = msg
        emitStatus()
    }

    private func emitStatus() { Hub.shared.emit(.audioStatus, statusMap()) }

    private func route() -> (id: String, name: String, hearsMusic: Any) {
        guard let out = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return ("unknown", "", NSNull()) }
        switch out.portType {
        case .builtInSpeaker: return ("speaker", out.portName, true)
        case .builtInReceiver: return ("speaker", out.portName, false)
        case .headphones: return ("wired", out.portName, false)
        case .bluetoothA2DP: return ("bluetooth", out.portName, NSNull())  // headphones or a speaker
        case .bluetoothLE: return ("bluetoothLE", out.portName, NSNull())
        case .bluetoothHFP: return ("bluetooth", out.portName, NSNull())
        case .usbAudio: return ("usb", out.portName, NSNull())
        case .lineOut: return ("line", out.portName, true)
        case .HDMI: return ("hdmi", out.portName, true)
        case .airPlay: return ("cast", out.portName, true)
        case .carAudio: return ("car", out.portName, true)
        default: return ("unknown", out.portName, NSNull())
        }
    }

    func statusMap() -> [String: Any] {
        let session = AVAudioSession.sharedInstance()
        let r = route()
        return [
            "status": status,
            "message": message ?? NSNull(),
            "input": "microphone",
            "player": SettingsStore.shared.musicSource == "spotify" ? "spotify" : "music",
            // The microphone hears the music when the listener does: nothing to add.
            "latencyMs": 0.0,
            "latencyEstimated": false,
            "outputLatencyMs": session.outputLatency * 1000,
            "route": r.id,
            "routeName": r.name,
            "sampleRate": sampleRate,
            "chunkFrames": chunkFrames,
            "capturing": engine != nil,
            "micHearsMusic": r.hearsMusic,
        ]
    }

    func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) throws -> Bool {
        switch call.method {
        case "getStatus":
            result(statusMap())
        case "requestAccess":
            accessWanted = true
            if MicCapture.permissionStatus() == "notGranted" {
                MicCapture.requestPermission {
                    DispatchQueue.main.async {
                        PlatformMethods.shared.mayHaveChanged()
                        self.reevaluate()
                        result(self.statusMap())
                    }
                }
            } else {
                reevaluate()
                result(statusMap())
            }
        case "configure":
            if let frames = call.number("chunkFrames")?.intValue {
                let clamped = min(max(frames, 128), 4096)
                if clamped != chunkFrames {
                    chunkFrames = clamped
                    if engine != nil { build() }
                }
            }
            result(statusMap())
        default:
            return false
        }
        return true
    }
}
