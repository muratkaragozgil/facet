import AppKit

/// Runs every capture mode: picks what to capture, captures it and hands it to the pipeline.
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    /// True from the moment a capture starts until its result is handed off.
    private(set) var isBusy = false

    private func begin() -> Bool {
        if isBusy || SelectionSession.isActive { return false }
        if Features.recording?.isRecording == true || Features.scrolling?.isCapturing == true { return false }
        guard Permissions.ensureScreenRecording() else { return false }
        isBusy = true
        return true
    }

    private func end() {
        isBusy = false
    }

    /// Hides desktop icons first when Settings asks for it.
    private func withDesktopIconsHidden(_ body: @escaping (_ done: @escaping () -> Void) -> Void) {
        if Prefs.hideDesktopIconsWhileCapturing {
            DesktopIcons.shared.beginTemporaryHide {
                body { DesktopIcons.shared.endTemporaryHide() }
            }
        } else {
            body {}
        }
    }

    // MARK: Modes

    func captureArea(action: AfterCaptureAction? = nil) {
        guard begin() else { return }
        withDesktopIconsHidden { done in
            SelectionSession.begin(SelectionOptions(purpose: .screenshot)) { outcome in
                self.handle(outcome, kind: .area, action: action, done: done)
            }
        }
    }

    func captureWindow(action: AfterCaptureAction? = nil) {
        guard begin() else { return }
        withDesktopIconsHidden { done in
            var options = SelectionOptions(purpose: .screenshot)
            options.startsInWindowMode = true
            SelectionSession.begin(options) { outcome in
                self.handle(outcome, kind: .window, action: action, done: done)
            }
        }
    }

    func captureFullscreen(action: AfterCaptureAction? = nil) {
        guard begin() else { return }
        let screen = NSScreen.underMouse
        withDesktopIconsHidden { [weak self] done in
            self?.captureLive(CaptureRegion.fullScreen(screen), isFullScreen: true, kind: .fullscreen, action: action, done: done)
        }
    }

    func capturePreviousArea(action: AfterCaptureAction? = nil) {
        guard let region = Prefs.lastRegion, region.isValid else {
            captureArea(action: action)
            return
        }
        guard begin() else { return }
        withDesktopIconsHidden { [weak self] done in
            self?.captureLive(region, isFullScreen: false, kind: .area, action: action, done: done)
        }
    }

    /// One shortcut for everything: select, adjust, then pick what to do from the toolbar.
    func allInOne() {
        guard begin() else { return }
        withDesktopIconsHidden { done in
            var options = SelectionOptions(purpose: .allInOne)
            options.adjustable = true
            options.actions = [.screenshot, .copy, .save, .annotate, .pin, .text, .scrolling, .recordVideo, .recordGIF]
            if Prefs.rememberAllInOneSelection { options.initialRegion = Prefs.lastAllInOneRegion }
            SelectionSession.begin(options) { outcome in
                if case .action(_, let region, _) = outcome, Prefs.rememberAllInOneSelection {
                    Prefs.lastAllInOneRegion = region
                }
                switch outcome {
                case .action(.scrolling, let region, _):
                    done(); self.end()
                    Features.scrolling?.start(region: region)
                case .action(.recordVideo, let region, _):
                    done(); self.end()
                    Features.recording?.start(region: region, format: .video)
                case .action(.recordGIF, let region, _):
                    done(); self.end()
                    Features.recording?.start(region: region, format: .gif)
                case .action(.text, let region, let frozen):
                    self.recognizeText(region: region, frozen: frozen, done: done)
                case .action(let action, let region, let frozen):
                    self.handle(.area(region, frozen: frozen), kind: .area, action: CaptureCoordinator.afterAction(for: action), done: done)
                default:
                    self.handle(outcome, kind: .area, action: nil, done: done)
                }
            }
        }
    }

    /// Pick an area (or click for the whole screen), wait for the timer, then capture it live.
    func selfTimer(seconds: Int = Prefs.selfTimerSeconds) {
        guard begin() else { return }
        var options = SelectionOptions(purpose: .selfTimer)
        options.freeze = false
        options.clickSelectsScreen = true
        SelectionSession.begin(options) { [weak self] outcome in
            guard let self else { return }
            let target: (CaptureRegion, Bool)?
            var window: WindowTarget?
            switch outcome {
            case .area(let region, _): target = (region, false)
            case .screen(let id, _): target = NSScreen.with(displayID: id).map { (CaptureRegion.fullScreen($0), true) }
            case .window(let info): target = nil; window = info
            default: target = nil
            }
            guard target != nil || window != nil else { self.end(); return }
            let screen = target?.0.screen ?? window?.screen ?? NSScreen.underMouse
            CountdownHUD.run(seconds: seconds, on: screen) { [weak self] completed in
                guard let self else { return }
                guard completed else { self.end(); return }
                self.withDesktopIconsHidden { done in
                    if let window {
                        self.captureWindowTarget(window, action: nil, done: done)
                    } else if let (region, full) = target {
                        self.captureLive(region, isFullScreen: full, kind: full ? .fullscreen : .area, action: nil, done: done)
                    }
                }
            }
        }
    }

    /// OCR: select, recognize, copy.
    func captureText() {
        guard begin() else { return }
        var options = SelectionOptions(purpose: .text)
        options.freeze = true
        SelectionSession.begin(options) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .area(let region, let frozen):
                self.recognizeText(region: region, frozen: frozen, done: {})
            case .window(let info):
                Task {
                    let shot = try? await ScreenCaptureService.shared.captureWindow(info.windowID)
                    await MainActor.run {
                        self.end()
                        if let shot { TextRecognizer.copyText(from: shot.image) } else { Toast.error("Couldn't capture that window") }
                    }
                }
            default:
                self.end()
            }
        }
    }

    func scrollingCapture() {
        guard !isBusy, !SelectionSession.isActive else { return }
        guard let scrolling = Features.scrolling else { Toast.error("Scrolling Capture isn't available"); return }
        scrolling.startInteractive()
    }

    func record(format: RecordingFormat) {
        guard let recording = Features.recording else { Toast.error("Recording isn't available"); return }
        if recording.isRecording {
            recording.stop()
            return
        }
        guard !isBusy, !SelectionSession.isActive else { return }
        recording.startInteractive(format: format)
    }

    // MARK: Handling outcomes

    private func handle(_ outcome: SelectionOutcome, kind: CaptureKind, action: AfterCaptureAction?, done: @escaping () -> Void) {
        switch outcome {
        case .cancelled:
            done()
            end()
        case .area(let region, let frozen):
            Prefs.lastRegion = region
            if let frozen {
                finish(image: frozen, scale: region.scale, kind: kind, action: action, done: done)
            } else {
                captureLive(region, isFullScreen: false, kind: kind, action: action, done: done)
            }
        case .action(let picked, let region, let frozen):
            Prefs.lastRegion = region
            let after = action ?? CaptureCoordinator.afterAction(for: picked)
            if let frozen {
                finish(image: frozen, scale: region.scale, kind: kind, action: after, done: done)
            } else {
                captureLive(region, isFullScreen: false, kind: kind, action: after, done: done)
            }
        case .screen(let id, let frozen):
            guard let screen = NSScreen.with(displayID: id) else { done(); end(); return }
            if let frozen {
                finish(image: frozen, scale: screen.backingScaleFactor, kind: .fullscreen, action: action, done: done)
            } else {
                captureLive(CaptureRegion.fullScreen(screen), isFullScreen: true, kind: .fullscreen, action: action, done: done)
            }
        case .window(let info):
            captureWindowTarget(info, action: action, done: done)
        }
    }

    private func captureLive(_ region: CaptureRegion, isFullScreen: Bool, kind: CaptureKind, action: AfterCaptureAction?, done: @escaping () -> Void) {
        Task { [weak self] in
            do {
                let shot = try await ScreenCaptureService.shared.capture(
                    displayID: region.displayID,
                    rect: isFullScreen ? nil : region.rect,
                    showsCursor: Prefs.captureCursor
                )
                await MainActor.run { self?.finish(image: shot.image, scale: shot.scale, kind: kind, action: action, done: done) }
            } catch {
                await MainActor.run {
                    done()
                    self?.end()
                    Toast.error("Couldn't capture the screen", detail: error.localizedDescription)
                }
            }
        }
    }

    private func captureWindowTarget(_ info: WindowTarget, action: AfterCaptureAction?, done: @escaping () -> Void) {
        let style = BackgroundStyle.windowCapture
        let displayID = info.screen?.displayID ?? NSScreen.underMouse.displayID
        Task { [weak self] in
            do {
                let shot = try await ScreenCaptureService.shared.captureWindow(info.windowID)
                var wallpaper: CGImage?
                if style.fill == .wallpaper { wallpaper = await ScreenCaptureService.shared.wallpaper(displayID: displayID) }
                let needsBackground = style.fill != .none || style.shadow > 0
                let image = needsBackground
                    ? (BackgroundRenderer.render(shot.image, scale: shot.scale, style: style, wallpaper: wallpaper) ?? shot.image)
                    : shot.image
                await MainActor.run { self?.finish(image: image, scale: shot.scale, kind: .window, action: action, done: done) }
            } catch {
                await MainActor.run {
                    done()
                    self?.end()
                    Toast.error("Couldn't capture the window", detail: error.localizedDescription)
                }
            }
        }
    }

    private func recognizeText(region: CaptureRegion, frozen: CGImage?, done: @escaping () -> Void) {
        if let frozen {
            done()
            end()
            TextRecognizer.copyText(from: frozen)
            return
        }
        Task { [weak self] in
            let shot = try? await ScreenCaptureService.shared.capture(region: region)
            await MainActor.run {
                done()
                self?.end()
                if let shot { TextRecognizer.copyText(from: shot.image) } else { Toast.error("Couldn't capture the screen") }
            }
        }
    }

    private func finish(image: CGImage, scale: CGFloat, kind: CaptureKind, action: AfterCaptureAction?, done: @escaping () -> Void) {
        done()
        end()
        CapturePipeline.shared.handle(image: image, scale: scale, kind: kind, action: action)
    }

    static func afterAction(for action: SelectionAction) -> AfterCaptureAction? {
        switch action {
        case .copy: return .copy
        case .save: return .save
        case .annotate: return .annotate
        case .pin: return .pin
        default: return nil
        }
    }

    // MARK: Opening files

    /// Opens images and projects in Annotate, videos in the video editor.
    func open(fileURL url: URL) {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "mov", "m4v"].contains(ext) {
            Features.recording?.openEditor(videoURL: url, item: nil)
        } else {
            Features.annotate?.open(fileURL: url)
        }
    }

    /// Asks for an image or project and opens it in Annotate.
    func openFilePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie, .init(exportedAs: "io.target1m.facet.project")]
        panel.allowsMultipleSelection = true
        AppActivation.activate()
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(open(fileURL:))
    }

    /// Pins the image on the clipboard.
    func pinClipboard() {
        let pasteboard = NSPasteboard.general
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff), let loaded = CGImage.load(data: data) {
            PinController.shared.pin(image: loaded.image, scale: loaded.scale)
        } else if let url = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first, let loaded = CGImage.load(from: url) {
            PinController.shared.pin(image: loaded.image, scale: loaded.scale)
        } else {
            Toast.error("No image on the clipboard")
        }
    }
}

