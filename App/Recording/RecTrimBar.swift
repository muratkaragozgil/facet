import AppKit

/// The editor's timeline: a filmstrip of the video framed by a start and an end handle, the parts
/// outside the selection dimmed, and the playhead. Drag a handle to trim, anywhere else to scrub.
final class RecTrimBar: NSView {
    enum Edge {
        case start, end
    }

    /// A handle moved; the player shows that moment.
    var onTrim: ((_ start: Double, _ end: Double, _ edge: Edge) -> Void)?
    /// The user scrubbed to a time.
    var onScrub: ((Double) -> Void)?
    /// A drag began or ended (the player pauses while scrubbing).
    var onDragging: ((Bool) -> Void)?

    /// Seconds.
    private(set) var duration: Double = 0
    private(set) var start: Double = 0
    private(set) var end: Double = 0
    /// Shortest selection, in seconds.
    var minimumLength: Double = 0.1
    var playhead: Double = 0 {
        didSet { if oldValue != playhead { needsDisplay = true } }
    }
    /// Frames of the video, evenly spaced, for the filmstrip.
    var thumbnails: [CGImage] = [] {
        didSet { needsDisplay = true }
    }
    /// Width / height of a filmstrip frame.
    var thumbnailAspect: CGFloat = 16.0 / 9.0

    private let handleWidth: CGFloat = 11
    private let border: CGFloat = 3
    private var dragging: Edge?
    private var scrubbing = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Trim")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 46) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Sets the video's length and selects all of it.
    func setDuration(_ seconds: Double) {
        duration = max(0, seconds)
        start = 0
        end = duration
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// Sets the selection (clamped to the video and the minimum length).
    func setRange(start newStart: Double, end newEnd: Double) {
        let length = min(minimumLength, duration)
        var s = min(max(0, newStart), duration)
        var e = min(max(0, newEnd), duration)
        if e - s < length {
            if newStart != start { s = max(0, e - length) } else { e = min(duration, s + length) }
        }
        start = s
        end = max(e, s)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Geometry

    /// Where the filmstrip is drawn.
    private var track: NSRect {
        bounds.insetBy(dx: handleWidth, dy: border)
    }

    private func x(for time: Double) -> CGFloat {
        guard duration > 0 else { return track.minX }
        return track.minX + CGFloat(time / duration) * track.width
    }

    private func time(for x: CGFloat) -> Double {
        guard track.width > 0 else { return 0 }
        return min(max(Double((x - track.minX) / track.width) * duration, 0), duration)
    }

    private func handleRect(_ edge: Edge) -> NSRect {
        switch edge {
        case .start: return NSRect(x: x(for: start) - handleWidth, y: bounds.minY, width: handleWidth, height: bounds.height)
        case .end: return NSRect(x: x(for: end), y: bounds.minY, width: handleWidth, height: bounds.height)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let track = self.track
        // Filmstrip.
        let strip = NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4)
        NSColor.black.withAlphaComponent(0.85).setFill()
        strip.fill()
        if !thumbnails.isEmpty, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            strip.addClip()
            let tileWidth = max(8, track.height * thumbnailAspect)
            let tiles = Int((track.width / tileWidth).rounded(.up))
            for index in 0..<max(tiles, 1) {
                let tile = NSRect(x: track.minX + CGFloat(index) * tileWidth, y: track.minY, width: tileWidth, height: track.height)
                let image = thumbnails[min(thumbnails.count - 1, index * thumbnails.count / max(tiles, 1))]
                context.interpolationQuality = .medium
                context.draw(image, in: Self.aspectFill(image: image, in: tile))
            }
            context.restoreGState()
        }
        guard duration > 0 else { return }

        // Outside the selection.
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSRect(x: track.minX, y: track.minY, width: max(0, x(for: start) - track.minX), height: track.height).fill()
        NSRect(x: x(for: end), y: track.minY, width: max(0, track.maxX - x(for: end)), height: track.height).fill()

        // The selection frame and its handles.
        let accent = RecStyle.accent
        let frame = NSRect(x: x(for: start) - handleWidth, y: bounds.minY, width: x(for: end) - x(for: start) + handleWidth * 2, height: bounds.height)
        let outer = NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6)
        let inner = NSBezierPath(rect: NSRect(x: x(for: start), y: bounds.minY + border, width: max(0, x(for: end) - x(for: start)), height: bounds.height - border * 2))
        outer.append(inner)
        outer.windingRule = .evenOdd
        accent.setFill()
        outer.fill()
        // Grips.
        NSColor.white.withAlphaComponent(0.9).setFill()
        for edge in [Edge.start, .end] {
            let handle = handleRect(edge)
            let grip = NSRect(x: handle.midX - 1, y: handle.midY - 7, width: 2, height: 14)
            NSBezierPath(roundedRect: grip, xRadius: 1, yRadius: 1).fill()
        }

        // Playhead.
        let px = x(for: min(max(playhead, 0), duration))
        let head = NSRect(x: px - 1, y: bounds.minY + 1, width: 2, height: bounds.height - 2)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.shadowBlurRadius = 2
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: head, xRadius: 1, yRadius: 1).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func aspectFill(image: CGImage, in rect: NSRect) -> NSRect {
        let aspect = CGFloat(image.width) / max(1, CGFloat(image.height))
        guard aspect > 0 else { return rect }
        var size = NSSize(width: rect.width, height: rect.width / aspect)
        if size.height < rect.height { size = NSSize(width: rect.height * aspect, height: rect.height) }
        return NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    // MARK: Mouse

    override func resetCursorRects() {
        guard duration > 0 else { return }
        addCursorRect(handleRect(.start).insetBy(dx: -3, dy: 0), cursor: .resizeLeftRight)
        addCursorRect(handleRect(.end).insetBy(dx: -3, dy: 0), cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        guard duration > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let startHit = handleRect(.start).insetBy(dx: -4, dy: 0).contains(point)
        let endHit = handleRect(.end).insetBy(dx: -4, dy: 0).contains(point)
        if startHit && endHit {
            // Handles touch: pick the closer one, or the one that can still move.
            dragging = abs(point.x - handleRect(.start).maxX) < abs(point.x - handleRect(.end).minX) ? .start : .end
        } else if startHit {
            dragging = .start
        } else if endHit {
            dragging = .end
        } else {
            scrubbing = true
        }
        onDragging?(true)
        drag(to: point)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        if dragging != nil || scrubbing { onDragging?(false) }
        dragging = nil
        scrubbing = false
    }

    private func drag(to point: NSPoint) {
        if let edge = dragging {
            let time = self.time(for: edge == .start ? point.x + handleWidth / 2 : point.x - handleWidth / 2)
            switch edge {
            case .start: setRange(start: min(time, end - min(minimumLength, duration)), end: end)
            case .end: setRange(start: start, end: max(time, start + min(minimumLength, duration)))
            }
            playhead = edge == .start ? start : end
            onTrim?(start, end, edge)
        } else if scrubbing {
            playhead = time(for: point.x)
            onScrub?(playhead)
        }
    }
}
