import AppKit

/// One Quick Access card: the thumbnail, and on hover Copy / Save plus corner buttons. Drag it into
/// any app, swipe it sideways to close, double-click to edit, right-click for more.
final class QuickAccessCardView: NSView, NSDraggingSource {
    weak var card: QuickAccessCard?
    private(set) var isHovered = false

    private let imageLayer = CALayer()
    private let hoverView = NSView()
    private let copyButton = QuickAccessButton(title: "Copy")
    private let saveButton = QuickAccessButton(title: "Save")
    private let closeButton = QuickAccessButton(symbol: "xmark", tip: "Close (⌘W)")
    private let cornerButton = QuickAccessButton(symbol: "pin", tip: "Pin to screen")
    private let editButton = QuickAccessButton(symbol: "pencil.tip.crop.circle", tip: "Annotate (⌘E)")
    private let moreButton = QuickAccessButton(symbol: "ellipsis", tip: "More")
    private let badge = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let playIcon = NSImageView()

    private var mouseDownPoint: NSPoint?
    private var thumbnail: NSImage?
    private var swipeOffset: CGFloat = 0
    private var isVideo = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)

        playIcon.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: nil)
        playIcon.symbolConfiguration = .init(pointSize: 30, weight: .regular)
        playIcon.contentTintColor = NSColor.white.withAlphaComponent(0.9)
        playIcon.isHidden = true
        addSubview(playIcon)

        badge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        badge.textColor = .white
        badge.wantsLayer = true
        badge.drawsBackground = true
        badge.backgroundColor = NSColor.black.withAlphaComponent(0.55)
        badge.isHidden = true
        addSubview(badge)

        hoverView.wantsLayer = true
        hoverView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
        hoverView.alphaValue = 0
        addSubview(hoverView)
        [copyButton, saveButton, closeButton, cornerButton, editButton, moreButton].forEach(hoverView.addSubview)
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        infoLabel.textColor = NSColor.white.withAlphaComponent(0.85)
        infoLabel.alignment = .center
        hoverView.addSubview(infoLabel)

        copyButton.onClick = { [weak self] in self?.card?.copy() }
        saveButton.onClick = { [weak self] in self?.card?.save() }
        closeButton.onClick = { [weak self] in self?.card?.close() }
        editButton.onClick = { [weak self] in self?.card?.edit() }
        cornerButton.onClick = { [weak self] in
            guard let card = self?.card else { return }
            if card.item.isImage { card.pin() } else if card.canOpenStudio { card.openStudio() } else { card.openWithDefaultApp() }
        }
        moreButton.onClick = { [weak self] in self?.showMenu() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func configure(item: CaptureItem) {
        isVideo = !item.isImage
        infoLabel.stringValue = item.sizeDescription
        playIcon.isHidden = !item.isVideo
        if item.isVideo || item.isGIF {
            badge.stringValue = " " + (item.isGIF ? "GIF " : "") + (item.duration.map(CaptureItem.formatDuration) ?? "") + " "
            badge.isHidden = false
        } else {
            badge.isHidden = true
        }
        editButton.setSymbol(item.isImage ? "pencil.tip.crop.circle" : "scissors", tip: item.isImage ? "Annotate (⌘E)" : "Edit video (⌘E)")
        if item.isImage {
            cornerButton.setSymbol("pin", tip: "Pin to screen (⌘P)")
            cornerButton.isHidden = false
        } else if item.isVideo {
            cornerButton.setSymbol("wand.and.stars", tip: "Open in Studio")
            cornerButton.isHidden = !(card?.canOpenStudio ?? false)
        } else {
            cornerButton.isHidden = true
        }
        needsLayout = true
    }

    func setThumbnail(_ image: NSImage?) {
        thumbnail = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image?.cgImageValue
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
        hoverView.frame = bounds

        let pillWidth = min(110, bounds.width - 70)
        let pillHeight: CGFloat = 28
        let centerY = bounds.midY
        copyButton.frame = NSRect(x: bounds.midX - pillWidth / 2, y: centerY + 3, width: pillWidth, height: pillHeight)
        saveButton.frame = NSRect(x: bounds.midX - pillWidth / 2, y: centerY - pillHeight - 3, width: pillWidth, height: pillHeight)
        let small: CGFloat = 26, inset: CGFloat = 7
        closeButton.frame = NSRect(x: inset, y: bounds.maxY - small - inset, width: small, height: small)
        cornerButton.frame = NSRect(x: bounds.maxX - small - inset, y: bounds.maxY - small - inset, width: small, height: small)
        editButton.frame = NSRect(x: inset, y: inset, width: small, height: small)
        moreButton.frame = NSRect(x: bounds.maxX - small - inset, y: inset, width: small, height: small)
        playIcon.frame = NSRect(x: bounds.midX - 20, y: bounds.midY - 20, width: 40, height: 40)
        infoLabel.frame = NSRect(x: 40, y: bounds.maxY - 24, width: bounds.width - 80, height: 14)
        infoLabel.isHidden = bounds.height < 110
        badge.sizeToFit()
        badge.frame.origin = NSPoint(x: 8, y: 8)
        badge.layer?.cornerRadius = 4
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        isHovered = hovered
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            hoverView.animator().alphaValue = hovered ? 1 : 0
            playIcon.animator().alphaValue = hovered ? 0 : 1
        }
        card?.hoverChanged(hovered)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        mouseDownPoint = event.locationInWindow
        if event.clickCount == 2 {
            mouseDownPoint = nil
            card?.edit()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) > 4, let url = card?.dragFileURL() else { return }
        mouseDownPoint = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: thumbnail ?? NSImage(size: bounds.size))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        showMenu(at: convert(event.locationInWindow, from: nil))
    }

    private func showMenu(at point: NSPoint? = nil) {
        guard let card else { return }
        let menu = card.moreMenu()
        menu.popUp(positioning: nil, at: point ?? NSPoint(x: moreButton.frame.minX, y: moreButton.frame.minY), in: self)
    }

    /// Two-finger swipe sideways closes the card.
    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || swipeOffset != 0 else { return }
        if event.phase == .began { swipeOffset = 0 }
        swipeOffset += event.scrollingDeltaX
        layer?.transform = CATransform3DMakeTranslation(-swipeOffset * 0.6, 0, 0)
        if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .began {
            let offset = swipeOffset
            swipeOffset = 0
            if abs(offset) > 45 {
                card?.close(direction: offset > 0 ? -1 : 1)
            }
            layer?.transform = CATransform3DIdentity
        }
    }

    // MARK: Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "c": card?.copy()
        case "s": card?.save()
        case "w": card?.close()
        case "e": card?.edit()
        case "p": card?.pin()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { card?.close() } else { super.keyDown(with: event) }
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        card?.dragEnded(copied: !operation.isEmpty)
    }
}

