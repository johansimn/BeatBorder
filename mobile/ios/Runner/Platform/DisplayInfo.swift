import Flutter
import UIKit

/// The hardware model identifier ("iPhone19,2"); the simulated model's in the Simulator.
enum DeviceModel {
    static let identifier: String = {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()
}

/// The screen's real outline. iOS has no public API for the display's corner radius or the
/// Dynamic Island / notch (UIScreen._displayCornerRadius is private), so it comes from a table:
///
/// - Corner radii (points) are each model's `DeviceCornerRadius`, as listed in Xcode's simulator
///   device profiles (/Library/Developer/CoreSimulator/Profiles/DeviceTypes/*/capabilities.plist).
///   Apple's screens use continuous ("squircle") corners, like CALayerCornerCurve.continuous with
///   this radius; a circular arc of the same radius sits slightly inside the true corner.
/// - Notch sizes (points) were measured from the same profiles' sensor-housing artwork: the
///   bounding box of the notch including its flared top edge, centred, from the top edge.
/// - Dynamic Island sizes and positions (points) were measured on the iOS 27.3 simulator, where
///   SpringBoard draws the island into `simctl io screenshot --mask=black` captures (PLATFORM.md
///   lists the measurements). A model newer than the table gets the usual island 11 pt above the
///   end of the safe area.
///
/// Unknown future models fall back to an estimate from the safe-area insets.
struct ScreenShape {
    struct Cutout {
        let kind: String  // "notch" or "island"
        let width: Double
        let height: Double
        let top: Double

        /// For a model the table doesn't know: an island ends 11 pt above the safe area.
        func estimatedTop(safeTop: Double) -> Double {
            guard kind == "island", safeTop > height + 11 else { return top }
            return safeTop - 11 - height
        }
    }

    /// Top-left, top-right, bottom-right, bottom-left, in portrait, in points.
    let corners: [Double]
    let cutout: Cutout?
    let source: String  // "table", "estimate", "none"

    // Notches, by the sensor-housing artwork each model uses.
    private static let notchX = Cutout(kind: "notch", width: 220.77, height: 30.0, top: 0)       // X, XS, XS Max, 11 Pro (Max)
    private static let notchXR = Cutout(kind: "notch", width: 241.08, height: 32.96, top: 0)     // XR, 11
    private static let notch12 = Cutout(kind: "notch", width: 218.89, height: 31.63, top: 0)     // 12, 12 Pro
    private static let notch12Max = Cutout(kind: "notch", width: 218.11, height: 31.63, top: 0)  // 12 Pro Max
    private static let notch12Mini = Cutout(kind: "notch", width: 238.73, height: 34.0, top: 0)  // 12 mini
    private static let notch13Mini = Cutout(kind: "notch", width: 186.16, height: 37.52, top: 0) // 13 mini
    private static let notch13 = Cutout(kind: "notch", width: 172.48, height: 33.62, top: 0)     // 13, 13 Pro, 14, 16e, 17e
    private static let notch13Max = Cutout(kind: "notch", width: 172.13, height: 33.62, top: 0)  // 13 Pro Max, 14 Plus
    // Dynamic Islands, measured.
    private static let island = Cutout(kind: "island", width: 125.33, height: 36.67, top: 11.33)     // 14 Pro to 16 Plus
    private static let islandLow = Cutout(kind: "island", width: 125.33, height: 36.67, top: 14.0)   // 16 Pro, 17 series
    private static let islandAir = Cutout(kind: "island", width: 125.33, height: 36.67, top: 20.0)   // Air
    private static let island18 = Cutout(kind: "island", width: 94.67, height: 36.67, top: 14.0)     // 18 Pro, 18 Pro Max

    private static func all(_ r: Double, _ c: Cutout?) -> ScreenShape {
        ScreenShape(corners: [r, r, r, r], cutout: c, source: "table")
    }

