import AppKit
import CoreImage

/// What drawing objects needs besides the objects themselves.
struct AnnotateRenderEnvironment {
    var images: [UUID: AnnotateImageAsset]
    var counterNumbers: [UUID: Int]
    /// Every spotlight in the document: their holes are cut out of one shared dimming.
    var spotlights: [AnnotateObject]
    var firstSpotlightID: UUID?
    /// What the spotlight dimming covers (the canvas), in document space.
    var dimRegion: CGRect
    /// A text object being typed: its box is drawn, its letters are left to the inline editor.
    var hiddenGlyphsID: UUID?

    init(document: AnnotateDocument, dimRegion: CGRect, hiddenGlyphsID: UUID? = nil) {
        images = document.images
        counterNumbers = document.counterNumbers
        spotlights = document.objects.filter { $0.kind == .spotlight }
        firstSpotlightID = spotlights.first?.id
        self.dimRegion = dimRegion
        self.hiddenGlyphsID = hiddenGlyphsID
    }
}

/// Where things go in the exported image ("output space", points, y down): the canvas content
/// (`sourceRect` of document space) lands in `contentRect`, inside the background when there is one.
struct AnnotateOutputLayout: Equatable {
    var outputSize: CGSize
    var contentRect: CGRect
    var sourceRect: CGRect
    /// Corner radius the content is clipped to (background only).
    var cornerRadius: CGFloat
    var background: AnnotateBackground?

    /// Document space to output space.
    var offset: CGPoint { CGPoint(x: contentRect.minX - sourceRect.minX, y: contentRect.minY - sourceRect.minY) }

    func toOutput(_ p: CGPoint) -> CGPoint { p + offset }
    func toDoc(_ p: CGPoint) -> CGPoint { p - offset }
    func toOutput(_ r: CGRect) -> CGRect { r.offsetBy(dx: offset.x, dy: offset.y) }

    /// Just the region, no background.
    static func plain(_ region: CGRect) -> AnnotateOutputLayout {
        AnnotateOutputLayout(outputSize: region.size, contentRect: CGRect(origin: .zero, size: region.size),
                             sourceRect: region, cornerRadius: 0, background: nil)
    }

    /// The export layout: `source` (the canvas, maybe trimmed by Auto-balance) plus the background.
    static func make(for document: AnnotateDocument, source: CGRect) -> AnnotateOutputLayout {
        guard let background = document.background else { return plain(source) }
        let s = document.scale
        let layout = BackgroundRenderer.layout(contentSize: source.size, style: background.style)
        // Whole pixels keep the screenshot sharp inside the background.
        let canvas = CGSize(width: (layout.canvas.width * s).rounded() / s, height: (layout.canvas.height * s).rounded() / s)
        let origin = CGPoint(x: (layout.content.minX * s).rounded() / s, y: (layout.content.minY * s).rounded() / s)
        let content = CGRect(origin: origin, size: source.size)
        let radius = max(0, min(CGFloat(background.style.cornerRadius), content.width / 2, content.height / 2))
        return AnnotateOutputLayout(outputSize: canvas, contentRect: content, sourceRect: source, cornerRadius: radius, background: background)
    }
}

/// Draws documents. The editor's screen and every export go through these functions, so what you
/// see is what you get; effects (blur, pixelate, the highlighter) work on the pixels beneath them.
enum AnnotateRenderer {
    static let ciContext = CIContext(options: [.cacheIntermediates: false])

    // MARK: Contexts

