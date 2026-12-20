import AppKit
import UniformTypeIdentifiers

// MARK: - Option types

enum ImageFormat: String, CaseIterable, Identifiable, Codable {
    case png, jpeg, heic, tiff

    var id: String { rawValue }

    var title: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }

    var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    var isLossy: Bool { self == .jpeg || self == .heic }
}

enum OverlayCorner: String, CaseIterable, Identifiable {
    case bottomLeft, bottomRight, topLeft, topRight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        }
    }
    var isLeft: Bool { self == .bottomLeft || self == .topLeft }
    var isBottom: Bool { self == .bottomLeft || self == .bottomRight }
}

enum OverlaySize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// Width of one Quick Access card, in points.
    var cardWidth: CGFloat {
        switch self {
        case .small: return 170
        case .medium: return 230
        case .large: return 300
        }
    }
}

enum HistoryRetention: String, CaseIterable, Identifiable {
    case day, week, month, forever
    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: return "1 day"
        case .week: return "1 week"
        case .month: return "1 month"
        case .forever: return "Forever"
        }
    }
    var maxAge: TimeInterval? {
        switch self {
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 31 * 86_400
        case .forever: return nil
        }
    }
}

enum WindowBackgroundMode: String, CaseIterable, Identifiable {
    case transparent, wallpaper, color, gradient
    var id: String { rawValue }
    var title: String {
        switch self {
        case .transparent: return "Transparent"
        case .wallpaper: return "Desktop wallpaper"
        case .color: return "Solid color"
        case .gradient: return "Gradient"
        }
    }
}

enum ClickHighlightStyle: String, CaseIterable, Identifiable {
    case filled, outline
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum KeystrokePosition: String, CaseIterable, Identifiable {
    case bottomCenter, bottomLeft, bottomRight, topCenter
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottomCenter: return "Bottom center"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .topCenter: return "Top center"
        }
    }
}

enum HUDTheme: String, CaseIterable, Identifiable {
    case dark, light
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum CameraShape: String, CaseIterable, Identifiable {
    case circle, roundedRect, square
    var id: String { rawValue }
    var title: String {
        switch self {
        case .circle: return "Circle"
        case .roundedRect: return "Rounded rectangle"
        case .square: return "Square"
        }
    }
}

enum CameraSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// Height of the camera bubble, in points.
    var points: CGFloat {
        switch self {
        case .small: return 120
        case .medium: return 180
        case .large: return 260
        }
    }
}

enum VideoQuality: String, CaseIterable, Identifiable {
    case low, medium, high
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// Average encoder bits per pixel per frame.
    var bitsPerPixel: Double {
        switch self {
        case .low: return 0.05
        case .medium: return 0.1
        case .high: return 0.2
        }
    }
}

enum MaxVideoResolution: String, CaseIterable, Identifiable {
    case original, p2160, p1440, p1080, p720
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: return "Original"
        case .p2160: return "4K (2160p)"
        case .p1440: return "1440p"
        case .p1080: return "1080p"
        case .p720: return "720p"
        }
    }
    /// Maximum height of the encoded video in pixels, nil for no limit.
    var maxHeight: Int? {
        switch self {
        case .original: return nil
        case .p2160: return 2160
        case .p1440: return 1440
        case .p1080: return 1080
        case .p720: return 720
        }
    }
}

enum VideoCodec: String, CaseIterable, Identifiable {
    case h264, hevc
    var id: String { rawValue }
    var title: String { self == .h264 ? "H.264 (most compatible)" : "HEVC (smaller files)" }
}

// MARK: - Keys

/// UserDefaults keys. SwiftUI settings use them with @AppStorage; everything else goes through `Prefs`.
enum PrefKey {
    // After capture
    static let playSounds = "playSounds"
    static let showMenuBarIcon = "showMenuBarIcon"
    static let afterCaptureOverlay = "afterCapture.overlay"
    static let afterCaptureCopy = "afterCapture.copy"
    static let afterCaptureSave = "afterCapture.save"
    static let afterCaptureAnnotate = "afterCapture.annotate"
    static let afterCapturePin = "afterCapture.pin"
    static let afterCapturePasteOnce = "afterCapture.pasteOnce"
    static let afterRecordingOverlay = "afterRecording.overlay"
    static let afterRecordingCopy = "afterRecording.copy"
    static let afterRecordingSave = "afterRecording.save"

