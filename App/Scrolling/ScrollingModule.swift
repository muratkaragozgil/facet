import AppKit

/// Scrolling Capture: the user picks an area, scrolls it (or lets auto-scroll do it), and the
/// frames are stitched into one long image that goes through the capture pipeline like any
/// screenshot. Registered as `Features.scrolling`.
final class ScrollingModule: ScrollingCaptureFeature {
    static let shared = ScrollingModule()

    /// Smallest area side, in points, that can be stitched.
    static let minimumSide: CGFloat = 32

    private var isSelecting = false
    private var session: ScrollSession?

    private init() {}

    /// True from the moment the area is being picked until the result is handed off.
    var isCapturing: Bool { isSelecting || session != nil }

    /// Picks an area (or a window), then captures it. Pressed again during a capture, the
    /// shortcut finishes it, like Done.
    func startInteractive() {
        dispatchPrecondition(condition: .onQueue(.main))
        if let session {
            session.done()
            return
        }
        guard !isSelecting, !SelectionSession.isActive, !CaptureCoordinator.shared.isBusy else { return }
        guard Features.recording?.isRecording != true else {
            Toast.error("Stop the recording first")
            return
        }
        guard Permissions.ensureScreenRecording() else { return }

        var options = SelectionOptions(purpose: .scrolling)
        options.allowsWindowMode = true
        options.adjustable = true
        options.actions = [.scrolling]
        // The capture is live; a still would only show what is about to scroll away.
        options.freeze = false
        isSelecting = true
        SelectionSession.begin(options) { [weak self] outcome in
            guard let self else { return }
            self.isSelecting = false
            switch outcome {
            case .action(_, let region, _), .area(let region, _):
                self.start(region: region)
            case .window(let target):
                if let region = target.region {
                    self.start(region: region)
                } else {
                    Toast.error("Couldn't find the display of that window")
                }
            case .screen(let displayID, _):
                if let screen = NSScreen.with(displayID: displayID) {
                    self.start(region: CaptureRegion.fullScreen(screen))
                }
            case .cancelled:
                break
            }
        }
    }

    /// Captures an area that was already picked (All-In-One's Scrolling Capture button).
    func start(region: CaptureRegion) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard session == nil else { return }
        guard Features.recording?.isRecording != true else {
            Toast.error("Stop the recording first")
            return
        }
        guard Permissions.hasScreenRecording || Permissions.ensureScreenRecording() else { return }
        guard let picked = Self.usableRegion(region) else {
            if region.isValid {
                Toast.error("Select a larger area", detail: "Scrolling Capture needs at least \(Int(Self.minimumSide)) × \(Int(Self.minimumSide)) points.")
            } else {
                Toast.error("That area is no longer on screen")
            }
            return
        }
        guard let session = ScrollSession(region: picked) else {
            Toast.error("That area is no longer on screen")
            return
        }
        self.session = session
        session.onEnd = { [weak self, weak session] in
            guard let self, self.session === session else { return }
            self.session = nil
        }
        session.start()
    }

    /// The region clipped to its display and snapped to whole pixels; nil when its display is
    /// gone or what's left is too small to stitch.
    static func usableRegion(_ region: CaptureRegion) -> CaptureRegion? {
        guard region.isValid, let screen = region.screen else { return nil }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        var clipped = region
        clipped.rect = region.rect.intersection(bounds)
        clipped = clipped.pixelAligned()
        guard clipped.rect.width >= minimumSide, clipped.rect.height >= minimumSide else { return nil }
        return clipped
    }
}
