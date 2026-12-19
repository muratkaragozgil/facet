import AppKit

/// The state of one Annotate window: the document, the selection, the current tool and style
/// settings, undo, and what is derived from the screenshot (text lines, the wallpaper). Views
/// observe it and send it their changes. Every document change goes through here and is undoable
/// (the whole document is snapshotted; images are shared, so snapshots are cheap).
final class AnnotateEditor {
    struct Change: OptionSet {
        let rawValue: Int
        static let document = Change(rawValue: 1 << 0)
        static let selection = Change(rawValue: 1 << 1)
        static let tool = Change(rawValue: 1 << 2)
        static let settings = Change(rawValue: 1 << 3)
        /// Text lines or the wallpaper arrived.
        static let analysis = Change(rawValue: 1 << 4)
        static let saved = Change(rawValue: 1 << 5)
    }

    private(set) var document: AnnotateDocument
    /// Selected object ids, bottom to top.
    private(set) var selection: [UUID] = []
    private(set) var tool: AnnotateTool
    private(set) var settings: AnnotateToolSettings
    let undoManager = UndoManager()

    /// Text lines found in the screenshot (document space), for the smart highlighter.
    private(set) var textLines: [CGRect] = []
    /// The desktop picture, once a wallpaper background asked for it.
    private(set) var wallpaper: CGImage?
    /// Which display's wallpaper to use.
    var displayIDProvider: (() -> CGDirectDisplayID?)?

    private var savedDocument: AnnotateDocument
    private var observers: [(Change) -> Void] = []
    private var coalesceKey: String?
    private var coalesceDate = Date.distantPast
    private var textDetectionToken = UUID()
    private var wallpaperRequested = false
    private var trimCache: (key: TrimKey, rect: CGRect?)?

    private static let lastToolKey = "annotate.lastTool"

    init(document: AnnotateDocument) {
        self.document = document
        savedDocument = document
        settings = AnnotateToolSettings.load()
        let remembered = AnnotateTool(rawValue: UserDefaults.standard.string(forKey: AnnotateEditor.lastToolKey) ?? "")
        tool = remembered.flatMap { $0 == .crop ? nil : $0 } ?? .arrow
        undoManager.levelsOfUndo = 200
        detectText()
    }

    var isDirty: Bool { document != savedDocument }

    var selectedObjects: [AnnotateObject] { selection.compactMap { document.object($0) } }

    var singleSelection: AnnotateObject? { selection.count == 1 ? document.object(selection[0]) : nil }

    // MARK: Observers

    /// Calls `handler` after every change. Capture views weakly.
    func observe(_ handler: @escaping (Change) -> Void) {
        observers.append(handler)
    }

    private func notify(_ change: Change) {
        for observer in observers { observer(change) }
    }

    // MARK: Tool, selection, settings

    func setTool(_ newTool: AnnotateTool) {
        guard newTool != tool else { return }
        tool = newTool
        if newTool != .crop { UserDefaults.standard.set(newTool.rawValue, forKey: AnnotateEditor.lastToolKey) }
        notify(.tool)
    }

    func select(_ ids: [UUID]) {
        let ordered = ordered(ids, in: document)
        guard ordered != selection else { return }
        selection = ordered
        notify(.selection)
    }

    func selectAll() {
        select(document.objects.map(\.id))
    }

    private func ordered(_ ids: [UUID], in document: AnnotateDocument) -> [UUID] {
        let wanted = Set(ids)
        return document.objects.map(\.id).filter { wanted.contains($0) }
    }

    func updateSettings(_ change: (inout AnnotateToolSettings) -> Void) {
        var updated = settings
        change(&updated)
        guard updated != settings else { return }
        settings = updated
        updated.save()
        notify(.settings)
    }

    // MARK: Changing the document

