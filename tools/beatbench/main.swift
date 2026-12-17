import AppKit
import AudioToolbox
import CoreAudio
import QuartzCore

// Offline bench for BeatBorder's beat path: feeds synthetic songs and Apple Loops into the app's real
// BeatDetector (Sources/BeatDetector.swift) in 512-frame interleaved stereo buffers with host
// timestamps, exactly like the tap's IO block, and runs the app's real LightEngine at the display
// rate to see when the light actually flashes. No audio permission or Spotify needed.
//
//   ./beatbench.sh [synth|scenarios|latency|intro|loops|e2e|flash|idle|wake|cpu|check] [-quality extreme]
//
// Settings come from launch arguments (e.g. `-quality extreme -mode musicSync`), which never touch
// the app's own preferences.

let T0 = 100.0
let quality = Settings.shared.quality
let hopSize = quality.analysisHop
let fps = Double(quality.musicFrameRate)
/// When a frame drawn at wall time w reaches the eye. The engine is told this time (in the app it's
/// the display link's target time plus the measured present delay).
func shownTime(_ w: Double, fps: Double) -> Double { w + 1 / fps + 0.008 }

struct Snap { var time: Double; var period: Double; var grid: Double; var conf: Float }

struct RunResult {
    var kicks: [(Double, Float)] = []      // published kick stamps (track seconds, latency removed)
    var accents: [(Double, Float)] = []    // published accents (latency removed)
    var snaps: [Snap] = []
    var flashes: [Double] = []             // display times of pulse attacks (track s, latency removed)
    var reattacks = 0
    var accentsShown = 0
    var maxFlashesPerSecond = 0
    var maxSwing: Float = 0
    var frames = 0
    var lumnFrames = 0
    var constellationFrames = 0
    var maxPulse: Float = 0
}

/// Output latency of the MacBook Pro speakers measured on the audit Mac (28.5 ms).
let speakers = 0.0285

@MainActor
func run(_ tr: Track, hop: Int = hopSize, fps: Double = fps, latency: Double = speakers, resets: [Double] = []) -> RunResult {
    BeatState.shared.update { $0 = BeatSnapshot() }
    let det = BeatDetector()
    det.configure(sampleRate: SR, hop: hop)
    det.setLatency(latency)
    let engine = LightEngine()
    engine.setPalette([.white])
    var stereo = [Float](repeating: 0, count: tr.mono.count * 2)
    for i in tr.mono.indices { stereo[2 * i] = tr.mono[i]; stereo[2 * i + 1] = tr.mono[i] }
    let n = tr.mono.count
    var r = RunResult()
    var seenKicks: UInt64 = 0, seenAccents: UInt64 = 0
    var wall = T0 + 1 / fps
    var start = 0
    var prevPulse: Float = 0, prevAccent: Float = 0, prevPulseDelta: Float = 0
    let softRun = Settings.shared.mode == .lumn || Settings.shared.mode == .constellation
    var lastFlash = -100.0
    var lums: [(Double, Float)] = []
    var pendingResets = resets.sorted()
    while start < n {
        let cnt = min(512, n - start)
        let bufEnd = T0 + Double(start + cnt) / SR
        // Frames due before this buffer is delivered (IO callbacks arrive ~2 ms after the buffer ends).
        while wall <= bufEnd + 0.002 {
            let t = shownTime(wall, fps: fps)
            let f = engine.frame(at: t)
            let dPulse = f.pulse - prevPulse
            // Lumn eases its pulse in over several frames, so detect the first rising frame of
            // each swell instead of requiring one-frame jump. Neon keeps the raw jump check.
            let rising = softRun ? (dPulse > 0.02 && prevPulseDelta <= 0) : (dPulse > 0.12)
            if rising {
                if t - lastFlash < 0.1 { r.reattacks += 1 }
                lastFlash = t
                r.flashes.append(t - latency - T0)
            }
            if f.accent - prevAccent > 0.08 { r.accentsShown += 1 }
            r.frames += 1
            if f.lumn { r.lumnFrames += 1 }
            if f.constellation { r.constellationFrames += 1 }
            r.maxPulse = max(r.maxPulse, f.pulse)
            prevPulse = f.pulse; prevAccent = f.accent; prevPulseDelta = dPulse
            lums.append((t, FlashGovernor.luminance(f)))
            wall += 1 / fps
        }
        if let first = pendingResets.first, Double(start) / SR >= first {
            pendingResets.removeFirst()
            det.resetPhase()
        }
        let host = AudioConvertNanosToHostTime(UInt64((T0 + Double(start) / SR) * 1e9))
        stereo.withUnsafeMutableBufferPointer { p in
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(cnt * 8), mData: p.baseAddress! + start * 2))
            withUnsafeMutablePointer(to: &abl) { det.process(UnsafeMutableAudioBufferListPointer($0), interleaved: true, channels: 2, hostTime: host) }
        }
        let s = BeatState.shared.snapshot
        func drain<let C: Int>(_ ring: EventRing<C>, _ seen: inout UInt64, into out: inout [(Double, Float)]) {
            let fresh = Int(ring.written - seen)
            for k in stride(from: min(fresh, C), to: 0, by: -1) {
                let i = Int((ring.written - UInt64(k)) % UInt64(C))
                out.append((ring.times[i] - latency - T0, ring.strengths[i]))
            }
            seen = ring.written
        }
        drain(s.kicks, &seenKicks, into: &r.kicks)
        drain(s.accents, &seenAccents, into: &r.accents)
        r.snaps.append(Snap(time: bufEnd - T0, period: s.period, grid: s.gridTime > 0 ? s.gridTime - latency - T0 : 0, conf: s.tempoConfidence))
        start += cnt
    }
    (r.maxFlashesPerSecond, r.maxSwing) = wcagFlashes(lums)
    return r
}

