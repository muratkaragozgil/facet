import AppKit
import UniformTypeIdentifiers

/// The editor window: tools in the title bar, the style bar under them, the canvas (with the
/// background inspector at its right when it is open) and the action bar at the bottom. It owns
/// the actions that leave the editor: Copy, Save, Save As…, the .facet project, Pin, Copy Text,
/// drag-out and Done, and asks before closing with unsaved changes.
final class AnnotateWindowController: NSWindowController, NSWindowDelegate {
    let editor: AnnotateEditor
    /// The capture this editor works on; Save and Done update it.
    private(set) var item: CaptureItem?
    /// The image file that was opened, if any.
    let sourceURL: URL?
    /// The .facet project this document is saved in, if any.
    private(set) var projectURL: URL?
    private(set) var displayName: String
    /// Called once, after the window closed.
    var onClose: (() -> Void)?

    let canvas: AnnotateCanvasView
    let toolBar: AnnotateToolBar
    let styleBar: AnnotateStyleBar
    let actionBar: AnnotateActionBar
    let backgroundPanel: AnnotateBackgroundPanel
    private var allowClose = false
    private var canvasToPanel: NSLayoutConstraint!
    private var canvasToEdge: NSLayoutConstraint!
    private var undoObservers: [NSObjectProtocol] = []

    static let frameName = "FacetAnnotateWindow"
    /// Height of the band the tools share with the window buttons.
    static let toolRowHeight: CGFloat = 40
    static let styleRowHeight: CGFloat = 40

