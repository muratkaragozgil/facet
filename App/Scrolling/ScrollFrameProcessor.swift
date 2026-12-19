import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Feeds captured frames to a `ScrollStitcher` on its own serial queue and reports what happened
/// to the main queue: the latest result, the size so far and, a few times a second, a new preview.
///
/// Everything but `init`, `finish` and `cancel` runs on `queue`; the stream delivers its sample
/// buffers there directly, so frames are handled one at a time and in order. When stitching falls
/// behind, ScreenCaptureKit drops frames instead of queueing them.
final class ScrollFrameProcessor {
    /// What the session shows after a frame.
    struct Status {
        /// Frames with pixels so far.
        var frames = 0
        /// What the last frame did; nil for a status sent only to deliver a preview.
        var result: ScrollStitcher.FrameResult?
        /// Nil until the first confident movement.
        var axis: ScrollStitcher.Axis?
        var hasMoved = false
        /// The last few frames changed but couldn't be matched (scrolled too fast).
        var isLost = false
        var isLimitReached = false
        /// Size of the stitched image so far, in pixels.
        var pixelWidth = 0
        var pixelHeight = 0
        /// Pixels of one frame along the scroll axis (vertical until the axis is known).
        var frameLength = 0
        /// A new preview, when one was drawn for this status.
        var preview: CGImage?
    }

    let queue: DispatchQueue
    private let options: ScrollStitcher.Options
    private let previewWidth: Int
    private let previewHeight: Int
    private let onStatus: (Status) -> Void

    // Queue only.
    private var stitcher: ScrollStitcher?
    private var isClosed = false
    private var frames = 0
    private var lastResult: ScrollStitcher.FrameResult?
    private var previewDirty = false
    private var previewScheduled = false
    private var lastPreviewTime: CFAbsoluteTime = 0

    /// Shortest time between two previews.
    static let previewInterval: CFTimeInterval = 0.12

    /// `previewWidth` × `previewHeight`: the largest preview in pixels. `onStatus` is called on
    /// the main queue.
    init(options: ScrollStitcher.Options, previewWidth: Int, previewHeight: Int, onStatus: @escaping (Status) -> Void) {
        self.options = options
        self.previewWidth = max(1, previewWidth)
        self.previewHeight = max(1, previewHeight)
        self.onStatus = onStatus
        queue = DispatchQueue(label: "io.target1m.facet.scrolling.frames", qos: .userInitiated)
    }

    // MARK: Frames (on `queue`)

    /// One sample buffer from the stream. Only complete frames carry new pixels; idle ones mean
    /// nothing changed and are skipped.
    func process(sampleBuffer: CMSampleBuffer) {
        guard !isClosed, CMSampleBufferIsValid(sampleBuffer) else { return }
        if let status = Self.frameStatus(of: sampleBuffer), status != .complete { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        process(pixelBuffer: pixelBuffer)
    }

    /// One frame as a 32-bit BGRA pixel buffer.
    func process(pixelBuffer: CVPixelBuffer) {
        guard !isClosed, let frame = Self.frame(from: pixelBuffer) else { return }
        if stitcher == nil {
            stitcher = ScrollStitcher(
                width: frame.width, height: frame.height, options: options,
                colorSpace: Self.colorSpace(of: pixelBuffer)
            )
        }
        add(frame)
    }

    private func add(_ frame: ScrollStitcher.Frame) {
        guard let stitcher else { return }
        let result = stitcher.add(frame)
        frames += 1
        lastResult = result
        switch result {
        case .started, .moved:
            previewDirty = true
        case .unchanged:
            // Before any movement the preview is the latest frame, which may have changed in place.
            if !stitcher.hasMoved { previewDirty = true }
        case .unmatched, .limitReached, .rejected:
            break
        }
        var status = makeStatus(result: result)
        if previewDirty {
            let wait = Self.previewInterval - (CFAbsoluteTimeGetCurrent() - lastPreviewTime)
            if wait <= 0 {
                status.preview = renderPreview()
            } else if !previewScheduled {
                previewScheduled = true
                queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.flushPreview() }
            }
        }
        publish(status)
    }

    private func flushPreview() {
        previewScheduled = false
        guard !isClosed, previewDirty, let preview = renderPreview() else { return }
        var status = makeStatus(result: nil)
        status.preview = preview
        publish(status)
    }

    private func renderPreview() -> CGImage? {
        previewDirty = false
        lastPreviewTime = CFAbsoluteTimeGetCurrent()
        return stitcher?.makePreview(maxWidth: previewWidth, maxHeight: previewHeight)
    }

    private func makeStatus(result: ScrollStitcher.FrameResult?) -> Status {
        var status = Status()
        status.frames = frames
        status.result = result
        guard let stitcher else { return status }
        status.axis = stitcher.axis
        status.hasMoved = stitcher.hasMoved
        status.isLost = stitcher.isLost
        status.isLimitReached = stitcher.isLimitReached
        let size = stitcher.resultSize
        status.pixelWidth = size.width
        status.pixelHeight = size.height
        status.frameLength = stitcher.axis == .horizontal ? stitcher.width : stitcher.height
        return status
    }

    private func publish(_ status: Status) {
        let handler = onStatus
        DispatchQueue.main.async { handler(status) }
    }

    // MARK: Ending (from any queue)

    /// Stops taking frames and stitches the result. `completion` gets the image (nil when no frame
    /// ever arrived) and the final status, on the main queue.
    func finish(completion: @escaping (CGImage?, Status) -> Void) {
        queue.async { [self] in
            isClosed = true
            let status = makeStatus(result: lastResult)
            let image = stitcher?.finish()
            stitcher = nil
            DispatchQueue.main.async { completion(image, status) }
        }
    }

    /// Stops taking frames and drops everything.
    func cancel() {
        queue.async { [self] in
            isClosed = true
            stitcher = nil
        }
    }

    // MARK: Helpers

    /// ScreenCaptureKit's status of a frame, from the sample buffer's attachments.
    static func frameStatus(of sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int else { return nil }
        return SCFrameStatus(rawValue: raw)
    }

    /// Copies a BGRA pixel buffer into a stitcher frame (the buffer goes back to the stream at once).
    static func frame(from pixelBuffer: CVPixelBuffer) -> ScrollStitcher.Frame? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              !CVPixelBufferIsPlanar(pixelBuffer) else { return nil }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        return ScrollStitcher.Frame(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer),
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            copying: UnsafeRawPointer(base)
        )
    }

    /// The color space the frame's pixels are in, from its attachments; nil means sRGB.
    static func colorSpace(of pixelBuffer: CVPixelBuffer) -> CGColorSpace? {
        guard let attachments = CVBufferCopyAttachments(pixelBuffer, .shouldPropagate) else { return nil }
        return CVImageBufferCreateColorSpaceFromAttachments(attachments)?.takeRetainedValue()
    }
}
