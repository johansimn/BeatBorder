import AppKit

// Dumps JSON fixtures for the Flutter port's tests from the Mac app's own Swift sources.
// Usage: swiftdump <outdir> <album.jpg> [settings|color|theme|palette|beat|light ...]

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: swiftdump <outdir> <album.jpg> [parts...]"); exit(2) }
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let parts = args.count > 3 ? Set(args[3...]) : ["settings", "color", "theme", "palette", "beat", "light"]
// Settings.shared lives in this tool's own preferences domain; start from the registered defaults
// and leave nothing behind.
let domain = ProcessInfo.processInfo.processName
UserDefaults.standard.removePersistentDomain(forName: domain)

MainActor.assumeIsolated {
    if parts.contains("settings") { dumpSettings(outDir) }
    if parts.contains("color") { dumpColor(outDir) }
    if parts.contains("theme") { dumpTheme(outDir) }
    if parts.contains("palette") { dumpPalette(outDir, albumPath: args[2]) }
    if parts.contains("beat") { dumpBeat(outDir) }
    if parts.contains("light") { dumpLight(outDir) }
}
UserDefaults.standard.removePersistentDomain(forName: domain)
