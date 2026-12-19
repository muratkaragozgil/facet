import AppKit

/// Screenshots pinned above every window: move them, pinch or ⌘+/⌘− to resize, scroll with two
/// fingers to change opacity, lock them to click through, arrow keys to nudge.
final class PinController {
    static let shared = PinController()

    private var pins: [PinWindow] = []
    private var hidden = false

    var hasPins: Bool { !pins.isEmpty }
    var hasLockedPins: Bool { pins.contains { $0.isLocked } }
    var arePinsHidden: Bool { hidden && hasPins }

    /// Pins an image. `frame` is where to put it in AppKit global coordinates (defaults to the
    /// middle of the screen with the pointer, at its point size).
    func pin(image: CGImage, scale: CGFloat, item: CaptureItem? = nil, at frame: NSRect? = nil) {
        let size = NSSize(width: CGFloat(image.width) / max(scale, 1), height: CGFloat(image.height) / max(scale, 1))
        let screen = NSScreen.underMouse
        var target: NSRect
        if let frame {
            target = frame
        } else {
            let visible = screen.visibleFrame
            let fitted = size.fitted(in: NSSize(width: visible.width * 0.8, height: visible.height * 0.8))
            let cascade = CGFloat(pins.count % 6) * 26
            target = NSRect(
                x: visible.midX - fitted.width / 2 + cascade, y: visible.midY - fitted.height / 2 - cascade,
                width: fitted.width, height: fitted.height
            )
        }
        if hidden {
            hidden = false
            pins.forEach { $0.orderFrontRegardless() }
        }
        let window = PinWindow(image: image, scale: scale, naturalSize: size, frame: target, item: item)
        pins.append(window)
        window.orderFrontRegardless()
        window.makeKey()
    }

    func pin(item: CaptureItem) {
        guard let loaded = item.loadImage() else { return }
        pin(image: loaded.image, scale: loaded.scale, item: item)
    }

    func closeAll() {
        pins.forEach { $0.close() }
        pins.removeAll()
    }

    func toggleHidden() {
        guard hasPins else {
            Toast.error("No pinned screenshots")
            return
        }
        hidden.toggle()
        pins.forEach { hidden ? $0.orderOut(nil) : $0.orderFrontRegardless() }
    }

    func unlockAll() {
        pins.forEach { $0.setLocked(false) }
    }

    fileprivate func remove(_ window: PinWindow) {
        pins.removeAll { $0 === window }
    }
}

final class PinWindow: NSPanel {
    let image: CGImage
    let scale: CGFloat
    let naturalSize: NSSize
    let item: CaptureItem?
    private(set) var isLocked = false
    private let pinView: PinView

    init(image: CGImage, scale: CGFloat, naturalSize: NSSize, frame: NSRect, item: CaptureItem?) {
        self.image = image
        self.scale = scale
        self.naturalSize = naturalSize
        self.item = item
        pinView = PinView(frame: NSRect(origin: .zero, size: frame.size))
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentAspectRatio = naturalSize
        minSize = NSSize(width: 40, height: 40 * naturalSize.height / max(naturalSize.width, 1))
        pinView.window_ = self
        pinView.setImage(image)
        contentView = pinView
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        PinController.shared.remove(self)
    }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        ignoresMouseEvents = locked
        pinView.showBadge(locked ? "Locked — unlock from the Facet menu" : "Unlocked", symbol: locked ? "lock.fill" : "lock.open.fill")
    }

    /// Resizes around the center, keeping the aspect ratio.
    func zoom(by factor: CGFloat) {
        let current = frame
        var width = max(40, current.width * factor)
        if let screen = screen ?? NSScreen.main { width = min(width, screen.frame.width * 2) }
        let height = width * naturalSize.height / max(naturalSize.width, 1)
        setFrame(NSRect(x: current.midX - width / 2, y: current.midY - height / 2, width: width, height: height), display: true)
        pinView.showBadge("\(Int((width / naturalSize.width * 100).rounded()))%", symbol: "arrow.up.left.and.arrow.down.right")
    }

    func actualSize() {
        let current = frame
        setFrame(NSRect(x: current.midX - naturalSize.width / 2, y: current.midY - naturalSize.height / 2, width: naturalSize.width, height: naturalSize.height), display: true)
        pinView.showBadge("100%", symbol: "1.magnifyingglass")
    }

    func setOpacity(_ value: CGFloat) {
        alphaValue = min(max(value, 0.15), 1)
        pinView.showBadge("Opacity \(Int((alphaValue * 100).rounded()))%", symbol: "circle.lefthalf.filled")
    }

    func copyImage() { Exporter.copy(image: image, scale: scale) }

    func saveImage() { Exporter.saveAs(image: image, scale: scale, suggestedName: FileNamer.baseName(kind: .area)) }

    func annotate() {
        Features.annotate?.open(image: image, scale: scale, item: item)
    }

    func copyText() { TextRecognizer.copyText(from: image) }

    func menu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ key: String = "", _ handler: @escaping () -> Void) {
            let entry = ClosureMenuItem(title: title, keyEquivalent: key, handler: handler)
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(entry)
        }
        add("Copy", "doc.on.doc", "c") { [weak self] in self?.copyImage() }
        add("Save As…", "square.and.arrow.down", "s") { [weak self] in self?.saveImage() }
        add("Annotate", "pencil.tip.crop.circle", "e") { [weak self] in self?.annotate() }
        add("Copy Text", "text.viewfinder") { [weak self] in self?.copyText() }
        menu.addItem(.separator())
        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        opacity.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        let sub = NSMenu()
        for value in [100, 75, 50, 25] {
            let entry = ClosureMenuItem(title: "\(value)%") { [weak self] in self?.setOpacity(CGFloat(value) / 100) }
            entry.state = Int((alphaValue * 100).rounded()) == value ? .on : .off
            sub.addItem(entry)
        }
        opacity.submenu = sub
        menu.addItem(opacity)
        add("Actual Size", "1.magnifyingglass", "0") { [weak self] in self?.actualSize() }
        add("Lock (Click Through)", "lock") { [weak self] in self?.setLocked(true) }
        menu.addItem(.separator())
        add("Close", "xmark", "w") { [weak self] in self?.close() }
        add("Close All Pins", "xmark.square") { PinController.shared.closeAll() }
        return menu
    }
}

