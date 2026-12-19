import Flutter
import MediaAccessibility
import UIKit

/// beatborder/environment: the system states the Mac's LightEngine reacts to (Reduce Motion, Low
/// Power Mode, thermal pressure), Dim Flashing Lights, whether the screen is being recorded or
/// mirrored, and whether BeatBorder is on screen.
final class EnvironmentMonitor: NSObject {
    static let shared = EnvironmentMonitor()
    private var last: [String: Any] = [:]
    private var watchedWindow: UIWindow?

    func install() {
        Hub.shared.snapshots[.environment] = { [unowned self] in
            watchWindow()
            last = snapshot()
            return last
        }
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            UIAccessibility.reduceMotionStatusDidChangeNotification,
            Notification.Name(kMADimFlashingLightsChangedNotification as String),
            .NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
            UIApplication.didBecomeActiveNotification,
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willEnterForegroundNotification,
            UIApplication.protectedDataWillBecomeUnavailableNotification,
            UIApplication.protectedDataDidBecomeAvailableNotification,
        ]
        for n in names {
            nc.addObserver(self, selector: #selector(changed), name: n, object: nil)
        }
    }

    /// Screen recording / mirroring shows up in the window's sceneCaptureState trait.
    private func watchWindow() {
        guard watchedWindow == nil, let w = Windows.window else { return }
        watchedWindow = w
        MainActor.assumeIsolated {
            _ = w.registerForTraitChanges([UITraitSceneCaptureState.self]) { [weak self] (_: UIWindow, _: UITraitCollection) in
                self?.changed()
            }
        }
    }

    @objc func changed() {
        // Some notifications arrive on other threads.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.changed() }
            return
        }
        watchWindow()
        guard Hub.shared.isListening(.environment) else { return }
        let now = snapshot()
        if !(now as NSDictionary).isEqual(to: last) {
            last = now
            Hub.shared.emit(.environment, now)
        }
    }

    func snapshot() -> [String: Any] {
        let info = ProcessInfo.processInfo
        let thermal: String
        switch info.thermalState {
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        default: thermal = "nominal"
        }
        let captured = (Windows.window ?? watchedWindow)?.traitCollection.sceneCaptureState == .active
        let app = UIApplication.shared
        return [
            "reduceMotion": UIAccessibility.isReduceMotionEnabled,
            "animationsDisabled": false,
            "dimFlashingLights": MADimFlashingLightsEnabled(),
            "powerSave": info.isLowPowerModeEnabled,
            "thermal": thermal,
            "thermalStatus": info.thermalState.rawValue,
            "screenRecording": captured,
            "screenOn": app.applicationState != .background || app.isProtectedDataAvailable,
            "locked": !app.isProtectedDataAvailable,
            "appVisible": app.applicationState != .background,
        ]
    }

    func handle(_ call: FlutterMethodCall, _ result: FlutterResult) -> Bool {
        guard call.method == "get" else { return false }
        watchWindow()
        result(snapshot())
        return true
    }
}
