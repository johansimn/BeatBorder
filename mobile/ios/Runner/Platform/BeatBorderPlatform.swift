import AVFoundation
import Flutter
import MediaPlayer
import UIKit

// BeatBorder's platform channels on iOS. Same names, methods and payloads as the Android runner
// (android/.../Channels.kt) and the Dart wrappers (lib/platform/); PLATFORM.md documents them.
//
// iOS runs one Flutter engine (the app), which draws the light inside its own window around the
// real screen edge. Everything here runs on the main thread.

enum Channels {
    static let platform = "beatborder/platform"
    static let settings = "beatborder/settings"
    static let glow = "beatborder/glow"
    static let display = "beatborder/display"
    static let environment = "beatborder/environment"
    static let nowPlaying = "beatborder/nowplaying"
    static let audio = "beatborder/audio"
    static let relay = "beatborder/relay"
    static let all = [platform, settings, glow, display, environment, nowPlaying, audio, relay]
}

/// Event channels. Each with a snapshot sends its current state as soon as it is listened to.
enum EventStream: String, CaseIterable {
    case settings = "beatborder/settings/events"
    case permissions = "beatborder/platform/permissions"
    case glow = "beatborder/glow/events"
    case display = "beatborder/display/events"
    case environment = "beatborder/environment/events"
    case nowPlaying = "beatborder/nowplaying/events"
    case audioStatus = "beatborder/audio/status"
    case pcm = "beatborder/audio/pcm"
    case relay = "beatborder/relay/events"
}

/// Becomes a FlutterError with the same codes Android uses: bad_args, denied, failed, unsupported.
struct PlatformError: Error {
    let code: String
    let message: String
    static func badArgs(_ m: String) -> PlatformError { PlatformError(code: "bad_args", message: m) }
}

/// Clocks. PCM `timeNs` and `getClock().monotonicNs` use CLOCK_MONOTONIC_RAW, the clock behind
/// std::chrono::steady_clock on Apple platforms and so behind Flutter's engine time (frame
/// timestamps), the same relationship System.nanoTime has with Flutter on Android.
enum Clock {
    private static let timebase: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb
    }()

    static func monotonicNs() -> Int64 { Int64(bitPattern: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) }
    static func uptimeNs() -> Int64 { Int64(bitPattern: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) }

    static func hostTicksToNs(_ ticks: UInt64) -> Int64 {
        Int64(bitPattern: ticks &* UInt64(timebase.numer) / UInt64(timebase.denom))
    }

    /// An AVAudioTime host time (mach_absolute_time ticks, which stop while the phone sleeps) on
    /// the monotonic clock above.
    static func monotonicNs(hostTime: UInt64) -> Int64 {
        let nowHost = mach_absolute_time()
        let mono = monotonicNs()
        if hostTime <= nowHost { return mono - hostTicksToNs(nowHost - hostTime) }
        return mono + hostTicksToNs(hostTime - nowHost)
    }
}

/// Fans state out to Dart. One engine, so one sink per stream.
final class Hub {
    static let shared = Hub()
    private var sinks: [EventStream: FlutterEventSink] = [:]
    private var watchers: [EventStream: [(Bool) -> Void]] = [:]
    /// Current state, sent to a new listener. Not set for settings, PCM and relay (changes only).
    var snapshots: [EventStream: () -> Any?] = [:]

    func isListening(_ s: EventStream) -> Bool { sinks[s] != nil }

    /// `cb(true)` when Dart starts listening to `s`, `cb(false)` when it stops.
    func watch(_ s: EventStream, _ cb: @escaping (Bool) -> Void) { watchers[s, default: []].append(cb) }

    func emit(_ s: EventStream, _ value: Any?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.emit(s, value) }
            return
        }
        sinks[s]?(value ?? NSNull())
    }

    fileprivate func listen(_ s: EventStream, _ sink: @escaping FlutterEventSink) {
        sinks[s] = sink
        if let snap = snapshots[s] { sink(snap() ?? NSNull()) }
        watchers[s]?.forEach { $0(true) }
    }

    fileprivate func cancel(_ s: EventStream) {
        sinks[s] = nil
        watchers[s]?.forEach { $0(false) }
    }
}

private final class StreamHandler: NSObject, FlutterStreamHandler {
    let stream: EventStream
    init(_ stream: EventStream) { self.stream = stream }

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        Hub.shared.listen(stream, events)
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        Hub.shared.cancel(stream)
        return nil
    }
}

