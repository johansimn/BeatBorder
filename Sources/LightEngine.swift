import AppKit
import MediaAccessibility

/// One frame's worth of lighting parameters, shared by every display.
struct LightFrame {
    /// The palette as a 256-stop ring around the rim (gamma-encoded sRGB), already blended in
    /// OKLab with each colour holding its own stretch. Changes only while colours move.
    var lut: [SIMD4<Float>] = []
    var lutVersion = 0
    var intensity: Float = 0
    var thickness: Float = 40     // points
    var phase: Float = 0
    var clock: Float = 0
    var pulse: Float = 0
    var level: Float = 0
    var travel: Float = 0     // position of the travelling lights around the rim, wraps at 1
    var accent: Float = 0     // snare/clap sparkle envelope, 0..1
    var streaks: Float = 1    // strength of the travelling lights
    var drop: Float = 0       // burst after a breakdown, 0..1
    var eqAmount: Float = 0   // how strongly the spectrum shapes the rim, 0..1
    var eq = InlineArray<24, Float>(repeating: 0)   // smoothed spectrum bands, 0..1
    var tide = false           // render the wide, soft two-color ambient wash
    var constellation = false  // render the linked star field in the rim band
}

/// Owns the animation state (gradient rotation, palette crossfades, beat envelope) so that every
/// display shows exactly the same light, no matter how many display links ask for a frame.
///
/// Times passed to `frame(at:)` are *display* times: when the frame will be on the glass. Beats are
/// stamped for when they're heard, so comparing the two puts the flash on the sound.
@MainActor
final class LightEngine {
    static let shared = LightEngine()

    static let fallbackPalette: [NSColor] = [NSColor(hex: 0x7F5AF0), NSColor(hex: 0x2CB1FF), NSColor(hex: 0xFF6AD5)]
    static let lutSize = 256

    private var targetColors: [SIMD3<Float>] = []
    private var albumPalette: [Palette.Region] = []
    private var ringMode = AnimationMode.musicSync
    private(set) var balancesAlbumColors = false
    private var lutTarget: [OKLab] = []
    private var lutNow: [OKLab] = []
    private var lutRGB: [SIMD4<Float>] = []
    private var lutVersion = 0
    private var paletteMoving = false
    private var paletteLuminance: Float = 0.6   // mean relative luminance of the palette
    private var paletteIsRed = false            // saturated red dominates (stricter flash rule)

    private var lastTime: Double = 0
    private var phase: Double = 0
    private var travel: Double = 0
    private var streaks: Float = 1
    private var clock: Double = 0
    private var level: Float = 0
    private var master: Float = 0          // fades the whole light in and out
    private var kick: Float = 0            // extra gradient speed after a beat
    private var tempo: Double = 0          // seconds per beat while the tempo is confident
    private var eq = InlineArray<24, Float>(repeating: 0)
    private var eqSlow = InlineArray<24, Float>(repeating: 0)   // slower follower, for per-band transients
    private var eqAmount: Float = 0
    private var colorStep: Double = 0          // palette rotation added by beats, eased in
    private var colorStepTarget: Double = 0
    private var shortPower: Float = 0
    private var longPower: Float = 0
    private var musicSince: Double = -1        // when the current stretch of music started
    private var lastMusic: Double = -100       // last time music drove the light
    private var drop: Float = 0
    private var lastDrop: Double = -100
    private var rest: Float = 1                // 0 = alive, 1 = resting (static glow, nothing drawn)
    private var awakeUntil: Double = 0         // keep drawing until then, though nothing is heard yet

    // Beat envelope. One attack per beat: either the predicted grid beat or a detected kick,
    // never both (a late detection of a beat the grid already flashed only confirms it).
    private var attackTime: Double = -100
    private var attackStrength: Float = 0
    private var lastKickSeen: Double = -100
    private var kickStrength: Float = 0.7      // recent kicks' typical strength, for predicted beats
    private var lastGridIndex: Double = .nan
    private var gridHits: UInt8 = 0            // last 8 grid beats, 1 = a kick landed on it
    private var gridHitCount = 0
    private var gridMissRun = 0                // grid beats in a row with no kick
    private var smoothedPulse: Float = 0       // for the gentle attack in Reduce Flashing
    private var predictedUpTo: Double = 0      // pattern predictions already made up to this time
    private var pendingPattern: Double?        // the last pattern prediction, checked once it passes
    private var patternMisses = 0

