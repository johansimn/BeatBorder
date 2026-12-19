import Flutter
import UIKit
import UniformTypeIdentifiers

/// Theme export / import through the Files sheet, as the Mac uses NSSavePanel / NSOpenPanel for
/// `.beatborder.json` files. Answers like Android: export "saved" / "cancelled", import the file's
/// text or nil when cancelled.
final class ThemeFilePicker: NSObject, UIDocumentPickerDelegate {
    private static let maxBytes = 1_000_000
    private let picker: UIDocumentPickerViewController
    private let completion: (Any?) -> Void
    private let isExport: Bool
    private let tempDir: URL?
    private var finished = false

    private init(picker: UIDocumentPickerViewController, isExport: Bool, tempDir: URL?, completion: @escaping (Any?) -> Void) {
        self.picker = picker
        self.isExport = isExport
        self.tempDir = tempDir
        self.completion = completion
        super.init()
        picker.delegate = self
    }

    static func export(json: String, fileName: String, completion: @escaping (Any?) -> Void) -> ThemeFilePicker? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let safe = fileName.replacingOccurrences(of: "/", with: "-")
        let url = dir.appendingPathComponent(safe.isEmpty ? "BeatBorder Theme.beatborder.json" : safe)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: url)
        } catch {
            return nil
        }
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        return ThemeFilePicker(picker: picker, isExport: true, tempDir: dir, completion: completion)
    }

    static func importing(completion: @escaping (Any?) -> Void) -> ThemeFilePicker? {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .plainText, .data], asCopy: true)
        picker.allowsMultipleSelection = false
        return ThemeFilePicker(picker: picker, isExport: false, tempDir: nil, completion: completion)
    }

    func present(from vc: UIViewController) {
        vc.present(picker, animated: true)
    }

    private func finish(_ value: Any?) {
        guard !finished else { return }
        finished = true
        if let d = tempDir { try? FileManager.default.removeItem(at: d) }
        completion(value)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if isExport {
            finish("saved")
            return
        }
        guard let url = urls.first else {
            finish(NSNull())
            return
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= ThemeFilePicker.maxBytes else {
                finish(FlutterError(code: "failed", message: "That file is too big to be a BeatBorder theme.", details: nil))
                return
            }
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                finish(FlutterError(code: "failed", message: "That file isn't a BeatBorder theme.", details: nil))
                return
            }
            finish(text)
        } catch {
            finish(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(isExport ? "cancelled" : NSNull())
    }
}
