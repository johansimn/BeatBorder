import AppKit
import simd

private var checks = 0
private var failures: [String] = []

private func check(_ ok: Bool, _ name: String) {
    checks += 1
    if !ok { failures.append(name) }
}

private func hex(_ c: NSColor) -> String {
    let s = c.usingColorSpace(.sRGB) ?? c
    let r = Int((max(0, min(1, s.redComponent)) * 255).rounded())
    let g = Int((max(0, min(1, s.greenComponent)) * 255).rounded())
    let b = Int((max(0, min(1, s.blueComponent)) * 255).rounded())
    return String(format: "#%02X%02X%02X", r, g, b)
}

private func hex(_ lab: OKLab) -> String {
    let c = lab.srgb
    let r = Int((max(0, min(1, c.x)) * 255).rounded())
    let g = Int((max(0, min(1, c.y)) * 255).rounded())
    let b = Int((max(0, min(1, c.z)) * 255).rounded())
    return String(format: "#%02X%02X%02X", r, g, b)
}

@main
struct PaletteTest {
    static func main() {
        check(ColorStyle.allCases.count == 3, "three color styles")
        check(ColorStyle.trueMatch.title == "True Match", "True Match title")
        check(ColorStyle.vibrant.title == "Vibrant", "Vibrant title")
        check(ColorStyle.trueNeutrals.title == "True Whites & Blacks", "True Whites & Blacks title")
        check(ColorStyle.trueNeutrals.subtitle == "Faithful album colors with pure white and true black preserved exactly",
              "True Whites & Blacks subtitle")

        check(ColorSource.trueWhite.title == "True White", "True White title")
        check(ColorSource.trueBlack.title == "True Black", "True Black title")
        check(ColorSource.trueWhite.preset?.count == 1 && hex(ColorSource.trueWhite.preset![0]) == "#FFFFFF",
              "True White preset is exact #FFFFFF")
        check(ColorSource.trueBlack.preset?.count == 1 && hex(ColorSource.trueBlack.preset![0]) == "#000000",
              "True Black preset is exact #000000")

        let white = Palette.Region(lab: OKLab(L: 0.99, a: 0, b: 0), share: 0.35, isWhite: true)
        let black = Palette.Region(lab: OKLab(L: 0.01, a: 0, b: 0), share: 0.25, isWhite: false)
        let colour = Palette.Region(lab: OKLab(L: 0.55, a: 0.18, b: 0.08), share: 0.40, isWhite: false)
        let regions = [white, black, colour]
        let tn = Palette.lights(from: regions, style: .trueNeutrals)
        check(tn.contains { $0.lab.L >= 0.999 && $0.lab.chroma <= 1e-5 && hex($0.lab) == "#FFFFFF" },
              "True Whites & Blacks keeps pure white exact")
        check(tn.contains { $0.lab.L <= 0.001 && $0.lab.chroma <= 1e-5 && hex($0.lab) == "#000000" },
              "True Whites & Blacks keeps true black exact")
        check(abs(tn.reduce(Float(0)) { $0 + $1.share } - 1) < 1e-5, "True Whites & Blacks shares sum to one")
        let tm = Palette.lights(from: regions, style: .trueMatch)
        if let coloredTN = tn.max(by: { $0.share < $1.share }),
           let coloredTM = tm.max(by: { $0.share < $1.share }) {
            check(hueGap(coloredTN.lab.hue, coloredTM.lab.hue) < 1e-4, "True Whites & Blacks keeps True Match hue")
        } else {
            check(false, "True Whites & Blacks keeps True Match hue")
        }
        check(!tm.contains { $0.lab.L >= 0.999 && $0.lab.chroma <= 1e-5 }, "True Match still shapes neutrals")

        for style in ColorStyle.allCases {
            let blend = Palette.blendable([NSColor(hex: 0xFFFFFF), NSColor(hex: 0x000000), NSColor(hex: 0xFF0000)], style: style)
            check(blend.count >= 2 && hex(blend[0]) == "#FFFFFF" && hex(blend[1]) == "#000000",
                  "Blendable keeps exact white/black in \(style.rawValue)")
            check(hex(Palette.glowing(NSColor(hex: 0xFFFFFF), style: style)) == "#FFFFFF",
                  "Glowing keeps exact white in \(style.rawValue)")
            check(hex(Palette.glowing(NSColor(hex: 0x000000), style: style)) == "#000000",
                  "Glowing keeps exact black in \(style.rawValue)")
        }

        if failures.isEmpty {
            print("palettetest: \(checks) checks passed")
            exit(0)
        }
        for failure in failures { print("FAIL \(failure)") }
        print("palettetest: \(failures.count) of \(checks) checks failed")
        exit(1)
    }
}