    private var flash = FlashGovernor()
    private var dimFlashing = false
    private var dimFlashingChecked: Double = -100

    private var gridHitRate: Float {
        gridHitCount < 4 ? 0 : Float(gridHits.nonzeroBitCount) / Float(min(gridHitCount, 8))
    }

    private func recordGridHit(_ hit: Bool) {
        gridHits = (gridHits << 1) | (hit ? 1 : 0)
        gridHitCount += 1
        gridMissRun = hit ? 0 : gridMissRun + 1
    }

    private var frame = LightFrame()

    /// Whether the kick at `k` repeats a pattern: kicks also one and two bars (or half-bars) before it.
    private func patternRepeats(_ k: Double, _ beat: BeatSnapshot) -> Bool {
        for bars in [4.0, 2.0] {
            let L = bars * beat.period
            if beat.beat(near: k - L, within: 0.035) != nil, beat.beat(near: k - 2 * L, within: 0.035) != nil { return true }
        }
        return false
    }

    /// Fires a predicted kick when a repeating pattern says one is due by `limit`.
    private func predictPattern(_ beat: BeatSnapshot, upTo limit: Double) {
        let from = max(predictedUpTo, limit - 0.1)
        predictedUpTo = limit
        var due: (time: Double, strength: Float)?
        for i in 0..<beat.kicks.times.count {
            let k = beat.kicks.times[i]
            guard k > -99 else { continue }
            for bars in [4.0, 2.0] {
                let L = bars * beat.period
                let p = k + L
                guard p > from, p <= limit else { continue }
                if beat.beat(near: k - L, within: 0.035) != nil, due == nil || p < due!.time {
                    due = (p, beat.kicks.strengths[i])
                }
            }
        }
        guard let p = due, abs(p.time - attackTime) > 0.07, p.time > attackTime else { return }
        attackTime = p.time
        attackStrength = p.strength
        pendingPattern = p.time
    }

    /// Keep the frames coming until display time `time` even though nothing is heard yet. Sound is
    /// captured up to the output latency (3 s on AirPlay) before it's heard, so the light that wakes
    /// when capture first hears it must keep drawing until the sound reaches the listener, or it
    /// would look, find silence, and go straight back to rest.
    func stayAwake(until time: Double) { awakeUntil = max(awakeUntil, time) }

    /// Whether beat-synced audio is currently driving the light.
    private(set) var hearingMusic = false

    /// How often the display links should fire right now. 0 means nothing is moving.
    private(set) var wantedFrameRate: Float = 60

    init() {
        setPalette(LightEngine.fallbackPalette)
        lutNow = lutTarget
        paletteMoving = false
        lutRGB = lutNow.map { let c = $0.displayP3; return SIMD4(c.x, c.y, c.z, 1) }
        lutVersion = 1
    }

    func setPalette(_ palette: [NSColor]) {
        var p = palette.map(\.p3)
        if p.isEmpty { p = LightEngine.fallbackPalette.map(\.p3) }
        if p.count > 6 { p = Array(p.prefix(6)) }
        guard balancesAlbumColors || p != targetColors || ringMode != Settings.shared.render.mode else { return }
        balancesAlbumColors = false
        albumPalette = []
        targetColors = p
        ringMode = Settings.shared.render.mode
        setRing(currentRing())
    }

    func setAlbumPalette(_ palette: [Palette.Region]) {
        guard !palette.isEmpty,
              !balancesAlbumColors || palette != albumPalette || ringMode != Settings.shared.render.mode else { return }
        balancesAlbumColors = true
        albumPalette = palette
        ringMode = Settings.shared.render.mode
        setRing(currentRing())
    }

