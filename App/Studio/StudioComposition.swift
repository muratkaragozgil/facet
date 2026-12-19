import AVFoundation
import CoreImage

/// Holds the plan a video composition draws with. The compositor reads it on its own threads; the
/// editor swaps in a new plan on the main thread when settings change, and the next frame uses it.
final class StudioRenderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: StudioRenderPlan?

    init(plan: StudioRenderPlan? = nil) {
        current = plan
    }

    var plan: StudioRenderPlan? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }
}

enum StudioComposition {
    /// A Core Image video composition that renders every frame with `StudioRenderer` and the box's
    /// current plan. It runs at a constant `frameRate` rather than the recording's own frame timing,
    /// so the cursor and zooms stay smooth where the recording repeats frames.
    static func make(asset: AVAsset, box: StudioRenderBox, renderSize: CGSize, frameRate: Int) async throws -> AVMutableVideoComposition {
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let source = request.sourceImage
            guard let plan = box.plan else {
                request.finish(with: source, context: StudioRenderer.context)
                return
            }
            var image = StudioRenderer.render(time: request.compositionTime.seconds, source: source, plan: plan)
            // A plan for another size can be in the box for a moment while the editor swaps
            // compositions; stretch it rather than show a cropped frame.
            let canvas = plan.geometry.canvasSize
            let target = request.renderSize
            if canvas.width > 0, canvas.height > 0, target.width > 0, target.height > 0, canvas != target {
                image = image.transformed(by: CGAffineTransform(scaleX: target.width / canvas.width, y: target.height / canvas.height))
            }
            request.finish(with: image, context: StudioRenderer.context)
        })
        composition.renderSize = renderSize
        composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, frameRate)))
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return composition
    }
}

/// Renders a recording with a plan into an MP4: the plan's canvas size, the chosen codec, the audio
/// trimmed along with the video.
struct StudioExportJob {
    enum Failure: LocalizedError {
        case unsupported(String)
        case cannotStart

        var errorDescription: String? {
            switch self {
            case .unsupported(let codec): return "This Mac can't export \(codec) video at this size."
            case .cannotStart: return "The export couldn't start."
            }
        }
    }

    let asset: AVAsset
    let plan: StudioRenderPlan
    /// Seconds of the recording to keep.
    let start: Double
    let end: Double
    let codec: StudioCodec
    let frameRate: Int

    /// Exports to `url`, replacing any file there. `progress` gets 0...1 on the main actor. Throws
    /// CancellationError when the task is cancelled.
    func run(to url: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        let box = StudioRenderBox(plan: plan)
        let composition = try await StudioComposition.make(
            asset: asset, box: box, renderSize: plan.geometry.canvasSize, frameRate: frameRate
        )
        let preset = codec.exportPreset
        guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: .mp4) else {
            throw Failure.unsupported(codec.title)
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw Failure.cannotStart
        }
        session.videoComposition = composition
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        )
        session.shouldOptimizeForNetworkUse = true
        try? FileManager.default.removeItem(at: url)

        let monitor = Task {
            for await state in session.states(updateInterval: 0.1) {
                if case .exporting(let fraction) = state {
                    await progress(fraction.fractionCompleted)
                }
            }
        }
        defer { monitor.cancel() }
        try await session.export(to: url, as: .mp4)
        await progress(1)
    }

    /// A fresh file in Facet's temporary Studio folder.
    static func temporaryURL() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FacetStudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
    }
}
