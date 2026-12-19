// Draws Facet's app icon and writes an AppIcon.appiconset (plus docs/icon.png).
//
// The mark is an isometric cube in violets with dark outlines, framed by four capture brackets.
// One facet of the cube has been lifted out, the way a capture lifts a piece of the screen,
// leaving a dashed selection outline where it was. Core Graphics only: no image files, no SF
// Symbols (their licence does not allow them in app icons), no third-party tools.
//
//   swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset docs/icon.png
import AppKit

let arguments = CommandLine.arguments
let output = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "AppIcon.appiconset")
let preview = arguments.count > 2 ? URL(fileURLWithPath: arguments[2]) : nil
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha
    )
}

func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: stops.map { color($0.0, $0.1) } as CFArray,
        locations: stops.map(\.2)
    )!
}

func polygon(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points)
    path.closeSubpath()
    return path
}

// Palette.
let topFace: UInt32 = 0xC4B5FD
let leftFace: UInt32 = 0x7C3AED
let rightFace: UInt32 = 0xA855F7
let ink: UInt32 = 0x0D0D0F

/// Draws on a 1024-unit canvas with y pointing up. The background is full-bleed: macOS masks app
/// icons to its own rounded shape.
func draw(in context: CGContext) {
    // Near-black, a little violet, with a glow behind the cube.
    context.drawLinearGradient(
        gradient([(0x221640, 1, 0), (0x120D20, 1, 0.55), (0x09080D, 1, 1)]),
        start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: []
    )
    context.drawRadialGradient(
        gradient([(0x7C3AED, 0.42, 0), (0x7C3AED, 0.12, 0.55), (0x7C3AED, 0, 1)]),
        startCenter: CGPoint(x: 500, y: 520), startRadius: 0,
        endCenter: CGPoint(x: 500, y: 520), endRadius: 470, options: []
    )

    // Capture brackets.
    let inset: CGFloat = 168
    let arm: CGFloat = 128
    let lo = inset, hi = 1024 - inset
    let brackets = CGMutablePath()
    brackets.move(to: CGPoint(x: lo, y: hi - arm)); brackets.addLine(to: CGPoint(x: lo, y: hi)); brackets.addLine(to: CGPoint(x: lo + arm, y: hi))
    brackets.move(to: CGPoint(x: hi - arm, y: hi)); brackets.addLine(to: CGPoint(x: hi, y: hi)); brackets.addLine(to: CGPoint(x: hi, y: hi - arm))
    brackets.move(to: CGPoint(x: hi, y: lo + arm)); brackets.addLine(to: CGPoint(x: hi, y: lo)); brackets.addLine(to: CGPoint(x: hi - arm, y: lo))
    brackets.move(to: CGPoint(x: lo + arm, y: lo)); brackets.addLine(to: CGPoint(x: lo, y: lo)); brackets.addLine(to: CGPoint(x: lo, y: lo + arm))
    context.saveGState()
    context.setShadow(offset: .zero, blur: 28, color: color(0xA78BFA, 0.55))
    context.addPath(brackets)
    context.setLineWidth(40)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(color(0xF5F3FF))
    context.strokePath()
    context.restoreGState()

    // The cube (y up): center, radius to each corner.
    let c = CGPoint(x: 474, y: 512)
    let r: CGFloat = 214
    let dx = r * 0.8660254
    let top = CGPoint(x: c.x, y: c.y + r)
    let upperRight = CGPoint(x: c.x + dx, y: c.y + r / 2)
    let lowerRight = CGPoint(x: c.x + dx, y: c.y - r / 2)
    let bottom = CGPoint(x: c.x, y: c.y - r)
    let lowerLeft = CGPoint(x: c.x - dx, y: c.y - r / 2)
    let upperLeft = CGPoint(x: c.x - dx, y: c.y + r / 2)

    let topPath = polygon([top, upperRight, c, upperLeft])
    let leftPath = polygon([upperLeft, c, bottom, lowerLeft])
    let rightPoints = [c, upperRight, lowerRight, bottom]
    let rightPath = polygon(rightPoints)

    // Soft shadow of the whole cube on the background.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -22), blur: 50, color: color(0x000000, 0.6))
    context.addPath(topPath)
    context.addPath(leftPath)
    context.setFillColor(color(ink))
    context.fillPath()
    context.restoreGState()

    let outline: CGFloat = 16
    func face(_ path: CGPath, _ fill: UInt32, highlight: UInt32? = nil) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        if let highlight {
            let box = path.boundingBox
            context.drawLinearGradient(
                gradient([(highlight, 1, 0), (fill, 1, 1)]),
                start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [.drawsAfterEndLocation]
            )
        } else {
            context.setFillColor(color(fill))
            context.fill(path.boundingBox)
        }
        context.restoreGState()
        context.addPath(path)
        context.setLineWidth(outline)
        context.setLineJoin(.round)
        context.setStrokeColor(color(ink))
        context.strokePath()
    }

    face(topPath, topFace, highlight: 0xDDD6FE)
    face(leftPath, leftFace, highlight: 0x8B5CF6)

    // Where the right facet was: a dashed selection outline over a dark hollow.
    context.addPath(rightPath)
    context.setFillColor(color(0x1A1030))
    context.fillPath()
    context.saveGState()
    context.addPath(rightPath.copy(dashingWithPhase: 0, lengths: [30, 20], transform: .identity))
    context.setLineWidth(9)
    context.setStrokeColor(color(0xC4B5FD, 0.85))
    context.strokePath()
    context.restoreGState()

    // The lifted facet: moved out along its own normal, slightly larger, with a shadow.
    let lift = CGPoint(x: 70 * 0.8660254, y: -70 * 0.5)
    var transform = CGAffineTransform.identity
        .translatedBy(x: lift.x, y: lift.y)
        .translatedBy(x: c.x + dx / 2, y: c.y)
        .scaledBy(x: 1.04, y: 1.04)
        .translatedBy(x: -(c.x + dx / 2), y: -c.y)
    let lifted = rightPath.copy(using: &transform)!
    context.saveGState()
    context.setShadow(offset: CGSize(width: 10, height: -26), blur: 40, color: color(0x000000, 0.65))
    context.addPath(lifted)
    context.setFillColor(color(rightFace))
    context.fillPath()
    context.restoreGState()
    face(lifted, rightFace, highlight: 0xC084FC)
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    context.interpolationQuality = .high
    context.setShouldAntialias(true)
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(in: context)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(points: Int, scale: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
var images: [[String: String]] = []
for (points, scale) in sizes {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try render(pixels: points * scale).write(to: output.appending(path: name))
    images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appending(path: "Contents.json"))
if let preview {
    try FileManager.default.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: true)
    try render(pixels: 1024).write(to: preview)
}
print("wrote \(sizes.count) icons to \(output.path)")
