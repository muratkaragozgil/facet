import AppKit

/// The panel beside the captured area: a live preview of the stitched image, its size in pixels,
/// what to do next, the Auto-scroll toggle, Cancel and Done. It never takes keyboard focus (the app
/// being captured keeps it), can be dragged anywhere, and as a Facet window is never in the frames.
final class ScrollHUD {
    let view: ScrollHUDView
    private let panel: ScrollHUDPanel

    init() {
        view = ScrollHUDView()
        let size = view.fittingSize
        view.frame = NSRect(origin: .zero, size: size)
        panel = ScrollHUDPanel(contentRect: NSRect(origin: .zero, size: size))
        panel.contentView = view
    }

    /// Puts the panel beside `area` (AppKit global coordinates), outside it where there's room.
    func place(beside area: NSRect, on screen: NSScreen) {
        let frame = Self.frame(size: panel.frame.size, beside: area, within: screen.visibleFrame)
        panel.setFrameOrigin(frame.origin)
    }

    func show() { panel.orderFrontRegardless() }

    func close() { panel.orderOut(nil) }

    // MARK: Placement

    /// Where a panel of `size` goes: right of the area, else left, below, above, and inside the
    /// area's bottom-right corner when it fits nowhere outside. All in AppKit global coordinates.
    static func frame(size: NSSize, beside area: NSRect, within visible: NSRect, gap: CGFloat = 12) -> NSRect {
        let margin: CGFloat = 6
        let bounds = visible.insetBy(dx: margin, dy: margin)

        func clampedX(_ x: CGFloat) -> CGFloat { min(max(x, bounds.minX), bounds.maxX - size.width) }
        func clampedY(_ y: CGFloat) -> CGFloat { min(max(y, bounds.minY), bounds.maxY - size.height) }
        func fits(_ rect: NSRect) -> Bool {
            rect.minX >= bounds.minX - 0.5 && rect.maxX <= bounds.maxX + 0.5
                && rect.minY >= bounds.minY - 0.5 && rect.maxY <= bounds.maxY + 0.5
        }

        let candidates = [
            // Right, top-aligned with the area.
            NSRect(x: area.maxX + gap, y: clampedY(area.maxY - size.height), width: size.width, height: size.height),
            // Left.
            NSRect(x: area.minX - gap - size.width, y: clampedY(area.maxY - size.height), width: size.width, height: size.height),
            // Below, right-aligned.
            NSRect(x: clampedX(area.maxX - size.width), y: area.minY - gap - size.height, width: size.width, height: size.height),
            // Above.
            NSRect(x: clampedX(area.maxX - size.width), y: area.maxY + gap, width: size.width, height: size.height),
        ]
        if let outside = candidates.first(where: fits) {
            return outside.integral
        }
        let inside = area.intersection(bounds).isNull ? bounds : area.intersection(bounds)
        return NSRect(
            x: clampedX(inside.maxX - gap - size.width),
            y: clampedY(inside.minY + gap),
            width: size.width, height: size.height
        ).integral
    }
}

/// A borderless panel that never becomes key, so clicking it leaves the keyboard focus where it was.
final class ScrollHUDPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Content

/// Everything inside the HUD. Plain AppKit, so it can be drawn offscreen.
final class ScrollHUDView: NSView {
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?
    /// Called when the user flips the Auto-scroll toggle, with its new state.
    var onAutoScroll: ((Bool) -> Void)?

    /// Size of the preview box in points.
    static let previewSize = NSSize(width: 196, height: 240)
    static let accent = NSColor(srgbRed: 0x7C / 255.0, green: 0x3A / 255.0, blue: 0xED / 255.0, alpha: 1)

