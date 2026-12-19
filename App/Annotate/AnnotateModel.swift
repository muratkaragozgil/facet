import AppKit

// The Annotate document: a screenshot plus the annotations drawn on it. Everything is a value type
// so undo can snapshot the whole document and views can compare states cheaply.
//
// Coordinates are points with the origin at the top-left and y pointing down ("document space").
// The screenshot (`base`) always sits at the origin; `canvasRect` is the part that is exported (it
// shrinks with Crop and grows past the image with Crop or Combine).

// MARK: - Images

/// An image a document draws: the screenshot itself, or one added with Combine. Immutable; two
/// assets are equal when they have the same id (every new bitmap gets a new id).
struct AnnotateImageAsset: Equatable {
    let id: UUID
    let image: CGImage
    /// Pixels per point.
    let scale: CGFloat

    init(image: CGImage, scale: CGFloat, id: UUID = UUID()) {
        self.id = id
        self.image = image
        self.scale = scale > 0 ? scale : 1
    }

    var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }
    var pointSize: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }

    static func == (lhs: AnnotateImageAsset, rhs: AnnotateImageAsset) -> Bool { lhs.id == rhs.id }
}

// MARK: - Objects

/// One annotation. A flat value with the fields every kind may use, so restyling a selection of
/// mixed kinds stays simple.
struct AnnotateObject: Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case arrow, line, rectangle, filledRectangle, ellipse, text, pencil, highlighter, counter
        case blur, pixelate, spotlight, image
    }

    enum ArrowHead: String, Codable, CaseIterable {
        case filled, open, double
    }

    enum TextStyle: String, Codable, CaseIterable {
        case plain, bold, pill, outlined, shadowed, marker, label
    }

    enum SpotlightShape: String, Codable, CaseIterable {
        case rectangle, ellipse
    }

    var id = UUID()
    var kind: Kind
    /// Box of rectangles, ellipses, effects, images and text (origin = top-left of the text box,
    /// size measured from the text); a counter's circle.
    var rect: CGRect = .zero
    /// Lines and arrows: [start, end]. Pencil and highlighter: the stroke.
    var points: [CGPoint] = []
    /// Quadratic curve control point of a bent line or arrow.
    var control: CGPoint?
    var color = RGBA(r: 1, g: 0.231, b: 0.188)
    /// Stroke width in points (the band height for the highlighter).
    var lineWidth: CGFloat = 4
    var arrowHead: ArrowHead = .filled
    var cornerRadius: CGFloat = 0
    var text = ""
    var textStyle: TextStyle = .plain
    /// Text size; a counter's diameter.
    var fontSize: CGFloat = 24
    /// Wrapping width of a text box, nil to size it to the text.
    var textWidth: CGFloat?
    /// Blur radius or pixel block size in points; spotlight dimming 0...1.
    var amount: CGFloat = 12
    var spotlightShape: SpotlightShape = .rectangle
    /// Highlighter drawn straight or snapped to a text line (square ends).
    var straight = false
    /// Image objects: key into `AnnotateDocument.images`.
    var imageID: UUID?

    init(kind: Kind) {
        self.kind = kind
    }
}

extension AnnotateObject.Kind {
    var title: String {
        switch self {
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .rectangle: return "Rectangle"
        case .filledRectangle: return "Filled Rectangle"
        case .ellipse: return "Ellipse"
        case .text: return "Text"
        case .pencil: return "Drawing"
        case .highlighter: return "Highlight"
        case .counter: return "Counter"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        case .spotlight: return "Spotlight"
        case .image: return "Image"
        }
    }

    /// Edited with eight handles around `rect`.
    var isBoxLike: Bool {
        switch self {
        case .rectangle, .filledRectangle, .ellipse, .blur, .pixelate, .spotlight, .image: return true
        default: return false
        }
    }

    /// Two endpoints and an optional curve.
    var isLinear: Bool { self == .arrow || self == .line }

