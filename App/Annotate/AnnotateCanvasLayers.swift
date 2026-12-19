import AppKit

// The views the canvas stacks on top of each other: a checkerboard behind transparent pixels, the
// composite tiles and the live layer (plain CALayer contents, scaled on the GPU), the overlay with
// selection handles, the rubber band and the crop frame, and the inline text editor.

// MARK: - Image layer

/// Shows a CGImage as layer contents, stretched to the view's frame. Never hit by the mouse.
final class AnnotateLayerImageView: NSView {
    var image: CGImage? {
        didSet { layer?.contents = image }
    }

    /// The part of output space this view shows (composite tiles).
    var outputRect: CGRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.contents = image
    }

    /// Used by `cacheDisplay(in:to:)` (snapshots), which draws instead of compositing layers.
    override func draw(_ dirtyRect: NSRect) {
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: bounds)
        ctx.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Checkerboard

/// The usual gray checkerboard behind transparent pixels.
final class AnnotateCheckerView: NSView {
    private static let pattern: NSColor = {
        let tile: CGFloat = 8
        let image = NSImage(size: NSSize(width: tile * 2, height: tile * 2), flipped: false) { rect in
            NSColor(white: 1, alpha: 1).setFill()
            rect.fill()
            NSColor(white: 0.84, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: tile, height: tile).fill()
            NSRect(x: tile, y: tile, width: tile, height: tile).fill()
            return true
        }
        return NSColor(patternImage: image)
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.pattern.setFill()
        bounds.intersection(dirtyRect).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Overlay

/// Selection outlines and handles, hover, the rubber band and the crop frame, drawn in view
/// coordinates on top of the image so they stay crisp at any zoom. Never hit by the mouse.
final class AnnotateOverlayView: NSView {
    private weak var canvas: AnnotateCanvasView?

    static let handleDiameter: CGFloat = 9

    init(canvas: AnnotateCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let canvas, let ctx = NSGraphicsContext.current?.cgContext else { return }
        if canvas.isCropping {
            drawCrop(canvas, ctx)
            return
        }
        let editor = canvas.editor
        let doc = editor.document
        let accent = AnnotateSymbols.brand

        var drawing = false
        switch canvas.interaction {
        case .creating, .stroking: drawing = true
        default: break
        }

        if let id = canvas.hoverObjectID, !editor.selection.contains(id), let object = doc.object(id), !drawing {
            ctx.saveGState()
            ctx.setStrokeColor(accent.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(outlinePath(object, canvas))
            ctx.strokePath()
            ctx.restoreGState()
        }

        if let id = canvas.editingTextID, let object = doc.object(id) {
            let r = canvas.viewRect(fromDoc: object.rect.standardized).insetBy(dx: -3, dy: -3)
            ctx.saveGState()
            ctx.setStrokeColor(accent.withAlphaComponent(0.8).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
            ctx.restoreGState()
        } else if !drawing {
            let selected = editor.selectedObjects
            let single = selected.count == 1
            for object in selected {
                drawSelection(object, handles: single, canvas, ctx)
            }
        }

        if case .rubberBand(let start, let current, _) = canvas.interaction {
            let r = canvas.viewRect(fromDoc: CGRect(corner: start, current))
            ctx.saveGState()
            ctx.setFillColor(accent.withAlphaComponent(0.08).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(accent.withAlphaComponent(0.8).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
            ctx.restoreGState()
        }
    }

    /// A thin outline that follows the object's shape (hover, multi-selection).
    private func outlinePath(_ object: AnnotateObject, _ canvas: AnnotateCanvasView) -> CGPath {
        let r = canvas.viewRect(fromDoc: object.rect.standardized)
        switch object.kind {
        case .ellipse:
            return CGPath(ellipseIn: r, transform: nil)
        case .counter:
            return CGPath(ellipseIn: r.insetBy(dx: -2, dy: -2), transform: nil)
        case .rectangle, .filledRectangle, .blur, .pixelate, .image, .text:
            return CGPath(rect: r.insetBy(dx: -1.5, dy: -1.5), transform: nil)
        case .spotlight:
            return object.spotlightShape == .ellipse ? CGPath(ellipseIn: r, transform: nil) : CGPath(rect: r, transform: nil)
        case .line, .arrow, .pencil, .highlighter:
            return CGPath(rect: canvas.viewRect(fromDoc: AnnotateGeometry.bounds(of: object)), transform: nil)
        }
    }

    private func drawSelection(_ object: AnnotateObject, handles: Bool, _ canvas: AnnotateCanvasView, _ ctx: CGContext) {
        let accent = AnnotateSymbols.brand
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let handleList = handles ? AnnotateGeometry.handles(for: object) : []
        ctx.setLineWidth(1)
        ctx.setStrokeColor(accent.withAlphaComponent(0.9).cgColor)
        if object.kind.isLinear, !handleList.isEmpty {
            // Endpoints and the bend handle are enough; a faint line shows where the bend handle belongs.
            if object.points.count >= 2 {
                let start = canvas.viewPoint(fromDoc: object.points[0])
                let end = canvas.viewPoint(fromDoc: object.points[1])
                let bend = canvas.viewPoint(fromDoc: AnnotateGeometry.curveHandle(start: object.points[0], control: object.control, end: object.points[1]))
                ctx.saveGState()
                ctx.setStrokeColor(accent.withAlphaComponent(0.35).cgColor)
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                ctx.move(to: start)
                ctx.addLine(to: bend)
                ctx.addLine(to: end)
                ctx.strokePath()
                ctx.restoreGState()
            }
        } else if object.kind.isBoxLike || object.kind == .text {
            let r = canvas.viewRect(fromDoc: object.rect.standardized).insetBy(dx: -0.5, dy: -0.5)
            if !handles { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
            ctx.stroke(r)
        } else {
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.addPath(outlinePath(object, canvas))
            ctx.strokePath()
        }
        for (handle, point) in handleList {
            drawHandle(at: canvas.viewPoint(fromDoc: point), filled: handle == .curve, ctx)
        }
    }

    private func drawHandle(at p: CGPoint, filled: Bool, _ ctx: CGContext) {
        let d = Self.handleDiameter
        let r = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2, color: CGColor(gray: 0, alpha: 0.35))
        ctx.setFillColor(filled ? AnnotateSymbols.brand.cgColor : CGColor(gray: 1, alpha: 1))
        ctx.fillEllipse(in: r)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(filled ? CGColor(gray: 1, alpha: 1) : AnnotateSymbols.brand.cgColor)
        ctx.strokeEllipse(in: r.insetBy(dx: 0.75, dy: 0.75))
        ctx.restoreGState()
    }

    // MARK: Crop

    private func drawCrop(_ canvas: AnnotateCanvasView, _ ctx: CGContext) {
        guard let cropDoc = canvas.cropRect else { return }
        let doc = canvas.editor.document
        let crop = canvas.viewRect(fromDoc: cropDoc)
        let content = canvas.viewRect(fromDoc: doc.contentExtent)

        // Preview of the area a crop past the image adds (filled with the image's edge color).
        let grown = CGMutablePath()
        grown.addRect(crop)
        grown.addRect(crop.intersection(content).isNull ? .zero : crop.intersection(content))
        ctx.saveGState()
        if doc.canvasFill.a > 0 {
            ctx.setFillColor(doc.canvasFill.cgColor)
        } else {
            ctx.setFillColor(CGColor(gray: 0.5, alpha: 0.25))
        }
        ctx.addPath(grown)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // Dim everything outside the crop.
        let dim = CGMutablePath()
        dim.addRect(bounds)
        dim.addRect(crop)
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.5))
        ctx.addPath(dim)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // Frame and rule-of-thirds grid.
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
        ctx.setLineWidth(1)
        for i in 1...2 {
            let x = crop.minX + crop.width * CGFloat(i) / 3
            let y = crop.minY + crop.height * CGFloat(i) / 3
            ctx.move(to: CGPoint(x: x, y: crop.minY))
            ctx.addLine(to: CGPoint(x: x, y: crop.maxY))
            ctx.move(to: CGPoint(x: crop.minX, y: y))
            ctx.addLine(to: CGPoint(x: crop.maxX, y: y))
        }
        ctx.strokePath()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        ctx.setLineWidth(1)
        ctx.stroke(crop.insetBy(dx: -0.5, dy: -0.5))
        ctx.restoreGState()

        // Handles: L-shaped corners and short bars on the edges.
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(3)
        ctx.setLineCap(.square)
        ctx.setShadow(offset: .zero, blur: 2, color: CGColor(gray: 0, alpha: 0.5))
        let arm = min(18, crop.width / 3, crop.height / 3)
        let o = crop.insetBy(dx: -1.5, dy: -1.5)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: o.minX, y: o.minY), 1, 1), (CGPoint(x: o.maxX, y: o.minY), -1, 1),
            (CGPoint(x: o.minX, y: o.maxY), 1, -1), (CGPoint(x: o.maxX, y: o.maxY), -1, -1),
        ]
        for (p, sx, sy) in corners {
            ctx.move(to: CGPoint(x: p.x + arm * sx, y: p.y))
            ctx.addLine(to: p)
            ctx.addLine(to: CGPoint(x: p.x, y: p.y + arm * sy))
        }
        let bar = min(12, crop.width / 4, crop.height / 4)
        ctx.move(to: CGPoint(x: o.midX - bar, y: o.minY)); ctx.addLine(to: CGPoint(x: o.midX + bar, y: o.minY))
        ctx.move(to: CGPoint(x: o.midX - bar, y: o.maxY)); ctx.addLine(to: CGPoint(x: o.midX + bar, y: o.maxY))
        ctx.move(to: CGPoint(x: o.minX, y: o.midY - bar)); ctx.addLine(to: CGPoint(x: o.minX, y: o.midY + bar))
        ctx.move(to: CGPoint(x: o.maxX, y: o.midY - bar)); ctx.addLine(to: CGPoint(x: o.maxX, y: o.midY + bar))
        ctx.strokePath()
        ctx.restoreGState()

        // Size in pixels.
        let pixels = CGSize(width: (cropDoc.width * doc.scale).rounded(), height: (cropDoc.height * doc.scale).rounded())
        let text = NSAttributedString(string: "\(Int(pixels.width)) × \(Int(pixels.height))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        var pill = CGRect(x: crop.midX - size.width / 2 - 8, y: crop.maxY + 8, width: size.width + 16, height: size.height + 6)
        if pill.maxY > bounds.maxY - 4 { pill.origin.y = crop.maxY - pill.height - 8 }
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.65))
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        text.draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 3))
    }
}