    let preview = ScrollPreviewView()
    private let background = NSVisualEffectView()
    private let sizeLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let autoScrollButton = ScrollHUDButton(title: "Auto-scroll", style: .toggle, symbol: "arrow.down.circle")
    private let cancelButton = ScrollHUDButton(title: "Cancel", style: .secondary)
    private let doneButton = ScrollHUDButton(title: "Done", style: .primary)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 420))
        appearance = NSAppearance(named: .darkAqua)
        build()
        setPixelSize(width: 0, height: 0)
        setMessage("Starting…", warning: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: State

    func setPreview(_ image: CGImage?, axis: ScrollStitcher.Axis?) {
        preview.axis = axis ?? .vertical
        preview.image = image
    }

    func setPixelSize(width: Int, height: Int) {
        sizeLabel.stringValue = width > 0 && height > 0
            ? "\(Self.format(width)) × \(Self.format(height)) px"
            : "– × – px"
    }

    func setMessage(_ text: String, warning: Bool) {
        guard messageLabel.stringValue != text || (messageLabel.textColor == .systemOrange) != warning else { return }
        messageLabel.stringValue = text
        messageLabel.textColor = warning ? .systemOrange : NSColor.white.withAlphaComponent(0.86)
    }

    var isAutoScrollOn: Bool {
        get { autoScrollButton.state == .on }
        set { autoScrollButton.state = newValue ? .on : .off }
    }

    var isAutoScrollEnabled: Bool {
        get { autoScrollButton.isEnabled }
        set { autoScrollButton.isEnabled = newValue }
    }

    var isDoneEnabled: Bool {
        get { doneButton.isEnabled }
        set { doneButton.isEnabled = newValue }
    }

    /// Pixel counts as the rest of Facet shows them (no grouping, which reads as a decimal point
    /// in some locales).
    static func format(_ value: Int) -> String {
        String(value)
    }

    // MARK: Actions

    @objc private func done(_ sender: Any?) { onDone?() }
    @objc private func cancel(_ sender: Any?) { onCancel?() }
    @objc private func toggleAutoScroll(_ sender: Any?) { onAutoScroll?(autoScrollButton.state == .on) }

    // MARK: Layout

    private func build() {
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        background.translatesAutoresizingMaskIntoConstraints = false
        addSubview(background)

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        icon.contentTintColor = Self.accent.blended(withFraction: 0.25, of: .white) ?? Self.accent
        let title = NSTextField(labelWithString: "Scrolling Capture")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .white
        let header = NSStackView(views: [icon, title])
        header.orientation = .horizontal
        header.spacing = 6

        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.setAccessibilityLabel("Preview of the stitched image")

        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeLabel.textColor = NSColor.white.withAlphaComponent(0.6)
        sizeLabel.alignment = .center

        messageLabel.font = .systemFont(ofSize: 11)
        messageLabel.maximumNumberOfLines = 3
        messageLabel.alignment = .center
        messageLabel.preferredMaxLayoutWidth = Self.previewSize.width
        messageLabel.isSelectable = false

        autoScrollButton.target = self
        autoScrollButton.action = #selector(toggleAutoScroll(_:))
        autoScrollButton.toolTip = "Scroll the area automatically until the end of the page"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.toolTip = "Cancel (Esc)"
        doneButton.target = self
        doneButton.action = #selector(done(_:))
        doneButton.toolTip = "Done (Return)"
        doneButton.isEnabled = false

        let buttons = NSStackView(views: [cancelButton, doneButton])
        buttons.orientation = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 8

        let hint = NSTextField(labelWithString: "↩ Done   ·   esc Cancel")
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = NSColor.white.withAlphaComponent(0.42)
        hint.alignment = .center

        let stack = NSStackView(views: [header, preview, sizeLabel, messageLabel, autoScrollButton, buttons, hint])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(10, after: header)
        stack.setCustomSpacing(4, after: preview)
        stack.setCustomSpacing(10, after: messageLabel)
        stack.setCustomSpacing(6, after: buttons)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let width = Self.previewSize.width
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 12),
            preview.widthAnchor.constraint(equalToConstant: width),
            preview.heightAnchor.constraint(equalToConstant: Self.previewSize.height),
            sizeLabel.widthAnchor.constraint(equalToConstant: width),
            messageLabel.widthAnchor.constraint(equalToConstant: width),
            messageLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            autoScrollButton.widthAnchor.constraint(equalToConstant: width),
            buttons.widthAnchor.constraint(equalToConstant: width),
        ])
    }
}

// MARK: - Preview