    /// Changes the document as one undo step named `name`. Changes with the same `coalesceKey`
    /// in quick succession (slider drags, nudges) share one step.
    func perform(_ name: String, coalesceKey key: String? = nil, select newSelection: [UUID]? = nil,
                 _ change: (inout AnnotateDocument) -> Void) {
        var updated = document
        change(&updated)
        let documentChanged = updated != document
        let wantedSelection = newSelection.map { ordered($0, in: updated) } ?? selection.filter { updated.index(of: $0) != nil }
        guard documentChanged || wantedSelection != selection else { return }
        if documentChanged {
            let now = Date()
            let coalesce = key != nil && key == coalesceKey && now.timeIntervalSince(coalesceDate) < 1.5 && undoManager.canUndo
            if !coalesce { registerUndo(restoring: document, selection: selection, name: name) }
            coalesceKey = key
            coalesceDate = now
            let baseChanged = updated.base != document.base
            document = updated
            if baseChanged { detectText() }
        }
        selection = wantedSelection
        notify([.document, .selection])
    }

    /// Changes the document without an undo step, while dragging or typing. Finish with
    /// `commit(from:selection:name:)`, or `revert(to:selection:)` to cancel. `newSelection`
    /// changes the selection in the same step (one refresh instead of two).
    func updateLive(select newSelection: [UUID]? = nil, _ change: (inout AnnotateDocument) -> Void) {
        var updated = document
        change(&updated)
        let wantedSelection = newSelection.map { ordered($0, in: updated) } ?? selection.filter { updated.index(of: $0) != nil }
        let documentChanged = updated != document
        guard documentChanged || wantedSelection != selection else { return }
        document = updated
        let selectionChanged = wantedSelection != selection
        selection = wantedSelection
        var change: Change = []
        if documentChanged { change.insert(.document) }
        if selectionChanged { change.insert(.selection) }
        notify(change)
    }

    /// One undo step from `snapshot` to the current document.
    func commit(from snapshot: AnnotateDocument, selection oldSelection: [UUID], name: String) {
        coalesceKey = nil
        guard snapshot != document else { return }
        registerUndo(restoring: snapshot, selection: oldSelection, name: name)
        notify(.document)
    }

    /// Puts a snapshot back without undo (a cancelled drag).
    func revert(to snapshot: AnnotateDocument, selection oldSelection: [UUID]) {
        document = snapshot
        selection = ordered(oldSelection, in: snapshot)
        notify([.document, .selection])
    }

    func markSaved() {
        savedDocument = document
        notify(.saved)
    }

    private func registerUndo(restoring old: AnnotateDocument, selection oldSelection: [UUID], name: String) {
        undoManager.registerUndo(withTarget: self) { editor in
            editor.restore(old, selection: oldSelection, name: name)
        }
        undoManager.setActionName(name)
    }

    private func restore(_ old: AnnotateDocument, selection oldSelection: [UUID], name: String) {
        registerUndo(restoring: document, selection: selection, name: name)
        coalesceKey = nil
        let baseChanged = old.base != document.base
        document = old
        selection = ordered(oldSelection, in: old)
        if baseChanged { detectText() }
        notify([.document, .selection])
    }

    // MARK: Objects

    func add(_ object: AnnotateObject, name: String? = nil) {
        var object = object
        object.normalize()
        perform(name ?? "Add \(object.kind.title)", select: [object.id]) { doc in
            doc.objects.append(object)
            doc.growCanvasForImages()
        }
    }

    func deleteSelection() {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        let name = selectedObjects.count == 1 ? "Delete \(selectedObjects[0].kind.title)" : "Delete"
        perform(name, select: []) { doc in
            doc.objects.removeAll { ids.contains($0.id) }
            doc.pruneImages()
        }
    }

    func duplicateSelection() {
        let originals = selectedObjects
        guard !originals.isEmpty else { return }
        let copies = originals.map { original -> AnnotateObject in
            var copy = original
            copy.id = UUID()
            copy.offset(by: CGPoint(x: 16, y: 16))
            return copy
        }
        perform("Duplicate", select: copies.map(\.id)) { doc in
            doc.objects.append(contentsOf: copies)
            doc.growCanvasForImages()
        }
    }

    func nudgeSelection(by delta: CGPoint) {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        perform("Move", coalesceKey: "nudge") { doc in
            for i in doc.objects.indices where ids.contains(doc.objects[i].id) {
                doc.objects[i].offset(by: delta)
            }
            doc.growCanvasForImages()
        }
    }