extension FlutterMethodCall {
    var args: [String: Any] { arguments as? [String: Any] ?? [:] }
    func string(_ key: String) -> String? { args[key] as? String }
    func number(_ key: String) -> NSNumber? { args[key] as? NSNumber }
}

/// Wires every channel to the native objects. Called once, when the implicit engine exists.
final class BeatBorderPlatform {
    static let shared = BeatBorderPlatform()
    private var methodChannels: [FlutterMethodChannel] = []
    private var eventChannels: [FlutterEventChannel] = []
    private var handlers: [StreamHandler] = []
    private var relayLatest: [String: Any] = [:]
    private var installed = false

    func install() {
        guard !installed else { return }
        installed = true
        SettingsStore.shared.addListener { changes, origin in
            Hub.shared.emit(.settings, ["changes": changes, "origin": origin])
        }
        PlatformMethods.shared.install()
        LightController.shared.install()
        DisplayInfo.shared.install()
        EnvironmentMonitor.shared.install()
        NowPlayingMonitor.shared.install()
        MicCapture.shared.install()
    }

    func register(messenger: FlutterBinaryMessenger) {
        install()
        methodChannels = Channels.all.map { name in
            let ch = FlutterMethodChannel(name: name, binaryMessenger: messenger)
            ch.setMethodCallHandler { [weak self] call, result in self?.handle(name, call, result) }
            return ch
        }
        eventChannels = EventStream.allCases.map { s in
            let ec = FlutterEventChannel(name: s.rawValue, binaryMessenger: messenger)
            let h = StreamHandler(s)
            handlers.append(h)
            ec.setStreamHandler(h)
            return ec
        }
    }

    private func handle(_ channel: String, _ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        do {
            let handled: Bool
            switch channel {
            case Channels.platform: handled = try PlatformMethods.shared.handle(call, result)
            case Channels.settings: handled = try settings(call, result)
            case Channels.glow: handled = try LightController.shared.handle(call, result)
            case Channels.display: handled = DisplayInfo.shared.handle(call, result)
            case Channels.environment: handled = EnvironmentMonitor.shared.handle(call, result)
            case Channels.nowPlaying: handled = try NowPlayingMonitor.shared.handle(call, result)
            case Channels.audio: handled = try MicCapture.shared.handle(call, result)
            case Channels.relay: handled = try relay(call, result)
            default: handled = false
            }
            if !handled { result(FlutterMethodNotImplemented) }
        } catch let e as PlatformError {
            result(FlutterError(code: e.code, message: e.message, details: nil))
        } catch {
            result(FlutterError(code: "failed", message: "\(error)", details: nil))
        }
    }

    private func settings(_ call: FlutterMethodCall, _ result: FlutterResult) throws -> Bool {
        switch call.method {
        case "getAll":
            result(SettingsStore.shared.all())
        case "set":
            guard let key = call.string("key") else { throw PlatformError.badArgs("key missing") }
            try SettingsStore.shared.set([key: call.args["value"] ?? NSNull()], origin: "app")
            result(nil)
        case "setMany":
            guard let values = call.args["values"] as? [String: Any] else { throw PlatformError.badArgs("values missing") }
            try SettingsStore.shared.set(values, origin: "app")
            result(nil)
        default:
            return false
        }
        return true
    }

    /// One engine: a relayed message has no other engine to reach, so it is only remembered
    /// (`latest`) and echoed with from = "app" for code that listens to its own topics.
    private func relay(_ call: FlutterMethodCall, _ result: FlutterResult) throws -> Bool {
        switch call.method {
        case "send":
            guard let topic = call.string("topic") else { throw PlatformError.badArgs("topic missing") }
            let payload = call.args["payload"] ?? NSNull()
            relayLatest[topic] = payload
            Hub.shared.emit(.relay, ["topic": topic, "payload": payload, "from": "app"])
            result(nil)
        case "latest":
            result(relayLatest[call.string("topic") ?? ""] ?? NSNull())
        default:
            return false
        }
        return true
    }
}

// MARK: - Windows

enum Windows {
    static var scene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    static var window: UIWindow? {
        guard let s = scene else { return nil }
        return s.windows.first { $0.isKeyWindow } ?? s.windows.first
    }

    /// The view controller to present system sheets from (the FlutterViewController, or whatever
    /// it is presenting).
    static var presenter: UIViewController? {
        var vc = window?.rootViewController
        while let next = vc?.presentedViewController, !next.isBeingDismissed { vc = next }
        return vc
    }
}

// MARK: - beatborder/platform