    /// The palette ring for the current animation mode and colour source.
    private func currentRing() -> [OKLab] {
        let labs = balancesAlbumColors
            ? albumPalette.map(\.lab)
            : targetColors.map { OKLab(displayP3: $0) }
        if ringMode == .tide { return Self.tideRing(labs) }
        if balancesAlbumColors { return Palette.ring(albumPalette, count: Self.lutSize) }
        return Self.ring(targetColors)
    }

    /// Tide's two-colour gradient: the primary colour holds 60% of the rim and the secondary 40%,
    /// with short perceptual OKLab transitions at the two boundaries. Smooth all the way around,
    /// including the wrap at the top-left corner.
    private static func tideRing(_ labs: [OKLab]) -> [OKLab] {
        let primary = labs.first ?? OKLab(displayP3: SIMD3(0.5, 0.4, 1))
        let secondary = labs.count > 1 ? labs[1] : primary
        return (0..<lutSize).map { i in
            let f = Float(i) / Float(lutSize)
            let d = min(f, 1 - f)                 // 0 at the primary centre, 0.5 opposite
            let x = max(0, min((d - 0.26) / 0.08, 1))
            let s = x * x * (3 - 2 * x)           // primary 0..26%, blend 8%, secondary 32%+
            return primary.mix(secondary, s)
        }
    }

    private func setRing(_ ring: [OKLab]) {
        lutTarget = ring
        paletteMoving = true
        let lin = ring.map(\.linearP3)
        paletteLuminance = lin.map { 0.2126 * $0.x + 0.7152 * $0.y + 0.0722 * $0.z }.reduce(0, +) / Float(lin.count)
        // Saturated red: red carries 80% or more of the linear light of at least one main colour.
        paletteIsRed = lin.contains { $0.x / max($0.x + $0.y + $0.z, 1e-4) >= 0.8 }
    }

    /// The palette spread around the rim in `lutSize` stops: each colour holds its own stretch and
    /// hands over to the next in a short perceptual (OKLab) blend.
    private static func ring(_ colors: [SIMD3<Float>]) -> [OKLab] {
        let labs = colors.map { OKLab(displayP3: $0) }
        let n = labs.count
        return (0..<lutSize).map { i in
            let f = Float(i) / Float(lutSize) * Float(n)
            let i0 = Int(f) % n, i1 = (Int(f) + 1) % n
            let x = min(max((f - Float(Int(f)) - 0.25) / 0.5, 0), 1)
            return labs[i0].mix(labs[i1], x * x * (3 - 2 * x))
        }
    }

