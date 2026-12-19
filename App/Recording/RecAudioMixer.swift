import AVFoundation

/// Copies samples from asset-reader outputs to asset-writer inputs, one background queue per
/// pair, then finishes the writer. Shared by the audio mix pass and the editor's MP4 export.
final class RecMediaPump {
    struct Pair {
        var output: AVAssetReaderOutput
        var input: AVAssetWriterInput
        /// For re-encoded video: one frame's duration. The last frame is then repeated so it lasts
        /// until the session end (an encoder gives the last frame one frame's time otherwise, which
        /// cuts a still ending short).
        var holdsLastFrame: CMTime?
    }

    /// The last sample read for a pair.
    private final class LastSample {
        var sample: CMSampleBuffer?
    }

    /// The presentation time of each sample read from `progressOutput`, on a background queue.
    var onProgress: ((CMTime) -> Void)?

    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let pairs: [Pair]
    private let progressOutput: AVAssetReaderOutput?
    private let cancelled = RecFlag()

    init(reader: AVAssetReader, writer: AVAssetWriter, pairs: [Pair], progressOutput: AVAssetReaderOutput? = nil) {
        self.reader = reader
        self.writer = writer
        self.pairs = pairs
        self.progressOutput = progressOutput
    }

    func cancel() { cancelled.set() }

    /// Reads everything and writes it between `sessionStart` and `sessionEnd` (source times).
    /// `completion` runs once, on a background queue: nil on success. A cancelled run removes
    /// nothing; the caller deletes the partial file.
    func run(sessionStart: CMTime, sessionEnd: CMTime?, completion: @escaping (Error?) -> Void) {
        guard reader.startReading() else {
            completion(reader.error ?? RecError.writerFailed("The video couldn't be read."))
            return
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            completion(writer.error ?? RecError.writerFailed("The new file couldn't be created."))
            return
        }
        writer.startSession(atSourceTime: sessionStart)

        let group = DispatchGroup()
        for (index, pair) in pairs.enumerated() {
            group.enter()
            let queue = DispatchQueue(label: "io.target1m.facet.recording.pump.\(index)", qos: .userInitiated)
            let done = RecFlag()
            let last = LastSample()
            let finishPair = {
                if done.set() {
                    pair.input.markAsFinished()
                    group.leave()
                }
            }
            pair.input.requestMediaDataWhenReady(on: queue) { [self] in
                guard !done.isSet else { return }
                while pair.input.isReadyForMoreMediaData {
                    if cancelled.isSet || reader.status != .reading {
                        finishPair()
                        return
                    }
                    guard let sample = pair.output.copyNextSampleBuffer() else {
                        if reader.status == .completed, let frame = pair.holdsLastFrame, let sessionEnd, let sample = last.sample {
                            let time = sample.presentationTimeStamp
                            let holdTime = sessionEnd - frame
                            if holdTime > time + CMTime(value: 1, timescale: 1000), let copy = sample.recShifted(by: holdTime - time) {
                                pair.input.append(copy)
                            }
                        }
                        last.sample = nil
                        finishPair()
                        return
                    }
                    if pair.holdsLastFrame != nil { last.sample = sample }
                    if pair.output === progressOutput { onProgress?(sample.presentationTimeStamp) }
                    if !pair.input.append(sample) {
                        finishPair()
                        return
                    }
                }
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) { [self] in
            if cancelled.isSet {
                reader.cancelReading()
                writer.cancelWriting()
                completion(RecError.cancelled)
            } else if reader.status == .failed {
                writer.cancelWriting()
                completion(reader.error ?? RecError.writerFailed("The video couldn't be read."))
            } else if writer.status != .writing {
                reader.cancelReading()
                completion(writer.error ?? RecError.writerFailed("The new file couldn't be written."))
            } else {
                if let sessionEnd { writer.endSession(atSourceTime: sessionEnd) }
                writer.finishWriting { [writer] in
                    completion(writer.status == .completed
                        ? nil
                        : (writer.error ?? RecError.writerFailed("The new file couldn't be finished.")))
                }
            }
        }
    }
}

/// After a recording with both system audio and the microphone: mixes the two AAC tracks into one
/// (so every player hears both), copying the video as is.
enum RecAudioMixer {
    /// Mixes all audio tracks of the MP4 at `url` into one AAC track with `channels` channels and
    /// replaces the file. Does nothing when there are fewer than two audio tracks.
    static func mixAudioTracks(at url: URL, channels: Int) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count >= 2 else { return }
        let video = try await asset.loadTracks(withMediaType: .video).first
        var videoFormat: CMFormatDescription?
        var transform = CGAffineTransform.identity
        if let video {
            videoFormat = try await video.load(.formatDescriptions).first
            transform = try await video.load(.preferredTransform)
        }
        let mixed = url.deletingLastPathComponent().appendingPathComponent("Mix-\(UUID().uuidString).mp4")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            mix(
                asset: asset, video: video, videoFormat: videoFormat, transform: transform,
                audioTracks: audioTracks, channels: channels, to: mixed
            ) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        do {
            // Swaps the files in one step, so a failure never loses the recording.
            _ = try FileManager.default.replaceItemAt(url, withItemAt: mixed)
        } catch {
            try? FileManager.default.removeItem(at: mixed)
            throw error
        }
    }

    private static func mix(
        asset: AVAsset, video: AVAssetTrack?, videoFormat: CMFormatDescription?, transform: CGAffineTransform,
        audioTracks: [AVAssetTrack], channels: Int, to destination: URL,
        completion: @escaping (Error?) -> Void
    ) {
        do {
            let reader = try AVAssetReader(asset: asset)
            let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            var pairs: [RecMediaPump.Pair] = []

            if let video {
                let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
                output.alwaysCopiesSampleData = false
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
                input.transform = transform
                guard reader.canAdd(output), writer.canAdd(input) else {
                    throw RecError.writerFailed("The video couldn't be copied.")
                }
                reader.add(output)
                writer.add(input)
                pairs.append(.init(output: output, input: input))
            }

            let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: RecMediaSettings.pcm(channels: channels))
            audioOutput.alwaysCopiesSampleData = false
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: RecMediaSettings.aac(channels: channels))
            guard reader.canAdd(audioOutput), writer.canAdd(audioInput) else {
                throw RecError.writerFailed("The audio couldn't be mixed.")
            }
            reader.add(audioOutput)
            writer.add(audioInput)
            pairs.append(.init(output: audioOutput, input: audioInput))

            let pump = RecMediaPump(reader: reader, writer: writer, pairs: pairs)
            pump.run(sessionStart: .zero, sessionEnd: nil) { error in
                if error != nil { try? FileManager.default.removeItem(at: destination) }
                completion(error)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            completion(error)
        }
    }
}
