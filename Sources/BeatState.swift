import Foundation
import os

/// A fixed-size ring of timed events (kicks or accents), newest written last. Inline storage, so
/// the audio thread never allocates when it writes and the render loop can copy it cheaply.
///
/// Events are stamped for when they will be *heard* (detection time plus output latency), so on
/// Bluetooth or AirPlay several of them can still be in the future. The ring is deep enough to hold
/// every event of the longest supported latency (3 s), so none is overwritten before it is shown.
struct EventRing<let Count: Int> {
    var times = InlineArray<Count, Double>(repeating: -100)
    var strengths = InlineArray<Count, Float>(repeating: 0)
    /// Total events ever written; the newest is at `(written - 1) % Count`.
    var written: UInt64 = 0

    mutating func add(_ time: Double, _ strength: Float) {
        let i = Int(written % UInt64(Count))
        times[i] = time
        strengths[i] = strength
        written &+= 1
    }

    mutating func removeAll() {
        for i in 0..<Count { times[i] = -100; strengths[i] = 0 }
    }

    /// The latest event that has happened by `time` (largest stamp <= time).
    func latest(before time: Double) -> (time: Double, strength: Float)? {
        var best: (time: Double, strength: Float)?
        for i in 0..<Count where times[i] <= time && times[i] > -99 {
            if best == nil || times[i] > best!.time { best = (times[i], strengths[i]) }
        }
        return best
    }

    /// The event closest to `time`, if one lies within `window` seconds of it.
    func nearest(to time: Double, within window: Double) -> (time: Double, strength: Float)? {
        var best: (time: Double, strength: Float)?
        var bestGap = window
        for i in 0..<Count where times[i] > -99 {
            let gap = abs(times[i] - time)
            if gap < bestGap { bestGap = gap; best = (times[i], strengths[i]) }
        }
        return best
    }

    /// Whether any event lies in `range`.
    func any(in range: ClosedRange<Double>) -> Bool {
        for i in 0..<Count where range.contains(times[i]) { return true }
        return false
    }
}

/// What the audio analyser has heard most recently. Written from the audio queue, read by the
/// render loop. Times are in `CACurrentMediaTime()` seconds, stamped for when the sound reaches the
/// listener (so they already include the output device's latency and the user's sync offset).
struct BeatSnapshot {
    /// Kicks (full beat flashes). 32 covers ~5 kicks/s for 3 s of output latency, with room to spare.
    var kicks = EventRing<32>()
    /// Snare/clap-type accents (sparkles). Up to ~11/s, so 48 covers 3 s of latency.
    var accents = EventRing<48>()
    var period: Double = 0          // seconds per beat from the tempo tracker, 0 while unknown
    var gridTime: Double = 0        // a beat on the tempo grid (latency-stamped); 0 while unknown
    var tempoConfidence: Float = 0  // 0..1
    var level: Float = 0            // loudness relative to the recent peak, 0..1
    var power: Float = 0            // absolute loudness (mean square), for drop detection
    var breath: Float = 0           // bass energy relative to its own average, 0..1
    /// When the most recent audible hop reaches the listener (latency-stamped like the beats).
    var lastSoundTime: Double = -100
    /// Spectrum in 24 log-spaced bands (40 Hz–14 kHz), each 0..1 against its own recent peak.
    var bands = InlineArray<24, Float>(repeating: 0)

    var beatCount: UInt64 { kicks.written }

    /// A detected kick within `window` seconds of `time`, if any.
    func beat(near time: Double, within window: Double) -> (time: Double, strength: Float)? {
        kicks.nearest(to: time, within: window)
    }

    /// The most recent kick that has already happened at `now`.
    func latestBeat(before now: Double) -> (time: Double, strength: Float)? {
        kicks.latest(before: now)
    }
}

final class BeatState: @unchecked Sendable {
    static let shared = BeatState()
    /// Posted on the main queue when sound returns after a silence, so a renderer that stopped
    /// drawing while nothing played can wake up at once.
    static let soundDidStart = Notification.Name("BeatBorderSoundDidStart")

    private let lock = OSAllocatedUnfairLock(initialState: BeatSnapshot())

    func update(_ body: (inout BeatSnapshot) -> Void) {
        lock.withLock { body(&$0) }
    }

    var snapshot: BeatSnapshot { lock.withLock { $0 } }
}