/// The buttons on a card: a text pill or a round icon, clickable without focusing the panel first.
final class QuickAccessButton: NSView {
    var onClick: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var pressed = false { didSet { updateColors() } }
    private var hovering = false { didSet { updateColors() } }
    private let isPill: Bool

    init(title: String) {
        isPill = true
        super.init(frame: .zero)
        setUp()
        label.stringValue = title
        label.font = .systemFont(ofSize: 12.5, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        addSubview(label)
    }

    init(symbol: String, tip: String) {
        isPill = false
        super.init(frame: .zero)
        setUp()
        icon.symbolConfiguration = .init(pointSize: 11.5, weight: .bold)
        icon.contentTintColor = .white
        addSubview(icon)
        setSymbol(symbol, tip: tip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setUp() {
        wantsLayer = true
        updateColors()
    }

    func setSymbol(_ symbol: String, tip: String) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        toolTip = tip
    }

    private func updateColors() {
        let alpha: CGFloat = pressed ? 0.42 : (hovering ? 0.32 : 0.22)
        layer?.backgroundColor = (isPill ? NSColor.white.withAlphaComponent(alpha) : NSColor.black.withAlphaComponent(alpha + 0.2)).cgColor
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = isPill ? bounds.height / 2 : bounds.width / 2
        let labelHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: 0, y: (bounds.height - labelHeight) / 2, width: bounds.width, height: labelHeight)
        icon.frame = bounds.insetBy(dx: 5, dy: 5)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
