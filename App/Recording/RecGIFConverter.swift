import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

/// Turns a video into an animated GIF with ImageIO: a fixed frame rate, a maximum width, an endless
/// loop and a color table per frame for better colors. Runs of identical frames become one longer
/// frame, which keeps GIFs of mostly still screens small. Used for GIF recordings and by the
/// video editor.
final class RecGIFConverter {
    struct Options {
        /// Frames per second (5–30).
        var fps: Int
        /// Widest the GIF may be, in pixels; smaller videos keep their size.
        var maxWidth: Int
        /// The part of the video to convert; all of it when nil.
        var timeRange: CMTimeRange?

        /// The GIF settings from Settings → Recording.
        static var fromPrefs: Options {
            Options(fps: Prefs.gifFPS, maxWidth: Prefs.gifMaxWidth, timeRange: nil)
        }
    }

    struct Output {
        var url: URL
        var pixelWidth: Int
        var pixelHeight: Int
        /// Frames in the file (after merging repeats).
        var frameCount: Int
        /// Seconds.
        var duration: Double
    }

    let sourceURL: URL
    let destinationURL: URL
    let options: Options
    private let cancelled = RecFlag()

    init(sourceURL: URL, destinationURL: URL, options: Options) {
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.options = options
    }

    /// Stops a conversion in progress; `convert` then throws `RecError.cancelled`.
    func cancel() { cancelled.set() }

    /// Converts the video. `progress` (0...1) is called on the main queue.
    func convert(progress: ((Double) -> Void)? = nil) async throws -> Output {
        let asset = AVURLAsset(url: sourceURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RecError.noVideoTrack }
        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        let duration = try await asset.load(.duration)
        let whole = CMTimeRange(start: .zero, duration: duration)
        let range = options.timeRange.map { $0.intersection(whole) } ?? whole
        guard range.duration.seconds > 0 else { throw RecError.nothingRecorded }
        return try await withCheckedThrowingContinuation { continuation in
            run(
                asset: asset, track: track, naturalSize: naturalSize, transform: transform, range: range,
                progress: progress
            ) { continuation.resume(with: $0) }
        }
    }

    // MARK: Encoding

    /// A video frame drawn at the GIF's size.
    private final class Frame {
        let image: CGImage
        let bytes: Data
        init(image: CGImage, bytes: Data) {
            self.image = image
            self.bytes = bytes
        }
    }

