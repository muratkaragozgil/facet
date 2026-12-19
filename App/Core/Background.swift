import AppKit

// Backgrounds behind screenshots: window captures, the Annotate background tool and Studio all use
// these types, so a preset looks the same everywhere.

struct GradientPreset: Identifiable, Equatable {
    let id: Int
    let name: String
    let colors: [RGBA]
    /// Direction in degrees with y pointing down: 0 runs left to right, 45 top-left to bottom-right, 90 top to bottom.
    let angle: Double

    var cgGradient: CGGradient {
        let locations: [CGFloat] = colors.count == 1
            ? [0]
            : (0..<colors.count).map { CGFloat($0) / CGFloat(colors.count - 1) }
        return CGGradient(colorsSpace: .sRGBSpace, colors: colors.map(\.cgColor) as CFArray, locations: locations)!
    }
}

enum GradientPresets {
    private static func c(_ hex: String) -> RGBA { RGBA(hex: hex) }

    static let all: [GradientPreset] = [
        GradientPreset(id: 0, name: "Facet", colors: [c("#4C1D95"), c("#7C3AED"), c("#C4B5FD")], angle: 45),
        GradientPreset(id: 1, name: "Dusk", colors: [c("#A855F7"), c("#EC4899")], angle: 45),
        GradientPreset(id: 2, name: "Ocean", colors: [c("#0EA5E9"), c("#6366F1")], angle: 45),
        GradientPreset(id: 3, name: "Lagoon", colors: [c("#14B8A6"), c("#3B82F6")], angle: 45),
        GradientPreset(id: 4, name: "Sunset", colors: [c("#F97316"), c("#EC4899")], angle: 45),
        GradientPreset(id: 5, name: "Peach", colors: [c("#FDBA74"), c("#FB7185")], angle: 45),
        GradientPreset(id: 6, name: "Grape", colors: [c("#6D28D9"), c("#DB2777")], angle: 45),
        GradientPreset(id: 7, name: "Aurora", colors: [c("#22C55E"), c("#3B82F6"), c("#A855F7")], angle: 45),
        GradientPreset(id: 8, name: "Ember", colors: [c("#EF4444"), c("#F59E0B")], angle: 45),
        GradientPreset(id: 9, name: "Sky", colors: [c("#93C5FD"), c("#E0E7FF")], angle: 90),
        GradientPreset(id: 10, name: "Rose", colors: [c("#FDA4AF"), c("#F9A8D4"), c("#C4B5FD")], angle: 45),
        GradientPreset(id: 11, name: "Mint", colors: [c("#A7F3D0"), c("#5EEAD4")], angle: 45),
        GradientPreset(id: 12, name: "Neon", colors: [c("#8B5CF6"), c("#06B6D4")], angle: 45),
        GradientPreset(id: 13, name: "Candy", colors: [c("#F472B6"), c("#A78BFA"), c("#60A5FA")], angle: 45),
        GradientPreset(id: 14, name: "Sand", colors: [c("#FDE68A"), c("#FCA5A5")], angle: 45),
        GradientPreset(id: 15, name: "Forest", colors: [c("#064E3B"), c("#10B981")], angle: 45),
        GradientPreset(id: 16, name: "Midnight", colors: [c("#0F172A"), c("#312E81"), c("#4C1D95")], angle: 45),
        GradientPreset(id: 17, name: "Graphite", colors: [c("#4B5563"), c("#111827")], angle: 90),
        GradientPreset(id: 18, name: "Ice", colors: [c("#F0F9FF"), c("#EDE9FE")], angle: 45),
        GradientPreset(id: 19, name: "Paper", colors: [c("#FAFAFA"), c("#E5E7EB")], angle: 90),
    ]

    static func preset(_ id: Int) -> GradientPreset {
        all.first { $0.id == id } ?? all[0]
    }
}

enum BackgroundFill: Codable, Equatable, Hashable {
    /// Transparent.
    case none
    case solid(RGBA)
    /// A `GradientPresets` id.
    case gradient(Int)
    /// The desktop picture of the screen the capture came from.
    case wallpaper
    /// An image file, scaled to fill.
    case image(String)
}

