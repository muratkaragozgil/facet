import AppKit

/// What the menu bar shows while recording.
struct RecordingIndicator {
    var elapsed: TimeInterval
    var isPaused: Bool
}

/// The menu bar icon and its menu.
final class MenuBarController: NSObject, NSMenuDelegate {
    static let shared = MenuBarController()

    private var statusItem: NSStatusItem?
    private var indicator: RecordingIndicator?
    private var visibility: NSKeyValueObservation?

    func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // The name lets macOS remember where the icon sits; removalAllowed lets the user ⌘-drag it
        // out of the menu bar, which turns "Show Facet in the menu bar" off.
        item.autosaveName = "Facet"
        item.behavior = .removalAllowed
        item.button?.image = MenuBarIcon.image
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = "Facet"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        updateVisibility()
        visibility = item.observe(\.isVisible, options: [.new]) { [weak self] item, _ in
            let visible = item.isVisible
            DispatchQueue.main.async {
                guard let self, !visible, self.indicator == nil, Prefs.showMenuBarIcon else { return }
                Prefs.showMenuBarIcon = false
            }
        }
    }

    /// Shows the icon when the user wants it, and always while recording, so Stop is never out of
    /// reach. With it hidden, the shortcuts still work and opening Facet again shows Settings.
    func updateVisibility() {
        guard let item = statusItem else { return }
        let visible = Prefs.showMenuBarIcon || indicator != nil
        if item.isVisible != visible { item.isVisible = visible }
    }

    /// Shows the recording time in the menu bar (clicking it then offers Stop, Pause, Restart and
    /// Cancel), or the normal icon again when nil.
    func setRecordingIndicator(_ indicator: RecordingIndicator?) {
        self.indicator = indicator
        updateVisibility()
        guard let button = statusItem?.button else { return }
        if let indicator {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                .applying(.init(paletteColors: [indicator.isPaused ? .systemOrange : .systemRed]))
            let symbol = indicator.isPaused ? "pause.circle.fill" : "record.circle.fill"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Recording")?.withSymbolConfiguration(config)
            button.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
            button.title = " " + CaptureItem.formatDuration(indicator.elapsed)
        } else {
            button.image = MenuBarIcon.image
            button.title = ""
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let recording = Features.recording, recording.isRecording {
            menu.addItem(closureItem("Stop Recording", symbol: "stop.circle.fill") { recording.stop() })
            menu.addItem(closureItem(recording.isPaused ? "Resume" : "Pause", symbol: recording.isPaused ? "play.circle" : "pause.circle") {
                recording.isPaused ? recording.resume() : recording.pause()
            })
            menu.addItem(closureItem("Restart", symbol: "arrow.counterclockwise.circle") { recording.restart() })
            menu.addItem(closureItem("Cancel Recording", symbol: "xmark.circle") { recording.cancel() })
            menu.addItem(.separator())
        }

        [FacetAction.captureArea, .capturePreviousArea, .captureFullscreen, .captureWindow, .allInOne, .selfTimer, .scrollingCapture, .captureText]
            .forEach { menu.addItem(actionItem($0)) }
        menu.addItem(.separator())
        [FacetAction.recordScreen, .recordGIF].forEach { menu.addItem(actionItem($0)) }
        menu.addItem(.separator())
        [FacetAction.openAnnotate, .annotateLast, .pinClipboard, .openHistory, .restoreOverlay].forEach { menu.addItem(actionItem($0)) }
        menu.addItem(.separator())

        let icons = actionItem(.toggleDesktopIcons)
        icons.state = DesktopIcons.shared.isHiddenByUser ? .on : .off
        menu.addItem(icons)
        if PinController.shared.hasPins {
            let pins = actionItem(.toggleHidePins)
            pins.state = PinController.shared.arePinsHidden ? .on : .off
            menu.addItem(pins)
            if PinController.shared.hasLockedPins {
                menu.addItem(closureItem("Unlock Pinned Screenshots", symbol: "lock.open") { PinController.shared.unlockAll() })
            }
            menu.addItem(closureItem("Close All Pinned Screenshots", symbol: "xmark.square") { PinController.shared.closeAll() })
        }
        menu.addItem(.separator())

        if !Permissions.hasScreenRecording {
            menu.addItem(closureItem("Allow Screen Recording…", symbol: "exclamationmark.triangle") { Permissions.ensureScreenRecording() })
        }
        let settings = closureItem("Settings…", symbol: "gearshape") { SettingsWindowController.shared.show() }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        let quit = closureItem("Quit Facet", symbol: "power") { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func actionItem(_ action: FacetAction) -> NSMenuItem {
        let item = closureItem(action.title, symbol: action.symbol) {
            // Let the menu close before an overlay opens.
            DispatchQueue.main.async { action.perform() }
        }
        if let combo = HotkeyCenter.shared.combo(for: action), !combo.keyEquivalent.isEmpty {
            item.keyEquivalent = combo.keyEquivalent
            item.keyEquivalentModifierMask = combo.modifierFlags
        }
        if action == .recordScreen, Features.recording?.isRecording == true {
            item.title = "Stop Recording"
        }
        return item
    }

    private func closureItem(_ title: String, symbol: String, handler: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, handler: handler)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }
}

/// Facet's menu bar glyph: a small cube inside capture brackets, drawn as a template image.
enum MenuBarIcon {
    /// Facet's app icon in one colour: viewfinder corners around a cube whose top is solid, left
    /// face half strength, and right face lifted away from it.
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 19, height: 17), flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let inset = rect.insetBy(dx: 1, dy: 0.75)
            let arm: CGFloat = 4
            let brackets = NSBezierPath()
            brackets.lineWidth = 1.5
            brackets.lineCapStyle = .round
            brackets.lineJoinStyle = .round
            // Four corner brackets.
            brackets.move(to: NSPoint(x: inset.minX, y: inset.maxY - arm))
            brackets.line(to: NSPoint(x: inset.minX, y: inset.maxY))
            brackets.line(to: NSPoint(x: inset.minX + arm, y: inset.maxY))
            brackets.move(to: NSPoint(x: inset.maxX - arm, y: inset.maxY))
            brackets.line(to: NSPoint(x: inset.maxX, y: inset.maxY))
            brackets.line(to: NSPoint(x: inset.maxX, y: inset.maxY - arm))
            brackets.move(to: NSPoint(x: inset.maxX, y: inset.minY + arm))
            brackets.line(to: NSPoint(x: inset.maxX, y: inset.minY))
            brackets.line(to: NSPoint(x: inset.maxX - arm, y: inset.minY))
            brackets.move(to: NSPoint(x: inset.minX + arm, y: inset.minY))
            brackets.line(to: NSPoint(x: inset.minX, y: inset.minY))
            brackets.line(to: NSPoint(x: inset.minX, y: inset.minY + arm))
            brackets.stroke()

            // An isometric cube.
            let c = NSPoint(x: rect.midX - 0.6, y: rect.midY + 0.2)
            let r: CGFloat = 5.2
            let dx = r * 0.866
            let top = NSPoint(x: c.x, y: c.y + r)
            let upperRight = NSPoint(x: c.x + dx, y: c.y + r / 2)
            let lowerRight = NSPoint(x: c.x + dx, y: c.y - r / 2)
            let bottom = NSPoint(x: c.x, y: c.y - r)
            let lowerLeft = NSPoint(x: c.x - dx, y: c.y - r / 2)
            let upperLeft = NSPoint(x: c.x - dx, y: c.y + r / 2)
            let topFace = NSBezierPath()
            topFace.move(to: top)
            topFace.line(to: upperRight)
            topFace.line(to: c)
            topFace.line(to: upperLeft)
            topFace.close()
            topFace.fill()
            let rightFace = NSBezierPath()
            rightFace.move(to: c)
            rightFace.line(to: upperRight)
            rightFace.line(to: lowerRight)
            rightFace.line(to: bottom)
            rightFace.close()
            rightFace.transform(using: AffineTransform(translationByX: 1.6, byY: -0.4))
            rightFace.fill()
            NSColor(white: 0, alpha: 0.5).setFill()
            let leftFace = NSBezierPath()
            leftFace.move(to: upperLeft)
            leftFace.line(to: c)
            leftFace.line(to: bottom)
            leftFace.line(to: lowerLeft)
            leftFace.close()
            leftFace.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Facet"
        return image
    }()
}
