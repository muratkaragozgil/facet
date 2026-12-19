import AppKit
import UniformTypeIdentifiers

// Inline text editing, the Edit menu actions (undo, cut, copy, paste, delete, select all), and
// images arriving by paste or drag and drop (Combine).

extension AnnotateCanvasView: NSTextViewDelegate, NSMenuItemValidation {
    // MARK: Text editing

    /// Starts a new text object at a document point and types into it.
    func beginNewText(at d: CGPoint, snapshot: Snapshot) {
        var object = editor.settings.makeObject(.text)
        object.text = ""
        object.normalize()
        let insets = AnnotateTextLayout.insets(object.textStyle, size: object.fontSize)
        object.rect.origin = CGPoint(x: d.x - insets.width, y: d.y - object.rect.height / 2)
        let id = object.id
        let added = object
        editor.updateLive(select: [id]) { $0.objects.append(added) }
        startTextSession(id: id, snapshot: snapshot, isNew: true)
    }

    /// Types into an existing text object (double-click, Return, or a click with the text tool).
    func beginTextEditing(existing id: UUID) {
        guard editor.document.object(id)?.kind == .text, editingTextID != id else { return }
        endTextEditing()
        if case .none = interaction {} else { cancelInteraction() }
        if editor.tool == .crop { return }
        editor.select([id])
        startTextSession(id: id, snapshot: snapshot(), isNew: false)
    }

