import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo

/// A small picture drawn at a point of the video (the cursor, a click ripple).
struct StudioSprite {
    let image: CIImage
    /// Pixels of `image` per event-log point at size 1×.
    let pixelsPerPoint: CGFloat
    /// The pixel that sits on the position, from the image's bottom-left.
    let hotspot: CGPoint
}

/// Images Studio draws once per style change with Core Graphics. They are handed to Core Image
/// backed by IOSurfaces, so the GPU reads them every frame without uploading them again.
enum StudioAssets {
    /// Radius of a click ripple at full size, in points.
    static let rippleRadius: CGFloat = 22
    /// Sprites never get bigger than this on their long side.
    private static let maxSpritePixels: CGFloat = 1024

    // MARK: Background

    /// The canvas behind the video: the fill (black for "none", since video has no transparency)
    /// with the video's shadow already in it.
    static func background(geometry: StudioGeometry, style: BackgroundStyle, wallpaper: CGImage?) -> CIImage {
        let size = geometry.canvasSize
        let image = surfaceImage(width: Int(size.width), height: Int(size.height)) { context in
            let bounds = CGRect(origin: .zero, size: size)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(bounds)
            context.saveGState()
            context.flipToTopLeft(height: size.height)
            context.interpolationQuality = .high
            BackgroundRenderer.drawFill(style.fill, in: bounds, context: context, wallpaper: wallpaper)
            drawShadow(geometry: geometry, strength: style.shadow, in: context)
            context.restoreGState()
        }
        return image ?? CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: geometry.canvasRect)
    }

    /// The shadow of the video's rounded rect without the rect itself (the rect is drawn far off the
    /// canvas and its shadow offset back), so the fill shows through under the video's corners.
    /// Same strength curve as BackgroundRenderer.drawContent. `context` is flipped (top-left origin).
    private static func drawShadow(geometry: StudioGeometry, strength: Double, in context: CGContext) {
        guard strength > 0 else { return }
        let s = CGFloat(min(max(strength, 0), 1))
        let content = geometry.contentRect
        let rect = CGRect(x: content.minX, y: geometry.canvasSize.height - content.maxY, width: content.width, height: content.height)
        let blur = 44 * s * geometry.unit
        let away = geometry.canvasSize.width + rect.width + blur * 4 + 64
        let radius = min(geometry.cornerRadius, rect.width / 2, rect.height / 2)
        let shape = rect.offsetBy(dx: away, dy: 0)
        let path = radius > 0
            ? CGPath(roundedRect: shape, cornerWidth: radius, cornerHeight: radius, transform: nil)
            : CGPath(rect: shape, transform: nil)
        context.saveGState()
        // Shadow offsets are in device space (y up): negative height moves the shadow down.
        context.setShadow(
            offset: CGSize(width: -away, height: -14 * s * geometry.unit),
            blur: blur,
            color: CGColor(gray: 0, alpha: 0.18 + 0.4 * s)
        )
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    /// White inside the video's rounded rect, clear outside.
    static func mask(geometry: StudioGeometry) -> CIImage {
        let white = CIColor(red: 1, green: 1, blue: 1)
        if geometry.cornerRadius >= 0.5 {
            let generator = CIFilter.roundedRectangleGenerator()
            generator.extent = geometry.contentRect
            generator.radius = Float(geometry.cornerRadius)
            generator.color = white
            if let image = generator.outputImage { return image }
        }
        return CIImage(color: white).cropped(to: geometry.contentRect)
    }

    // MARK: Sprites

    /// The pointer, rasterized at `pixelsPerPoint` (big enough for the strongest zoom, so it is
    /// only ever scaled down).
    static func cursorSprite(style: StudioCursorStyle, pixelsPerPoint: CGFloat) -> StudioSprite? {
        switch style {
        case .arrow: return arrowSprite(pixelsPerPoint: pixelsPerPoint)
        case .dot: return dotSprite(pixelsPerPoint: pixelsPerPoint)
        }
    }

    /// The system arrow (`NSCursor.arrow`), with its hotspot.
    private static func arrowSprite(pixelsPerPoint: CGFloat) -> StudioSprite? {
        let cursor = NSCursor.arrow
        let image = cursor.image
        let pointSize = image.size
        guard pointSize.width > 0, pointSize.height > 0 else { return nil }
        let scale = clampedScale(pixelsPerPoint, pointSize: pointSize)
        let width = Int((pointSize.width * scale).rounded(.up))
        let height = Int((pointSize.height * scale).rounded(.up))
        guard let context = CGImage.makeContext(width: width, height: height, colorSpace: .sRGBSpace) else { return nil }
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let cgImage = context.makeImage() else { return nil }
        let actualScale = CGFloat(width) / pointSize.width
        let hotSpot = cursor.hotSpot  // points from the top-left
        return StudioSprite(
            image: CIImage(cgImage: cgImage),
            pixelsPerPoint: actualScale,
            hotspot: CGPoint(x: hotSpot.x * actualScale, y: CGFloat(height) - hotSpot.y * actualScale)
        )
    }

    /// A dark dot with a white ring, centered on the position.
    private static func dotSprite(pixelsPerPoint: CGFloat) -> StudioSprite? {
        let diameter: CGFloat = 15
        let ring: CGFloat = 1.75
        let margin: CGFloat = 4
        let side = diameter + margin * 2
        let scale = clampedScale(pixelsPerPoint, pointSize: CGSize(width: side, height: side))
        let pixels = Int((side * scale).rounded(.up))
        guard let context = CGImage.makeContext(width: pixels, height: pixels, colorSpace: .sRGBSpace) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let rect = CGRect(x: margin, y: margin, width: diameter, height: diameter)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 3 * scale, color: CGColor(gray: 0, alpha: 0.35))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fillEllipse(in: rect)
        context.restoreGState()
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fillEllipse(in: rect.insetBy(dx: ring, dy: ring))
        guard let cgImage = context.makeImage() else { return nil }
        let actualScale = CGFloat(pixels) / side
        return StudioSprite(
            image: CIImage(cgImage: cgImage),
            pixelsPerPoint: actualScale,
            hotspot: CGPoint(x: CGFloat(pixels) / 2, y: CGFloat(pixels) / 2)
        )
    }

    /// A ring with a light fill in the click color, centered on the click.
    static func rippleSprite(color: RGBA, pixelsPerPoint: CGFloat) -> StudioSprite? {
        let radius = rippleRadius
        let line: CGFloat = 3
        let margin: CGFloat = 2
        let side = (radius + margin) * 2
        let scale = clampedScale(pixelsPerPoint, pointSize: CGSize(width: side, height: side))
        let pixels = Int((side * scale).rounded(.up))
        guard let context = CGImage.makeContext(width: pixels, height: pixels, colorSpace: .sRGBSpace) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let rect = CGRect(x: margin, y: margin, width: radius * 2, height: radius * 2)
        context.setFillColor(color.withAlpha(color.a * 0.3).cgColor)
        context.fillEllipse(in: rect)
        context.setStrokeColor(color.withAlpha(color.a * 0.95).cgColor)
        context.setLineWidth(line)
        context.strokeEllipse(in: rect.insetBy(dx: line / 2, dy: line / 2))
        guard let cgImage = context.makeImage() else { return nil }
        let actualScale = CGFloat(pixels) / side
        return StudioSprite(
            image: CIImage(cgImage: cgImage),
            pixelsPerPoint: actualScale,
            hotspot: CGPoint(x: CGFloat(pixels) / 2, y: CGFloat(pixels) / 2)
        )
    }

    private static func clampedScale(_ scale: CGFloat, pointSize: CGSize) -> CGFloat {
        let longest = max(pointSize.width, pointSize.height, 1)
        let finite = scale.isFinite ? scale : 2
        return min(max(finite, 1), maxSpritePixels / longest)
    }

    // MARK: Surfaces

    /// Draws into an IOSurface-backed BGRA pixel buffer and wraps it as a CIImage (sRGB).
    private static func surfaceImage(width: Int, height: Int, draw: (CGContext) -> Void) -> CIImage? {
        guard width > 0, height > 0 else { return nil }
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var created: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &created) == kCVReturnSuccess,
              let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let drawn: Bool = {
            guard let base = CVPixelBufferGetBaseAddress(buffer),
                  let context = CGContext(
                      data: base, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace.sRGBSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                  ) else { return false }
            draw(context)
            context.flush()
            return true
        }()
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard drawn else { return nil }
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: CGColorSpace.sRGBSpace])
    }
}
