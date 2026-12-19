import AppKit

// Settings enums and defaults, colour science, colour encodings, theme JSON and version compare,
// straight from Sources/. Written to settings.json, color.json and theme.json.

@MainActor
func dumpSettings(_ dir: URL) {
    let s = Settings.shared
    func renderScales(_ r: RenderResolution) -> J {
        var rows: [J] = []
        for (w, h) in [(390.0, 844.0), (1512.0, 982.0), (3840.0, 2160.0)] {
            for backing in [1.0, 2.0, 3.0] {
                for q in Quality.allCases {
                    rows.append(.d(Double(r.renderScale(logicalSize: CGSize(width: w, height: h), backing: backing, quality: q))))
                }
            }
        }
        return .a(rows)
    }
    let enums: [(String, J)] = [
        ("animationMode", .a(AnimationMode.allCases.map {
            .o([("raw", .s($0.rawValue)), ("title", .s($0.title)), ("subtitle", .s($0.subtitle)),
                ("needsBeat", .b($0.needsBeat)), ("travelSpeed", .d($0.travelSpeed)), ("flowSpeed", .d($0.flowSpeed))])
        })),
        ("colorStyle", .a(ColorStyle.allCases.map {
            .o([("raw", .s($0.rawValue)), ("title", .s($0.title)), ("subtitle", .s($0.subtitle))])
        })),
        ("colorSource", .a(ColorSource.allCases.map {
            .o([("raw", .s($0.rawValue)), ("title", .s($0.title)),
                ("preset", $0.preset.map { .a($0.map { .s($0.hexString) }) } ?? .null)])
        })),
        ("quality", .a(Quality.allCases.map {
            .o([("raw", .s($0.rawValue)), ("title", .s($0.title)), ("musicFrameRate", .f($0.musicFrameRate)),
                ("analysisHop", .i($0.analysisHop)), ("level", .f($0.level))])
        })),
        ("qualityRenderScale", .a(Quality.allCases.map { q in .a([1.0, 2.0, 3.0].map { .d(Double(q.renderScale(backing: $0))) }) })),
        ("frameRateLimit", .a(FrameRateLimit.allCases.map {
            .o([("raw", .s($0.rawValue)), ("title", .s($0.title)), ("fps", $0.fps.map { .f($0) } ?? .null)])
        })),
        ("renderResolution", .a(RenderResolution.allCases.map {
            .o([("raw", .s($0.rawValue)), ("title", .s($0.title)),
                ("pixelSize", $0.pixelSize.map { .a([.d(Double($0.width)), .d(Double($0.height))]) } ?? .null),
                ("targetLongEdge", $0.targetLongEdge.map { .d(Double($0)) } ?? .null),
                ("renderScale", renderScales($0))])
        })),
        ("musicSource", .a(MusicSource.allCases.map { .o([("raw", .s($0.rawValue)), ("title", .s($0.title))]) })),
        ("displayScope", .a(DisplayScope.allCases.map { .o([("raw", .s($0.rawValue)), ("title", .s($0.title))]) })),
    ]
    let defaults: [(String, J)] = [
        ("enabled", .b(s.enabled)), ("mode", .s(s.mode.rawValue)), ("colorSource", .s(s.colorSource.rawValue)),
        ("colorStyle", .s(s.colorStyle.rawValue)), ("whiteCoverAccents", .b(s.whiteCoverAccents)),
        ("intensity", .d(s.intensity)), ("thickness", .d(s.thickness)), ("sensitivity", .d(s.sensitivity)),
        ("displays", .s(s.displays.rawValue)), ("hdr", .b(s.hdr)), ("customA", .s(s.customA.encodedString)),
        ("customB", .s(s.customB.encodedString)), ("miniPlayer", .b(s.miniPlayer)), ("syncOffset", .d(s.syncOffset)),
        ("hideFromCapture", .b(s.hideFromCapture)), ("movingLights", .b(s.movingLights)), ("equalizer", .b(s.equalizer)),
        ("showInDock", .b(s.showInDock)), ("quality", .s(s.quality.rawValue)), ("frameRateLimit", .s(s.frameRateLimit.rawValue)),
        ("resolution", .s(s.resolution.rawValue)), ("reduceFlashing", .b(s.reduceFlashing)),
        ("musicSource", .s(s.musicSource.rawValue)), ("onboardingDone", .b(s.onboardingDone)),
    ]
    let r = RenderSettings()
    let render: [(String, J)] = [
        ("enabled", .b(r.enabled)), ("mode", .s(r.mode.rawValue)), ("colorStyle", .s(r.colorStyle.rawValue)),
        ("intensity", .d(r.intensity)), ("thickness", .d(r.thickness)), ("sensitivity", .d(r.sensitivity)),
        ("quality", .s(r.quality.rawValue)), ("frameRateLimit", .s(r.frameRateLimit.rawValue)),
        ("resolution", .s(r.resolution.rawValue)), ("equalizer", .b(r.equalizer)), ("movingLights", .b(r.movingLights)),
        ("reduceFlashing", .b(r.reduceFlashing)),
    ]
    J.o([("enums", .o(enums)), ("defaults", .o(defaults)), ("renderDefaults", .o(render))])
        .write(to: dir.appendingPathComponent("settings.json"), breakDepth: 3)
}

