import AppKit
import ScreenCaptureKit

/// Starts ScreenCaptureKit on a recording's target: an area through a display filter that keeps
/// the overlays that belong in the video, or one window by itself (recorded even when covered or
/// moved). Returns the running `RecEngine`.
enum RecStreamStarter {
    /// `completion` runs on the main queue.
    static func start(_ request: RecCaptureRequest, completion: @escaping (Result<RecCapturing, Error>) -> Void) {
        Task { @MainActor in
            do {
                let filter = try await makeFilter(request)
                startEngine(request, filter: filter, completion: completion)
            } catch {
                completion(.failure(error))
            }
        }
    }

    /// The area's display without Facet's windows (except the overlays that belong in the video),
    /// or the window by itself.
    private static func makeFilter(_ request: RecCaptureRequest) async throws -> SCContentFilter {
        switch request.target {
        case .region(let region):
            let (filter, _) = try await ScreenCaptureService.shared.displayFilter(
                displayID: request.geometry.region?.displayID ?? region.displayID,
                including: request.recordedWindows
            )
            return filter
        case .window(let window):
            let content = try await ScreenCaptureService.shared.content(onScreenOnly: false)
            guard let scWindow = content.windows.first(where: { $0.windowID == window.windowID }) else {
                throw CaptureError.windowNotFound
            }
            return SCContentFilter(desktopIndependentWindow: scWindow)
        }
    }

    private static func startEngine(
        _ request: RecCaptureRequest, filter: SCContentFilter,
        completion: @escaping (Result<RecCapturing, Error>) -> Void
    ) {
        let options = request.options
        var width = request.geometry.videoWidth
        var height = request.geometry.videoHeight
        if request.target.isWindow {
            // The window as ScreenCaptureKit sees it now, which can differ from the picked frame.
            let scale = CGFloat(filter.pointPixelScale)
            let size = filter.contentRect.size
            if let geometry = RecGeometry.window(size: size, scale: scale, maxHeight: options.maxHeight) {
                width = geometry.videoWidth
                height = geometry.videoHeight
            }
        }
        let configuration = makeConfiguration(request, width: width, height: height)
        let settings = RecWriter.Settings(
            url: request.url, width: width, height: height, fps: options.fps, codec: options.codec,
            bitsPerPixel: options.bitsPerPixel, systemAudio: options.systemAudio,
            microphone: options.microphone, audioChannels: options.audioChannels
        )
        let engine: RecEngine
        do {
            engine = try RecEngine(settings: settings)
        } catch {
            completion(.failure(error))
            return
        }
        engine.start(filter: filter, configuration: configuration) { error in
            if let error {
                engine.cancel()
                completion(.failure(error))
            } else {
                completion(.success(engine))
            }
        }
    }

    /// Frame rate, size, cursor, color and audio for the stream.
    static func makeConfiguration(_ request: RecCaptureRequest, width: Int, height: Int) -> SCStreamConfiguration {
        let options = request.options
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        if let region = request.geometry.region {
            configuration.sourceRect = region.rect
        } else {
            // A window: no shadow, scaled to fit if it's resized while recording.
            configuration.ignoreShadowsSingleWindow = true
            configuration.scalesToFit = true
            configuration.preservesAspectRatio = true
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, options.fps)))
        configuration.queueDepth = 6
        configuration.showsCursor = options.showsCursor
        configuration.showMouseClicks = false
        configuration.captureResolution = .best
        // 4:2:0 in Rec. 709, the way the writer tags the video.
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.colorSpaceName = CGColorSpace.itur_709

        configuration.capturesAudio = options.systemAudio
        if options.systemAudio {
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
        }
        configuration.captureMicrophone = options.microphone
        if options.microphone, let id = options.microphoneID {
            configuration.microphoneCaptureDeviceID = id
        }
        return configuration
    }
}