    /// Freehand strokes.
    var isStroke: Bool { self == .pencil || self == .highlighter }

    var usesColor: Bool {
        switch self {
        case .blur, .pixelate, .spotlight, .image: return false
        default: return true
        }
    }

    var usesLineWidth: Bool {
        switch self {
        case .arrow, .line, .rectangle, .ellipse, .pencil, .highlighter: return true
        default: return false
        }
    }

    /// Needs the pixels under it to draw (blur, pixelate, the highlighter's multiply blend).
    var readsBeneath: Bool { self == .blur || self == .pixelate || self == .highlighter }

    /// Hit anywhere inside, not only on the outline, while a drawing tool is active.
    var isSolidForDrawingTools: Bool {
        switch self {
        case .text, .counter: return true
        default: return false
        }
    }
}

extension AnnotateObject: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, rect, points, control, color, lineWidth, arrowHead, cornerRadius, text, textStyle
        case fontSize, textWidth, amount, spotlightShape, straight, imageID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        rect = try c.decodeIfPresent(CGRect.self, forKey: .rect) ?? .zero
        points = try c.decodeIfPresent([CGPoint].self, forKey: .points) ?? []
        control = try c.decodeIfPresent(CGPoint.self, forKey: .control)
        color = try c.decodeIfPresent(RGBA.self, forKey: .color) ?? color
        lineWidth = try c.decodeIfPresent(CGFloat.self, forKey: .lineWidth) ?? lineWidth
        arrowHead = try c.decodeIfPresent(ArrowHead.self, forKey: .arrowHead) ?? .filled
        cornerRadius = try c.decodeIfPresent(CGFloat.self, forKey: .cornerRadius) ?? 0
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        textStyle = try c.decodeIfPresent(TextStyle.self, forKey: .textStyle) ?? .plain
        fontSize = try c.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? fontSize
        textWidth = try c.decodeIfPresent(CGFloat.self, forKey: .textWidth)
        amount = try c.decodeIfPresent(CGFloat.self, forKey: .amount) ?? amount
        spotlightShape = try c.decodeIfPresent(SpotlightShape.self, forKey: .spotlightShape) ?? .rectangle
        straight = try c.decodeIfPresent(Bool.self, forKey: .straight) ?? false
        imageID = try c.decodeIfPresent(UUID.self, forKey: .imageID)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(rect, forKey: .rect)
        try c.encode(points, forKey: .points)
        try c.encodeIfPresent(control, forKey: .control)
        try c.encode(color, forKey: .color)
        try c.encode(lineWidth, forKey: .lineWidth)
        try c.encode(arrowHead, forKey: .arrowHead)
        try c.encode(cornerRadius, forKey: .cornerRadius)
        try c.encode(text, forKey: .text)
        try c.encode(textStyle, forKey: .textStyle)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encodeIfPresent(textWidth, forKey: .textWidth)
        try c.encode(amount, forKey: .amount)
        try c.encode(spotlightShape, forKey: .spotlightShape)
        try c.encode(straight, forKey: .straight)
        try c.encodeIfPresent(imageID, forKey: .imageID)
    }
}

extension AnnotateObject {
    /// Moves every point of the geometry.
    mutating func offset(by delta: CGPoint) {
        rect.origin = rect.origin + delta
        points = points.map { $0 + delta }
        control = control.map { $0 + delta }
    }

    /// Recomputes a text box or counter circle after its text, font, style or size changed.
    mutating func normalize() {
        switch kind {
        case .text:
            rect.size = AnnotateTextLayout.boxSize(for: self)
        case .counter:
            let center = rect.center
            let diameter = max(12, fontSize)
            rect = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        default:
            break
        }
    }
}

// MARK: - Background

/// The background behind the exported image (the Background tool).
struct AnnotateBackground: Codable, Equatable {
    var style = BackgroundStyle()
    /// Trims a uniform margin around the screenshot so the padding alone sets the spacing.
    var autoBalance = false
}

// MARK: - Document