    func bringSelectionToFront() {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        perform("Bring to Front") { doc in
            let moving = doc.objects.filter { ids.contains($0.id) }
            doc.objects.removeAll { ids.contains($0.id) }
            doc.objects.append(contentsOf: moving)
        }
    }

    func sendSelectionToBack() {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        perform("Send to Back") { doc in
            let moving = doc.objects.filter { ids.contains($0.id) }
            doc.objects.removeAll { ids.contains($0.id) }
            doc.objects.insert(contentsOf: moving, at: 0)
        }
    }

    /// Restyles the selected objects (color, width, style …).
    func updateSelected(_ name: String, coalesceKey: String? = nil, _ change: @escaping (inout AnnotateObject) -> Void) {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        perform(name, coalesceKey: coalesceKey) { doc in
            for i in doc.objects.indices where ids.contains(doc.objects[i].id) {
                change(&doc.objects[i])
                doc.objects[i].normalize()
            }
        }
    }

    /// Restyles every object of a kind (spotlights share one dimming).
    func updateAll(of kind: AnnotateObject.Kind, name: String, coalesceKey: String? = nil, _ change: @escaping (inout AnnotateObject) -> Void) {
        perform(name, coalesceKey: coalesceKey) { doc in
            for i in doc.objects.indices where doc.objects[i].kind == kind {
                change(&doc.objects[i])
            }
        }
    }

    /// Objects for ⌘C.
    func clipboardForSelection() -> AnnotateClipboard? {
        let objects = selectedObjects
        guard !objects.isEmpty else { return nil }
        return AnnotateClipboard(objects: objects, document: document)
    }

    func paste(_ clipboard: AnnotateClipboard, offset: CGPoint) {
        var assets: [UUID: AnnotateImageAsset] = [:]
        for record in clipboard.images {
            if let asset = try? record.asset() { assets[record.id] = asset }
        }
        let current = document
        let objects = clipboard.objects.compactMap { original -> AnnotateObject? in
            if original.kind == .image {
                guard let id = original.imageID, assets[id] != nil || current.images[id] != nil else { return nil }
            }
            var copy = original
            copy.id = UUID()
            copy.offset(by: offset)
            copy.normalize()
            return copy
        }
        guard !objects.isEmpty else { return }
        perform("Paste", select: objects.map(\.id)) { doc in
            for (id, asset) in assets where doc.images[id] == nil { doc.images[id] = asset }
            doc.objects.append(contentsOf: objects)
            doc.growCanvasForImages()
        }
    }

