import AppKit

/// Shows a document and lets you draw on it.
///
/// Rendering is split in two so dragging stays smooth on 5K captures: the screenshot plus every
/// annotation below the selection is rendered once into a cached composite at export resolution
/// (shown by GPU-scaled layers, tiled for very large images), and the selected objects plus
/// everything above them are redrawn per frame at screen resolution into a "live" layer. Both use
/// `AnnotateRenderer`, the same code as export.
///
/// Mouse and keyboard handling live in `AnnotateCanvasInteraction.swift`, text editing, the
/// pasteboard and drag and drop in `AnnotateCanvasEditing.swift`.
final class AnnotateCanvasView: NSView {
    struct Snapshot {
        var document: AnnotateDocument
        var selection: [UUID]
    }

    enum CropDrag {
        case new
        case move
        case handle(AnnotateHandle)
    }

    enum Interaction {
        case none
        /// Drawing a new box, line, arrow or counter.
        case creating(id: UUID, start: CGPoint, snapshot: Snapshot)
        /// Drawing a pencil or highlighter stroke.
        case stroking(id: UUID, raw: [CGPoint], snapshot: Snapshot)
        case moving(ids: [UUID], start: CGPoint, originals: [UUID: AnnotateObject], snapshot: Snapshot)
        case resizing(id: UUID, handle: AnnotateHandle, original: AnnotateObject, snapshot: Snapshot)
        case rubberBand(start: CGPoint, current: CGPoint, base: [UUID])
        /// View coordinates.
        case panning(last: CGPoint)
        case cropping(drag: CropDrag, start: CGPoint, original: CGRect)
    }

    struct CompositeKey: Equatable {
        var baseID: UUID
        var scale: CGFloat
        var canvasRect: CGRect
        var canvasFill: RGBA
        var objects: [AnnotateObject]
        var spotlights: [AnnotateObject]
        var layout: AnnotateOutputLayout
        var wallpaper: ObjectIdentifier?
    }

    let editor: AnnotateEditor

    /// Called when the zoom changes (the action bar shows it).
    var onZoomChange: ((CGFloat) -> Void)?
    /// Called when the pending crop changes (the style bar shows its size).
    var onCropChange: (() -> Void)?
    /// Called when inline text editing starts or ends.
    var onTextEditingChange: (() -> Void)?

    // Views, bottom to top: checkerboard, composite tiles, live layer, overlay, text editor.
    let checkerView = AnnotateCheckerView()
    var tileViews: [AnnotateLayerImageView] = []
    let liveView = AnnotateLayerImageView()
    private(set) lazy var overlayView = AnnotateOverlayView(canvas: self)

    // View transform: a point of output space appears at `p * zoom + outputOrigin`.
    var zoom: CGFloat = 1
    /// The output-space point at the middle of the view.
    var center = CGPoint.zero
    /// Zoom follows the window size until the user zooms or scrolls.
    var isFitting = true
    /// Document space to output space (the export layout, or the whole document while cropping).
    private(set) var outputLayout = AnnotateOutputLayout.plain(.zero)

    // Cached composite (everything below the live objects).
    var composite: CGImage?
    var compositeKey: CompositeKey?
    var compositeScale: CGFloat = 1

    // Interaction state.
    var interaction: Interaction = .none
    var hoverObjectID: UUID?
    /// Shift-click on a selected object deselects it, unless the click turns into a drag.
    var shiftClickDeselect: UUID?
    var spaceHeld = false
    var trackingArea: NSTrackingArea?
    /// The pending crop while the crop tool is active (document space).
    var cropRect: CGRect?
    var toolBeforeCrop: AnnotateTool = .arrow
    var pasteCount = 0
    var lastPasteChangeCount = -1

    // Inline text editing.
    var textEditor: AnnotateInlineTextView?
    var editingTextID: UUID?
    var editingSession: (snapshot: Snapshot, isNew: Bool)?
    var textUndoManager = UndoManager()

    init(editor: AnnotateEditor) {
        self.editor = editor
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        checkerView.isHidden = true
        addSubview(checkerView)
        liveView.isHidden = true
        addSubview(liveView)
        addSubview(overlayView)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        toolBeforeCrop = editor.tool == .crop ? .arrow : editor.tool
        if editor.tool == .crop { cropRect = editor.document.canvasRect }
        editor.observe { [weak self] change in
            self?.editorDidChange(change)
        }
        updateBackgroundColor()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var isCropping: Bool { editor.tool == .crop }

    var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackgroundColor()
        overlayView.needsDisplay = true
    }