/// Everything one editor window works on.
struct AnnotateDocument: Equatable {
    var base: AnnotateImageAsset
    /// Export pixels per point.
    var scale: CGFloat
    /// The exported part of document space.
    var canvasRect: CGRect
    /// Fills canvas area outside the screenshot (the image's edge color).
    var canvasFill: RGBA
    /// Bottom to top.
    var objects: [AnnotateObject] = []
    /// Bitmaps of image objects.
    var images: [UUID: AnnotateImageAsset] = [:]
    /// nil when the background tool is off.
    var background: AnnotateBackground?

    init(image: CGImage, scale: CGFloat, canvasFill: RGBA? = nil) {
        let asset = AnnotateImageAsset(image: image, scale: scale)
        base = asset
        self.scale = asset.scale
        canvasRect = CGRect(origin: .zero, size: asset.pointSize)
        self.canvasFill = canvasFill ?? AnnotateImageAnalysis.edgeColor(of: image)
    }

    init(base: AnnotateImageAsset, scale: CGFloat, canvasRect: CGRect, canvasFill: RGBA, objects: [AnnotateObject],
         images: [UUID: AnnotateImageAsset], background: AnnotateBackground?) {
        self.base = base
        self.scale = scale
        self.canvasRect = canvasRect
        self.canvasFill = canvasFill
        self.objects = objects
        self.images = images
        self.background = background
    }

    /// Where the screenshot sits.
    var baseRect: CGRect { CGRect(origin: .zero, size: base.pointSize) }

    /// Size of the exported canvas (without background) in pixels.
    var canvasPixelSize: CGSize {
        CGSize(width: (canvasRect.width * scale).rounded(), height: (canvasRect.height * scale).rounded())
    }

    func index(of id: UUID) -> Int? { objects.firstIndex { $0.id == id } }

    func object(_ id: UUID) -> AnnotateObject? { objects.first { $0.id == id } }

    mutating func update(_ id: UUID, _ change: (inout AnnotateObject) -> Void) {
        guard let index = index(of: id) else { return }
        change(&objects[index])
    }

    /// Counters are numbered by their order, bottom to top.
    var counterNumbers: [UUID: Int] {
        var numbers: [UUID: Int] = [:]
        var next = 1
        for object in objects where object.kind == .counter {
            numbers[object.id] = next
            next += 1
        }
        return numbers
    }

    /// The dimming of all spotlights is drawn once, at the position of the lowest spotlight.
    var firstSpotlightIndex: Int? { objects.firstIndex { $0.kind == .spotlight } }

    /// Rounds a rect outward to whole export pixels.
    func pixelAligned(_ rect: CGRect) -> CGRect {
        let s = scale
        let minX = (rect.minX * s).rounded(.down) / s
        let minY = (rect.minY * s).rounded(.down) / s
        let maxX = (rect.maxX * s).rounded(.up) / s
        let maxY = (rect.maxY * s).rounded(.up) / s
        return CGRect(x: minX, y: minY, width: max(1 / s, maxX - minX), height: max(1 / s, maxY - minY))
    }

    /// Rounds a rect to the nearest whole export pixels.
    func pixelRounded(_ rect: CGRect) -> CGRect {
        let s = scale
        let minX = (rect.minX * s).rounded() / s
        let minY = (rect.minY * s).rounded() / s
        let maxX = (rect.maxX * s).rounded() / s
        let maxY = (rect.maxY * s).rounded() / s
        return CGRect(x: minX, y: minY, width: max(1 / s, maxX - minX), height: max(1 / s, maxY - minY))
    }

    /// Grows the canvas so it contains every image object (Combine).
    mutating func growCanvasForImages() {
        var rect = canvasRect
        for object in objects where object.kind == .image {
            rect = rect.union(object.rect)
        }
        if rect != canvasRect { canvasRect = pixelAligned(rect) }
    }

    /// Drops bitmaps no image object uses any more.
    mutating func pruneImages() {
        let used = Set(objects.compactMap(\.imageID))
        images = images.filter { used.contains($0.key) }
    }

