import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noPermission
    case displayNotFound
    case windowNotFound
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noPermission: return "Facet doesn't have Screen Recording permission."
        case .displayNotFound: return "That display is no longer connected."
        case .windowNotFound: return "That window is gone."
        case .failed(let reason): return reason
        }
    }
}

/// ScreenCaptureKit, the way Facet uses it: screenshots of displays, areas and windows, and the
/// content filters recordings start from. Facet's own windows are always left out, except the
/// desktop-icon covers and whatever the caller asks to keep (the recording overlays).
final class ScreenCaptureService {
    static let shared = ScreenCaptureService()

    func content(onScreenOnly: Bool = true) async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: onScreenOnly)
        } catch {
            if !CGPreflightScreenCaptureAccess() { throw CaptureError.noPermission }
            throw error
        }
    }

    /// A display filter that leaves out Facet's windows, keeping `including` and the desktop-icon covers.
    func displayFilter(
        displayID: CGDirectDisplayID,
        including ownWindows: [NSWindow] = [],
        content existing: SCShareableContent? = nil
    ) async throws -> (filter: SCContentFilter, display: SCDisplay) {
        let content: SCShareableContent
        if let existing { content = existing } else { content = try await self.content() }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayNotFound
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == pid }
        let keepIDs = await MainActor.run {
            Set((ownWindows + DesktopIcons.shared.coverWindows).map { CGWindowID($0.windowNumber) })
        }
        let keep = content.windows.filter { keepIDs.contains($0.windowID) }
        return (SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: keep), display)
    }

    /// Finds the ScreenCaptureKit windows for some of Facet's own windows.
    func scWindows(for windows: [NSWindow]) async throws -> [SCWindow] {
        let ids = await MainActor.run { Set(windows.map { CGWindowID($0.windowNumber) }) }
        return try await content().windows.filter { ids.contains($0.windowID) }
    }

    /// Captures a display, or an area of it (`rect` in display-local points, origin top-left).
    func capture(
        displayID: CGDirectDisplayID,
        rect: CGRect? = nil,
        showsCursor: Bool = false,
        including ownWindows: [NSWindow] = []
    ) async throws -> (image: CGImage, scale: CGFloat) {
        let (filter, display) = try await displayFilter(displayID: displayID, including: ownWindows)
        let scale = CGFloat(filter.pointPixelScale)
        let bounds = CGRect(origin: .zero, size: display.frame.size)
        let area = (rect ?? bounds).intersection(bounds)
        guard area.width >= 1, area.height >= 1 else { throw CaptureError.failed("The area is outside the display.") }
        let config = SCStreamConfiguration()
        if rect != nil { config.sourceRect = area }
        config.width = max(1, Int((area.width * scale).rounded()))
        config.height = max(1, Int((area.height * scale).rounded()))
        config.showsCursor = showsCursor
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (image, scale)
    }

    func capture(region: CaptureRegion, showsCursor: Bool = false) async throws -> (image: CGImage, scale: CGFloat) {
        try await capture(displayID: region.displayID, rect: region.rect, showsCursor: showsCursor)
    }

    /// Captures one window by itself, even where other windows cover it. The image has the
    /// window's rounded corners as transparency and no shadow (add one with BackgroundRenderer).
    func captureWindow(_ windowID: CGWindowID) async throws -> (image: CGImage, scale: CGFloat) {
        let content = try await self.content(onScreenOnly: false)
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw CaptureError.windowNotFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let size = filter.contentRect.size
        let config = SCStreamConfiguration()
        config.width = max(1, Int((size.width * scale).rounded()))
        config.height = max(1, Int((size.height * scale).rounded()))
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        config.showsCursor = false
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (image, scale)
    }

    /// Every display, captured at once (for the frozen screen and the magnifier).
    func snapshotAllDisplays(showsCursor: Bool = false) async -> [CGDirectDisplayID: (image: CGImage, scale: CGFloat)] {
        let ids = await MainActor.run { NSScreen.screens.map(\.displayID) }
        return await withTaskGroup(of: (CGDirectDisplayID, (image: CGImage, scale: CGFloat)?).self) { group in
            for id in ids {
                group.addTask { (id, try? await self.capture(displayID: id, showsCursor: showsCursor)) }
            }
            var result: [CGDirectDisplayID: (image: CGImage, scale: CGFloat)] = [:]
            for await (id, shot) in group {
                if let shot { result[id] = shot }
            }
            return result
        }
    }

    /// The desktop picture of a display, without icons or windows.
    func wallpaper(displayID: CGDirectDisplayID) async -> CGImage? {
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
           let display = content.displays.first(where: { $0.displayID == displayID }) {
            let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
            let wallpapers = content.windows.filter { $0.windowLayer < iconLevel && $0.frame.intersects(display.frame) }
            if !wallpapers.isEmpty {
                let filter = SCContentFilter(display: display, including: wallpapers)
                let scale = CGFloat(filter.pointPixelScale)
                let config = SCStreamConfiguration()
                config.width = Int(display.frame.width * scale)
                config.height = Int(display.frame.height * scale)
                config.showsCursor = false
                config.captureResolution = .best
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                    return image
                }
            }
        }
        let url = await MainActor.run { () -> URL? in
            guard let screen = NSScreen.with(displayID: displayID) else { return nil }
            return NSWorkspace.shared.desktopImageURL(for: screen)
        }
        guard let url else { return nil }
        return CGImage.load(from: url)?.image
    }
}
