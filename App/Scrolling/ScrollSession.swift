import AppKit

/// One Scrolling Capture, from the picked area to Done or Cancel: the border and the HUD, the
/// frame stream, stitching on the processor's queue, auto-scroll, and the Return and Esc keys.
/// Everything here runs on the main queue.
final class ScrollSession {
    private enum State {
        /// The stream is starting; the HUD is up.
        case starting
        case running
        /// Done was pressed; the result is being stitched.
        case finishing
        case ended
    }

    /// Something to tell the user until the next movement.
    private enum Notice {
        case reachedEnd
        case autoScrollFailed
    }

    let region: CaptureRegion
    /// Called once, on the main queue, when the session is over for any reason.
    var onEnd: (() -> Void)?

    private var state = State.starting
    private let screen: NSScreen
    private let screenFrame: NSRect
    /// The area in AppKit global coordinates.
    private let area: NSRect
    /// Pixels per point of the frames.
    private var scale: CGFloat
    private let border: ScrollBorder
    private let hud: ScrollHUD
    private let keys = ScrollKeyShortcuts()
    private var stream: ScrollFrameStream?
    private var autoScroller: ScrollAutoScroller?
    private var status = ScrollFrameProcessor.Status()
    private var notice: Notice?
    private var observers: [NSObjectProtocol] = []
    private let options: ScrollStitcher.Options

    private lazy var processor = ScrollFrameProcessor(
        options: options,
        previewWidth: Int(ScrollHUDView.previewSize.width * screen.backingScaleFactor),
        previewHeight: Int(ScrollHUDView.previewSize.height * screen.backingScaleFactor)
    ) { [weak self] status in
        self?.handle(status)
    }

    /// Nil when the region's display is gone.
    init?(region: CaptureRegion) {
        guard let screen = region.screen, let area = region.appKitRect else { return nil }
        self.region = region
        self.screen = screen
        screenFrame = screen.frame
        self.area = area
        scale = region.scale
        options = ScrollStitcher.Options(scale: region.scale)
        border = ScrollBorder(area: area, screen: screen)
        hud = ScrollHUD()
    }

    private var isActive: Bool { state == .starting || state == .running }

    // MARK: Starting

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        hud.view.onDone = { [weak self] in self?.done() }
        hud.view.onCancel = { [weak self] in self?.cancel() }
        hud.view.onAutoScroll = { [weak self] on in self?.setAutoScroll(on) }
        keys.onDone = { [weak self] in self?.done() }
        keys.onCancel = { [weak self] in self?.cancel() }