    // Files
    static let saveLocation = "saveLocation"
    static let fileNameTemplate = "fileNameTemplate"
    static let fileCounter = "fileCounter"
    static let askForName = "askForName"
    static let imageFormat = "imageFormat"
    static let jpegQuality = "jpegQuality"
    static let scaleRetinaTo1x = "scaleRetinaTo1x"
    static let convertToSRGB = "convertToSRGB"
    static let addRetinaSuffix = "addRetinaSuffix"

    // Screenshots
    static let freezeScreen = "freezeScreen"
    static let showMagnifier = "showMagnifier"
    static let showCrosshair = "showCrosshair"
    static let captureCursor = "captureCursor"
    static let hideDesktopIconsWhileCapturing = "hideDesktopIconsWhileCapturing"
    static let selfTimerSeconds = "selfTimerSeconds"
    static let windowShadow = "window.shadow"
    static let windowBackground = "window.background"
    static let windowPadding = "window.padding"
    static let windowBackgroundColor = "window.backgroundColor"
    static let windowGradient = "window.gradient"
    static let rememberAllInOneSelection = "allInOne.remember"
    static let lastAllInOneRegion = "allInOne.lastRegion"
    static let lastRegion = "capture.lastRegion"
    static let ocrKeepLineBreaks = "ocr.keepLineBreaks"

    // Recording
    static let recordFPS = "record.fps"
    static let recordQuality = "record.quality"
    static let recordMaxResolution = "record.maxResolution"
    static let recordCodec = "record.codec"
    static let recordShowCursor = "record.showCursor"
    static let recordHighlightClicks = "record.highlightClicks"
    static let clickColor = "record.clickColor"
    static let clickStyle = "record.clickStyle"
    static let clickSize = "record.clickSize"
    static let recordShowKeystrokes = "record.showKeystrokes"
    static let keystrokePosition = "record.keystrokePosition"
    static let keystrokeTheme = "record.keystrokeTheme"
    static let keystrokeOnlyShortcuts = "record.keystrokeOnlyShortcuts"
    static let keystrokeSize = "record.keystrokeSize"
    static let recordMicrophone = "record.microphone"
    static let microphoneID = "record.microphoneID"
    static let recordSystemAudio = "record.systemAudio"
    static let recordMonoAudio = "record.monoAudio"
    static let recordCamera = "record.camera"
    static let cameraID = "record.cameraID"
    static let cameraShape = "record.cameraShape"
    static let cameraSize = "record.cameraSize"
    static let recordCountdown = "record.countdown"
    static let countdownSeconds = "record.countdownSeconds"
    static let recordDimOutside = "record.dimOutside"
    static let recordHideDesktopIcons = "record.hideDesktopIcons"
    static let recordStudioData = "record.studioData"
    static let gifFPS = "gif.fps"
    static let gifMaxWidth = "gif.maxWidth"

    // Quick Access Overlay
    static let overlayCorner = "overlay.corner"
    static let overlaySize = "overlay.size"
    static let overlayAutoClose = "overlay.autoClose"
    static let overlayAutoCloseSeconds = "overlay.autoCloseSeconds"
    static let overlayCloseAfterAction = "overlay.closeAfterAction"

    // History
    static let historyRetention = "history.retention"

    // Annotate
    static let annotateColor = "annotate.color"
    static let annotateLineWidth = "annotate.lineWidth"
    static let annotateCustomColors = "annotate.customColors"

    // Advanced
    static let urlSchemeEnabled = "urlScheme.enabled"
    static let didOnboard = "didOnboard"
    static let skipSystemShortcutPrompt = "systemShortcuts.skipPrompt"