    private func run(
        asset: AVAsset, track: AVAssetTrack, naturalSize: CGSize, transform: CGAffineTransform, range: CMTimeRange,
        progress: ((Double) -> Void)?, completion: @escaping (Result<Output, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let output = try encode(
                    asset: asset, track: track, naturalSize: naturalSize, transform: transform, range: range,
                    progress: progress
                )
                completion(.success(output))
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)
                completion(.failure(error))
            }
        }
    }

    private func encode(
        asset: AVAsset, track: AVAssetTrack, naturalSize: CGSize, transform: CGAffineTransform, range: CMTimeRange,
        progress: ((Double) -> Void)?
    ) throws -> Output {
        let fps = min(max(options.fps, 1), 50)
        let orientation = Self.orientation(of: transform)
        let shown = RecMediaSettings.displaySize(natural: naturalSize, transform: transform)
        guard shown.width >= 1, shown.height >= 1 else { throw RecError.noVideoTrack }
        let factor = min(1, CGFloat(max(options.maxWidth, 16)) / shown.width)
        let width = max(1, Int((shown.width * factor).rounded()))
        let height = max(1, Int((shown.height * factor).rounded()))

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw RecError.writerFailed("The video couldn't be read.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RecError.writerFailed("The video couldn't be read.") }

        let seconds = range.duration.seconds
        let targetCount = max(1, Int((seconds * Double(fps)).rounded(.up)))
        try? FileManager.default.removeItem(at: destinationURL)
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL, UTType.gif.identifier as CFString, targetCount, nil
        ) else { throw RecError.writerFailed("The GIF file couldn't be created.") }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
                kCGImagePropertyGIFHasGlobalColorMap: false,
            ],
        ] as CFDictionary)

        let context = CIContext(options: [.cacheIntermediates: false])
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        func render(_ pixelBuffer: CVPixelBuffer) -> Frame? {
            Self.render(pixelBuffer, orientation: orientation, width: width, height: height, context: context, colorSpace: colorSpace)
        }

        var pending: (frame: Frame, centiseconds: Int)?
        var written = 0
        func flush() {
            guard let item = pending else { return }
            let delay = Double(max(item.centiseconds, 2)) / 100
            CGImageDestinationAddImage(destination, item.frame.image, [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay,
                ],
            ] as CFDictionary)
            written += 1
            pending = nil
        }
        // GIF delays are whole hundredths of a second; spreading the rounding keeps the speed right
        // (15 fps alternates 7, 7 and 6), and the last frame ends with the range.
        let totalCentiseconds = Int((seconds * 100).rounded())
        var index = 0
        func emit(_ frame: Frame) {
            let start = Int((Double(index) * 100 / Double(fps)).rounded())
            let end = min(Int((Double(index + 1) * 100 / Double(fps)).rounded()), totalCentiseconds)
            let centiseconds = max(0, end - start)
            index += 1
            if let item = pending, item.frame === frame || item.frame.bytes == frame.bytes || centiseconds == 0 {
                pending = (item.frame, item.centiseconds + centiseconds)
            } else {
                flush()
                pending = (frame, centiseconds)
            }
        }
        func targetTime(_ i: Int) -> Double { range.start.seconds + Double(i) / Double(fps) }

        // The frame on screen at each target time is the last one that started at or before it.
        var held: (buffer: CVPixelBuffer, frame: Frame?)?
        var lastReport = -1.0
        while true {
            if cancelled.isSet {
                reader.cancelReading()
                throw RecError.cancelled
            }
            let more: Bool = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let pixelBuffer = sample.imageBuffer else { return true }
                let time = sample.presentationTimeStamp.seconds
                while index < targetCount, targetTime(index) < time - 0.000_5 {
                    if held == nil { held = (pixelBuffer, nil) }
                    if held?.frame == nil, let buffer = held?.buffer {
                        guard let frame = render(buffer) else { throw RecError.writerFailed("A video frame couldn't be drawn.") }
                        held?.frame = frame
                    }
                    if let frame = held?.frame { emit(frame) }
                }
                if held?.buffer !== pixelBuffer { held = (pixelBuffer, nil) }
                let fraction = min(1, max(0, (time - range.start.seconds) / seconds))
                if let progress, fraction - lastReport >= 0.01 {
                    lastReport = fraction
                    DispatchQueue.main.async { progress(fraction) }
                }
                return true
            }
            if !more { break }
        }
        if reader.status == .failed {
            throw reader.error ?? RecError.writerFailed("The video couldn't be read.")
        }
        // The rest of the range shows the last frame.
        if index < targetCount, let buffer = held?.buffer {
            let frame = held?.frame ?? render(buffer)
            guard let frame else { throw RecError.writerFailed("A video frame couldn't be drawn.") }
            while index < targetCount { emit(frame) }
        }
        flush()
        guard written > 0 else { throw RecError.nothingRecorded }
        guard CGImageDestinationFinalize(destination) else {
            throw RecError.writerFailed("The GIF file couldn't be written.")
        }
        if let progress { DispatchQueue.main.async { progress(1) } }
        return Output(url: destinationURL, pixelWidth: width, pixelHeight: height, frameCount: written, duration: seconds)
    }

    /// Draws a video frame upright at `width` × `height` with Lanczos scaling.
    private static func render(
        _ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, width: Int, height: Int,
        context: CIContext, colorSpace: CGColorSpace
    ) -> Frame? {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        if orientation != .up { image = image.oriented(orientation) }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scaleY = CGFloat(height) / extent.height
        let scaleX = CGFloat(width) / extent.width
        if abs(scaleX - 1) > 0.000_1 || abs(scaleY - 1) > 0.000_1 {
            let filter = CIFilter.lanczosScaleTransform()
            filter.inputImage = image
            filter.scale = Float(scaleY)
            filter.aspectRatio = Float(scaleX / scaleY)
            if let scaled = filter.outputImage { image = scaled }
        }
        let rowBytes = width * 4
        var bytes = Data(count: rowBytes * height)
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(
                image, toBitmap: base, rowBytes: rowBytes,
                bounds: CGRect(x: image.extent.minX, y: image.extent.minY, width: CGFloat(width), height: CGFloat(height)),
                format: .RGBA8, colorSpace: colorSpace
            )
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let cgImage = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return Frame(image: cgImage, bytes: bytes)
    }

    /// The orientation that shows a track upright, from its transform (quarter turns only).
    private static func orientation(of transform: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (transform.a.rounded(), transform.b.rounded(), transform.c.rounded(), transform.d.rounded()) {
        case (0, 1, -1, 0): return .right
        case (-1, 0, 0, -1): return .down
        case (0, -1, 1, 0): return .left
        default: return .up
        }
    }
}
