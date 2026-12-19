import AppKit

@main
enum FacetMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var cleanupTimer: Timer?

    func applicationWillFinishLaunching(_ notification: Notification) {
        Prefs.register()
        NSApp.setActivationPolicy(.accessory)
        MainMenu.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FeatureRegistry.registerAll()
        MenuBarController.shared.install()
        HotkeyCenter.shared.start()
        HistoryStore.shared.removeTemporary()
        HistoryStore.shared.cleanUp()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            HistoryStore.shared.cleanUp()
        }
        if !Prefs.didOnboard {
            OnboardingWindowController.shared.show()
        }
    }

    /// Opening Facet again (from Finder or Spotlight) shows Settings, since it has no main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { SettingsWindowController.shared.show() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Paste-once captures that were never kept don't outlive Facet.
    func applicationWillTerminate(_ notification: Notification) {
        HistoryStore.shared.removeTemporary()
    }

    /// Quitting with unsaved annotations asks first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Features.annotate?.hasUnsavedChanges == true else { return .terminateNow }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Quit with unsaved annotations?"
        alert.informativeText = "Changes you haven't saved in Annotate will be lost."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "facet" {
                URLSchemeHandler.handle(url)
            } else if url.isFileURL {
                CaptureCoordinator.shared.open(fileURL: url)
            }
        }
    }
}

/// The app's main menu: only visible while a Facet window is in front, but it is what makes ⌘Z,
/// ⌘C, ⌘V and friends work in those windows.
enum MainMenu {
    static func install() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Facet", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(ClosureMenuItem(title: "Settings…", keyEquivalent: ",") { SettingsWindowController.shared.show() })
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Facet", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Facet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(ClosureMenuItem(title: "Open…", keyEquivalent: "o") { CaptureCoordinator.shared.openFilePanel() })
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}

/// facet:// links, for Shortcuts, Raycast, Alfred and scripts.
///
///     facet://capture-area?action=copy        (action: overlay, copy, save, annotate, pin)
///     facet://capture-previous-area  facet://capture-fullscreen  facet://capture-window
///     facet://all-in-one  facet://self-timer?seconds=5  facet://scrolling-capture
///     facet://capture-text  facet://record-screen  facet://record-gif  facet://stop-recording
///     facet://open-annotate?filepath=/path/image.png  facet://pin?filepath=/path/image.png
///     facet://add-quick-access-overlay?filepath=/path/image.png
///     facet://open-history  facet://toggle-desktop-icons  facet://open-settings
enum URLSchemeHandler {
    static func handle(_ url: URL) {
        guard Prefs.urlSchemeEnabled else { return }
        let command = (url.host ?? url.path).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
            uniquingKeysWith: { _, last in last }
        )
        let action = query["action"].flatMap(AfterCaptureAction.init(rawValue:))
        let file = query["filepath"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let capture = CaptureCoordinator.shared

        switch command {
        case "capture-area": capture.captureArea(action: action)
        case "capture-previous-area": capture.capturePreviousArea(action: action)
        case "capture-fullscreen": capture.captureFullscreen(action: action)
        case "capture-window": capture.captureWindow(action: action)
        case "all-in-one": capture.allInOne()
        case "self-timer": capture.selfTimer(seconds: Int(query["seconds"] ?? "") ?? Prefs.selfTimerSeconds)
        case "scrolling-capture": capture.scrollingCapture()
        case "capture-text": capture.captureText()
        case "record-screen": capture.record(format: .video)
        case "record-gif": capture.record(format: .gif)
        case "stop-recording": Features.recording?.stop()
        case "open-annotate":
            if let file { capture.open(fileURL: file) } else { capture.openFilePanel() }
        case "pin":
            if let file, let loaded = CGImage.load(from: file) {
                PinController.shared.pin(image: loaded.image, scale: loaded.scale)
            } else {
                capture.pinClipboard()
            }
        case "add-quick-access-overlay":
            guard let file, let loaded = CGImage.load(from: file),
                  let item = HistoryStore.shared.add(image: loaded.image, scale: loaded.scale, kind: .imported) else { return }
            QuickAccessController.shared.show(item)
        case "open-history": HistoryWindowController.shared.show()
        case "toggle-desktop-icons": DesktopIcons.shared.toggle()
        case "open-settings": SettingsWindowController.shared.show()
        default:
            Toast.error("Unknown Facet link", detail: url.absoluteString)
        }
    }
}
