import AppKit

/// Studio's entry point. Register it at launch with `Features.studio = StudioModule.shared`.
final class StudioModule: StudioFeature {
    static let shared = StudioModule()

    /// Open Studio windows by recording, so opening one twice brings its window forward.
    /// Main thread only.
    private var controllers: [URL: StudioWindowController] = [:]

    private init() {}

    /// Studio needs the cursor and click log recorded next to the video.
    func canOpen(videoURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: RecordingEventLog.url(forVideo: videoURL).path)
    }

    func open(videoURL: URL, item: CaptureItem?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { StudioModule.shared.open(videoURL: videoURL, item: item) }
            return
        }
        MainActor.assumeIsolated {
            openOnMain(videoURL: videoURL, item: item)
        }
    }

    @MainActor
    private func openOnMain(videoURL: URL, item: CaptureItem?) {
        let key = videoURL.standardizedFileURL
        if let existing = controllers[key]?.window {
            AppActivation.track(existing)
            return
        }
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            Toast.error("The recording is gone", detail: videoURL.lastPathComponent)
            return
        }
        guard let log = RecordingEventLog.load(forVideo: videoURL) else {
            Toast.error("Studio can't open this recording", detail: "It was recorded without cursor data for Studio.")
            return
        }
        let controller = StudioWindowController(videoURL: videoURL, item: item, log: log)
        controller.onClose = { [weak self] in
            self?.controllers[key] = nil
        }
        controllers[key] = controller
        controller.present()
    }
}
