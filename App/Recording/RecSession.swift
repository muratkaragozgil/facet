import AppKit
import AVFoundation

// The pieces `RecordingModule` works with: the settings a recording runs with, the recorded
// area's geometry, the running capture, and the hooks that connect the module to the rest of
// the app (replaced in tests).

/// The recording settings, read from Prefs once when a recording starts, so changing Settings
/// in the middle of a recording changes nothing.
struct RecOptions {
    var fps: Int
    var codec: VideoCodec
    var bitsPerPixel: Double
    var maxHeight: Int?
    var showsCursor: Bool
    var systemAudio: Bool
    var microphone: Bool
    /// AVCaptureDevice uniqueID of the microphone; nil for the system default.
    var microphoneID: String?
    /// 1 for mono, 2 for stereo.
    var audioChannels: Int
    var camera: Bool
    var highlightClicks: Bool
    var showsKeystrokes: Bool
    /// Seconds before the recording starts; nil for no countdown.
    var countdown: Int?
    var dimsOutside: Bool
    var hidesDesktopIcons: Bool
    var studioData: Bool

    /// The settings from Prefs. GIFs have no sound and no Studio data.
    static func current(for format: RecordingFormat) -> RecOptions {
        let isGIF = format == .gif
        // A microphone that's no longer connected falls back to the default one.
        let id = Prefs.microphoneID
        let microphoneID = !id.isEmpty && AVCaptureDevice(uniqueID: id) != nil ? id : nil
        return RecOptions(
            fps: Prefs.recordFPS,
            codec: Prefs.recordCodec,
            bitsPerPixel: Prefs.recordQuality.bitsPerPixel,
            maxHeight: Prefs.recordMaxResolution.maxHeight,
            showsCursor: Prefs.recordShowCursor,
            systemAudio: !isGIF && Prefs.recordSystemAudio,
            microphone: !isGIF && Prefs.recordMicrophone,
            microphoneID: microphoneID,
            audioChannels: Prefs.recordMonoAudio ? 1 : 2,
            camera: Prefs.recordCamera,
            highlightClicks: Prefs.recordHighlightClicks,
            showsKeystrokes: Prefs.recordShowKeystrokes,
            countdown: Prefs.recordCountdown ? Prefs.countdownSeconds : nil,
            dimsOutside: Prefs.recordDimOutside,
            hidesDesktopIcons: Prefs.recordHideDesktopIcons,
            studioData: !isGIF && Prefs.recordStudioData
        )
    }

    /// Overlays that are separate windows can't be part of a window recording (ScreenCaptureKit
    /// records that window alone), so they are left out. Returns whether anything was turned off.
    mutating func dropWindowOverlays() -> Bool {
        let hadAny = camera || highlightClicks || showsKeystrokes
        camera = false
        highlightClicks = false
        showsKeystrokes = false
        return hadAny
    }
}

/// The recorded area and the size of the video.
struct RecGeometry: Equatable {
    /// Area recordings: the area, snapped so both sides are a whole, even number of pixels.
    /// Nil for window recordings.
    var region: CaptureRegion?
    /// The area's size in points (for a window, its size when the recording starts).
    var areaSize: CGSize
    /// The video's size in pixels: the area's pixels, scaled down to the maximum resolution.
    var videoWidth: Int
    var videoHeight: Int

    /// Video pixels per point.
    var videoScale: Double {
        areaSize.width > 0 ? Double(videoWidth) / Double(areaSize.width) : 1
    }

    /// The smallest area worth recording, in pixels per side.
    static let minimumPixels: CGFloat = 16

    /// An area of a display `displaySize` points big with `scale` pixels per point. Nil when the
    /// area is off the display or too small.
    static func area(_ region: CaptureRegion, displaySize: CGSize, scale: CGFloat, maxHeight: Int?) -> RecGeometry? {
        guard scale > 0 else { return nil }
        let clipped = region.rect.standardized.intersection(CGRect(origin: .zero, size: displaySize))
        guard !clipped.isNull, clipped.width * scale >= minimumPixels, clipped.height * scale >= minimumPixels else { return nil }
        let even = RecMediaSettings.evenPixelRect(clipped, scale: scale)
        let video = RecMediaSettings.videoSize(
            pixels: CGSize(width: (even.width * scale).rounded(), height: (even.height * scale).rounded()),
            maxHeight: maxHeight
        )
        return RecGeometry(
            region: CaptureRegion(displayID: region.displayID, rect: even),
            areaSize: even.size, videoWidth: video.width, videoHeight: video.height
        )
    }