/// WCAG 2.3.1 general flashes: opposing changes of >= 0.1 relative luminance (darker side < 0.8);
/// returns the most flashes (pairs of opposing changes) in any 1 s window and the largest swing.
func wcagFlashes(_ series: [(Double, Float)]) -> (Int, Float) {
    guard let v0 = series.first?.1 else { return (0, 0) }
    var transitions: [Double] = []
    var swing: Float = 0
    var hi = v0, lo = v0, dir = 0
    for (t, v) in series {
        switch dir {
        case 0:
            hi = max(hi, v); lo = min(lo, v)
            if hi - lo >= 0.1, lo < 0.8 {
                transitions.append(t); swing = max(swing, hi - lo)
                if v == hi { dir = 1; hi = v } else { dir = -1; lo = v }
            }
        case 1:
            hi = max(hi, v)
            if hi - v >= 0.1, v < 0.8 { transitions.append(t); swing = max(swing, hi - v); dir = -1; lo = v }
        default:
            lo = min(lo, v)
            if v - lo >= 0.1, lo < 0.8 { transitions.append(t); swing = max(swing, v - lo); dir = 1; hi = v }
        }
    }
    var best = 0, j = 0
    for i in transitions.indices {
        while transitions[i] - transitions[j] > 1.0 { j += 1 }
        best = max(best, (i - j + 1) / 2)
    }
    return (best, swing)
}

/// Music starts after 12 s of silence while the light rests (display link paused). Like the app, the
/// link only runs while wantedFrameRate > 0, and the detector's onSoundStart (posted to the main queue,
/// a few ms later) wakes it the way OverlayController does.
final class WakeBox: @unchecked Sendable { var wakeAt = -1.0; var now = 0.0 }

@MainActor
func wakeRun(_ tr: Track, latency lat: Double, silence: Double = 12) -> (first: Double?, recall: Double, frames: Int) {
    BeatState.shared.update { $0 = BeatSnapshot() }
    let det = BeatDetector(); det.configure(sampleRate: SR, hop: hopSize); det.setLatency(lat)
    let engine = LightEngine(); engine.setPalette([.white])
    let box = WakeBox()
    det.onSoundStart = { box.wakeAt = box.now + 0.003 }
    let mono = [Float](repeating: 0, count: Int(silence * SR)) + Array(tr.mono.prefix(Int(20 * SR)))
    var stereo = [Float](repeating: 0, count: mono.count * 2)
    for i in mono.indices { stereo[2 * i] = mono[i]; stereo[2 * i + 1] = mono[i] }
    var running = true, wall = T0 + 1 / fps, start = 0, frames = 0
    var flashes: [Double] = [], prevPulse: Float = 0, prevPulseDelta: Float = 0
    let softRun = Settings.shared.mode == .lumn || Settings.shared.mode == .constellation
    while start < mono.count {
        let cnt = min(512, mono.count - start)
        let bufEnd = T0 + Double(start + cnt) / SR
        if !running, box.wakeAt > 0, box.wakeAt <= bufEnd + 0.002 {
            running = true
            wall = T0 + ((box.wakeAt - T0) * fps).rounded(.up) / fps
            engine.stayAwake(until: box.wakeAt + 3.5)
            box.wakeAt = -1
        }
        while running, wall <= bufEnd + 0.002 {
            let t = shownTime(wall, fps: fps)
            let f = engine.frame(at: t)
            frames += 1
            let dPulse = f.pulse - prevPulse
            let rising = softRun ? (dPulse > 0.02 && prevPulseDelta <= 0) : (dPulse > 0.12)
            if rising { flashes.append(t - lat - T0 - silence) }
            prevPulse = f.pulse; prevPulseDelta = dPulse
            if engine.wantedFrameRate <= 0 { running = false } else { wall += 1 / fps }
        }
        if !running, wall <= bufEnd { wall = bufEnd }
        box.now = bufEnd + 0.002
        let host = AudioConvertNanosToHostTime(UInt64((T0 + Double(start) / SR) * 1e9))
        stereo.withUnsafeMutableBufferPointer { p in
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(cnt * 8), mData: p.baseAddress! + start * 2))
            withUnsafeMutablePointer(to: &abl) { det.process(UnsafeMutableAudioBufferListPointer($0), interleaved: true, channels: 2, hostTime: host) }
        }
        start += cnt
    }
    let m = match(flashes, tr.kicks.filter { $0 < 20 }, tol: 0.05, from: 0, to: 20)
    return (flashes.first, m.r, frames)
}

