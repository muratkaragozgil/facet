import AppKit

/// Facet lives in the menu bar. While one of its real windows (Annotate, Settings, History, the
/// video editor, Studio) is open it also shows in the Dock and the app switcher, so you can get
/// back to it; when the last one closes it goes back to the menu bar only.
enum AppActivation {
    private static var windows: [ObjectIdentifier: NSObjectProtocol] = [:]

    /// Call once when a document-like window is shown. Safe to call again for the same window.
    static func track(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        if windows[id] == nil {
            windows[id] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in
                untrack(id)
            }
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private static func untrack(_ id: ObjectIdentifier) {
        if let token = windows.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(token)
        }
        if windows.isEmpty {
            // Let the window finish closing before the app leaves the Dock.
            DispatchQueue.main.async {
                if windows.isEmpty { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    /// Brings Facet forward for a modal panel or alert without adding a Dock icon.
    static func activate() {
        NSApp.activate(ignoringOtherApps: true)
    }
}
