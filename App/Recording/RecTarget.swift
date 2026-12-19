import AppKit

/// What a recording captures: an area of one display, or one window.
enum RecTarget {
    case region(CaptureRegion)
    case window(WindowTarget)

    var isWindow: Bool {
        if case .window = self { return true }
        return false
    }

    /// The display the recording is on (for a window, the one showing most of it).
    var screen: NSScreen? {
        switch self {
        case .region(let region): return region.screen
        case .window(let target): return target.screen
        }
    }

    /// The area in AppKit global coordinates; for a window, where it is now.
    var appKitRect: NSRect? {
        switch self {
        case .region(let region):
            return region.appKitRect
        case .window(let target):
            return Coordinates.appKitRect(fromCG: RecWindowFrame.current(target.windowID) ?? target.frame)
        }
    }

    /// A region that covers its whole display.
    var isFullScreen: Bool {
        guard case .region(let region) = self, let screen = region.screen else { return false }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        return region.rect.insetBy(dx: -1, dy: -1).contains(bounds)
    }
}

/// A window's frame as the window server has it now.
enum RecWindowFrame {
    /// CG global coordinates (points, y down); nil when the window is gone.
    static func current(_ windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = list.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }
}

/// Turns screen positions into positions in the recorded area: points with the origin at the
/// area's top-left, as `RecordingEventLog` wants them.
final class RecPointMapper {
    private enum Kind {
        case area(NSRect)
        case window(CGWindowID, initialSize: CGSize)
    }

    private let kind: Kind
    private var windowFrame: CGRect?
    private var lastRefresh: CFAbsoluteTime = 0

    /// For an area; `area` in AppKit global coordinates.
    init(area: NSRect) {
        kind = .area(area)
    }

    /// For a window recording that started with the window `initialSize` points big.
    init(windowID: CGWindowID, initialSize: CGSize) {
        kind = .window(windowID, initialSize: initialSize)
        windowFrame = RecWindowFrame.current(windowID)
        lastRefresh = CFAbsoluteTimeGetCurrent()
    }

    func localPoint(_ point: NSPoint) -> CGPoint? {
        switch kind {
        case .area(let rect):
            return CGPoint(x: point.x - rect.minX, y: rect.maxY - point.y)
        case .window(let windowID, let initialSize):
            // The window moves; read its frame about 15 times a second.
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastRefresh > 1.0 / 15 {
                lastRefresh = now
                windowFrame = RecWindowFrame.current(windowID) ?? windowFrame
            }
            guard let frame = windowFrame, frame.width > 0, frame.height > 0 else { return nil }
            let cg = Coordinates.cgPoint(fromAppKit: point)
            var local = CGPoint(x: cg.x - frame.minX, y: cg.y - frame.minY)
            // A resized window is scaled to fit the video, keeping its aspect ratio, centered.
            if abs(frame.width - initialSize.width) > 0.5 || abs(frame.height - initialSize.height) > 0.5 {
                let fitted = CGRect(origin: .zero, size: initialSize).fitting(aspect: frame.width / frame.height)
                let factor = fitted.width / frame.width
                local = CGPoint(x: fitted.minX + local.x * factor, y: fitted.minY + local.y * factor)
            }
            return local
        }
    }
}
