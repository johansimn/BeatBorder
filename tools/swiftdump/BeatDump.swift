import AudioToolbox
import Foundation

// The app's BeatDetector on synthetic songs (tools/beatbench/Synth.swift), fed 480-frame mono
// buffers stamped exactly like the tap's IO block (host time of the buffer's first frame). The
// Dart test rebuilds the same PCM with a port of Synth.swift and checks its FNV hash first.
// Written to beat.json.

private let T0 = 100.0
private let bufferFrames = 480        // 10 ms at 48 kHz, so every buffer start is an exact host time

private final class Box: @unchecked Sendable { var soundStarts: [Double] = []; var now = 0.0 }

/// FNV-1a over the samples' bit patterns: proves the Dart synth made the very same PCM.
private func fnv(_ x: [Float]) -> String {
    var h: UInt64 = 0xcbf29ce484222325
    for v in x {
        var b = v.bitPattern
        for _ in 0..<4 { h ^= UInt64(b & 0xFF); h = h &* 0x100000001b3; b >>= 8 }
    }
    return String(h, radix: 16)
}

private struct Song {
    let name: String
    let seconds: Double
    let build: (Mixer, inout Track) -> Void
}

private let edmBass: [(Double, Double, Double)] = [(0.5, 55, 0.4), (1.5, 55, 0.4), (2.5, 65.4, 0.4), (3.5, 49, 0.4)]

private let songs: [Song] = [
    Song(name: "edm128", seconds: 24) { m, t in
        makeSong(name: t.name, bpm: 128, seconds: 24, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: edmBass)
        m.pad(from: 0, to: 24)
    },
    Song(name: "hiphop90", seconds: 24) { m, t in
        makeSong(name: t.name, bpm: 90, seconds: 24, into: m, track: &t, kicks: [0, 1.75, 2.5], snares: [1, 3],
                 hats: [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5], bassNotes: [(0, 55, 1.5), (2.5, 49, 1.2)], swing: 0.08)
        m.pad(from: 0, to: 24, freqs: [174.6, 220, 261.6])
    },
    Song(name: "pauseResume124", seconds: 26) { m, t in
        makeSong(name: t.name, bpm: 124, seconds: 15, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: edmBass)
        makeSong(name: t.name, bpm: 124, seconds: 26 - 16.21, start: 16.21, into: m, track: &t, kicks: [0, 1, 2, 3],
                 snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5], bassNotes: edmBass,
                 beatOffset: (15 / (60 / 124)).truncatingRemainder(dividingBy: 4))
    },
    Song(name: "breakdown126", seconds: 32) { m, t in
        makeSong(name: t.name, bpm: 126, seconds: 16, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5])
        m.pad(from: 0, to: 32, amp: 0.06)
        let p = 60.0 / 126
        var b = 16.0
        while b < 24 { m.bass(b, freq: 55, length: 2 * p, amp: 0.3); b += 2 * p }
        let off = (24 / p).truncatingRemainder(dividingBy: 4)
        makeSong(name: t.name, bpm: 126, seconds: 8, start: 24, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], beatOffset: off - 4 * floor(off / 4))
    },
    Song(name: "acoustic80", seconds: 16) { m, t in
        let p = 60.0 / 80
        var b = 0.0
        while b < 16 {
            m.strum(b, chord: [82.4, 123.5, 164.8, 207.7, 246.9, 329.6], amp: 0.22)
            m.strum(b + p / 2, chord: [164.8, 207.7, 246.9, 329.6], amp: 0.1)
            b += p
        }
    },
    // A song change (tempo reset) at 12.5 s and a seek (phase reset) at 18 s.
    Song(name: "songChange", seconds: 24) { m, t in
        makeSong(name: t.name, bpm: 128, seconds: 12, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: edmBass)
        makeSong(name: t.name, bpm: 100, seconds: 11.5, start: 12.5, into: m, track: &t, kicks: [0, 1.5, 2], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: [(0, 55, 0.45), (2, 73.4, 0.45)])
        m.pad(from: 0, to: 24, freqs: [261.6, 329.6, 392])
    },
]

private struct Run {
    let song: String
    let hop: Int
    let latency: Double
    var resets: [(Double, String)] = []
}