    /// Advances the animation to display time `now` (idempotent for repeated calls with the same
    /// time) and returns the frame.
    func frame(at now: Double) -> LightFrame {
        if lastTime != 0 && now <= lastTime { return frame }
        // After a pause (light off, display asleep, resting) continue smoothly from one normal
        // frame instead of jumping a big step.
        let dt = lastTime == 0 || now - lastTime > 0.25 ? 1.0 / 60 : now - lastTime
        lastTime = now

        let s = Settings.shared.render
        let mode = s.mode
        let tide = mode == .tide
        let constellation = mode == .constellation
        // Switching between the neon and Tide looks builds the matching staircase-free palette ring
        // (the crossfade above blends it in OKLab like a song change).
        if mode != ringMode {
            ringMode = mode
            setRing(currentRing())
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if now - dimFlashingChecked > 1 {
            dimFlashingChecked = now
            dimFlashing = MADimFlashingLightsEnabled()
        }
        let gentle = s.reduceFlashing || dimFlashing || reduceMotion

        // Song-to-song crossfade of the whole rim, stop by stop in OKLab: palettes of different
        // lengths blend without a jump, and a red fading to a blue passes through violet, not grey.
        // A settled ring can be reused for the rest of a track. During a fade, only
        // re-map the stops that changed, including the last step to the exact target.
        if paletteMoving {
            let colorRate = Float(1 - exp(-dt / 0.3))
            paletteMoving = false
            var changed = false
            for i in 0..<Self.lutSize {
                let a = lutNow[i], b = lutTarget[i]
                if a == b { continue }
                if abs(a.L - b.L) + abs(a.a - b.a) + abs(a.b - b.b) < 0.002 {
                    lutNow[i] = b
                } else {
                    lutNow[i] = a.mix(b, colorRate)
                    paletteMoving = true
                }
                let c = lutNow[i].displayP3
                lutRGB[i] = SIMD4(c.x, c.y, c.z, 1)
                changed = true
            }
            if changed { lutVersion &+= 1 }
        }

        let fadeTarget: Float = s.enabled ? 1 : 0
        master += (fadeTarget - master) * Float(1 - exp(-dt / 0.3))
        if abs(master - fadeTarget) < 0.001 { master = fadeTarget }

        var beat = BeatState.shared.snapshot
        // Never let a bad value from the audio side stick in the integrators below.
        if !beat.level.isFinite { beat.level = 0 }
        if !beat.breath.isFinite { beat.breath = 0 }
        if !beat.power.isFinite { beat.power = 0 }
        let punch = Float(s.sensitivity)
        // Beat Punch 0 really is no beat flashes; from 0.3 up it scales how hard and long they hit.
        let punchGain = min(punch / 0.3, 1)
        // Extreme reacts to everything as hard and as fast as it can.
        let extreme = s.quality == .extreme
        var pulse: Float = 0
        var accent: Float = 0
        var targetLevel: Float = 0
        hearingMusic = mode.needsBeat && now - beat.lastSoundTime < 1.0
        if !hearingMusic { tempo = 0 }

        if hearingMusic {
            lastMusic = now
            let t = now
            // A predicted beat fires on the frame closest to it, so it's never more than half a frame
            // off either way (instead of up to a whole frame late).
            let ahead = 0.5 * min(dt, 1.0 / 30)
            let baseDecay: Float = extreme ? 0.085 + 0.045 * punch : 0.11 + 0.055 * punch
            let activePeriod = beat.tempoConfidence > 0.45 && beat.period > 0.25 ? beat.period : tempo
            var decay = activePeriod > 0 ? min(baseDecay, Float(min(0.24, max(0.08, activePeriod * 0.32)))) : baseDecay
            // The wide wash swells and releases a little more slowly than a neon flash.
            if tide { decay = min(0.26, max(0.12, decay * 1.3)) }

            // Tempo grid. In songs that really have a kick on (nearly) every beat, the grid owns the
            // pulse: it fires exactly on the beat instead of waiting for the detector, which always
            // hears a kick a little after it starts. Two missed grid beats in a row (a breakdown)
            // stop the predictions until kicks return.
            let gridOK = beat.tempoConfidence > 0.45 && beat.period > 0.25 && beat.gridTime > 0
            if gridOK {
                let index = ((t + ahead - beat.gridTime) / beat.period).rounded(.down)
                let g = beat.gridTime + index * beat.period
                if index != lastGridIndex {
                    if lastGridIndex.isFinite { recordGridHit(beat.beat(near: g - beat.period, within: 0.07) != nil) }
                    lastGridIndex = index
                    let predicting = beat.tempoConfidence > 0.6 && gridHitRate >= 0.75 && gridMissRun < 2
                    if predicting, abs(g - attackTime) > 0.07 {
                        attackTime = g
                        attackStrength = kickStrength
                        kick = min(kick + 0.38 * attackStrength * (0.6 + punch) * punchGain, 1.2)
                        colorStepTarget += Double(0.045 + 0.06 * attackStrength) * Double(0.6 + punch) * Double(punchGain)
                    }
                }
            } else {
                gridHits = 0
                gridHitCount = 0
                gridMissRun = 0
                lastGridIndex = .nan
            }
            // Repeating kick patterns (hip-hop, rock, breakbeats): a kick that also landed one and two
            // bars (or half-bars) ago will land again one bar (half-bar) later. Predict it, so these
            // grooves flash on time too, not only four-on-the-floor. Two misses switch it off until
            // the pattern is back.
            // A repeating kick pattern is a stronger cue than a confident tempo: half-time trap
            // grooves can keep confidence below 0.45 while their kicks repeat exactly. Predict
            // those repeats early, so the flash does not wait for the detector's 10-30 ms lag.
            if beat.tempoConfidence > 0.2, beat.period > 0.25, patternMisses < 2 {
                predictPattern(beat, upTo: t + ahead)
            }
            if let p = pendingPattern, t - p > 0.12 {
                // Was the last predicted kick real?
                if beat.beat(near: p, within: 0.07) == nil { patternMisses += 1 } else { patternMisses = 0 }
                pendingPattern = nil
            }
            // Detected kicks. Within 70 ms of the current attack it's the same beat: confirm it,
            // don't flash it twice.
            if let d = beat.latestBeat(before: t + ahead), d.time > lastKickSeen {
                lastKickSeen = d.time
                kickStrength += 0.25 * (d.strength - kickStrength)
                if patternMisses >= 2, patternRepeats(d.time, beat) { patternMisses = 0 }
                if abs(d.time - attackTime) > 0.07, d.time > attackTime {
                    attackTime = d.time
                    attackStrength = d.strength
                    kick = min(kick + 0.55 * d.strength * (0.6 + punch) * punchGain, 1.2)
                    // Each kick turns the album colours a notch around the screen.
                    colorStepTarget += Double(0.05 + 0.08 * d.strength) * Double(0.6 + punch) * Double(punchGain) * (extreme ? 1.4 : 1)
                }
            }
            if t + ahead >= attackTime, t - attackTime < 1 {
                let since = max(Float(t - attackTime), 0)
                // Instant attack, tempo-scaled decay so kicks punch distinctly against the resting glow.
                let peak = min((extreme ? 0.62 : 0.54) + 0.78 * attackStrength * (0.65 + 0.55 * punch), 1) * punchGain
                pulse = peak * exp(-since / decay)
            }

            tempo = beat.tempoConfidence > 0.45 && beat.period > 0.25 ? beat.period : 0
            if !tide, let a = beat.accents.latest(before: t), t - a.time < 0.6 {
                accent = a.strength * exp(-Float(t - a.time) / 0.11)
            }
            targetLevel = 0.5 * beat.breath + 0.5 * beat.level * beat.level

            // Equalizer: fast rise, quick fall, so the rim dances with the spectrum. Tide's wash and
            // the Constellation star field do not use per-band EQ, so skip 24 smoothed followers.
            if !tide && !constellation {
                let up = Float(1 - exp(-dt / (extreme ? 0.008 : 0.02)))
                let down = Float(1 - exp(-dt / (extreme ? 0.09 : 0.14)))
                let slow = Float(1 - exp(-dt / 0.25))
                for i in 0..<24 {
                    var v = beat.bands[i].isFinite ? beat.bands[i] : 0
                    eqSlow[i] += (v - eqSlow[i]) * slow
                    if extreme && !gentle { v = min(v + 1.2 * max(v - eqSlow[i], 0), 1) }
                    eq[i] += (v - eq[i]) * (v > eq[i] ? up : down)
                }
            }

            // Drops: real loudness (not the peak-relative level) jumping 4 dB or more above the last
            // few seconds, once the music has been playing for a while, sets off a burst.
            if musicSince < 0 {
                musicSince = now
                shortPower = beat.power
                longPower = beat.power
            }
            shortPower += (beat.power - shortPower) * Float(1 - exp(-dt / 0.4))
            longPower += (beat.power - longPower) * Float(1 - exp(-dt / 6))
            let rise = 10 * log10(max(shortPower, 1e-9) / max(longPower, 1e-9))
            if now - musicSince > 4, rise > 4, now - lastDrop > 8, !gentle {
                drop = 1
                lastDrop = now
            }
        } else if mode != .still && !reduceMotion {
            // Gentle breathing so the light still feels alive without music.
            let rate = mode == .idle ? 0.09 : 0.18
            targetLevel = Float(0.5 + 0.5 * sin(now * 2 * .pi * rate)) * 0.5
        }

        // Music Sync with nothing playing: after a while the light settles into a still glow and
        // stops drawing entirely (the first sound wakes it, see OverlayController).
        let resting = mode.needsBeat && !hearingMusic && now - lastMusic > 8
        rest += ((resting ? 1 : 0) - rest) * Float(1 - exp(-dt / (resting ? 0.8 : 0.15)))
        if resting, rest > 0.995 { rest = 1 }
        if !resting, rest < 0.005 { rest = 0 }
        targetLevel += (0.22 - targetLevel) * rest
        let motion = Double(1 - rest)

        if !hearingMusic || tide || constellation {
            let fall = Float(1 - exp(-dt / 0.3))
            for i in 0..<24 { eq[i] -= eq[i] * fall; eqSlow[i] -= eqSlow[i] * fall }
            if tide || constellation { eqAmount = 0 }
            if !hearingMusic { musicSince = -1 }
        }
        drop *= Float(exp(-dt / 1.2))
        // Follow sound actually being there right now, so a pause doesn't leave the rim dimmed by an
        // empty spectrum for a second.
        let sounding = hearingMusic && now - beat.lastSoundTime < 0.15
        if !tide && !constellation {
            eqAmount += ((s.equalizer && sounding ? 1 : 0) - eqAmount) * Float(1 - exp(-dt / (sounding ? 0.5 : 0.12)))
        }
        if eqAmount < 0.001 { eqAmount = 0 }
        colorStep += (colorStepTarget - colorStep) * (1 - exp(-dt / 0.12))
        if colorStepTarget > 1000 { colorStepTarget -= 1000; colorStep -= 1000 }

        let levelTau = targetLevel > level ? 0.03 : 0.18
        level += (targetLevel - level) * Float(1 - exp(-dt / levelTau))
        kick *= Float(exp(-dt / 0.35))
        if kick < 0.001 { kick = 0 }

        let speed = reduceMotion ? 0 : (mode.flowSpeed + Double(kick) * ((tide || constellation) ? 0.08 : 0.15)) * motion
        phase = (phase + dt * speed).truncatingRemainder(dividingBy: 1)
        // The travelling lights get a burst of speed on every kick. Tide has no comets, but its
        // travelling glow lobes use `travel`; skip the neon flow clock there. Constellation uses
        // the same travel clock for its shooting star and star-field drift.
        if tide || constellation {
            let travelSpeed = reduceMotion ? 0 : (mode.travelSpeed + Double(kick) * 0.20 + Double(drop) * 0.15) * motion
            travel = (travel + dt * travelSpeed).truncatingRemainder(dividingBy: 1)
            if constellation {
                // Twinkle and star drift run on the music clock; beats speed them up.
                let starRate = reduceMotion ? 0 : (0.9 + Double(kick) * 1.4 + Double(drop) * 0.5) * motion
                clock += dt * starRate
            }
        } else {
            let baseTravel = tempo > 0 ? (1 / tempo) / 48 : mode.travelSpeed
            let travelSpeed = reduceMotion ? 0 : (baseTravel + Double(kick) * 0.5 + Double(drop) * 0.5) * motion
            travel = (travel + dt * travelSpeed).truncatingRemainder(dividingBy: 1)
            var highs: Float = 0
            for i in 16..<24 { highs += eq[i] }
            highs /= 8
            let flowRate = extreme && tempo > 0 ? (1 / tempo) / 0.9 / 2 : Double(1 + 1.8 * highs * eqAmount)
            if mode != .still && !reduceMotion { clock += dt * flowRate * motion }
        }
        streaks += (((s.movingLights && !tide) ? 1 : 0) - streaks) * Float(1 - exp(-dt / 0.4))

        // Reduce Flashing: beats swell in over ~70 ms instead of striking. Tide always uses a
        // softer ~45 ms swell so its wide ambient wash breathes with the beat instead of flashing.
        if gentle {
            let a = Float(1 - exp(-dt / 0.07))
            smoothedPulse += (pulse - smoothedPulse) * (pulse > smoothedPulse ? a : 1)
            pulse = smoothedPulse
        } else if tide || constellation {
            let a = Float(1 - exp(-dt / 0.045))
            smoothedPulse += (pulse - smoothedPulse) * (pulse > smoothedPulse ? a : 1)
            pulse = smoothedPulse
        } else {
            smoothedPulse = pulse
        }

        frame = LightFrame(
            lut: lutRGB,
            lutVersion: lutVersion,
            intensity: Float(s.intensity) * master,
            thickness: Float(s.thickness),
            phase: Float((phase + colorStep).truncatingRemainder(dividingBy: 1)),
            clock: Float(clock.truncatingRemainder(dividingBy: 10_000)),
            pulse: pulse,
            level: level,
            travel: Float(travel),
            accent: accent,
            streaks: streaks,
            drop: drop,
            eqAmount: (tide || constellation) ? 0 : eqAmount * (extreme ? 1 : 0.5 + 0.5 * punch),
            eq: eq,
            tide: tide,
            constellation: constellation
        )
        // Photosensitivity: never more than three flashes a second (WCAG 2.3.1), and much gentler
        // changes when asked for.
        flash.limit(&frame, at: now, luminance: paletteLuminance, red: paletteIsRed, gentle: gentle)

        // Frame pacing: the chosen cap (Infinite leaves the rate to the display; Overlay clamps
        // it to the panel's maximum refresh rate) only while something moves. Breathing without
        // music needs far less, and a resting light none at all.
        let fading = master != fadeTarget
        let maxRate = s.frameRateLimit.fps ?? 1000
        // Keep drawing until fading values settle, or the light would freeze half-way. The idle
        // breathing is not "settling": it never stops, and it's slow.
        let breathing = !hearingMusic && mode != .still && !reduceMotion && rest < 1
        let settling = eqAmount > 0.003 || kick > 0.003 || drop > 0.01 || pulse > 0.003 || accent > 0.003
            || (!breathing && abs(level - targetLevel) > 0.003)
            || abs(streaks - ((s.movingLights && !tide) ? 1 : 0)) > 0.003 || abs(colorStepTarget - colorStep) > 0.001
            || (rest > 0 && rest < 1)
        if hearingMusic || fading || paletteMoving || settling || now < awakeUntil {
            wantedFrameRate = maxRate
        } else if master == 0 || mode == .still || reduceMotion || rest == 1 {
            wantedFrameRate = 0
        } else {
            wantedFrameRate = min(maxRate, mode == .flow ? 30 : 20)
        }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { wantedFrameRate = min(wantedFrameRate, 30) }
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            wantedFrameRate = min(wantedFrameRate, 60)
        }
        return frame
    }
}

