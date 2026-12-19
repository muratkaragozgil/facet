import AppKit

/// The stack of capture cards in a screen corner: copy, save, annotate, pin or drag each capture
/// straight into another app; swipe a card away to close it.
final class QuickAccessController {
    static let shared = QuickAccessController()

    private var cards: [QuickAccessCard] = []
    private var recentlyClosed: [UUID] = []
    private var screen: NSScreen?
    private var changeObserver: NSObjectProtocol?

    private init() {
        changeObserver = NotificationCenter.default.addObserver(
            forName: HistoryStore.itemDidChange, object: nil, queue: .main
        ) { [weak self] note in
            guard let id = note.object as? UUID, let item = HistoryStore.shared.item(id: id) else { return }
            self?.cards.filter { $0.item.id == id }.forEach { $0.update(item: item) }
            self?.layout(animated: true)
        }
    }

    var isShowingCards: Bool { !cards.isEmpty }

    func show(_ item: CaptureItem) {
        if let existing = cards.first(where: { $0.item.id == item.id }) {
            existing.update(item: item)
            return
        }
        if cards.isEmpty { screen = NSScreen.underMouse }
        let card = QuickAccessCard(item: item, controller: self)
        cards.append(card)
        layout(animated: false, appearing: card)
        card.startAutoClose()
    }

    func close(_ card: QuickAccessCard, towards direction: CGFloat = 0) {
        guard let index = cards.firstIndex(where: { $0 === card }) else { return }
        cards.remove(at: index)
        recentlyClosed.removeAll { $0 == card.item.id }
        recentlyClosed.append(card.item.id)
        if recentlyClosed.count > 20 { recentlyClosed.removeFirst() }
        card.dismiss(direction: direction == 0 ? (Prefs.overlayCorner.isLeft ? -1 : 1) : direction)
        layout(animated: true)
        PasteOnce.cardDidClose(card.item.id)
    }

    /// Closes the card showing this capture, if there is one.
    func close(itemID: UUID) {
        cards.filter { $0.item.id == itemID }.forEach { close($0) }
    }

    func closeAll() {
        cards.forEach { close($0) }
    }

    func saveAll() {
        for card in cards { Exporter.save(card.item, silent: true) }
        if !cards.isEmpty { Toast.show("Saved \(cards.count) capture\(cards.count == 1 ? "" : "s")", detail: Prefs.saveLocationURL.path, symbol: "square.and.arrow.down.fill") }
        closeAll()
    }

    func restoreLast() {
        while let id = recentlyClosed.popLast() {
            if let item = HistoryStore.shared.item(id: id) {
                show(item)
                return
            }
        }
        if let item = HistoryStore.shared.items.first, !cards.contains(where: { $0.item.id == item.id }) {
            show(item)
        } else {
            Toast.error("Nothing to restore")
        }
    }

    /// After copy/save/drag/annotate, close the card if Settings says so.
    func didAct(on card: QuickAccessCard) {
        if Prefs.overlayCloseAfterAction { close(card) }
    }

    // MARK: Layout

    private func layout(animated: Bool, appearing: QuickAccessCard? = nil) {
        guard let screen = screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let corner = Prefs.overlayCorner
        let width = Prefs.overlaySize.cardWidth
        let margin: CGFloat = 16
        let spacing: CGFloat = 10
        var offset: CGFloat = margin
        for card in cards.reversed() {
            let size = card.preferredSize(width: width)
            let x = corner.isLeft ? visible.minX + margin : visible.maxX - margin - size.width
            let y = corner.isBottom ? visible.minY + offset : visible.maxY - offset - size.height
            let frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            offset += size.height + spacing
            let fits = corner.isBottom ? frame.maxY <= visible.maxY : frame.minY >= visible.minY
            if card === appearing {
                card.appear(at: frame, fromLeft: corner.isLeft)
            } else {
                card.move(to: frame, animated: animated)
            }
            card.setVisible(fits)
        }
    }
}

// MARK: - Card

final class QuickAccessCard: NSObject {
    private(set) var item: CaptureItem
    private weak var controller: QuickAccessController?
    private let panel: QuickAccessPanel
    private let view: QuickAccessCardView
    private var autoCloseTimer: Timer?

