import AppKit
import ScreenCaptureKit

/// Screen recording. Register it at launch with `Features.recording = RecordingModule.shared`.
///
/// One recording at a time moves through these phases:
///
///     idle → selecting → preparing → countdown → starting → recording ⇄ paused
///
/// `preparing` asks for permissions and hides desktop icons; `countdown` is skipped when it's off;
/// `starting` waits for ScreenCaptureKit's first frame. `stop` closes the file and hands it to a
/// `RecFinisher` (the module is idle again at once, so a new recording can start while the last
/// one is still being saved), `cancel` throws everything away, `restart` throws the take away and
/// starts again on the same target. All of them are safe to call in any phase, any number of
/// times. Main thread only.
final class RecordingModule: RecordingFeature {
    enum Phase: Equatable {
        case idle, selecting, preparing, countdown, starting, recording, paused
    }

    static let shared: RecordingModule = {
        RecordingModule.removeLeftovers()
        return RecordingModule()
    }()

    /// The module's ties to the rest of the app; tests replace them.
    var hooks: RecHooks
    private(set) var phase: Phase = .idle
    /// The recording in progress, from `preparing` on.
    private(set) var session: RecSession?
    private let input = RecInputMonitor()
    private var ticker: Timer?
    private var shownIndicator: (seconds: Int, paused: Bool)?
    /// Recordings that stopped and are still being saved.
    private var finishers: [ObjectIdentifier: RecFinisher] = [:]

    init(hooks: RecHooks = RecHooks()) {
        self.hooks = hooks
    }

    // MARK: RecordingFeature

    /// From `preparing` until the stop: the menu bar then offers Stop, Pause, Restart and Cancel.
    var isRecording: Bool { session != nil }

    var isPaused: Bool { phase == .paused }

    func startInteractive(format: RecordingFormat) {
        guard phase == .idle, session == nil, !SelectionSession.isActive else { return }
        if hooks.asksPermissions, !Permissions.ensureScreenRecording() { return }
        phase = .selecting
        var options = SelectionOptions(purpose: .record)
        options.adjustable = true
        options.actions = [format == .gif ? .recordGIF : .recordVideo]
        options.clickSelectsScreen = true
        options.allowsWindowMode = true
        options.freeze = false
        SelectionSession.begin(options) { [weak self] outcome in
            guard let self, self.phase == .selecting else { return }
            self.phase = .idle
            switch outcome {
            case .action(let action, let region, _):
                self.begin(.region(region), format: action == .recordGIF ? .gif : (action == .recordVideo ? .video : format))
            case .area(let region, _):
                self.begin(.region(region), format: format)
            case .screen(let displayID, _):
                if let screen = NSScreen.with(displayID: displayID) {
                    self.begin(.region(.fullScreen(screen)), format: format)
                }
            case .window(let window):
                self.begin(.window(window), format: format)
            case .cancelled:
                break
            }
        }
    }

    func start(region: CaptureRegion, format: RecordingFormat) {
        begin(.region(region), format: format)
    }

    func start(window: WindowTarget, format: RecordingFormat) {
        begin(.window(window), format: format)
    }

    func stop() {
        switch phase {
        case .idle, .selecting:
            return
        case .preparing, .countdown, .starting:
            // Nothing recorded yet.
            cancel()
        case .recording, .paused:
            finish()
        }
    }

    func pause() {
        guard phase == .recording, let session, let engine = session.engine else { return }
        engine.pause()
        phase = .paused
        session.chrome?.controls.setMode(.paused)
        tick()
    }

    func resume() {
        guard phase == .paused, let session, let engine = session.engine else { return }
        engine.resume()
        phase = .recording
        session.chrome?.controls.setMode(.recording)
        tick()
    }

    func restart() {
        guard let session else { return }
        switch phase {
        case .countdown:
            session.countdown?.dismiss()
            session.countdown = nil
            countdownThenStart(session)
        case .starting, .recording, .paused:
            let old = session.engine
            session.engine = nil
            session.firstFrameTimeout?.cancel()
            session.firstFrameTimeout = nil
            session.events?.stop()
            session.events = nil
            // The writer deletes its own file.
            old?.cancel(completion: nil)
            stopTicker()
            session.chrome?.controls.setElapsed(0)
            countdownThenStart(session)
        case .idle, .selecting, .preparing:
            return
        }
    }

    func cancel() {
        guard let session else {
            if phase == .selecting { SelectionSession.cancelCurrent() }
            return
        }
        discard(session)
    }