/// Keeps the light within the WCAG 2.3.1 general and red flash thresholds: at most three flashes in
/// any second, where a flash is a pair of opposing changes of 10% or more in relative luminance (for
/// saturated red, judged as if the light were white, so even a dark red can't strobe).
///
/// It works on a luminance estimate of the rim 0.3 widths in from the edge (the stretch that covers
/// the most area), computed from the frame's values with the shader's own brightness curve over
/// black, and tracks changes exactly as the WCAG test counts them. A new rise is allowed only if it
/// and the fall that must follow it still fit in the trailing second; otherwise the frame's moving
/// parts (beat pulse, accents, drop, equalizer, loudness) are scaled down just enough to stay under
/// the threshold. In gentle mode nothing may rise more than 7% above the last second's low.
struct FlashGovernor {
    private var transitions: [Double] = []
    private var direction = 0          // 1 after a rise, -1 after a fall, 0 at the start
    private var high: Float = 0
    private var low: Float = 0
    private var started = false
    private var suppressing = false
    private var recent: [(time: Double, value: Float)] = []

    /// Estimated relative luminance of the rim for `f` with the dynamic parts scaled by `k`.
    static func luminance(_ f: LightFrame, k: Float = 1, paletteLuminance: Float = 1) -> Float {
        if f.constellation {
            // Sparse stars and thin links: estimate the brightest local star cluster.
            let star = 0.18 + 0.34 * f.pulse * k + 0.10 * f.level * k + 0.12 * f.drop * k
            let v = min(max(star, 0), 1) * 0.62
            return OKLab.linear(v) * paletteLuminance
        }
        if f.tide {
            // Worst-case bright Tide lobe, sampled in the wash shoulder (1.8% of the width in,
            // against a typical 7.5% thickness) where the travelling lobes and beat swell act.
            let thr = 0.075 * (1 + 0.26 * f.pulse * k + 0.05 * f.level * k + 0.12 * f.drop * k)
            let d: Float = 0.018
            let cut = 1 - smoothstep(0.86, 1.42, d / thr)
            let thin = exp(-d / (thr * 0.018))
            let wash = exp(-max(d - thr * 0.056, 0) / (thr * 0.071))
            let halo = 0.06 * exp(-d / (thr * 0.35))
            let profile = cut * (0.90 * thin + 1.85 * wash + halo)
            let drive = 0.62 + 0.95 * f.pulse * k + 0.16 * f.level * k + 0.25 * f.drop * k
            let g = profile * f.intensity * drive * 1.90
            let a = 0.98 * (1 - exp(-g * 1.85))
            let v = min(1 - exp(-g * 1.8), a)
            return OKLab.linear(v) * paletteLuminance
        }
        let d: Float = 0.3                      // distance from the edge, in widths
        let beatSwell = 1 + 0.32 * f.pulse * k + 0.07 * f.level * k + 0.14 * f.drop * k
        let near = exp(-d / (0.16 * beatSwell))
        let haze = exp(-d / (0.42 * beatSwell))
        let bloom = exp(-d / (0.7 * beatSwell)) * 0.14
        var eqMax: Float = 0
        if f.eqAmount > 0 { for i in 0..<24 { eqMax = max(eqMax, f.eq[i]) } }
        let eqGain = 1 + (0.3 + 1.4 * eqMax - 1) * f.eqAmount * k
        let lw = f.streaks                      // worst case: a travelling light passes here
        let beatWave = 1 + 0.28 * f.pulse * k
        let extra = 0.55 * lw + 1.45 * f.pulse * k + 0.35 * f.level * k + 0.85 * f.accent * lw * k + 1.1 * f.drop * k
        let drive = 0.28 + 1.85 * tanh(extra * 0.58)
        let g = (near * 0.78 * beatWave * eqGain + haze * 0.30 + bloom) * f.intensity * drive
        let v = 0.95 * (1 - exp(-g * 1.62))
        return OKLab.linear(v) * paletteLuminance
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = max(0, min((x - edge0) / (edge1 - edge0), 1))
        return t * t * (3 - 2 * t)
    }