    init(document: AnnotateDocument, item: CaptureItem?, sourceURL: URL?, projectURL: URL?, name: String) {
        editor = AnnotateEditor(document: document)
        self.item = item
        self.sourceURL = sourceURL
        self.projectURL = projectURL
        displayName = name
        canvas = AnnotateCanvasView(editor: editor)
        toolBar = AnnotateToolBar(editor: editor)
        styleBar = AnnotateStyleBar(editor: editor, canvas: canvas)
        actionBar = AnnotateActionBar()
        backgroundPanel = AnnotateBackgroundPanel(editor: editor)

        let window = AnnotateWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.minSize = NSSize(width: 760, height: 480)
        // An empty compact toolbar makes the title bar tall enough for the tool row and centers
        // the window buttons in it.
        let toolbar = NSToolbar(identifier: "FacetAnnotateToolbar")
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        if let url = projectURL ?? sourceURL { window.representedURL = url }
        super.init(window: window)
        window.annotateController = self
        window.delegate = self
        editor.displayIDProvider = { [weak window] in window?.screen?.displayID }
        buildContent(in: window)
        wire()
        placeWindow()
        refreshChrome()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        undoObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Shows the window and makes Facet a regular app while it is open.
    func present() {
        guard let window else { return }
        AppActivation.track(window)
        window.makeFirstResponder(canvas)
    }

    // MARK: Layout

    private func buildContent(in window: NSWindow) {
        let root = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        root.autoresizingMask = [.width, .height]
        window.contentView = root

        let header = NSVisualEffectView()
        header.material = .titlebar
        header.blendingMode = .withinWindow
        header.state = .followsWindowActiveState
        header.translatesAutoresizingMaskIntoConstraints = false
        let headerLine = AnnotateHairline()
        let styleLine = AnnotateHairline()
        header.addSubview(toolBar)
        header.addSubview(styleLine)
        header.addSubview(styleBar)
        header.addSubview(headerLine)

        canvas.translatesAutoresizingMaskIntoConstraints = false
        backgroundPanel.isHidden = true
        root.addSubview(canvas)
        root.addSubview(backgroundPanel)
        root.addSubview(header)
        root.addSubview(actionBar)
        canvasToPanel = canvas.trailingAnchor.constraint(equalTo: backgroundPanel.leadingAnchor)
        canvasToEdge = canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor)

        let titlebarBottom: NSLayoutYAxisAnchor
        if let guide = window.contentLayoutGuide as? NSLayoutGuide {
            titlebarBottom = guide.topAnchor
        } else {
            titlebarBottom = root.topAnchor
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),

            toolBar.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 76),
            toolBar.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -8),
            toolBar.topAnchor.constraint(equalTo: header.topAnchor),
            // In full screen the title bar hides; the row then keeps its minimum height.
            toolBar.bottomAnchor.constraint(equalTo: titlebarBottom).annotatePriority(.init(999)),
            toolBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),

            styleLine.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            styleLine.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            styleLine.topAnchor.constraint(equalTo: toolBar.bottomAnchor),
            styleLine.heightAnchor.constraint(equalToConstant: 1),

            styleBar.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            styleBar.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            styleBar.topAnchor.constraint(equalTo: styleLine.bottomAnchor),
            styleBar.heightAnchor.constraint(equalToConstant: Self.styleRowHeight),

            headerLine.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerLine.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerLine.topAnchor.constraint(equalTo: styleBar.bottomAnchor),
            headerLine.heightAnchor.constraint(equalToConstant: 1),
            headerLine.bottomAnchor.constraint(equalTo: header.bottomAnchor),

            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.topAnchor.constraint(equalTo: header.bottomAnchor),
            canvas.bottomAnchor.constraint(equalTo: actionBar.topAnchor),
            canvasToEdge,
            backgroundPanel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            backgroundPanel.topAnchor.constraint(equalTo: header.bottomAnchor),
            backgroundPanel.bottomAnchor.constraint(equalTo: actionBar.topAnchor),

            actionBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            actionBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            actionBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        window.initialFirstResponder = canvas
    }

    private func wire() {
        editor.observe { [weak self] change in
            self?.editorDidChange(change)
        }
        canvas.onZoomChange = { [weak self] zoom in self?.actionBar.setZoom(zoom) }
        canvas.onCropChange = { [weak self] in self?.styleBar.update() }
        canvas.onTextEditingChange = { [weak self] in self?.styleBar.update() }

        toolBar.onTool = { [weak self] tool in
            guard let self else { return }
            self.canvas.endTextEditing()
            if tool == .crop, self.editor.tool == .crop {
                self.canvas.applyCrop()
            } else {
                self.editor.setTool(tool)
            }
            self.window?.makeFirstResponder(self.canvas)
        }
        toolBar.onImageAction = { [weak self] action in self?.perform(action) }
        toolBar.onBackground = { [weak self] in self?.toggleBackgroundPanel() }

        actionBar.onUndo = { [weak self] in self?.canvas.undo(nil) }
        actionBar.onRedo = { [weak self] in self?.canvas.redo(nil) }
        actionBar.onZoom = { [weak self] command in
            guard let canvas = self?.canvas else { return }
            switch command {
            case .zoomIn: canvas.zoomIn()
            case .zoomOut: canvas.zoomOut()
            case .actualSize: canvas.zoomToActualSize()
            case .fit: canvas.zoomToFit()
            case .percent(let value): canvas.setZoom(value)
            }
        }
        actionBar.onCopy = { [weak self] in self?.copyImage() }
        actionBar.onSave = { [weak self] in self?.save() }
        actionBar.onSaveAs = { [weak self] in self?.saveAs() }
        actionBar.onSaveProject = { [weak self] in self?.saveProject() }
        actionBar.onPin = { [weak self] in self?.pin() }
        actionBar.onCopyText = { [weak self] in self?.copyText() }
        actionBar.onDone = { [weak self] in self?.done() }
        actionBar.dragHandle.provider = { [weak self] in self?.dragFile() }

        let center = NotificationCenter.default
        for name in [Notification.Name.NSUndoManagerCheckpoint, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
                     .NSUndoManagerDidCloseUndoGroup] {
            undoObservers.append(center.addObserver(forName: name, object: editor.undoManager, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshUndo() }
            })
        }
    }

    private func editorDidChange(_ change: AnnotateEditor.Change) {
        if !change.intersection([.tool, .selection, .settings, .document]).isEmpty {
            toolBar.update()
            styleBar.update()
        }
        if !change.intersection([.document, .analysis, .saved]).isEmpty, !backgroundPanel.isHidden {
            backgroundPanel.update()
        }
        if !change.intersection([.document, .saved]).isEmpty {
            refreshChrome()
        }
    }

    /// Title bar dot, size label, undo buttons.
    private func refreshChrome() {
        window?.isDocumentEdited = editor.isDirty
        let doc = editor.document
        let layout = AnnotateOutputLayout.make(for: doc, source: editor.outputSource())
        let width = Int((layout.outputSize.width * doc.scale).rounded())
        let height = Int((layout.outputSize.height * doc.scale).rounded())
        actionBar.setInfo("\(displayName) — \(width) × \(height)")
        refreshUndo()
    }

    private func refreshUndo() {
        let manager = editor.undoManager
        actionBar.setUndo(canUndo: manager.canUndo, canRedo: manager.canRedo,
                          undoTitle: manager.undoMenuItemTitle, redoTitle: manager.redoMenuItemTitle)
    }

    private func toggleBackgroundPanel() {
        let show = backgroundPanel.isHidden
        canvas.finishEditing()
        if show, editor.document.background == nil {
            editor.setBackground(AnnotateBackgroundPresets.last, name: "Add Background")
        }
        setBackgroundPanelVisible(show)
        window?.makeFirstResponder(canvas)
    }

    /// Shows or hides the background inspector at the right of the canvas.
    func setBackgroundPanelVisible(_ show: Bool) {
        backgroundPanel.isHidden = !show
        canvasToEdge.isActive = !show
        canvasToPanel.isActive = show
        toolBar.setBackgroundPanelVisible(show)
        if show { backgroundPanel.update() }
    }

    // MARK: Image actions

    private func perform(_ action: AnnotateToolBar.ImageAction) {
        canvas.finishEditing()
        if canvas.isCropping { canvas.applyCrop() }
        switch action {
        case .rotateLeft: editor.rotate(clockwise: false)
        case .rotateRight: editor.rotate(clockwise: true)
        case .flipHorizontal: editor.flip(horizontal: true)
        case .flipVertical: editor.flip(horizontal: false)
        case .resize: showResizeSheet()
        case .resetCrop: editor.crop(to: editor.document.baseRect)
        }
        window?.makeFirstResponder(canvas)
    }

    private func showResizeSheet() {
        guard let window else { return }
        let fields = AnnotateResizeFields(size: editor.document.canvasPixelSize)
        let alert = NSAlert()
        alert.messageText = "Resize Image"
        alert.informativeText = "Annotations are resized with the image."
        alert.addButton(withTitle: "Resize")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = fields
        alert.window.initialFirstResponder = fields.widthField
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let size = fields.size else { return }
            self?.editor.resizeImage(toPixels: size)
        }
    }

    // MARK: Output

    /// Finishes typing and a pending crop, then renders the finished image.
    func renderForExport() -> CGImage? {
        canvas.finishEditing()
        if canvas.isCropping { canvas.applyCrop() }
        guard let image = editor.renderOutput() else {
            Toast.error("Couldn't render the image")
            return nil
        }
        return image
    }

    /// The base file name for saving.
    private func suggestedBaseName() -> String {
        if let item { return FileNamer.baseName(for: item) }
        if let url = projectURL ?? sourceURL { return url.deletingPathExtension().lastPathComponent }
        return displayName
    }

    func copyImage() {
        guard let image = renderForExport() else { return }
        Exporter.copy(image: image, scale: editor.document.scale)
    }

    /// Puts the image back into the capture (its Quick Access card and history entry) and keeps an
    /// editable copy of the annotations next to history.
    @discardableResult
    private func updateItem(with image: CGImage) -> Bool {
        guard let item else { return false }
        guard let updated = HistoryStore.shared.replaceImage(of: item, with: image, scale: editor.document.scale) else {
            Toast.error("Couldn't update the capture")
            return false
        }
        self.item = updated
        AnnotateSidecarStore.save(editor.document, for: updated)
        return true
    }

    private func recordSavedPath(_ url: URL) {
        guard let id = item?.id, var current = HistoryStore.shared.item(id: id) else { return }
        current.savedPath = url.path
        HistoryStore.shared.update(current)
        item = current
    }

    func save() {
        if projectURL != nil, item == nil {
            if let url = projectURL { writeProject(to: url, announce: true) }
            return
        }
        guard let image = renderForExport() else { return }
        let updated = updateItem(with: image)
        let url = Exporter.save(image: image, scale: editor.document.scale, kind: item?.kind ?? .imported, baseName: suggestedBaseName())
        if let url { recordSavedPath(url) }
        if updated || url != nil { editor.markSaved() }
    }

    func saveAs() {
        guard let image = renderForExport() else { return }
        guard let url = Exporter.saveAs(image: image, scale: editor.document.scale, suggestedName: suggestedBaseName()) else { return }
        if updateItem(with: image) { recordSavedPath(url) }
        if item != nil || projectURL == nil { editor.markSaved() }
    }

    func saveProject() {
        guard let window else { return }
        canvas.finishEditing()
        if canvas.isCropping { canvas.applyCrop() }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [AnnotateProjectFile.contentType]
        panel.nameFieldStringValue = suggestedBaseName()
        panel.directoryURL = projectURL?.deletingLastPathComponent() ?? Prefs.saveLocationURL
        panel.canCreateDirectories = true
        panel.message = "A Facet project keeps every annotation editable."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, var url = panel.url else { return }
            if url.pathExtension.lowercased() != AnnotateProjectFile.fileExtension {
                url.appendPathExtension(AnnotateProjectFile.fileExtension)
            }
            guard self.writeProject(to: url, announce: true) else { return }
            if self.item == nil {
                self.projectURL = url
                self.displayName = url.deletingPathExtension().lastPathComponent
                self.window?.title = self.displayName
                self.window?.representedURL = url
                self.refreshChrome()
            }
        }
    }

    @discardableResult
    private func writeProject(to url: URL, announce: Bool) -> Bool {
        do {
            try AnnotateProjectFile.write(editor.document, to: url)
        } catch {
            Toast.error("Couldn't save the project", detail: error.localizedDescription)
            return false
        }
        if item == nil { editor.markSaved() }
        if announce {
            Toast.show("Project saved", detail: url.lastPathComponent, symbol: "square.and.arrow.down.fill") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        return true
    }

    func pin() {
        guard let image = renderForExport() else { return }
        PinController.shared.pin(image: image, scale: editor.document.scale, item: item)
    }

    func copyText() {
        guard let image = renderForExport() else { return }
        TextRecognizer.copyText(from: image)
    }

    private func dragFile() -> (url: URL, preview: NSImage)? {
        guard let image = renderForExport(),
              let url = Exporter.temporaryFile(image: image, scale: editor.document.scale, baseName: suggestedBaseName()) else {
            return nil
        }
        return (url, NSImage(cgImage: image, scale: editor.document.scale))
    }

    /// Writes the changes where they came from: the capture, the project, or (for an image file
    /// or a pinned image without a capture) a new file in the save folder.
    private func commitToOrigin() -> Bool {
        canvas.finishEditing()
        if canvas.isCropping { canvas.applyCrop() }
        if item == nil, let url = projectURL { return writeProject(to: url, announce: false) }
        guard let image = renderForExport() else { return false }
        if item != nil {
            guard updateItem(with: image) else { return false }
            editor.markSaved()
            return true
        }
        guard Exporter.save(image: image, scale: editor.document.scale, kind: .imported, baseName: suggestedBaseName()) != nil else {
            return false
        }
        editor.markSaved()
        return true
    }

    func done() {
        canvas.finishEditing()
        if canvas.isCropping { canvas.applyCrop() }
        if editor.isDirty {
            guard commitToOrigin() else { return }
        }
        allowClose = true
        window?.close()
    }

    // MARK: Keys

    /// Shortcuts the main menu doesn't have: zoom, duplicate, save, Done.
    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), !flags.contains(.control) else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)
        switch key {
        case "=", "+":
            canvas.zoomIn()
            return true
        case "-", "_":
            canvas.zoomOut()
            return true
        case "0" where !shift:
            canvas.zoomToActualSize()
            return true
        case "9" where !shift:
            canvas.zoomToFit()
            return true
        case "d" where !shift && !option:
            guard window?.firstResponder === canvas else { return false }
            canvas.duplicateSelection()
            return true
        case "s" where !option:
            if shift { saveAs() } else { save() }
            return true
        case "\r":
            if canvas.editingTextID != nil {
                canvas.endTextEditing()
            } else {
                done()
            }
            return true
        default:
            return false
        }
    }

    // MARK: Window

    private func placeWindow() {
        guard let window else { return }
        let others = NSApp.windows.filter { $0 !== window && $0.isVisible && $0 is AnnotateWindow }
        if window.setFrameUsingName(Self.frameName) {
            if let last = others.last {
                let topLeft = NSPoint(x: last.frame.minX + 26, y: last.frame.maxY - 26)
                window.setFrameTopLeftPoint(topLeft)
            }
        } else {
            let visible = (NSScreen.underMouse).visibleFrame
            let image = editor.document.canvasRect.size
            let chrome = CGSize(width: 48, height: Self.toolRowHeight + Self.styleRowHeight + AnnotateActionBar.height + 60)
            let width = min(visible.width * 0.85, max(window.minSize.width, image.width + chrome.width))
            let height = min(visible.height * 0.85, max(window.minSize.height, image.height + chrome.height))
            window.setFrame(NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height), display: false)
            if let last = others.last {
                window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 26, y: last.frame.maxY - 26))
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        window?.saveFrame(usingName: Self.frameName)
    }

    func windowDidMove(_ notification: Notification) {
        window?.saveFrame(usingName: Self.frameName)
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        editor.undoManager
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.finishEditing()
        if allowClose || !editor.isDirty { return true }
        let alert = NSAlert()
        if item != nil {
            alert.messageText = "Save changes to the capture?"
        } else if let url = projectURL {
            alert.messageText = "Save changes to “\(url.lastPathComponent)”?"
        } else {
            alert.messageText = "Save the annotated image?"
            alert.informativeText = "It will be saved to your save folder."
        }
        if alert.informativeText.isEmpty { alert.informativeText = "Your changes will be lost if you don't save them." }
        alert.addButton(withTitle: "Save")
        let discard = alert.addButton(withTitle: "Discard")
        discard.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                guard self.commitToOrigin() else { return }
                self.allowClose = true
                self.window?.close()
            case .alertSecondButtonReturn:
                self.allowClose = true
                self.window?.close()
            default:
                break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        canvas.finishEditing()
        styleBar.detachColorPanel()
        window?.saveFrame(usingName: Self.frameName)
        let handler = onClose
        onClose = nil
        handler?()
    }

    // MARK: Edit menu fallbacks (when the canvas isn't the first responder)

    @objc func undo(_ sender: Any?) { canvas.undo(sender) }
    @objc func redo(_ sender: Any?) { canvas.redo(sender) }
    @objc func copy(_ sender: Any?) { canvas.copy(sender) }
    @objc func cut(_ sender: Any?) { canvas.cut(sender) }
    @objc func paste(_ sender: Any?) { canvas.paste(sender) }
    @objc func delete(_ sender: Any?) { canvas.delete(sender) }
    override func selectAll(_ sender: Any?) { canvas.selectAll(sender) }
}

