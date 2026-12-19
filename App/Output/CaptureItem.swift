import AppKit

enum CaptureKind: String, Codable, CaseIterable, Identifiable {
    case area, window, fullscreen, scrolling, recording, gif, imported

    var id: String { rawValue }

    /// For menus and filters.
    var title: String {
        switch self {
        case .area: return "Area"
        case .window: return "Window"
        case .fullscreen: return "Fullscreen"
        case .scrolling: return "Scrolling"
        case .recording: return "Recording"
        case .gif: return "GIF"
        case .imported: return "Imported"
        }
    }

    /// The {type} part of file names.
    var fileLabel: String {
        switch self {
        case .area, .window, .fullscreen, .imported: return "Screenshot"
        case .scrolling: return "Scrolling Capture"
        case .recording: return "Recording"
        case .gif: return "GIF"
        }
    }

    var symbol: String {
        switch self {
        case .area: return "rectangle.dashed"
        case .window: return "macwindow"
        case .fullscreen: return "display"
        case .scrolling: return "arrow.up.and.down.text.horizontal"
        case .recording: return "record.circle"
        case .gif: return "photo.stack"
        case .imported: return "photo"
        }
    }
}

/// One capture. Its file lives in the history folder under a UUID name; Save writes a copy with a
/// readable name wherever the user saves.
struct CaptureItem: Codable, Identifiable, Hashable {
    var id: UUID
    var kind: CaptureKind
    /// File name inside `HistoryStore.folder`.
    var fileName: String
    var createdAt: Date
    var pixelWidth: Int
    var pixelHeight: Int
    /// Pixels per point.
    var scale: Double
    /// Seconds, for recordings and GIFs.
    var duration: Double?
    /// Where the user last saved it.
    var savedPath: String?
    /// Goes up each time the image is replaced (after annotating), so thumbnails refresh.
    var revision: Int = 0
    /// A paste-once capture that nothing has kept yet (see `PasteOnce`): deleted once pasted or
    /// when its card closes, and at launch if Facet quit before that.
    var temporary: Bool? = nil

    var fileURL: URL { HistoryStore.folder.appendingPathComponent(fileName) }
    var isVideo: Bool { kind == .recording }
    var isGIF: Bool { kind == .gif }
    /// A still image that Annotate, Pin and OCR can work on.
    var isImage: Bool { !isVideo && !isGIF }
    var pointSize: CGSize { CGSize(width: CGFloat(pixelWidth) / CGFloat(scale), height: CGFloat(pixelHeight) / CGFloat(scale)) }
    var savedURL: URL? { savedPath.map { URL(fileURLWithPath: $0) } }

    /// The image itself, for still captures.
    func loadImage() -> (image: CGImage, scale: CGFloat)? {
        guard isImage, let loaded = CGImage.load(from: fileURL) else { return nil }
        return (loaded.image, CGFloat(scale))
    }

    var sizeDescription: String {
        isVideo || isGIF
            ? "\(pixelWidth) × \(pixelHeight)" + (duration.map { " · " + Self.formatDuration($0) } ?? "")
            : "\(pixelWidth) × \(pixelHeight)"
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
