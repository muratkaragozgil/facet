import AppKit

// Three coordinate spaces meet in a screenshot app:
//  - AppKit global: points, origin at the bottom-left of the primary screen, y up (NSWindow, NSEvent).
//  - CG global: points, origin at the top-left of the primary screen, y down (CGWindowList, CGEvent, SCWindow.frame).
//  - Display local: points, origin at the top-left of one display, y down (SCStreamConfiguration.sourceRect).

extension NSScreen {
    /// The CGDirectDisplayID of this screen.
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static func with(displayID: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayID == displayID }
    }

    /// The screen the mouse pointer is on.
    static var underMouse: NSScreen {
        let point = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(point, $0.frame, false) } ?? main ?? screens[0]
    }
}

enum Coordinates {
    /// Height of the primary screen, which AppKit and CG flip around.
    static var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    static func cgRect(fromAppKit rect: NSRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func appKitRect(fromCG rect: CGRect) -> NSRect {
        NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func cgPoint(fromAppKit point: NSPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    static func appKitPoint(fromCG point: CGPoint) -> NSPoint {
        NSPoint(x: point.x, y: primaryHeight - point.y)
    }
}

/// An area of one display.
struct CaptureRegion: Codable, Equatable {
    var displayID: CGDirectDisplayID
    /// Display-local points: origin at the display's top-left, y down. This is what
    /// `SCStreamConfiguration.sourceRect` expects.
    var rect: CGRect

    var screen: NSScreen? { NSScreen.with(displayID: displayID) }

    /// Pixels per point on that display.
    var scale: CGFloat { screen?.backingScaleFactor ?? 2 }

    /// The same area in AppKit global coordinates, for placing windows around it.
    var appKitRect: NSRect? {
        guard let screen else { return nil }
        return NSRect(
            x: screen.frame.minX + rect.minX,
            y: screen.frame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// The same area in CG global coordinates.
    var cgGlobalRect: CGRect? {
        appKitRect.map(Coordinates.cgRect(fromAppKit:))
    }

    /// Whole display.
    static func fullScreen(_ screen: NSScreen) -> CaptureRegion {
        CaptureRegion(displayID: screen.displayID, rect: CGRect(origin: .zero, size: screen.frame.size))
    }

    /// From an AppKit global rect on a screen; the rect is clipped to that screen.
    static func fromAppKit(_ rect: NSRect, on screen: NSScreen) -> CaptureRegion {
        let clipped = rect.intersection(screen.frame)
        return CaptureRegion(
            displayID: screen.displayID,
            rect: CGRect(
                x: clipped.minX - screen.frame.minX,
                y: screen.frame.maxY - clipped.maxY,
                width: clipped.width,
                height: clipped.height
            )
        )
    }

    /// Size in pixels.
    var pixelSize: CGSize {
        CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
    }

    /// The rect snapped to whole device pixels.
    func pixelAligned() -> CaptureRegion {
        let s = scale
        let minX = (rect.minX * s).rounded() / s
        let minY = (rect.minY * s).rounded() / s
        let maxX = (rect.maxX * s).rounded() / s
        let maxY = (rect.maxY * s).rounded() / s
        return CaptureRegion(displayID: displayID, rect: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
    }

    /// Whether the display still exists and the region is on it.
    var isValid: Bool {
        guard let screen else { return false }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        return rect.width >= 1 && rect.height >= 1 && bounds.intersects(rect)
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }

    /// Normalized rect between two points.
    init(corner a: CGPoint, _ b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The largest rect of `aspect` (width / height) that fits inside self, centered.
    func fitting(aspect: CGFloat) -> CGRect {
        guard aspect > 0, width > 0, height > 0 else { return self }
        if width / height > aspect {
            let w = height * aspect
            return CGRect(x: midX - w / 2, y: minY, width: w, height: height)
        } else {
            let h = width / aspect
            return CGRect(x: minX, y: midY - h / 2, width: width, height: h)
        }
    }
}

extension CGSize {
    var aspect: CGFloat { height > 0 ? width / height : 1 }
    func scaled(_ factor: CGFloat) -> CGSize { CGSize(width: width * factor, height: height * factor) }

    /// Fits self inside `bounds`, keeping the aspect ratio. Never scales up past 1.
    func fitted(in bounds: CGSize, allowUpscale: Bool = false) -> CGSize {
        guard width > 0, height > 0 else { return self }
        var factor = min(bounds.width / width, bounds.height / height)
        if !allowUpscale { factor = min(factor, 1) }
        return CGSize(width: width * factor, height: height * factor)
    }
}

extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat { hypot(other.x - x, other.y - y) }
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
}
