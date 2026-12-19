import AVFoundation
import CoreMedia

/// Writes a recording to an MP4: H.264 or HEVC video and up to two AAC tracks (system audio and
/// microphone; `RecAudioMixer` merges them afterwards). All times come from a `RecTimeline`, so
/// paused stretches leave no gap. Create it anywhere; call everything else on one serial queue.
final class RecWriter {
    struct Settings {
        var url: URL
        var width: Int
        var height: Int
        var fps: Int
        var codec: VideoCodec
        var bitsPerPixel: Double
        var systemAudio: Bool
        var microphone: Bool
        /// 1 for mono, 2 for stereo.
        var audioChannels: Int
    }

    enum AudioSource: Hashable {
        case system
        case microphone
    }

    struct Summary {
        var url: URL
        /// Seconds.
        var duration: Double
        var frameCount: Int
        var droppedFrames: Int
        /// Audio tracks that got sound (an input that got nothing leaves no track).
        var audioTrackCount: Int
    }

    let settings: Settings
    let timeline: RecTimeline
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var audioInputs: [AudioSource: AVAssetWriterInput] = [:]
    /// Where each audio track's written sound ends, in video time.
    private var audioEnds: [AudioSource: CMTime] = [:]
    private var lastVideoTime = CMTime.invalid
    /// Kept to repeat the last picture up to the stop when the screen stopped changing.
    private var lastPixelBuffer: CVPixelBuffer?
    private var frameCount = 0
    private var droppedFrames = 0
    private var isClosed = false

    init(settings: Settings, timeline: RecTimeline) throws {
        self.settings = settings
        self.timeline = timeline
        try? FileManager.default.removeItem(at: settings.url)
        writer = try AVAssetWriter(outputURL: settings.url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: RecMediaSettings.video(
                width: settings.width, height: settings.height, fps: settings.fps,
                codec: settings.codec, bitsPerPixel: settings.bitsPerPixel
            )
        )
        videoInput.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(videoInput) else {
            throw RecError.writerFailed("Facet can't encode a \(settings.width) × \(settings.height) video.")
        }
        writer.add(videoInput)

        var sources: [AudioSource] = []
        if settings.systemAudio { sources.append(.system) }
        if settings.microphone { sources.append(.microphone) }
        for source in sources {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: RecMediaSettings.aac(channels: settings.audioChannels))
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audioInputs[source] = input
            }
        }

        guard writer.startWriting() else {
            throw writer.error ?? RecError.writerFailed("Facet couldn't create the video file.")
        }
        writer.startSession(atSourceTime: .zero)
    }

    var hasFrames: Bool { frameCount > 0 }

    /// Appends a screen frame stamped with capture time `host`. Returns true when this frame
    /// started the recording.
    @discardableResult
    func appendVideo(_ pixelBuffer: CVPixelBuffer, hostTime host: CMTime) -> Bool {
        guard !isClosed, writer.status == .writing else { return false }
        var isFirst = false
        if !timeline.hasStarted {
            guard timeline.start(at: host) else { return false }
            isFirst = true
        }
        guard let time = timeline.mediaTime(at: host) else { return false }
        if lastVideoTime.isValid, time <= lastVideoTime { return false }
        guard videoInput.isReadyForMoreMediaData else {
            droppedFrames += 1
            return isFirst
        }
        if adaptor.append(pixelBuffer, withPresentationTime: time) {
            lastVideoTime = time
            lastPixelBuffer = pixelBuffer
            frameCount += 1
        }
        return isFirst
    }

    /// Appends linear PCM audio stamped with capture time. Dropped before the first video frame,
    /// while paused, after the stop, and where it would overlap sound already written.
    func appendAudio(_ sampleBuffer: CMSampleBuffer, from source: AudioSource) {
        guard !isClosed, frameCount > 0, writer.status == .writing, let input = audioInputs[source] else { return }
        let host = sampleBuffer.presentationTimeStamp
        guard host.isValid, let time = timeline.mediaTime(at: host) else { return }
        if let end = audioEnds[source], time < end - CMTime(value: 1, timescale: 1000) { return }
        guard input.isReadyForMoreMediaData, let shifted = sampleBuffer.recShifted(by: time - host) else { return }
        if input.append(shifted) {
            let duration = sampleBuffer.duration
            audioEnds[source] = time + (duration.isValid ? duration : .zero)
        }
    }

    /// Ends the video at the stop (capture time `endHost`) and closes the file.
    func finish(endHost: CMTime, completion: @escaping (Result<Summary, Error>) -> Void) {
        guard !isClosed else {
            completion(.failure(RecError.nothingRecorded))
            return
        }
        isClosed = true
        guard frameCount > 0 else {
            discardFile()
            completion(.failure(RecError.nothingRecorded))
            return
        }
        guard writer.status == .writing else {
            let error = writer.error ?? RecError.writerFailed("The video file couldn't be written.")
            discardFile()
            completion(.failure(error))
            return
        }

        let frame = CMTime(value: 1, timescale: CMTimeScale(max(1, settings.fps)))
        let normalEnd = lastVideoTime + frame
        var end = timeline.clampedMediaTime(at: endHost)
        if end <= normalEnd + CMTime(value: 5, timescale: 1000) {
            // The stop came about a frame after the last one: end there. (A repeat this close
            // would collide with the last frame in the file's time scale.)
            end = max(end, normalEnd)
        } else if let last = lastPixelBuffer, videoInput.isReadyForMoreMediaData {
            // A still screen sends no new frames: show the last picture until the stop.
            adaptor.append(last, withPresentationTime: end - frame)
        }
        lastPixelBuffer = nil
        videoInput.markAsFinished()
        audioInputs.values.forEach { $0.markAsFinished() }
        writer.endSession(atSourceTime: end)

        let summary = Summary(
            url: settings.url, duration: end.seconds, frameCount: frameCount,
            droppedFrames: droppedFrames, audioTrackCount: audioEnds.count
        )
        let writer = self.writer
        writer.finishWriting {
            if writer.status == .completed {
                completion(.success(summary))
            } else {
                completion(.failure(writer.error ?? RecError.writerFailed("The video file couldn't be finished.")))
            }
        }
    }

    /// Stops writing and deletes the file.
    func cancel() {
        guard !isClosed else { return }
        isClosed = true
        discardFile()
    }

    private func discardFile() {
        lastPixelBuffer = nil
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: settings.url)
    }
}
