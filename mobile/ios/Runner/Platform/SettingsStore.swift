import Foundation

/// The app's settings: the Mac's registered defaults (Settings.swift) plus the mobile-only keys,
/// stored in their own UserDefaults suite. Values are bools, numbers and strings; UserDefaults
/// keeps their types (a double stays a double), so they reach Dart as they were written.
///
/// Platform-only keys: launchAtLogin (no iOS equivalent, always false), audioInput (always
/// "microphone": iOS can't capture other apps' audio), miniPlayerX/Y (unused on iOS).
final class SettingsStore {
    static let shared = SettingsStore()
    static let suiteName = "local.beatborder.settings"

    typealias Listener = (_ changes: [String: Any], _ origin: String) -> Void

    static let defaults: [String: Any] = [
        "enabled": true,
        "mode": "musicSync",
        "colorSource": "album",
        "colorStyle": "vibrant",
        "whiteCoverAccents": false,
        "intensity": 0.85,
        // Phones default to a thinner rim (Settings.phoneDefaultThickness in lib/core/settings.dart
        // explains the value); the units and range stay the Mac's.
        "thickness": 26.0,
        "sensitivity": 0.6,
        "displays": "all",
        "hdr": false,
        "customA": "#FF3CAC",
        "customB": "#2B86C5",
        "miniPlayer": false,
        "syncOffset": 0.0,
        "hideFromCapture": false,
        "movingLights": true,
        "equalizer": true,
        "showInDock": true,
        "quality": "extreme",
        "frameRateLimit": "infinite",
        "resolution": "native",
        "reduceFlashing": false,
        "musicSource": "automatic",
        "onboardingDone": false,
        "autoCheckUpdates": true,
        "hideStarPrompt": false,
        "launchAtLogin": false,
        "audioInput": "microphone",
    ]

    private let store = UserDefaults(suiteName: SettingsStore.suiteName) ?? .standard
    private var listeners: [Listener] = []

    func addListener(_ l: @escaping Listener) { listeners.append(l) }

    private var stored: [String: Any] { store.persistentDomain(forName: SettingsStore.suiteName) ?? [:] }

    /// Defaults overlaid with everything stored.
    func all() -> [String: Any] { SettingsStore.defaults.merging(stored) { _, new in new } }

    func get(_ key: String) -> Any? { stored[key] ?? SettingsStore.defaults[key] }
    func bool(_ key: String) -> Bool { (get(key) as? Bool) ?? (SettingsStore.defaults[key] as? Bool ?? false) }
    func string(_ key: String) -> String { (get(key) as? String) ?? (SettingsStore.defaults[key] as? String ?? "") }

    /// Writes `values` (NSNull removes a key) and tells listeners which keys really changed.
    func set(_ values: [String: Any], origin: String = "native") throws {
        for (k, v) in values where !(v is NSNull) && !(v is NSNumber) && !(v is String) {
            throw PlatformError.badArgs("Settings values must be bool, int, double or string, not \(type(of: v)) (\(k))")
        }
        var before: [String: Any] = [:]
        for k in values.keys { before[k] = get(k) }
        for (k, v) in values {
            if v is NSNull { store.removeObject(forKey: k) } else { store.set(v, forKey: k) }
        }
        var changes: [String: Any] = [:]
        for k in values.keys {
            let now = get(k)
            if !SettingsStore.same(now, before[k]) { changes[k] = now ?? NSNull() }
        }
        guard !changes.isEmpty else { return }
        let notify = { for l in self.listeners { l(changes, origin) } }
        if Thread.isMainThread { notify() } else { DispatchQueue.main.async(execute: notify) }
    }

    func set(_ key: String, _ value: Any) { try? set([key: value]) }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x as NSObject, y as NSObject): return x.isEqual(y)
        default: return false
        }
    }

    // MARK: Derived values (mirrors of the Mac's rules)

    /// AnimationMode.needsBeat: the modes that listen to the music for beats.
    var modeNeedsBeat: Bool { ["musicSync", "constellation", "lumn"].contains(string("mode")) }
    var musicSource: String { string("musicSource") }
}