    /// A window `size` points big with `scale` pixels per point.
    static func window(size: CGSize, scale: CGFloat, maxHeight: Int?) -> RecGeometry? {
        guard scale > 0, size.width * scale >= minimumPixels, size.height * scale >= minimumPixels else { return nil }
        let video = RecMediaSettings.videoSize(
            pixels: CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded()),
            maxHeight: maxHeight
        )
        return RecGeometry(region: nil, areaSize: size, videoWidth: video.width, videoHeight: video.height)
    }
}

/// A running capture: `RecEngine` in the app, a stand-in in tests. Driven from the main thread;
/// its callbacks arrive on the main queue.
protocol RecCapturing: AnyObject {
    /// The recording's clock (video time, pauses removed).
    var timeline: RecTimeline { get }
    /// The video's size in pixels.
    var videoSize: CGSize { get }
    /// The first frame was written.
    var onFirstFrame: (() -> Void)? { get set }
    /// The capture stopped by itself.
    var onStreamError: ((Error) -> Void)? { get set }
    /// Microphone peak level, 0...1.
    var onMicrophoneLevel: ((Float) -> Void)? { get set }
    func pause()
    func resume()
    /// Stops and finishes the file.
    func finish(completion: @escaping (Result<RecWriter.Summary, Error>) -> Void)
    /// Stops and deletes the file.
    func cancel(completion: (() -> Void)?)
}

/// What to capture and how.
struct RecCaptureRequest {
    var target: RecTarget
    var geometry: RecGeometry
    var options: RecOptions
    /// Where the MP4 goes.
    var url: URL
    /// Facet's own windows that belong in the video: click highlights, keystrokes, the camera.
    var recordedWindows: [NSWindow]
}

/// Everything the module does to the rest of the app goes through these, so tests can run the
/// module without the screen, the menu bar or the history folder.
struct RecHooks {
    /// Starts capturing; calls back on the main queue.
    var startCapture: (RecCaptureRequest, @escaping (Result<RecCapturing, Error>) -> Void) -> Void = RecStreamStarter.start
    /// Hands a finished recording or GIF to the app (it moves the file into history).
    var deliver: (URL, CaptureKind, CGFloat) -> Void = { url, kind, scale in
        CapturePipeline.shared.handle(mediaAt: url, kind: kind, scale: scale)
    }
    var setIndicator: (RecordingIndicator?) -> Void = { MenuBarController.shared.setRecordingIndicator($0) }
    /// A short message for the user.
    var notify: (_ title: String, _ detail: String?, _ isError: Bool) -> Void = { title, detail, isError in
        if isError {
            Toast.error(title, detail: detail)
        } else {
            Toast.show(title, detail: detail, symbol: "info.circle.fill", duration: 3)
        }
    }
    var playStartSound: () -> Void = { Sounds.recordingStarted() }
    var playStopSound: () -> Void = { Sounds.recordingStopped() }
    /// Puts the recording's windows on screen. Tests build them but keep them off screen.
    var showsWindows = true
    /// Asks for camera, microphone and Accessibility permission. Tests skip the prompts.
    var asksPermissions = true
    /// How long to wait for the first frame before giving up.
    var firstFrameTimeout: TimeInterval = 8
}

/// One recording, from the moment its target is known until the file is handed off.
final class RecSession {
    let target: RecTarget
    let format: RecordingFormat
    var options: RecOptions
    var geometry: RecGeometry
    /// This recording's temporary folder (`Facet-Recording-<uuid>`).
    let directory: URL

    var chrome: RecChrome?
    var countdown: RecCountdown?
    var engine: RecCapturing?
    var events: RecEventRecorder?
    /// Counts capture starts, so a start that completes after a restart or cancel is dropped.
    var attempt = 0
    /// Holds a desktop-icon hide that must be released once.
    var holdsDesktopIcons = false
    var firstFrameTimeout: DispatchWorkItem?

    init(target: RecTarget, format: RecordingFormat, options: RecOptions, geometry: RecGeometry) {
        self.target = target
        self.format = format
        self.options = options
        self.geometry = geometry
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(RecSession.folderPrefix)\(UUID().uuidString)", isDirectory: true)
    }

    static let folderPrefix = "Facet-Recording-"

    /// The area in AppKit global coordinates (a window's current frame).
    var appKitArea: NSRect? {
        if let region = geometry.region { return region.appKitRect }
        return target.appKitRect
    }

    var screen: NSScreen? {
        geometry.region?.screen ?? target.screen
    }

    /// The URL of the next capture's file.
    func nextFileURL() -> URL {
        attempt += 1
        return directory.appendingPathComponent("Recording-\(attempt).mp4")
    }

    /// Removes the temporary folder and everything still in it.
    func removeFiles() {
        try? FileManager.default.removeItem(at: directory)
    }
}