    func openEditor(videoURL: URL, item: CaptureItem?) {
        RecEditorController.open(videoURL: videoURL, item: item)
    }

    // MARK: State for tests and the UI

    /// Seconds recorded so far, pauses left out.
    var elapsed: Double {
        guard let engine = session?.engine, phase == .recording || phase == .paused else { return 0 }
        return max(0, engine.timeline.clampedMediaTime(at: RecClock.now).seconds)
    }

    /// Stopped recordings still being saved.
    var pendingSaves: Int { finishers.count }

    // MARK: Starting

    private func begin(_ target: RecTarget, format: RecordingFormat) {
        guard phase == .idle, session == nil else { return }
        if hooks.asksPermissions, !Permissions.ensureScreenRecording() { return }
        var options = RecOptions.current(for: format)
        guard let geometry = Self.geometry(for: target, maxHeight: options.maxHeight) else {
            hooks.notify("Can't record this", target.isWindow ? CaptureError.windowNotFound.localizedDescription : RecError.areaTooSmall.localizedDescription, true)
            return
        }
        if target.isWindow, options.dropWindowOverlays() {
            hooks.notify("Recording the window without overlays", "The camera, click highlights and keystrokes only appear in area and screen recordings.", false)
        }
        let session = RecSession(target: target, format: format, options: options, geometry: geometry)
        do {
            try FileManager.default.createDirectory(at: session.directory, withIntermediateDirectories: true)
        } catch {
            hooks.notify("Couldn't start recording", error.localizedDescription, true)
            return
        }
        self.session = session
        phase = .preparing
        askPermissions(session) { [weak self] in
            guard let self, self.session === session else { return }
            self.hideDesktopIcons(session) { [weak self] in
                guard let self, self.session === session else { return }
                self.present(session)
            }
        }
    }

    /// The recorded area and video size for a target; nil when it can't be recorded.
    static func geometry(for target: RecTarget, maxHeight: Int?) -> RecGeometry? {
        switch target {
        case .region(let region):
            guard let screen = region.screen else { return nil }
            return RecGeometry.area(region, displaySize: screen.frame.size, scale: screen.backingScaleFactor, maxHeight: maxHeight)
        case .window(let window):
            let frame = RecWindowFrame.current(window.windowID) ?? window.frame
            return RecGeometry.window(size: frame.size, scale: window.screen?.backingScaleFactor ?? 2, maxHeight: maxHeight)
        }
    }

    /// Microphone, camera and (for keystrokes) Accessibility, one after the other. A denied
    /// permission turns that input off; the recording goes on without it.
    private func askPermissions(_ session: RecSession, then next: @escaping () -> Void) {
        guard hooks.asksPermissions else {
            next()
            return
        }
        var steps: [(@escaping () -> Void) -> Void] = []
        if session.options.microphone {
            steps.append { done in
                Permissions.microphone { granted in
                    if !granted { session.options.microphone = false }
                    done()
                }
            }
        }
        if session.options.camera {
            steps.append { done in
                Permissions.camera { granted in
                    if !granted { session.options.camera = false }
                    done()
                }
            }
        }
        if session.options.showsKeystrokes, !Permissions.hasAccessibility {
            steps.append { done in
                if !Permissions.ensureAccessibility(for: "Showing keystrokes") { session.options.showsKeystrokes = false }
                done()
            }
        }
        func run(_ index: Int) {
            guard self.session === session else { return }
            guard index < steps.count else {
                next()
                return
            }
            let step = steps[index]
            step { run(index + 1) }
        }
        run(0)
    }

    private func hideDesktopIcons(_ session: RecSession, then next: @escaping () -> Void) {
        guard session.options.hidesDesktopIcons else {
            next()
            return
        }
        session.holdsDesktopIcons = true
        DesktopIcons.shared.beginTemporaryHide(next)
    }

    /// The outline, control bar and overlays, then the countdown.
    private func present(_ session: RecSession) {
        guard let area = session.appKitArea, let screen = session.screen ?? NSScreen.screens.first else {
            fail(session, title: "Couldn't start recording", error: CaptureError.displayNotFound)
            return
        }
        let chrome = RecChrome(session: session, area: area, screen: screen, showsWindows: hooks.showsWindows)
        chrome.controls.onPauseResume = { [weak self] in
            guard let self else { return }
            self.phase == .paused ? self.resume() : self.pause()
        }
        chrome.controls.onRestart = { [weak self] in self?.restart() }
        chrome.controls.onStop = { [weak self] in self?.stop() }
        chrome.controls.onCancel = { [weak self] in self?.cancel() }
        session.chrome = chrome
        chrome.show()
        if session.options.camera, hooks.showsWindows, chrome.camera == nil {
            hooks.notify("Recording without the camera", "Facet couldn't open the camera.", false)
        }
        countdownThenStart(session)
    }

