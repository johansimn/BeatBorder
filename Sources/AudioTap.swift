import Accelerate
import AppKit
import AudioToolbox
import CoreAudio
import os

/// Captures the music apps' audio output (Spotify and Apple Music) with a Core Audio process tap and
/// feeds it to the beat detector. Their playback is untouched (the tap is private and unmuted) and
/// nothing is recorded: samples are analysed in memory and dropped.
///
/// The tap targets the apps by bundle ID with process restore (macOS 26), so the HAL itself adds and
/// drops their processes as they launch, quit or relaunch. Audio only flows while one of them is
/// actually playing: the HAL tells us (process list and "is running output" listeners) and the
/// capture device is stopped 5 s after the music stops, so a paused player costs nothing. The output
/// latency is read from the device the music really plays through and followed as it changes (e.g. an
/// AirPods codec switch). All setup and teardown is serialised on `control`.
final class MusicAudioTap: @unchecked Sendable {
    enum Status: Equatable {
        case off
        case waiting            // nothing playing yet
        case listening          // hearing sound
        case silent             // tap running, music quiet
        case denied             // buffers arrive but are all zeros while music plays
        case failed(String)
    }

    static let bundleIDs = PlayerKind.allCases.flatMap(\.audioBundleIDs)

    private let control = DispatchQueue(label: "local.beatborder.tap-control")
    private let io = DispatchQueue(label: "local.beatborder.tap-io", qos: .userInteractive)
    private let detector = BeatDetector()
    private let state = OSAllocatedUnfairLock(initialState: Status.off)
    private let ioStats = OSAllocatedUnfairLock(initialState: IOStats())

    private struct IOStats {
        var lastCallback: Double = 0
        var lastNonZero: Double = 0
    }

    // Owned by `control`.
    private var requested = false
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var ioRunning = false
    private var watchdog: DispatchSourceTimer?
    private var listening = false
    private var builtAt: Double = 0
    private var startedAt: Double = 0
    private var firstStart: Double = 0
    private var lastRebuild: Double = 0
    private var pendingRebuild: DispatchWorkItem?
    private var pendingStop: DispatchWorkItem?
    private var outputDevice = AudioObjectID(kAudioObjectUnknown)
    private var deviceLatency: Double = 0
    private var userOffset: Double = 0
    private var clockWithOutputDevice = false
    private var analysisHop = 512
    private var zeroRebuilds = 0
    private var lastDeniedRetry: Double = 0
    private var playerPlaying = false
    private var playerChanged: Double = 0
    private var watchedProcesses: Set<AudioObjectID> = []
    private var musicOutputting = false
    private var beatLog: (time: Double, count: UInt64) = (0, 0)

    var status: Status { state.withLock { $0 } }

    init() {
        detector.onSoundStart = {
            DispatchQueue.main.async { NotificationCenter.default.post(name: BeatState.soundDidStart, object: nil) }
        }
    }

    // MARK: Public controls (any thread)

    func start() {
        control.async { [self] in
            guard !requested else { return }
            requested = true
            if firstStart == 0 { firstStart = CACurrentMediaTime() }
            addListeners()
            zeroRebuilds = 0
            refreshProcesses()
            rebuild()
        }
    }

    func stop() {
        control.async { [self] in stopOnControl() }
    }

    /// Synchronous teardown for app termination: a tap left behind lingers in coreaudiod.
    func stopNow() {
        control.sync { stopOnControl() }
    }

    /// A new song started: its tempo has nothing to do with the last one's.
    func resetTempo() { detector.resetTempo() }

    /// The player seeked or resumed: keep the tempo, re-learn where the beat falls.
    func resetPhase() { detector.resetPhase() }

    /// What the player itself reports, so silence while it's paused (or at volume 0 just after a
    /// change) is never mistaken for a missing permission.
    func setPlayerPlaying(_ playing: Bool) {
        control.async { [self] in
            if playing != playerPlaying { playerChanged = CACurrentMediaTime() }
            playerPlaying = playing
        }
    }

