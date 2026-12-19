import AppKit
import MediaAccessibility

// The app's LightEngine driven by a scripted scene: music starting and stopping, palette changes,
// kicks and accents published like the detector does (stamped for when they're heard, published a
// little later), tempo grids of every confidence, a drop, a pause, NaN inputs, every animation mode,
// quality, Beat Punch, Reduce Flashing, the equalizer and moving-lights toggles, a frame-rate cap,
// the light switched off and on, and a long silence until it rests. The script itself is written
// into light.json, so the Dart test replays exactly the same input. Continuous audio values come
// from the closed-form `scene` functions below (mirrored in test/support/light_scene.dart).

private let T0 = 100.0

private struct Script {
    var frames: [(Double, Double, Int)] = []           // (start, dt, count): t = T0 + (start + k * dt)
    var music: [(Double, Double)] = []
    var tempo: [(Double, Double, Double, Double, Float)] = []  // from, to, period, grid (rel), confidence
    var kicks: [(Double, Float, Double)] = []           // time (rel), strength, publish (rel)
    var accents: [(Double, Float, Double)] = []
    var power: [(Double, Double, Double)] = []          // from, to, base
    var nan: [(Double, Double)] = []
    var settings: [(Double, String, String)] = []
    var palettes: [(Double, String, [[Float]])] = []    // "colors": P3 triplets, "album": L, a, b, share, isWhite
}

private func makeScript() -> Script {
    var s = Script()
    s.frames = [(0, 1.0 / 60, 1800), (30, 1.0 / 120, 1200)]
    s.frames.append((30 + Double(1199) * (1.0 / 120), 0, 1))        // the same display time again
    s.frames += [(40.5, 1.0 / 30, 225), (48, 1.0 / 60, 480)]          // after a 0.5 s gap
    s.music = [(1.5, 26.5), (27.3, 44)]
    s.power = [(0, 8, 0.01), (8, 30, 0.05), (30, 60, 0.012)]
    s.nan = [(5.0, 5.05)]

    // 124 BPM four on the floor with a two-beat hole (10.0-11.2 s), snares on 2 and 4.
    let p1 = 60.0 / 124
    var k = 0
    while 2.0 + Double(k) * p1 < 14 {
        let t = 2.0 + Double(k) * p1
        if !(t >= 10.0 && t < 11.2) {
            s.kicks.append((t, k % 4 == 0 ? 0.9 : 0.72, t + 0.018 + 0.004 * Double(k % 3)))
        }
        if k % 2 == 1 { s.accents.append((t + 0.002, 0.6, t + 0.014)) }
        k += 1
    }
    s.tempo.append((4, 6, p1, 2, 0.5))
    s.tempo.append((6, 14, p1, 2, 0.85))
    // Half-confident hip-hop pattern at 90 BPM: kicks on 1, the "a" of 2 and the "and" of 3.
    let p2 = 60.0 / 90
    for bar in 0..<3 {
        for b in [0.0, 1.75, 2.5] {
            let t = 14 + (Double(bar * 4) + b) * p2
            if t < 20 { s.kicks.append((t, 0.8, t + 0.02)) }
        }
        for b in [1.0, 3.0] {
            let t = 14 + (Double(bar * 4) + b) * p2
            if t < 20 { s.accents.append((t, 0.7, t + 0.012)) }
        }
    }
    s.tempo.append((14, 20, p2, 14, 0.3))
    // 128 BPM through the mode changes, with a 0.8 s pause at 26.5 s.
    let p3 = 60.0 / 128
    k = 0
    while 20 + Double(k) * p3 < 33 {
        let t = 20 + Double(k) * p3
        if !(t >= 26.5 && t < 27.3) { s.kicks.append((t, k % 2 == 0 ? 0.95 : 0.6, t + 0.016)) }
        if k % 2 == 1 && !(t >= 26.5 && t < 27.3) { s.accents.append((t + 0.24, 0.5, t + 0.25)) }
        k += 1
    }
    s.tempo.append((20, 33, p3, 20, 0.9))
    // Very fast kicks (four a second) for the flash governor, with and without Reduce Flashing.
    let p4 = 60.0 / 230
    k = 0
    while 33 + Double(k) * p4 < 37 {
        let t = 33 + Double(k) * p4
        s.kicks.append((t, 1.0, t + 0.015))
        s.accents.append((t + p4 / 2, 0.9, t + p4 / 2 + 0.01))
        k += 1
    }
    s.tempo.append((33, 37, p4, 33, 0.9))
    let p5 = 0.5
    k = 0
    while 37 + Double(k) * p5 < 44 {
        let t = 37 + Double(k) * p5
        s.kicks.append((t, 0.85, t + 0.02))
        k += 1
    }
    s.tempo.append((37, 44, p5, 37, 0.9))
    s.kicks.sort { $0.2 < $1.2 }
    s.accents.sort { $0.2 < $1.2 }

    s.settings = [
        (12, "quality", "normal"), (16, "sensitivity", "0.25"), (18, "quality", "low"), (19, "quality", "extreme"),
        (19, "sensitivity", "0.6"), (21, "mode", "constellation"), (23, "mode", "lumn"), (24.5, "quality", "normal"),
        (25.5, "mode", "flow"), (27, "quality", "extreme"), (28, "mode", "idle"), (29, "mode", "still"),
        (30.5, "mode", "musicSync"), (31, "intensity", "1.3"), (31, "thickness", "120"), (33, "reduceFlashing", "true"),
        (35.5, "reduceFlashing", "false"), (37, "sensitivity", "0"), (38.5, "sensitivity", "1"), (39.5, "equalizer", "false"),
        (40.2, "movingLights", "false"), (41, "frameRateLimit", "60"), (42, "enabled", "false"), (43, "enabled", "true"),
        (45, "mode", "lumn"), (47, "mode", "constellation"), (49, "mode", "musicSync"),
    ]

    func album(_ r: [(Float, Float, Float, Float, Bool)]) -> [[Float]] { r.map { [$0.0, $0.1, $0.2, $0.3, $0.4 ? 1 : 0] } }
    let albumA = album([(0.62, 0.16, 0.07, 0.42, false), (0.55, -0.05, -0.15, 0.3, false), (0.78, 0.02, 0.14, 0.18, false),
                        (0.45, 0.09, -0.12, 0.1, false)])
    let albumB = album([(0.95, 0, 0.005, 0.52, true), (0.6, 0.2, 0.09, 0.2, false), (0.7, -0.12, 0.1, 0.13, false),
                        (0.3, 0.03, -0.17, 0.08, false), (0.5, 0.0, 0.0, 0.04, false), (0.82, 0.04, -0.03, 0.03, false)])
    let sunset = Palette.blendable(ColorSource.sunset.preset!, style: .vibrant).map { [$0.p3.x, $0.p3.y, $0.p3.z] }
    s.palettes = [
        (0, "album", albumA), (6, "colors", sunset), (12, "album", albumB), (22, "album", albumB),
        (34, "colors", [[1, 0.24, 0.67], [0.17, 0.53, 0.77]]),
        (36, "colors", (0..<8).map { i in [Float(i) / 8, 1 - Float(i) / 8, 0.5] }),
        (46, "colors", []),
    ]
    return s
}