enum CanvasAspect: String, Codable, CaseIterable, Identifiable {
    case auto, square, r4x3, r3x2, r5x4, r16x9, r9x16, r4x5

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto"
        case .square: return "1:1"
        case .r4x3: return "4:3"
        case .r3x2: return "3:2"
        case .r5x4: return "5:4"
        case .r16x9: return "16:9"
        case .r9x16: return "9:16"
        case .r4x5: return "4:5"
        }
    }

    /// Width divided by height, nil for auto.
    var ratio: CGFloat? {
        switch self {
        case .auto: return nil
        case .square: return 1
        case .r4x3: return 4.0 / 3.0
        case .r3x2: return 3.0 / 2.0
        case .r5x4: return 5.0 / 4.0
        case .r16x9: return 16.0 / 9.0
        case .r9x16: return 9.0 / 16.0
        case .r4x5: return 4.0 / 5.0
        }
    }
}

enum CanvasAlignment: String, Codable, CaseIterable, Identifiable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    var id: String { rawValue }

    /// 0...1 on each axis, y down: where the content sits within the free space.
    var unit: CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: 0, y: 0)
        case .top: return CGPoint(x: 0.5, y: 0)
        case .topRight: return CGPoint(x: 1, y: 0)
        case .left: return CGPoint(x: 0, y: 0.5)
        case .center: return CGPoint(x: 0.5, y: 0.5)
        case .right: return CGPoint(x: 1, y: 0.5)
        case .bottomLeft: return CGPoint(x: 0, y: 1)
        case .bottom: return CGPoint(x: 0.5, y: 1)
        case .bottomRight: return CGPoint(x: 1, y: 1)
        }
    }
}

struct BackgroundStyle: Codable, Equatable {
    var fill: BackgroundFill = .gradient(0)
    /// Space around the content, in points.
    var padding: Double = 64
    /// Corner radius of the content, in points.
    var cornerRadius: Double = 10
    /// Shadow under the content, 0 (none) to 1 (strong).
    var shadow: Double = 0.5
    var aspect: CanvasAspect = .auto
    var alignment: CanvasAlignment = .center

    /// What window captures use, from the Screenshots settings.
    static var windowCapture: BackgroundStyle {
        var style = BackgroundStyle()
        style.cornerRadius = 0  // the window's own rounded corners come with its alpha
        style.shadow = Prefs.windowShadow ? 0.6 : 0
        switch Prefs.windowBackground {
        case .transparent:
            style.fill = .none
            style.padding = Prefs.windowShadow ? 40 : 0
        case .wallpaper:
            style.fill = .wallpaper
            style.padding = Prefs.windowPadding
        case .color:
            style.fill = .solid(RGBA(hex: Prefs.windowBackgroundColor))
            style.padding = Prefs.windowPadding
        case .gradient:
            style.fill = .gradient(Prefs.windowGradient)
            style.padding = Prefs.windowPadding
        }
        return style
    }
}

struct BackgroundLayout {
    /// Whole canvas, in points.
    var canvas: CGSize
    /// Where the content goes, in points, origin top-left.
    var content: CGRect
}

enum BackgroundRenderer {
    static func layout(contentSize: CGSize, style: BackgroundStyle) -> BackgroundLayout {
        let pad = CGFloat(max(0, style.padding))
        var canvas = CGSize(width: contentSize.width + pad * 2, height: contentSize.height + pad * 2)
        if let ratio = style.aspect.ratio {
            if canvas.width / canvas.height < ratio {
                canvas.width = canvas.height * ratio
            } else {
                canvas.height = canvas.width / ratio
            }
        }
        let freeX = canvas.width - contentSize.width - pad * 2
        let freeY = canvas.height - contentSize.height - pad * 2
        let unit = style.alignment.unit
        let origin = CGPoint(x: pad + freeX * unit.x, y: pad + freeY * unit.y)
        return BackgroundLayout(canvas: canvas, content: CGRect(origin: origin, size: contentSize))
    }