/// The stitched image so far, scaled to fit: anchored at the top while it grows downwards (at the
/// left for horizontal scrolling). The stitcher's preview already shows the newest end once the
/// image is longer than the box.
final class ScrollPreviewView: NSView {
    var image: CGImage? {
        didSet { needsDisplay = true }
    }

    var axis: ScrollStitcher.Axis = .vertical {
        didSet { if axis != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.32).setFill()
        box.fill()

        if let image {
            let rect = Self.imageRect(imageSize: CGSize(width: image.width, height: image.height), in: bounds.insetBy(dx: 4, dy: 4), axis: axis)
            NSGraphicsContext.saveGraphicsState()
            box.addClip()
            NSImage(cgImage: image, size: rect.size).draw(
                in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)]
            )
            NSColor.white.withAlphaComponent(0.14).setStroke()
            let edge = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            edge.lineWidth = 1
            edge.stroke()
            NSGraphicsContext.restoreGraphicsState()
        } else if let symbol = NSImage(systemSymbolName: "text.below.photo", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 26, weight: .light)) {
            let size = symbol.size
            let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.28, respectFlipped: true, hints: nil)
        }

        NSColor.white.withAlphaComponent(0.1).setStroke()
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        outline.lineWidth = 1
        outline.stroke()
    }

    /// The image fitted into `box` (flipped coordinates): top-centered for vertical, left-centered
    /// for horizontal, on whole points.
    static func imageRect(imageSize: CGSize, in box: NSRect, axis: ScrollStitcher.Axis) -> NSRect {
        guard imageSize.width > 0, imageSize.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let factor = min(box.width / imageSize.width, box.height / imageSize.height)
        let width = (imageSize.width * factor).rounded()
        let height = (imageSize.height * factor).rounded()
        switch axis {
        case .vertical:
            return NSRect(x: (box.midX - width / 2).rounded(), y: box.minY, width: width, height: height)
        case .horizontal:
            return NSRect(x: box.minX, y: (box.midY - height / 2).rounded(), width: width, height: height)
        }
    }
}

// MARK: - Buttons

/// A flat HUD button that looks the same whether or not its window is key (the HUD never is):
/// violet for the main action, translucent white otherwise; a toggle turns violet when on.
final class ScrollHUDButton: NSButton {
    enum Style {
        case primary
        case secondary
        case toggle
    }

    private let style: Style
    private var isPressed = false
    private var isHovered = false
    private var tracking: NSTrackingArea?

    init(title: String, style: Style, symbol: String? = nil) {
        self.style = style
        super.init(frame: NSRect(x: 0, y: 0, width: 90, height: 26))
        isBordered = false
        bezelStyle = .regularSquare
        if style == .toggle { setButtonType(.pushOnPushOff) }
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: style == .primary ? .semibold : .medium),
            .foregroundColor: NSColor.white,
        ])
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            imagePosition = .imageLeading
            imageHugsTitle = true
            contentTintColor = .white
        }
        setAccessibilityLabel(title)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool {
        didSet { refresh() }
    }

    override var state: NSControl.StateValue {
        didSet { refresh() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        refresh()
        // Tracks until the mouse goes up and sends the action if it went up inside.
        super.mouseDown(with: event)
        isPressed = false
        refresh()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refresh()
    }

    override func draw(_ dirtyRect: NSRect) {
        let filled = style == .primary || (style == .toggle && state == .on)
        var color = filled ? ScrollHUDView.accent : NSColor.white.withAlphaComponent(0.13)
        if isEnabled && isPressed {
            color = filled ? (color.blended(withFraction: 0.25, of: .black) ?? color) : NSColor.white.withAlphaComponent(0.26)
        } else if isEnabled && isHovered {
            color = filled ? (color.blended(withFraction: 0.12, of: .white) ?? color) : NSColor.white.withAlphaComponent(0.19)
        }
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        super.draw(dirtyRect)
    }

    private func refresh() {
        needsDisplay = true
        alphaValue = isEnabled ? 1 : 0.4
        if style == .toggle, image != nil {
            let symbol = state == .on ? "arrow.down.circle.fill" : "arrow.down.circle"
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        }
    }
}
