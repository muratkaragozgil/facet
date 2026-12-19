import AppKit
import AVFoundation
import ApplicationServices

/// The macOS permissions Facet uses, and where to send the user for each.
enum Permissions {
    // MARK: Screen Recording (required for everything)

    static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// Returns true when Screen Recording is allowed. Otherwise asks macOS (which shows its prompt
    /// the first time) and explains where to turn it on.
    @discardableResult
    static func ensureScreenRecording() -> Bool {
        if hasScreenRecording { return true }
        CGRequestScreenCaptureAccess()
        let alert = NSAlert()
        alert.messageText = "Facet needs Screen Recording permission"
        alert.informativeText = """
        Turn Facet on in System Settings → Privacy & Security → Screen & System Audio Recording. \
        macOS may ask you to quit and reopen Facet afterwards.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Relaunch Facet")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: openScreenRecordingSettings()
        case .alertSecondButtonReturn: relaunch()
        default: break
        }
        return false
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    // MARK: Accessibility (keystroke overlay, auto-scroll)

    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    /// Shows macOS's prompt that leads to the Accessibility list.
    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    /// Returns true when Accessibility is allowed; otherwise explains why `feature` needs it.
    @discardableResult
    static func ensureAccessibility(for feature: String) -> Bool {
        if hasAccessibility { return true }
        let alert = NSAlert()
        alert.messageText = "\(feature) needs Accessibility permission"
        alert.informativeText = "Turn Facet on in System Settings → Privacy & Security → Accessibility, then try again."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            requestAccessibility()
            openAccessibilitySettings()
        }
        return false
    }

    // MARK: Camera and microphone

    static func camera(_ completion: @escaping (Bool) -> Void) { request(.video, completion) }
    static func microphone(_ completion: @escaping (Bool) -> Void) { request(.audio, completion) }

    static var cameraStatus: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }
    static var microphoneStatus: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    private static func request(_ type: AVMediaType, _ completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: type) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        default:
            completion(false)
            let alert = NSAlert()
            alert.messageText = type == .video ? "Facet can't use the camera" : "Facet can't use the microphone"
            alert.informativeText = "Allow it in System Settings → Privacy & Security → \(type == .video ? "Camera" : "Microphone")."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Not Now")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_\(type == .video ? "Camera" : "Microphone")")
            }
        }
    }

    // MARK: Helpers

    private static func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }

    /// Quits and opens Facet again (macOS applies a new Screen Recording permission on relaunch).
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
