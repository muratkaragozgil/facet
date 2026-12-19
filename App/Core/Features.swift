import AppKit

// The big modules (Annotate, Recording, Scrolling Capture, Studio) plug into the rest of the app
// through these protocols. `FeatureRegistry.registerAll()` sets them at launch; everything else
// reaches them through `Features`, so the core never depends on a module's types.

/// The Annotate editor.
protocol AnnotateFeature: AnyObject {
    /// Opens the editor on an image. `item` is the capture it came from, if any; saving from the
    /// editor updates that item so its Quick Access card and history entry show the edited image.
    func open(image: CGImage, scale: CGFloat, item: CaptureItem?)
    /// Opens an image file or a .facet project from disk.
    func open(fileURL: URL)
    /// Whether an open editor has changes that were not saved; quitting asks first.
    var hasUnsavedChanges: Bool { get }
}

enum RecordingFormat: String, Codable {
    case video
    case gif
}

/// Screen recording.
protocol RecordingFeature: AnyObject {
    var isRecording: Bool { get }
    var isPaused: Bool { get }
    /// Lets the user pick an area, a window or a screen, then records it.
    func startInteractive(format: RecordingFormat)
    /// Records an area that was already picked (from All-In-One).
    func start(region: CaptureRegion, format: RecordingFormat)
    /// Records one window (from All-In-One's window mode).
    func start(window: WindowTarget, format: RecordingFormat)
    func stop()
    func pause()
    func resume()
    func restart()
    func cancel()
    /// Opens the video editor (trim, resolution, mute, export to MP4 or GIF).
    func openEditor(videoURL: URL, item: CaptureItem?)
}

/// Scrolling Capture.
protocol ScrollingCaptureFeature: AnyObject {
    var isCapturing: Bool { get }
    /// Lets the user pick an area, then captures it while it scrolls.
    func startInteractive()
    /// Starts on an area that was already picked (from All-In-One).
    func start(region: CaptureRegion)
}

/// Studio: backgrounds, smart zoom and cursor effects for a recording.
protocol StudioFeature: AnyObject {
    /// Whether this recording has the cursor and click data Studio needs.
    func canOpen(videoURL: URL) -> Bool
    func open(videoURL: URL, item: CaptureItem?)
}

enum Features {
    static var annotate: AnnotateFeature?
    static var recording: RecordingFeature?
    static var scrolling: ScrollingCaptureFeature?
    static var studio: StudioFeature?
}

/// What a recording saw besides the pixels, written next to the video as `<video name>.events.json`
/// when "Record cursor data for Studio" is on. All positions are in points with the origin at the
/// top-left of the recorded area; all times are seconds from the first frame of the video, with
/// paused stretches already removed.
struct RecordingEventLog: Codable {
    var version: Int = 1
    /// Size of the recorded area in points.
    var areaSize: CGSize
    /// Video pixels per point.
    var scale: Double
    /// Whether the cursor was left out of the video pixels (Studio then draws it).
    var cursorHiddenInVideo: Bool
    /// Cursor positions, about 60 per second, only while they change.
    var cursor: [CursorSample]
    var clicks: [Click]
    var keys: [Key]

    struct CursorSample: Codable {
        var t: Double
        var x: Double
        var y: Double
    }

    struct Click: Codable {
        var t: Double
        var x: Double
        var y: Double
        /// 0 left, 1 right, 2 other.
        var button: Int
    }

    struct Key: Codable {
        var t: Double
        /// What was typed or pressed, as shown in the keystroke overlay (for example "⌘⇧4" or "a").
        var text: String
        /// Whether a modifier other than Shift was held (a shortcut rather than typing).
        var isShortcut: Bool
    }

    static func url(forVideo videoURL: URL) -> URL {
        videoURL.deletingPathExtension().appendingPathExtension("events.json")
    }

    static func load(forVideo videoURL: URL) -> RecordingEventLog? {
        guard let data = try? Data(contentsOf: url(forVideo: videoURL)) else { return nil }
        return try? JSONDecoder().decode(RecordingEventLog.self, from: data)
    }

    func write(forVideo videoURL: URL) throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: RecordingEventLog.url(forVideo: videoURL), options: .atomic)
    }
}
