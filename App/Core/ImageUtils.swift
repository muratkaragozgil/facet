import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

extension CGColorSpace {
    static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB)!
}

extension CGImage {
    var pixelSize: CGSize { CGSize(width: width, height: height) }

    var hasAlpha: Bool {
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// A bitmap context matching this image's color space (or sRGB), RGBA premultiplied.
    static func makeContext(width: Int, height: Int, colorSpace: CGColorSpace? = nil) -> CGContext? {
        let space = colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace.sRGBSpace
        return CGContext(
            data: nil, width: max(1, width), height: max(1, height), bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// Crops to a rect given in points (top-left origin) of an image drawn at `scale`.
    func cropped(toPoints rect: CGRect, scale: CGFloat) -> CGImage? {
        let pixels = CGRect(
            x: (rect.minX * scale).rounded(), y: (rect.minY * scale).rounded(),
            width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded()
        ).intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        return cropping(to: pixels)
    }

    /// Resamples to a pixel size with high-quality interpolation.
    func resized(to size: CGSize) -> CGImage? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 0, h > 0, let context = CGImage.makeContext(width: w, height: h, colorSpace: colorSpace) else { return nil }
        context.interpolationQuality = .high
        context.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    func scaled(by factor: CGFloat) -> CGImage? {
        resized(to: CGSize(width: CGFloat(width) * factor, height: CGFloat(height) * factor))
    }

    /// The same pixels converted to sRGB.
    func convertedToSRGB() -> CGImage? {
        guard let context = CGImage.makeContext(width: width, height: height, colorSpace: .sRGBSpace) else { return nil }
        context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Flattens transparency onto a solid color (JPEG has no alpha).
    func flattened(on color: CGColor = CGColor(gray: 1, alpha: 1)) -> CGImage? {
        guard let context = CGImage.makeContext(width: width, height: height, colorSpace: colorSpace) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(color)
        context.fill(rect)
        context.draw(self, in: rect)
        return context.makeImage()
    }

    /// Encodes for saving. `scale` sets the DPI so the image opens at point size (144 DPI for Retina).
    func encoded(as format: ImageFormat, quality: Double = 0.9, scale: CGFloat = 1) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if format.isLossy { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        let image = (format == .jpeg && hasAlpha) ? (flattened() ?? self) : self
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    func pngData(scale: CGFloat = 1) -> Data? { encoded(as: .png, scale: scale) }

    /// Loads an image file. The scale comes from its DPI (144 DPI means 2x).
    static func load(from url: URL) -> (image: CGImage, scale: CGFloat)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return load(source: source)
    }

    static func load(data: Data) -> (image: CGImage, scale: CGFloat)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return load(source: source)
    }

    private static func load(source: CGImageSource) -> (image: CGImage, scale: CGFloat)? {
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            return nil
        }
        var scale: CGFloat = 1
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, dpi > 72 {
            scale = max(1, (CGFloat(dpi) / 72).rounded())
        }
        return (image, scale)
    }

    /// A downsampled thumbnail of an image file, max `maxPixels` on its long side.
    static func thumbnail(of url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The color of one pixel (x, y from the top-left), in sRGB.
    func color(atPixel point: CGPoint) -> NSColor? {
        let x = Int(point.x), y = Int(point.y)
        guard x >= 0, y >= 0, x < width, y < height, let pixel = cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: .sRGBSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return NSColor(
            srgbRed: CGFloat(bytes[0]) / 255, green: CGFloat(bytes[1]) / 255,
            blue: CGFloat(bytes[2]) / 255, alpha: CGFloat(bytes[3]) / 255
        )
    }

    /// Makes a CGImage from a video frame.
    static func from(pixelBuffer: CVPixelBuffer) -> CGImage? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image)
        return image
    }
}

extension NSImage {
    /// An NSImage whose point size is the pixel size divided by `scale`.
    convenience init(cgImage: CGImage, scale: CGFloat) {
        self.init(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale))
    }

    /// The best CGImage in this image.
    var cgImageValue: CGImage? {
        var rect = CGRect(origin: .zero, size: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}

extension NSColor {
    /// "#RRGGBB" or "#RRGGBBAA".
    convenience init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8, let value = UInt64(text, radix: 16) else { return nil }
        let r, g, b, a: CGFloat
        if text.count == 6 {
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
            a = 1
        } else {
            r = CGFloat((value >> 24) & 0xFF) / 255
            g = CGFloat((value >> 16) & 0xFF) / 255
            b = CGFloat((value >> 8) & 0xFF) / 255
            a = CGFloat(value & 0xFF) / 255
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// "#RRGGBB", or "#RRGGBBAA" when not opaque.
    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int((c.redComponent * 255).rounded())
        let g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded())
        let a = Int((c.alphaComponent * 255).rounded())
        return a == 255
            ? String(format: "#%02X%02X%02X", r, g, b)
            : String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }
}

/// A color that can be stored (Codable) and drawn with Core Graphics.
struct RGBA: Codable, Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? NSColor.black
        self.init(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent), a: Double(c.alphaComponent))
    }

    init(hex: String) {
        self.init(NSColor(hex: hex) ?? .black)
    }

    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var hex: String { nsColor.hexString }

    func withAlpha(_ alpha: Double) -> RGBA { RGBA(r: r, g: g, b: b, a: alpha) }

    static let black = RGBA(r: 0, g: 0, b: 0)
    static let white = RGBA(r: 1, g: 1, b: 1)
    static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)
}