    /// Every part of document space that has content: the screenshot, the canvas and all objects.
    var contentExtent: CGRect {
        var rect = baseRect.union(canvasRect)
        for object in objects {
            rect = rect.union(AnnotateGeometry.bounds(of: object))
        }
        return rect
    }
}

// MARK: - Tools

enum AnnotateTool: String, CaseIterable {
    case select, arrow, line, rectangle, filledRectangle, ellipse, text, pencil, highlighter, counter
    case blur, pixelate, spotlight, crop

    var title: String {
        switch self {
        case .select: return "Select"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .rectangle: return "Rectangle"
        case .filledRectangle: return "Filled Rectangle"
        case .ellipse: return "Ellipse"
        case .text: return "Text"
        case .pencil: return "Pencil"
        case .highlighter: return "Highlighter"
        case .counter: return "Counter"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        case .spotlight: return "Spotlight"
        case .crop: return "Crop"
        }
    }

    /// Longer tooltip text.
    var help: String {
        switch self {
        case .select: return "Select and move annotations"
        case .arrow: return "Arrow — Shift snaps to 45°"
        case .line: return "Line — Shift snaps to 45°"
        case .rectangle: return "Rectangle — Shift draws a square"
        case .filledRectangle: return "Filled rectangle — also for blacking out"
        case .ellipse: return "Ellipse — Shift draws a circle"
        case .text: return "Text"
        case .pencil: return "Pencil"
        case .highlighter: return "Highlighter — snaps to text lines, Shift draws straight"
        case .counter: return "Numbered counter"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate (secure)"
        case .spotlight: return "Spotlight — dims everything else"
        case .crop: return "Crop — Return applies, Esc cancels"
        }
    }

    var symbolNames: [String] {
        switch self {
        case .select: return ["cursorarrow"]
        case .arrow: return ["arrow.up.right"]
        case .line: return ["line.diagonal"]
        case .rectangle: return ["rectangle"]
        case .filledRectangle: return ["rectangle.fill"]
        case .ellipse: return ["circle"]
        case .text: return ["textformat"]
        case .pencil: return ["pencil.tip", "pencil"]
        case .highlighter: return ["highlighter", "paintbrush.pointed"]
        case .counter: return ["1.circle"]
        case .blur: return ["drop.halffull", "drop"]
        case .pixelate: return ["checkerboard.rectangle", "square.grid.3x3"]
        case .spotlight: return ["flashlight.on.fill", "light.max"]
        case .crop: return ["crop"]
        }
    }

    /// Single-letter shortcut while the canvas has focus.
    var shortcut: String {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .line: return "l"
        case .rectangle: return "r"
        case .filledRectangle: return "f"
        case .ellipse: return "o"
        case .text: return "t"
        case .pencil: return "p"
        case .highlighter: return "h"
        case .counter: return "n"
        case .blur: return "b"
        case .pixelate: return "x"
        case .spotlight: return "s"
        case .crop: return "c"
        }
    }

    /// What the tool draws.
    var objectKind: AnnotateObject.Kind? {
        switch self {
        case .select, .crop: return nil
        case .arrow: return .arrow
        case .line: return .line
        case .rectangle: return .rectangle
        case .filledRectangle: return .filledRectangle
        case .ellipse: return .ellipse
        case .text: return .text
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .counter: return .counter
        case .blur: return .blur
        case .pixelate: return .pixelate
        case .spotlight: return .spotlight
        }
    }

    static func forShortcut(_ key: String) -> AnnotateTool? {
        allCases.first { $0.shortcut == key }
    }
}

/// The four arrow styles offered in the style bar.
enum AnnotateArrowStyle: String, CaseIterable {
    case straight, open, double, curved

    var title: String {
        switch self {
        case .straight: return "Arrow"
        case .open: return "Open head"
        case .double: return "Double-headed"
        case .curved: return "Curved"
        }
    }