    private func countdownThenStart(_ session: RecSession) {
        session.chrome?.controls.setMode(.starting)
        guard let seconds = session.options.countdown, let area = session.appKitArea else {
            startCapture(session)
            return
        }
        phase = .countdown
        let countdown = RecCountdown(seconds: seconds, area: area, screen: session.screen, showsWindow: hooks.showsWindows)
        session.countdown = countdown
        countdown.start { [weak self, weak countdown] completed in
            guard let self, let countdown, self.session === session, session.countdown === countdown else { return }
            session.countdown = nil
            if completed {
                self.startCapture(session)
            } else {
                self.cancel()
            }
        }
    }

    private func startCapture(_ session: RecSession) {
        phase = .starting
        session.chrome?.controls.setMode(.starting)
        let request = RecCaptureRequest(
            target: session.target, geometry: session.geometry, options: session.options,
            url: session.nextFileURL(), recordedWindows: session.chrome?.recordedWindows ?? []
        )
        let attempt = session.attempt
        hooks.playStartSound()
        hooks.startCapture(request) { [weak self] result in
            guard let self, self.session === session, session.attempt == attempt, self.phase == .starting else {
                // Cancelled or restarted while starting.
                if case .success(let engine) = result { engine.cancel(completion: nil) }
                return
            }
            switch result {
            case .failure(let error):
                self.fail(session, title: "Couldn't start recording", error: error)
            case .success(let engine):
                self.attach(engine, to: session)
            }
        }
    }

