import AppKit

/// Why the selection overlay is up; it changes the hint text and a few behaviors.
enum SelectionPurpose {
    case screenshot
    case allInOne
    case record
    case scrolling
    case text
    case selfTimer
}

/// Buttons on the toolbar under an adjustable selection.
enum SelectionAction: String, CaseIterable {
    case screenshot, copy, save, annotate, pin, text, scrolling, recordVideo, recordGIF

    var title: String {
        switch self {
        case .screenshot: return "Capture"
        case .copy: return "Copy"
        case .save: return "Save"
        case .annotate: return "Annotate"
        case .pin: return "Pin"
        case .text: return "Copy Text"
        case .scrolling: return "Scrolling Capture"
        case .recordVideo: return "Record Video"
        case .recordGIF: return "Record GIF"
        }
    }

    var symbol: String {
        switch self {
        case .screenshot: return "camera.fill"
        case .copy: return "doc.on.doc"
        case .save: return "square.and.arrow.down"
        case .annotate: return "pencil.tip.crop.circle"
        case .pin: return "pin"
        case .text: return "text.viewfinder"
        case .scrolling: return "arrow.up.and.down.text.horizontal"
        case .recordVideo: return "record.circle"
        case .recordGIF: return "photo.stack"
        }
    }
}

struct SelectionOptions {
    var purpose: SelectionPurpose = .screenshot
    /// Space switches between area and window picking.
    var allowsWindowMode = true
    var startsInWindowMode = false
    /// A click without dragging picks the whole screen it lands on (recording, self-timer).
    var clickSelectsScreen = false
    /// After the drag the selection stays: it can be moved and resized, and a toolbar with
    /// `actions` appears under it. Return runs the first action.
    var adjustable = false
    var actions: [SelectionAction] = []
    /// Shown first in adjustable mode (All-In-One's remembered selection).
    var initialRegion: CaptureRegion?
    /// Show a still of the screen while selecting; the result comes from that still.
    var freeze = Prefs.freezeScreen
    var showsMagnifier = Prefs.showMagnifier
    var showsCrosshair = Prefs.showCrosshair
    /// Text at the top of the screen; a default per purpose when nil.
    var hint: String?
}

/// A window picked in window mode.
struct WindowTarget {
    var windowID: CGWindowID
    /// Window frame in CG global coordinates (points, y down).
    var frame: CGRect
    var title: String
    var appName: String
    var ownerPID: pid_t

    /// The display showing most of the window.
    var screen: NSScreen? {
        let appKit = Coordinates.appKitRect(fromCG: frame)
        return NSScreen.screens.max { a, b in
            a.frame.intersection(appKit).area < b.frame.intersection(appKit).area
        }
    }

    /// The part of the window on that display.
    var region: CaptureRegion? {
        guard let screen else { return nil }
        return CaptureRegion.fromAppKit(Coordinates.appKitRect(fromCG: frame), on: screen)
    }
}

enum SelectionOutcome {
    /// An area. `frozen` is the area cut from the still when the screen was frozen; otherwise nil
    /// and the caller captures the live screen.
    case area(CaptureRegion, frozen: CGImage?)
    case window(WindowTarget)
    /// A click picked a whole screen.
    case screen(CGDirectDisplayID, frozen: CGImage?)
    /// A toolbar button in adjustable mode.
    case action(SelectionAction, CaptureRegion, frozen: CGImage?)
    case cancelled
}

extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