    var symbolNames: [String] {
        switch self {
        case .straight: return ["arrow.up.right"]
        case .open: return ["chevron.right", "arrow.right"]
        case .double: return ["arrow.left.and.right", "arrow.left.arrow.right"]
        case .curved: return ["arrow.turn.up.right", "arrow.uturn.right"]
        }
    }

    var head: AnnotateObject.ArrowHead {
        switch self {
        case .straight, .curved: return .filled
        case .open: return .open
        case .double: return .double
        }
    }

    static func of(_ object: AnnotateObject) -> AnnotateArrowStyle {
        if object.control != nil && object.arrowHead == .filled { return .curved }
        switch object.arrowHead {
        case .filled: return .straight
        case .open: return .open
        case .double: return .double
        }
    }
}

/// Aspect ratios offered by the crop tool.
enum AnnotateCropAspect: String, CaseIterable {
    case free, original, square, r4x3, r3x2, r16x9, r9x16, r5x4

    var title: String {
        switch self {
        case .free: return "Free"
        case .original: return "Original"
        case .square: return "1:1"
        case .r4x3: return "4:3"
        case .r3x2: return "3:2"
        case .r16x9: return "16:9"
        case .r9x16: return "9:16"
        case .r5x4: return "5:4"
        }
    }

    /// Width divided by height, nil for free.
    func ratio(original: CGSize) -> CGFloat? {
        switch self {
        case .free: return nil
        case .original: return original.height > 0 ? original.width / original.height : nil
        case .square: return 1
        case .r4x3: return 4.0 / 3.0
        case .r3x2: return 3.0 / 2.0
        case .r16x9: return 16.0 / 9.0
        case .r9x16: return 9.0 / 16.0
        case .r5x4: return 5.0 / 4.0
        }
    }
}

extension AnnotateObject.TextStyle {
    var title: String {
        switch self {
        case .plain: return "Plain"
        case .bold: return "Bold"
        case .pill: return "Pill"
        case .outlined: return "Outlined"
        case .shadowed: return "Shadow"
        case .marker: return "Marker"
        case .label: return "Code Label"
        }
    }
}

// MARK: - Tool settings

/// The style new annotations get, remembered between sessions. Color and line width live in
/// `Prefs`; the rest in Annotate's own `annotate.*` defaults.
struct AnnotateToolSettings: Equatable {
    var color: RGBA
    var highlighterColor: RGBA
    var lineWidth: CGFloat
    var highlighterWidth: CGFloat
    var arrowStyle: AnnotateArrowStyle
    var cornerRadius: CGFloat
    var textStyle: AnnotateObject.TextStyle
    var fontSize: CGFloat
    var counterSize: CGFloat
    var blurAmount: CGFloat
    var pixelSize: CGFloat
    var spotlightShape: AnnotateObject.SpotlightShape
    var spotlightDim: CGFloat
    var cropAspect: AnnotateCropAspect

    private enum Key {
        static let highlighterColor = "annotate.highlighterColor"
        static let highlighterWidth = "annotate.highlighterWidth"
        static let arrowStyle = "annotate.arrowStyle"
        static let cornerRadius = "annotate.cornerRadius"
        static let textStyle = "annotate.textStyle"
        static let fontSize = "annotate.fontSize"
        static let counterSize = "annotate.counterSize"
        static let blurAmount = "annotate.blurAmount"
        static let pixelSize = "annotate.pixelSize"
        static let spotlightShape = "annotate.spotlightShape"
        static let spotlightDim = "annotate.spotlightDim"
        static let cropAspect = "annotate.cropAspect"
    }

