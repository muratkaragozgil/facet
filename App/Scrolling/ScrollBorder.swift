import AppKit

/// A frame around the captured area while a session runs. It lets every click and scroll through
/// to the app underneath, and as a Facet window it never shows up in the frames. Violet normally,
/// orange while something needs the user's attention.
final class ScrollBorder {
    private let panel: NSPanel
    private let view: ScrollBorderView

    /// `area` in AppKit global coordinates, on `screen`.
    init(area: NSRect, screen: NSScreen) {
        let outset: CGFloat = 4
        let frame = area.insetBy(dx: -outset, dy: -outset).intersection(screen.frame)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(frame, display: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        view = ScrollBorderView(frame: NSRect(origin: .zero, size: frame.size))
        view.area = area.offsetBy(dx: -frame.minX, dy: -frame.minY)
        panel.contentView = view
    }

    var isWarning: Bool {
        get { view.isWarning }
        set { view.isWarning = newValue }
    }

    func show() { panel.orderFrontRegardless() }

    func close() { panel.orderOut(nil) }
}

final class ScrollBorderView: NSView {
    /// The captured area in this view's coordinates.
    var area: NSRect = .zero {
        didSet { needsDisplay = true }
    }

    var isWarning = false {
        didSet { if isWarning != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Just outside the area; where the area meets the screen edge, just inside it.
        let width: CGFloat = 2
        let line = area.insetBy(dx: -width / 2 - 0.5, dy: -width / 2 - 0.5)
            .intersection(bounds.insetBy(dx: width / 2, dy: width / 2))
        guard !line.isNull, line.width > 0, line.height > 0 else { return }

        // A dark hairline outside keeps the line visible on light content.
        NSColor.black.withAlphaComponent(0.35).setStroke()
        let shadow = NSBezierPath(rect: line.insetBy(dx: -1.5, dy: -1.5).intersection(bounds.insetBy(dx: 0.5, dy: 0.5)))
        shadow.lineWidth = 1
        shadow.stroke()

        let color = isWarning ? NSColor.systemOrange : ScrollHUDView.accent
        color.setStroke()
        let path = NSBezierPath(rect: line)
        path.lineWidth = width
        path.stroke()
    }
}