/// Draws the pinned image and handles its gestures.
final class PinView: NSView, NSDraggingSource {
    weak var window_: PinWindow?
    private let imageLayer = CALayer()
    private let badge = NSTextField(labelWithString: "")
    private let badgeIcon = NSImageView()
    private let badgeBox = NSVisualEffectView()
    private let closeButton = QuickAccessButton(symbol: "xmark", tip: "Close (Esc)")
    private var badgeTimer: Timer?
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var exportDrag = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)

        badgeBox.material = .hudWindow
        badgeBox.appearance = NSAppearance(named: .darkAqua)
        badgeBox.state = .active
        badgeBox.wantsLayer = true
        badgeBox.layer?.cornerRadius = 8
        badgeBox.alphaValue = 0
        badge.font = .systemFont(ofSize: 11.5, weight: .semibold)
        badge.textColor = .white
        badgeIcon.contentTintColor = .white
        badgeIcon.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        badgeBox.addSubview(badgeIcon)
        badgeBox.addSubview(badge)
        addSubview(badgeBox)

        closeButton.alphaValue = 0
        closeButton.onClick = { [weak self] in self?.window_?.close() }
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: CGImage) {
        imageLayer.contents = image
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
        closeButton.frame = NSRect(x: 6, y: bounds.maxY - 28, width: 22, height: 22)
        layoutBadge()
    }

    private func layoutBadge() {
        badge.sizeToFit()
        let width = badge.frame.width + 34
        badgeBox.frame = NSRect(x: bounds.midX - width / 2, y: bounds.midY - 13, width: width, height: 26)
        badgeIcon.frame = NSRect(x: 8, y: 5, width: 16, height: 16)
        badge.frame.origin = NSPoint(x: 26, y: (26 - badge.frame.height) / 2)
    }

    func showBadge(_ text: String, symbol: String) {
        badge.stringValue = text
        badgeIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        layoutBadge()
        badgeBox.alphaValue = 1
        badgeTimer?.invalidate()
        badgeTimer = Timer.scheduledTimer(withTimeInterval: 1.1, repeats: false) { [weak self] _ in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                self?.badgeBox.animator().alphaValue = 0
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; closeButton.animator().alphaValue = 1 }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; closeButton.animator().alphaValue = 0 }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if event.clickCount == 2 {
            window_?.annotate()
            return
        }
        exportDrag = event.modifierFlags.contains(.option)
        dragStart = (NSEvent.mouseLocation, window?.frame.origin ?? .zero)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let window else { return }
        if exportDrag {
            dragStart = nil
            guard let pin = window_, let url = Exporter.temporaryFile(image: pin.image, scale: pin.scale, baseName: FileNamer.baseName(kind: .area)) else { return }
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(bounds, contents: NSImage(cgImage: pin.image, scale: pin.scale))
            beginDraggingSession(with: [item], event: event, source: self)
            return
        }
        let now = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: start.origin.x + now.x - start.mouse.x, y: start.origin.y + now.y - start.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { window_?.close() }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = window_?.menu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let pin = window_ else { return }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.04
        pin.setOpacity(pin.alphaValue + delta)
    }

    override func magnify(with event: NSEvent) {
        window_?.zoom(by: 1 + event.magnification)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let pin = window_ else { return }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 53: pin.close()
        case 123: pin.setFrameOrigin(NSPoint(x: pin.frame.minX - step, y: pin.frame.minY))
        case 124: pin.setFrameOrigin(NSPoint(x: pin.frame.minX + step, y: pin.frame.minY))
        case 125: pin.setFrameOrigin(NSPoint(x: pin.frame.minX, y: pin.frame.minY - step))
        case 126: pin.setFrameOrigin(NSPoint(x: pin.frame.minX, y: pin.frame.minY + step))
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let pin = window_, event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "c": pin.copyImage()
        case "s": pin.saveImage()
        case "e": pin.annotate()
        case "w": pin.close()
        case "0": pin.actualSize()
        case "=", "+": pin.zoom(by: 1.15)
        case "-": pin.zoom(by: 1 / 1.15)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy]
    }
}
