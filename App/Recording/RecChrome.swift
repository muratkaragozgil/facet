import AppKit

/// Everything on screen while recording: the outline and dimming, the control bar, the click
/// highlights, the keystroke overlay and the camera bubble. Only the last three are in the video.
final class RecChrome {
    let controls: RecControlPanel
    private(set) var clicks: RecClickOverlay?
    private(set) var keystrokes: RecKeystrokeOverlay?
    private(set) var camera: RecCameraBubble?
    private let frame: RecAreaFrame
    private let windowID: CGWindowID?
    private let showsWindows: Bool
    private var area: NSRect
    private var follower: Timer?
    private var isClosed = false

    /// `area` in AppKit global coordinates. With `showsWindows` false (tests) nothing is put on
    /// screen and no camera is opened.
    init(session: RecSession, area: NSRect, screen: NSScreen, showsWindows: Bool) {
        let options = session.options
        self.area = area
        self.showsWindows = showsWindows
        if case .window(let window) = session.target { windowID = window.windowID } else { windowID = nil }
        frame = RecAreaFrame(area: area, dimsOutside: options.dimsOutside, movable: windowID != nil)
        controls = RecControlPanel(isGIF: session.format == .gif, showsMicrophone: options.microphone)
        controls.place(near: area, on: screen)
        if options.highlightClicks { clicks = RecClickOverlay(area: area) }
        if options.showsKeystrokes { keystrokes = RecKeystrokeOverlay(area: area) }
        if options.camera, showsWindows { camera = RecCameraBubble(area: area, screen: screen) }
    }

    /// Facet windows that belong in the video.
    var recordedWindows: [NSWindow] {
        [clicks?.window, keystrokes?.window, camera?.window].compactMap { $0 }
    }

    /// Every window this chrome made, for tests.
    var allWindows: [NSWindow] {
        frame.windows + recordedWindows + [controls.window]
    }

    func show() {
        guard showsWindows, !isClosed else { return }
        frame.show()
        clicks?.show()
        keystrokes?.show()
        camera?.show()
        controls.show()
        if let windowID { follow(windowID) }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        follower?.invalidate()
        follower = nil
        frame.close()
        clicks?.close()
        keystrokes?.close()
        camera?.close()
        controls.close()
    }

    /// Keeps the outline on a window that moves or resizes.
    private func follow(_ windowID: CGWindowID) {
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            guard let frame = RecWindowFrame.current(windowID) else { return }
            let rect = Coordinates.appKitRect(fromCG: frame)
            guard rect != self.area else { return }
            self.area = rect
            self.frame.update(area: rect)
        }
        RunLoop.main.add(timer, forMode: .common)
        follower = timer
    }
}
