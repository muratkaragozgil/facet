import AppKit
import ServiceManagement
import SwiftUI

/// First launch: what Facet is, the permissions it needs, and taking over ⇧⌘3/4/5.
final class OnboardingWindowController: NSWindowController {
    static let shared = OnboardingWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 620),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.center()
        super.init(window: window)
        window.contentView = NSHostingView(rootView: OnboardingView { [weak self] in
            Prefs.didOnboard = true
            self?.window?.close()
        })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        guard let window else { return }
        AppActivation.track(window)
    }
}

private struct OnboardingView: View {
    let done: () -> Void
    @State private var screenRecording = Permissions.hasScreenRecording
    @State private var accessibility = Permissions.hasAccessibility
    @State private var systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .padding(.top, 34)
            VStack(spacing: 6) {
                Text("Welcome to Facet").font(.system(size: 26, weight: .bold))
                Text("Screenshots, recordings and annotations, from the menu bar.")
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                step(
                    icon: "rectangle.dashed.badge.record", title: "Screen Recording",
                    detail: "Required to capture anything. macOS may ask you to reopen Facet after allowing it.",
                    ok: screenRecording, button: "Allow…"
                ) {
                    Permissions.ensureScreenRecording()
                    screenRecording = Permissions.hasScreenRecording
                }
                step(
                    icon: "command", title: "Use ⇧⌘3, ⇧⌘4 and ⇧⌘5",
                    detail: "Turns off macOS's own screenshot shortcuts so Facet gets them. You can turn them back on in Settings.",
                    ok: !systemShortcutsOn, button: "Turn Off macOS Shortcuts"
                ) {
                    SystemScreenshotShortcuts.setEnabled(false)
                    systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
                }
                step(
                    icon: "accessibility", title: "Accessibility (optional)",
                    detail: "Only for showing keystrokes in recordings and auto-scrolling in Scrolling Capture.",
                    ok: accessibility, button: "Allow…"
                ) {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }
                HStack {
                    Image(systemName: "power").frame(width: 28).foregroundStyle(Color.accentColor)
                    Toggle("Open Facet at login", isOn: $launchAtLogin)
                        .onChange(of: launchAtLogin) { _, value in
                            if value { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    Spacer()
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
            }
            .padding(.horizontal, 28)

            Spacer()
            HStack {
                Text("Facet lives in the menu bar: click its icon for every capture mode.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Start Using Facet", action: done)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
        .frame(width: 560, height: 620)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenRecording = Permissions.hasScreenRecording
            accessibility = Permissions.hasAccessibility
            systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
        }
    }

    private func step(icon: String, title: String, detail: String, ok: Bool, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .frame(width: 28)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if ok {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
            } else {
                Button(button, action: action)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }
}
