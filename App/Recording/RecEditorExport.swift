import AVFoundation

/// What the video editor makes from a video.
struct RecEditorSettings: Equatable {
    var format: RecordingFormat = .video
    /// The part to keep, in seconds of the source.
    var start: Double = 0
    var end: Double = 0
    /// MP4: tallest the video may be in pixels; nil keeps its size.
    var maxHeight: Int?
    var quality: VideoQuality = .high
    /// The user picked a quality. An MP4 with nothing else changed is then re-encoded; without
    /// it, it is copied as it is.
    var qualityChanged = false
    var muted = false
    var gifFPS: Int = 15
    /// GIF: widest it may be in pixels; nil keeps the video's width.
    var gifMaxWidth: Int?
}

/// Facts about the video the editor opened.
struct RecEditorSource {
    var url: URL
    /// Seconds.
    var duration: Double
    /// Size as shown (after rotation), in pixels.
    var pixelSize: CGSize
    var hasAudio: Bool
    /// Pixels per point (the capture's, or the Studio log's; 1 for other videos).
    var scale: CGFloat
    /// The Studio data recorded with it, if any.
    var eventLog: RecordingEventLog?

    /// Reads a video file. Throws when it has no video track.
    static func load(_ url: URL, item: CaptureItem?) async throws -> RecEditorSource {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw RecError.noVideoTrack }
        let (natural, transform) = try await video.load(.naturalSize, .preferredTransform)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let duration = try await asset.load(.duration).seconds
        let log = RecordingEventLog.load(forVideo: url)
        let scale = item.map { CGFloat($0.scale) } ?? log.map { CGFloat($0.scale) } ?? 1
        return RecEditorSource(
            url: url, duration: duration.isFinite ? duration : 0,
            pixelSize: RecMediaSettings.displaySize(natural: natural, transform: transform),
            hasAudio: !audio.isEmpty, scale: max(scale, 0.1), eventLog: log
        )
    }
}

extension RecEditorSettings {
    /// Whether `start`…`end` leaves anything out of a `duration`-second video.
    func isTrimmed(duration: Double) -> Bool {
        start > 0.001 || end < duration - 0.001
    }

    /// The kept range; nil when it is the whole video.
    func timeRange(duration: Double) -> CMTimeRange? {
        guard isTrimmed(duration: duration) else { return nil }
        let start = CMTime(seconds: max(0, self.start), preferredTimescale: 600)
        let end = CMTime(seconds: min(duration, self.end), preferredTimescale: 600)
        return CMTimeRange(start: start, end: max(end, start))
    }

    /// The size the result will have, in pixels.
    func outputSize(for source: RecEditorSource) -> CGSize {
        let size = source.pixelSize
        guard size.width > 0, size.height > 0 else { return size }
        switch format {
        case .video:
            guard let maxHeight, size.height > CGFloat(maxHeight) else { return size }
            let scaled = RecMediaSettings.videoSize(
                pixels: CGSize(width: size.width * CGFloat(maxHeight) / size.height, height: CGFloat(maxHeight)),
                maxHeight: nil
            )
            return CGSize(width: scaled.width, height: scaled.height)
        case .gif:
            guard let gifMaxWidth, size.width > CGFloat(gifMaxWidth) else { return size }
            let factor = CGFloat(gifMaxWidth) / size.width
            return CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
        }
    }

    /// An MP4 with nothing to change: copy the file instead of re-encoding it.
    func isPassthrough(for source: RecEditorSource) -> Bool {
        format == .video && !isTrimmed(duration: source.duration) && !qualityChanged
            && (!muted || !source.hasAudio) && outputSize(for: source) == source.pixelSize
    }
}

/// One export from the editor: copies, re-encodes (`RecMP4Exporter`) or converts to GIF
/// (`RecGIFConverter`) into a temporary folder, then moves the result where it was asked for.
final class RecEditorExportJob {
    static let folderPrefix = "Facet-VideoEdit-"

    struct Output {
        var url: URL
        var kind: CaptureKind
        var pixelWidth: Int
        var pixelHeight: Int
        var duration: Double
        /// Pixels per point of the result.
        var scale: CGFloat
    }

