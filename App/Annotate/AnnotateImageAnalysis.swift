import AppKit
import ImageIO
import Vision

/// Looks at screenshot pixels: the edge color (for canvas grown past the image), uniform margins
/// (Auto-balance) and text lines (the smart highlighter).
enum AnnotateImageAnalysis {
    /// RGBA8 premultiplied sRGB pixels of `image`, downsampled so the long side is at most `maxSide`.
    private static func pixels(of image: CGImage, maxSide: Int?) -> (bytes: [UInt8], width: Int, height: Int)? {
        var width = image.width, height = image.height
        if let maxSide, max(width, height) > maxSide {
            let factor = CGFloat(maxSide) / CGFloat(max(width, height))
            width = max(1, Int(CGFloat(width) * factor))
            height = max(1, Int(CGFloat(height) * factor))
        }
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace.sRGBSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = maxSide == nil ? .none : .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? (bytes, width, height) : nil
    }

    // MARK: Edge color

    /// The dominant color along the image's outer edge; clear when the edge is transparent.
    static func edgeColor(of image: CGImage) -> RGBA {
        guard let (bytes, width, height) = pixels(of: image, maxSide: 512) else { return .white }
        var counts: [UInt32: (count: Int, r: Int, g: Int, b: Int, a: Int)] = [:]
        var total = 0
        func add(_ x: Int, _ y: Int) {
            let i = (y * width + x) * 4
            let r = Int(bytes[i]), g = Int(bytes[i + 1]), b = Int(bytes[i + 2]), a = Int(bytes[i + 3])
            let key = UInt32(r >> 4) << 12 | UInt32(g >> 4) << 8 | UInt32(b >> 4) << 4 | UInt32(a >> 4)
            var entry = counts[key] ?? (0, 0, 0, 0, 0)
            entry.count += 1; entry.r += r; entry.g += g; entry.b += b; entry.a += a
            counts[key] = entry
            total += 1
        }
        let ring = min(2, min(width, height))
        for y in 0..<height {
            for x in 0..<width where x < ring || x >= width - ring || y < ring || y >= height - ring {
                add(x, y)
            }
        }
        guard total > 0, let best = counts.values.max(by: { $0.count < $1.count }) else { return .white }
        let a = Double(best.a) / Double(best.count) / 255
        if a < 0.5 { return .clear }
        // Pixels are premultiplied; undo it for the stored color.
        let scale = 1 / (Double(best.count) * 255 * a)
        return RGBA(r: min(1, Double(best.r) * scale), g: min(1, Double(best.g) * scale), b: min(1, Double(best.b) * scale), a: 1)
    }

    // MARK: Auto-balance

    /// The part of `image` inside a uniform margin, in pixels (origin top-left); nil when the
    /// outer edge is not one color, or when trimming would leave nothing.
    static func contentRectInsideUniformMargin(of image: CGImage, tolerance: Int = 6) -> CGRect? {
        guard let (bytes, width, height) = pixels(of: image, maxSide: nil), width > 2, height > 2 else { return nil }
        let r0 = Int(bytes[0]), g0 = Int(bytes[1]), b0 = Int(bytes[2]), a0 = Int(bytes[3])
        @inline(__always) func matches(_ x: Int, _ y: Int) -> Bool {
            let i = (y * width + x) * 4
            return abs(Int(bytes[i]) - r0) <= tolerance && abs(Int(bytes[i + 1]) - g0) <= tolerance
                && abs(Int(bytes[i + 2]) - b0) <= tolerance && abs(Int(bytes[i + 3]) - a0) <= tolerance
        }
        // The whole outer ring must be that color.
        for x in 0..<width where !matches(x, 0) || !matches(x, height - 1) { return nil }
        for y in 0..<height where !matches(0, y) || !matches(width - 1, y) { return nil }

        func rowIsUniform(_ y: Int) -> Bool {
            for x in 0..<width where !matches(x, y) { return false }
            return true
        }
        func columnIsUniform(_ x: Int, _ top: Int, _ bottom: Int) -> Bool {
            for y in top...bottom where !matches(x, y) { return false }
            return true
        }
        var top = 0
        while top < height && rowIsUniform(top) { top += 1 }
        guard top < height else { return nil }
        var bottom = height - 1
        while bottom > top && rowIsUniform(bottom) { bottom -= 1 }
        var left = 0
        while left < width && columnIsUniform(left, top, bottom) { left += 1 }
        var right = width - 1
        while right > left && columnIsUniform(right, top, bottom) { right -= 1 }
        guard right >= left, bottom >= top else { return nil }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    // MARK: Text lines

    /// Finds lines of text (pixels, origin top-left). `completion` runs on the main queue.
    static func detectTextLines(in image: CGImage, completion: @escaping ([CGRect]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let request = VNDetectTextRectanglesRequest()
            request.reportCharacterBoxes = false
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try? handler.perform([request])
            let w = CGFloat(image.width), h = CGFloat(image.height)
            let lines = (request.results ?? []).map { observation -> CGRect in
                let b = observation.boundingBox
                return CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
            }
            DispatchQueue.main.async { completion(lines) }
        }
    }
}

/// Pixel operations on whole images.
enum AnnotateImageOps {
    /// Rotated a quarter turn (as seen on screen).
    static func rotated(_ image: CGImage, clockwise: Bool) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let ctx = CGImage.makeContext(width: image.height, height: image.width, colorSpace: image.colorSpace) else { return nil }
        // Device space is y-up: clockwise on screen maps (x, y) to (y, w - x).
        let transform = clockwise
            ? CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
            : CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        ctx.concatenate(transform)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// Mirrored left-right or top-bottom.
    static func flipped(_ image: CGImage, horizontal: Bool) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let ctx = CGImage.makeContext(width: image.width, height: image.height, colorSpace: image.colorSpace) else { return nil }
        let transform = horizontal
            ? CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
            : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        ctx.concatenate(transform)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// Loads an image file the way it should look (EXIF orientation applied). The scale comes
    /// from its DPI, like `CGImage.load(from:)`.
    static func loadOriented(from url: URL) -> (image: CGImage, scale: CGFloat)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var scale: CGFloat = 1
        if let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, dpi > 72 {
            scale = max(1, (CGFloat(dpi) / 72).rounded())
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation != 1 {
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height, 1),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return (image, scale)
            }
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            return nil
        }
        return (image, scale)
    }
}