    private func startTextSession(id: UUID, snapshot: Snapshot, isNew: Bool) {
        guard let object = editor.document.object(id) else { return }
        editingTextID = id
        editingSession = (snapshot, isNew)
        textUndoManager = UndoManager()
        let textView = AnnotateInlineTextView()
        textView.string = object.text
        textView.apply(object, zoom: zoom)
        textView.delegate = self
        addSubview(textView)
        textEditor = textView
        positionTextEditor()
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: (object.text as NSString).length, length: 0))
        refresh()
        onTextEditingChange?()
    }

    /// Ends typing: keeps the text as one undo step, or drops an empty text object.
    func endTextEditing() {
        guard let id = editingTextID else { return }
        let session = editingSession
        let textView = textEditor
        editingTextID = nil
        editingSession = nil
        textEditor = nil
        textView?.delegate = nil
        let hadFocus = textView != nil && window?.firstResponder === textView
        textView?.removeFromSuperview()
        if hadFocus { window?.makeFirstResponder(self) }

        let raw = editor.document.object(id)?.text ?? ""
        var trimmed = raw
        while let last = trimmed.last, last.isWhitespace || last.isNewline { trimmed.removeLast() }
        if trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let session, session.isNew {
                editor.revert(to: session.snapshot.document, selection: [])
            } else {
                editor.updateLive(select: []) { $0.objects.removeAll { $0.id == id } }
                if let session {
                    editor.commit(from: session.snapshot.document, selection: session.snapshot.selection, name: "Delete Text")
                }
            }
        } else {
            if trimmed != raw {
                let text = trimmed
                editor.updateLive { doc in
                    doc.update(id) {
                        $0.text = text
                        $0.normalize()
                    }
                }
            }
            if let session {
                editor.commit(from: session.snapshot.document, selection: session.snapshot.selection,
                              name: session.isNew ? "Add Text" : "Edit Text")
            }
        }
        refresh()
        onTextEditingChange?()
    }

    /// Keeps the text view over its object (after typing, zooming, scrolling or restyling).
    func positionTextEditor() {
        guard let textView = textEditor else { return }
        guard let id = editingTextID, let object = editor.document.object(id) else {
            endTextEditing()
            return
        }
        textView.apply(object, zoom: zoom)
        let frame = viewRect(fromDoc: AnnotateTextLayout.textFrame(object))
        let caretRoom = max(6, object.fontSize * zoom * 0.6)
        let wrapWidth = object.textWidth.map { $0 * zoom }
        textView.textContainer?.containerSize = NSSize(width: wrapWidth ?? 1_000_000, height: 1_000_000)
        textView.frame = CGRect(x: frame.minX, y: frame.minY, width: (wrapWidth ?? frame.width) + caretRoom,
                                height: max(frame.height, object.fontSize * zoom) + 2)
    }

    func textDidChange(_ notification: Notification) {
        guard let textView = textEditor, let id = editingTextID else { return }
        let text = textView.string
        editor.updateLive { doc in
            doc.update(id) {
                $0.text = text
                $0.normalize()
            }
        }
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endTextEditing()
            return true
        }
        return false
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        textUndoManager
    }

    // MARK: Edit menu

    @objc func undo(_ sender: Any?) {
        if editingTextID != nil, textUndoManager.canUndo {
            textUndoManager.undo()
            return
        }
        finishEditing()
        if editor.undoManager.canUndo { editor.undoManager.undo() }
    }

    @objc func redo(_ sender: Any?) {
        if editingTextID != nil, textUndoManager.canRedo {
            textUndoManager.redo()
            return
        }
        finishEditing()
        if editor.undoManager.canRedo { editor.undoManager.redo() }
    }

    @objc func copy(_ sender: Any?) {
        finishEditing()
        if let clipboard = editor.clipboardForSelection() {
            clipboard.write(to: .general)
            lastPasteChangeCount = NSPasteboard.general.changeCount
            pasteCount = 0
        } else {
            copyImage()
        }
    }

    @objc func cut(_ sender: Any?) {
        finishEditing()
        guard let clipboard = editor.clipboardForSelection() else { return }
        clipboard.write(to: .general)
        lastPasteChangeCount = NSPasteboard.general.changeCount
        pasteCount = 0
        editor.deleteSelection()
    }

    @objc func paste(_ sender: Any?) {
        finishEditing()
        guard !isCropping else { return }
        let pasteboard = NSPasteboard.general
        if let clipboard = AnnotateClipboard.read(from: pasteboard) {
            if pasteboard.changeCount != lastPasteChangeCount {
                lastPasteChangeCount = pasteboard.changeCount
                pasteCount = 0
            }
            pasteCount += 1
            let step = CGFloat(16 * pasteCount)
            editor.paste(clipboard, offset: CGPoint(x: step, y: step))
            return
        }
        let images = AnnotateImageImport.images(from: pasteboard)
        if !images.isEmpty {
            addImages(images, around: visibleDocCenter)
            return
        }
        if let string = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty {
            var object = editor.settings.makeObject(.text)
            object.text = String(string.prefix(5000))
            object.normalize()
            let c = visibleDocCenter
            object.rect.origin = CGPoint(x: c.x - object.rect.width / 2, y: c.y - object.rect.height / 2)
            editor.add(object, name: "Paste Text")
        }
    }

    @objc func delete(_ sender: Any?) {
        finishEditing()
        editor.deleteSelection()
    }

    override func selectAll(_ sender: Any?) {
        finishEditing()
        guard !isCropping else { return }
        if editor.tool != .select { editor.setTool(.select) }
        editor.selectAll()
    }

    /// Copies the finished image (⌘C with nothing selected, the Copy button).
    func copyImage() {
        finishEditing()
        if isCropping { applyCrop() }
        guard let image = editor.renderOutput() else {
            Toast.error("Couldn't render the image")
            return
        }
        Exporter.copy(image: image, scale: editor.document.scale)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undo(_:)):
            let text = editingTextID != nil && textUndoManager.canUndo
            let manager = text ? textUndoManager : editor.undoManager
            menuItem.title = manager.undoMenuItemTitle
            return manager.canUndo
        case #selector(redo(_:)):
            let text = editingTextID != nil && textUndoManager.canRedo
            let manager = text ? textUndoManager : editor.undoManager
            menuItem.title = manager.redoMenuItemTitle
            return manager.canRedo
        case #selector(cut(_:)), #selector(delete(_:)):
            return !isCropping && !editor.selection.isEmpty
        case #selector(copy(_:)):
            return true
        case #selector(paste(_:)):
            return !isCropping && Self.pasteboardHasContent(.general)
        case #selector(selectAll(_:)):
            return !isCropping && !editor.document.objects.isEmpty
        default:
            return true
        }
    }

    static func pasteboardHasContent(_ pasteboard: NSPasteboard) -> Bool {
        let types = pasteboard.types ?? []
        return types.contains(AnnotateClipboard.pasteboardType) || AnnotateImageImport.canRead(pasteboard) || types.contains(.string)
    }

    // MARK: Combine: images by paste and drag and drop

    func addImages(_ images: [(image: CGImage, scale: CGFloat)], around point: CGPoint) {
        finishEditing()
        if isCropping { applyCrop() }
        for (index, entry) in images.enumerated() {
            let offset = CGFloat(index) * 24
            editor.addImage(entry.image, scale: entry.scale, centeredAt: CGPoint(x: point.x + offset, y: point.y + offset))
        }
        if editor.tool != .select { editor.setTool(.select) }
        editor.select(Array(editor.selection.suffix(1)))
    }

    private func acceptsDrop(_ sender: NSDraggingInfo) -> Bool {
        if let source = sender.draggingSource as? NSView, source.window === window { return false }
        return AnnotateImageImport.canRead(sender.draggingPasteboard)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsDrop(sender) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsDrop(sender) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsDrop(sender) else { return false }
        let images = AnnotateImageImport.images(from: sender.draggingPasteboard)
        guard !images.isEmpty else { return false }
        let point = docPoint(fromView: convert(sender.draggingLocation, from: nil))
        addImages(images, around: point)
        window?.makeFirstResponder(self)
        return true
    }
}

/// Reads images from a pasteboard: image files first, then PNG or TIFF data.
enum AnnotateImageImport {
    private static let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true,
        .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]

    static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions) { return true }
        let types = pasteboard.types ?? []
        return types.contains(.png) || types.contains(.tiff)
    }

    static func images(from pasteboard: NSPasteboard) -> [(image: CGImage, scale: CGFloat)] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL], !urls.isEmpty {
            let loaded = urls.prefix(12).compactMap { AnnotateImageOps.loadOriented(from: $0) }
            if !loaded.isEmpty { return loaded }
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type), let loaded = CGImage.load(data: data) {
                return [loaded]
            }
        }
        return []
    }
}
