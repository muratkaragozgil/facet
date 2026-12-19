import AppKit
import AVKit
import SwiftUI

/// The Studio window: the live preview and timeline on the left, the inspector on the right.
/// Keys: Space plays and pauses, ← → step a frame, I and O set the trim, Z adds a zoom.
@MainActor
final class StudioWindowController: NSWindowController, NSWindowDelegate {
    let model: StudioEditorModel
    /// Called once, after the window closed.
    var onClose: (() -> Void)?

    private var keyMonitor: Any?
    private let inspectorController: NSHostingController<StudioInspectorView>

    init(videoURL: URL, item: CaptureItem?, log: RecordingEventLog) {
        model = StudioEditorModel(videoURL: videoURL, item: item, log: log)
        inspectorController = NSHostingController(rootView: StudioInspectorView(model: model))
        inspectorController.sizingOptions = []

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Studio"
        window.subtitle = Self.subtitle(videoURL: videoURL, item: item)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: window)
        window.delegate = self

        let split = NSSplitViewController()
        let stage = NSSplitViewItem(viewController: StudioStageViewController(model: model))
        stage.minimumThickness = 560
        let inspector = NSSplitViewItem(inspectorWithViewController: inspectorController)
        inspector.minimumThickness = 310
        inspector.maximumThickness = 440
        inspector.canCollapse = false
        split.addSplitViewItem(stage)
        split.addSplitViewItem(inspector)
        window.contentViewController = split
        window.minSize = NSSize(width: 960, height: 640)
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()
        window.setFrameAutosaveName("FacetStudioWindow")
        model.window = window
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// Shows the window and starts loading the recording.
    func present() {
        guard let window else { return }
        AppActivation.track(window)
        installKeyMonitor()
        model.load()
    }

    private static func subtitle(videoURL: URL, item: CaptureItem?) -> String {
        guard let item else { return videoURL.deletingPathExtension().lastPathComponent }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        var text = "Recording · " + formatter.string(from: item.createdAt)
        if let duration = item.duration { text += " · " + CaptureItem.formatDuration(duration) }
        return text
    }

    // MARK: Keys

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window, window.attachedSheet == nil else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard model.isReady, !model.isExporting else { return false }
        let responder = window?.firstResponder
        // Leave typing alone.
        if responder is NSText { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard flags.isEmpty else { return false }
        if event.keyCode == 49 {  // Space
            model.togglePlay()
            return true
        }
        // Arrows stay with focused inspector controls (sliders, steppers).
        let inInspector = (responder as? NSView)?.isDescendant(of: inspectorController.view) ?? false
        if !inInspector {
            switch event.keyCode {
            case 123:  // ←
                model.step(frames: -1)
                return true
            case 124:  // →
                model.step(frames: 1)
                return true
            default:
                break
            }
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "i":
            model.setTrim(start: model.playback.currentTime)
            return true
        case "o":
            model.setTrim(end: model.playback.currentTime)
            return true
        case "z":
            model.addZoomAtPlayhead()
            return true
        default:
            return false
        }
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.isExporting else { return true }
        let alert = NSAlert()
        alert.messageText = "Stop exporting?"
        alert.informativeText = "Closing Studio cancels the export in progress."
        alert.addButton(withTitle: "Stop and Close")
        alert.addButton(withTitle: "Keep Exporting")
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.model.cancelExport()
            sender.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.close()
        onClose?()
        onClose = nil
    }
}

/// The left side of the window: the live preview over the timeline.
@MainActor
final class StudioStageViewController: NSViewController {
    private let model: StudioEditorModel

    init(model: StudioEditorModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func loadView() {
        let root = NSView()

        let playerView = AVPlayerView()
        playerView.controlsStyle = .none
        playerView.showsFullScreenToggleButton = false
        playerView.allowsVideoFrameAnalysis = false
        playerView.videoGravity = .resizeAspect
        playerView.player = model.player
        playerView.translatesAutoresizingMaskIntoConstraints = false

        let overlay = NSHostingView(rootView: StudioStageOverlay(model: model))
        overlay.sizingOptions = []
        overlay.translatesAutoresizingMaskIntoConstraints = false

        let timeline = NSHostingView(rootView: StudioTimelineView(model: model, playback: model.playback))
        timeline.sizingOptions = []
        timeline.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(playerView)
        root.addSubview(overlay)
        root.addSubview(timeline)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: root.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: timeline.topAnchor),

            overlay.topAnchor.constraint(equalTo: playerView.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: playerView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: playerView.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: playerView.bottomAnchor),

            timeline.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            timeline.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            timeline.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            timeline.heightAnchor.constraint(equalToConstant: 128),
            playerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
        ])
        view = root
    }
}

/// Over the preview: a spinner while loading, the error if loading failed, and click-to-play.
struct StudioStageOverlay: View {
    @ObservedObject var model: StudioEditorModel

    var body: some View {
        switch model.loadState {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                Text("Studio couldn't open this recording")
                    .font(.headline)
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.togglePlay() }
        }
    }
}