// MARK: - Inline text editor

/// The text view placed over a text object while it is typed. It uses the same fonts and colors
/// as the renderer (scaled by the zoom); the canvas draws the object's box behind it.
final class AnnotateInlineTextView: NSTextView {
    /// The style, size, color and zoom the current attributes were made for.
    var appliedKey = ""

    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 1_000_000, height: 1_000_000))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        layoutManager.addTextContainer(container)
        self.init(frame: NSRect(x: 0, y: 0, width: 100, height: 30), textContainer: container)
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isEditable = true
        isSelectable = true
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = .zero
        focusRingType = .none
        usesFontPanel = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
    }

    /// Applies the object's text attributes at `zoom`.
    func apply(_ object: AnnotateObject, zoom: CGFloat) {
        let key = "\(object.textStyle.rawValue)|\(object.fontSize)|\(object.color.hex)|\(zoom)"
        guard key != appliedKey else { return }
        appliedKey = key
        var attributes = AnnotateTextLayout.attributes(object, scale: zoom)
        switch object.textStyle {
        case .outlined:
            attributes[.strokeColor] = AnnotateTextLayout.outlineColor(object).nsColor
            attributes[.strokeWidth] = -6.0
        case .shadowed:
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.65)
            shadow.shadowBlurRadius = object.fontSize * 0.24 * zoom
            shadow.shadowOffset = NSSize(width: 0, height: -object.fontSize * 0.06 * zoom)
            attributes[.shadow] = shadow
        default:
            break
        }
        typingAttributes = attributes
        if let storage = textStorage, storage.length > 0 {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        insertionPointColor = AnnotateTextLayout.textColor(object).nsColor
    }
}
