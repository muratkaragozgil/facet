import CoreGraphics

/// Where everything goes on the output canvas. Canvas rects are in pixels with Core Image's
/// bottom-left origin; event-log positions are points with a top-left origin.
struct StudioGeometry: Equatable {
    /// Size of the recording in pixels.
    let sourceSize: CGSize
    /// Size of the recorded area in points (the event log's space).
    let areaSize: CGSize
    /// Output size in pixels.
    let canvasSize: CGSize
    /// Where the unzoomed video sits on the canvas.
    let contentRect: CGRect
    /// Canvas pixels per style point. Padding and corner radius are points of a 1080-pixel canvas,
    /// so the look stays the same at every output size.
    let unit: CGFloat
    /// Corner radius of the video, in canvas pixels.
    let cornerRadius: CGFloat

    init(sourceSize: CGSize, areaSize: CGSize, canvasSize: CGSize, style: BackgroundStyle) {
        let source = CGSize(width: max(1, sourceSize.width), height: max(1, sourceSize.height))
        self.sourceSize = source
        self.areaSize = areaSize.width > 0 && areaSize.height > 0 ? areaSize : source
        self.canvasSize = canvasSize

        let unit = min(canvasSize.width, canvasSize.height) / 1080
        self.unit = unit
        let pad = CGFloat(max(0, style.padding)) * unit
        let available = CGSize(width: max(16, canvasSize.width - 2 * pad), height: max(16, canvasSize.height - 2 * pad))
        let fitted = source.fitted(in: available, allowUpscale: true)
        let width = max(2, fitted.width.rounded())
        let height = max(2, fitted.height.rounded())
        // Alignment works like BackgroundRenderer.layout: a y-down unit point within the free space.
        let alignment = style.alignment.unit
        let left = pad + (canvasSize.width - 2 * pad - width) * alignment.x
        let top = pad + (canvasSize.height - 2 * pad - height) * alignment.y
        contentRect = CGRect(x: left.rounded(), y: (canvasSize.height - top - height).rounded(), width: width, height: height)
        cornerRadius = max(0, min(CGFloat(style.cornerRadius) * unit, width / 2, height / 2))
    }

    var canvasRect: CGRect { CGRect(origin: .zero, size: canvasSize) }

    /// Source pixels per event-log point, per axis.
    var pixelsPerPoint: CGSize {
        CGSize(width: sourceSize.width / areaSize.width, height: sourceSize.height / areaSize.height)
    }

    /// An event-log position (points, top-left origin) in source pixels (bottom-left origin).
    func sourcePoint(_ point: CGPoint) -> CGPoint {
        let ppp = pixelsPerPoint
        return CGPoint(x: point.x * ppp.width, y: sourceSize.height - point.y * ppp.height)
    }

    /// The part of the source a camera at `scale` looking at `center` (source pixels) shows, kept
    /// inside the video so the frame never shows anything outside it.
    func visibleRect(scale: CGFloat, center: CGPoint) -> CGRect {
        let s = max(1, scale.isFinite ? scale : 1)
        let width = sourceSize.width / s
        let height = sourceSize.height / s
        let x = min(max(center.x.isFinite ? center.x : sourceSize.width / 2, width / 2), sourceSize.width - width / 2)
        let y = min(max(center.y.isFinite ? center.y : sourceSize.height / 2, height / 2), sourceSize.height - height / 2)
        return CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
    }

    /// Maps source pixels to canvas pixels so that `visible` fills the content rect.
    func transform(showing visible: CGRect) -> CGAffineTransform {
        let kx = contentRect.width / max(visible.width, 0.001)
        let ky = contentRect.height / max(visible.height, 0.001)
        return CGAffineTransform(
            a: kx, b: 0, c: 0, d: ky,
            tx: contentRect.minX - visible.minX * kx,
            ty: contentRect.minY - visible.minY * ky
        )
    }

    // MARK: Output sizes

    /// The export size for a recording: the aspect's box with `resolution` as its short side, even
    /// on both axes (video encoders need that) and within what the codec takes.
    static func outputSize(sourceSize: CGSize, aspect: CanvasAspect, resolution: StudioResolution, codec: StudioCodec) -> CGSize {
        guard sourceSize.width >= 1, sourceSize.height >= 1 else { return CGSize(width: 1920, height: 1080) }
        let ratio = aspect.ratio ?? sourceSize.width / sourceSize.height
        let short = resolution.shortSide ?? min(sourceSize.width, sourceSize.height)
        var size = ratio >= 1
            ? CGSize(width: short * ratio, height: short)
            : CGSize(width: short, height: short / ratio)
        let longest = max(size.width, size.height)
        if longest > codec.maxDimension {
            size = size.scaled(codec.maxDimension / longest)
        }
        return CGSize(width: even(size.width, limit: codec.maxDimension), height: even(size.height, limit: codec.maxDimension))
    }

    /// The live preview renders smaller than big exports (the window shows it smaller anyway); every
    /// length scales with the canvas, so it looks the same.
    static func previewSize(for output: CGSize, maxSide: CGFloat = 1920) -> CGSize {
        let longest = max(output.width, output.height)
        guard longest > maxSide else { return output }
        let scaled = output.scaled(maxSide / longest)
        return CGSize(width: even(scaled.width, limit: maxSide), height: even(scaled.height, limit: maxSide))
    }

    private static func even(_ value: CGFloat, limit: CGFloat) -> CGFloat {
        var result = (value / 2).rounded() * 2
        if result > limit { result -= 2 }
        return max(16, result)
    }
}
