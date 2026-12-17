import AppKit
import CryptoKit
import Foundation
import os.log

/// One release from GitHub's releases API.
private struct GitHubRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let browserDownloadURL: URL
        let size: Int

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case assets
    }
}

private enum UpdaterError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

/// Checks GitHub releases for a newer BeatBorder and installs BeatBorder.zip in place.
/// Automatic checks run at most once per 24 hours and stay silent when there is no update or the
/// network fails. Manual checks always show the result.
@MainActor
final class Updater {
    static let shared = Updater()
    private let owner = "johansimn"
    private let repo = "BeatBorder"
    private let defaults = UserDefaults.standard
    private let autoKey = "autoCheckUpdates"
    private let lastCheckKey = "lastUpdateCheck"
    private var checking = false

    private init() {}

    var autoCheckEnabled: Bool {
        defaults.object(forKey: autoKey) == nil ? true : defaults.bool(forKey: autoKey)
    }

    /// Called at launch: check once every 24 hours when automatic checks are on.
    func autoCheckIfDue() {
        guard autoCheckEnabled, !checking else { return }
        let last = defaults.double(forKey: lastCheckKey)
        guard last <= 0 || Date().timeIntervalSince1970 - last >= 24 * 60 * 60 else { return }
        Task { await check(manual: false) }
    }

    /// Manual check from Settings, the menu bar or the app menu.
    func checkForUpdates(manual: Bool = true) {
        Task { await check(manual: manual) }
    }

    private func check(manual: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }

