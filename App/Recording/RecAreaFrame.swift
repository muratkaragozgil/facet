import AppKit

/// The thin outline around the recorded area and, optionally, the dimming outside it. Both let
/// clicks through and, as Facet windows, are left out of the video. For a window recording the
/// outline follows the window (`update(area:)`).
final class RecAreaFrame {
    private var panels: [(panel: RecPanel, view: RecAreaFrameView, screen: NSRect)] = []

    /// `area` in AppKit global coordinates. `movable`: the area can move to another screen later,
    /// so every screen gets a panel.
    init(area: NSRect, dimsOutside: Bool, movable: Bool = false) {
        for screen in NSScreen.screens {
            let holdsArea = screen.frame.intersects(area)
            guard dimsOutside || holdsArea || movable else { continue }
            let panel = RecPanel(contentRect: screen.frame, level: .recFrame, passesMouse: true)
            let view = RecAreaFrameView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.dims = dimsOutside
            panel.contentView = view
            panels.append((panel, view, screen.frame))
        }
        update(area: area)
    }

    /// Moves the outline (and the hole in the dimming) to `area`.
    func update(area: NSRect) {
        for entry in panels {
            let hole = entry.screen.intersects(area) ? area.offsetBy(dx: -entry.screen.minX, dy: -entry.screen.minY) : nil
            guard entry.view.hole != hole else { continue }
            entry.view.hole = hole
            entry.view.needsDisplay = true
        }
    }

    /// The panels, for tests and for keeping them out of the video.
    var windows: [NSWindow] { panels.map(\.panel) }

    func show() {
        panels.forEach { $0.panel.orderFrontRegardless() }
    }

    func close() {
        panels.forEach { $0.panel.orderOut(nil) }
        panels.removeAll()
    }
}

private final class RecAreaFrameView: NSView {
    var dims = false
    /// The recorded area in this view's coordinates.
    var hole: NSRect?

    override func draw(_ dirtyRect: NSRect) {
        if dims {
            NSColor.black.withAlphaComponent(0.35).setFill()
            let shade = NSBezierPath(rect: bounds)
            if let hole { shade.append(NSBezierPath(rect: hole)) }
            shade.windingRule = .evenOdd
            shade.fill()
        }
        guard let hole else { return }
        // A white line just outside the area with a dark edge, visible on any background.
        let line = hole.insetBy(dx: -1, dy: -1)
        NSColor.black.withAlphaComponent(0.45).setStroke()
        let outer = NSBezierPath(rect: line.insetBy(dx: -1.25, dy: -1.25))
        outer.lineWidth = 1
        outer.stroke()
        NSColor.white.withAlphaComponent(0.92).setStroke()
        let inner = NSBezierPath(rect: line)
        inner.lineWidth = 1.5
        inner.stroke()
    }
}
