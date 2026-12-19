import AppKit

/// Global mouse and keyboard monitors, shared by the click highlights, the keystroke overlay and
/// the Studio event log. Key events need Accessibility permission; mouse clicks don't. Handlers
/// run on the main thread.
final class RecInputMonitor {
    var onMouseDown: ((NSEvent) -> Void)?
    /// Key presses and modifier changes.
    var onKeyEvent: ((NSEvent) -> Void)?

    private var monitors: [Any] = []
    private(set) var isRunning = false

    func start(mouse: Bool, keys: Bool) {
        stop()
        isRunning = true
        if mouse, let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] event in self?.onMouseDown?(event) }
        ) {
            monitors.append(monitor)
        }
        if keys, Permissions.hasAccessibility, let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.keyDown, .flagsChanged],
            handler: { [weak self] event in self?.onKeyEvent?(event) }
        ) {
            monitors.append(monitor)
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        isRunning = false
    }

    deinit { stop() }
}

/// Collects what Studio needs besides the pixels: cursor positions (about 60 a second, only when
/// they change), clicks and keys, timed on the recording's clock so paused stretches are left out.
final class RecEventRecorder {
    private let timeline: RecTimeline
    private let mapper: RecPointMapper
    private let areaSize: CGSize
    private let scale: Double
    private let cursorHidden: Bool
    private var cursor: [RecordingEventLog.CursorSample] = []
    private var clicks: [RecordingEventLog.Click] = []
    private var keys: [RecordingEventLog.Key] = []
    private var timer: Timer?
    private var lastPosition: CGPoint?

    /// `scale` is video pixels per point; `cursorHidden` says the cursor isn't in the video.
    init(timeline: RecTimeline, mapper: RecPointMapper, areaSize: CGSize, scale: Double, cursorHidden: Bool) {
        self.timeline = timeline
        self.mapper = mapper
        self.areaSize = areaSize
        self.scale = scale
        self.cursorHidden = cursorHidden
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.sampleCursor() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sampleCursor()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func recordClick(_ event: NSEvent) {
        guard let time = timeline.mediaTime(at: RecClock.time(of: event)),
              let point = mapper.localPoint(RecClock.location(of: event)) else { return }
        let button: Int
        switch event.type {
        case .leftMouseDown: button = 0
        case .rightMouseDown: button = 1
        default: button = 2
        }
        clicks.append(.init(t: time.seconds, x: Double(point.x), y: Double(point.y), button: button))
    }

    func recordKey(_ stroke: RecKeystroke, event: NSEvent) {
        guard let time = timeline.mediaTime(at: RecClock.time(of: event)) else { return }
        let text = stroke.logText
        guard !text.isEmpty else { return }
        keys.append(.init(t: time.seconds, text: text, isShortcut: stroke.isShortcut))
    }

    var log: RecordingEventLog {
        RecordingEventLog(
            areaSize: areaSize, scale: scale, cursorHiddenInVideo: cursorHidden,
            cursor: cursor, clicks: clicks, keys: keys
        )
    }

    private func sampleCursor() {
        guard let time = timeline.mediaTime(at: RecClock.now),
              let point = mapper.localPoint(NSEvent.mouseLocation) else { return }
        if let last = lastPosition, abs(last.x - point.x) < 0.01, abs(last.y - point.y) < 0.01 { return }
        lastPosition = point
        cursor.append(.init(t: time.seconds, x: Double(point.x), y: Double(point.y)))
    }
}
