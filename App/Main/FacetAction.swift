import AppKit
import Carbon.HIToolbox

/// Everything Facet can do from a shortcut, the menu or the URL scheme.
enum FacetAction: String, CaseIterable, Identifiable {
    case captureArea
    case captureAreaCopy
    case captureAreaSave
    case capturePreviousArea
    case captureFullscreen
    case captureWindow
    case allInOne
    case selfTimer
    case scrollingCapture
    case captureText
    case recordScreen
    case recordGIF
    case openAnnotate
    case annotateLast
    case pinClipboard
    case openHistory
    case restoreOverlay
    case closeAllOverlays
    case saveAllOverlays
    case toggleDesktopIcons
    case toggleHidePins

    var id: String { rawValue }

    var title: String {
        switch self {
        case .captureArea: return "Capture Area"
        case .captureAreaCopy: return "Capture Area & Copy"
        case .captureAreaSave: return "Capture Area & Save"
        case .capturePreviousArea: return "Capture Previous Area"
        case .captureFullscreen: return "Capture Fullscreen"
        case .captureWindow: return "Capture Window"
        case .allInOne: return "All-In-One"
        case .selfTimer: return "Self-Timer"
        case .scrollingCapture: return "Scrolling Capture"
        case .captureText: return "Capture Text"
        case .recordScreen: return "Record Screen"
        case .recordGIF: return "Record GIF"
        case .openAnnotate: return "Open in Annotate…"
        case .annotateLast: return "Annotate Last Capture"
        case .pinClipboard: return "Pin Clipboard Image"
        case .openHistory: return "Capture History"
        case .restoreOverlay: return "Restore Last Overlay"
        case .closeAllOverlays: return "Close All Overlays"
        case .saveAllOverlays: return "Save All Overlays"
        case .toggleDesktopIcons: return "Hide Desktop Icons"
        case .toggleHidePins: return "Hide Pinned Screenshots"
        }
    }

    var symbol: String {
        switch self {
        case .captureArea: return "rectangle.dashed"
        case .captureAreaCopy: return "doc.on.clipboard"
        case .captureAreaSave: return "square.and.arrow.down"
        case .capturePreviousArea: return "arrow.counterclockwise.square"
        case .captureFullscreen: return "display"
        case .captureWindow: return "macwindow"
        case .allInOne: return "square.grid.2x2"
        case .selfTimer: return "timer"
        case .scrollingCapture: return "arrow.up.and.down.text.horizontal"
        case .captureText: return "text.viewfinder"
        case .recordScreen: return "record.circle"
        case .recordGIF: return "photo.stack"
        case .openAnnotate: return "pencil.tip.crop.circle"
        case .annotateLast: return "pencil.and.outline"
        case .pinClipboard: return "pin"
        case .openHistory: return "clock.arrow.circlepath"
        case .restoreOverlay: return "arrow.uturn.backward.square"
        case .closeAllOverlays: return "xmark.square"
        case .saveAllOverlays: return "square.and.arrow.down.on.square"
        case .toggleDesktopIcons: return "eye.slash"
        case .toggleHidePins: return "pin.slash"
        }
    }

    /// Default global shortcuts. ⇧⌘3/4/5 replace macOS's own once those are turned off.
    var defaultCombo: KeyCombo? {
        let cmdShift = UInt32(cmdKey | shiftKey)
        let cmdShiftOption = UInt32(cmdKey | shiftKey | optionKey)
        switch self {
        case .captureFullscreen: return KeyCombo(keyCode: UInt32(kVK_ANSI_3), carbonModifiers: cmdShift)
        case .captureArea: return KeyCombo(keyCode: UInt32(kVK_ANSI_4), carbonModifiers: cmdShift)
        case .allInOne: return KeyCombo(keyCode: UInt32(kVK_ANSI_5), carbonModifiers: cmdShift)
        case .captureText: return KeyCombo(keyCode: UInt32(kVK_ANSI_2), carbonModifiers: cmdShift)
        case .scrollingCapture: return KeyCombo(keyCode: UInt32(kVK_ANSI_4), carbonModifiers: cmdShiftOption)
        case .recordScreen: return KeyCombo(keyCode: UInt32(kVK_ANSI_5), carbonModifiers: cmdShiftOption)
        default: return nil
        }
    }

    /// Actions shown in Settings → Shortcuts, grouped.
    static let shortcutGroups: [(String, [FacetAction])] = [
        ("Screenshots", [.captureArea, .captureAreaCopy, .captureAreaSave, .capturePreviousArea, .captureFullscreen, .captureWindow, .allInOne, .selfTimer, .scrollingCapture, .captureText]),
        ("Recording", [.recordScreen, .recordGIF]),
        ("Tools", [.openAnnotate, .annotateLast, .pinClipboard, .openHistory, .toggleDesktopIcons, .toggleHidePins]),
        ("Quick Access Overlay", [.restoreOverlay, .closeAllOverlays, .saveAllOverlays]),
    ]

    func perform() {
        let capture = CaptureCoordinator.shared
        switch self {
        case .captureArea: capture.captureArea()
        case .captureAreaCopy: capture.captureArea(action: .copy)
        case .captureAreaSave: capture.captureArea(action: .save)
        case .capturePreviousArea: capture.capturePreviousArea()
        case .captureFullscreen: capture.captureFullscreen()
        case .captureWindow: capture.captureWindow()
        case .allInOne: capture.allInOne()
        case .selfTimer: capture.selfTimer()
        case .scrollingCapture: capture.scrollingCapture()
        case .captureText: capture.captureText()
        case .recordScreen: capture.record(format: .video)
        case .recordGIF: capture.record(format: .gif)
        case .openAnnotate: capture.openFilePanel()
        case .annotateLast:
            if let item = HistoryStore.shared.latestImage {
                CapturePipeline.shared.openAnnotate(item: item)
            } else {
                Toast.error("No screenshot to annotate yet")
            }
        case .pinClipboard: capture.pinClipboard()
        case .openHistory: HistoryWindowController.shared.show()
        case .restoreOverlay: QuickAccessController.shared.restoreLast()
        case .closeAllOverlays: QuickAccessController.shared.closeAll()
        case .saveAllOverlays: QuickAccessController.shared.saveAll()
        case .toggleDesktopIcons: DesktopIcons.shared.toggle()
        case .toggleHidePins: PinController.shared.toggleHidden()
        }
    }
}
