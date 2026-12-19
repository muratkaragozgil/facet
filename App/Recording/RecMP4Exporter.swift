import AVFoundation

/// Re-encodes a video for the editor: trimmed, scaled down to a maximum height, at a chosen
/// quality, with or without sound. Rotation metadata is kept as it is.
final class RecMP4Exporter {
    struct Options {
        /// The part to keep; all of it when nil.
        var timeRange: CMTimeRange?
        /// Tallest the video may be, in pixels; nil keeps the size.
        var maxHeight: Int?
        var quality: VideoQuality
        var codec: VideoCodec
        var includesAudio: Bool
    }

    struct Output {
        var url: URL
        /// Size as shown (after rotation).
        var pixelWidth: Int
        var pixelHeight: Int
        var duration: Double
    }

    let sourceURL: URL
    let destinationURL: URL
    let options: Options
    private let lock = NSLock()
    private var pump: RecMediaPump?
    private var isCancelled = false

    init(sourceURL: URL, destinationURL: URL, options: Options) {
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.options = options
    }

    func cancel() {
        let current: RecMediaPump? = lock.withLock {
            isCancelled = true
            return pump
        }
        current?.cancel()
    }

    /// Exports the video. `progress` (0...1) is called on the main queue.
    func export(progress: ((Double) -> Void)? = nil) async throws -> Output {
        let asset = AVURLAsset(url: sourceURL)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw RecError.noVideoTrack }
        let audio = options.includesAudio ? try await asset.loadTracks(withMediaType: .audio) : []
        let (naturalSize, transform, frameRate) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        var channels = 1
        for track in audio {
            for format in try await track.load(.formatDescriptions) {
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                    channels = max(channels, Int(asbd.mChannelsPerFrame))
                }
            }
        }
        let duration = try await asset.load(.duration)
        let whole = CMTimeRange(start: .zero, duration: duration)
        let range = options.timeRange.map { $0.intersection(whole) } ?? whole
        guard range.duration.seconds > 0 else { throw RecError.nothingRecorded }

        return try await withCheckedThrowingContinuation { continuation in
            run(
                asset: asset, video: video, audio: audio, naturalSize: naturalSize, transform: transform,
                frameRate: frameRate, channels: min(channels, 2), range: range, progress: progress
            ) { continuation.resume(with: $0) }
        }
    }

    private func run(
        asset: AVAsset, video: AVAssetTrack, audio: [AVAssetTrack], naturalSize: CGSize, transform: CGAffineTransform,
        frameRate: Float, channels: Int, range: CMTimeRange, progress: ((Double) -> Void)?,
        completion: @escaping (Result<Output, Error>) -> Void
    ) {
        do {
            // Scale by the height the video shows at; the stored frames keep their orientation.
            let shown = RecMediaSettings.displaySize(natural: naturalSize, transform: transform)
            var factor: CGFloat = 1
            if let maxHeight = options.maxHeight, shown.height > CGFloat(maxHeight) {
                factor = CGFloat(maxHeight) / shown.height
            }
            let size = RecMediaSettings.videoSize(
                pixels: CGSize(width: naturalSize.width * factor, height: naturalSize.height * factor), maxHeight: nil
            )
            // Bits per pixel per frame at the video's average frame rate (recordings vary).
            let fps = Int(max(15, min(Double(frameRate), 120)).rounded())

            try? FileManager.default.removeItem(at: destinationURL)
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = range
            let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true

            let videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            videoOutput.alwaysCopiesSampleData = false
            let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: RecMediaSettings.video(
                width: size.width, height: size.height, fps: fps, codec: options.codec,
                bitsPerPixel: options.quality.bitsPerPixel, scales: true
            ))
            videoInput.transform = transform
            guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else {
                throw RecError.writerFailed("The video couldn't be re-encoded.")
            }
            reader.add(videoOutput)
            writer.add(videoInput)
            var pairs = [RecMediaPump.Pair(
                output: videoOutput, input: videoInput,
                holdsLastFrame: CMTime(value: 1, timescale: CMTimeScale(fps))
            )]

            if !audio.isEmpty {
                let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: RecMediaSettings.pcm(channels: channels))
                audioOutput.alwaysCopiesSampleData = false
                let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: RecMediaSettings.aac(channels: channels))
                if reader.canAdd(audioOutput), writer.canAdd(audioInput) {
                    reader.add(audioOutput)
                    writer.add(audioInput)
                    pairs.append(.init(output: audioOutput, input: audioInput))
                }
            }

            let pump = RecMediaPump(reader: reader, writer: writer, pairs: pairs, progressOutput: videoOutput)
            let total = range.duration.seconds
            var lastReport = -1.0
            pump.onProgress = { time in
                let fraction = min(1, max(0, (time.seconds - range.start.seconds) / total))
                guard let progress, fraction - lastReport >= 0.01 else { return }
                lastReport = fraction
                DispatchQueue.main.async { progress(fraction) }
            }
            let shouldRun: Bool = lock.withLock {
                guard !isCancelled else { return false }
                self.pump = pump
                return true
            }
            guard shouldRun else { throw RecError.cancelled }

            // A quarter turn shows the stored frames sideways.
            let quarterTurn = abs(transform.b) > 0.5
            let output = Output(
                url: destinationURL,
                pixelWidth: quarterTurn ? size.height : size.width,
                pixelHeight: quarterTurn ? size.width : size.height,
                duration: total
            )
            pump.run(sessionStart: range.start, sessionEnd: range.end) { [destinationURL] error in
                if let error {
                    try? FileManager.default.removeItem(at: destinationURL)
                    completion(.failure(error))
                } else {
                    if let progress { DispatchQueue.main.async { progress(1) } }
                    completion(.success(output))
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            completion(.failure(error))
        }
    }
}

extension RecordingEventLog {
    /// The events inside `range` of the video, timed from its start, for a copy of the video that
    /// has `videoScale` pixels per point.
    func recTrimmed(to range: CMTimeRange?, videoScale: Double) -> RecordingEventLog {
        var log = self
        log.scale = videoScale
        guard let range else { return log }
        let start = range.start.seconds
        let end = range.end.seconds
        func inside(_ t: Double) -> Bool { t >= start - 0.000_1 && t <= end + 0.000_1 }
        var cursor = self.cursor.filter { inside($0.t) }.map { sample -> CursorSample in
            var copy = sample
            copy.t = max(0, sample.t - start)
            return copy
        }
        // Where the cursor was when the kept part begins.
        if let before = self.cursor.last(where: { $0.t < start }), cursor.first.map({ $0.t > 0 }) ?? true {
            cursor.insert(CursorSample(t: 0, x: before.x, y: before.y), at: 0)
        }
        log.cursor = cursor
        log.clicks = clicks.filter { inside($0.t) }.map { click -> Click in
            var copy = click
            copy.t = max(0, click.t - start)
            return copy
        }
        log.keys = keys.filter { inside($0.t) }.map { key -> Key in
            var copy = key
            copy.t = max(0, key.t - start)
            return copy
        }
        return log
    }
}
