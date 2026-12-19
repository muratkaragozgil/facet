import AppKit
import AVFoundation

// What Studio remembers between recordings (UserDefaults `studio.lastSettings`, JSON). Per-recording
// edits (trim, zoom segments) live in `StudioEditorModel` instead.

/// How big the exported video is: the short side of the canvas in pixels.
enum StudioResolution: String, Codable, CaseIterable, Identifiable {
    case p1080, p1440, p2160, original

    var id: String { rawValue }

    var title: String {
        switch self {
        case .p1080: return "1080p"
        case .p1440: return "1440p"
        case .p2160: return "4K"
        case .original: return "Original"
        }
    }

    /// Short side of the canvas in pixels; nil keeps the recording's own.
    var shortSide: CGFloat? {
        switch self {
        case .p1080: return 1080
        case .p1440: return 1440
        case .p2160: return 2160
        case .original: return nil
        }
    }
}

/// How Studio draws the pointer.
enum StudioCursorStyle: String, Codable, CaseIterable, Identifiable {
    case arrow, dot

    var id: String { rawValue }
    var title: String { self == .arrow ? "Arrow" : "Dot" }
}

/// Video codec of an export.
enum StudioCodec: String, Codable, CaseIterable, Identifiable {
    case h264, hevc

    var id: String { rawValue }
    var title: String { self == .h264 ? "H.264" : "HEVC" }

    /// The AVAssetExportSession preset; "highest quality" presets keep the composition's render size.
    var exportPreset: String {
        self == .h264 ? AVAssetExportPresetHighestQuality : AVAssetExportPresetHEVCHighestQuality
    }

    /// Largest width or height the encoder accepts.
    var maxDimension: CGFloat { self == .h264 ? 4096 : 8192 }
}

/// Frame rate of the preview and the export. Cursor and zoom animate at this rate even where the
/// recording itself has fewer frames.
enum StudioFrameRate: Int, Codable, CaseIterable, Identifiable {
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }
    var title: String { "\(rawValue) fps" }
}

/// How Studio styles a recording.
struct StudioSettings: Codable, Equatable {
    /// The output aspect ratios Studio offers; `.auto` keeps the recording's own ("Original").
    static let aspects: [CanvasAspect] = [.auto, .r16x9, .square, .r9x16, .r4x5]
    static let cursorSizeRange: ClosedRange<Double> = 0.5...3
    static let paddingRange: ClosedRange<Double> = 0...240
    static let cornerRadiusRange: ClosedRange<Double> = 0...60

    /// Fill, padding, corners, shadow and aspect. Padding and corner radius are in points of a
    /// 1080-pixel canvas (they scale with the output size).
    var background = StudioSettings.defaultBackground
    var resolution: StudioResolution = .p1080
    /// The last solid color picked, so switching fills back and forth keeps it.
    var solidColor = RGBA(hex: "#1F2937")
    /// The last background image picked.
    var imagePath: String?

    /// Zoom in around clicks automatically.
    var autoZoom = true

    var showCursor = true
    var cursorStyle: StudioCursorStyle = .arrow
    /// Cursor size relative to the real pointer, 0.5–3.
    var cursorSize = 1.5
    /// 0 follows the pointer exactly, 1 glides.
    var cursorSmoothing = 0.5
    var hideIdleCursor = true
    var motionBlur = true

    var clickEffect = true
    var clickColor = RGBA(hex: "#7C3AED")

    var codec: StudioCodec = .h264
    var frameRate: StudioFrameRate = .fps60

    static var defaultBackground: BackgroundStyle {
        var style = BackgroundStyle()
        style.fill = .gradient(0)
        style.padding = 64
        style.cornerRadius = 12
        style.shadow = 0.5
        style.aspect = .auto
        style.alignment = .center
        return style
    }

    init() {}

    /// Missing or unreadable keys keep their defaults, so settings saved by another version still load.
    init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? container.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        background = value(.background, background)
        resolution = value(.resolution, resolution)
        solidColor = value(.solidColor, solidColor)
        imagePath = value(.imagePath, imagePath)
        autoZoom = value(.autoZoom, autoZoom)
        showCursor = value(.showCursor, showCursor)
        cursorStyle = value(.cursorStyle, cursorStyle)
        cursorSize = value(.cursorSize, cursorSize)
        cursorSmoothing = value(.cursorSmoothing, cursorSmoothing)
        hideIdleCursor = value(.hideIdleCursor, hideIdleCursor)
        motionBlur = value(.motionBlur, motionBlur)
        clickEffect = value(.clickEffect, clickEffect)
        clickColor = value(.clickColor, clickColor)
        codec = value(.codec, codec)
        frameRate = value(.frameRate, frameRate)
        self = sanitized()
    }

    /// The same settings with every value pulled back into range.
    func sanitized() -> StudioSettings {
        var copy = self
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        copy.background.padding = clamp(copy.background.padding, Self.paddingRange, 64)
        copy.background.cornerRadius = clamp(copy.background.cornerRadius, Self.cornerRadiusRange, 12)
        copy.background.shadow = clamp(copy.background.shadow, 0...1, 0.5)
        if !Self.aspects.contains(copy.background.aspect) { copy.background.aspect = .auto }
        copy.cursorSize = clamp(copy.cursorSize, Self.cursorSizeRange, 1.5)
        copy.cursorSmoothing = clamp(copy.cursorSmoothing, 0...1, 0.5)
        return copy
    }
}

extension StudioSettings {
    static let defaultsKey = "studio.lastSettings"

    /// The settings Studio used last, or the defaults.
    static func loadLast(from defaults: UserDefaults = .standard) -> StudioSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let settings = try? JSONDecoder().decode(StudioSettings.self, from: data) else {
            var settings = StudioSettings()
            settings.codec = Prefs.recordCodec == .hevc ? .hevc : .h264
            return settings
        }
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// One zoom on the timeline: it eases in from `start`, holds, and eases out by `end` (seconds of the
/// recording).
struct StudioZoomSegment: Codable, Equatable, Identifiable {
    static let scaleRange: ClosedRange<Double> = 1.2...3
    static let minimumDuration: Double = 0.5

    var id = UUID()
    var start: Double
    var end: Double
    /// Magnification while fully zoomed in.
    var scale: Double
    var isEnabled = true
    /// Made by Auto zoom from clicks; regenerating auto zooms replaces these but keeps the user's own.
    var isAuto: Bool

    var duration: Double { end - start }
}

/// Shared time formatting for the Studio UI.
enum StudioTimeFormat {
    /// "0:03.2", or "1:02:03.2" past an hour.
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00.0" }
        let tenths = Int((max(0, seconds) * 10).rounded())
        let total = tenths / 10
        let fraction = tenths % 10
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d.%d", hours, minutes, secs, fraction)
        }
        return String(format: "%d:%02d.%d", minutes, secs, fraction)
    }

    /// "0:03" for ruler labels.
    static func short(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
