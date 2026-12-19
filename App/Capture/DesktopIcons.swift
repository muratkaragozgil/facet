import AppKit

/// Hides desktop icons (and widgets) by laying a copy of the wallpaper just above them. Finder is
/// never touched. The cover windows are Facet's own, so captures keep them in on purpose.
final class DesktopIcons {
    static let shared = DesktopIcons()

    /// Hidden from the menu (stays until shown again).
    private(set) var isHiddenByUser = false
    /// Hidden for a capture or recording.
    private var temporaryHolds = 0
    private var covers: [NSWindow] = []
    private var screenObserver: NSObjectProtocol?

    var isHidden: Bool { !covers.isEmpty }
    var coverWindows: [NSWindow] { covers }

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isHidden else { return }
            self.removeCovers()
            self.showCovers {}
        }
    }

    func toggle() {
        isHiddenByUser.toggle()
        update {}
    }

    /// Hides the icons for a capture; calls `ready` once the covers are on screen.
    func beginTemporaryHide(_ ready: @escaping () -> Void) {
        temporaryHolds += 1
        update(ready)
    }

    func endTemporaryHide() {
        temporaryHolds = max(0, temporaryHolds - 1)
        update {}
    }

    private func update(_ done: @escaping () -> Void) {
        let shouldHide = isHiddenByUser || temporaryHolds > 0
        if shouldHide && covers.isEmpty {
            showCovers(done)
        } else {
            if !shouldHide { removeCovers() }
            done()
        }
    }

    private func showCovers(_ done: @escaping () -> Void) {
        let screens = NSScreen.screens
        Task {
            var images: [CGDirectDisplayID: CGImage] = [:]
            for screen in screens {
                if let image = await ScreenCaptureService.shared.wallpaper(displayID: screen.displayID) {
                    images[screen.displayID] = image
                }
            }
            let found = images
            await MainActor.run {
                self.removeCovers()
                guard self.isHiddenByUser || self.temporaryHolds > 0 else { done(); return }
                for screen in NSScreen.screens {
                    guard let image = found[screen.displayID] else { continue }
                    self.covers.append(self.makeCover(screen: screen, image: image))
                }
                // Give the window server a frame to show them before a capture starts.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { done() }
            }
        }
    }

    private func makeCover(screen: NSScreen, image: CGImage) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.ignoresMouseEvents = true
        window.isOpaque = true
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resizeAspectFill
        window.contentView = view
        window.orderFront(nil)
        return window
    }

    private func removeCovers() {
        covers.forEach { $0.orderOut(nil) }
        covers.removeAll()
    }
}