    static func load() -> AnnotateToolSettings {
        let d = UserDefaults.standard
        func number(_ key: String, _ fallback: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
            guard d.object(forKey: key) != nil else { return fallback }
            return min(max(CGFloat(d.double(forKey: key)), range.lowerBound), range.upperBound)
        }
        func value<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            T(rawValue: d.string(forKey: key) ?? "") ?? fallback
        }
        return AnnotateToolSettings(
            color: RGBA(Prefs.annotateColor),
            highlighterColor: RGBA(hex: d.string(forKey: Key.highlighterColor) ?? "#FFCC00"),
            lineWidth: CGFloat(Prefs.annotateLineWidth),
            highlighterWidth: number(Key.highlighterWidth, 18, 4...80),
            arrowStyle: value(Key.arrowStyle, AnnotateArrowStyle.straight),
            cornerRadius: number(Key.cornerRadius, 0, 0...60),
            textStyle: value(Key.textStyle, AnnotateObject.TextStyle.plain),
            fontSize: number(Key.fontSize, 24, 8...200),
            counterSize: number(Key.counterSize, 32, 14...120),
            blurAmount: number(Key.blurAmount, 10, 2...60),
            pixelSize: number(Key.pixelSize, 12, 4...60),
            spotlightShape: value(Key.spotlightShape, AnnotateObject.SpotlightShape.rectangle),
            spotlightDim: number(Key.spotlightDim, 0.55, 0.1...0.95),
            cropAspect: value(Key.cropAspect, AnnotateCropAspect.free)
        )
    }

    func save() {
        let d = UserDefaults.standard
        Prefs.annotateColor = color.nsColor
        Prefs.annotateLineWidth = Double(lineWidth)
        d.set(highlighterColor.hex, forKey: Key.highlighterColor)
        d.set(Double(highlighterWidth), forKey: Key.highlighterWidth)
        d.set(arrowStyle.rawValue, forKey: Key.arrowStyle)
        d.set(Double(cornerRadius), forKey: Key.cornerRadius)
        d.set(textStyle.rawValue, forKey: Key.textStyle)
        d.set(Double(fontSize), forKey: Key.fontSize)
        d.set(Double(counterSize), forKey: Key.counterSize)
        d.set(Double(blurAmount), forKey: Key.blurAmount)
        d.set(Double(pixelSize), forKey: Key.pixelSize)
        d.set(spotlightShape.rawValue, forKey: Key.spotlightShape)
        d.set(Double(spotlightDim), forKey: Key.spotlightDim)
        d.set(cropAspect.rawValue, forKey: Key.cropAspect)
    }

    /// A new object of `kind` styled with these settings.
    func makeObject(_ kind: AnnotateObject.Kind) -> AnnotateObject {
        var object = AnnotateObject(kind: kind)
        object.color = kind == .highlighter ? highlighterColor : color
        object.lineWidth = kind == .highlighter ? highlighterWidth : lineWidth
        switch kind {
        case .arrow:
            object.arrowHead = arrowStyle.head
        case .rectangle, .filledRectangle:
            object.cornerRadius = cornerRadius
        case .text:
            object.textStyle = textStyle
            object.fontSize = fontSize
        case .counter:
            object.fontSize = counterSize
        case .blur:
            object.amount = blurAmount
        case .pixelate:
            object.amount = pixelSize
        case .spotlight:
            object.spotlightShape = spotlightShape
            object.amount = spotlightDim
            object.cornerRadius = 6
        default:
            break
        }
        return object
    }
}

// MARK: - Symbols

enum AnnotateSymbols {
    /// The first of `names` this system has, configured for bars.
    static func image(_ names: [String], description: String, pointSize: CGFloat = 14, weight: NSFont.Weight = .regular) -> NSImage? {
        for name in names {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: description) {
                return image.withSymbolConfiguration(.init(pointSize: pointSize, weight: weight)) ?? image
            }
        }
        return nil
    }

    static func image(_ name: String, description: String, pointSize: CGFloat = 14, weight: NSFont.Weight = .regular) -> NSImage? {
        image([name], description: description, pointSize: pointSize, weight: weight)
    }

    /// Facet's violet, used sparingly (selection handles, the Done button).
    static let brand = NSColor(srgbRed: 0x7C / 255, green: 0x3A / 255, blue: 0xED / 255, alpha: 1)
}
