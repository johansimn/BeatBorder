import Foundation

/// A small JSON value with exact number formatting: Float and Double print their shortest
/// round-trip decimal, so the Dart tests read back the very values Swift computed.
indirect enum J {
    case f(Float)
    case d(Double)
    case i(Int)
    case b(Bool)
    case s(String)
    case a([J])
    case o([(String, J)])
    case null

    static func floats(_ v: [Float]) -> J { .a(v.map { .f($0) }) }
    static func doubles(_ v: [Double]) -> J { .a(v.map { .d($0) }) }
    static func v3(_ v: SIMD3<Float>) -> J { .a([.f(v.x), .f(v.y), .f(v.z)]) }

    func render(_ out: inout String, depth: Int = 0, breakDepth: Int = 1) {
        let brk = depth < breakDepth
        switch self {
        case .f(let x): out += x.isFinite ? Self.trim("\(x)") : "null"
        case .d(let x): out += x.isFinite ? Self.trim("\(x)") : "null"
        case .i(let x): out += "\(x)"
        case .b(let x): out += x ? "true" : "false"
        case .s(let x): out += Self.quote(x)
        case .null: out += "null"
        case .a(let xs):
            out += "["
            for (k, x) in xs.enumerated() {
                if k > 0 { out += "," }
                if brk { out += "\n" + String(repeating: " ", count: (depth + 1) * 1) }
                x.render(&out, depth: depth + 1, breakDepth: breakDepth)
            }
            if brk && !xs.isEmpty { out += "\n" + String(repeating: " ", count: depth) }
            out += "]"
        case .o(let kv):
            out += "{"
            for (k, (key, x)) in kv.enumerated() {
                if k > 0 { out += "," }
                if brk { out += "\n" + String(repeating: " ", count: (depth + 1) * 1) }
                out += Self.quote(key) + ":"
                x.render(&out, depth: depth + 1, breakDepth: breakDepth)
            }
            if brk && !kv.isEmpty { out += "\n" + String(repeating: " ", count: depth) }
            out += "}"
        }
    }

    /// "1.0" -> "1", keeps exponents valid JSON ("1e-05").
    private static func trim(_ s: String) -> String {
        if s.hasSuffix(".0") { return String(s.dropLast(2)) }
        return s
    }

    private static func quote(_ s: String) -> String {
        var r = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": r += "\\\""
            case "\\": r += "\\\\"
            case "\n": r += "\\n"
            case "\r": r += "\\r"
            case "\t": r += "\\t"
            default:
                if u.value < 0x20 { r += String(format: "\\u%04x", u.value) } else { r.unicodeScalars.append(u) }
            }
        }
        return r + "\""
    }

    func write(to url: URL, breakDepth: Int = 2) {
        var s = ""
        render(&s, breakDepth: breakDepth)
        s += "\n"
        try! s.write(to: url, atomically: true, encoding: .utf8)
        print("swiftdump: wrote \(url.lastPathComponent) (\(s.utf8.count / 1024) KB)")
    }
}
