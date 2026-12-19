import AppKit

/// A handle on a selected object.
enum AnnotateHandle: Equatable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case start, end, curve

    var isCorner: Bool {
        switch self {
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return true
        default: return false
        }
    }

    var isHorizontalEdge: Bool { self == .left || self == .right }

    /// The resize cursor for box handles.
    var cursor: NSCursor {
        switch self {
        case .topLeft: return .frameResize(position: .topLeft, directions: .all)
        case .top: return .frameResize(position: .top, directions: .all)
        case .topRight: return .frameResize(position: .topRight, directions: .all)
        case .right: return .frameResize(position: .right, directions: .all)
        case .bottomRight: return .frameResize(position: .bottomRight, directions: .all)
        case .bottom: return .frameResize(position: .bottom, directions: .all)
        case .bottomLeft: return .frameResize(position: .bottomLeft, directions: .all)
        case .left: return .frameResize(position: .left, directions: .all)
        case .start, .end, .curve: return .crosshair
        }
    }

    static let boxHandles: [AnnotateHandle] = [.topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left]
}

/// The pieces an arrow is drawn from.
struct AnnotateArrowShape {
    /// Stroked with the arrow's width and round caps.
    var shaft: CGPath
    /// Filled (or stroked for open heads).
    var heads: [CGPath]
    var headsFilled: Bool
}

/// How Rotate, Flip and Resize move document geometry.
struct AnnotateDocTransform {
    let map: (CGPoint) -> CGPoint
    /// Factor for widths, font sizes, radii (1 for rotate and flip).
    let lengthScale: CGFloat
    /// Rotate and flip keep text and counters upright and only move their centers.
    let keepsUpright: Bool

    func mapRect(_ rect: CGRect) -> CGRect {
        let r = rect.standardized
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                       CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)].map(map)
        return AnnotateGeometry.boundingBox(corners)
    }
}

/// Geometry for annotations: math helpers, bounds, hit testing, handles, resizing and transforms.
/// All in document space (points, y down).
enum AnnotateGeometry {
    // MARK: Vector math (named helpers rather than operators, to stay out of other modules' way)

    static func scale(_ p: CGPoint, _ s: CGFloat) -> CGPoint { CGPoint(x: p.x * s, y: p.y * s) }
    static func length(_ v: CGPoint) -> CGFloat { hypot(v.x, v.y) }
    static func dot(_ a: CGPoint, _ b: CGPoint) -> CGFloat { a.x * b.x + a.y * b.y }

    static func normalized(_ v: CGPoint) -> CGPoint {
        let l = length(v)
        return l > 0.0001 ? CGPoint(x: v.x / l, y: v.y / l) : CGPoint(x: 1, y: 0)
    }