    /// Puts `image` (at `scale` pixels per point) on the background. The result has the same scale.
    static func render(_ image: CGImage, scale: CGFloat, style: BackgroundStyle, wallpaper: CGImage? = nil) -> CGImage? {
        let contentSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let layout = layout(contentSize: contentSize, style: style)
        let width = Int((layout.canvas.width * scale).rounded())
        let height = Int((layout.canvas.height * scale).rounded())
        guard let context = CGImage.makeContext(width: width, height: height, colorSpace: image.colorSpace) else { return nil }
        context.interpolationQuality = .high
        context.flipToTopLeft(height: CGFloat(height))
        context.scaleBy(x: scale, y: scale)
        drawFill(style.fill, in: CGRect(origin: .zero, size: layout.canvas), context: context, wallpaper: wallpaper)
        drawContent(in: context, layout: layout, style: style, scale: scale) { ctx, rect in
            ctx.drawFlipped(image, in: rect)
        }
        return context.makeImage()
    }

    /// Draws content with the style's corners and shadow. `context` must have a top-left origin in
    /// points; `scale` is its pixels per point (shadows are set in pixels).
    static func drawContent(
        in context: CGContext, layout: BackgroundLayout, style: BackgroundStyle, scale: CGFloat,
        draw: (CGContext, CGRect) -> Void
    ) {
        let rect = layout.content
        let radius = min(CGFloat(style.cornerRadius), rect.width / 2, rect.height / 2)
        context.saveGState()
        if style.shadow > 0 {
            let strength = CGFloat(min(max(style.shadow, 0), 1))
            // Shadow offsets live in device space, where y points up: negative moves it down.
            context.setShadow(
                offset: CGSize(width: 0, height: -14 * strength * scale),
                blur: 44 * strength * scale,
                color: CGColor(gray: 0, alpha: 0.18 + 0.4 * strength)
            )
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if radius > 0 {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
        }
        draw(context, rect)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static var imageCache: [String: CGImage] = [:]

    /// Fills `rect` (top-left origin context) with a background.
    static func drawFill(_ fill: BackgroundFill, in rect: CGRect, context: CGContext, wallpaper: CGImage?) {
        switch fill {
        case .none:
            break
        case .solid(let color):
            context.setFillColor(color.cgColor)
            context.fill(rect)
        case .gradient(let id):
            drawGradient(GradientPresets.preset(id), in: rect, context: context)
        case .wallpaper:
            if let wallpaper {
                drawAspectFill(wallpaper, in: rect, context: context)
            } else {
                drawGradient(GradientPresets.preset(0), in: rect, context: context)
            }
        case .image(let path):
            var image = imageCache[path]
            if image == nil, let loaded = CGImage.load(from: URL(fileURLWithPath: path))?.image {
                imageCache[path] = loaded
                image = loaded
            }
            if let image {
                drawAspectFill(image, in: rect, context: context)
            } else {
                drawGradient(GradientPresets.preset(0), in: rect, context: context)
            }
        }
    }

    static func drawGradient(_ preset: GradientPreset, in rect: CGRect, context: CGContext) {
        let radians = preset.angle * .pi / 180
        let direction = CGPoint(x: cos(radians), y: sin(radians))
        let length = abs(rect.width * direction.x) + abs(rect.height * direction.y)
        let center = rect.center
        let start = CGPoint(x: center.x - direction.x * length / 2, y: center.y - direction.y * length / 2)
        let end = CGPoint(x: center.x + direction.x * length / 2, y: center.y + direction.y * length / 2)
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(preset.cgGradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    static func drawAspectFill(_ image: CGImage, in rect: CGRect, context: CGContext) {
        let size = CGSize(width: image.width, height: image.height)
        let factor = max(rect.width / size.width, rect.height / size.height)
        let drawn = CGSize(width: size.width * factor, height: size.height * factor)
        let target = CGRect(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2, width: drawn.width, height: drawn.height)
        context.saveGState()
        context.clip(to: rect)
        context.drawFlipped(image, in: target)
        context.restoreGState()
    }
}

extension CGContext {
    /// Makes user space y-down with the origin at the top-left of a bitmap of `height` pixels.
    func flipToTopLeft(height: CGFloat) {
        translateBy(x: 0, y: height)
        scaleBy(x: 1, y: -1)
    }

    /// Draws an image upright in a context whose user space is y-down.
    func drawFlipped(_ image: CGImage, in rect: CGRect) {
        saveGState()
        translateBy(x: rect.minX, y: rect.maxY)
        scaleBy(x: 1, y: -1)
        draw(image, in: CGRect(origin: .zero, size: rect.size))
        restoreGState()
    }
}