private let runs: [Run] = [
    Run(song: "edm128", hop: 512, latency: 0), Run(song: "edm128", hop: 256, latency: 0.0285), Run(song: "edm128", hop: 128, latency: 0),
    Run(song: "hiphop90", hop: 512, latency: 0.0285), Run(song: "hiphop90", hop: 256, latency: 0), Run(song: "hiphop90", hop: 128, latency: 0.0285),
    Run(song: "pauseResume124", hop: 512, latency: 0), Run(song: "pauseResume124", hop: 256, latency: 0.0285),
    Run(song: "pauseResume124", hop: 128, latency: 0),
    Run(song: "breakdown126", hop: 256, latency: 0),
    Run(song: "acoustic80", hop: 256, latency: 0.0285),
    Run(song: "songChange", hop: 128, latency: 0.0285, resets: [(12.5, "tempo"), (18, "phase")]),
]

private func beatRun(_ run: Run, _ pcm: [Float]) -> J {
    BeatState.shared.update { $0 = BeatSnapshot() }
    let det = BeatDetector()
    let box = Box()
    det.onSoundStart = { box.soundStarts.append(box.now) }
    det.configure(sampleRate: SR, hop: run.hop)
    det.setLatency(run.latency)
    var kicks: [J] = [], accents: [J] = [], snaps: [J] = [], bands: [J] = []
    var seenK: UInt64 = 0, seenA: UInt64 = 0
    var pending = run.resets
    var buffer = 0
    var samples = pcm
    var start = 0
    while start < samples.count {
        let count = min(bufferFrames, samples.count - start)
        let rel = Double(buffer) * 0.01
        while let r = pending.first, rel >= r.0 {
            pending.removeFirst()
            if r.1 == "tempo" { det.resetTempo() } else { det.resetPhase() }
        }
        let nanos = UInt64(T0 * 1e9) + UInt64(buffer) * 10_000_000
        let host = AudioConvertNanosToHostTime(nanos)
        precondition(AudioConvertHostTimeToNanos(host) == nanos, "host time round trip")
        box.now = rel
        samples.withUnsafeMutableBufferPointer { p in
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * 4),
                                                                               mData: p.baseAddress! + start))
            withUnsafeMutablePointer(to: &abl) { det.process(UnsafeMutableAudioBufferListPointer($0), interleaved: true, channels: 1, hostTime: host) }
        }
        let s = BeatState.shared.snapshot
        func drain<let C: Int>(_ ring: EventRing<C>, _ seen: inout UInt64, into out: inout [J]) {
            let fresh = Int(ring.written - seen)
            precondition(fresh <= C)
            for k in stride(from: fresh, to: 0, by: -1) {
                let i = Int((ring.written - UInt64(k)) % UInt64(C))
                out.append(.a([.d(ring.times[i] - T0), .f(ring.strengths[i])]))
            }
            seen = ring.written
        }
        drain(s.kicks, &seenK, into: &kicks)
        drain(s.accents, &seenA, into: &accents)
        buffer += 1
        start += count
        if buffer % 50 == 0 {
            snaps.append(.a([.d(Double(buffer) * 0.01), .d(s.period), .d(s.gridTime > 0 ? s.gridTime - T0 : 0), .f(s.tempoConfidence),
                             .f(s.level), .f(s.power), .f(s.breath), .d(s.lastSoundTime - T0)]))
        }
        if buffer % 200 == 0 {
            bands.append(.a([.d(Double(buffer) * 0.01)] + (0..<24).map { .f(s.bands[$0]) }))
        }
    }
    return .o([("song", .s(run.song)), ("hop", .i(run.hop)), ("latency", .d(run.latency)),
               ("resets", .a(run.resets.map { .a([.d($0.0), .s($0.1)]) })),
               ("soundStarts", .doubles(box.soundStarts)),
               ("kicks", .a(kicks)), ("accents", .a(accents)), ("snapshots", .a(snaps)), ("bands", .a(bands))])
}

@MainActor
func dumpBeat(_ dir: URL) {
    var pcm: [String: [Float]] = [:]
    var songInfo: [J] = []
    for song in songs {
        var t = Track(name: song.name, mono: [])
        let m = Mixer(seconds: song.seconds)
        song.build(m, &t)
        pcm[song.name] = m.buf
        songInfo.append(.o([("name", .s(song.name)), ("seconds", .d(song.seconds)), ("samples", .i(m.buf.count)),
                            ("fnv", .s(fnv(m.buf))), ("kicks", .doubles(t.kicks))]))
    }
    var out: [J] = []
    for run in runs { out.append(beatRun(run, pcm[run.song]!)) }
    J.o([("t0", .d(T0)), ("bufferFrames", .i(bufferFrames)), ("sampleRate", .d(SR)), ("songs", .a(songInfo)), ("runs", .a(out))])
        .write(to: dir.appendingPathComponent("beat.json"), breakDepth: 3)
}