private func lab(_ l: OKLab) -> J { .a([.f(l.L), .f(l.a), .f(l.b)]) }

@MainActor
func dumpColor(_ dir: URL) {
    // Gamma-encoded inputs, including out-of-range ones (extended values) and pure neutrals.
    let samples: [SIMD3<Float>] = [
        SIMD3(0, 0, 0), SIMD3(1, 1, 1), SIMD3(0.5, 0.5, 0.5), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1),
        SIMD3(0.9, 0.3, 0.1), SIMD3(0.2, 0.6, 0.9), SIMD3(0.04, 0.02, 0.01), SIMD3(0.99, 0.98, 0.2),
        SIMD3(0.45, 0.1, 0.6), SIMD3(0.003, 0.5, 0.03), SIMD3(1.1, -0.05, 0.4), SIMD3(0.7, 0.7, 0.72),
    ]
    func conv(_ l: OKLab) -> J {
        .o([("lab", lab(l)), ("srgb", .v3(l.srgb)), ("p3", .v3(l.displayP3)), ("linearRGB", .v3(l.linearRGB)),
            ("linearP3", .v3(l.linearP3)), ("inSRGB", .b(l.inGamut(.srgb))), ("inP3", .b(l.inGamut(.displayP3))),
            ("chroma", .f(l.chroma)), ("hue", .f(l.hue)),
            ("mappedSRGB", lab(l.gamutMapped(.srgb))), ("mappedP3", lab(l.gamutMapped(.displayP3))),
            ("light", lab(Palette.light(l))), ("lightSRGB", lab(Palette.light(l, gamut: .srgb)))])
    }
    let fromSRGB = J.a(samples.map { .o([("in", .v3($0)), ("out", conv(OKLab(srgb: $0)))]) })
    let fromP3 = J.a(samples.map { .o([("in", .v3($0)), ("out", conv(OKLab(displayP3: $0)))]) })
    let fromLinearP3 = J.a(samples.map { .o([("in", .v3($0)), ("out", conv(OKLab(linearP3: $0)))]) })
    // Saturated LCh points well outside both gamuts.
    var lchRows: [J] = []
    for L in stride(from: Float(0.1), through: 0.95, by: 0.17) {
        for k in 0..<12 {
            let h = Float(k) * 0.5236 - 3.0
            let c = OKLab.lch(L, 0.32, h)
            lchRows.append(.o([("in", .a([.f(L), .f(0.32), .f(h)])), ("out", conv(c)),
                               ("maxC", .a([.f(OKLab.maxChroma(L: L, h: h, gamut: .srgb)), .f(OKLab.maxChroma(L: L, h: h, gamut: .displayP3))]))]))
        }
    }
    let cusps = J.a((0..<36).map { k -> J in
        let h = Float(k) * 0.1745 - 3.1
        return .a([.f(h), .f(Palette.cuspLightness(h, gamut: .srgb)), .f(Palette.cuspLightness(h, gamut: .displayP3))])
    })
    let mixPairs: [(OKLab, OKLab)] = [
        (OKLab(srgb: SIMD3(1, 0, 0)), OKLab(srgb: SIMD3(0, 0, 1))),
        (OKLab(srgb: SIMD3(0.9, 0.8, 0.1)), OKLab(srgb: SIMD3(0.1, 0.2, 0.9))),
        (OKLab(srgb: SIMD3(0.5, 0.5, 0.5)), OKLab(srgb: SIMD3(0.2, 0.8, 0.3))),
        (OKLab(L: 0.6, a: 0.15, b: -0.01), OKLab(L: 0.4, a: -0.14, b: 0.02)),
    ]
    let mixes = J.a(mixPairs.map { p in
        .o([("a", lab(p.0)), ("b", lab(p.1)), ("t", .a([0, 0.25, 0.5, 0.8, 1].map { lab(p.0.mix(p.1, Float($0))) }))])
    })
    let gaps = J.a([(0.1, 0.3), (-3.0, 3.0), (2.5, -2.5), (0, 6.2), (1, 1), (-1.5, 1.6), (7.0, -0.2)].map { (a: Float, b: Float) -> J in
        .a([.f(a), .f(b), .f(hueGap(a, b))])
    })

    // NSColor round trips: presets, defaults, and wide-gamut picks.
    var named: [NSColor] = LightEngine.fallbackPalette
    for src in ColorSource.allCases { named += src.preset ?? [] }
    named += [Settings.shared.customA, Settings.shared.customB]
    named += [NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1), NSColor(displayP3Red: 0, green: 1, blue: 0.3, alpha: 1),
              NSColor(displayP3Red: 0.2, green: 0.4, blue: 0.6, alpha: 1), NSColor(displayP3Red: 0.0, green: 0.0, blue: 1, alpha: 1)]
    let colours = J.a(named.map { c in
        .o([("hex", .s(c.hexString)), ("encoded", .s(c.encodedString)), ("p3", .v3(c.p3)), ("rgb", .v3(c.rgb)),
            ("lab", lab(OKLab(nsColor: c)))])
    })
    let encodedInputs = ["#FF3CAC", "2B86C5", "#ff3cac", " #00FF00 ", "#12345", "#1234567", "xyz", "",
                         "p3:1.00000,0.00000,0.00000", "p3:0.2,0.3", "p3:0.25,0.5,0.75", "p3:1.2,-0.1,0.5", "p3:a,b,c"]
    let parsed = J.a(encodedInputs.map { str in
        guard let c = NSColor(encodedString: str) else { return .o([("in", .s(str)), ("ok", .b(false))]) }
        return .o([("in", .s(str)), ("ok", .b(true)), ("p3", .v3(c.p3)), ("rgb", .v3(c.rgb)), ("hex", .s(c.hexString)),
                   ("encoded", .s(c.encodedString))])
    })

    // Palette helpers for presets and custom colours, per colour style.
    var presets: [J] = []
    for src in ColorSource.allCases {
        guard let preset = src.preset else { continue }
        for style in ColorStyle.allCases {
            presets.append(.o([("source", .s(src.rawValue)), ("style", .s(style.rawValue)),
                               ("blendable", .a(Palette.blendable(preset, style: style).map { .v3($0.p3) }))]))
        }
    }
    for style in ColorStyle.allCases {
        presets.append(.o([("source", .s("fallback")), ("style", .s(style.rawValue)),
                           ("blendable", .a(Palette.blendable(LightEngine.fallbackPalette, style: style).map { .v3($0.p3) }))]))
    }
    let customs: [NSColor] = [Settings.shared.customA, Settings.shared.customB, NSColor(hex: 0x101020), NSColor(hex: 0x7F7F7F),
                              NSColor(hex: 0xFFFFFF), NSColor(hex: 0x000000), NSColor(displayP3Red: 0.05, green: 0.6, blue: 0.1, alpha: 1)]
    var glowing: [J] = []
    for style in ColorStyle.allCases {
        let cols = customs.map { Palette.glowing($0, style: style) }
        glowing.append(.o([("style", .s(style.rawValue)), ("glowing", .a(cols.map { .v3($0.p3) })),
                           ("blendable", .a(Palette.blendable(Array(cols.prefix(2)), style: style).map { .v3($0.p3) }))]))
    }
    let customInputs = J.a(customs.map { .v3($0.p3) })

    J.o([("fromSRGB", fromSRGB), ("fromP3", fromP3), ("fromLinearP3", fromLinearP3), ("lch", .a(lchRows)),
         ("cusps", cusps), ("mix", mixes), ("hueGap", gaps), ("colours", colours), ("parsed", parsed),
         ("presets", .a(presets)), ("customInputs", customInputs), ("glowing", .a(glowing))])
        .write(to: dir.appendingPathComponent("color.json"), breakDepth: 2)
}