    init(item: CaptureItem, controller: QuickAccessController) {
        self.item = item
        self.controller = controller
        view = QuickAccessCardView(frame: NSRect(x: 0, y: 0, width: 200, height: 140))
        panel = QuickAccessPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 140))
        super.init()
        panel.contentView = view
        view.card = self
        loadThumbnail()
    }

    func preferredSize(width: CGFloat) -> NSSize {
        let aspect = item.pixelWidth > 0 && item.pixelHeight > 0 ? CGFloat(item.pixelWidth) / CGFloat(item.pixelHeight) : 16.0 / 10.0
        let height = min(max(width / aspect, width * 0.42), width * 1.15)
        return NSSize(width: width, height: height.rounded())
    }

    func update(item: CaptureItem) {
        self.item = item
        loadThumbnail()
    }

    private func loadThumbnail() {
        view.configure(item: item)
        let pixels = Int(Prefs.overlaySize.cardWidth * 2.4)
        HistoryStore.shared.thumbnail(for: item, maxPixels: pixels) { [weak self] image in
            self?.view.setThumbnail(image)
        }
    }

    // MARK: Window

    func appear(at frame: NSRect, fromLeft: Bool) {
        let start = frame.offsetBy(dx: fromLeft ? -frame.width - 30 : frame.width + 30, dy: 0)
        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func move(to frame: NSRect, animated: Bool) {
        guard panel.frame != frame else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    func setVisible(_ visible: Bool) {
        if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
    }

    func dismiss(direction: CGFloat) {
        autoCloseTimer?.invalidate()
        let end = panel.frame.offsetBy(dx: direction * (panel.frame.width + 40), dy: 0)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(end, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [panel] in
            panel.orderOut(nil)
        })
    }

    // MARK: Auto close

    func startAutoClose() {
        autoCloseTimer?.invalidate()
        guard Prefs.overlayAutoClose else { return }
        autoCloseTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(Prefs.overlayAutoCloseSeconds), repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.view.isHovered { self.startAutoClose() } else { self.close() }
        }
    }

    func hoverChanged(_ hovered: Bool) {
        if hovered { autoCloseTimer?.invalidate() } else { startAutoClose() }
    }

    // MARK: Actions

    private var current: CaptureItem { HistoryStore.shared.item(id: item.id) ?? item }

    func close(direction: CGFloat = 0) {
        controller?.close(self, towards: direction)
    }

    func copy() {
        if PasteOnce.isTemporary(item.id) {
            PasteOnce.copy(current)
            Toast.show("Copied to clipboard", symbol: "doc.on.doc.fill")
        } else {
            Exporter.copy(current)
        }
        controller?.didAct(on: self)
    }

    func save() {
        if Exporter.save(current) != nil {
            PasteOnce.keep(item.id)
            controller?.didAct(on: self)
        }
    }

    func saveAs() {
        if Exporter.saveAs(current) != nil {
            PasteOnce.keep(item.id)
            controller?.didAct(on: self)
        }
    }

    func edit() {
        PasteOnce.keep(item.id)
        let item = current
        if item.isImage {
            CapturePipeline.shared.openAnnotate(item: item)
        } else if item.isVideo {
            Features.recording?.openEditor(videoURL: item.fileURL, item: item)
        } else {
            NSWorkspace.shared.open(item.fileURL)
        }
        controller?.didAct(on: self)
    }

    func openStudio() {
        Features.studio?.open(videoURL: current.fileURL, item: current)
        controller?.didAct(on: self)
    }

    var canOpenStudio: Bool {
        current.isVideo && (Features.studio?.canOpen(videoURL: current.fileURL) ?? false)
    }

    func pin() {
        let item = current
        guard item.isImage else { return }
        PasteOnce.keep(item.id)
        PinController.shared.pin(item: item)
        controller?.didAct(on: self)
    }

    func copyText() {
        guard let loaded = current.loadImage() else { return }
        TextRecognizer.copyText(from: loaded.image)
    }

    func revealSaved() {
        if let url = current.savedURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if let url = Exporter.namedCopy(of: current) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func openWithDefaultApp() {
        if let url = Exporter.namedCopy(of: current) { NSWorkspace.shared.open(url) }
    }

    func delete() {
        let item = current
        close()
        HistoryStore.shared.remove(item)
    }

    func dragFileURL() -> URL? {
        Exporter.namedCopy(of: current)
    }

    func dragEnded(copied: Bool) {
        if copied { controller?.didAct(on: self) }
    }

    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        let item = current
        func add(_ title: String, _ symbol: String, _ key: String = "", _ handler: @escaping () -> Void) {
            let entry = ClosureMenuItem(title: title, keyEquivalent: key, handler: handler)
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(entry)
        }
        add("Copy", "doc.on.doc", "c") { [weak self] in self?.copy() }
        add("Save", "square.and.arrow.down", "s") { [weak self] in self?.save() }
        add("Save As…", "square.and.arrow.down.on.square") { [weak self] in self?.saveAs() }
        menu.addItem(.separator())
        if item.isImage {
            add("Annotate", "pencil.tip.crop.circle", "e") { [weak self] in self?.edit() }
            add("Pin to Screen", "pin", "p") { [weak self] in self?.pin() }
            add("Copy Text", "text.viewfinder") { [weak self] in self?.copyText() }
        } else if item.isVideo {
            add("Edit Video…", "scissors", "e") { [weak self] in self?.edit() }
            if canOpenStudio { add("Open in Studio…", "wand.and.stars") { [weak self] in self?.openStudio() } }
        }
        menu.addItem(.separator())
        add("Open", "arrow.up.forward.app") { [weak self] in self?.openWithDefaultApp() }
        add("Show in Finder", "folder") { [weak self] in self?.revealSaved() }
        add("Show in History", "clock.arrow.circlepath") { HistoryWindowController.shared.show() }
        menu.addItem(.separator())
        add("Move to Trash", "trash") { [weak self] in self?.delete() }
        add("Close", "xmark", "w") { [weak self] in self?.close() }
        return menu
    }
}

/// A borderless, non-activating panel: clicking a card never takes focus from the app you're in.
final class QuickAccessPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func run() { handler() }
}