    private func updateBackgroundColor() {
        var color = NSColor.underPageBackgroundColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor.underPageBackgroundColor.cgColor
        }
        layer?.backgroundColor = color
    }

    // MARK: Coordinates

    /// Where output (0, 0) appears in the view, on whole device pixels so 100% stays sharp.
    var outputOrigin: CGPoint {
        let b = backingScale
        let x = bounds.midX - center.x * zoom
        let y = bounds.midY - center.y * zoom
        return CGPoint(x: (x * b).rounded() / b, y: (y * b).rounded() / b)
    }

    func viewPoint(fromOutput p: CGPoint) -> CGPoint {
        let o = outputOrigin
        return CGPoint(x: p.x * zoom + o.x, y: p.y * zoom + o.y)
    }

    func outputPoint(fromView p: CGPoint) -> CGPoint {
        let o = outputOrigin
        return CGPoint(x: (p.x - o.x) / zoom, y: (p.y - o.y) / zoom)
    }

    func viewPoint(fromDoc p: CGPoint) -> CGPoint { viewPoint(fromOutput: outputLayout.toOutput(p)) }

    func docPoint(fromView p: CGPoint) -> CGPoint { outputLayout.toDoc(outputPoint(fromView: p)) }

    func viewRect(fromOutput r: CGRect) -> CGRect {
        let o = outputOrigin
        return CGRect(x: r.minX * zoom + o.x, y: r.minY * zoom + o.y, width: r.width * zoom, height: r.height * zoom)
    }

    func viewRect(fromDoc r: CGRect) -> CGRect { viewRect(fromOutput: outputLayout.toOutput(r)) }

    /// The document point at the middle of what is visible.
    var visibleDocCenter: CGPoint { docPoint(fromView: CGPoint(x: bounds.midX, y: bounds.midY)) }

    // MARK: Zoom and scrolling

    static let zoomSteps: [CGFloat] = [0.05, 0.1, 0.125, 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32]

    /// What "fit" shows, in output space: the output, plus the pending crop while cropping.
    private func fitContent() -> CGRect {
        var content = CGRect(origin: .zero, size: outputLayout.outputSize)
        if isCropping, let crop = cropRect { content = content.union(outputLayout.toOutput(crop)) }
        return content
    }

    func fitZoom() -> CGFloat {
        let content = fitContent()
        // Cropping leaves room around the image to drag the crop past it.
        let margin: CGFloat = isCropping ? 64 : 24
        let available = CGSize(width: bounds.width - margin * 2, height: bounds.height - margin * 2)
        guard content.width > 0, content.height > 0, available.width > 10, available.height > 10 else { return 1 }
        return max(0.05, min(1, available.width / content.width, available.height / content.height))
    }

    private func applyFit() {
        zoom = fitZoom()
        center = fitContent().center
    }

    func setZoom(_ newZoom: CGFloat, anchor: CGPoint? = nil) {
        let z = min(max(newZoom, 0.05), 32)
        let a = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let fixed = outputPoint(fromView: a)
        zoom = z
        center = CGPoint(x: fixed.x - (a.x - bounds.midX) / z, y: fixed.y - (a.y - bounds.midY) / z)
        isFitting = false
        clampCenter()
        viewTransformChanged()
    }

    func zoomToFit() {
        isFitting = true
        applyFit()
        viewTransformChanged()
    }

    func zoomIn() {
        setZoom(Self.zoomSteps.first { $0 > zoom * 1.01 } ?? 32)
    }

    func zoomOut() {
        setZoom(Self.zoomSteps.last { $0 < zoom * 0.99 } ?? 0.05)
    }

    func zoomToActualSize() {
        setZoom(1)
    }

    /// Scrolls by a view-space distance.
    func scroll(by delta: CGPoint) {
        let before = center
        center = CGPoint(x: center.x - delta.x / zoom, y: center.y - delta.y / zoom)
        clampCenter()
        if center != before {
            isFitting = false
            viewTransformChanged()
        }
    }

    /// Keeps the content in view: centered when it fits, otherwise no further than a margin past its edges.
    func clampCenter() {
        let content = fitContent()
        func clamp(_ c: CGFloat, _ minC: CGFloat, _ maxC: CGFloat, _ view: CGFloat) -> CGFloat {
            let length = maxC - minC
            if length * zoom <= view - 48 { return minC + length / 2 }
            let half = view / 2 / zoom
            let margin = 40 / zoom
            return min(max(c, minC + half - margin), maxC - half + margin)
        }
        center = CGPoint(x: clamp(center.x, content.minX, content.maxX, bounds.width),
                         y: clamp(center.y, content.minY, content.maxY, bounds.height))
    }

    override func layout() {
        super.layout()
        overlayView.frame = bounds
        if isFitting { applyFit() }
        clampCenter()
        viewTransformChanged()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        viewTransformChanged()
    }

    /// After zooming or scrolling: move the layers, redraw what depends on screen resolution.
    func viewTransformChanged() {
        updateTileFrames()
        renderLive()
        overlayView.needsDisplay = true
        positionTextEditor()
        onZoomChange?(zoom)
    }

    // MARK: Refreshing

    private func editorDidChange(_ change: AnnotateEditor.Change) {
        if change.contains(.tool) { toolDidChange() }
        guard !change.intersection([.document, .selection, .tool, .analysis]).isEmpty else { return }
        if change.contains(.document), let id = hoverObjectID, editor.document.object(id) == nil { hoverObjectID = nil }
        refresh()
    }

    /// Brings the screen up to date with the editor.
    func refresh() {
        let newLayout = computeLayout()
        if newLayout != outputLayout {
            let old = outputLayout
            outputLayout = newLayout
            if isFitting {
                applyFit()
            } else {
                // Keep the document where it was on screen.
                center = CGPoint(x: center.x + newLayout.offset.x - old.offset.x, y: center.y + newLayout.offset.y - old.offset.y)
            }
            clampCenter()
        }
        updateComposite()
        updateTileFrames()
        renderLive()
        overlayView.needsDisplay = true
        positionTextEditor()
        onZoomChange?(zoom)
    }

    private func computeLayout() -> AnnotateOutputLayout {
        let doc = editor.document
        if isCropping {
            return .plain(doc.pixelAligned(doc.contentExtent))
        }
        return AnnotateOutputLayout.make(for: doc, source: editor.outputSource())
    }

    /// Index of the lowest object redrawn live (the selection, the text being typed), nil when
    /// everything is in the composite.
    func liveStartIndex() -> Int? {
        guard !isCropping else { return nil }
        let doc = editor.document
        var ids = Set(editor.selection)
        if let id = editingTextID { ids.insert(id) }
        guard !ids.isEmpty, var start = doc.objects.firstIndex(where: { ids.contains($0.id) }) else { return nil }
        // A live spotlight changes the shared dimming, which is drawn at the lowest spotlight.
        if doc.objects[start...].contains(where: { $0.kind == .spotlight && ids.contains($0.id) }),
           let first = doc.firstSpotlightIndex {
            start = min(start, first)
        }
        return start
    }

    private func compositeRenderScale() -> CGFloat {
        let size = outputLayout.outputSize
        var scale = editor.document.scale
        let maxPixels: CGFloat = 120_000_000
        let maxSide: CGFloat = 60_000
        let pixels = size.width * size.height * scale * scale
        if pixels > maxPixels { scale *= sqrt(maxPixels / pixels) }
        let side = max(size.width, size.height) * scale
        if side > maxSide { scale *= maxSide / side }
        return max(scale, 0.05)
    }

    private func updateComposite() {
        let doc = editor.document
        let start = liveStartIndex() ?? doc.objects.count
        let dimmingIncluded = (doc.firstSpotlightIndex ?? Int.max) < start
        let key = CompositeKey(
            baseID: doc.base.id, scale: doc.scale, canvasRect: doc.canvasRect, canvasFill: doc.canvasFill,
            objects: Array(doc.objects[0..<start]),
            spotlights: dimmingIncluded ? doc.objects.filter { $0.kind == .spotlight } : [],
            layout: outputLayout, wallpaper: editor.wallpaper.map { ObjectIdentifier($0) }
        )
        guard key != compositeKey else { return }
        compositeKey = key
        let scale = compositeRenderScale()
        compositeScale = scale
        let layout = outputLayout
        if let canvas = AnnotateRenderer.renderCanvas(doc, region: layout.sourceRect, scale: scale, objects: 0..<start,
                                                      dimRegion: layout.sourceRect) {
            composite = AnnotateRenderer.compose(canvas, layout: layout, scale: scale, wallpaper: editor.wallpaper)
        } else {
            composite = nil
        }
        rebuildTiles()
    }

    private func rebuildTiles() {
        guard let composite else {
            tileViews.forEach { $0.removeFromSuperview() }
            tileViews = []
            return
        }
        let maxTile = 4096
        let single = composite.width <= 8192 && composite.height <= 8192
        let columns = single ? 1 : (composite.width + maxTile - 1) / maxTile
        let rows = single ? 1 : (composite.height + maxTile - 1) / maxTile
        let needed = columns * rows
        while tileViews.count > needed { tileViews.removeLast().removeFromSuperview() }
        while tileViews.count < needed {
            let tile = AnnotateLayerImageView()
            addSubview(tile, positioned: .below, relativeTo: liveView)
            tileViews.append(tile)
        }
        var index = 0
        for row in 0..<rows {
            for column in 0..<columns {
                let tileWidth = single ? composite.width : min(maxTile, composite.width - column * maxTile)
                let tileHeight = single ? composite.height : min(maxTile, composite.height - row * maxTile)
                let pixels = CGRect(x: column * maxTile, y: row * maxTile, width: tileWidth, height: tileHeight)
                let tile = tileViews[index]
                tile.image = single ? composite : composite.cropping(to: pixels)
                tile.outputRect = CGRect(x: pixels.minX / compositeScale, y: pixels.minY / compositeScale,
                                         width: pixels.width / compositeScale, height: pixels.height / compositeScale)
                index += 1
            }
        }
    }

    private func updateTileFrames() {
        let magnification = zoom * backingScale / max(compositeScale, 0.01)
        let filter: CALayerContentsFilter = magnification >= 2 ? .nearest : .linear
        for tile in tileViews {
            tile.frame = viewRect(fromOutput: tile.outputRect)
            tile.layer?.magnificationFilter = filter
        }
        let doc = editor.document
        let transparent: Bool
        if isCropping || doc.background == nil {
            transparent = doc.base.image.hasAlpha || doc.canvasFill.a < 1 || !doc.images.isEmpty
        } else {
            transparent = doc.background?.style.fill == BackgroundFill.none
        }
        let checker = viewRect(fromOutput: CGRect(origin: .zero, size: outputLayout.outputSize)).intersection(bounds)
        checkerView.isHidden = !transparent || checker.isNull || checker.isEmpty
        if !checkerView.isHidden { checkerView.frame = checker.integral }
    }

    /// The part of the view the live objects can paint, nil when they paint nothing visible.
    private func liveRegion(_ live: ArraySlice<AnnotateObject>) -> CGRect? {
        let visible = bounds.intersection(viewRect(fromOutput: outputLayout.contentRect))
        guard !visible.isNull, visible.width >= 1, visible.height >= 1 else { return nil }
        if live.contains(where: { $0.kind == .spotlight }) { return visible }
        var region = CGRect.null
        for object in live {
            var box = AnnotateGeometry.bounds(of: object)
            if object.kind == .blur { box = box.insetBy(dx: -object.amount * 3, dy: -object.amount * 3) }
            if object.kind == .counter { box = box.insetBy(dx: -object.fontSize * 0.2, dy: -object.fontSize * 0.2) }
            region = region.union(viewRect(fromDoc: box))
        }
        let clipped = region.insetBy(dx: -4, dy: -4).intersection(visible)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return clipped.integral
    }

    /// Redraws the live objects (the selection and everything above it) at screen resolution.
    func renderLive() {
        guard let start = liveStartIndex(), let composite, bounds.width >= 1, bounds.height >= 1 else {
            liveView.image = nil
            liveView.isHidden = true
            return
        }
        let doc = editor.document
        let live = doc.objects[start...]
        guard let region = liveRegion(live) else {
            liveView.image = nil
            liveView.isHidden = true
            return
        }
        let readsBeneath = live.contains { $0.kind.readsBeneath }
        // Never sharper than the composite under it, so nothing jumps when editing ends.
        let pixelsPerViewPoint = min(backingScale, compositeScale / zoom)
        let width = Int((region.width * pixelsPerViewPoint).rounded(.up))
        let height = Int((region.height * pixelsPerViewPoint).rounded(.up))
        guard width > 0, height > 0, width * height < 120_000_000,
              let ctx = CGImage.makeContext(width: width, height: height, colorSpace: doc.base.image.colorSpace) else {
            liveView.isHidden = true
            return
        }
        ctx.flipToTopLeft(height: CGFloat(height))
        ctx.scaleBy(x: pixelsPerViewPoint, y: pixelsPerViewPoint)
        ctx.translateBy(x: -region.minX, y: -region.minY)
        let origin = outputOrigin
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: zoom, y: zoom)
        let layout = outputLayout
        if readsBeneath {
            ctx.interpolationQuality = .medium
            ctx.drawFlipped(composite, in: CGRect(origin: .zero, size: layout.outputSize))
        }
        ctx.interpolationQuality = .high
        ctx.addPath(AnnotateGeometry.roundedPath(layout.contentRect, radius: layout.cornerRadius))
        ctx.clip()
        ctx.translateBy(x: layout.offset.x, y: layout.offset.y)
        let env = AnnotateRenderEnvironment(document: doc, dimRegion: layout.sourceRect, hiddenGlyphsID: editingTextID)
        for object in live {
            AnnotateRenderer.draw(object, in: ctx, env: env)
        }
        liveView.image = ctx.makeImage()
        liveView.frame = region
        let filter: CALayerContentsFilter = pixelsPerViewPoint < backingScale * 0.5 ? .nearest : .linear
        liveView.layer?.magnificationFilter = filter
        liveView.isHidden = false
    }

    // MARK: Tools

    private func toolDidChange() {
        endTextEditing()
        cancelInteraction()
        if isCropping {
            if cropRect == nil { cropRect = editor.document.canvasRect }
            editor.select([])
        } else {
            toolBeforeCrop = editor.tool
            if let pending = cropRect {
                cropRect = nil
                editor.crop(to: pending)
            }
            if editor.tool != .select { editor.select([]) }
        }
        hoverObjectID = nil
        if isFitting { applyFit() }
        updateCursor()
        onCropChange?()
    }

    /// Applies the pending crop and goes back to the previous tool.
    func applyCrop() {
        guard isCropping else { return }
        if let pending = cropRect {
            cropRect = nil
            editor.crop(to: pending)
        }
        editor.setTool(toolBeforeCrop)
    }

    /// Drops the pending crop and goes back to the previous tool.
    func cancelCrop() {
        guard isCropping else { return }
        cropRect = nil
        editor.setTool(toolBeforeCrop)
    }

    /// Sets the crop aspect; the pending crop shrinks to it around its center.
    func setCropAspect(_ aspect: AnnotateCropAspect) {
        editor.updateSettings { $0.cropAspect = aspect }
        guard let crop = cropRect, let ratio = cropAspectRatio() else {
            onCropChange?()
            return
        }
        cropRect = editor.document.pixelRounded(crop.fitting(aspect: ratio))
        cropDidChange(final: true)
    }

    /// Resets the pending crop to the whole screenshot.
    func resetCrop() {
        guard isCropping else { return }
        let base = editor.document.baseRect
        if let ratio = cropAspectRatio() {
            cropRect = editor.document.pixelRounded(base.fitting(aspect: ratio))
        } else {
            cropRect = base
        }
        cropDidChange(final: true)
    }

    func cropAspectRatio() -> CGFloat? {
        editor.settings.cropAspect.ratio(original: editor.document.base.pointSize)
    }

    /// Ends whatever is in progress (a drag, typing) so a command sees a finished document.
    func finishEditing() {
        endTextEditing()
        cancelInteraction()
    }

    /// Stops a drag; unfinished objects are dropped, moves and resizes are kept.
    func cancelInteraction() {
        let current = interaction
        interaction = .none
        switch current {
        case .creating(_, _, let snapshot), .stroking(_, _, let snapshot):
            editor.revert(to: snapshot.document, selection: snapshot.selection)
        case .moving(_, _, _, let snapshot):
            editor.commit(from: snapshot.document, selection: snapshot.selection, name: "Move")
        case .resizing(_, _, _, let snapshot):
            editor.commit(from: snapshot.document, selection: snapshot.selection, name: "Resize")
        case .rubberBand, .cropping:
            overlayView.needsDisplay = true
        default:
            break
        }
    }
}