    private static let models: [String: ScreenShape] = [
        "iPhone10,3": all(39, notchX), "iPhone10,6": all(39, notchX),            // X
        "iPhone11,2": all(39, notchX),                                          // XS
        "iPhone11,4": all(39, notchX), "iPhone11,6": all(39, notchX),            // XS Max
        "iPhone11,8": all(41.5, notchXR),                                       // XR
        "iPhone12,1": all(41.5, notchXR),                                       // 11
        "iPhone12,3": all(39, notchX), "iPhone12,5": all(39, notchX),            // 11 Pro, 11 Pro Max
        "iPhone13,1": all(44, notch12Mini),                                     // 12 mini
        "iPhone13,2": all(47.33, notch12), "iPhone13,3": all(47.33, notch12),    // 12, 12 Pro
        "iPhone13,4": all(53.33, notch12Max),                                   // 12 Pro Max
        "iPhone14,4": all(44, notch13Mini),                                     // 13 mini
        "iPhone14,5": all(47.33, notch13), "iPhone14,2": all(47.33, notch13),    // 13, 13 Pro
        "iPhone14,3": all(53.33, notch13Max),                                   // 13 Pro Max
        "iPhone14,7": all(47.33, notch13), "iPhone14,8": all(53.33, notch13Max), // 14, 14 Plus
        "iPhone15,2": all(55, island), "iPhone15,3": all(55, island),            // 14 Pro, 14 Pro Max
        "iPhone15,4": all(55, island), "iPhone15,5": all(55, island),            // 15, 15 Plus
        "iPhone16,1": all(55, island), "iPhone16,2": all(55, island),            // 15 Pro, 15 Pro Max
        "iPhone17,3": all(55, island), "iPhone17,4": all(55, island),            // 16, 16 Plus
        "iPhone17,1": all(62, islandLow), "iPhone17,2": all(62, islandLow),      // 16 Pro, 16 Pro Max
        "iPhone17,5": all(47.33, notch13),                                      // 16e
        "iPhone18,3": all(62, islandLow), "iPhone18,1": all(62, islandLow),      // 17, 17 Pro
        "iPhone18,2": all(62, islandLow), "iPhone18,4": all(62, islandAir),      // 17 Pro Max, Air
        "iPhone18,5": all(47.33, notch13),                                      // 17e
        "iPhone19,2": all(62, island18), "iPhone19,3": all(62, island18),        // 18 Pro, 18 Pro Max
        "iPhone19,4": ScreenShape(corners: [8, 59, 59, 8], cutout: island18, source: "table"), // Duo (inner screen; island assumed as on the 18 Pro, not measured)
    ]

    /// iPads with a home indicator (no home button), by native resolution. iPads and iPhones
    /// with a home button have square corners.
    private static let padRadiusByNativeSize: [String: Double] = [
        "1668x2388": 18, "2048x2732": 18, "1640x2360": 18,  // Pro 11 / 12.9 (2018-22), Air 4 to M4
        "1488x2266": 21.5,  // mini 6, mini A17 Pro
        "1512x2316": 47,    // mini A20 Pro
        "1668x2420": 30, "2064x2752": 30,  // Pro M4 / M5
    ]
    private static let padRadiusByModel: [String: Double] = [
        "iPad13,18": 25, "iPad13,19": 25, "iPad15,7": 25, "iPad15,8": 25,  // iPad (10th gen), iPad (A16)
    ]

    static func current(nativeSize: CGSize, isPad: Bool, safeTop: Double, safeBottom: Double, widthPts: Double) -> ScreenShape {
        let model = DeviceModel.identifier
        if let s = models[model] { return s }
        if isPad {
            let key = "\(Int(min(nativeSize.width, nativeSize.height)))x\(Int(max(nativeSize.width, nativeSize.height)))"
            if safeBottom > 0, let r = padRadiusByModel[model] ?? padRadiusByNativeSize[key] { return all(r, nil) }
            return ScreenShape(corners: [0, 0, 0, 0], cutout: nil, source: "none")
        }
        // A phone with a home button: square corners.
        guard safeBottom > 0 else { return ScreenShape(corners: [0, 0, 0, 0], cutout: nil, source: "none") }
        // A model newer than this table: judge by the status bar's height.
        let r = widthPts >= 400 ? 62.0 : 55.0
        var c: Cutout? = safeTop >= 44 ? notch13 : nil
        if safeTop >= 59 {
            let t = island.estimatedTop(safeTop: safeTop)
            c = Cutout(kind: "island", width: island.width, height: island.height, top: t)
        }
        return ScreenShape(corners: [r, r, r, r], cutout: c, source: "estimate")
    }
}

/// beatborder/display: the screen's size, shape, rotation and refresh rate, in physical pixels
/// at Flutter's device pixel ratio (UIScreen.scale), like Android. Updates on rotation.
final class DisplayInfo {
    static let shared = DisplayInfo()
    private var probe: ProbeView?
    private var last: [String: Any] = [:]

    func install() {
        Hub.shared.snapshots[.display] = { [unowned self] in
            attachProbe()
            last = snapshot()
            return last
        }
        NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.attachProbe()
            self?.changed()
        }
    }

    /// A zero-size view in the app's window whose layout runs on every rotation or resize.
    private func attachProbe() {
        guard probe?.window == nil, let w = Windows.window else { return }
        let p = ProbeView(frame: .zero)
        p.isUserInteractionEnabled = false
        p.isHidden = true
        p.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        p.onLayout = { [weak self] in self?.changed() }
        w.addSubview(p)
        p.frame = w.bounds
        probe = p
    }

    func changed() {
        guard Hub.shared.isListening(.display) else { return }
        let now = snapshot()
        if !(now as NSDictionary).isEqual(to: last) {
            last = now
            Hub.shared.emit(.display, now)
        }
    }