    /// Shortcut storage key for an action.
    static func shortcut(_ actionID: String) -> String { "shortcut.\(actionID)" }
}

// MARK: - Typed access

/// Typed access to every setting. The defaults registered here are what @AppStorage sees too.
enum Prefs {
    static let store = UserDefaults.standard

    static let registeredDefaults: [String: Any] = [
        PrefKey.playSounds: true,
        PrefKey.showMenuBarIcon: true,
        PrefKey.afterCaptureOverlay: true,
        PrefKey.afterCaptureCopy: false,
        PrefKey.afterCaptureSave: false,
        PrefKey.afterCaptureAnnotate: false,
        PrefKey.afterCapturePin: false,
        PrefKey.afterCapturePasteOnce: true,
        PrefKey.afterRecordingOverlay: true,
        PrefKey.afterRecordingCopy: false,
        PrefKey.afterRecordingSave: false,

        PrefKey.saveLocation: "",
        PrefKey.fileNameTemplate: "{type} {date} at {time}",
        PrefKey.fileCounter: 1,
        PrefKey.askForName: false,
        PrefKey.imageFormat: ImageFormat.png.rawValue,
        PrefKey.jpegQuality: 0.9,
        PrefKey.scaleRetinaTo1x: false,
        PrefKey.convertToSRGB: false,
        PrefKey.addRetinaSuffix: false,

        PrefKey.freezeScreen: true,
        PrefKey.showMagnifier: true,
        PrefKey.showCrosshair: true,
        PrefKey.captureCursor: false,
        PrefKey.hideDesktopIconsWhileCapturing: false,
        PrefKey.selfTimerSeconds: 5,
        PrefKey.windowShadow: true,
        PrefKey.windowBackground: WindowBackgroundMode.transparent.rawValue,
        PrefKey.windowPadding: 56.0,
        PrefKey.windowBackgroundColor: "#7C3AED",
        PrefKey.windowGradient: 0,
        PrefKey.rememberAllInOneSelection: true,
        PrefKey.ocrKeepLineBreaks: true,

        PrefKey.recordFPS: 30,
        PrefKey.recordQuality: VideoQuality.high.rawValue,
        PrefKey.recordMaxResolution: MaxVideoResolution.original.rawValue,
        PrefKey.recordCodec: VideoCodec.h264.rawValue,
        PrefKey.recordShowCursor: true,
        PrefKey.recordHighlightClicks: false,
        PrefKey.clickColor: "#FFCC00",
        PrefKey.clickStyle: ClickHighlightStyle.filled.rawValue,
        PrefKey.clickSize: 36.0,
        PrefKey.recordShowKeystrokes: false,
        PrefKey.keystrokePosition: KeystrokePosition.bottomCenter.rawValue,
        PrefKey.keystrokeTheme: HUDTheme.dark.rawValue,
        PrefKey.keystrokeOnlyShortcuts: false,
        PrefKey.keystrokeSize: 1.0,
        PrefKey.recordMicrophone: false,
        PrefKey.microphoneID: "",
        PrefKey.recordSystemAudio: false,
        PrefKey.recordMonoAudio: false,
        PrefKey.recordCamera: false,
        PrefKey.cameraID: "",
        PrefKey.cameraShape: CameraShape.circle.rawValue,
        PrefKey.cameraSize: CameraSize.medium.rawValue,
        PrefKey.recordCountdown: true,
        PrefKey.countdownSeconds: 3,
        PrefKey.recordDimOutside: true,
        PrefKey.recordHideDesktopIcons: false,
        PrefKey.recordStudioData: true,
        PrefKey.gifFPS: 15,
        PrefKey.gifMaxWidth: 960,

        PrefKey.overlayCorner: OverlayCorner.bottomLeft.rawValue,
        PrefKey.overlaySize: OverlaySize.medium.rawValue,
        PrefKey.overlayAutoClose: false,
        PrefKey.overlayAutoCloseSeconds: 15,
        PrefKey.overlayCloseAfterAction: true,

        PrefKey.historyRetention: HistoryRetention.month.rawValue,

        PrefKey.annotateColor: "#FF3B30",
        PrefKey.annotateLineWidth: 4.0,
        PrefKey.annotateCustomColors: [String](),

        PrefKey.urlSchemeEnabled: true,
        PrefKey.didOnboard: false,
        PrefKey.skipSystemShortcutPrompt: false,
    ]

