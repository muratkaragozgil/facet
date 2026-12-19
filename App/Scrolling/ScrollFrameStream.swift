import CoreMedia
import ScreenCaptureKit

/// Frames of one area of a display, about 12 a second, from ScreenCaptureKit: 32-bit BGRA at the
/// display's full resolution, without the pointer. The filter comes from
/// `ScreenCaptureService.displayFilter`, which leaves out Facet's own windows, so the session's
/// border and HUD never show up in the frames.
final class ScrollFrameStream: NSObject, SCStreamOutput, SCStreamDelegate {
    static let framesPerSecond: Int32 = 12

    private let queue: DispatchQueue
    private let onSample: (CMSampleBuffer) -> Void
    private let onStop: (Error) -> Void
    private var stream: SCStream?
    private var isStopped = false

    /// `onSample` is called on `queue` for every sample buffer; `onStop` on the main queue when
    /// the stream ends by itself (the display went away, or the user stopped it from the menu bar).
    init(queue: DispatchQueue, onSample: @escaping (CMSampleBuffer) -> Void, onStop: @escaping (Error) -> Void) {
        self.queue = queue
        self.onSample = onSample
        self.onStop = onStop
    }

    /// Starts capturing `rect` (display-local points, origin top-left) of a display. Returns the
    /// display's pixels per point. Call from the main actor.
    @MainActor
    func start(displayID: CGDirectDisplayID, rect: CGRect) async throws -> CGFloat {
        let (filter, display) = try await ScreenCaptureService.shared.displayFilter(displayID: displayID)
        let scale = CGFloat(filter.pointPixelScale)
        let area = rect.intersection(CGRect(origin: .zero, size: display.frame.size))
        guard area.width >= 1, area.height >= 1 else { throw CaptureError.failed("The area is outside the display.") }

        let config = SCStreamConfiguration()
        config.sourceRect = area
        config.width = max(1, Int((area.width * scale).rounded()))
        config.height = max(1, Int((area.height * scale).rounded()))
        config.minimumFrameInterval = CMTime(value: 1, timescale: Self.framesPerSecond)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.captureResolution = .best
        config.queueDepth = 5

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        guard !isStopped else { throw CancellationError() }
        self.stream = stream
        try await stream.startCapture()
        if isStopped {
            // Stopped while starting: the stop may have come too early to take, so stop again.
            try? await stream.stopCapture()
            throw CancellationError()
        }
        return scale
    }

    /// Stops the stream; no more samples arrive once it has stopped. Safe to call more than once,
    /// and while `start` is still running.
    func stop() {
        isStopped = true
        guard let stream else { return }
        self.stream = nil
        stream.stopCapture { _ in }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        onSample(sampleBuffer)
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.isStopped = true
            self.stream = nil
            self.onStop(error)
        }
    }
}