// MARK: Metrics

struct Match { var tp = 0, fp = 0, fn = 0; var offsets: [Double] = []
    var p: Double { tp + fp == 0 ? 0 : Double(tp) / Double(tp + fp) }
    var r: Double { tp + fn == 0 ? 0 : Double(tp) / Double(tp + fn) }
    var f: Double { p + r == 0 ? 0 : 2 * p * r / (p + r) }
}

func match(_ det: [Double], _ truth: [Double], tol: Double, from: Double = 0, to: Double = .infinity) -> Match {
    let d = det.filter { $0 >= from && $0 < to }.sorted()
    let t = truth.filter { $0 >= from && $0 < to }.sorted()
    var used = [Bool](repeating: false, count: d.count)
    var m = Match()
    for x in t {
        var best = -1; var bestErr = tol
        for (i, y) in d.enumerated() where !used[i] { let e = abs(y - x); if e <= bestErr { bestErr = e; best = i } }
        if best >= 0 { used[best] = true; m.tp += 1; m.offsets.append(d[best] - x) } else { m.fn += 1 }
    }
    m.fp = used.filter { !$0 }.count
    return m
}

func pct(_ xs: [Double], _ q: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted(); return s[min(s.count - 1, max(0, Int((Double(s.count - 1) * q).rounded())))]
}
func ms(_ x: Double) -> String { x.isNaN ? "  -  " : String(format: "%+5.1f", x * 1000) }
func f2(_ x: Double) -> String { String(format: "%.2f", x) }

func gridAccuracy(_ r: RunResult, _ beats: [Double], from: Double, to: Double = .infinity) -> (frac: Double, err: [Double]) {
    var ok = 0, total = 0
    var errs: [Double] = []
    var si = 0
    for b in beats where b >= from && b < to {
        total += 1
        while si + 1 < r.snaps.count, r.snaps[si + 1].time <= b - 0.1 { si += 1 }
        let s = r.snaps[si]
        guard s.conf > 0.45, s.period > 0.25, s.grid != 0 else { continue }
        let g = s.grid + ((b - s.grid) / s.period).rounded() * s.period
        errs.append(g - b)
        if abs(g - b) <= 0.07 { ok += 1 }
    }
    return (total == 0 ? 0 : Double(ok) / Double(total), errs)
}

func lockTime(_ r: RunResult, bpm: Double, after: Double = 0) -> (time: Double, octave: String) {
    let truthP = 60 / bpm
    var runStart = -1.0
    var kind = ""
    for s in r.snaps where s.time >= after {
        let good = s.conf > 0.45 && s.period > 0
        var k = ""
        if good {
            for (mult, name) in [(1.0, "1x"), (2.0, "half-tempo"), (0.5, "double-tempo"), (1.5, "3:2"), (2.0 / 3, "2:3")] where abs(s.period / (truthP * mult) - 1) < 0.04 { k = name; break }
        }
        if !k.isEmpty, k == kind || runStart < 0 {
            if runStart < 0 { runStart = s.time; kind = k }
            if s.time - runStart >= 3 { return (runStart - after, kind) }
        } else { runStart = -1; kind = "" }
    }
    return (.nan, "never")
}

func finalBPM(_ r: RunResult) -> String {
    guard let s = r.snaps.last, s.period > 0 else { return "  -  " }
    return String(format: "%5.1f", 60 / s.period)
}

func demoted(_ r: RunResult, _ kicks: [Double]) -> Int {
    let beatTimes = r.kicks.map(\.0)
    let missed = kicks.filter { k in !beatTimes.contains { abs($0 - k) <= 0.05 } }
    return missed.filter { k in r.accents.contains { abs($0.0 - k) <= 0.05 } }.count
}