    /// UIInterfaceOrientation as Android's Surface.ROTATION_*: 1 = turned so the top (camera) is
    /// on the left, 3 = on the right, 2 = upside down.
    private func rotation(_ scene: UIWindowScene?) -> Int {
        switch scene?.effectiveGeometry.interfaceOrientation ?? .portrait {
        case .landscapeRight: return 1
        case .portraitUpsideDown: return 2
        case .landscapeLeft: return 3
        default: return 0
        }
    }

    func snapshot() -> [String: Any] {
        let scene = Windows.scene
        let window = Windows.window
        let screen = scene?.screen
        let scale = Double(screen?.scale ?? 3)
        let bounds = window?.bounds ?? screen?.bounds ?? .zero
        let w = Double(bounds.width), h = Double(bounds.height)
        let rot = rotation(scene)
        let portraitW = rot % 2 == 1 ? h : w
        let portraitH = rot % 2 == 1 ? w : h
        let insets = window?.safeAreaInsets ?? .zero
        // The status bar side in portrait (safe-area insets rotate with the interface).
        let portraitTop: Double, portraitBottom: Double
        switch rot {
        case 1: portraitTop = Double(insets.left); portraitBottom = Double(insets.right)
        case 2: portraitTop = Double(insets.bottom); portraitBottom = Double(insets.top)
        case 3: portraitTop = Double(insets.right); portraitBottom = Double(insets.left)
        default: portraitTop = Double(insets.top); portraitBottom = Double(insets.bottom)
        }
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let shape = ScreenShape.current(
            nativeSize: screen?.nativeBounds.size ?? .zero, isPad: isPad,
            safeTop: portraitTop, safeBottom: portraitBottom, widthPts: portraitW)

        // Corners, turned with the interface.
        let c = shape.corners  // portrait TL, TR, BR, BL
        let turned: [Double]
        switch rot {
        case 1: turned = [c[1], c[2], c[3], c[0]]
        case 2: turned = [c[2], c[3], c[0], c[1]]
        case 3: turned = [c[3], c[0], c[1], c[2]]
        default: turned = c
        }

        var cutouts: [[String: Double]] = []
        if let k = shape.cutout {
            let l = (portraitW - k.width) / 2, t = k.top, r = l + k.width, b = t + k.height
            let rect: (Double, Double, Double, Double)  // left, top, right, bottom in the current orientation
            switch rot {
            case 1: rect = (t, portraitW - r, b, portraitW - l)
            case 2: rect = (portraitW - r, portraitH - b, portraitW - l, portraitH - t)
            case 3: rect = (portraitH - b, l, portraitH - t, r)
            default: rect = (l, t, r, b)
            }
            cutouts.append(["left": rect.0 * scale, "top": rect.1 * scale, "right": rect.2 * scale, "bottom": rect.3 * scale])
        }

        let maxFps = Double(screen?.maximumFramesPerSecond ?? 60)
        let rates: [Double] = maxFps > 60 ? [10, 24, 30, 40, 48, 60, 80, maxFps] : [maxFps]
        return [
            "widthPx": w * scale,
            "heightPx": h * scale,
            "devicePixelRatio": scale,
            "rotation": rot,
            "refreshRate": maxFps,
            "maxRefreshRate": maxFps,
            "supportedRefreshRates": rates,
            "cornerRadii": [
                "topLeft": turned[0] * scale, "topRight": turned[1] * scale,
                "bottomRight": turned[2] * scale, "bottomLeft": turned[3] * scale,
            ],
            "cornerSource": shape.source,
            "cornerCurve": "continuous",
            "cutouts": cutouts,
            "cutoutBoundingRects": cutouts,
            "cutoutKind": shape.cutout?.kind ?? "none",
            "safeInsets": [
                "left": Double(insets.left) * scale, "top": Double(insets.top) * scale,
                "right": Double(insets.right) * scale, "bottom": Double(insets.bottom) * scale,
            ],
            "hdr": Double(screen?.potentialEDRHeadroom ?? 1) > 1,
            "wideColorGamut": window?.traitCollection.displayGamut == .P3,
            "edrHeadroom": Double(screen?.currentEDRHeadroom ?? 1),
            "appVsyncOffsetNs": 0,
            "presentationDeadlineNs": Int64(1e9 / maxFps),
            "presentDelayNs": NSNull(),
            "windowAlpha": 1.0,
            // False in iPad Split View / Slide Over / Stage Manager: the window doesn't reach the
            // screen's edges, so the corners and cut-out don't apply to it.
            "fullScreen": screen.map { $0.bounds.size == bounds.size || $0.bounds.size == CGSize(width: bounds.height, height: bounds.width) } ?? true,
            "model": DeviceModel.identifier,
        ]
    }

    func handle(_ call: FlutterMethodCall, _ result: FlutterResult) -> Bool {
        guard call.method == "get" else { return false }
        attachProbe()
        result(snapshot())
        return true
    }
}

private final class ProbeView: UIView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}
