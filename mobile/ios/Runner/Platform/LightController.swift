import Flutter
import UIKit

/// The light on iOS. There is no way to draw over other apps, so the Dart renderer draws it in
/// BeatBorder's own full-screen window, around the real screen edge (see DisplayInfo for the
/// corner radius and Dynamic Island / notch). While it's on, the screen doesn't auto-lock, the
/// closest thing to the Mac's always-there glow.
final class LightController {
    static let shared = LightController()
    private(set) var frameRate: Double = 0

    /// setKeepScreenOn(false) lets the screen lock even while the light is on.
    var keepAwakeAllowed = true { didSet { update() } }

    func install() {
        Hub.shared.snapshots[.glow] = { [unowned self] in snapshot() }
        SettingsStore.shared.addListener { [weak self] changes, _ in
            if changes["enabled"] != nil { self?.update() }
        }
        update()
    }

    var enabled: Bool { SettingsStore.shared.bool("enabled") }

    func update() {
        UIApplication.shared.isIdleTimerDisabled = enabled && keepAwakeAllowed
        Hub.shared.emit(.glow, snapshot())
    }

    func snapshot() -> [String: Any] {
        [
            "state": enabled ? "on" : "off",
            "inApp": true,
            "overlayEngineRunning": false,
            "firstFrameRendered": true,
            "windowAlpha": 1.0,
            "miniPlayerShown": false,
            "frameRate": frameRate,
        ]
    }

    func handle(_ call: FlutterMethodCall, _ result: FlutterResult) throws -> Bool {
        switch call.method {
        case "getState":
            result(snapshot())
        case "setFrameRate":
            // Flutter's view controller owns the display link (up to 120 Hz on ProMotion, allowed
            // by CADisableMinimumFrameDurationOnPhone); Dart paces itself, so this is recorded only.
            guard let fps = call.number("fps")?.doubleValue else { throw PlatformError.badArgs("fps missing") }
            frameRate = fps
            result(nil)
        case "setMiniPlayerAccent":
            // The mini player is drawn by Dart inside the app on iOS.
            result(nil)
        default:
            return false
        }
        return true
    }
}