        hud.place(beside: area, on: screen)
        border.show()
        hud.show()
        keys.activate()
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.screensChanged()
        })
        refreshMessage()

        let processor = self.processor
        let stream = ScrollFrameStream(
            queue: processor.queue,
            onSample: { sample in processor.process(sampleBuffer: sample) },
            onStop: { [weak self] error in self?.streamStopped(error) }
        )
        self.stream = stream
        let region = self.region
        Task { @MainActor [weak self] in
            do {
                let scale = try await stream.start(displayID: region.displayID, rect: region.rect)
                guard let self, self.state == .starting else {
                    stream.stop()
                    return
                }
                self.scale = scale
                self.state = .running
                self.refreshMessage()
            } catch {
                guard let self, self.state == .starting else { return }
                self.fail("Couldn't start Scrolling Capture", error: error)
            }
        }
    }

    // MARK: Frames

    private func handle(_ new: ScrollFrameProcessor.Status) {
        guard isActive else { return }
        status = new
        status.preview = nil
        if let preview = new.preview { hud.view.setPreview(preview, axis: new.axis) }
        hud.view.setPixelSize(width: new.pixelWidth, height: new.pixelHeight)
        hud.view.isDoneEnabled = new.frames > 0
        if case .moved(let shift)? = new.result, shift > 0 {
            // Scrolling on after the end was reached, or after auto-scroll failed.
            notice = nil
        }
        autoScroller?.note(new)
        refreshMessage()
    }

    private func refreshMessage() {
        let text: String
        var warning = false
        if status.isLimitReached {
            text = "Reached the maximum length of \(ScrollHUDView.format(options.maxLength)) px. Click Done to finish."
            warning = true
        } else if status.isLost {
            text = "Lost track: that was too fast. Scroll back up a little, then go on slowly."
            warning = true
        } else if let autoScroller {
            text = autoScroller.isPaused
                ? "Auto-scroll paused. Move the pointer over the area to go on."
                : "Auto-scrolling… Click Done when finished."
        } else if notice == .reachedEnd {
            text = "Reached the end. Click Done to finish."
        } else if notice == .autoScrollFailed {
            text = "Auto-scroll couldn't send scroll events. Scroll by hand."
            warning = true
        } else if state == .starting || status.frames == 0 {
            text = "Starting…"
        } else {
            text = "Scroll slowly. Click Done when finished."
        }
        hud.view.setMessage(text, warning: warning)
        border.isWarning = status.isLimitReached || status.isLost
        hud.view.isAutoScrollEnabled = isActive && !status.isLimitReached
    }

    // MARK: Auto-scroll

    private func setAutoScroll(_ on: Bool) {
        guard isActive, on else {
            stopAutoScroll()
            return
        }
        guard autoScroller == nil else { return }
        guard ensureAccessibility(), isActive else {
            hud.view.isAutoScrollOn = false
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
        let cgArea = ScrollAutoScroller.cgGlobalRect(displayLocal: region.rect, screenFrame: screenFrame, primaryHeight: primaryHeight)
        let scroller = ScrollAutoScroller(area: cgArea, axis: status.axis ?? .vertical)
        scroller.onStop = { [weak self] reason in self?.autoScrollStopped(reason) }
        scroller.onPauseChange = { [weak self] _ in self?.refreshMessage() }
        autoScroller = scroller
        notice = nil
        hud.view.isAutoScrollOn = true
        scroller.start()
        refreshMessage()
    }

    private func stopAutoScroll() {
        autoScroller?.stop()
        autoScroller = nil
        hud.view.isAutoScrollOn = false
        refreshMessage()
    }

    private func autoScrollStopped(_ reason: ScrollAutoScroller.StopReason) {
        autoScroller = nil
        hud.view.isAutoScrollOn = false
        switch reason {
        case .reachedEnd: notice = .reachedEnd
        case .failed: notice = .autoScrollFailed
        case .lost, .limitReached: break // The stitcher's state says it.
        }
        refreshMessage()
    }

    /// Posting scroll events needs Accessibility. Asking shows an alert, which brings Facet to the
    /// front: the keys step aside meanwhile (Return belongs to the alert), and the app that was in
    /// front gets its focus back afterwards.
    private func ensureAccessibility() -> Bool {
        if Permissions.hasAccessibility { return true }
        let front = NSWorkspace.shared.frontmostApplication
        keys.deactivate()
        let granted = Permissions.ensureAccessibility(for: "Auto-scroll")
        guard isActive else { return false }
        keys.activate()
        if let front, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            front.activate(options: [])
        }
        return granted
    }

    // MARK: Ending

    /// Stitches what was captured and hands it to the pipeline. Does nothing before the first frame.
    func done() {
        guard isActive, status.frames > 0 else { return }
        state = .finishing
        tearDown()
        let scale = self.scale
        processor.finish { image, _ in
            self.state = .ended
            if let image {
                CapturePipeline.shared.handle(image: image, scale: scale, kind: .scrolling)
            } else {
                Toast.error("Scrolling Capture got no frames")
            }
            self.onEnd?()
        }
    }

    /// Drops everything.
    func cancel() {
        guard isActive else { return }
        state = .ended
        tearDown()
        processor.cancel()
        onEnd?()
    }

    private func fail(_ title: String, error: Error?) {
        guard isActive else { return }
        state = .ended
        tearDown()
        processor.cancel()
        onEnd?()
        Toast.error(title, detail: error?.localizedDescription)
    }

    /// The stream ended by itself: keep what was stitched, if anything moved.
    private func streamStopped(_ error: Error) {
        guard isActive else { return }
        if status.hasMoved {
            Toast.error("Scrolling Capture stopped early", detail: error.localizedDescription)
            done()
        } else {
            fail("Scrolling Capture stopped", error: error)
        }
    }

    private func screensChanged() {
        guard isActive else { return }
        if region.isValid, let current = region.screen, current.frame == screenFrame { return }
        let error = CaptureError.failed("The display changed.")
        if status.hasMoved {
            Toast.error("Scrolling Capture stopped early", detail: error.localizedDescription)
            done()
        } else {
            fail("Scrolling Capture stopped", error: error)
        }
    }

    private func tearDown() {
        autoScroller?.stop()
        autoScroller = nil
        keys.deactivate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        stream?.stop()
        stream = nil
        border.close()
        hud.close()
    }
}