/// Continuous detector outputs while music is heard (closed form, so both languages agree).
private func sceneLevel(_ rel: Double) -> Float { Float(0.45 + 0.35 * sin(rel * 1.7)) }
private func sceneBreath(_ rel: Double) -> Float { Float(0.5 + 0.45 * sin(rel * 2.3 + 0.4)) }
private func scenePower(_ rel: Double, _ base: Double) -> Float { Float(base * (1 + 0.15 * sin(rel * 0.9))) }
private func sceneBand(_ rel: Double, _ i: Int) -> Float { Float(0.5 + 0.45 * sin(rel * (1.1 + 0.23 * Double(i)) + Double(i) * 0.7)) }

@MainActor
private func apply(_ key: String, _ value: String) {
    let s = Settings.shared
    switch key {
    case "mode": s.mode = AnimationMode(rawValue: value)!
    case "quality": s.quality = Quality(rawValue: value)!
    case "sensitivity": s.sensitivity = Double(value)!
    case "intensity": s.intensity = Double(value)!
    case "thickness": s.thickness = Double(value)!
    case "reduceFlashing": s.reduceFlashing = value == "true"
    case "equalizer": s.equalizer = value == "true"
    case "movingLights": s.movingLights = value == "true"
    case "enabled": s.enabled = value == "true"
    case "frameRateLimit": s.frameRateLimit = FrameRateLimit(rawValue: value)!
    default: fatalError("unknown setting \(key)")
    }
}

