import AppKit

// Small AppKit controls shared by Annotate's bars and panels: closure-driven buttons, sliders,
// pop-ups and segmented controls, icon buttons for the bars, color swatches, separators and the
// drag-out handle.

// MARK: - Closure controls

/// A button that runs a closure.
class AnnotateButton: NSButton {
    var onClick: (() -> Void)?

    convenience init(title: String, symbol: String? = nil, onClick: (() -> Void)? = nil) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .push
        controlSize = .regular
        if let symbol, let image = AnnotateSymbols.image(symbol, description: title, pointSize: 12) {
            self.image = image
            imagePosition = .imageLeading
            imageHugsTitle = true
        }
        self.onClick = onClick
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(clicked(_:))
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func clicked(_ sender: Any?) {
        onClick?()
    }
}

/// An icon button for the bars: borderless, with a hover background and an "on" state tinted in
/// Facet's violet (the current tool, a visible panel).
final class AnnotateBarButton: AnnotateButton {
    var isOn = false {
        didSet { updateLook() }
    }

    private var hovering = false
    private var hoverArea: NSTrackingArea?

    convenience init(symbols: [String], help: String, size: NSSize = NSSize(width: 30, height: 28), pointSize: CGFloat = 14,
                     onClick: (() -> Void)? = nil) {
        self.init(frame: NSRect(origin: .zero, size: size))
        image = AnnotateSymbols.image(symbols, description: help, pointSize: pointSize)
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        isBordered = false
        title = ""
        setButtonType(.momentaryPushIn)
        toolTip = help
        setAccessibilityLabel(help)
        self.onClick = onClick
        wantsLayer = true
        layer?.cornerRadius = 6
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
        updateLook()
    }

    override var isEnabled: Bool {
        didSet { updateLook() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateLook()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateLook()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLook()
    }

    private func updateLook() {
        let background: NSColor
        if isOn {
            background = AnnotateSymbols.brand.withAlphaComponent(0.18)
        } else if hovering && isEnabled {
            background = NSColor.labelColor.withAlphaComponent(0.08)
        } else {
            background = .clear
        }
        var cgColor = background.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cgColor = background.cgColor
        }
        layer?.backgroundColor = cgColor
        contentTintColor = isOn ? AnnotateSymbols.brand : (isEnabled ? .labelColor : .tertiaryLabelColor)
    }
}

/// A slider that runs a closure while it moves.
final class AnnotateSlider: NSSlider {
    var onChange: ((Double) -> Void)?

    convenience init(min: Double, max: Double, value: Double, width: CGFloat, onChange: ((Double) -> Void)? = nil) {
        self.init(frame: .zero)
        minValue = min
        maxValue = max
        doubleValue = value
        isContinuous = true
        controlSize = .small
        target = self
        action = #selector(changed(_:))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        self.onChange = onChange
    }

    @objc private func changed(_ sender: Any?) {
        onChange?(doubleValue)
    }
}

/// A pop-up button that runs a closure with the chosen index.
final class AnnotatePopUp: NSPopUpButton {
    var onSelect: ((Int) -> Void)?

    convenience init(items: [String], selected: Int = 0, onSelect: ((Int) -> Void)? = nil) {
        self.init(frame: .zero, pullsDown: false)
        addItems(withTitles: items)
        if selected >= 0, selected < items.count { selectItem(at: selected) }
        controlSize = .small
        font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        target = self
        action = #selector(changed(_:))
        translatesAutoresizingMaskIntoConstraints = false
        self.onSelect = onSelect
    }

    @objc private func changed(_ sender: Any?) {
        onSelect?(indexOfSelectedItem)
    }
}

/// A segmented control that runs a closure with the chosen segment.
final class AnnotateSegmented: NSSegmentedControl {
    var onChange: ((Int) -> Void)?

    /// Icon segments (SF Symbols) with tooltips.
    convenience init(symbols: [[String]], tips: [String], onChange: ((Int) -> Void)? = nil) {
        self.init(frame: .zero)
        segmentCount = symbols.count
        trackingMode = .selectOne
        controlSize = .small
        segmentStyle = .automatic
        for (index, names) in symbols.enumerated() {
            let tip = index < tips.count ? tips[index] : ""
            setImage(AnnotateSymbols.image(names, description: tip, pointSize: 12), forSegment: index)
            setToolTip(tip, forSegment: index)
            setWidth(30, forSegment: index)
        }
        target = self
        action = #selector(changed(_:))
        translatesAutoresizingMaskIntoConstraints = false
        self.onChange = onChange
    }