    /// Combine: adds an image as a movable object centered at `center`; the canvas grows to hold it.
    func addImage(_ image: CGImage, scale: CGFloat, centeredAt center: CGPoint) {
        let asset = AnnotateImageAsset(image: image, scale: scale)
        var object = AnnotateObject(kind: .image)
        object.imageID = asset.id
        let size = asset.pointSize
        object.rect = document.pixelRounded(CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                                   width: size.width, height: size.height))
        perform("Add Image", select: [object.id]) { doc in
            doc.images[asset.id] = asset
            doc.objects.append(object)
            doc.growCanvasForImages()
        }
    }

    // MARK: Image operations

    func crop(to rect: CGRect) {
        let r = document.pixelRounded(rect.standardized)
        guard r.width * document.scale >= 1, r.height * document.scale >= 1, r != document.canvasRect else { return }
        perform("Crop") { $0.canvasRect = r }
    }

    func rotate(clockwise: Bool) {
        let size = document.base.pointSize
        let map: (CGPoint) -> CGPoint = clockwise
            ? { CGPoint(x: size.height - $0.y, y: $0.x) }
            : { CGPoint(x: $0.y, y: size.width - $0.x) }
        transformDocument(
            AnnotateDocTransform(map: map, lengthScale: 1, keepsUpright: true),
            name: clockwise ? "Rotate Right" : "Rotate Left"
        ) { AnnotateImageOps.rotated($0, clockwise: clockwise) }
    }

    func flip(horizontal: Bool) {
        let size = document.base.pointSize
        let map: (CGPoint) -> CGPoint = horizontal
            ? { CGPoint(x: size.width - $0.x, y: $0.y) }
            : { CGPoint(x: $0.x, y: size.height - $0.y) }
        transformDocument(
            AnnotateDocTransform(map: map, lengthScale: 1, keepsUpright: true),
            name: horizontal ? "Flip Horizontal" : "Flip Vertical"
        ) { AnnotateImageOps.flipped($0, horizontal: horizontal) }
    }

    /// Rotate and flip: the screenshot, image objects and all geometry move together.
    private func transformDocument(_ t: AnnotateDocTransform, name: String, pixels: (CGImage) -> CGImage?) {
        guard let base = pixels(document.base.image) else {
            Toast.error("Couldn't transform the image")
            return
        }
        var newImages: [UUID: AnnotateImageAsset] = [:]
        var renamed: [UUID: UUID] = [:]
        for (id, asset) in document.images {
            guard let transformed = pixels(asset.image) else { continue }
            let replacement = AnnotateImageAsset(image: transformed, scale: asset.scale)
            newImages[replacement.id] = replacement
            renamed[id] = replacement.id
        }
        perform(name) { doc in
            doc.base = AnnotateImageAsset(image: base, scale: doc.scale)
            doc.canvasRect = doc.pixelRounded(t.mapRect(doc.canvasRect))
            doc.objects = doc.objects.map { object in
                var moved = AnnotateGeometry.transformed(object, by: t)
                if let id = object.imageID { moved.imageID = renamed[id] }
                return moved
            }
            doc.images = newImages
            doc.objects.removeAll { $0.kind == .image && $0.imageID == nil }
        }
    }

    /// Resizes everything so the canvas becomes `pixels` (width × height in pixels).
    func resizeImage(toPixels pixels: CGSize) {
        let current = document.canvasPixelSize
        guard pixels.width >= 1, pixels.height >= 1, current.width > 0, current.height > 0 else { return }
        let fx = pixels.width / current.width, fy = pixels.height / current.height
        guard abs(fx - 1) > 0.0001 || abs(fy - 1) > 0.0001 else { return }
        let baseSize = CGSize(width: max(1, (CGFloat(document.base.image.width) * fx).rounded()),
                              height: max(1, (CGFloat(document.base.image.height) * fy).rounded()))
        guard let resized = document.base.image.resized(to: baseSize) else {
            Toast.error("Couldn't resize the image")
            return
        }
        let t = AnnotateDocTransform(map: { CGPoint(x: $0.x * fx, y: $0.y * fy) }, lengthScale: sqrt(fx * fy), keepsUpright: false)
        perform("Resize Image") { doc in
            doc.base = AnnotateImageAsset(image: resized, scale: doc.scale)
            doc.canvasRect = doc.pixelRounded(t.mapRect(doc.canvasRect))
            doc.objects = doc.objects.map { AnnotateGeometry.transformed($0, by: t) }
        }
    }

    // MARK: Background

    func setBackground(_ background: AnnotateBackground?, name: String = "Change Background", coalesceKey: String? = nil) {
        perform(name, coalesceKey: coalesceKey) { $0.background = background }
        if let background {
            AnnotateBackgroundPresets.last = background
            if background.style.fill == .wallpaper { requestWallpaper() }
        }
    }

    func requestWallpaper() {
        guard wallpaper == nil, !wallpaperRequested else { return }
        wallpaperRequested = true
        let displayID = displayIDProvider?() ?? CGMainDisplayID()
        let box = AnnotateWeakBox(self)
        Task {
            let image = await ScreenCaptureService.shared.wallpaper(displayID: displayID)
            DispatchQueue.main.async {
                box.value?.wallpaperArrived(image)
            }
        }
    }

    private func wallpaperArrived(_ image: CGImage?) {
        wallpaper = image
        if image == nil { wallpaperRequested = false }
        notify(.analysis)
    }

    // MARK: Auto-balance

    private struct TrimKey: Equatable {
        var baseID: UUID
        var canvasRect: CGRect
        var fill: RGBA
        var scale: CGFloat
    }

    /// The part of the canvas that is exported: the whole canvas, or with Auto-balance the canvas
    /// without its uniform margin (never cutting objects off).
    func outputSource(for doc: AnnotateDocument? = nil) -> CGRect {
        let doc = doc ?? document
        guard let background = doc.background, background.autoBalance else { return doc.canvasRect }
        let key = TrimKey(baseID: doc.base.id, canvasRect: doc.canvasRect, fill: doc.canvasFill, scale: doc.scale)
        let trimmed: CGRect?
        if let cache = trimCache, cache.key == key {
            trimmed = cache.rect
        } else {
            trimmed = uniformMarginTrim(doc)
            trimCache = (key, trimmed)
        }
        guard var source = trimmed else { return doc.canvasRect }
        for object in doc.objects {
            source = source.union(AnnotateGeometry.bounds(of: object))
        }
        let clipped = source.intersection(doc.canvasRect)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return doc.canvasRect }
        return doc.pixelAligned(clipped)
    }

    private func uniformMarginTrim(_ doc: AnnotateDocument) -> CGRect? {
        guard let image = AnnotateRenderer.renderCanvas(doc, region: doc.canvasRect, scale: doc.scale, objects: 0..<0),
              let pixels = AnnotateImageAnalysis.contentRectInsideUniformMargin(of: image) else { return nil }
        let s = doc.scale
        return CGRect(x: doc.canvasRect.minX + pixels.minX / s, y: doc.canvasRect.minY + pixels.minY / s,
                      width: pixels.width / s, height: pixels.height / s)
    }

    /// The finished image, as exported.
    func renderOutput() -> CGImage? {
        AnnotateRenderer.renderOutput(document, source: outputSource(), wallpaper: wallpaper)
    }

    // MARK: Smart highlighter

    private func detectText() {
        let token = UUID()
        textDetectionToken = token
        textLines = []
        let image = document.base.image
        let scale = document.scale
        AnnotateImageAnalysis.detectTextLines(in: image) { [weak self] lines in
            guard let self, self.textDetectionToken == token else { return }
            self.textLines = lines.map {
                CGRect(x: $0.minX / scale, y: $0.minY / scale, width: $0.width / scale, height: $0.height / scale)
            }
            self.notify(.analysis)
        }
    }

    /// A mostly horizontal highlighter stroke over a detected text line, snapped to that line's
    /// height and vertical position. nil when it doesn't match a line.
    func snappedHighlight(_ object: AnnotateObject) -> AnnotateObject? {
        guard object.kind == .highlighter, object.points.count >= 2, !textLines.isEmpty else { return nil }
        let box = AnnotateGeometry.boundingBox(object.points)
        guard box.width >= 10, box.height <= max(box.width * 0.3, 2) else { return nil }
        let centerY = object.points.reduce(0) { $0 + $1.y } / CGFloat(object.points.count)
        let reach = object.lineWidth * 0.5
        var best: (line: CGRect, overlap: CGFloat)?
        for line in textLines where centerY >= line.minY - reach && centerY <= line.maxY + reach {
            let overlap = min(box.maxX, line.maxX) - max(box.minX, line.minX)
            guard overlap > min(box.width, line.width) * 0.3 else { continue }
            if best == nil || overlap > (best?.overlap ?? 0) { best = (line, overlap) }
        }
        guard let line = best?.line else { return nil }
        let pad = max(1, line.height * 0.12)
        let minX = max(box.minX, line.minX - pad)
        let maxX = min(box.maxX, line.maxX + pad)
        guard maxX - minX > 2 else { return nil }
        var snapped = object
        snapped.points = [CGPoint(x: minX, y: line.midY), CGPoint(x: maxX, y: line.midY)]
        snapped.lineWidth = line.height + pad * 2
        snapped.straight = true
        return snapped
    }
}

/// A weak reference that can cross into concurrency code (only dereferenced on the main queue).
final class AnnotateWeakBox<Value: AnyObject>: @unchecked Sendable {
    weak var value: Value?

    init(_ value: Value) {
        self.value = value
    }
}
