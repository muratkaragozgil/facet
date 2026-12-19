import AppKit
import QuartzCore

/// Click highlights: a transparent, click-through window over the recorded area that draws an
/// expanding, fading circle at each click. It is part of the video.
final class RecClickOverlay {
    let window: RecPanel
    private let root: CALayer
    private let color: NSColor
    private let style: ClickHighlightStyle
    private let diameter: CGFloat

    /// `area` in AppKit global coordinates.
    init(area: NSRect) {
        color = Prefs.clickColor
        style = Prefs.clickStyle
        diameter = CGFloat(Prefs.clickSize)
        window = RecPanel(contentRect: area, level: .recOverlay, passesMouse: true)
        let view = NSView(frame: NSRect(origin: .zero, size: area.size))
        view.wantsLayer = true
        root = view.layer ?? CALayer()
        window.contentView = view
    }

    func show() { window.orderFrontRegardless() }

    func close() { window.orderOut(nil) }

    func highlight(_ event: NSEvent) {
        let global = RecClock.location(of: event)
        let point = CGPoint(x: global.x - window.frame.minX, y: global.y - window.frame.minY)
        guard CGRect(origin: .zero, size: window.frame.size).insetBy(dx: -diameter / 2, dy: -diameter / 2).contains(point) else { return }

        let layer = CAShapeLayer()
        layer.contentsScale = window.backingScaleFactor
        layer.frame = CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2, width: diameter, height: diameter)
        let inset: CGFloat = style == .outline ? 2 : 1
        layer.path = CGPath(ellipseIn: layer.bounds.insetBy(dx: inset, dy: inset), transform: nil)
        switch style {
        case .filled:
            layer.fillColor = color.withAlphaComponent(0.45).cgColor
            layer.strokeColor = color.withAlphaComponent(0.9).cgColor
            layer.lineWidth = 1.5
        case .outline:
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = 3
        }
        // A secondary click gets a ring inside, so it reads differently.
        if event.type != .leftMouseDown {
            let ring = CAShapeLayer()
            ring.frame = layer.bounds
            ring.path = CGPath(ellipseIn: layer.bounds.insetBy(dx: diameter * 0.28, dy: diameter * 0.28), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = color.cgColor
            ring.lineWidth = 2
            layer.addSublayer(ring)
        }
        layer.opacity = 0
        root.addSublayer(layer)

        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.35
        grow.toValue = 1.0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, 1.0, 1.0, 0.0]
        fade.keyTimes = [0, 0.12, 0.5, 1]
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.6
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        layer.add(group, forKey: "click")
        CATransaction.commit()
    }
}

/// The keystroke overlay: a transparent, click-through window over the recorded area with a HUD
/// bubble showing what's typed and pressed. It is part of the video.
final class RecKeystrokeOverlay {
    let window: RecPanel
    private let bubble: RecKeystrokeBubble
    private let position: KeystrokePosition
    private let onlyShortcuts: Bool
    private var buffer = RecKeystrokeBuffer()
    private var hideWork: DispatchWorkItem?

    /// `area` in AppKit global coordinates.
    init(area: NSRect) {
        position = Prefs.keystrokePosition
        onlyShortcuts = Prefs.keystrokeOnlyShortcuts
        window = RecPanel(contentRect: area, level: .recOverlay, passesMouse: true)
        let view = NSView(frame: NSRect(origin: .zero, size: area.size))
        view.wantsLayer = true
        bubble = RecKeystrokeBubble(theme: Prefs.keystrokeTheme, size: CGFloat(Prefs.keystrokeSize))
        bubble.alphaValue = 0
        view.addSubview(bubble)
        window.contentView = view
    }

    func show() { window.orderFrontRegardless() }

    func close() {
        hideWork?.cancel()
        window.orderOut(nil)
    }

    /// A key press or modifier change from the global monitor.
    func handle(_ event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        let changed: Bool
        switch event.type {
        case .keyDown:
            guard let stroke = RecKeystroke(event: event) else { return }
            changed = buffer.add(stroke, at: now, onlyShortcuts: onlyShortcuts)
        case .flagsChanged:
            changed = buffer.modifiersChanged(event.modifierFlags, at: now)
        default:
            return
        }
        guard changed else { return }
        if let text = buffer.text {
            present(text, keepsUp: isModifiersOnly)
        } else {
            hide(after: 0.2)
        }
    }

    private var isModifiersOnly: Bool {
        if case .modifiers = buffer.content { return true }
        return false
    }

    private func present(_ text: String, keepsUp: Bool) {
        guard let container = window.contentView else { return }
        let bounds = container.bounds
        let margin = max(16, min(56, bounds.height * 0.07))
        let size = bubble.update(text: text, maxWidth: bounds.width - margin * 2)
        let x: CGFloat
        switch position {
        case .bottomLeft: x = margin
        case .bottomRight: x = bounds.width - margin - size.width
        case .bottomCenter, .topCenter: x = (bounds.width - size.width) / 2
        }
        let y = position == .topCenter ? bounds.height - margin - size.height : margin
        bubble.frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)

        hideWork?.cancel()
        if bubble.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                bubble.animator().alphaValue = 1
            }
        }
        // Held modifiers stay until released; everything else fades after a moment.
        if !keepsUp { hide(after: RecKeystrokeBuffer.holdTime) }
    }

    private func hide(after delay: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.buffer.clear()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                self.bubble.animator().alphaValue = 0
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// The rounded HUD bubble of the keystroke overlay.
final class RecKeystrokeBubble: NSView {
    private let label = NSTextField(labelWithString: "")
    private let padding: NSSize

    init(theme: HUDTheme, size: CGFloat) {
        padding = NSSize(width: 16 * size, height: 9 * size)
        super.init(frame: .zero)
        wantsLayer = true
        guard let layer else { return }
        layer.cornerRadius = 11 * size
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: -2)
        switch theme {
        case .dark:
            layer.backgroundColor = NSColor(white: 0.08, alpha: 0.84).cgColor
            label.textColor = .white
        case .light:
            layer.backgroundColor = NSColor(white: 0.98, alpha: 0.94).cgColor
            layer.borderColor = NSColor(white: 0, alpha: 0.12).cgColor
            layer.borderWidth = 1
            label.textColor = NSColor(white: 0.1, alpha: 1)
        }
        let base = NSFont.systemFont(ofSize: (24 * size).rounded(), weight: .medium)
        label.font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: base.pointSize) } ?? base
        label.lineBreakMode = .byTruncatingHead
        label.maximumNumberOfLines = 1
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Sets the text and returns the bubble's size.
    func update(text: String, maxWidth: CGFloat) -> NSSize {
        label.stringValue = text
        // Symbols like ⌘ come from a fallback font that the label's own size underestimates.
        let measured = label.attributedStringValue.size()
        let natural = NSSize(
            width: max(label.intrinsicContentSize.width, measured.width) + 6,
            height: max(label.intrinsicContentSize.height, measured.height)
        )
        let labelWidth = min(ceil(natural.width), max(40, maxWidth - padding.width * 2))
        let size = NSSize(width: labelWidth + padding.width * 2, height: ceil(natural.height) + padding.height * 2)
        label.frame = NSRect(x: padding.width, y: padding.height, width: labelWidth, height: ceil(natural.height))
        return size
    }
}
