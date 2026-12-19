import AppKit

// Mouse, trackpad and keyboard handling of the canvas: drawing every kind of object, selecting,
// moving (Shift locks the axis), resizing with handles, the crop frame, zoom and pan, cursors and
// the single-letter tool shortcuts.

extension AnnotateCanvasView {
    func snapshot() -> Snapshot {
        Snapshot(document: editor.document, selection: editor.selection)
    }

    // MARK: Hit testing

    /// How far from an object a click still hits it, in document points.
    var hitTolerance: CGFloat { 5 / max(zoom, 0.01) }

    /// The topmost object at a document point. `interiorForAll` counts the inside of outlined
    /// shapes (the select tool); drawing tools only pick up outlines, text and counters.
    func topObject(at p: CGPoint, interiorForAll: Bool) -> AnnotateObject? {
        for object in editor.document.objects.reversed() {
            let interior = interiorForAll || object.kind.isSolidForDrawingTools
            if AnnotateGeometry.hitTest(object, at: p, tolerance: hitTolerance, interior: interior) { return object }
        }
        return nil
    }

    /// A handle of the single selected object under a view point. Endpoints win over the bend handle.
    func handle(atView p: CGPoint) -> (object: AnnotateObject, handle: AnnotateHandle)? {
        guard editingTextID == nil, !isCropping, let object = editor.singleSelection else { return nil }
        let radius = AnnotateOverlayView.handleDiameter / 2 + 4
        let handles = AnnotateGeometry.handles(for: object).sorted { a, b in a.handle != .curve && b.handle == .curve }
        for (handle, point) in handles where viewPoint(fromDoc: point).distance(to: p) <= radius {
            return (object, handle)
        }
        return nil
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let d = docPoint(fromView: p)
        if editingTextID != nil {
            endTextEditing()
            window?.makeFirstResponder(self)
            // With the text tool, the click that ends typing doesn't start a new text.
            if editor.tool == .text, topObject(at: d, interiorForAll: true)?.kind != .text { return }
        }
        window?.makeFirstResponder(self)
        if case .none = interaction {} else { cancelInteraction() }
        shiftClickDeselect = nil

        if spaceHeld {
            interaction = .panning(last: p)
            NSCursor.closedHand.set()
            return
        }
        if isCropping {
            cropMouseDown(view: p, doc: d)
            return
        }
        let shift = event.modifierFlags.contains(.shift)

        if event.clickCount == 2, let hit = topObject(at: d, interiorForAll: true), hit.kind == .text {
            beginTextEditing(existing: hit.id)
            return
        }
        if let (object, handle) = handle(atView: p) {
            interaction = .resizing(id: object.id, handle: handle, original: object, snapshot: snapshot())
            return
        }

        let tool = editor.tool
        if tool == .select {
            if let hit = topObject(at: d, interiorForAll: true) {
                var selection = editor.selection
                if shift {
                    if selection.contains(hit.id) {
                        // Deselected on mouse up, unless Shift-dragging the selection.
                        shiftClickDeselect = hit.id
                    } else {
                        selection.append(hit.id)
                    }
                } else if !selection.contains(hit.id) {
                    selection = [hit.id]
                }
                editor.select(selection)
                startMove(ids: editor.selection, at: d)
            } else {
                let base = shift ? editor.selection : []
                if !shift { editor.select([]) }
                interaction = .rubberBand(start: d, current: d, base: base)
                overlayView.needsDisplay = true
            }
            return
        }

        // Drawing tools still pick up existing objects (by their outline) to move them.
        if let hit = topObject(at: d, interiorForAll: false) {
            if tool == .text, hit.kind == .text {
                beginTextEditing(existing: hit.id)
                return
            }
            editor.select([hit.id])
            startMove(ids: [hit.id], at: d)
            return
        }
        startCreating(tool: tool, at: d)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let d = docPoint(fromView: p)
        let shift = event.modifierFlags.contains(.shift)
        let option = event.modifierFlags.contains(.option)
        switch interaction {
        case .none:
            break
        case .panning(let last):
            interaction = .panning(last: p)
            scroll(by: CGPoint(x: p.x - last.x, y: p.y - last.y))
        case .creating(let id, let start, _):
            updateCreation(id: id, start: start, to: d, shift: shift, option: option)
        case .stroking(let id, let raw, let snapshot):
            var points = raw
            if let last = points.last, last.distance(to: d) * zoom < 0.5 { break }
            points.append(d)
            interaction = .stroking(id: id, raw: points, snapshot: snapshot)
            updateStroke(id: id, raw: points, shift: shift)
        case .moving(let ids, let start, let originals, _):
            var delta = d - start
            if shift {
                if abs(delta.x) >= abs(delta.y) { delta.y = 0 } else { delta.x = 0 }
            }
            // Whole export pixels keep moved images and effects crisp.
            let s = editor.document.scale
            delta = CGPoint(x: (delta.x * s).rounded() / s, y: (delta.y * s).rounded() / s)
            editor.updateLive { doc in
                for id in ids {
                    guard let original = originals[id] else { continue }
                    doc.update(id) { object in
                        object = original
                        object.offset(by: delta)
                    }
                }
            }
        case .resizing(let id, let handle, let original, _):
            let updated = AnnotateGeometry.applying(handle, to: d, original: original, shift: shift)
            editor.updateLive { doc in
                doc.update(id) { $0 = updated }
            }
        case .rubberBand(let start, _, let base):
            interaction = .rubberBand(start: start, current: d, base: base)
            let band = CGRect(corner: start, d)
            let hits = editor.document.objects.filter { AnnotateGeometry.bounds(of: $0).intersects(band) }.map(\.id)
            editor.select(base + hits)
            overlayView.needsDisplay = true
        case .cropping:
            cropDragged(to: d, shift: shift)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let shift = event.modifierFlags.contains(.shift)
        let current = interaction
        interaction = .none
        let deselect = shiftClickDeselect
        shiftClickDeselect = nil
        switch current {
        case .none:
            break
        case .panning:
            break
        case .creating(let id, _, let snapshot):
            finishCreation(id: id, snapshot: snapshot)
        case .stroking(let id, let raw, let snapshot):
            finishStroke(id: id, raw: raw, shift: shift, snapshot: snapshot)
        case .moving(_, _, _, let snapshot):
            if let deselect, editor.document == snapshot.document {
                editor.select(editor.selection.filter { $0 != deselect })
                break
            }
            editor.updateLive { $0.growCanvasForImages() }
            editor.commit(from: snapshot.document, selection: snapshot.selection, name: "Move")
        case .resizing(let id, _, _, let snapshot):
            if let object = editor.document.object(id), object.kind.isBoxLike {
                let rounded = editor.document.pixelRounded(object.rect.standardized)
                editor.updateLive { doc in
                    doc.update(id) { $0.rect = rounded }
                    doc.growCanvasForImages()
                }
            }
            editor.commit(from: snapshot.document, selection: snapshot.selection, name: "Resize")
        case .rubberBand:
            overlayView.needsDisplay = true
        case .cropping:
            cropDidChange(final: true)
        }
        updateCursor(at: p)
    }

    // The middle button pans.
    override func otherMouseDown(with event: NSEvent) {
        guard case .none = interaction else { return }
        interaction = .panning(last: convert(event.locationInWindow, from: nil))
        NSCursor.closedHand.set()
    }

    override func otherMouseDragged(with event: NSEvent) {
        if case .panning = interaction { mouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if case .panning = interaction { mouseUp(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if editingTextID != nil { endTextEditing() }
        window?.makeFirstResponder(self)
        if !isCropping, let hit = topObject(at: docPoint(fromView: p), interiorForAll: true), !editor.selection.contains(hit.id) {
            editor.select([hit.id])
        }
        super.rightMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !isCropping else { return nil }
        let menu = NSMenu()
        let hasSelection = !editor.selection.isEmpty
        if hasSelection {
            menu.addItem(withTitle: "Cut", action: #selector(cut(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        if hasSelection {
            menu.addItem(ClosureMenuItem(title: "Duplicate") { [weak self] in self?.duplicateSelection() })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Bring to Front") { [weak self] in self?.editor.bringSelectionToFront() })
            menu.addItem(ClosureMenuItem(title: "Send to Back") { [weak self] in self?.editor.sendSelectionToBack() })
            menu.addItem(.separator())
            menu.addItem(withTitle: "Delete", action: #selector(delete(_:)), keyEquivalent: "")
        } else {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        }
        for item in menu.items where item.action != nil && item.target == nil { item.target = self }
        return menu
    }

    func startMove(ids: [UUID], at d: CGPoint) {
        var originals: [UUID: AnnotateObject] = [:]
        for id in ids {
            if let object = editor.document.object(id) { originals[id] = object }
        }
        guard !originals.isEmpty else { return }
        interaction = .moving(ids: ids, start: d, originals: originals, snapshot: snapshot())
    }

    // MARK: Creating objects

    func startCreating(tool: AnnotateTool, at d: CGPoint) {
        guard let kind = tool.objectKind else { return }
        let before = snapshot()
        var object = editor.settings.makeObject(kind)
        switch kind {
        case .text:
            beginNewText(at: d, snapshot: before)
            return
        case .counter:
            object.rect = CGRect(x: d.x, y: d.y, width: 0, height: 0)
            object.normalize()
        case .pencil, .highlighter:
            object.points = [d]
        case .line, .arrow:
            object.points = [d, d]
        default:
            object.rect = CGRect(origin: d, size: .zero)
        }
        let id = object.id
        editor.updateLive(select: [id]) { $0.objects.append(object) }
        if kind.isStroke {
            interaction = .stroking(id: id, raw: [d], snapshot: before)
            updateStroke(id: id, raw: [d], shift: false)
        } else {
            interaction = .creating(id: id, start: d, snapshot: before)
        }
    }

    func updateCreation(id: UUID, start: CGPoint, to d: CGPoint, shift: Bool, option: Bool) {
        guard var object = editor.document.object(id) else { return }
        switch object.kind {
        case .counter:
            object.rect = CGRect(x: d.x, y: d.y, width: 0, height: 0)
            object.normalize()
        case .line, .arrow:
            let end = shift ? AnnotateGeometry.snapAngle(from: start, to: d) : d
            object.points = [start, end]
            if object.kind == .arrow, editor.settings.arrowStyle == .curved {
                object.control = start.distance(to: end) > 2 ? AnnotateGeometry.defaultControl(start: start, end: end) : nil
            }
        default:
            object.rect = AnnotateGeometry.rect(from: start, to: d, square: shift, fromCenter: option)
        }
        let updated = object
        editor.updateLive { $0.update(id) { $0 = updated } }
    }

    /// The stroke for the raw points so far: freehand, or straight with Shift; highlighter strokes
    /// over a line of text snap to it.
    private func strokeObject(_ original: AnnotateObject, raw: [CGPoint], shift: Bool, final: Bool) -> AnnotateObject {
        var object = original
        if shift, let first = raw.first, let last = raw.last {
            object.points = [first, AnnotateGeometry.snapAngle(from: first, to: last)]
            object.straight = true
        } else {
            object.points = final ? AnnotateGeometry.smoothStroke(raw, tolerance: max(0.3, 0.75 / max(zoom, 0.01))) : raw
            object.straight = false
        }
        if object.kind == .highlighter {
            object.lineWidth = editor.settings.highlighterWidth
            if let snapped = editor.snappedHighlight(object) { object = snapped }
        }
        return object
    }

    func updateStroke(id: UUID, raw: [CGPoint], shift: Bool) {
        guard let object = editor.document.object(id) else { return }
        let updated = strokeObject(object, raw: raw, shift: shift, final: false)
        editor.updateLive { $0.update(id) { $0 = updated } }
    }

    private func finishStroke(id: UUID, raw: [CGPoint], shift: Bool, snapshot: Snapshot) {
        guard let object = editor.document.object(id) else {
            editor.revert(to: snapshot.document, selection: snapshot.selection)
            return
        }
        // A highlighter click without a drag would leave a blob; drop it.
        let extent = AnnotateGeometry.boundingBox(raw)
        if object.kind == .highlighter, max(extent.width, extent.height) * zoom < 3 {
            editor.revert(to: snapshot.document, selection: snapshot.selection)
            editor.select([])
            return
        }
        let updated = strokeObject(object, raw: raw, shift: shift, final: true)
        editor.updateLive { $0.update(id) { $0 = updated } }
        editor.commit(from: snapshot.document, selection: snapshot.selection, name: "Add \(object.kind.title)")
    }

    private func finishCreation(id: UUID, snapshot: Snapshot) {
        guard let object = editor.document.object(id) else {
            editor.revert(to: snapshot.document, selection: snapshot.selection)
            return
        }
        let tooSmall: Bool
        switch object.kind {
        case .counter:
            tooSmall = false
        case .line, .arrow:
            tooSmall = object.points.count < 2 || object.points[0].distance(to: object.points[1]) * zoom < 4
        default:
            let r = object.rect.standardized
            tooSmall = r.width * zoom < 3 || r.height * zoom < 3
        }
        if tooSmall {
            // A click without a drag only clears the selection.
            editor.revert(to: snapshot.document, selection: snapshot.selection)
            editor.select([])
            return
        }
        if object.kind.isBoxLike {
            let rounded = editor.document.pixelRounded(object.rect.standardized)
            editor.updateLive { $0.update(id) { $0.rect = rounded } }
        }
        editor.commit(from: snapshot.document, selection: snapshot.selection, name: "Add \(object.kind.title)")
    }

    func duplicateSelection() {
        finishEditing()
        editor.duplicateSelection()
    }

    // MARK: Crop

    private func cropMouseDown(view p: CGPoint, doc d: CGPoint) {
        let crop = cropRect ?? editor.document.canvasRect
        cropRect = crop
        let frame = viewRect(fromDoc: crop)
        for handle in AnnotateHandle.boxHandles {
            let point = AnnotateGeometry.point(of: handle, in: frame)
            if point.distance(to: p) <= 11 {
                interaction = .cropping(drag: .handle(handle), start: d, original: crop)
                return
            }
        }
        if frame.contains(p) {
            interaction = .cropping(drag: .move, start: d, original: crop)
            NSCursor.closedHand.set()
        } else {
            interaction = .cropping(drag: .new, start: d, original: crop)
        }
    }

    private func cropDragged(to d: CGPoint, shift: Bool) {
        guard case .cropping(let drag, let start, let original) = interaction else { return }
        let ratio = cropAspectRatio()
        var r: CGRect
        switch drag {
        case .new:
            guard start.distance(to: d) * zoom >= 3 else { return }
            if let ratio {
                r = AnnotateGeometry.rect(from: start, to: d, aspect: ratio)
            } else {
                r = AnnotateGeometry.rect(from: start, to: d, square: shift, fromCenter: false)
            }
        case .move:
            r = original.offsetBy(dx: d.x - start.x, dy: d.y - start.y)
        case .handle(let handle):
            r = AnnotateGeometry.resizedRect(original, handle: handle, to: d, keepAspect: shift, aspect: ratio)
            r = snapCropEdges(r.standardized, moving: handle)
        }
        let rounded = editor.document.pixelRounded(r.standardized)
        guard rounded.width * editor.document.scale >= 1, rounded.height * editor.document.scale >= 1 else { return }
        cropRect = rounded
        cropDidChange(final: false)
    }

    /// Pulls dragged crop edges onto the screenshot's edges when they come close.
    private func snapCropEdges(_ r: CGRect, moving handle: AnnotateHandle) -> CGRect {
        guard cropAspectRatio() == nil else { return r }
        let base = editor.document.baseRect
        let reach = 6 / max(zoom, 0.01)
        func snap(_ value: CGFloat, _ targets: [CGFloat]) -> CGFloat {
            targets.first { abs($0 - value) <= reach } ?? value
        }
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        let xs = [base.minX, base.maxX], ys = [base.minY, base.maxY]
        switch handle {
        case .left, .topLeft, .bottomLeft: minX = snap(minX, xs)
        case .right, .topRight, .bottomRight: maxX = snap(maxX, xs)
        default: break
        }
        switch handle {
        case .top, .topLeft, .topRight: minY = snap(minY, ys)
        case .bottom, .bottomLeft, .bottomRight: maxY = snap(maxY, ys)
        default: break
        }
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    /// After the pending crop changed. While dragging only the frame is redrawn; at the end the
    /// view refits, so a crop dragged past the image can keep growing.
    func cropDidChange(final: Bool) {
        if final {
            if isFitting {
                zoomToFit()
            } else {
                clampCenter()
                viewTransformChanged()
            }
        }
        overlayView.needsDisplay = true
        onCropChange?()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let commandLike = !flags.isDisjoint(with: [.command, .control, .option])
        switch event.keyCode {
        case 53: // Esc
            if case .none = interaction {} else {
                cancelInteraction()
                return
            }
            if isCropping {
                cancelCrop()
            } else if !editor.selection.isEmpty {
                editor.select([])
            }
            return
        case 36, 76: // Return, Enter
            if isCropping {
                applyCrop()
                return
            }
            if let object = editor.singleSelection, object.kind == .text {
                beginTextEditing(existing: object.id)
                return
            }
        case 51, 117: // Delete, Forward Delete
            if !isCropping, !commandLike {
                finishEditing()
                editor.deleteSelection()
                return
            }
        case 123, 124, 125, 126: // Arrows
            guard !commandLike else { break }
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            var delta = CGPoint.zero
            switch event.keyCode {
            case 123: delta.x = -step
            case 124: delta.x = step
            case 125: delta.y = step
            default: delta.y = -step
            }
            if isCropping, let crop = cropRect {
                cropRect = crop.offsetBy(dx: delta.x, dy: delta.y)
                cropDidChange(final: true)
            } else if !editor.selection.isEmpty {
                editor.nudgeSelection(by: delta)
            } else {
                scroll(by: CGPoint(x: -delta.x * 4, y: -delta.y * 4))
            }
            return
        case 49: // Space: hold to pan
            if !event.isARepeat {
                spaceHeld = true
                updateCursor()
            }
            return
        default:
            break
        }
        if !commandLike, let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1,
           let tool = AnnotateTool.forShortcut(key) {
            if tool != editor.tool { editor.setTool(tool) }
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            spaceHeld = false
            updateCursor()
            return
        }
        super.keyUp(with: event)
    }

    // MARK: Zoom and pan gestures

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let flags = event.modifierFlags
        if flags.contains(.command) || flags.contains(.option) {
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
            setZoom(zoom * exp(delta), anchor: p)
            return
        }
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas {
            dx *= 12
            dy *= 12
        }
        if flags.contains(.shift), dx == 0 { swap(&dx, &dy) }
        scroll(by: CGPoint(x: dx, y: dy))
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        setZoom(zoom * (1 + event.magnification), anchor: p)
    }

    override func smartMagnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isFitting && abs(zoom - 1) > 0.01 {
            setZoom(1, anchor: p)
        } else {
            zoomToFit()
        }
    }

    // MARK: Cursor and hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        var hover: UUID?
        if editor.tool == .select, !isCropping, editingTextID == nil {
            hover = topObject(at: docPoint(fromView: p), interiorForAll: true)?.id
        }
        if hover != hoverObjectID {
            hoverObjectID = hover
            overlayView.needsDisplay = true
        }
        cursor(at: p).set()
    }

    override func mouseExited(with event: NSEvent) {
        if hoverObjectID != nil {
            hoverObjectID = nil
            overlayView.needsDisplay = true
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        updateCursor()
    }

    func updateCursor(at point: CGPoint? = nil) {
        guard let window else { return }
        let p = point ?? convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(p) else { return }
        if let textEditor, textEditor.frame.contains(p) { return }
        cursor(at: p).set()
    }

    func cursor(at p: CGPoint) -> NSCursor {
        if case .panning = interaction { return .closedHand }
        if case .moving = interaction { return .closedHand }
        if spaceHeld { return .openHand }
        let d = docPoint(fromView: p)
        if isCropping {
            if let crop = cropRect {
                let frame = viewRect(fromDoc: crop)
                for handle in AnnotateHandle.boxHandles where AnnotateGeometry.point(of: handle, in: frame).distance(to: p) <= 11 {
                    return handle.cursor
                }
                if frame.contains(p) { return .openHand }
            }
            return .crosshair
        }
        if let (_, handle) = handle(atView: p) { return handle.cursor }
        switch editor.tool {
        case .select:
            return topObject(at: d, interiorForAll: true) != nil ? .openHand : .arrow
        case .text:
            if let hit = topObject(at: d, interiorForAll: false), hit.kind != .text { return .openHand }
            return .iBeam
        default:
            return topObject(at: d, interiorForAll: false) != nil ? .openHand : .crosshair
        }
    }
}