// MARK: - Countdown

/// Big seconds countdown in the middle of a screen (self-timer). Esc cancels.
final class CountdownHUD {
    private static var current: CountdownHUD?

    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var remaining: Int
    private var timer: Timer?
    private var monitor: Any?
    private let completion: (Bool) -> Void

    static func run(seconds: Int, on screen: NSScreen, completion: @escaping (Bool) -> Void) {
        current?.stop(completed: false)
        let hud = CountdownHUD(seconds: seconds, screen: screen, completion: completion)
        current = hud
        hud.start()
    }

    private init(seconds: Int, screen: NSScreen, completion: @escaping (Bool) -> Void) {
        remaining = max(1, seconds)
        self.completion = completion
        let size = NSSize(width: 150, height: 150)
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2, width: size.width, height: size.height)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.state = .active
        background.appearance = NSAppearance(named: .darkAqua)
        background.wantsLayer = true
        background.layer?.cornerRadius = 32
        label.font = .monospacedDigitSystemFont(ofSize: 72, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 28, width: size.width, height: 90)
        background.addSubview(label)
        panel.contentView = background
    }

    private func start() {
        label.stringValue = "\(remaining)"
        panel.orderFrontRegardless()
        Sounds.tick()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.stop(completed: false) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.remaining -= 1
            if self.remaining <= 0 {
                self.stop(completed: true)
            } else {
                self.label.stringValue = "\(self.remaining)"
                Sounds.tick()
            }
        }
    }

    private func stop(completed: Bool) {
        timer?.invalidate()
        timer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel.orderOut(nil)
        if CountdownHUD.current === self { CountdownHUD.current = nil }
        // Let the HUD leave the screen before a capture.
        DispatchQueue.main.asyncAfter(deadline: .now() + (completed ? 0.15 : 0)) { [completion] in completion(completed) }
    }
}