    private func attach(_ engine: RecCapturing, to session: RecSession) {
        session.engine = engine
        engine.onFirstFrame = { [weak self, weak engine] in
            guard let self, let engine, let session = self.session, session.engine === engine, self.phase == .starting else { return }
            self.didStart(session)
        }
        engine.onStreamError = { [weak self, weak engine] error in
            guard let self, let engine, let session = self.session, session.engine === engine else { return }
            self.streamStopped(session, error: error)
        }
        engine.onMicrophoneLevel = { [weak self, weak engine] level in
            guard let session = self?.session, let engine, session.engine === engine else { return }
            session.chrome?.controls.setMicrophoneLevel(level)
        }
        if session.options.studioData {
            session.events = makeEventRecorder(session, engine: engine)
        }
        // The first frame can beat the start's completion to the main queue.
        if engine.timeline.hasStarted {
            didStart(session)
            return
        }
        // No picture for a long while: a minimized window, a display that went to sleep.
        let timeout = DispatchWorkItem { [weak self, weak engine] in
            guard let self, let engine, let session = self.session, session.engine === engine, self.phase == .starting else { return }
            self.fail(session, title: "Couldn't record", error: RecError.noFrames)
        }
        session.firstFrameTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + hooks.firstFrameTimeout, execute: timeout)
    }

    private func makeEventRecorder(_ session: RecSession, engine: RecCapturing) -> RecEventRecorder? {
        let mapper: RecPointMapper
        switch session.target {
        case .region:
            guard let area = session.appKitArea else { return nil }
            mapper = RecPointMapper(area: area)
        case .window(let window):
            mapper = RecPointMapper(windowID: window.windowID, initialSize: session.geometry.areaSize)
        }
        let width = session.geometry.areaSize.width
        let scale = width > 0 ? Double(engine.videoSize.width / width) : session.geometry.videoScale
        return RecEventRecorder(
            timeline: engine.timeline, mapper: mapper, areaSize: session.geometry.areaSize,
            scale: scale, cursorHidden: !session.options.showsCursor
        )
    }

    /// The first frame is in: the recording really runs.
    private func didStart(_ session: RecSession) {
        session.firstFrameTimeout?.cancel()
        session.firstFrameTimeout = nil
        phase = .recording
        session.chrome?.controls.setMode(.recording)
        startInput(session)
        session.events?.start()
        startTicker()
    }

    /// Clicks and keys for the overlays and the Studio log. Keys need Accessibility.
    private func startInput(_ session: RecSession) {
        guard !input.isRunning else { return }
        let options = session.options
        let mouse = options.highlightClicks || options.studioData
        let keys = options.showsKeystrokes || options.studioData
        guard mouse || keys else { return }
        input.onMouseDown = { [weak self] event in
            guard let self, let session = self.session, self.phase == .recording else { return }
            session.chrome?.clicks?.highlight(event)
            session.events?.recordClick(event)
        }
        input.onKeyEvent = { [weak self] event in
            guard let self, let session = self.session, self.phase == .recording else { return }
            session.chrome?.keystrokes?.handle(event)
            if event.type == .keyDown, let stroke = RecKeystroke(event: event) {
                session.events?.recordKey(stroke, event: event)
            }
        }
        input.start(mouse: mouse, keys: keys)
    }

    // MARK: The clock

    private func startTicker() {
        ticker?.invalidate()
        shownIndicator = nil
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        tick()
    }

    /// The control bar's time, and the menu bar's once a second.
    private func tick() {
        guard let session, phase == .recording || phase == .paused else { return }
        let seconds = elapsed
        session.chrome?.controls.setElapsed(seconds)
        let whole = Int(seconds)
        let paused = phase == .paused
        if shownIndicator?.seconds != whole || shownIndicator?.paused != paused {
            shownIndicator = (whole, paused)
            hooks.setIndicator(RecordingIndicator(elapsed: Double(whole), isPaused: paused))
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        if shownIndicator != nil {
            shownIndicator = nil
            hooks.setIndicator(nil)
        }
    }

    // MARK: Ending

    /// Stop: close the file and save it.
    private func finish() {
        guard let session, let engine = session.engine else {
            cancel()
            return
        }
        self.session = nil
        phase = .idle
        // Nothing after this moment is recorded: not the video, the sound or the Studio log.
        engine.timeline.cut(at: RecClock.now)
        session.events?.stop()
        let log = session.options.studioData ? session.events?.log : nil
        let anchor = session.chrome?.controls.window.frame
        tearDown(session)
        hooks.playStopSound()

        let width = session.geometry.areaSize.width
        let job = RecFinisher.Job(
            format: session.format,
            directory: session.directory,
            audioChannels: session.options.audioChannels,
            eventLog: log,
            areaWidth: width,
            videoScale: width > 0 ? engine.videoSize.width / width : CGFloat(session.geometry.videoScale),
            hudAnchor: anchor
        )
        let finisher = RecFinisher(job: job, hooks: hooks)
        let key = ObjectIdentifier(finisher)
        finishers[key] = finisher
        finisher.onDone = { [weak self] in self?.finishers[key] = nil }
        engine.finish { result in finisher.run(result) }
    }

    /// The capture stopped by itself: keep what was recorded.
    private func streamStopped(_ session: RecSession, error: Error) {
        let byUser = (error as? SCStreamError)?.code == .userStopped
            || ((error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == SCStreamError.Code.userStopped.rawValue)
        switch phase {
        case .recording, .paused:
            finish()
            if !byUser { hooks.notify("The recording stopped", error.localizedDescription, true) }
        default:
            if byUser {
                discard(session)
            } else {
                fail(session, title: "Couldn't start recording", error: error)
            }
        }
    }

    private func fail(_ session: RecSession, title: String, error: Error) {
        guard self.session === session else { return }
        discard(session)
        hooks.notify(title, error.localizedDescription, true)
    }

    /// Ends the session and deletes its files.
    private func discard(_ session: RecSession) {
        if self.session === session {
            self.session = nil
            phase = .idle
        }
        tearDown(session)
        let engine = session.engine
        session.engine = nil
        if let engine {
            engine.cancel { session.removeFiles() }
        } else {
            session.removeFiles()
        }
    }

    /// Takes everything off the screen and stops listening. Safe to call twice.
    private func tearDown(_ session: RecSession) {
        session.countdown?.dismiss()
        session.countdown = nil
        session.firstFrameTimeout?.cancel()
        session.firstFrameTimeout = nil
        input.stop()
        session.events?.stop()
        session.chrome?.close()
        session.chrome = nil
        stopTicker()
        if session.holdsDesktopIcons {
            session.holdsDesktopIcons = false
            DesktopIcons.shared.endTemporaryHide()
        }
    }

    /// Deletes temporary folders a crash or a forced quit left behind.
    static func removeLeftovers() {
        let directory = FileManager.default.temporaryDirectory
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
            let prefixes = [RecSession.folderPrefix, RecEditorExportJob.folderPrefix]
            for name in names where prefixes.contains(where: name.hasPrefix) {
                let url = directory.appendingPathComponent(name)
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, Date().timeIntervalSince(modified) < 120 { continue }
                try? fm.removeItem(at: url)
            }
        }
    }
}