    let source: RecEditorSource
    let settings: RecEditorSettings
    /// Write the Studio log (trimmed to match) next to a new MP4.
    let writesStudioData: Bool
    /// The job's temporary folder; `removeFiles()` deletes it.
    let directory: URL

    private let lock = NSLock()
    private var isCancelled = false
    private var exporter: RecMP4Exporter?
    private var converter: RecGIFConverter?

    init(source: RecEditorSource, settings: RecEditorSettings, writesStudioData: Bool) {
        self.source = source
        self.settings = settings
        self.writesStudioData = writesStudioData
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.folderPrefix)\(UUID().uuidString)", isDirectory: true)
    }

    func cancel() {
        let (exporter, converter): (RecMP4Exporter?, RecGIFConverter?) = lock.withLock {
            isCancelled = true
            return (self.exporter, self.converter)
        }
        exporter?.cancel()
        converter?.cancel()
    }

    var cancelled: Bool { lock.withLock { isCancelled } }

    /// Makes the file. With `destination` the result is moved there (replacing a file the user
    /// chose to replace); otherwise it stays in `directory` for the caller to hand on. `progress`
    /// (0...1) is called on the main queue.
    func run(to destination: URL?, progress: ((Double) -> Void)? = nil) async throws -> Output {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let range = settings.timeRange(duration: source.duration)
        var output: Output
        switch settings.format {
        case .gif:
            let converter = RecGIFConverter(
                sourceURL: source.url,
                destinationURL: directory.appendingPathComponent("Edited.gif"),
                options: .init(fps: settings.gifFPS, maxWidth: settings.gifMaxWidth ?? 100_000, timeRange: range)
            )
            try register { $0.converter = converter }
            let result = try await converter.convert(progress: progress)
            output = Output(
                url: result.url, kind: .gif, pixelWidth: result.pixelWidth, pixelHeight: result.pixelHeight,
                duration: result.duration, scale: scale(forWidth: result.pixelWidth)
            )
        case .video:
            let target = directory.appendingPathComponent("Edited.mp4")
            if settings.isPassthrough(for: source) {
                try cancelCheck()
                try fm.copyItem(at: source.url, to: target)
                if let progress { DispatchQueue.main.async { progress(1) } }
                output = Output(
                    url: target, kind: .recording, pixelWidth: Int(source.pixelSize.width),
                    pixelHeight: Int(source.pixelSize.height), duration: source.duration, scale: source.scale
                )
            } else {
                let exporter = RecMP4Exporter(sourceURL: source.url, destinationURL: target, options: .init(
                    timeRange: range, maxHeight: settings.maxHeight, quality: settings.quality,
                    codec: Prefs.recordCodec, includesAudio: !settings.muted
                ))
                try register { $0.exporter = exporter }
                let result = try await exporter.export(progress: progress)
                output = Output(
                    url: result.url, kind: .recording, pixelWidth: result.pixelWidth, pixelHeight: result.pixelHeight,
                    duration: result.duration, scale: scale(forWidth: result.pixelWidth)
                )
            }
            if writesStudioData, destination == nil, let log = source.eventLog {
                let trimmed = log.recTrimmed(to: range, videoScale: Double(output.pixelWidth) / max(1, Double(log.areaSize.width)))
                try? trimmed.write(forVideo: output.url)
            }
        }
        try cancelCheck()

        guard let destination else { return output }
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: output.url)
        } else {
            try fm.moveItem(at: output.url, to: destination)
        }
        output.url = destination
        removeFiles()
        return output
    }

    /// Deletes the temporary folder (after the result was handed on).
    func removeFiles() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func scale(forWidth width: Int) -> CGFloat {
        guard source.pixelSize.width > 0 else { return source.scale }
        return source.scale * CGFloat(width) / source.pixelSize.width
    }

    private func register(_ body: (RecEditorExportJob) -> Void) throws {
        let cancelled: Bool = lock.withLock {
            body(self)
            return isCancelled
        }
        if cancelled { throw RecError.cancelled }
    }

    private func cancelCheck() throws {
        if cancelled { throw RecError.cancelled }
    }
}