final class PlatformMethods: NSObject {
    static let shared = PlatformMethods()
    private var lastPermissions: [String: String] = [:]
    private var pendingPicker: ThemeFilePicker?

    func install() {
        Hub.shared.snapshots[.permissions] = { [unowned self] in
            let p = permissions()
            lastPermissions = p
            return p
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(mayHaveChanged), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    /// The user may have changed a permission in Settings; tell Dart if anything moved.
    @objc func mayHaveChanged() {
        let now = permissions()
        if now != lastPermissions {
            lastPermissions = now
            Hub.shared.emit(.permissions, now)
        }
        NowPlayingMonitor.shared.accessChanged()
        MicCapture.shared.reevaluate()
    }

    func permissions() -> [String: String] {
        [
            "overlay": "unsupported",
            "notificationListener": "unsupported",
            "notifications": "unsupported",
            "microphone": MicCapture.permissionStatus(),
            "audioCapture": "unsupported",
            "mediaLibrary": NowPlayingMonitor.accessStatus(),
        ]
    }

    func info() -> [String: Any] {
        let bundle = Bundle.main
        let screen = Windows.scene?.screen
        return [
            "platform": "ios",
            "role": "app",
            "osVersion": UIDevice.current.systemVersion,
            "sdkInt": NSNull(),
            "appVersion": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            "buildNumber": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
            "packageName": bundle.bundleIdentifier ?? "",
            "deviceModel": DeviceModel.identifier,
            "capabilities": [
                "overlay": false,
                "inAppGlow": true,
                "systemAudioCapture": false,
                "microphoneCapture": true,
                "nowPlayingPlayers": ["music"],
                "transportControls": true,
                "seek": true,
                "quickToggle": false,
                "launchAtLogin": false,
                "hideFromCapture": false,
                "miniPlayerOverlay": false,
                "themeFiles": true,
                "multipleDisplays": false,
                "hdr": (screen?.potentialEDRHeadroom ?? 1) > 1,
                "selfUpdate": false,
                "keepScreenOn": true,
            ] as [String: Any],
        ]
    }

    func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) throws -> Bool {
        switch call.method {
        case "getInfo":
            result(info())
        case "getClock":
            result(["monotonicNs": Clock.monotonicNs(), "uptimeNs": Clock.uptimeNs()])
        case "openUrl":
            guard let s = call.string("url"), let url = URL(string: s) else { throw PlatformError.badArgs("url missing") }
            guard ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else {
                throw PlatformError.badArgs("Only web links can be opened")
            }
            UIApplication.shared.open(url) { result($0) }
        case "openSystemSettings":
            let page = call.string("page") ?? "app"
            let s = page == "notifications" ? UIApplication.openNotificationSettingsURLString : UIApplication.openSettingsURLString
            guard let url = URL(string: s) else { result(false); return true }
            UIApplication.shared.open(url) { result($0) }
        case "getPermissions":
            let p = permissions()
            lastPermissions = p
            result(p)
        case "requestPermission":
            requestPermission(call.string("name") ?? "", result)
        case "exportTheme":
            guard let json = call.string("json") else { throw PlatformError.badArgs("json missing") }
            let name = call.string("fileName") ?? "BeatBorder Theme.beatborder.json"
            try present(ThemeFilePicker.export(json: json, fileName: name) { answer in
                self.pendingPicker = nil
                result(answer)
            })
        case "importTheme":
            try present(ThemeFilePicker.importing { answer in
                self.pendingPicker = nil
                result(answer)
            })
        case "setKeepScreenOn":
            LightController.shared.keepAwakeAllowed = (call.args["on"] as? Bool) ?? true
            result(true)
        default:
            return false
        }
        return true
    }

    private func present(_ picker: ThemeFilePicker?) throws {
        guard let picker, let vc = Windows.presenter else {
            throw PlatformError(code: "failed", message: "BeatBorder can't show the file browser right now.")
        }
        pendingPicker = picker
        picker.present(from: vc)
    }

    private func requestPermission(_ name: String, _ result: @escaping FlutterResult) {
        let done: (String) -> Void = { status in
            DispatchQueue.main.async {
                self.mayHaveChanged()
                result(status)
            }
        }
        switch name {
        case "microphone":
            MicCapture.requestPermission { done(MicCapture.permissionStatus()) }
        case "mediaLibrary":
            NowPlayingMonitor.requestAccess { done(NowPlayingMonitor.accessStatus()) }
        default:
            result("unsupported")
        }
    }
}