    private static func scale(_ f: inout LightFrame, under cap: Float, weight: Float) {
        guard luminance(f, paletteLuminance: weight) > cap else { return }
        var lo: Float = 0, hi: Float = 1
        for _ in 0..<12 {
            let mid = (lo + hi) / 2
            if luminance(f, k: mid, paletteLuminance: weight) > cap { hi = mid } else { lo = mid }
        }
        f.pulse *= lo; f.accent *= lo; f.drop *= lo; f.level *= lo; f.eqAmount *= lo
    }

    mutating func limit(_ f: inout LightFrame, at now: Double, luminance lum: Float, red: Bool, gentle: Bool) {
        let weight = red ? 1 : lum
        let step: Float = 0.1
        transitions.removeAll { now - $0 >= 1.0 }

        if gentle {
            recent.removeAll { now - $0.time >= 1.0 }
            if let floor = recent.lazy.map(\.value).min() { Self.scale(&f, under: floor + 0.07, weight: weight) }
        }
        var b = Self.luminance(f, paletteLuminance: weight)
        if gentle { recent.append((now, b)) }
        if !started { started = true; high = b; low = b }

        switch direction {
        case 1:
            high = max(high, b)
            if high - b >= step, b < 0.8 { transitions.append(now); direction = -1; low = b }
        case -1:
            low = min(low, b)
            if suppressing, b - low < step * 0.95 { suppressing = false }
            if b - low >= step, low < 0.8 {
                if suppressing || transitions.count + 2 > 7 {
                    // A fourth flash this second: hold this rise under the threshold, and keep holding
                    // it until it has passed (letting it through half-way would flash twice).
                    suppressing = true
                    Self.scale(&f, under: low + step * 0.95, weight: weight)
                    b = Self.luminance(f, paletteLuminance: weight)
                } else {
                    transitions.append(now); direction = 1; high = b
                }
            }
        default:
            high = max(high, b); low = min(low, b)
            if high - low >= step, low < 0.8 {
                transitions.append(now)
                if b >= high { direction = 1; high = b } else { direction = -1; low = b }
            }
        }
    }
}