extension AnnotateWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        canvas.validateMenuItem(menuItem)
    }
}

/// The editor's window: it routes the shortcuts the main menu doesn't have to its controller.
final class AnnotateWindow: NSWindow {
    weak var annotateController: AnnotateWindowController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if annotateController?.handleKeyEquivalent(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Keys that reach the window itself (nothing focused, after a sheet) go to the canvas.
    override func keyDown(with event: NSEvent) {
        if firstResponder === self, let canvas = annotateController?.canvas {
            makeFirstResponder(canvas)
            canvas.keyDown(with: event)
            return
        }
        super.keyDown(with: event)
    }
}

/// Width and height fields (pixels) for Resize Image, linked by a lock.
final class AnnotateResizeFields: NSView, NSTextFieldDelegate {
    let widthField = NSTextField()
    let heightField = NSTextField()
    private let lock = NSButton(checkboxWithTitle: "Keep proportions", target: nil, action: nil)
    private let original: CGSize

    init(size: CGSize) {
        original = CGSize(width: max(1, size.width), height: max(1, size.height))
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.minimum = 1
        formatter.maximum = 30000
        formatter.allowsFloats = false
        for (field, value) in [(widthField, size.width), (heightField, size.height)] {
            field.formatter = formatter
            field.integerValue = Int(value.rounded())
            field.alignment = .right
            field.delegate = self
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 72).isActive = true
        }
        lock.state = .on
        let row = AnnotateUI.hStack([widthField, AnnotateUI.label("×", size: 13), heightField, AnnotateUI.label("pixels", size: 12)])
        let column = NSStackView(views: [row, lock])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The size entered, nil when a field is not a positive number.
    var size: CGSize? {
        let w = Int(widthField.stringValue.filter(\.isNumber)) ?? 0
        let h = Int(heightField.stringValue.filter(\.isNumber)) ?? 0
        guard w > 0, h > 0, w <= 30000, h <= 30000 else { return nil }
        return CGSize(width: w, height: h)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard lock.state == .on, let field = notification.object as? NSTextField else { return }
        let ratio = original.width / original.height
        if field === widthField, let w = Double(widthField.stringValue.filter(\.isNumber)), w > 0 {
            heightField.integerValue = max(1, Int((w / ratio).rounded()))
        } else if field === heightField, let h = Double(heightField.stringValue.filter(\.isNumber)), h > 0 {
            widthField.integerValue = max(1, Int((h * ratio).rounded()))
        }
    }
}
