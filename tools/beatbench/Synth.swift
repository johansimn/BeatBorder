import Foundation

let SR = 48_000.0

/// Deterministic noise.
struct RNG {
    var s: UInt64
    mutating func next() -> Float {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: s >> 11) & 0xFFFFF) / Float(0x80000) - 1
    }
}

struct Track {
    var name: String
    var mono: [Float]
    var kicks: [Double] = []     // true kick onsets (s from track start)
    var snares: [Double] = []
    var beats: [Double] = []     // quarter-note grid
    var bpm: Double = 0
    var notes: String = ""
    /// Segments with their own grid (tempo change / seek); beats already contains all of them.
    var events: [(Double, String)] = []
}

final class Mixer {
    var buf: [Float]
    var rng = RNG(s: 12345)
    init(seconds: Double) { buf = [Float](repeating: 0, count: Int(seconds * SR)) }

    func add(at t: Double, _ gen: (Double) -> Float, length: Double) {
        let i0 = Int(t * SR)
        let n = Int(length * SR)
        for i in 0..<n {
            let j = i0 + i
            if j < 0 { continue }
            if j >= buf.count { break }
            buf[j] += gen(Double(i) / SR)
        }
    }

    func kick(_ t: Double, amp: Float = 0.9, decay: Double = 0.28, f0: Double = 50, sweep: Double = 110, click: Float = 0.25) {
        var phase = 0.0
        var r = RNG(s: UInt64(t * 1000) &+ 7)
        var last: Float = 0
        add(at: t, { x in
            let f = f0 + sweep * exp(-x / 0.03)
            phase += 2 * .pi * f / SR
            let env = Float(min(x / 0.001, 1) * exp(-x / decay))
            let n = r.next(); let hp = n - last; last = n
            return amp * (env * Float(sin(phase)) + click * hp * Float(exp(-x / 0.003)))
        }, length: decay * 5)
    }

    func k808(_ t: Double, amp: Float = 0.9) { kick(t, amp: amp, decay: 0.7, f0: 48, sweep: 70, click: 0.1) }

    func snare(_ t: Double, amp: Float = 0.5) {
        var r = RNG(s: UInt64(t * 1000) &+ 99)
        add(at: t, { x in
            amp * (0.8 * r.next() * Float(exp(-x / 0.12)) + 0.5 * Float(sin(2 * .pi * 185 * x) * exp(-x / 0.07)))
        }, length: 0.6)
    }

    func hat(_ t: Double, amp: Float = 0.12) {
        var r = RNG(s: UInt64(t * 10000) &+ 3)
        var last: Float = 0
        add(at: t, { x in
            let n = r.next(); let hp = n - last; last = n
            return amp * hp * Float(exp(-x / 0.03))
        }, length: 0.15)
    }

    /// Low-passed saw bass note.
    func bass(_ t: Double, freq: Double, length: Double, amp: Float = 0.35) {
        var y: Float = 0
        let a = Float(1 - exp(-2 * .pi * 500 / SR))
        add(at: t, { x in
            let saw = Float(2 * (x * freq - floor(x * freq + 0.5)))
            y += (saw - y) * a
            let env = Float(min(x / 0.008, 1) * (x > length - 0.02 ? max((length - x) / 0.02, 0) : 1))
            return amp * y * env
        }, length: length)
    }

    func pad(from: Double, to: Double, freqs: [Double] = [220, 277.2, 329.6], amp: Float = 0.05) {
        var y: Float = 0
        let a = Float(1 - exp(-2 * .pi * 1200 / SR))
        add(at: from, { x in
            var s = 0.0
            for f in freqs { s += 2 * (x * f - floor(x * f + 0.5)) + 2 * (x * f * 1.004 - floor(x * f * 1.004 + 0.5)) }
            y += (Float(s) - y) * a
            let env = Float(min(x / 0.5, 1) * min((to - from - x) / 0.5, 1))
            return amp * y * max(env, 0)
        }, length: to - from)
    }