@MainActor
func dumpTheme(_ dir: URL) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    func enc(_ t: BeatBorderTheme) -> String { String(data: try! encoder.encode(t), encoding: .utf8)! }

    let s = Settings.shared
    let defaultEncoded = enc(BeatBorderTheme())
    let fromDefaults = enc(BeatBorderTheme(settings: s, name: "My BeatBorder"))
    // A customised setup, including a wide-gamut colour that needs the p3: encoding.
    s.mode = .lumn; s.colorSource = .custom; s.colorStyle = .trueNeutrals; s.intensity = 1.25; s.thickness = 140
    s.sensitivity = 0.33; s.quality = .low; s.frameRateLimit = .fps120; s.resolution = .k4; s.equalizer = false
    s.movingLights = false; s.reduceFlashing = true; s.whiteCoverAccents = true; s.syncOffset = -42.5
    s.customA = NSColor(displayP3Red: 0, green: 1, blue: 0.2, alpha: 1); s.customB = NSColor(hex: 0x123456); s.hdr = true
    let custom = enc(BeatBorderTheme(settings: s, name: "Night/Drive: \"neon\" ünïcode"))
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)

    // Decoding: what JSONDecoder accepts, and what `apply` makes of it (values are clamped).
    let full = ##"{"version":1,"name":"X","mode":"flow","colorSource":"ocean","colorStyle":"trueMatch","intensity":9,"thickness":5,"sensitivity":-1,"quality":"normal","equalizer":false,"movingLights":true,"reduceFlashing":true,"whiteCoverAccents":false,"syncOffset":999,"customA":"#00ff00","customB":"p3:1,0,0.5"}"##
    let inputs: [String] = [
        defaultEncoded, custom, full,
        ##"{"version":1,"name":"X","mode":"nope","colorSource":"bad","colorStyle":"bad","intensity":0.5,"thickness":30,"sensitivity":0.5,"quality":"bad","frameRateLimit":"7","resolution":"9k","equalizer":true,"movingLights":true,"reduceFlashing":false,"whiteCoverAccents":false,"syncOffset":0,"customA":"zzz","customB":"#12"}"##,
        ##"{"version":2,"name":"Future","mode":"flow","colorSource":"album","colorStyle":"vibrant","intensity":0.85,"thickness":60,"sensitivity":0.6,"quality":"extreme","equalizer":true,"movingLights":true,"reduceFlashing":false,"whiteCoverAccents":false,"syncOffset":0,"customA":"#FF3CAC","customB":"#2B86C5","extra":[1,2]}"##,
        ##"{"version":1,"name":"Missing"}"##,
        ##"{"version":1,"name":"X","mode":"flow","colorSource":"album","colorStyle":"vibrant","intensity":"loud","thickness":60,"sensitivity":0.6,"quality":"extreme","equalizer":true,"movingLights":true,"reduceFlashing":false,"whiteCoverAccents":false,"syncOffset":0,"customA":"#FF3CAC","customB":"#2B86C5"}"##,
        ##"{"version":1,"name":"X","mode":"flow","colorSource":"album","colorStyle":"vibrant","intensity":0.85,"thickness":60,"sensitivity":0.6,"quality":"extreme","equalizer":1,"movingLights":true,"reduceFlashing":false,"whiteCoverAccents":false,"syncOffset":0,"customA":"#FF3CAC","customB":"#2B86C5"}"##,
        ##"{"version":1,"name":"X","mode":"flow","colorSource":"album","colorStyle":"vibrant","intensity":0.85,"thickness":60,"sensitivity":0.6,"quality":"extreme","equalizer":true,"movingLights":true,"reduceFlashing":false,"whiteCoverAccents":false,"syncOffset":0,"customA":"#FF3CAC","customB":"#2B86C5","hdr":null,"frameRateLimit":null}"##,
        ##"[1,2,3]"##,
        ##"not json"##,
    ]
    var decoded: [J] = []
    for text in inputs {
        guard let t = try? JSONDecoder().decode(BeatBorderTheme.self, from: Data(text.utf8)) else {
            decoded.append(.o([("in", .s(text)), ("ok", .b(false))]))
            continue
        }
        UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
        t.apply(to: s)
        let after: [(String, J)] = [
            ("mode", .s(s.mode.rawValue)), ("colorSource", .s(s.colorSource.rawValue)), ("colorStyle", .s(s.colorStyle.rawValue)),
            ("quality", .s(s.quality.rawValue)), ("frameRateLimit", .s(s.frameRateLimit.rawValue)), ("resolution", .s(s.resolution.rawValue)),
            ("intensity", .d(s.intensity)), ("thickness", .d(s.thickness)), ("sensitivity", .d(s.sensitivity)),
            ("syncOffset", .d(s.syncOffset)), ("equalizer", .b(s.equalizer)), ("movingLights", .b(s.movingLights)),
            ("reduceFlashing", .b(s.reduceFlashing)), ("whiteCoverAccents", .b(s.whiteCoverAccents)),
            ("customA", .s(s.customA.encodedString)), ("customB", .s(s.customB.encodedString)), ("hdr", .b(s.hdr)),
        ]
        decoded.append(.o([("in", .s(text)), ("ok", .b(true)), ("version", .i(t.version)), ("name", .s(t.name)),
                           ("reencoded", .s(enc(t))), ("applied", .o(after))]))
    }
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)

    let versions: [(String, String)] = [
        ("1.3.0", "1.2.9"), ("v1.3", "1.3.0"), ("1.3.1", "1.3"), ("1.10.0", "1.9.9"), ("2", "1.99"), ("v2.0.0-beta.1", "1.9"),
        ("1.2", "1.2.0"), ("1.2.0", "1.2.1"), (" V1.4 ", "1.3"), ("1.x.2", "1.0.1"), ("", "0"), ("garbage", "0.0.1"),
        ("1.3.0-rc1", "1.3.0"), ("1.03", "1.3"), ("0.0.1", ""),
    ]
    let newer = J.a(versions.map { .a([.s($0.0), .s($0.1), .b(Updater.isNewer($0.0, than: $0.1))]) })

    J.o([("defaultEncoded", .s(defaultEncoded)), ("fromDefaults", .s(fromDefaults)), ("custom", .s(custom)),
         ("decode", .a(decoded)), ("isNewer", newer)])
        .write(to: dir.appendingPathComponent("theme.json"), breakDepth: 2)
}