struct Summary { var name: String; var kickF1: Double; var flashF1: Double; var stamp: Double; var light: Double; var lightP90: Double; var reattacks: Int; var flashes: Int; var bpmOK: Bool }

@MainActor
func report(_ tr: Track) -> Summary {
    let r = run(tr)
    let beatTimes = r.kicks.map(\.0)
    let lock = lockTime(r, bpm: tr.bpm)
    let g = gridAccuracy(r, tr.beats, from: 8)
    var line = "\(tr.name.padding(toLength: 15, withPad: " ", startingAt: 0)) "
    var sum = Summary(name: tr.name, kickF1: .nan, flashF1: .nan, stamp: .nan, light: .nan, lightP90: .nan, reattacks: r.reattacks, flashes: r.maxFlashesPerSecond, bpmOK: lock.octave == "1x")
    if !tr.kicks.isEmpty {
        let m = match(beatTimes, tr.kicks, tol: 0.05)
        let fm = match(r.flashes, tr.kicks, tol: 0.05, from: 3)
        line += "kick F1 \(f2(m.f)) P \(f2(m.p)) R \(f2(m.r)) stamp \(ms(pct(m.offsets, 0.5))) p90 \(ms(pct(m.offsets, 0.9))) dem \(demoted(r, tr.kicks)) | flash F1 \(f2(fm.f)) light-vs-kick \(ms(pct(fm.offsets, 0.5))) p90 \(ms(pct(fm.offsets, 0.9)))"
        sum.kickF1 = m.f; sum.flashF1 = fm.f; sum.stamp = pct(m.offsets, 0.5); sum.light = pct(fm.offsets, 0.5); sum.lightP90 = pct(fm.offsets, 0.9)
    } else {
        line += "no kicks in track: \(r.kicks.count) kicks fired, \(r.flashes.count) flashes"
    }
    line += " | tempo \(finalBPM(r)) (\(String(format: "%.0f", tr.bpm))) lock \(lock.time.isNaN ? "never" : String(format: "%.1fs", lock.time)) \(lock.octave) grid@beat \(f2(g.frac))"
    line += " | reattacks \(r.reattacks) flashes/s \(r.maxFlashesPerSecond)"
    print(line)
    return sum
}

// MARK: Modes

let args = CommandLine.arguments
let mode = args.count > 1 && !args[1].hasPrefix("-") ? args[1] : "synth"
print("BeatBorder beatbench: quality \(quality.rawValue) (hop \(hopSize), \(Int(fps)) fps), Beat Punch \(Settings.shared.sensitivity), reduce flashing \(Settings.shared.reduceFlashing)")