    /// A bitmap context for `region` of document space at `scale` pixels per point, whose user
    /// space is document space.
    static func makeContext(region: CGRect, scale: CGFloat, colorSpace: CGColorSpace?) -> CGContext? {
        let width = max(1, Int((region.width * scale).rounded()))
        let height = max(1, Int((region.height * scale).rounded()))
        guard let ctx = CGImage.makeContext(width: width, height: height, colorSpace: colorSpace) else { return nil }
        ctx.interpolationQuality = .high
        ctx.flipToTopLeft(height: CGFloat(height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -region.minX, y: -region.minY)
        return ctx
    }

    /// Device pixels per user-space point of a context.
    static func pixelScale(of ctx: CGContext) -> CGFloat {
        let m = ctx.ctm
        return max(0.01, sqrt(abs(m.a * m.d - m.b * m.c)))
    }

    // MARK: Whole renders

    /// The canvas content of `region`: the extension fill, the screenshot and `objects` (all when nil).
    static func renderCanvas(_ document: AnnotateDocument, region: CGRect, scale: CGFloat, objects: Range<Int>? = nil,
                             hiddenGlyphsID: UUID? = nil, dimRegion: CGRect? = nil) -> CGImage? {
        guard let ctx = makeContext(region: region, scale: scale, colorSpace: document.base.image.colorSpace) else { return nil }
        let env = AnnotateRenderEnvironment(document: document, dimRegion: dimRegion ?? region, hiddenGlyphsID: hiddenGlyphsID)
        drawCanvas(document, region: region, objects: objects ?? 0..<document.objects.count, in: ctx, env: env)
        return ctx.makeImage()
    }

    /// Puts rendered canvas content on the layout's background (or returns it as is without one).
    static func compose(_ canvas: CGImage, layout: AnnotateOutputLayout, scale: CGFloat, wallpaper: CGImage?) -> CGImage? {
        guard let background = layout.background else { return canvas }
        let width = max(1, Int((layout.outputSize.width * scale).rounded()))
        let height = max(1, Int((layout.outputSize.height * scale).rounded()))
        guard let ctx = CGImage.makeContext(width: width, height: height, colorSpace: canvas.colorSpace) else { return nil }
        ctx.interpolationQuality = .high
        ctx.flipToTopLeft(height: CGFloat(height))
        ctx.scaleBy(x: scale, y: scale)
        BackgroundRenderer.drawFill(background.style.fill, in: CGRect(origin: .zero, size: layout.outputSize), context: ctx, wallpaper: wallpaper)
        let backgroundLayout = BackgroundLayout(canvas: layout.outputSize, content: layout.contentRect)
        BackgroundRenderer.drawContent(in: ctx, layout: backgroundLayout, style: background.style, scale: scale) { c, rect in
            c.drawFlipped(canvas, in: rect)
        }
        return ctx.makeImage()
    }

    /// The finished image at the document's scale: canvas, annotations and background.
    /// `source` is the canvas part to use (Auto-balance trims it); the whole canvas when nil.
    static func renderOutput(_ document: AnnotateDocument, source: CGRect? = nil, wallpaper: CGImage?) -> CGImage? {
        let layout = AnnotateOutputLayout.make(for: document, source: source ?? document.canvasRect)
        guard let canvas = renderCanvas(document, region: layout.sourceRect, scale: document.scale,
                                        dimRegion: layout.sourceRect) else { return nil }
        return compose(canvas, layout: layout, scale: document.scale, wallpaper: wallpaper)
    }

    // MARK: Drawing into a context

    /// Draws the canvas into `ctx`, whose user space must be document space.
    static func drawCanvas(_ document: AnnotateDocument, region: CGRect, objects: Range<Int>, in ctx: CGContext,
                           env: AnnotateRenderEnvironment) {
        let base = document.baseRect
        if document.canvasFill.a > 0 {
            let area = CGMutablePath()
            area.addRect(region)
            let overlap = region.intersection(base)
            if !overlap.isNull, !overlap.isEmpty { area.addRect(overlap) }
            ctx.saveGState()
            ctx.setFillColor(document.canvasFill.cgColor)
            ctx.addPath(area)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.drawFlipped(document.base.image, in: base)
        ctx.restoreGState()
        let range = objects.clamped(to: 0..<document.objects.count)
        for index in range {
            draw(document.objects[index], in: ctx, env: env)
        }
    }

    /// Draws one object into a context whose user space is document space.
    static func draw(_ object: AnnotateObject, in ctx: CGContext, env: AnnotateRenderEnvironment) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let rect = object.rect.standardized
        let width = max(0.5, object.lineWidth)
        switch object.kind {
        case .rectangle:
            guard rect.width > 0 || rect.height > 0 else { return }
            ctx.setStrokeColor(object.color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineJoin(object.cornerRadius > 0 ? .round : .miter)
            ctx.addPath(AnnotateGeometry.roundedPath(rect, radius: object.cornerRadius))
            ctx.strokePath()
        case .filledRectangle:
            ctx.setFillColor(object.color.cgColor)
            ctx.addPath(AnnotateGeometry.roundedPath(rect, radius: object.cornerRadius))
            ctx.fillPath()
        case .ellipse:
            ctx.setStrokeColor(object.color.cgColor)
            ctx.setLineWidth(width)
            ctx.strokeEllipse(in: rect)
        case .line:
            ctx.setStrokeColor(object.color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(AnnotateGeometry.linePath(object))
            ctx.strokePath()
        case .arrow:
            drawArrow(object, in: ctx)
        case .pencil:
            ctx.setStrokeColor(object.color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(AnnotateGeometry.strokePath(object))
            ctx.strokePath()
        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(object.color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(object.straight ? .butt : .round)
            ctx.setLineJoin(.round)
            ctx.addPath(AnnotateGeometry.strokePath(object))
            ctx.strokePath()
        case .text:
            AnnotateTextLayout.draw(object, in: ctx, hideGlyphs: object.id == env.hiddenGlyphsID)
        case .counter:
            drawCounter(object, number: env.counterNumbers[object.id] ?? 1, in: ctx)
        case .blur:
            drawBlur(object, in: ctx)
        case .pixelate:
            drawPixelate(object, in: ctx)
        case .spotlight:
            if object.id == env.firstSpotlightID { drawSpotlightDimming(in: ctx, env: env) }
        case .image:
            guard let id = object.imageID, let asset = env.images[id] else { return }
            ctx.interpolationQuality = .high
            ctx.drawFlipped(asset.image, in: rect)
        }
    }

    private static func drawArrow(_ object: AnnotateObject, in ctx: CGContext) {
        let shape = AnnotateGeometry.arrowShape(object)
        let width = max(0.5, object.lineWidth)
        ctx.setStrokeColor(object.color.cgColor)
        ctx.setFillColor(object.color.cgColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(width)
        ctx.addPath(shape.shaft)
        ctx.strokePath()
        for head in shape.heads {
            ctx.addPath(head)
            if shape.headsFilled {
                // A thin stroke around the fill rounds the head's corners a little.
                ctx.setLineWidth(min(width * 0.5, 2.5))
                ctx.drawPath(using: .fillStroke)
            } else {
                ctx.setLineWidth(width)
                ctx.strokePath()
            }
        }
    }

    private static func drawCounter(_ object: AnnotateObject, number: Int, in ctx: CGContext) {
        let r = object.rect.standardized
        let d = max(4, min(r.width, r.height))
        let circle = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
        let ppp = pixelScale(of: ctx)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -d * 0.03 * ppp), blur: d * 0.1 * ppp, color: CGColor(gray: 0, alpha: 0.35))
        ctx.setFillColor(object.color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.restoreGState()
        let ring = max(1, d * 0.06)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        ctx.setLineWidth(ring)
        ctx.strokeEllipse(in: circle.insetBy(dx: ring / 2, dy: ring / 2))

        let text = "\(number)"
        let factor: CGFloat = text.count >= 3 ? 0.36 : (text.count == 2 ? 0.46 : 0.55)
        let base = NSFont.systemFont(ofSize: d * factor, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: d * factor) } ?? base
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: AnnotateTextLayout.contrast(on: object.color).nsColor,
        ])
        let size = attributed.size()
        let origin = CGPoint(x: circle.midX - size.width / 2, y: circle.midY - font.ascender + font.capHeight / 2)
        AnnotateTextLayout.withAppKitContext(ctx) {
            attributed.draw(at: origin)
        }
    }

    // MARK: Effects (read the pixels already drawn beneath)

    /// `rect` (user space) in device pixels, whole pixels, inside the bitmap. Device space has its
    /// origin at the bottom-left.
    private static func deviceRect(_ rect: CGRect, in ctx: CGContext) -> CGRect {
        rect.applying(ctx.ctm).integral.intersection(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
    }

    /// A device rect in the coordinates of `ctx.makeImage()` (origin top-left).
    private static func imageRect(_ device: CGRect, in ctx: CGContext) -> CGRect {
        CGRect(x: device.minX, y: CGFloat(ctx.height) - device.maxY, width: device.width, height: device.height)
    }

    /// Replaces the pixels of `device` with `image`, exactly (no blending with what was there).
    private static func replacePixels(_ device: CGRect, with image: CGImage, in ctx: CGContext) {
        ctx.saveGState()
        ctx.concatenate(ctx.ctm.inverted())
        ctx.clip(to: device)
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: device)
        ctx.restoreGState()
    }

    private static func drawBlur(_ object: AnnotateObject, in ctx: CGContext) {
        let target = deviceRect(object.rect.standardized, in: ctx)
        guard target.width >= 1, target.height >= 1, let snapshot = ctx.makeImage() else { return }
        let sigma = max(0.5, object.amount * pixelScale(of: ctx))
        let margin = (sigma * 3).rounded(.up)
        let source = target.insetBy(dx: -margin, dy: -margin)
            .intersection(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        guard let crop = snapshot.cropping(to: imageRect(source, in: ctx)) else { return }
        let blurred = CIImage(cgImage: crop).clampedToExtent().applyingGaussianBlur(sigma: Double(sigma))
        let local = CGRect(x: target.minX - source.minX, y: target.minY - source.minY, width: target.width, height: target.height)
        guard let output = ciContext.createCGImage(blurred, from: local, format: .RGBA8,
                                                   colorSpace: snapshot.colorSpace ?? CGColorSpace.sRGBSpace) else { return }
        replacePixels(target, with: output, in: ctx)
    }

    /// Secure pixelation: each block is averaged, then shifted by random noise (fixed per object,
    /// so the editor and every export match). Original pixels never survive, and the noise breaks
    /// attempts to match the blocks against candidate text.
    private static func drawPixelate(_ object: AnnotateObject, in ctx: CGContext) {
        let rect = object.rect.standardized
        let target = deviceRect(rect, in: ctx)
        guard target.width >= 1, target.height >= 1, let snapshot = ctx.makeImage(),
              let crop = snapshot.cropping(to: imageRect(target, in: ctx)) else { return }
        let block = max(2, object.amount)
        let columns = max(1, min(4096, Int((rect.width / block).rounded(.up))))
        let rows = max(1, min(4096, Int((rect.height / block).rounded(.up))))
        guard let small = CGContext(
            data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
            space: snapshot.colorSpace ?? CGColorSpace.sRGBSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) ?? CGContext(
            data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
            space: CGColorSpace.sRGBSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = small.data else { return }
        small.interpolationQuality = .high
        small.draw(crop, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        let bytes = data.bindMemory(to: UInt8.self, capacity: columns * rows * 4)
        var random = AnnotateNoise(seed: object.id)
        for i in 0..<(columns * rows) {
            let alpha = Int(bytes[i * 4 + 3])
            for channel in 0..<3 {
                let noise = Int(random.next() % 37) - 18
                guard alpha > 0 else { continue }
                let value = Int(bytes[i * 4 + channel]) + noise * alpha / 255
                bytes[i * 4 + channel] = UInt8(max(0, min(alpha, value)))
            }
        }
        guard let mosaic = small.makeImage() else { return }
        replacePixels(target, with: mosaic, in: ctx)
    }

    /// One dimming over the region with a hole for every spotlight.
    private static func drawSpotlightDimming(in ctx: CGContext, env: AnnotateRenderEnvironment) {
        var holes: CGPath?
        for spotlight in env.spotlights {
            let r = spotlight.rect.standardized
            guard r.width >= 1, r.height >= 1 else { continue }
            let shape = spotlight.spotlightShape == .ellipse
                ? CGPath(ellipseIn: r, transform: nil)
                : AnnotateGeometry.roundedPath(r, radius: spotlight.cornerRadius)
            holes = holes.map { $0.union(shape) } ?? shape
        }
        let region = CGPath(rect: env.dimRegion.insetBy(dx: -1, dy: -1), transform: nil)
        let dimmed = holes.map { region.subtracting($0) } ?? region
        let alpha = min(max(env.spotlights.first?.amount ?? 0.55, 0.05), 0.95)
        ctx.setFillColor(CGColor(gray: 0, alpha: alpha))
        ctx.addPath(dimmed)
        ctx.fillPath()
    }
}

/// SplitMix64 seeded from an object's id: the same noise every time that object is drawn.
struct AnnotateNoise {
    private var state: UInt64

    init(seed: UUID) {
        let b = seed.uuid
        let high = [b.0, b.1, b.2, b.3, b.4, b.5, b.6, b.7].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let low = [b.8, b.9, b.10, b.11, b.12, b.13, b.14, b.15].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        state = high ^ (low &* 0x9E37_79B9_7F4A_7C15)
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