    static func register() {
        store.register(defaults: registeredDefaults)
    }

    // MARK: Helpers

    private static func bool(_ key: String) -> Bool { store.bool(forKey: key) }
    private static func double(_ key: String) -> Double { store.double(forKey: key) }
    private static func int(_ key: String) -> Int { store.integer(forKey: key) }
    private static func string(_ key: String) -> String { store.string(forKey: key) ?? "" }
    private static func enumValue<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        T(rawValue: store.string(forKey: key) ?? "") ?? fallback
    }

    // MARK: After capture

    static var playSounds: Bool { get { bool(PrefKey.playSounds) } set { store.set(newValue, forKey: PrefKey.playSounds) } }
    static var showMenuBarIcon: Bool { get { bool(PrefKey.showMenuBarIcon) } set { store.set(newValue, forKey: PrefKey.showMenuBarIcon) } }
    static var afterCaptureOverlay: Bool { get { bool(PrefKey.afterCaptureOverlay) } set { store.set(newValue, forKey: PrefKey.afterCaptureOverlay) } }
    static var afterCaptureCopy: Bool { get { bool(PrefKey.afterCaptureCopy) } set { store.set(newValue, forKey: PrefKey.afterCaptureCopy) } }
    static var afterCaptureSave: Bool { get { bool(PrefKey.afterCaptureSave) } set { store.set(newValue, forKey: PrefKey.afterCaptureSave) } }
    static var afterCaptureAnnotate: Bool { get { bool(PrefKey.afterCaptureAnnotate) } set { store.set(newValue, forKey: PrefKey.afterCaptureAnnotate) } }
    static var afterCapturePin: Bool { get { bool(PrefKey.afterCapturePin) } set { store.set(newValue, forKey: PrefKey.afterCapturePin) } }
    /// Area and window captures go to the clipboard and are deleted once pasted (`PasteOnce`).
    static var afterCapturePasteOnce: Bool { get { bool(PrefKey.afterCapturePasteOnce) } set { store.set(newValue, forKey: PrefKey.afterCapturePasteOnce) } }
    static var afterRecordingOverlay: Bool { get { bool(PrefKey.afterRecordingOverlay) } set { store.set(newValue, forKey: PrefKey.afterRecordingOverlay) } }
    static var afterRecordingCopy: Bool { get { bool(PrefKey.afterRecordingCopy) } set { store.set(newValue, forKey: PrefKey.afterRecordingCopy) } }
    static var afterRecordingSave: Bool { get { bool(PrefKey.afterRecordingSave) } set { store.set(newValue, forKey: PrefKey.afterRecordingSave) } }

    // MARK: Files

    /// Where Save puts files. Empty means the Desktop.
    static var saveLocationURL: URL {
        get {
            let path = string(PrefKey.saveLocation)
            if !path.isEmpty { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true) }
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop")
        }
        set { store.set(newValue.path, forKey: PrefKey.saveLocation) }
    }
    static var fileNameTemplate: String { get { string(PrefKey.fileNameTemplate) } set { store.set(newValue, forKey: PrefKey.fileNameTemplate) } }
    static var fileCounter: Int { get { int(PrefKey.fileCounter) } set { store.set(newValue, forKey: PrefKey.fileCounter) } }
    static var askForName: Bool { get { bool(PrefKey.askForName) } set { store.set(newValue, forKey: PrefKey.askForName) } }
    static var imageFormat: ImageFormat { get { enumValue(PrefKey.imageFormat, .png) } set { store.set(newValue.rawValue, forKey: PrefKey.imageFormat) } }
    static var jpegQuality: Double { get { min(max(double(PrefKey.jpegQuality), 0.1), 1) } set { store.set(newValue, forKey: PrefKey.jpegQuality) } }
    static var scaleRetinaTo1x: Bool { get { bool(PrefKey.scaleRetinaTo1x) } set { store.set(newValue, forKey: PrefKey.scaleRetinaTo1x) } }
    static var convertToSRGB: Bool { get { bool(PrefKey.convertToSRGB) } set { store.set(newValue, forKey: PrefKey.convertToSRGB) } }
    static var addRetinaSuffix: Bool { get { bool(PrefKey.addRetinaSuffix) } set { store.set(newValue, forKey: PrefKey.addRetinaSuffix) } }

    // MARK: Screenshots

    static var freezeScreen: Bool { get { bool(PrefKey.freezeScreen) } set { store.set(newValue, forKey: PrefKey.freezeScreen) } }
    static var showMagnifier: Bool { get { bool(PrefKey.showMagnifier) } set { store.set(newValue, forKey: PrefKey.showMagnifier) } }
    static var showCrosshair: Bool { get { bool(PrefKey.showCrosshair) } set { store.set(newValue, forKey: PrefKey.showCrosshair) } }
    static var captureCursor: Bool { get { bool(PrefKey.captureCursor) } set { store.set(newValue, forKey: PrefKey.captureCursor) } }
    static var hideDesktopIconsWhileCapturing: Bool { get { bool(PrefKey.hideDesktopIconsWhileCapturing) } set { store.set(newValue, forKey: PrefKey.hideDesktopIconsWhileCapturing) } }
    static var selfTimerSeconds: Int { get { max(1, int(PrefKey.selfTimerSeconds)) } set { store.set(newValue, forKey: PrefKey.selfTimerSeconds) } }
    static var windowShadow: Bool { get { bool(PrefKey.windowShadow) } set { store.set(newValue, forKey: PrefKey.windowShadow) } }
    static var windowBackground: WindowBackgroundMode { get { enumValue(PrefKey.windowBackground, .transparent) } set { store.set(newValue.rawValue, forKey: PrefKey.windowBackground) } }
    static var windowPadding: Double { get { double(PrefKey.windowPadding) } set { store.set(newValue, forKey: PrefKey.windowPadding) } }
    static var windowBackgroundColor: String { get { string(PrefKey.windowBackgroundColor) } set { store.set(newValue, forKey: PrefKey.windowBackgroundColor) } }
    static var windowGradient: Int { get { int(PrefKey.windowGradient) } set { store.set(newValue, forKey: PrefKey.windowGradient) } }
    static var rememberAllInOneSelection: Bool { get { bool(PrefKey.rememberAllInOneSelection) } set { store.set(newValue, forKey: PrefKey.rememberAllInOneSelection) } }
    static var ocrKeepLineBreaks: Bool { get { bool(PrefKey.ocrKeepLineBreaks) } set { store.set(newValue, forKey: PrefKey.ocrKeepLineBreaks) } }

    static var lastRegion: CaptureRegion? {
        get { decode(PrefKey.lastRegion) }
        set { encode(newValue, PrefKey.lastRegion) }
    }
    static var lastAllInOneRegion: CaptureRegion? {
        get { decode(PrefKey.lastAllInOneRegion) }
        set { encode(newValue, PrefKey.lastAllInOneRegion) }
    }

    // MARK: Recording

    static var recordFPS: Int { get { [15, 24, 30, 60].contains(int(PrefKey.recordFPS)) ? int(PrefKey.recordFPS) : 30 } set { store.set(newValue, forKey: PrefKey.recordFPS) } }
    static var recordQuality: VideoQuality { get { enumValue(PrefKey.recordQuality, .high) } set { store.set(newValue.rawValue, forKey: PrefKey.recordQuality) } }
    static var recordMaxResolution: MaxVideoResolution { get { enumValue(PrefKey.recordMaxResolution, .original) } set { store.set(newValue.rawValue, forKey: PrefKey.recordMaxResolution) } }
    static var recordCodec: VideoCodec { get { enumValue(PrefKey.recordCodec, .h264) } set { store.set(newValue.rawValue, forKey: PrefKey.recordCodec) } }
    static var recordShowCursor: Bool { get { bool(PrefKey.recordShowCursor) } set { store.set(newValue, forKey: PrefKey.recordShowCursor) } }
    static var recordHighlightClicks: Bool { get { bool(PrefKey.recordHighlightClicks) } set { store.set(newValue, forKey: PrefKey.recordHighlightClicks) } }
    static var clickColor: NSColor { get { NSColor(hex: string(PrefKey.clickColor)) ?? .systemYellow } set { store.set(newValue.hexString, forKey: PrefKey.clickColor) } }
    static var clickStyle: ClickHighlightStyle { get { enumValue(PrefKey.clickStyle, .filled) } set { store.set(newValue.rawValue, forKey: PrefKey.clickStyle) } }
    static var clickSize: Double { get { max(12, double(PrefKey.clickSize)) } set { store.set(newValue, forKey: PrefKey.clickSize) } }
    static var recordShowKeystrokes: Bool { get { bool(PrefKey.recordShowKeystrokes) } set { store.set(newValue, forKey: PrefKey.recordShowKeystrokes) } }
    static var keystrokePosition: KeystrokePosition { get { enumValue(PrefKey.keystrokePosition, .bottomCenter) } set { store.set(newValue.rawValue, forKey: PrefKey.keystrokePosition) } }
    static var keystrokeTheme: HUDTheme { get { enumValue(PrefKey.keystrokeTheme, .dark) } set { store.set(newValue.rawValue, forKey: PrefKey.keystrokeTheme) } }
    static var keystrokeOnlyShortcuts: Bool { get { bool(PrefKey.keystrokeOnlyShortcuts) } set { store.set(newValue, forKey: PrefKey.keystrokeOnlyShortcuts) } }
    static var keystrokeSize: Double { get { min(max(double(PrefKey.keystrokeSize), 0.6), 2) } set { store.set(newValue, forKey: PrefKey.keystrokeSize) } }
    static var recordMicrophone: Bool { get { bool(PrefKey.recordMicrophone) } set { store.set(newValue, forKey: PrefKey.recordMicrophone) } }
    /// AVCaptureDevice uniqueID of the microphone; empty means the system default.
    static var microphoneID: String { get { string(PrefKey.microphoneID) } set { store.set(newValue, forKey: PrefKey.microphoneID) } }
    static var recordSystemAudio: Bool { get { bool(PrefKey.recordSystemAudio) } set { store.set(newValue, forKey: PrefKey.recordSystemAudio) } }
    static var recordMonoAudio: Bool { get { bool(PrefKey.recordMonoAudio) } set { store.set(newValue, forKey: PrefKey.recordMonoAudio) } }
    static var recordCamera: Bool { get { bool(PrefKey.recordCamera) } set { store.set(newValue, forKey: PrefKey.recordCamera) } }
    /// AVCaptureDevice uniqueID of the camera; empty means the system default.
    static var cameraID: String { get { string(PrefKey.cameraID) } set { store.set(newValue, forKey: PrefKey.cameraID) } }
    static var cameraShape: CameraShape { get { enumValue(PrefKey.cameraShape, .circle) } set { store.set(newValue.rawValue, forKey: PrefKey.cameraShape) } }
    static var cameraSize: CameraSize { get { enumValue(PrefKey.cameraSize, .medium) } set { store.set(newValue.rawValue, forKey: PrefKey.cameraSize) } }
    static var recordCountdown: Bool { get { bool(PrefKey.recordCountdown) } set { store.set(newValue, forKey: PrefKey.recordCountdown) } }
    static var countdownSeconds: Int { get { min(max(int(PrefKey.countdownSeconds), 1), 10) } set { store.set(newValue, forKey: PrefKey.countdownSeconds) } }
    static var recordDimOutside: Bool { get { bool(PrefKey.recordDimOutside) } set { store.set(newValue, forKey: PrefKey.recordDimOutside) } }
    static var recordHideDesktopIcons: Bool { get { bool(PrefKey.recordHideDesktopIcons) } set { store.set(newValue, forKey: PrefKey.recordHideDesktopIcons) } }
    /// Record cursor positions, clicks and keystrokes next to each video, for Studio.
    static var recordStudioData: Bool { get { bool(PrefKey.recordStudioData) } set { store.set(newValue, forKey: PrefKey.recordStudioData) } }
    static var gifFPS: Int { get { min(max(int(PrefKey.gifFPS), 5), 30) } set { store.set(newValue, forKey: PrefKey.gifFPS) } }
    static var gifMaxWidth: Int { get { max(200, int(PrefKey.gifMaxWidth)) } set { store.set(newValue, forKey: PrefKey.gifMaxWidth) } }

    // MARK: Quick Access Overlay

    static var overlayCorner: OverlayCorner { get { enumValue(PrefKey.overlayCorner, .bottomLeft) } set { store.set(newValue.rawValue, forKey: PrefKey.overlayCorner) } }
    static var overlaySize: OverlaySize { get { enumValue(PrefKey.overlaySize, .medium) } set { store.set(newValue.rawValue, forKey: PrefKey.overlaySize) } }
    static var overlayAutoClose: Bool { get { bool(PrefKey.overlayAutoClose) } set { store.set(newValue, forKey: PrefKey.overlayAutoClose) } }
    static var overlayAutoCloseSeconds: Int { get { max(3, int(PrefKey.overlayAutoCloseSeconds)) } set { store.set(newValue, forKey: PrefKey.overlayAutoCloseSeconds) } }
    static var overlayCloseAfterAction: Bool { get { bool(PrefKey.overlayCloseAfterAction) } set { store.set(newValue, forKey: PrefKey.overlayCloseAfterAction) } }

    // MARK: History

    static var historyRetention: HistoryRetention { get { enumValue(PrefKey.historyRetention, .month) } set { store.set(newValue.rawValue, forKey: PrefKey.historyRetention) } }

    // MARK: Annotate

    static var annotateColor: NSColor { get { NSColor(hex: string(PrefKey.annotateColor)) ?? .systemRed } set { store.set(newValue.hexString, forKey: PrefKey.annotateColor) } }
    static var annotateLineWidth: Double { get { min(max(double(PrefKey.annotateLineWidth), 1), 40) } set { store.set(newValue, forKey: PrefKey.annotateLineWidth) } }
    static var annotateCustomColors: [String] { get { store.stringArray(forKey: PrefKey.annotateCustomColors) ?? [] } set { store.set(newValue, forKey: PrefKey.annotateCustomColors) } }

    // MARK: Advanced

    static var urlSchemeEnabled: Bool { get { bool(PrefKey.urlSchemeEnabled) } set { store.set(newValue, forKey: PrefKey.urlSchemeEnabled) } }
    static var didOnboard: Bool { get { bool(PrefKey.didOnboard) } set { store.set(newValue, forKey: PrefKey.didOnboard) } }
    /// The user chose to keep macOS's screenshot shortcuts: their keys stay with macOS, unasked.
    static var skipSystemShortcutPrompt: Bool {
        get { bool(PrefKey.skipSystemShortcutPrompt) }
        set { store.set(newValue, forKey: PrefKey.skipSystemShortcutPrompt) }
    }

    // MARK: Codable values

    static func decode<T: Decodable>(_ key: String) -> T? {
        guard let data = store.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func encode<T: Encodable>(_ value: T?, _ key: String) {
        guard let value else { store.removeObject(forKey: key); return }
        if let data = try? JSONEncoder().encode(value) { store.set(data, forKey: key) }
    }
}