MainActor.assumeIsolated {
    let tracks = genres()

    if mode == "synth" || mode == "check" {
        print("=== Synthetic songs (40 s, built-in speaker latency 28.5 ms) ===")
        var sums: [Summary] = []
        for tr in tracks { sums.append(report(tr)) }
        let f1 = sums.filter { !$0.kickF1.isNaN }
        print(String(format: "MEAN kick F1 %.3f  flash F1 %.3f  | median stamp %@ ms  light-vs-kick %@ ms | reattacks %d | max flashes/s %d | correct tempo %d/%d",
                     f1.map(\.kickF1).reduce(0, +) / Double(f1.count), f1.map(\.flashF1).reduce(0, +) / Double(f1.count),
                     ms(pct(f1.map(\.stamp), 0.5)), ms(pct(f1.map(\.light), 0.5)), sums.map(\.reattacks).reduce(0, +),
                     sums.map(\.flashes).max() ?? 0, sums.filter(\.bpmOK).count, sums.count))
        if mode == "check" {
            var fails: [String] = []
            let edm = sums.first { $0.name == "edm128" }!
            if edm.kickF1 < 0.95 { fails.append("edm128 kick F1 \(f2(edm.kickF1)) < 0.95") }
            let meanF1 = f1.map(\.kickF1).reduce(0, +) / Double(f1.count)
            if meanF1 < 0.9 { fails.append("mean kick F1 \(f2(meanF1)) < 0.90") }
            if abs(edm.light) > 0.01 { fails.append("edm128 light-vs-kick \(ms(edm.light)) ms beyond ±10 ms") }
            // Repeating patterns must predict slow, low-confidence trap kicks before detection.
            let trap = sums.first { $0.name == "trap140half" }!
            if abs(trap.light) > 0.010 || trap.lightP90 > 0.025 {
                fails.append("trap140half light-vs-kick \(ms(trap.light)) ms p90 \(ms(trap.lightP90)) ms")
            }
            let dnb = sums.first { $0.name == "dnb174" }!
            if dnb.lightP90 > 0.015 { fails.append("dnb174 light-vs-kick p90 \(ms(dnb.lightP90)) ms") }
            if sums.map(\.reattacks).reduce(0, +) > 8 { fails.append("double flashes: \(sums.map(\.reattacks).reduce(0, +))") }
            if (sums.map(\.flashes).max() ?? 0) > 3 { fails.append("more than 3 flashes/s") }
            let intro = tracks.first { $0.name == "quietIntro124" }!
            let ri = run(intro)
            let phantom = ri.kicks.filter { $0.0 < 10 }.count
            if phantom > 2 { fails.append("quiet intro: \(phantom) phantom kicks") }
            let edmT = tracks.first { $0.name == "edm128" }!
            let rl = run(edmT, latency: 2.0)
            if Settings.shared.mode.needsBeat {
                let fm = match(rl.flashes, edmT.kicks, tol: 0.05, from: 3)
                if fm.r < 0.9 { fails.append("2 s latency: flash recall \(f2(fm.r))") }
            }
            if Settings.shared.mode == .constellation {
                let cr = run(edmT)
                if cr.constellationFrames != cr.frames || cr.frames == 0 { fails.append("constellation: frame was not marked as the constellation look") }
                if cr.maxPulse < 0.5 { fails.append("constellation: beat swell never fired (max pulse \(f2(Double(cr.maxPulse))))") }
                if cr.maxFlashesPerSecond > 3 { fails.append("constellation: more than 3 flashes/s") }
                let wk = wakeRun(edmT, latency: 0.2)
                if (wk.first ?? 99) > 1.0 || wk.recall < 0.9 {
                    fails.append("constellation wake from rest: first flash \(wk.first.map { f2($0) } ?? "never") s, recall \(f2(wk.recall))")
                }
            } else if Settings.shared.mode == .lumn {
                let lr = run(edmT)
                if lr.lumnFrames != lr.frames || lr.frames == 0 { fails.append("lumn: frame was not marked as the Lumn look") }
                if lr.maxPulse < 0.5 { fails.append("lumn: beat swell never fired (max pulse \(f2(Double(lr.maxPulse))))") }
                if (lr.maxFlashesPerSecond) > 3 { fails.append("lumn: more than 3 flashes/s") }
                let ring = LightEngine()
                ring.setPalette([NSColor(hex: 0xFF0000), NSColor(hex: 0x0000FF)])
                var rf = ring.frame(at: T0)
                for i in 1...90 { rf = ring.frame(at: T0 + Double(i) / 60) }
                let primaryShare = Double(rf.lut.filter { $0.x > $0.z }.count) / Double(max(rf.lut.count, 1))
                if abs(primaryShare - 0.6) > 0.04 { fails.append("lumn: palette share \(f2(primaryShare)) is not 60/40") }
                if abs(rf.lut.count - LightEngine.lutSize) != 0 { fails.append("lumn: palette ring size \(rf.lut.count)") }
                // Waking from rest: the light must come back with the music, Bluetooth latency included.
                let wk = wakeRun(edmT, latency: 0.2)
                if (wk.first ?? 99) > 1.0 || wk.recall < 0.9 {
                    fails.append("wake from rest: first flash \(wk.first.map { f2($0) } ?? "never") s, recall \(f2(wk.recall))")
                }
            } else if Settings.shared.mode.needsBeat {
                let nr = run(edmT)
                if nr.lumnFrames != 0 { fails.append("neon mode: Lumn look leaked into another mode") }
                let wk = wakeRun(edmT, latency: 0.2)
                if (wk.first ?? 99) > 1.0 || wk.recall < 0.9 {
                    fails.append("wake from rest: first flash \(wk.first.map { f2($0) } ?? "never") s, recall \(f2(wk.recall))")
                }
            } else {
                // Flow, Calm and Still do not flash to the beat; make sure they stay quiet.
                let nr = run(edmT)
                if nr.lumnFrames != 0 { fails.append("non-beat mode: Lumn look leaked into another mode") }
                if !nr.flashes.isEmpty { fails.append("non-beat mode flashed \(nr.flashes.count) times") }
            }
            // Frame-rate and resolution presets stay aligned with the other BeatBorder platforms.
            if FrameRateLimit.allCases.map(\.rawValue) != ["30", "60", "75", "90", "100", "120", "144", "165", "180", "240", "360", "480", "infinite"] {
                fails.append("frame-rate presets changed")
            }
            if RenderResolution.allCases.map(\.rawValue) != ["native", "360p", "480p", "720p", "1080p", "2k", "4k", "5k", "6k", "8k"] {
                fails.append("resolution presets changed")
            }
            let hd = CGSize(width: 1920, height: 1080)
            if abs(RenderResolution(rawValue: "4k")!.renderScale(logicalSize: hd, backing: 2, quality: .extreme) - 2) > 0.001 {
                fails.append("4K resolution scale is not 2x on a 1080p Retina panel")
            }
            if abs(RenderResolution(rawValue: "8k")!.renderScale(logicalSize: hd, backing: 2, quality: .extreme) - 4) > 0.001 {
                fails.append("8K resolution scale is not 4x on a 1080p Retina panel")
            }
            if RenderResolution(rawValue: "native")!.renderScale(logicalSize: hd, backing: 2, quality: .low) != 1 {
                fails.append("Native resolution broke the Battery Saver half-resolution rule")
            }
            print(fails.isEmpty ? "CHECK PASSED" : "CHECK FAILED:\n  " + fails.joined(separator: "\n  "))
            if !fails.isEmpty { exit(1) }
        }
    }

    if mode == "scenarios" {
        print("=== Scenario windows (kick recall after the event) ===")
        for tr in tracks where !tr.events.isEmpty {
            // The app resets the phase when the player reports a seek; the synthetic seek has no silence.
            let resets = tr.name == "seek124" ? [15.05] : []
            for (label, rs) in [("", [Double]()), (" +seek reset", resets)] where label.isEmpty || !rs.isEmpty {
                let r = run(tr, resets: rs)
                let beatTimes = r.kicks.map(\.0)
                for (t, what) in tr.events {
                    var parts: [String] = []
                    for (a, b) in [(0.0, 3.0), (3.0, 6.0), (6.0, 10.0)] {
                        let m = match(beatTimes, tr.kicks, tol: 0.05, from: t + a, to: t + b)
                        let fm = match(r.flashes, tr.kicks, tol: 0.05, from: t + a, to: t + b)
                        let missed = tr.kicks.filter { k in k >= t + a && k < t + b && !beatTimes.contains { abs($0 - k) <= 0.05 } }
                        let dem = missed.filter { k in r.accents.contains { abs($0.0 - k) <= 0.05 } }.count
                        let g = gridAccuracy(r, tr.beats, from: t + a, to: t + b)
                        parts.append("[\(Int(a))-\(Int(b))s] kick R \(f2(m.r)) P \(f2(m.p)) flash R \(f2(fm.r)) P \(f2(fm.p)) dem \(dem) grid \(f2(g.frac))")
                    }
                    print("\(tr.name)\(label) @\(t)s \(what): " + parts.joined(separator: "  "))
                }
                if tr.name == "quietIntro124" {
                    print("  quiet intro: \(r.kicks.filter { $0.0 < 10 }.count) kicks / \(r.flashes.filter { $0 < 10 }.count) flashes before the drums")
                }
                if tr.name == "breakdown126" {
                    print("  breakdown 16-24 s: \(r.kicks.filter { $0.0 >= 16.2 && $0.0 < 24 }.count) kicks, \(r.flashes.filter { $0 >= 16.2 && $0 < 24 }.count) flashes")
                }
            }
        }
    }

    if mode == "latency" {
        print("=== Output latency (edm128 and rock120) ===")
        for name in ["edm128", "rock120"] {
            let tr = tracks.first { $0.name == name }!
            for lat in [0.0, 0.15, 0.25, 0.5, 2.0, 2.9] {
                let r = run(tr, latency: lat)
                let fm = match(r.flashes, tr.kicks, tol: 0.05, from: 3)
                print("\(name) latency \(Int(lat * 1000)) ms: kicks \(r.kicks.count), flash-kick R \(f2(fm.r)) light-vs-kick \(ms(pct(fm.offsets, 0.5))) | accents published \(r.accents.count) shown \(r.accentsShown)")
            }
        }
    }

    if mode == "intro" {
        for gain in [Float(0.3), 1, 10] {
            var t = Track(name: "intro", mono: [], bpm: 124)
            let m = Mixer(seconds: 10)
            m.pad(from: 0, to: 10, amp: 0.01 * gain)
            for (i, f) in [261.6, 329.6, 392, 523.3, 392, 329.6, 261.6, 196].enumerated() { m.pluck(0.5 + Double(i) * 1.2, freq: f, amp: 0.03 * gain) }
            var rms: Float = 0; for v in m.buf { rms += v * v }; rms = sqrt(rms / Float(m.buf.count))
            t.mono = m.buf
            let r = run(t)
            print(String(format: "pad + 8 plucks, no drums, %.1f dBFS RMS: %d kicks, %d flashes, %d accents in 10 s", 20 * log10(rms), r.kicks.count, r.flashes.count, r.accents.count))
        }
        let m = Mixer(seconds: 10); m.pad(from: 0, to: 10, amp: 0.05)
        let r = run(Track(name: "pad", mono: m.buf, bpm: 120))
        print("sustained pad only: \(r.kicks.count) kicks, \(r.flashes.count) flashes in 10 s")
    }

    if mode == "loops" || mode == "e2e" {
        let root = "/Library/Audio/Apple Loops/Apple/"
        var all: [(String, [String])] = [
            ("HipHop Afloat", ["01 Hip Hop/Afloat Beat.caf", "01 Hip Hop/Afloat Sub Bass.caf", "01 Hip Hop/Afloat Pad.caf", "01 Hip Hop/Afloat Synth Arp.caf"]),
            ("HipHop Ascension", ["01 Hip Hop/Ascension Beat.caf", "01 Hip Hop/Ascension Sub Bass.caf", "01 Hip Hop/Ascension Arp 01.caf"]),
            ("HipHop Brooklyn", ["01 Hip Hop/Brooklyn Noir Beat.caf", "01 Hip Hop/Brooklyn Noir Swag Bass.caf", "01 Hip Hop/Brooklyn Noir Flute.caf"]),
        ]
        let fm = FileManager.default
        for folder in ["02 Electro House", "03 Dubstep", "04 Modern RnB", "07 Chillwave", "08 Indie Disco", "09 Disco Funk", "10 Vintage Breaks", "11 Blues Garage", "13 Drummer"] {
            let files = ((try? fm.contentsOfDirectory(atPath: root + folder)) ?? []).filter { $0.hasSuffix(".caf") && ($0.contains("Beat") || $0.contains("Break") || folder == "13 Drummer") }.sorted()
            for f in files.prefix(folder == "13 Drummer" ? 6 : 4) { all.append(("\(folder.dropFirst(3)): \(f.dropLast(4))", [folder + "/" + f])) }
        }
        if mode == "e2e" {
            all = all.filter { $0.0.contains("Blueprint Beat 01") || $0.0.contains("Big Cow Bell") }
            if all.isEmpty { all = [("Electro House: Blueprint Beat 01", ["02 Electro House/Blueprint Beat 01.caf"])] }
        }
        var lockOK = 0, count = 0, gridSum = 0.0, pSum = 0.0, rSum = 0.0
        var offsets: [Double] = []
        for (name, files) in all {
            guard let tr = loopTrack(name: name, files: files.map { root + $0 }, seconds: 30) else { continue }
            if mode == "e2e" {
                for lat in [0.0, 0.0285, 0.2] {
                    let r = run(tr, latency: lat)
                    let m = match(r.flashes, tr.beats, tol: 0.08, from: 8)
                    print("\(name.padding(toLength: 34, withPad: " ", startingAt: 0)) latency \(String(format: "%5.1f", lat * 1000)) ms: light vs sound med \(ms(pct(m.offsets, 0.5))) p10 \(ms(pct(m.offsets, 0.1))) p90 \(ms(pct(m.offsets, 0.9))) ms, reattacks \(r.reattacks)")
                }
                continue
            }
            let r = run(tr)
            let onGrid = match(r.kicks.map(\.0), tr.beats, tol: 0.07, from: 6)
            let lock = lockTime(r, bpm: tr.bpm)
            let g = gridAccuracy(r, tr.beats, from: 8)
            print("\(name.padding(toLength: 42, withPad: " ", startingAt: 0)) \(String(format: "%5.1f", tr.bpm)) BPM | on-grid P \(f2(onGrid.p)) R \(f2(onGrid.r)) offset med \(ms(pct(onGrid.offsets, 0.5))) | tempo \(finalBPM(r)) lock \(lock.time.isNaN ? "never" : String(format: "%4.1fs", lock.time)) \(lock.octave.padding(toLength: 12, withPad: " ", startingAt: 0)) grid@beat \(f2(g.frac))")
            if !onGrid.offsets.isEmpty { offsets.append(pct(onGrid.offsets, 0.5)) }
            gridSum += g.frac
            pSum += onGrid.p
            rSum += onGrid.r
            lockOK += lock.octave == "1x" ? 1 : 0
            count += 1
        }
        if count > 0 {
            print(String(format: "Loops: %d | mean grid@beat %.2f | correct tempo lock %d/%d | median kick stamp vs grid %@ ms | mean on-grid precision %.2f recall %.2f", count, gridSum / Double(count), lockOK, count, ms(pct(offsets, 0.5)), pSum / Double(count), rSum / Double(count)))
        }
    }

    if mode == "trace", args.count > 2 {
        // Tempo tracker and light over time for one synthetic song: ./beatbench.sh trace edm128
        let tr = tracks.first { $0.name == args[2] }!
        let r = run(tr)
        var next = 0.0
        for s in r.snaps where s.time >= next {
            next = s.time + 1
            let err = s.grid != 0 && s.period > 0 ? { () -> Double in
                let b = tr.beats.min { abs($0 - s.time) < abs($1 - s.time) } ?? 0
                return (s.grid + ((b - s.grid) / s.period).rounded() * s.period) - b }() : .nan
            let flashes = r.flashes.filter { $0 >= s.time - 1 && $0 < s.time }.count
            let kicks = r.kicks.filter { $0.0 >= s.time - 1 && $0.0 < s.time }.count
            print(String(format: "%5.1f s  %6.1f BPM conf %.2f grid err %@ ms | last 1 s: %d kicks, %d flashes", s.time, s.period > 0 ? 60 / s.period : 0, s.conf, ms(err), kicks, flashes))
        }
    }

    if mode == "flash" {
        print("=== Flashes per second (WCAG 2.3.1 limit: 3) and largest luminance swing, white palette ===")
        for tr in tracks {
            let r = run(tr)
            print("\(tr.name.padding(toLength: 15, withPad: " ", startingAt: 0)) max flashes in 1 s: \(r.maxFlashesPerSecond)  largest swing \(String(format: "%.2f", r.maxSwing))")
        }
    }

    if mode == "wake" {
        for lat in [0.0, 0.0285, 0.2, 2.0] {
            let w = wakeRun(tracks.first { $0.name == "edm128" }!, latency: lat)
            let first = w.first.map { String(format: "%.2f s", $0) } ?? "never"
            print("latency \(Int(lat * 1000)) ms: music after 12 s of rest -> first flash \(first), flash R \(f2(w.recall)) over 20 s, \(w.frames) frames drawn")
        }
    }

    if mode == "idle" {
        // 60 s with no audio, the display link following wantedFrameRate.
        BeatState.shared.update { $0 = BeatSnapshot() }
        let engine = LightEngine()
        var w = T0, frames = 0, rateTime: [Float: Double] = [:]
        var lastFrames = 0
        while w < T0 + 60 {
            _ = engine.frame(at: w)
            let rate = engine.wantedFrameRate
            frames += 1
            let step = rate > 0 ? 1 / Double(rate) : 60 - (w - T0)
            rateTime[rate, default: 0] += min(step, T0 + 60 - w)
            w += step
            if w - T0 > 50 && lastFrames == 0 { lastFrames = frames }
        }
        let parts = rateTime.sorted { $0.key > $1.key }.map { String(format: "%.0f fps for %.1f s", $0.key, $0.value) }
        print("mode \(Settings.shared.mode.rawValue): \(frames) frames in 60 s of silence (\(parts.joined(separator: ", ")))")
    }

    if mode == "cpu" {
        for hop in [512, 256] {
            let tr = tracks[0]
            BeatState.shared.update { $0 = BeatSnapshot() }
            let det = BeatDetector(); det.configure(sampleRate: SR, hop: hop)
            var stereo = [Float](repeating: 0, count: tr.mono.count * 2)
            for i in tr.mono.indices { stereo[2 * i] = tr.mono[i]; stereo[2 * i + 1] = tr.mono[i] }
            let n = tr.mono.count
            let t0 = CACurrentMediaTime()
            var start = 0
            while start < n {
                let cnt = min(512, n - start)
                let host = AudioConvertNanosToHostTime(UInt64((T0 + Double(start) / SR) * 1e9))
                stereo.withUnsafeMutableBufferPointer { p in
                    var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(cnt * 8), mData: p.baseAddress! + start * 2))
                    withUnsafeMutablePointer(to: &abl) { det.process(UnsafeMutableAudioBufferListPointer($0), interleaved: true, channels: 2, hostTime: host) }
                }
                start += cnt
            }
            let el = CACurrentMediaTime() - t0
            print("hop \(hop): \(String(format: "%.3f", el / (Double(n) / SR) * 100))% of one core, \(String(format: "%.1f", el / Double(n / 512) * 1e6)) us per 512-frame buffer")
        }
        let engine = LightEngine()
        let t0 = CACurrentMediaTime()
        for i in 0..<20_000 { _ = engine.frame(at: T0 + Double(i) / 120) }
        print(String(format: "LightEngine.frame(at:): %.2f us per frame", (CACurrentMediaTime() - t0) / 20_000 * 1e6))
    }
}
