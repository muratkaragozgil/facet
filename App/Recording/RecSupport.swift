import AppKit
import AVFoundation

// Shared pieces of the recording module: errors, the capture clock, formatting, encoder settings
// and the panel class every recording overlay uses.

/// What can go wrong while recording or exporting, in words for the user.
enum RecError: LocalizedError {
    case nothingRecorded
    case noVideoTrack
    case writerFailed(String)
    case areaTooSmall
    case noFrames
    case cancelled

    var errorDescription: String? {
        switch self {
        case .nothingRecorded: return "Nothing was recorded."
        case .noVideoTrack: return "The file has no video."
        case .writerFailed(let reason): return reason
        case .areaTooSmall: return "The area is too small to record."
        case .noFrames: return "No video arrived. If you're recording a window, make sure it isn't minimized."
        case .cancelled: return "Cancelled."
        }
    }
}

/// A thread-safe flag, for cancellation and once-only callbacks.
final class RecFlag {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    /// Sets the flag. Returns true only the first time.
    @discardableResult
    func set() -> Bool {
        lock.withLock {
            defer { value = true }
            return !value
        }
    }
}

/// The host clock ScreenCaptureKit stamps its samples with.
enum RecClock {
    static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    /// When an input event happened, on the same clock.
    static func time(of event: NSEvent) -> CMTime {
        let age = max(0, ProcessInfo.processInfo.systemUptime - event.timestamp)
        return now - CMTime(seconds: age, preferredTimescale: 1_000_000_000)
    }

    /// Where an input event happened, in AppKit global coordinates.
    static func location(of event: NSEvent) -> NSPoint {
        if let cgEvent = event.cgEvent { return Coordinates.appKitPoint(fromCG: cgEvent.location) }
        return NSEvent.mouseLocation
    }
}

enum RecFormat {
    /// "0:42", "12:05" or "1:02:05".
    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// "0:05.3": minutes, seconds and tenths.
    static func precise(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds.isFinite ? seconds : 0) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, (tenths % 600) / 10, tenths % 10)
    }
}

/// Encoder settings shared by the recorder, the audio mix pass and the editor's export.
enum RecMediaSettings {
    /// H.264 or HEVC at about `bitsPerPixel` per pixel per frame, tagged as Rec. 709 (what the
    /// recorder asks ScreenCaptureKit to deliver). With `scales`, the writer resizes frames of
    /// another size to fit.
    static func video(width: Int, height: Int, fps: Int, codec: VideoCodec, bitsPerPixel: Double, scales: Bool = false) -> [String: Any] {
        let rate = max(1, fps)
        let bitrate = max(400_000, Int(bitsPerPixel * Double(width) * Double(height) * Double(rate)))
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: rate,
            AVVideoMaxKeyFrameIntervalKey: rate * 2,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        var settings: [String: Any] = [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ]
        if scales { settings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspect }
        return settings
    }

    /// AAC at 48 kHz. The writer converts any linear PCM it gets (rate and channel count).
    static func aac(channels: Int) -> [String: Any] {
        let count = min(max(channels, 1), 2)
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: count,
            AVEncoderBitRateKey: count == 1 ? 96_000 : 160_000,
        ]
    }

    /// Interleaved 32-bit float PCM at 48 kHz, for reading audio to re-encode.
    static func pcm(channels: Int) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: min(max(channels, 1), 2),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
    }

    /// `pixels` scaled down to at most `maxHeight` pixels tall (keeping the aspect ratio), with
    /// even sides as the encoders want.
    static func videoSize(pixels: CGSize, maxHeight: Int?) -> (width: Int, height: Int) {
        var size = pixels
        if let maxHeight, size.height > CGFloat(maxHeight), size.height > 0 {
            size = CGSize(width: size.width * CGFloat(maxHeight) / size.height, height: CGFloat(maxHeight))
        }
        func even(_ value: CGFloat) -> Int { max(2, Int(value.rounded()) & ~1) }
        return (even(size.width), even(size.height))
    }

    /// `rect` (display points, top-left origin) snapped to whole pixels, then trimmed by at most one
    /// pixel on the right and bottom so both sides are an even number of pixels. Recording it then
    /// needs no scaling, which keeps text sharp.
    static func evenPixelRect(_ rect: CGRect, scale: CGFloat) -> CGRect {
        guard scale > 0 else { return rect }
        let minX = (rect.minX * scale).rounded(), minY = (rect.minY * scale).rounded()
        var width = (rect.maxX * scale).rounded() - minX
        var height = (rect.maxY * scale).rounded() - minY
        if Int(width) % 2 != 0 { width -= 1 }
        if Int(height) % 2 != 0 { height -= 1 }
        return CGRect(x: minX / scale, y: minY / scale, width: max(2, width) / scale, height: max(2, height) / scale)
    }

    /// The size a video track shows at, after its rotation.
    static func displaySize(natural: CGSize, transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        return CGSize(width: abs(rect.width).rounded(), height: abs(rect.height).rounded())
    }
}

/// The brand violet, used sparingly.
enum RecStyle {
    static let accent = NSColor(srgbRed: 0x7C / 255.0, green: 0x3A / 255.0, blue: 0xED / 255.0, alpha: 1)
}

extension NSWindow.Level {
    /// The outline and the dimming around the recorded area.
    static let recFrame = NSWindow.Level.statusBar
    /// The camera bubble, above the dimming.
    static let recCamera = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    /// The control bar.
    static let recControls = NSWindow.Level.popUpMenu
    /// The countdown.
    static let recCountdown = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    /// Click highlights and keystrokes, above everything they decorate.
    static let recOverlay = NSWindow.Level.screenSaver
}

/// A borderless, transparent, non-activating panel: every window the recorder shows is one.
final class RecPanel: NSPanel {
    /// Whether the panel takes keyboard focus (without activating Facet).
    var acceptsKeyFocus = false
    /// Key presses while the panel has focus; return true when handled.
    var onKeyDown: ((NSEvent) -> Bool)?

    init(contentRect: NSRect, level: NSWindow.Level, passesMouse: Bool) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = passesMouse
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(contentRect, display: false)
    }

    override var canBecomeKey: Bool { acceptsKeyFocus }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }
}

extension CMSampleBuffer {
    /// A copy with every timestamp moved by `offset`.
    func recShifted(by offset: CMTime) -> CMSampleBuffer? {
        guard let timings = try? sampleTimingInfos() else { return nil }
        let shifted = timings.map { timing -> CMSampleTimingInfo in
            var copy = timing
            if copy.presentationTimeStamp.isValid { copy.presentationTimeStamp = copy.presentationTimeStamp + offset }
            if copy.decodeTimeStamp.isValid { copy.decodeTimeStamp = copy.decodeTimeStamp + offset }
            return copy
        }
        return try? CMSampleBuffer(copying: self, withNewTiming: shifted)
    }
}