@MainActor
func dumpLight(_ dir: URL) {
    // The engine reads these system states; the fixture assumes all of them are off.
    precondition(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "turn off Reduce Motion to dump light.json")
    precondition(!MADimFlashingLightsEnabled(), "turn off Dim Flashing Lights to dump light.json")
    precondition(!ProcessInfo.processInfo.isLowPowerModeEnabled, "turn off Low Power Mode to dump light.json")
    precondition(ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue, "Mac too hot")
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
    // Settings caches its per-frame snapshot and refreshes it on a change only: set one value (to its
    // default) so the snapshot drops whatever the theme dump left behind.
    Settings.shared.enabled = true
    precondition(Settings.shared.render.mode == .musicSync && Settings.shared.render.quality == .extreme)
    BeatState.shared.update { $0 = BeatSnapshot() }

    let script = makeScript()
    let engine = LightEngine()
    var kickIdx = 0, accentIdx = 0, settingIdx = 0, paletteIdx = 0
    var rows: [J] = [], detail: [J] = []
    var index = 0
    let lutProbe = [0, 37, 85, 128, 170, 213, 255]
    for (start, dt, count) in script.frames {
        for k in 0..<count {
            let rel = start + Double(k) * dt
            let t = T0 + rel
            while settingIdx < script.settings.count, script.settings[settingIdx].0 <= rel {
                apply(script.settings[settingIdx].1, script.settings[settingIdx].2)
                settingIdx += 1
            }
            while paletteIdx < script.palettes.count, script.palettes[paletteIdx].0 <= rel {
                let p = script.palettes[paletteIdx]
                if p.1 == "album" {
                    engine.setAlbumPalette(p.2.map { Palette.Region(lab: OKLab(L: $0[0], a: $0[1], b: $0[2]), share: $0[3], isWhite: $0[4] > 0.5) })
                } else {
                    engine.setPalette(p.2.map { NSColor(displayP3Red: CGFloat($0[0]), green: CGFloat($0[1]), blue: CGFloat($0[2]), alpha: 1) })
                }
                paletteIdx += 1
            }
            BeatState.shared.update { b in
                while kickIdx < script.kicks.count, script.kicks[kickIdx].2 <= rel {
                    b.kicks.add(T0 + script.kicks[kickIdx].0, script.kicks[kickIdx].1); kickIdx += 1
                }
                while accentIdx < script.accents.count, script.accents[accentIdx].2 <= rel {
                    b.accents.add(T0 + script.accents[accentIdx].0, script.accents[accentIdx].1); accentIdx += 1
                }
                if let seg = script.tempo.first(where: { $0.0 <= rel && rel < $0.1 }) {
                    b.period = seg.2; b.gridTime = T0 + seg.3; b.tempoConfidence = seg.4
                } else {
                    b.period = 0; b.gridTime = 0; b.tempoConfidence = 0
                }
                if script.music.contains(where: { $0.0 <= rel && rel < $0.1 }) {
                    let base = script.power.first(where: { $0.0 <= rel && rel < $0.1 })?.2 ?? 0
                    b.lastSoundTime = t - 0.004
                    b.level = sceneLevel(rel); b.breath = sceneBreath(rel); b.power = scenePower(rel, base)
                    for i in 0..<24 { b.bands[i] = sceneBand(rel, i) }
                } else {
                    b.level = 0; b.breath = 0; b.power = 0
                    for i in 0..<24 { b.bands[i] = 0 }
                }
                if script.nan.contains(where: { $0.0 <= rel && rel < $0.1 }) {
                    b.level = .nan; b.breath = .infinity; b.power = .nan; b.bands[5] = .nan
                }
            }
            let f = engine.frame(at: t)
            if index % 4 == 0 {
                rows.append(.a([.i(index), .f(f.intensity), .f(f.thickness), .f(f.phase), .f(f.clock), .f(f.pulse), .f(f.level),
                                .f(f.travel), .f(f.accent), .f(f.streaks), .f(f.drop), .f(f.eqAmount), .b(f.lumn), .b(f.constellation),
                                .i(f.lutVersion), .f(engine.wantedFrameRate), .b(engine.hearingMusic), .b(engine.balancesAlbumColors)]))
            }
            if index % 20 == 0 {
                var lut: [J] = []
                for i in lutProbe { lut += [.f(f.lut[i].x), .f(f.lut[i].y), .f(f.lut[i].z)] }
                detail.append(.a([.i(index), .a((0..<24).map { .f(f.eq[$0]) }), .a(lut)]))
            }
            index += 1
        }
    }
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)

    func trip(_ v: [(Double, Float, Double)]) -> J { .a(v.map { .a([.d($0.0), .f($0.1), .d($0.2)]) }) }
    let scriptJSON = J.o([
        ("t0", .d(T0)),
        ("frames", .a(script.frames.map { .a([.d($0.0), .d($0.1), .i($0.2)]) })),
        ("music", .a(script.music.map { .a([.d($0.0), .d($0.1)]) })),
        ("tempo", .a(script.tempo.map { .a([.d($0.0), .d($0.1), .d($0.2), .d($0.3), .f($0.4)]) })),
        ("kicks", trip(script.kicks)), ("accents", trip(script.accents)),
        ("power", .a(script.power.map { .a([.d($0.0), .d($0.1), .d($0.2)]) })),
        ("nan", .a(script.nan.map { .a([.d($0.0), .d($0.1)]) })),
        ("settings", .a(script.settings.map { .a([.d($0.0), .s($0.1), .s($0.2)]) })),
        ("palettes", .a(script.palettes.map { .a([.d($0.0), .s($0.1), .a($0.2.map { .floats($0) })]) })),
    ])
    J.o([("script", scriptJSON), ("lutProbe", .a(lutProbe.map { .i($0) })),
         ("columns", .a(["index", "intensity", "thickness", "phase", "clock", "pulse", "level", "travel", "accent", "streaks",
                         "drop", "eqAmount", "lumn", "constellation", "lutVersion", "wantedFrameRate", "hearingMusic",
                         "balancesAlbumColors"].map { .s($0) })),
         ("rows", .a(rows)), ("detail", .a(detail))])
        .write(to: dir.appendingPathComponent("light.json"), breakDepth: 2)
}