    /// Try again now if audio access looked denied (e.g. the user just allowed it in System Settings).
    func retryIfDenied() {
        control.async { [self] in
            guard requested, status == .denied else { return }
            zeroRebuilds = 0
            rebuild()
        }
    }

    /// Starts capture now even if nothing plays, so the System Audio Recording prompt appears while the
    /// user is looking at the welcome window. It stops again by itself when no music follows.
    func requestAccess() {
        control.async { [self] in
            guard requested else { return }
            if aggregateID == kAudioObjectUnknown { rebuild() }
            startIO()
            control.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, self.requested, !self.musicOutputting else { return }
                self.stopIO()
            }
        }
    }

    /// Extreme quality analyses in smaller hops for lower latency; takes effect via a rebuild.
    func setAnalysisHop(_ hop: Int) {
        control.async { [self] in
            guard hop != analysisHop else { return }
            analysisHop = hop
            if requested { rebuild() }
        }
    }

    func setSyncOffset(milliseconds: Double) {
        control.async { [self] in
            userOffset = milliseconds / 1000
            detector.setLatency(deviceLatency + userOffset)
        }
    }

    /// The music's output device latency (without the user's offset), for display.
    var detectedLatency: Double { control.sync { deviceLatency } }

    // MARK: Control queue

    private func stopOnControl() {
        guard requested else { return }
        requested = false
        stopWatchdog()
        pendingRebuild?.cancel()
        pendingStop?.cancel()
        removeListeners()
        teardown()
        setStatus(.off)
    }

    private func setStatus(_ s: Status) {
        let old = state.withLock { st -> Status in let o = st; st = s; return o }
        if old != s { log.notice("Beat sync status: \(String(describing: s), privacy: .public)") }
    }

    private lazy var debugFile: FileHandle? = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/BeatBorder")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("onsets.csv")
        FileManager.default.createFile(atPath: url.path, contents: Data("time,flux,threshold,ratio,high,beat,accent,period,confidence,phase\n".utf8))
        log.notice("Writing onset features to \(url.path, privacy: .public)")
        return try? FileHandle(forWritingTo: url)
    }()

    /// Appends the detector's captured features (never audio) to ~/Library/Logs/BeatBorder/onsets.csv.
    private func writeDebugRows() {
        let rows = detector.drainDebugRows()
        guard !rows.isEmpty, let file = debugFile else { return }
        var text = ""
        for r in rows {
            text += String(format: "%.4f,%.4f,%.4f,%.3f,%.4f,%.3f,%.3f,%.4f,%.3f,%.3f\n",
                           r.time, r.flux, r.threshold, r.ratio, r.high, r.beat, r.accent, r.period, r.confidence, r.phase)
        }
        file.seekToEndOfFile()
        file.write(Data(text.utf8))
    }

    fileprivate func scheduleRebuild() {
        control.async { [self] in
            guard requested else { return }
            pendingRebuild?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.rebuild() }
            pendingRebuild = work
            control.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    /// coreaudiod restarted: every object ID and listener we hold is stale.
    fileprivate func serviceRestarted() {
        control.async { [self] in
            guard requested else { return }
            listening = false
            watchedProcesses = []
            outputDevice = kAudioObjectUnknown
            tapID = kAudioObjectUnknown
            aggregateID = kAudioObjectUnknown
            procID = nil
            ioRunning = false
            addListeners()
            refreshProcesses()
            rebuild()
        }
    }

    /// Latency, safety offset or buffer size of the music's output device changed.
    fileprivate func latencyChanged() {
        control.async { [self] in
            guard requested, outputDevice != kAudioObjectUnknown else { return }
            let rate = nominalRate(of: outputDevice)
            deviceLatency = outputLatency(of: outputDevice, sampleRate: rate)
            detector.setLatency(deviceLatency + userOffset)
            log.notice("Output latency now \(Int(self.deviceLatency * 1000), privacy: .public) ms")
        }
    }

    /// The set of audio processes changed: watch the music apps' ones.
    fileprivate func processesChanged() {
        control.async { [self] in
            guard requested else { return }
            refreshProcesses()
            outputStateChanged()
        }
    }

    /// A music app started or stopped playing: run capture only while one is.
    fileprivate func outputStateChanged() {
        control.async { [self] in
            guard requested else { return }
            let outputting = playerProcessesOutputting()
            musicOutputting = outputting
            if outputting {
                pendingStop?.cancel()
                pendingStop = nil
                if aggregateID == kAudioObjectUnknown {
                    rebuild()
                } else {
                    startIO()
                    // The music may now go to another device than the one we measured.
                    let device = (try? musicOutputDevice()) ?? outputDevice
                    if device != outputDevice { scheduleRebuild() }
                }
            } else if ioRunning, pendingStop == nil {
                // Give a track change or a short pause a few seconds before going quiet.
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.requested, !self.playerProcessesOutputting() else { return }
                    self.pendingStop = nil
                    self.stopIO()
                    self.setStatus(.waiting)
                }
                pendingStop = work
                control.asyncAfter(deadline: .now() + 5, execute: work)
            }
        }
    }

    private func startWatchdog() {
        guard watchdog == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        watchdog = timer
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }

    private func startIO() {
        guard !ioRunning, aggregateID != kAudioObjectUnknown, let procID else { return }
        // The System Audio Recording prompt appears here the first time.
        if AudioDeviceStart(aggregateID, procID) == noErr {
            ioRunning = true
            startedAt = CACurrentMediaTime()
            ioStats.withLock { $0 = IOStats() }
            startWatchdog()
        }
    }

    private func stopIO() {
        guard ioRunning, aggregateID != kAudioObjectUnknown, let procID else { return }
        AudioDeviceStop(aggregateID, procID)
        ioRunning = false
        stopWatchdog()
    }

    /// Runs once a second, only while capture runs.
    private func tick() {
        guard requested else { return }
        if case .failed = status, aggregateID == kAudioObjectUnknown {
            // Retry a failed setup every few seconds (e.g. no output device for a moment).
            if CACurrentMediaTime() - lastRebuild > 5 { rebuild() }
            return
        }
        guard aggregateID != kAudioObjectUnknown, ioRunning else { return }

        let now = CACurrentMediaTime()
        let stats = ioStats.withLock { $0 }
        let outputting = musicOutputting
        let heard = now - BeatState.shared.snapshot.lastSoundTime < 1.5 + deviceLatency + userOffset

        if now - stats.lastNonZero < 1.5 { zeroRebuilds = 0 }

        if now - beatLog.time >= 10 {
            let snap = BeatState.shared.snapshot
            if heard, beatLog.time > 0 {
                let rate = Double(snap.beatCount &- beatLog.count) / (now - beatLog.time) * 60
                let tempo = snap.period > 0 ? Int((60 / snap.period).rounded()) : 0
                log.notice("Beats: \(Int(rate), privacy: .public)/min over 10 s; tempo \(tempo, privacy: .public) BPM, confidence \(String(format: "%.2f", snap.tempoConfidence), privacy: .public)")
            }
            beatLog = (now, snap.beatCount)
        }
        if BeatDetector.debugEnabled { writeDebugRows() }

        // All zeros although the music app is outputting and says it's playing, for a while, well
        // after the first start (the permission prompt may still be up) and the last play/pause.
        let zeros = outputting && playerPlaying && now - playerChanged > 2 && now - startedAt > 3
            && now - firstStart > 10 && now - stats.lastCallback < 1.5 && now - stats.lastNonZero > 3
        if heard {
            setStatus(.listening)
        } else if zeros {
            // Usually a declined permission, occasionally a stuck tap, which only a full rebuild fixes.
            if zeroRebuilds < 1 {
                zeroRebuilds += 1
                rebuild()
            } else if status != .denied {
                setStatus(.denied)
                lastDeniedRetry = now
            } else if now - lastDeniedRetry > 10 {
                // Permission granted later applies to new capture devices: keep trying, gently.
                lastDeniedRetry = now
                rebuild()
                setStatus(.denied)
            }
            return
        } else {
            setStatus(outputting ? .silent : .waiting)
        }

        // Watchdog: music is playing but our IO proc went quiet. Rebuild at most every 5 s, and
        // never while the display sleeps (nobody could answer a permission prompt).
        if outputting, now - stats.lastCallback > 2.5, now - builtAt > 3, now - lastRebuild > 5,
           CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
            rebuild()
        }
    }

    private func rebuild() {
        guard requested else { return }
        lastRebuild = CACurrentMediaTime()
        teardown()
        do {
            try build()
        } catch {
            // A tap-only device can fail to start on some setups; clock it with the output device instead.
            teardown()
            if !clockWithOutputDevice {
                clockWithOutputDevice = true
                do { try build() } catch {
                    teardown()
                    clockWithOutputDevice = false
                    log.error("Audio tap failed: \(error.localizedDescription, privacy: .public)")
                    setStatus(.failed(error.localizedDescription))
                    startWatchdog()
                    return
                }
            } else {
                log.error("Audio tap failed: \(error.localizedDescription, privacy: .public)")
                setStatus(.failed(error.localizedDescription))
                startWatchdog()
                return
            }
        }
        builtAt = CACurrentMediaTime()
        log.notice("Audio tap built (output-clocked: \(self.clockWithOutputDevice, privacy: .public), latency \(Int(self.deviceLatency * 1000), privacy: .public) ms)")
        musicOutputting = playerProcessesOutputting()
        if musicOutputting {
            startIO()
            setStatus(.silent)
        } else {
            setStatus(.waiting)
        }
    }

    // MARK: Core Audio

    private struct TapError: LocalizedError {
        let what: String
        let code: OSStatus
        var errorDescription: String? { what }
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        if status != noErr {
            log.error("\(what, privacy: .public): \(status, privacy: .public)")
            throw TapError(what: what, code: status)
        }
    }

    private func build() throws {
        let desc = CATapDescription(stereoMixdownOfProcesses: playerProcessObjects())
        desc.bundleIDs = Self.bundleIDs
        desc.isProcessRestoreEnabled = true
        desc.name = "BeatBorder Beat Sync"
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(desc, &tap), "Couldn't start listening to the music")
        tapID = tap

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = address(kAudioTapPropertyFormat)
        try check(AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &format), "Couldn't read the audio format")
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else {
            throw TapError(what: "The music's audio format isn't supported", code: 0)
        }

        // Tap-only by default: adding the output device would also open its input streams, which
        // on a headset means the microphone (and AirPods dropping into call-quality audio).
        let output = try musicOutputDevice()
        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "BeatBorder Music Tap",
            kAudioAggregateDeviceUIDKey: "local.beatborder.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[String: Any]](),
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ] as [String: Any]],
        ]
        if clockWithOutputDevice {
            let uid = try deviceUID(output)
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = uid
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: uid]]
        }
        var agg = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg), "Couldn't set up audio capture")
        aggregateID = agg

        watchDevice(output)
        deviceLatency = outputLatency(of: output, sampleRate: nominalRate(of: output))
        // Configure on the IO queue: any callback still queued from the last device finishes first.
        let rate = format.mSampleRate, hop = analysisHop
        io.sync { detector.configure(sampleRate: rate, hop: hop) }
        detector.setLatency(deviceLatency + userOffset)
        ioStats.withLock { $0 = IOStats() }

        var proc: AudioDeviceIOProcID?
        let block = Self.makeIOBlock(detector: detector, stats: ioStats,
                                     interleaved: format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
                                     channels: Int(format.mChannelsPerFrame))
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, io, block), "Couldn't set up audio capture")
        procID = proc
    }

    /// Built outside any actor so the closure isn't inferred to be main-actor isolated (in Swift 6
    /// that inserts an executor check that traps on the audio thread). Captures only thread-safe state.
    private static func makeIOBlock(detector: BeatDetector, stats: OSAllocatedUnfairLock<IOStats>,
                                    interleaved: Bool, channels: Int) -> AudioDeviceIOBlock {
        return { @Sendable _, input, inputTime, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let now = CACurrentMediaTime()
            var peak: Float = 0
            if let b = abl.first, let p = b.mData?.assumingMemoryBound(to: Float.self), b.mDataByteSize > 0 {
                vDSP_maxmgv(p, 1, &peak, vDSP_Length(Int(b.mDataByteSize) / MemoryLayout<Float>.size))
            }
            let nonZero = peak > 0
            stats.withLock { s in
                s.lastCallback = now
                if nonZero { s.lastNonZero = now }
            }
            let host = inputTime.pointee.mFlags.contains(.hostTimeValid) ? inputTime.pointee.mHostTime : 0
            detector.process(abl, interleaved: interleaved, channels: channels, hostTime: host)
        }
    }

    private func teardown() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                if ioRunning { AudioDeviceStop(aggregateID, procID) }
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        ioRunning = false
        stopWatchdog()
        aggregateID = kAudioObjectUnknown
        tapID = kAudioObjectUnknown
    }

    // MARK: Listeners
    //
    // Uses the C-function listener API: removing a *block* listener from Swift silently does
    // nothing, because every call bridges a new block.

    private static let systemSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyServiceRestarted,
        kAudioHardwarePropertyProcessObjectList,
    ]
    private static let processSelectors: [AudioObjectPropertySelector] = [
        kAudioProcessPropertyIsRunningOutput,
        kAudioProcessPropertyDevices,
    ]
    fileprivate static let deviceLatencySelectors: [AudioObjectPropertySelector] = [
        kAudioDevicePropertyLatency,
        kAudioDevicePropertySafetyOffset,
        kAudioDevicePropertyBufferFrameSize,
    ]
    fileprivate static let deviceFormatSelectors: [AudioObjectPropertySelector] = [
        kAudioDevicePropertyNominalSampleRate,
        kAudioDevicePropertyStreams,
    ]

    private var me: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func addListeners() {
        guard !listening else { return }
        listening = true
        for sel in Self.systemSelectors {
            var a = address(sel)
            AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &a, halListener, me)
        }
    }

    private func removeListeners() {
        guard listening else { return }
        listening = false
        for sel in Self.systemSelectors {
            var a = address(sel)
            AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &a, halListener, me)
        }
        for object in watchedProcesses { setProcessListeners(object, on: false) }
        watchedProcesses = []
        watchDevice(kAudioObjectUnknown)
    }

    private func setProcessListeners(_ object: AudioObjectID, on: Bool) {
        for sel in Self.processSelectors {
            var a = address(sel, sel == kAudioProcessPropertyDevices ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal)
            if on { AudioObjectAddPropertyListener(object, &a, halListener, me) }
            else { AudioObjectRemovePropertyListener(object, &a, halListener, me) }
        }
    }

    /// Follows the music apps' audio processes as they come and go.
    private func refreshProcesses() {
        let current = Set(playerProcessObjects())
        for gone in watchedProcesses.subtracting(current) { setProcessListeners(gone, on: false) }
        for new in current.subtracting(watchedProcesses) { setProcessListeners(new, on: true) }
        watchedProcesses = current
    }

    /// Moves the latency/format listeners to `device`.
    private func watchDevice(_ device: AudioObjectID) {
        guard device != outputDevice else { return }
        let sels = Self.deviceLatencySelectors + Self.deviceFormatSelectors
        if outputDevice != kAudioObjectUnknown {
            for sel in sels {
                var a = address(sel, sel == kAudioDevicePropertyNominalSampleRate ? kAudioObjectPropertyScopeGlobal : kAudioObjectPropertyScopeOutput)
                AudioObjectRemovePropertyListener(outputDevice, &a, halListener, me)
            }
        }
        outputDevice = device
        if device != kAudioObjectUnknown {
            for sel in sels {
                var a = address(sel, sel == kAudioDevicePropertyNominalSampleRate ? kAudioObjectPropertyScopeGlobal : kAudioObjectPropertyScopeOutput)
                AudioObjectAddPropertyListener(device, &a, halListener, me)
            }
        }
    }

    // MARK: Property helpers

    private func address(_ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private func playerProcessObjects() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &objects) == noErr else { return [] }
        return objects.filter {
            let id = bundleID(of: $0) ?? ""
            return Self.bundleIDs.contains(id) || id.hasPrefix("com.spotify.client.")
        }
    }

    private func playerProcessesOutputting() -> Bool {
        watchedProcesses.contains { object in
            var addr = address(kAudioProcessPropertyIsRunningOutput)
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &running) == noErr && running != 0
        }
    }

    private func bundleID(of object: AudioObjectID) -> String? {
        var addr = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// The device the music actually plays through: what an outputting music process reports, else
    /// the default output device (not the alert-sound device, which can differ).
    private func musicOutputDevice() throws -> AudioObjectID {
        let candidates = watchedProcesses.sorted { a, b in isOutputting(a) && !isOutputting(b) }
        for object in candidates {
            var addr = address(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size >= 4 else { continue }
            var devices = [AudioObjectID](repeating: 0, count: Int(size) / 4)
            if AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &devices) == noErr,
               let first = devices.first(where: { $0 != kAudioObjectUnknown }) {
                return first
            }
        }
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device),
                  "No audio output device")
        guard device != kAudioObjectUnknown else { throw TapError(what: "No audio output device", code: 0) }
        return device
    }

    private func isOutputting(_ object: AudioObjectID) -> Bool {
        var addr = address(kAudioProcessPropertyIsRunningOutput)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &running) == noErr && running != 0
    }

    private func deviceUID(_ device: AudioObjectID) throws -> String {
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = address(kAudioDevicePropertyDeviceUID)
        try check(AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid), "Couldn't read the output device")
        guard let uid else { throw TapError(what: "Output device has no ID", code: 0) }
        return uid.takeRetainedValue() as String
    }

    private func nominalRate(of device: AudioObjectID) -> Double {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &rate) == noErr && rate > 0 ? rate : 48_000
    }

    /// Seconds between audio being handed to the output device and it reaching the listener.
    private func outputLatency(of device: AudioObjectID, sampleRate: Double) -> Double {
        func frames(_ selector: AudioObjectPropertySelector, _ object: AudioObjectID) -> UInt32 {
            var addr = address(selector, kAudioObjectPropertyScopeOutput)
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr ? value : 0
        }
        var total = frames(kAudioDevicePropertyLatency, device)
            + frames(kAudioDevicePropertySafetyOffset, device)
            + frames(kAudioDevicePropertyBufferFrameSize, device)

        var addr = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size >= 4 {
            var streams = [AudioObjectID](repeating: 0, count: Int(size) / 4)
            if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &streams) == noErr, let first = streams.first {
                var sAddr = address(kAudioStreamPropertyLatency)
                var v: UInt32 = 0
                var s = UInt32(4)
                if AudioObjectGetPropertyData(first, &sAddr, 0, nil, &s, &v) == noErr { total += v }
            }
        }
        return sampleRate > 0 ? Double(total) / sampleRate : 0
    }
}

/// HAL property listener (C function, so it can be removed again). Runs on a HAL notification thread.
private func halListener(_ object: AudioObjectID, _ count: UInt32,
                         _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
                         _ client: UnsafeMutableRawPointer?) -> OSStatus {
    guard let client else { return noErr }
    let tap = Unmanaged<MusicAudioTap>.fromOpaque(client).takeUnretainedValue()
    let selectors = UnsafeBufferPointer(start: addresses, count: Int(count)).map(\.mSelector)
    if selectors.contains(kAudioHardwarePropertyServiceRestarted) {
        tap.serviceRestarted()
    } else if selectors.contains(kAudioHardwarePropertyProcessObjectList) {
        tap.processesChanged()
    } else if selectors.contains(kAudioProcessPropertyIsRunningOutput) {
        tap.outputStateChanged()
    } else if selectors.contains(where: { MusicAudioTap.deviceLatencySelectors.contains($0) }) {
        tap.latencyChanged()
    } else {
        // Default output device, the music app's devices, or the device's format changed.
        tap.scheduleRebuild()
    }
    return noErr
}
