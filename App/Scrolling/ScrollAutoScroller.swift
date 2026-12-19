import AppKit
import CoreGraphics
import QuartzCore

/// Scrolls the captured area by itself: pixel-unit scroll-wheel events at the area's center, about
/// 30 a second at a steady pace. Posting events needs Accessibility permission; the session checks
/// it before starting.
///
/// It slows down when frames show big jumps or can't be matched, and stops by itself when the
/// content stopped moving for a while (the end of the page), when the stitcher lost track, or at
/// the length limit. Scroll events go to the window under the pointer, so the pointer is moved to
/// the area's center when auto-scroll starts, and posting pauses while the pointer is elsewhere.
final class ScrollAutoScroller {
    enum StopReason: Equatable {
        /// Nothing moved for `endAfter` seconds of scrolling.
        case reachedEnd
        /// Frames couldn't be matched any more.
        case lost
        /// The result reached its maximum length.
        case limitReached
        /// macOS refused to make the events.
        case failed
    }

    /// How events reach the system; replaced in tests.
    struct EventPoster {
        /// The pointer location in CG global coordinates.
        var pointerLocation: () -> CGPoint?
        /// Moves the pointer (CG global coordinates).
        var movePointer: (CGPoint) -> Void
        /// Posts one scroll-wheel event in pixels at a point (CG global coordinates). Negative
        /// values scroll towards the end: down, or right.
        var scroll: (_ vertical: Int32, _ horizontal: Int32, _ point: CGPoint) -> Bool

        static let system = EventPoster(
            pointerLocation: { CGEvent(source: nil)?.location },
            movePointer: { point in
                CGWarpMouseCursorPosition(point)
                // A warp freezes the pointer briefly; reconnect it to the mouse right away.
                CGAssociateMouseAndMouseCursorPosition(1)
            },
            scroll: { vertical, horizontal, point in
                guard let event = CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                    wheel1: vertical, wheel2: horizontal, wheel3: 0
                ) else { return false }
                event.location = point
                event.post(tap: .cghidEventTap)
                return true
            }
        )
    }

    /// Ticks per second.
    static let tickRate: Double = 30
    /// Seconds without movement, while scrolling, that mean the end of the page. Generous enough
    /// for pages that load more content when they reach the bottom.
    static let endAfter: Double = 2.0

    /// Called once when it stops by itself (not after `stop()`).
    var onStop: ((StopReason) -> Void)?
    /// Called when posting pauses because the pointer left the area, and when it resumes.
    var onPauseChange: ((Bool) -> Void)?

    /// The area in CG global coordinates.
    let area: CGRect
    let axis: ScrollStitcher.Axis
    /// Points per second at full speed.
    let speed: Double
    private let poster: EventPoster
    private let clock: () -> Double

    private(set) var isRunning = false
    private(set) var isPaused = false
    /// Fraction of `speed` in use; lowered when frames jump too far.
    private(set) var pace: Double = 1
    private var timer: Timer?
    private var lastTick: Double = 0
    private var lastProgress: Double = 0
    private var remainder: Double = 0
    /// Points posted since the last movement was seen.
    private(set) var postedSinceProgress: Double = 0

    /// `area` in CG global coordinates; `axis` decides the direction.
    init(area: CGRect, axis: ScrollStitcher.Axis, poster: EventPoster = .system, clock: @escaping () -> Double = CACurrentMediaTime) {
        self.area = area
        self.axis = axis
        self.poster = poster
        self.clock = clock
        speed = Self.speed(forViewport: axis == .vertical ? area.height : area.width)
    }

    /// Full speed for a viewport of `length` points: a bit more than the viewport per second, so a
    /// frame (at 12 a second) moves a tenth of it and consecutive frames overlap by far.
    static func speed(forViewport length: CGFloat) -> Double {
        min(1500, max(200, Double(length) * 1.2))
    }

    /// Where events go: the center of the area.
    var eventPoint: CGPoint { CGPoint(x: area.midX, y: area.midY) }

    // MARK: Running

    /// Starts posting events. `runsTimer` false leaves ticking to the caller (tests).
    func start(runsTimer: Bool = true) {
        guard !isRunning else { return }
        isRunning = true
        isPaused = false
        pace = 1
        remainder = 0
        postedSinceProgress = 0
        let now = clock()
        lastTick = now
        lastProgress = now
        if let pointer = poster.pointerLocation(), !insideArea(pointer) {
            poster.movePointer(eventPoint)
        }
        guard runsTimer else { return }
        let timer = Timer(timeInterval: 1 / Self.tickRate, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops without calling `onStop`.
    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }

    private func stop(because reason: StopReason) {
        guard isRunning else { return }
        stop()
        onStop?(reason)
    }

    /// One step: checks the pointer and the end of the page, then posts this step's distance.
    func tick() {
        guard isRunning else { return }
        let now = clock()
        let elapsed = min(max(0, now - lastTick), 0.1)
        lastTick = now

        let outside = poster.pointerLocation().map { !insideArea($0) } ?? false
        if outside != isPaused {
            isPaused = outside
            // Time spent paused doesn't count towards the end of the page.
            lastProgress = now
            postedSinceProgress = 0
            onPauseChange?(outside)
        }
        if isPaused { return }

        if now - lastProgress >= Self.endAfter, postedSinceProgress >= 40 {
            stop(because: .reachedEnd)
            return
        }

        remainder += speed * pace * elapsed
        let step = Int32(min(remainder.rounded(.down), 2000))
        guard step > 0 else { return }
        remainder -= Double(step)
        let posted = axis == .vertical
            ? poster.scroll(-step, 0, eventPoint)
            : poster.scroll(0, -step, eventPoint)
        guard posted else {
            stop(because: .failed)
            return
        }
        postedSinceProgress += Double(step)
    }

    /// What the last frame showed: movement keeps it going, big jumps slow it down, and it stops
    /// when the stitcher lost track or reached its limit.
    func note(_ status: ScrollFrameProcessor.Status) {
        guard isRunning else { return }
        if status.isLimitReached {
            stop(because: .limitReached)
            return
        }
        if status.isLost {
            stop(because: .lost)
            return
        }
        switch status.result {
        case .moved(let shift) where shift > 0:
            lastProgress = clock()
            postedSinceProgress = 0
            // Frames should overlap by far; slow down when one jumped more than 40% of the view.
            if status.frameLength > 0, Double(shift) > Double(status.frameLength) * 0.4 {
                pace = max(0.3, pace * 0.75)
            } else if status.frameLength > 0, Double(shift) < Double(status.frameLength) * 0.25 {
                pace = min(1, pace * 1.05)
            }
        case .unmatched:
            pace = max(0.3, pace * 0.6)
        default:
            break
        }
    }

    private func insideArea(_ point: CGPoint) -> Bool {
        area.insetBy(dx: 2, dy: 2).contains(point)
    }

    // MARK: Coordinates

    /// A display-local rect (points, origin at the display's top-left, y down) in CG global
    /// coordinates (origin at the top-left of the primary display, y down). `screenFrame` is the
    /// display's AppKit frame (origin at the bottom-left of the primary display, y up).
    static func cgGlobalRect(displayLocal rect: CGRect, screenFrame: NSRect, primaryHeight: CGFloat) -> CGRect {
        let displayTop = primaryHeight - screenFrame.maxY
        return CGRect(x: screenFrame.minX + rect.minX, y: displayTop + rect.minY, width: rect.width, height: rect.height)
    }
}