        let local = Self.localVersion
        do {
            let release = try await fetchLatest()
            defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
            guard Self.isNewer(release.tagName, than: local) else {
                if manual { upToDateAlert(local: local) }
                return
            }
            guard let asset = Self.pickAsset(release) else {
                if manual {
                    errorAlert("This release has no Mac download",
                               "The latest release (\(release.tagName)) does not include BeatBorder.zip.")
                }
                return
            }
            guard promptForUpdate(release: release, asset: asset, local: local) else { return }
            try await downloadAndInstall(release: release, asset: asset)
        } catch {
            log.error("Update check failed: \(error.localizedDescription, privacy: .public)")
            if manual { errorAlert("Couldn't check for updates", error.localizedDescription) }
        }
    }

    private func fetchLatest() async throws -> GitHubRelease {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
            throw UpdaterError.message("The GitHub release address is not valid.")
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("BeatBorder/\(Self.localVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdaterError.message("GitHub did not return a valid response.")
        }
        if http.statusCode == 404 { throw UpdaterError.message("No BeatBorder release was found on GitHub.") }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw UpdaterError.message("GitHub's request limit was reached. Try again later.")
        }
        guard http.statusCode == 200 else {
            throw UpdaterError.message("GitHub returned HTTP \(http.statusCode).")
        }
        do {
            return try JSONDecoder().decode(GitHubRelease.self, from: data)
        } catch {
            throw UpdaterError.message("The release information from GitHub could not be read.")
        }
    }

    private func promptForUpdate(release: GitHubRelease, asset: GitHubRelease.Asset, local: String) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "BeatBorder \(Self.displayVersion(release.tagName)) is available"
        let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = notes.count > 3500 ? String(notes.prefix(3500)) + "…" : notes
        alert.informativeText = "You have \(local)." + (clipped.isEmpty ? "" : "\n\n" + clipped)
        alert.addButton(withTitle: "Install Update")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "View Release")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return true
        case .alertThirdButtonReturn:
            NSWorkspace.shared.open(release.htmlURL)
            return false
        default:
            return false
        }
    }

    private func downloadAndInstall(release: GitHubRelease, asset: GitHubRelease.Asset) async throws {
        var request = URLRequest(url: asset.browserDownloadURL)
        request.setValue("BeatBorder/\(Self.localVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 120
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdaterError.message("The update download failed.")
        }
        if let checksum = release.assets.first(where: { $0.name == "\(asset.name).sha256" }) {
            try await verify(data: data, checksumAsset: checksum)
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BeatBorderUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let zipURL = workDir.appendingPathComponent(asset.name)
        try data.write(to: zipURL, options: .atomic)
        let extracted = workDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let appURL = try await Task.detached(priority: .userInitiated) {
            try Self.extractApp(from: zipURL, into: extracted)
        }.value

        guard let bundleID = Bundle(url: appURL)?.bundleIdentifier,
              bundleID == Bundle.main.bundleIdentifier else {
            throw UpdaterError.message("The downloaded update is not BeatBorder.")
        }

        let destination = Bundle.main.bundleURL
        let parent = destination.deletingLastPathComponent()
        let translocated = destination.path.contains("/AppTranslocation/")
        if translocated || !FileManager.default.isWritableFile(atPath: parent.path) {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "BeatBorder \(Self.displayVersion(release.tagName)) is ready"
            alert.informativeText = "BeatBorder can't replace itself where it is running from. The new copy was revealed in Finder. Drag it to Applications to finish."
            alert.addButton(withTitle: "Show in Finder")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([appURL])
            }
            return
        }

        try Self.launchInstaller(newApp: appURL, destination: destination, workDir: workDir)
        // Give the helper time to start before this process exits; it waits for our PID to end.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { NSApp.terminate(nil) }
    }

    private func verify(data: Data, checksumAsset: GitHubRelease.Asset) async throws {
        var request = URLRequest(url: checksumAsset.browserDownloadURL)
        request.setValue("BeatBorder/\(Self.localVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (raw, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let text = String(data: raw, encoding: .utf8),
              let expected = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)?.lowercased(),
              expected.count == 64 else {
            throw UpdaterError.message("The update checksum could not be read. Try again.")
        }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw UpdaterError.message("The downloaded update failed its checksum. Try again.")
        }
    }

    private func upToDateAlert(local: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "BeatBorder is up to date"
        alert.informativeText = "You have the latest version (\(local))."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func errorAlert(_ title: String, _ message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Helpers

    private static var localVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private static func displayVersion(_ tag: String) -> String {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") { return String(trimmed.dropFirst()) }
        return trimmed
    }

    private static func versionComponents(_ version: String) -> [Int] {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let noV = (trimmed.hasPrefix("v") || trimmed.hasPrefix("V")) ? String(trimmed.dropFirst()) : trimmed
        let core = noV.split(separator: "-").first.map(String.init) ?? noV
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// True when `remote` is a newer semantic version than `local`.
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let r = versionComponents(remote)
        let l = versionComponents(local)
        let count = max(r.count, l.count)
        for i in 0..<count {
            let a = i < r.count ? r[i] : 0
            let b = i < l.count ? l[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func pickAsset(_ release: GitHubRelease) -> GitHubRelease.Asset? {
        if let exact = release.assets.first(where: { $0.name == "BeatBorder.zip" }) { return exact }
        return release.assets.first {
            let name = $0.name.lowercased()
            return name.hasSuffix(".zip") && name.contains("beatborder") && !name.contains("windows")
        }
    }

    private nonisolated static func extractApp(from zipURL: URL, into dir: URL) throws -> URL {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zipURL.path, dir.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw UpdaterError.message("Could not unpack the update: \(error.localizedDescription)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdaterError.message("Could not unpack the update. \(detail)")
        }
        if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator where url.lastPathComponent == "BeatBorder.app" {
                return url
            }
        }
        throw UpdaterError.message("The update archive does not contain BeatBorder.app.")
    }

    private static func launchInstaller(newApp: URL, destination: URL, workDir: URL) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("beatborder-update-\(UUID().uuidString).sh")
        let script = """
        #!/bin/zsh
        set -u
        PID="$1"
        NEW="$2"
        DEST="$3"
        WORKDIR="$4"
        while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done
        PARENT="${DEST:h}"
        STAGE="$PARENT/.BeatBorder.update.$$"
        BACKUP="$PARENT/.BeatBorder.backup.$$"
        if ! /usr/bin/ditto "$NEW" "$STAGE" 2>/dev/null; then exit 1; fi
        /usr/bin/xattr -dr com.apple.quarantine "$STAGE" >/dev/null 2>&1 || true
        /usr/bin/codesign --force --sign - --identifier local.beatborder.app "$STAGE" >/dev/null 2>&1 || true
        if [ -d "$DEST" ]; then
          /bin/mv "$DEST" "$BACKUP" || { /bin/rm -rf "$STAGE"; exit 1; }
        fi
        if /bin/mv "$STAGE" "$DEST"; then
          /bin/rm -rf "$BACKUP"
          /bin/rm -rf "$WORKDIR" "$0"
          /usr/bin/open "$DEST"
        else
          if [ -d "$BACKUP" ]; then /bin/mv "$BACKUP" "$DEST"; fi
          /bin/rm -rf "$STAGE"
          exit 1
        fi
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path, String(ProcessInfo.processInfo.processIdentifier),
                             newApp.path, destination.path, workDir.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw UpdaterError.message("Could not start the installer: \(error.localizedDescription)")
        }
    }
}