    /// Karplus–Strong pluck.
    func pluck(_ t: Double, freq: Double, amp: Float = 0.3, decay: Float = 0.996) {
        let n = max(2, Int(SR / freq))
        var line = [Float](repeating: 0, count: n)
        for i in 0..<n { line[i] = rng.next() }
        var idx = 0
        add(at: t, { _ in
            let a = line[idx], b = line[(idx + 1) % n]
            line[idx] = decay * 0.5 * (a + b)
            idx = (idx + 1) % n
            return amp * a
        }, length: 1.5)
    }

    func strum(_ t: Double, chord: [Double], amp: Float = 0.25) {
        for (i, f) in chord.enumerated() { pluck(t + Double(i) * 0.008, freq: f, amp: amp) }
    }

    /// Distorted power-chord chug.
    func chug(_ t: Double, freq: Double, length: Double, amp: Float = 0.25) {
        var y: Float = 0
        let a = Float(1 - exp(-2 * .pi * 3000 / SR))
        add(at: t, { x in
            let saw = 2 * (x * freq - floor(x * freq + 0.5)) + 2 * (x * freq * 1.5 - floor(x * freq * 1.5 + 0.5))
            let d = Float(tanh(4 * saw))
            y += (d - y) * a
            let env = Float(min(x / 0.003, 1) * exp(-x / (length * 0.8)))
            return amp * y * env
        }, length: length)
    }

    func scale(_ g: Float) { for i in buf.indices { buf[i] *= g } }
}

// MARK: Genres

/// Generic drum-pattern song. Pattern positions are in beats within a 4-beat bar.
func makeSong(name: String, bpm: Double, seconds: Double, start: Double = 0, into m: Mixer, track: inout Track,
              kicks: [Double], snares: [Double], hats: [Double], use808: Bool = false,
              bassNotes: [(Double, Double, Double)] = [], chug: Bool = false, swing: Double = 0,
              jitter: Double = 0, beatOffset: Double = 0) {
    let p = 60 / bpm
    var r = RNG(s: UInt64(bpm * 10))
    let bars = Int((seconds) / (4 * p)) + 1
    for bar in 0..<bars {
        let b0 = start + (Double(bar * 4) - beatOffset) * p
        func at(_ beat: Double) -> Double {
            var x = beat
            if swing > 0, (beat * 2).truncatingRemainder(dividingBy: 2) == 1 { x += swing }
            return b0 + x * p + jitter * Double(r.next())
        }
        for k in 0..<4 { let t = b0 + Double(k) * p; if t >= start && t < start + seconds { track.beats.append(t) } }
        for k in kicks { let t = at(k); if t >= start && t < start + seconds { use808 ? m.k808(t) : m.kick(t); track.kicks.append(t) } }
        for s in snares { let t = at(s); if t >= start && t < start + seconds { m.snare(t); track.snares.append(t) } }
        for h in hats { let t = at(h); if t >= start && t < start + seconds { m.hat(t) } }
        for (pos, f, len) in bassNotes { let t = at(pos); if t >= start && t < start + seconds { m.bass(t, freq: f, length: len * p) } }
        if chug { for e in 0..<8 { let t = at(Double(e) / 2); if t >= start && t < start + seconds { m.chug(t, freq: e < 4 ? 82.4 : 110, length: p / 2) } } }
    }
}

