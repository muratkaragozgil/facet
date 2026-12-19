import AppKit

/// The seven text styles: fonts, colors, padding, measuring and drawing. The inline editor uses
/// the same attributes (scaled by the zoom), so text looks the same while it is typed.
enum AnnotateTextLayout {
    // MARK: Style pieces

    static func font(_ style: AnnotateObject.TextStyle, size: CGFloat) -> NSFont {
        let size = max(1, size)
        switch style {
        case .plain, .pill, .marker: return .systemFont(ofSize: size, weight: .semibold)
        case .bold: return .systemFont(ofSize: size, weight: .heavy)
        case .outlined, .shadowed: return .systemFont(ofSize: size, weight: .bold)
        case .label: return .monospacedSystemFont(ofSize: size, weight: .semibold)
        }
    }

    /// Padding between the box and the text, per side (width = left/right, height = top/bottom).
    static func insets(_ style: AnnotateObject.TextStyle, size: CGFloat) -> CGSize {
        switch style {
        case .plain, .bold, .shadowed: return CGSize(width: 1, height: 0)
        case .outlined: return CGSize(width: size * 0.08 + 1, height: size * 0.08)
        case .pill: return CGSize(width: size * 0.55, height: size * 0.22)
        case .marker: return CGSize(width: size * 0.22, height: size * 0.04)
        case .label: return CGSize(width: size * 0.42, height: size * 0.2)
        }
    }

    /// Relative luminance of a color (0 dark … 1 light).
    static func luminance(_ c: RGBA) -> CGFloat {
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return CGFloat(0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b))
    }

    /// Black or white, whichever reads better on `c`.
    static func contrast(on c: RGBA) -> RGBA {
        luminance(c) > 0.45 ? RGBA(r: 0.07, g: 0.07, b: 0.08) : .white
    }

    static func textColor(_ object: AnnotateObject) -> RGBA {
        switch object.textStyle {
        case .plain, .bold, .outlined, .shadowed, .label: return object.color
        case .pill, .marker: return contrast(on: object.color)
        }
    }

    static func outlineColor(_ object: AnnotateObject) -> RGBA {
        luminance(object.color) > 0.6 ? RGBA(r: 0.05, g: 0.05, b: 0.06) : .white
    }

    static func labelBackground(_ object: AnnotateObject) -> RGBA {
        luminance(object.color) > 0.6 ? RGBA(r: 0.11, g: 0.11, b: 0.12) : RGBA(r: 1, g: 1, b: 1, a: 0.96)
    }

    /// Font, color and paragraph attributes at `scale` (1 for the document, the zoom for the editor).
    static func attributes(_ object: AnnotateObject, scale: CGFloat = 1) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        return [
            .font: font(object.textStyle, size: object.fontSize * scale),
            .foregroundColor: textColor(object).nsColor,
            .paragraphStyle: paragraph,
        ]
    }

    // MARK: Measuring

    /// The size the text itself takes.
    static func textSize(_ object: AnnotateObject) -> CGSize {
        var string = object.text.isEmpty ? "M" : object.text
        if string.hasSuffix("\n") { string += " " }
        let attributed = NSAttributedString(string: string, attributes: attributes(object))
        let maxWidth = object.textWidth ?? 100_000
        let bounds = attributed.boundingRect(
            with: CGSize(width: maxWidth, height: 1_000_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let width = object.textWidth ?? (bounds.width.rounded(.up) + 2)
        let lineHeight = font(object.textStyle, size: object.fontSize).boundingRectForFont.height
        return CGSize(width: max(width, object.fontSize * 0.5), height: max(bounds.height.rounded(.up), min(lineHeight, object.fontSize * 1.3)))
    }

    /// The whole box: text plus the style's padding.
    static func boxSize(for object: AnnotateObject) -> CGSize {
        let text = textSize(object)
        let insets = insets(object.textStyle, size: object.fontSize)
        return CGSize(width: text.width + insets.width * 2, height: text.height + insets.height * 2)
    }

    /// Where the text sits inside the box, in document space.
    static func textFrame(_ object: AnnotateObject) -> CGRect {
        let insets = insets(object.textStyle, size: object.fontSize)
        let box = object.rect.standardized
        return CGRect(x: box.minX + insets.width, y: box.minY + insets.height,
                      width: max(1, box.width - insets.width * 2), height: max(1, box.height - insets.height * 2))
    }

    // MARK: Drawing

    /// Draws a text object. `hideGlyphs` keeps the decoration but leaves the letters to the editor.
    static func draw(_ object: AnnotateObject, in ctx: CGContext, hideGlyphs: Bool) {
        let box = object.rect.standardized
        let size = object.fontSize
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch object.textStyle {
        case .pill:
            ctx.setFillColor(object.color.cgColor)
            ctx.addPath(AnnotateGeometry.roundedPath(box, radius: min(box.height / 2, size * 0.9)))
            ctx.fillPath()
        case .marker:
            ctx.setFillColor(object.color.withAlpha(object.color.a * 0.82).cgColor)
            ctx.addPath(AnnotateGeometry.roundedPath(box, radius: size * 0.16))
            ctx.fillPath()
        case .label:
            let border = max(1, size * 0.07)
            let path = AnnotateGeometry.roundedPath(box.insetBy(dx: border / 2, dy: border / 2), radius: size * 0.24)
            ctx.setFillColor(labelBackground(object).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(object.color.cgColor)
            ctx.setLineWidth(border)
            ctx.addPath(path)
            ctx.strokePath()
        default:
            break
        }
        guard !hideGlyphs, !object.text.isEmpty else { return }

        let frame = textFrame(object)
        let drawRect = CGRect(x: frame.minX, y: frame.minY, width: (object.textWidth ?? frame.width) + 0.5, height: frame.height + size)
        let fill = NSAttributedString(string: object.text, attributes: attributes(object))
        withAppKitContext(ctx) {
            switch object.textStyle {
            case .outlined:
                var outline = attributes(object)
                outline[.strokeColor] = outlineColor(object).nsColor
                outline[.strokeWidth] = 16.0  // percent of the font size, stroke only
                ctx.setLineJoin(.round)
                NSAttributedString(string: object.text, attributes: outline)
                    .draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
                fill.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            case .shadowed:
                let ppp = AnnotateRenderer.pixelScale(of: ctx)
                ctx.setShadow(
                    offset: CGSize(width: 0, height: -size * 0.06 * ppp),
                    blur: size * 0.24 * ppp,
                    color: CGColor(gray: 0, alpha: 0.65)
                )
                fill.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            default:
                fill.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
    }

    /// Runs `body` with an AppKit graphics context on `ctx` (whose user space is y-down).
    static func withAppKitContext(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }
}