    static func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    static func boundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// `point` moved onto the nearest multiple of `step` radians around `origin`.
    static func snapAngle(from origin: CGPoint, to point: CGPoint, step: CGFloat = .pi / 4) -> CGPoint {
        let d = point - origin
        guard length(d) > 0 else { return point }
        let angle = (atan2(d.y, d.x) / step).rounded() * step
        let direction = CGPoint(x: cos(angle), y: sin(angle))
        let along = max(0, dot(d, direction))
        return origin + scale(direction, along)
    }

    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let ab = b - a
        let len2 = dot(ab, ab)
        guard len2 > 0 else { return p.distance(to: a) }
        let t = max(0, min(1, dot(p - a, ab) / len2))
        return p.distance(to: a + scale(ab, t))
    }

    static func distance(_ p: CGPoint, toPolyline points: [CGPoint]) -> CGFloat {
        guard let first = points.first else { return .infinity }
        guard points.count > 1 else { return p.distance(to: first) }
        var best = CGFloat.infinity
        for i in 1..<points.count {
            best = min(best, distance(p, toSegment: points[i - 1], points[i]))
        }
        return best
    }

    /// A rect between two drag points; `square` keeps it 1:1, `fromCenter` grows it around `a`.
    static func rect(from a: CGPoint, to b: CGPoint, square: Bool, fromCenter: Bool) -> CGRect {
        var dx = b.x - a.x, dy = b.y - a.y
        if square {
            let m = max(abs(dx), abs(dy))
            dx = dx < 0 ? -m : m
            dy = dy < 0 ? -m : m
        }
        if fromCenter {
            return CGRect(x: a.x - abs(dx), y: a.y - abs(dy), width: abs(dx) * 2, height: abs(dy) * 2)
        }
        return CGRect(corner: a, CGPoint(x: a.x + dx, y: a.y + dy))
    }

    /// A rect between two drag points with a fixed aspect ratio (width / height).
    static func rect(from a: CGPoint, to b: CGPoint, aspect: CGFloat) -> CGRect {
        let dx = b.x - a.x, dy = b.y - a.y
        var w = abs(dx), h = abs(dy)
        if h == 0 || w / max(h, 0.0001) > aspect { h = w / aspect } else { w = h * aspect }
        return CGRect(x: dx < 0 ? a.x - w : a.x, y: dy < 0 ? a.y - h : a.y, width: w, height: h)
    }

    /// A rounded-rect path whose radius never exceeds what the rect can take.
    static func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        if r < 0.01 { return CGPath(rect: rect, transform: nil) }
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    // MARK: Curves

    static func quadPoint(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }

    static func quadSamples(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, count: Int = 24) -> [CGPoint] {
        (0...count).map { quadPoint(a, c, b, CGFloat($0) / CGFloat(count)) }
    }

    static func quadLength(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint) -> CGFloat {
        let samples = quadSamples(a, c, b, count: 16)
        var total: CGFloat = 0
        for i in 1..<samples.count { total += samples[i - 1].distance(to: samples[i]) }
        return total
    }

    /// The part of a quadratic curve between `t0` and `t1`, as start, control, end.
    static func quadSegment(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, from t0: CGFloat, to t1: CGFloat) -> (CGPoint, CGPoint, CGPoint) {
        func blossom(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            let w0 = (1 - u) * (1 - v), w1 = u * (1 - v) + v * (1 - u), w2 = u * v
            return CGPoint(x: w0 * a.x + w1 * c.x + w2 * b.x, y: w0 * a.y + w1 * c.y + w2 * b.y)
        }
        return (blossom(t0, t0), blossom(t0, t1), blossom(t1, t1))
    }

    /// Where the curve handle sits: the point of the curve halfway along t.
    static func curveHandle(start: CGPoint, control: CGPoint?, end: CGPoint) -> CGPoint {
        guard let control else { return lerp(start, end, 0.5) }
        return quadPoint(start, control, end, 0.5)
    }

    /// The control point that makes the curve pass through `midpoint` at t = 0.5.
    static func control(throughMidpoint m: CGPoint, start: CGPoint, end: CGPoint) -> CGPoint {
        CGPoint(x: 2 * m.x - (start.x + end.x) / 2, y: 2 * m.y - (start.y + end.y) / 2)
    }

    /// The bend a new curved arrow starts with.
    static func defaultControl(start: CGPoint, end: CGPoint) -> CGPoint {
        let d = end - start
        let mid = lerp(start, end, 0.5)
        return CGPoint(x: mid.x + d.y * 0.35, y: mid.y - d.x * 0.35)
    }

    // MARK: Freehand strokes

    /// Auto-smoothing for pencil and highlighter strokes: drops jitter, averages, simplifies.
    static func smoothStroke(_ raw: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        var points: [CGPoint] = []
        for p in raw {
            if let last = points.last, last.distance(to: p) < 0.4 { continue }
            points.append(p)
        }
        if let last = raw.last, let kept = points.last, kept != last, points.count > 1 { points[points.count - 1] = last }
        guard points.count > 2 else { return points }
        var averaged = points
        for i in 1..<(points.count - 1) {
            let lo = max(0, i - 2), hi = min(points.count - 1, i + 2)
            var sx: CGFloat = 0, sy: CGFloat = 0
            for j in lo...hi { sx += points[j].x; sy += points[j].y }
            let n = CGFloat(hi - lo + 1)
            averaged[i] = CGPoint(x: sx / n, y: sy / n)
        }
        return simplify(averaged, tolerance: tolerance)
    }

    /// Ramer–Douglas–Peucker.
    static func simplify(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let (s, e) = stack.popLast() {
            guard e > s + 1 else { continue }
            var maxDistance: CGFloat = 0
            var index = s
            for i in (s + 1)..<e {
                let d = distance(points[i], toSegment: points[s], points[e])
                if d > maxDistance { maxDistance = d; index = i }
            }
            if maxDistance > tolerance {
                keep[index] = true
                stack.append((s, index))
                stack.append((index, e))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    /// A smooth curve through the points (Catmull-Rom as cubic Béziers).
    static func smoothPath(_ points: [CGPoint]) -> CGMutablePath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            path.addLine(to: points.count == 2 ? points[1] : first)
            return path
        }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, points.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }

    /// The path a pencil or highlighter stroke is drawn along.
    static func strokePath(_ object: AnnotateObject) -> CGPath {
        if object.straight, let first = object.points.first, let last = object.points.last {
            let path = CGMutablePath()
            path.move(to: first)
            path.addLine(to: last)
            return path
        }
        return smoothPath(object.points)
    }

    // MARK: Lines and arrows

    /// The full centerline of a line or arrow.
    static func linePath(_ object: AnnotateObject) -> CGPath {
        let path = CGMutablePath()
        guard object.points.count >= 2 else { return path }
        path.move(to: object.points[0])
        if let control = object.control {
            path.addQuadCurve(to: object.points[1], control: control)
        } else {
            path.addLine(to: object.points[1])
        }
        return path
    }

    /// Points along the centerline, for hit testing and bounds.
    static func lineSamples(_ object: AnnotateObject) -> [CGPoint] {
        guard object.points.count >= 2 else { return object.points }
        if let control = object.control {
            return quadSamples(object.points[0], control, object.points[1], count: 24)
        }
        return [object.points[0], object.points[1]]
    }

    static func arrowShape(_ object: AnnotateObject) -> AnnotateArrowShape {
        guard object.points.count >= 2 else {
            return AnnotateArrowShape(shaft: CGMutablePath(), heads: [], headsFilled: true)
        }
        let start = object.points[0], end = object.points[1]
        let width = max(1, object.lineWidth)
        let double = object.arrowHead == .double
        let filled = object.arrowHead != .open
        let total: CGFloat
        if let control = object.control { total = quadLength(start, control, end) } else { total = start.distance(to: end) }
        var headLength = max(9, width * 3 + 6)
        headLength = min(headLength, max(total * (double ? 0.42 : 0.6), 1))

        let endDirection = normalized(end - (object.control ?? start))
        let startDirection = normalized(start - (object.control ?? end))
        let cut = filled ? headLength * 0.72 : 0

        let shaft = CGMutablePath()
        if let control = object.control, total > 0 {
            let t1 = max(0.5, 1 - cut / total)
            let t0 = double ? min(0.5, cut / total) : 0
            let segment = quadSegment(start, control, end, from: t0, to: t1)
            shaft.move(to: segment.0)
            shaft.addQuadCurve(to: segment.2, control: segment.1)
        } else {
            let a = double ? start - scale(startDirection, cut) : start
            let b = end - scale(endDirection, cut)
            shaft.move(to: a)
            shaft.addLine(to: b)
        }
        var heads = [headPath(tip: end, direction: endDirection, length: headLength, filled: filled)]
        if double { heads.append(headPath(tip: start, direction: startDirection, length: headLength, filled: true)) }
        return AnnotateArrowShape(shaft: shaft, heads: heads, headsFilled: filled)
    }

    private static func headPath(tip: CGPoint, direction d: CGPoint, length: CGFloat, filled: Bool) -> CGPath {
        let perpendicular = CGPoint(x: -d.y, y: d.x)
        let path = CGMutablePath()
        if filled {
            let half = length * 0.62
            let base = tip - scale(d, length)
            let notch = tip - scale(d, length * 0.82)
            path.move(to: tip)
            path.addLine(to: base + scale(perpendicular, half))
            path.addLine(to: notch)
            path.addLine(to: base - scale(perpendicular, half))
            path.closeSubpath()
        } else {
            let back = tip - scale(d, length * 0.95)
            let half = length * 0.6
            path.move(to: back + scale(perpendicular, half))
            path.addLine(to: tip)
            path.addLine(to: back - scale(perpendicular, half))
        }
        return path
    }

    // MARK: Bounds and hit testing

    /// Everything an object paints, in document space.
    static func bounds(of object: AnnotateObject) -> CGRect {
        let halfWidth = object.lineWidth / 2
        switch object.kind {
        case .rectangle, .ellipse:
            return object.rect.standardized.insetBy(dx: -halfWidth, dy: -halfWidth)
        case .filledRectangle, .blur, .pixelate, .spotlight, .image, .counter:
            return object.rect.standardized
        case .text:
            let r = object.rect.standardized
            return object.textStyle == .shadowed ? r.insetBy(dx: -object.fontSize * 0.25, dy: -object.fontSize * 0.25) : r
        case .line, .arrow:
            var box = boundingBox(lineSamples(object))
            if object.kind == .arrow {
                for head in arrowShape(object).heads { box = box.union(head.boundingBoxOfPath) }
            }
            return box.insetBy(dx: -halfWidth - 1, dy: -halfWidth - 1)
        case .pencil, .highlighter:
            return boundingBox(object.points).insetBy(dx: -halfWidth - 1, dy: -halfWidth - 1)
        }
    }

    /// Whether `p` touches the object. `interior` counts the inside of outlined shapes too.
    static func hitTest(_ object: AnnotateObject, at p: CGPoint, tolerance t: CGFloat, interior: Bool) -> Bool {
        let r = object.rect.standardized
        let halfWidth = object.lineWidth / 2
        switch object.kind {
        case .rectangle:
            if interior && r.contains(p) { return true }
            let outer = r.insetBy(dx: -(halfWidth + t), dy: -(halfWidth + t))
            let inner = r.insetBy(dx: halfWidth + t, dy: halfWidth + t)
            return outer.contains(p) && (inner.isNull || inner.isEmpty || !inner.contains(p))
        case .ellipse:
            if interior && ellipse(r, contains: p) { return true }
            let outer = r.insetBy(dx: -(halfWidth + t), dy: -(halfWidth + t))
            let inner = r.insetBy(dx: halfWidth + t, dy: halfWidth + t)
            return ellipse(outer, contains: p) && (inner.isNull || inner.isEmpty || !ellipse(inner, contains: p))
        case .filledRectangle, .blur, .pixelate, .spotlight, .image:
            if interior { return r.insetBy(dx: -t, dy: -t).contains(p) }
            let outer = r.insetBy(dx: -t, dy: -t)
            let inner = r.insetBy(dx: t, dy: t)
            return outer.contains(p) && (inner.isNull || inner.isEmpty || !inner.contains(p))
        case .text:
            return r.insetBy(dx: -t, dy: -t).contains(p)
        case .counter:
            return p.distance(to: r.center) <= r.width / 2 + t
        case .line, .arrow:
            if distance(p, toPolyline: lineSamples(object)) <= halfWidth + t { return true }
            if object.kind == .arrow {
                let shape = arrowShape(object)
                for head in shape.heads {
                    if shape.headsFilled ? head.contains(p) : head.boundingBoxOfPath.insetBy(dx: -t, dy: -t).contains(p) { return true }
                }
            }
            return false
        case .pencil, .highlighter:
            let samples = object.straight ? [object.points.first, object.points.last].compactMap { $0 } : object.points
            return distance(p, toPolyline: samples) <= halfWidth + t
        }
    }

    private static func ellipse(_ r: CGRect, contains p: CGPoint) -> Bool {
        guard r.width > 0, r.height > 0 else { return false }
        let dx = (p.x - r.midX) / (r.width / 2), dy = (p.y - r.midY) / (r.height / 2)
        return dx * dx + dy * dy <= 1
    }

    // MARK: Handles

    static func handles(for object: AnnotateObject) -> [(handle: AnnotateHandle, point: CGPoint)] {
        let r = object.rect.standardized
        if object.kind.isBoxLike {
            return AnnotateHandle.boxHandles.map { ($0, point(of: $0, in: r)) }
        }
        if object.kind.isLinear, object.points.count >= 2 {
            let start = object.points[0], end = object.points[1]
            return [(.start, start), (.end, end), (.curve, curveHandle(start: start, control: object.control, end: end))]
        }
        if object.kind == .text {
            return [.topLeft, .topRight, .bottomRight, .bottomLeft, .left, .right].map { ($0, point(of: $0, in: r)) }
        }
        return []
    }

    static func point(of handle: AnnotateHandle, in r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: r.minX, y: r.minY)
        case .top: return CGPoint(x: r.midX, y: r.minY)
        case .topRight: return CGPoint(x: r.maxX, y: r.minY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .bottom: return CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .left: return CGPoint(x: r.minX, y: r.midY)
        case .start, .end, .curve: return r.center
        }
    }

    /// The corner across from a corner handle.
    static func oppositeCorner(of handle: AnnotateHandle, in r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: r.maxX, y: r.maxY)
        case .topRight: return CGPoint(x: r.minX, y: r.maxY)
        case .bottomRight: return CGPoint(x: r.minX, y: r.minY)
        case .bottomLeft: return CGPoint(x: r.maxX, y: r.minY)
        default: return r.center
        }
    }

    /// A box resized by dragging one of its eight handles to `p`.
    static func resizedRect(_ original: CGRect, handle: AnnotateHandle, to p: CGPoint, keepAspect: Bool, aspect: CGFloat? = nil) -> CGRect {
        let r = original.standardized
        if (keepAspect || aspect != nil) && handle.isCorner {
            let ratio = aspect ?? (r.height > 0 ? r.width / r.height : 1)
            return rect(from: oppositeCorner(of: handle, in: r), to: p, aspect: max(ratio, 0.0001))
        }
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        switch handle {
        case .topLeft: minX = p.x; minY = p.y
        case .top: minY = p.y
        case .topRight: maxX = p.x; minY = p.y
        case .right: maxX = p.x
        case .bottomRight: maxX = p.x; maxY = p.y
        case .bottom: maxY = p.y
        case .bottomLeft: minX = p.x; maxY = p.y
        case .left: minX = p.x
        case .start, .end, .curve: break
        }
        var result = CGRect(corner: CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: maxY))
        if let aspect, aspect > 0 {
            // Edge handles with a fixed ratio: the other side follows, centered.
            if handle == .left || handle == .right {
                let h = result.width / aspect
                result = CGRect(x: result.minX, y: r.midY - h / 2, width: result.width, height: h)
            } else if handle == .top || handle == .bottom {
                let w = result.height * aspect
                result = CGRect(x: r.midX - w / 2, y: result.minY, width: w, height: result.height)
            }
        }
        return result
    }

    /// The object after dragging `handle` to `p`. `shift` constrains (aspect, 45° angles).
    static func applying(_ handle: AnnotateHandle, to p: CGPoint, original: AnnotateObject, shift: Bool) -> AnnotateObject {
        var object = original
        switch original.kind {
        case .rectangle, .filledRectangle, .ellipse, .blur, .pixelate, .spotlight:
            object.rect = resizedRect(original.rect, handle: handle, to: p, keepAspect: shift)
        case .image:
            // Images keep their proportions from the corners unless Shift is held.
            object.rect = resizedRect(original.rect, handle: handle, to: p, keepAspect: !shift)
        case .line, .arrow:
            guard original.points.count >= 2 else { return object }
            let start = original.points[0], end = original.points[1]
            switch handle {
            case .start:
                object.points[0] = shift ? snapAngle(from: end, to: p) : p
            case .end:
                object.points[1] = shift ? snapAngle(from: start, to: p) : p
            case .curve:
                if distance(p, toSegment: start, end) < 2 {
                    object.control = nil
                } else {
                    object.control = control(throughMidpoint: p, start: start, end: end)
                }
            default:
                break
            }
        case .text:
            object = resizedText(original, handle: handle, to: p)
        default:
            break
        }
        return object
    }

    /// Text boxes: the side handles set the wrapping width, the corners scale the font.
    private static func resizedText(_ original: AnnotateObject, handle: AnnotateHandle, to p: CGPoint) -> AnnotateObject {
        var object = original
        let r = original.rect.standardized
        let insets = AnnotateTextLayout.insets(original.textStyle, size: original.fontSize)
        switch handle {
        case .left, .right:
            let boxWidth = handle == .right ? p.x - r.minX : r.maxX - p.x
            object.textWidth = max(original.fontSize, boxWidth - insets.width * 2)
            object.normalize()
            if handle == .left { object.rect.origin.x = r.maxX - object.rect.width }
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let anchor = oppositeCorner(of: handle, in: r)
            let factor = max(0.1, abs(p.y - anchor.y) / max(r.height, 1))
            object.fontSize = min(max(original.fontSize * factor, 6), 400)
            object.textWidth = original.textWidth.map { $0 * factor }
            object.normalize()
            let size = object.rect.size
            object.rect.origin = CGPoint(
                x: handle == .topLeft || handle == .bottomLeft ? anchor.x - size.width : anchor.x,
                y: handle == .topLeft || handle == .topRight ? anchor.y - size.height : anchor.y
            )
        default:
            break
        }
        return object
    }

    // MARK: Whole-document transforms

    static func transformed(_ original: AnnotateObject, by t: AnnotateDocTransform) -> AnnotateObject {
        var object = original
        let s = t.lengthScale
        switch original.kind {
        case .text:
            object.fontSize = original.fontSize * s
            object.textWidth = original.textWidth.map { $0 * s }
            object.normalize()
            if t.keepsUpright {
                let c = t.map(original.rect.center)
                object.rect.origin = CGPoint(x: c.x - object.rect.width / 2, y: c.y - object.rect.height / 2)
            } else {
                object.rect.origin = t.map(original.rect.origin)
            }
        case .counter:
            let c = t.map(original.rect.center)
            object.fontSize = original.fontSize * s
            object.rect = CGRect(x: c.x, y: c.y, width: 0, height: 0)
            object.normalize()
        default:
            object.rect = t.mapRect(original.rect)
            object.points = original.points.map(t.map)
            object.control = original.control.map(t.map)
            object.lineWidth = original.lineWidth * s
            object.cornerRadius = original.cornerRadius * s
            if original.kind == .blur || original.kind == .pixelate { object.amount = original.amount * s }
        }
        return object
    }
}
