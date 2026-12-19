import AVFoundation
import ScreenCaptureKit

/// Captures with ScreenCaptureKit and feeds a `RecWriter`. Created and driven on the main thread;
/// samples are handled on the engine's own serial queue, which is the only place the writer is
/// touched. Callbacks arrive on the main queue.
final class RecEngine: NSObject, SCStreamOutput, SCStreamDelegate {
    let timeline: RecTimeline
    let settings: RecWriter.Settings
    /// The first frame was written: the recording really started.
    var onFirstFrame: (() -> Void)?
    /// The stream stopped by itself (display gone, window closed, sharing stopped from the menu bar).
    var onStreamError: ((Error) -> Void)?
    /// Microphone peak level, 0...1, about 20 times a second.
    var onMicrophoneLevel: ((Float) -> Void)?

    private let queue = DispatchQueue(label: "io.target1m.facet.recording.samples", qos: .userInteractive)
    private let writer: RecWriter
    private let metersMicrophone: Bool
    private var stream: SCStream?
    // Metering state, used on `queue` only.
    private var meterPeak: Float = 0
    private var meterLastPost: CFAbsoluteTime = 0

    init(settings: RecWriter.Settings) throws {
        let timeline = RecTimeline()
        self.timeline = timeline
        self.settings = settings
        writer = try RecWriter(settings: settings, timeline: timeline)
        metersMicrophone = settings.microphone
        super.init()
    }

    // MARK: Control (main thread)

    /// Starts the stream; `completion` runs on the main queue.
    func start(filter: SCContentFilter, configuration: SCStreamConfiguration, completion: @escaping (Error?) -> Void) {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if configuration.capturesAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            }
            if configuration.captureMicrophone {
                try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
            }
        } catch {
            completion(error)
            return
        }
        self.stream = stream
        stream.startCapture { error in
            DispatchQueue.main.async { completion(error) }
        }
    }

    func pause() { timeline.pause(at: RecClock.now) }

    func resume() { timeline.resume(at: RecClock.now) }

    /// Stops capturing and finishes the file; `completion` runs on the main queue.
    func finish(completion: @escaping (Result<RecWriter.Summary, Error>) -> Void) {
        let end = RecClock.now
        timeline.cut(at: end)
        stopStream { [queue, writer] in
            queue.async {
                writer.finish(endHost: end) { result in
                    DispatchQueue.main.async { completion(result) }
                }
            }
        }
    }

    /// Stops capturing and deletes the file; `completion` runs on the main queue.
    func cancel(completion: (() -> Void)? = nil) {
        timeline.cut(at: RecClock.now)
        stopStream { [queue, writer] in
            queue.async {
                writer.cancel()
                DispatchQueue.main.async { completion?() }
            }
        }
    }

    private func stopStream(then next: @escaping () -> Void) {
        guard let stream else {
            next()
            return
        }
        self.stream = nil
        // Never hang on a stream that doesn't answer.
        let once = RecFlag()
        stream.stopCapture { _ in
            if once.set() { next() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if once.set() { next() }
        }
    }

    // MARK: SCStreamOutput (sample queue)

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard Self.isNewFrame(sampleBuffer), let pixelBuffer = sampleBuffer.imageBuffer else { return }
            if writer.appendVideo(pixelBuffer, hostTime: sampleBuffer.presentationTimeStamp) {
                DispatchQueue.main.async { [weak self] in self?.onFirstFrame?() }
            }
        case .audio:
            writer.appendAudio(sampleBuffer, from: .system)
        case .microphone:
            if metersMicrophone { meter(sampleBuffer) }
            writer.appendAudio(sampleBuffer, from: .microphone)
        @unknown default:
            break
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.stream = nil
            self.onStreamError?(error)
        }
    }

    // MARK: Helpers

    /// Frames with new pixels. Idle, blank and suspended frames carry no new image. A `started`
    /// frame is the first picture after the stream starts, so it counts too: on a still screen it
    /// may be the only one for a while.
    private static func isNewFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete || status == .started
    }

    private func meter(_ sampleBuffer: CMSampleBuffer) {
        meterPeak = max(meterPeak, RecAudioLevel.peak(of: sampleBuffer))
        let now = CFAbsoluteTimeGetCurrent()
        guard now - meterLastPost >= 0.05 else { return }
        meterLastPost = now
        let level = RecAudioLevel.normalized(meterPeak)
        meterPeak = 0
        DispatchQueue.main.async { [weak self] in self?.onMicrophoneLevel?(level) }
    }
}

extension RecEngine: RecCapturing {
    var videoSize: CGSize { CGSize(width: settings.width, height: settings.height) }
}

extension RecEngine {
    func start(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            start(filter: filter, configuration: configuration) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func finish() async throws -> RecWriter.Summary {
        try await withCheckedThrowingContinuation { continuation in
            finish { continuation.resume(with: $0) }
        }
    }
}

/// Peak levels of linear PCM audio, for the microphone meter.
enum RecAudioLevel {
    /// The loudest sample in the buffer, 0...1.
    static func peak(of sampleBuffer: CMSampleBuffer) -> Float {
        guard let format = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM,
              let block = sampleBuffer.dataBuffer else { return 0 }
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bits = Int(asbd.mBitsPerChannel)
        let total = CMBlockBufferGetDataLength(block)
        var peak: Float = 0
        var offset = 0
        while offset < total {
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: offset, lengthAtOffsetOut: &length, totalLengthOut: nil, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
                  let pointer, length > 0 else { break }
            let raw = UnsafeRawPointer(pointer)
            switch (isFloat, bits) {
            case (true, 32):
                let samples = raw.assumingMemoryBound(to: Float.self)
                for index in 0..<(length / 4) { peak = max(peak, abs(samples[index])) }
            case (false, 16):
                let samples = raw.assumingMemoryBound(to: Int16.self)
                for index in 0..<(length / 2) { peak = max(peak, abs(Float(samples[index]) / 32_768)) }
            case (false, 32):
                let samples = raw.assumingMemoryBound(to: Int32.self)
                for index in 0..<(length / 4) { peak = max(peak, abs(Float(samples[index]) / 2_147_483_648)) }
            default:
                return 0
            }
            offset += length
        }
        return min(peak, 1)
    }

    /// A peak on a -50…0 dB scale, as 0...1.
    static func normalized(_ peak: Float) -> Float {
        let decibels = 20 * log10(max(peak, 0.000_01))
        return min(max((decibels + 50) / 50, 0), 1)
    }
}