func genres() -> [Track] {
    var out: [Track] = []
    let dur = 40.0

    do { // EDM 128: four on the floor, off-beat bass and hats, clap on 2 and 4
        var t = Track(name: "edm128", mono: [], bpm: 128)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 128, seconds: dur, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: [(0.5, 55, 0.4), (1.5, 55, 0.4), (2.5, 65.4, 0.4), (3.5, 49, 0.4)])
        m.pad(from: 0, to: dur)
        t.mono = m.buf; out.append(t)
    }
    do { // Hip-hop 90 boom-bap, swung hats, syncopated kicks
        var t = Track(name: "hiphop90", mono: [], bpm: 90)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 90, seconds: dur, into: m, track: &t, kicks: [0, 1.75, 2.5], snares: [1, 3],
                 hats: [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5], bassNotes: [(0, 55, 1.5), (2.5, 49, 1.2)], swing: 0.08)
        m.pad(from: 0, to: dur, freqs: [174.6, 220, 261.6])
        t.mono = m.buf; out.append(t)
    }
    do { // Rock 120: kick 1 & 3 (+ "and of 3"), snare 2 & 4, 8th hats, distorted guitar
        var t = Track(name: "rock120", mono: [], bpm: 120)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 120, seconds: dur, into: m, track: &t, kicks: [0, 2, 2.5], snares: [1, 3],
                 hats: [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5], chug: true, jitter: 0.006)
        t.mono = m.buf; out.append(t)
    }
    do { // Pop 100: kick 1, "and of 2", 3; bass 8ths on the root
        var t = Track(name: "pop100", mono: [], bpm: 100)
        let m = Mixer(seconds: dur)
        var notes: [(Double, Double, Double)] = []
        for e in 0..<8 { notes.append((Double(e) / 2, e < 4 ? 55 : 73.4, 0.45)) }
        makeSong(name: t.name, bpm: 100, seconds: dur, into: m, track: &t, kicks: [0, 1.5, 2], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: notes)
        m.pad(from: 0, to: dur, freqs: [261.6, 329.6, 392])
        t.mono = m.buf; out.append(t)
    }
    do { // Trap 140 half-time: 808s, snare on beat 3, 16th hats
        var t = Track(name: "trap140half", mono: [], bpm: 140)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 140, seconds: dur, into: m, track: &t, kicks: [0, 2.75, 3.5], snares: [2],
                 hats: (0..<16).map { Double($0) / 4 }, use808: true)
        m.pad(from: 0, to: dur, freqs: [155.6, 185, 233])
        t.mono = m.buf; out.append(t)
    }
    do { // Acoustic 80: strummed guitar, no drums (strong strum on beats, light on off-beats)
        var t = Track(name: "acoustic80", mono: [], bpm: 80)
        let m = Mixer(seconds: dur)
        let p = 60.0 / 80
        var b = 0.0
        while b < dur {
            t.beats.append(b)
            m.strum(b, chord: [82.4, 123.5, 164.8, 207.7, 246.9, 329.6], amp: 0.22)
            m.strum(b + p / 2, chord: [164.8, 207.7, 246.9, 329.6], amp: 0.1)
            b += p
        }
        t.mono = m.buf; out.append(t)
    }
    do { // Quiet intro: 10 s of soft pad + sparse piano-ish plucks at about -30 dB, then EDM 124
        var t = Track(name: "quietIntro124", mono: [], bpm: 124)
        let m = Mixer(seconds: dur)
        m.pad(from: 0, to: 10.5, amp: 0.01)
        for (i, f) in [261.6, 329.6, 392, 523.3, 392, 329.6, 261.6, 196].enumerated() { m.pluck(0.5 + Double(i) * 1.2, freq: f, amp: 0.03) }
        makeSong(name: t.name, bpm: 124, seconds: dur - 10, start: 10, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: [(0.5, 55, 0.4), (1.5, 55, 0.4), (2.5, 65.4, 0.4), (3.5, 49, 0.4)])
        t.events = [(10, "drums enter")]
        t.mono = m.buf; out.append(t)
    }
    do { // Tempo change: 120 for 20 s, then 132
        var t = Track(name: "tempo120to132", mono: [], bpm: 132)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 120, seconds: 20, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5])
        makeSong(name: t.name, bpm: 132, seconds: 20, start: 20, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5])
        t.events = [(20, "tempo 120 -> 132")]
        t.mono = m.buf; out.append(t)
    }
    do { // Pause and resume: EDM 124, paused at 15 s for 1.21 s (2.5 beats, so the grid is half a beat off), resumes mid-bar
        var t = Track(name: "pauseResume124", mono: [], bpm: 124)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 124, seconds: 15, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5],
                 bassNotes: [(0.5, 55, 0.4), (1.5, 55, 0.4), (2.5, 65.4, 0.4), (3.5, 49, 0.4)])
        // Resume: song position continues from 15 s, so its grid is shifted by the pause length.
        makeSong(name: t.name, bpm: 124, seconds: dur - 16.21, start: 16.21, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: [(0.5, 55, 0.4), (1.5, 55, 0.4), (2.5, 65.4, 0.4), (3.5, 49, 0.4)],
                 beatOffset: (15 / (60 / 124)).truncatingRemainder(dividingBy: 4))
        t.events = [(15, "pause"), (16.21, "resume")]
        t.mono = m.buf; out.append(t)
    }
    do { // Seek: EDM 124, at 15 s jumps half a beat (no silence), like scrubbing within the track
        var t = Track(name: "seek124", mono: [], bpm: 124)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 124, seconds: 15, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5],
                 bassNotes: [(0.5, 55, 0.4), (1.5, 55, 0.4), (2.5, 65.4, 0.4), (3.5, 49, 0.4)])
        makeSong(name: t.name, bpm: 124, seconds: dur - 15, start: 15, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: [0.5, 1.5, 2.5, 3.5], bassNotes: [(0.5, 55, 0.4), (1.5, 55, 0.4), (2.5, 65.4, 0.4), (3.5, 49, 0.4)],
                 beatOffset: -0.5)
        t.events = [(15, "seek (+0.5 beat)")]
        t.mono = m.buf; out.append(t)
    }
    do { // Breakdown: EDM 126, drums stop 16-24 s (pad + bass only), then return
        var t = Track(name: "breakdown126", mono: [], bpm: 126)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 126, seconds: 16, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5])
        m.pad(from: 0, to: dur, amp: 0.06)
        let p = 60.0 / 126
        var b = 16.0
        while b < 24 { m.bass(b, freq: 55, length: 2 * p, amp: 0.3); b += 2 * p }
        let off = (24 / p).truncatingRemainder(dividingBy: 4)
        makeSong(name: t.name, bpm: 126, seconds: dur - 24, start: 24, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3], hats: [0.5, 1.5, 2.5, 3.5], beatOffset: off - 4 * floor(off / 4))
        t.events = [(16, "breakdown"), (24, "drop")]
        t.mono = m.buf; out.append(t)
    }
    do { // Fast DnB 174: kick 1 & "and of 3", snare 2 & 4
        var t = Track(name: "dnb174", mono: [], bpm: 174)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 174, seconds: dur, into: m, track: &t, kicks: [0, 2.5], snares: [1, 3], hats: (0..<8).map { Double($0) / 2 })
        m.pad(from: 0, to: dur)
        t.mono = m.buf; out.append(t)
    }
    do { // Techno 130: four on the floor over a rolling 41 Hz saw bass on every off-16th
        var t = Track(name: "techno130", mono: [], bpm: 130)
        let m = Mixer(seconds: dur)
        var notes: [(Double, Double, Double)] = []
        for b in 0..<4 { for k in 1..<4 { notes.append((Double(b) + Double(k) / 4, 41.2, 0.23)) } }
        makeSong(name: t.name, bpm: 130, seconds: dur, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [],
                 hats: (0..<16).map { Double($0) / 4 }, bassNotes: notes)
        t.mono = m.buf; out.append(t)
    }
    do { // Hardstyle 150: four on the floor, off-beat hats
        var t = Track(name: "hardstyle150", mono: [], bpm: 150)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 150, seconds: dur, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [],
                 hats: [0.5, 1.5, 2.5, 3.5])
        m.pad(from: 0, to: dur, freqs: [196, 233, 293.7])
        t.mono = m.buf; out.append(t)
    }
    do { // Gabber 190: four on the floor, snare 2 & 4, 16th hats
        var t = Track(name: "gabber190", mono: [], bpm: 190)
        let m = Mixer(seconds: dur)
        makeSong(name: t.name, bpm: 190, seconds: dur, into: m, track: &t, kicks: [0, 1, 2, 3], snares: [1, 3],
                 hats: (0..<16).map { Double($0) / 4 })
        t.mono = m.buf; out.append(t)
    }
    return out
}