    /// Text segments.
    convenience init(titles: [String], onChange: ((Int) -> Void)? = nil) {
        self.init(frame: .zero)
        segmentCount = titles.count
        trackingMode = .selectOne
        controlSize = .small
        for (index, title) in titles.enumerated() {
            setLabel(title, forSegment: index)
        }
        target = self
        action = #selector(changed(_:))
        translatesAutoresizingMaskIntoConstraints = false
        self.onChange = onChange
    }

    @objc private func changed(_ sender: Any?) {
        onChange?(selectedSegment)
    }
}

// MARK: - Labels and separators

enum AnnotateUI {
    static func label(_ text: String, size: CGFloat = NSFont.smallSystemFontSize, color: NSColor = .secondaryLabelColor,
                      weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    /// A label with tabular digits for values that change while dragging.
    static func valueLabel(width: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        return label
    }

    static func icon(_ names: [String], help: String, pointSize: CGFloat = 12) -> NSImageView {
        let view = NSImageView()
        view.image = AnnotateSymbols.image(names, description: help, pointSize: pointSize)
        view.contentTintColor = .secondaryLabelColor
        view.toolTip = help
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    /// A thin vertical line between groups of controls.
    static func separator(height: CGFloat = 18) -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 1),
            box.heightAnchor.constraint(equalToConstant: height),
        ])
        return box
    }

    static func hStack(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }
}

/// A view whose origin is at the top-left (scroll view documents).
final class AnnotateFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A one-point separator line along an edge. Unlike NSBox it has no intrinsic size, so it never
/// pulls on the window's size.
final class AnnotateHairline: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.intersection(dirtyRect).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Color swatches

/// A round color swatch. `isRainbow` draws the "more colors" swatch: the current color inside a
/// spectrum ring.
final class AnnotateColorSwatch: NSView {
    var color: NSColor {
        didSet { needsDisplay = true }
    }

    var isSelected = false {
        didSet { needsDisplay = true }
    }

    var isRainbow = false
    var onClick: (() -> Void)?
    /// A context menu (custom colors offer "Remove").
    var contextMenu: (() -> NSMenu?)?

    init(color: NSColor, help: String, diameter: CGFloat = 18) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: diameter + 6, height: diameter + 6))
        toolTip = help
        setAccessibilityRole(.button)
        setAccessibilityLabel(help)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter + 6),
            heightAnchor.constraint(equalToConstant: diameter + 6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let outer = bounds.insetBy(dx: 1, dy: 1)
        let inner = bounds.insetBy(dx: 3, dy: 3)
        if isSelected {
            ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: outer.insetBy(dx: 0.25, dy: 0.25))
        }
        if isRainbow {
            let colors = [NSColor.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple, .systemPink, .systemRed]
                .map(\.cgColor) as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpace.sRGBSpace, colors: colors, locations: nil) {
                ctx.saveGState()
                ctx.addEllipse(in: inner)
                ctx.clip()
                CGContextDrawConicGradient(ctx, gradient, CGPoint(x: inner.midX, y: inner.midY), 0)
                ctx.restoreGState()
            }
            let dot = inner.insetBy(dx: inner.width * 0.24, dy: inner.height * 0.24)
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: dot)
            return
        }
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: inner)
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1)
        ctx.strokeEllipse(in: inner.insetBy(dx: 0.5, dy: 0.5))
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if bounds.contains(p) { onClick?() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenu?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Drag-out handle

/// "Drag me": drags the finished image as a file into other apps.
final class AnnotateDragHandle: NSView, NSDraggingSource {
    /// Makes the file to drag and a preview image. Called when a drag starts.
    var provider: (() -> (url: URL, preview: NSImage)?)?
    private var downPoint: CGPoint?
    private let icon = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = "Drag the image into another app"
        setAccessibilityLabel("Drag image")
        icon.image = AnnotateSymbols.image(["hand.draw", "arrow.up.and.down.and.arrow.left.and.right"], description: "Drag", pointSize: 15)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 40),
            heightAnchor.constraint(equalToConstant: 28),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateColors()
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard start.distance(to: p) > 3 else { return }
        downPoint = nil
        guard let (url, preview) = provider?() else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let size = preview.size.fitted(in: NSSize(width: 160, height: 160), allowUpscale: true)
        item.setDraggingFrame(NSRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height),
                              contents: preview)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        downPoint = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}
