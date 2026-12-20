import AppKit
import AVFoundation
import ServiceManagement
import SwiftUI

/// The Settings window, laid out like the system's own: one toolbar button per
/// pane (symbol over label), and the window titled after the pane shown.
///
/// The panes are SwiftUI, hosted one per tab of an `NSTabViewController`. A
/// SwiftUI `TabView` is not used: since macOS 26 it moves its tabs into the
/// title bar as one segmented control, which is too wide for six labeled tabs
/// and collapses to a lone overflow (») button.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private static let paneSize = NSSize(width: 680, height: 600)

    private init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        Self.addPane(GeneralSettings(), title: "General", symbol: "gearshape", to: tabs)
        Self.addPane(ShortcutSettings(), title: "Shortcuts", symbol: "command", to: tabs)
        Self.addPane(ScreenshotSettings(), title: "Screenshots", symbol: "camera.viewfinder", to: tabs)
        Self.addPane(RecordingSettings(), title: "Recording", symbol: "record.circle", to: tabs)
        Self.addPane(OverlaySettings(), title: "Quick Access", symbol: "rectangle.stack", to: tabs)
        Self.addPane(AdvancedSettings(), title: "Advanced", symbol: "slider.horizontal.3", to: tabs)

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.setContentSize(Self.paneSize)
        window.center()
        // A new name: frames saved under the old one were for the old layout.
        window.setFrameAutosaveName("FacetSettings")
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        guard let window else { return }
        AppActivation.track(window)
    }

    private static func addPane<Pane: View>(_ pane: Pane, title: String, symbol: String, to tabs: NSTabViewController) {
        let host = NSHostingController(rootView: pane.frame(width: paneSize.width, height: paneSize.height))
        host.title = title
        host.preferredContentSize = paneSize
        let item = NSTabViewItem(viewController: host)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        tabs.addTabViewItem(item)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @AppStorage(PrefKey.playSounds) private var playSounds = true
    @AppStorage(PrefKey.showMenuBarIcon) private var showMenuBarIcon = true
    @AppStorage(PrefKey.afterCaptureOverlay) private var afterOverlay = true
    @AppStorage(PrefKey.afterCaptureCopy) private var afterCopy = false
    @AppStorage(PrefKey.afterCaptureSave) private var afterSave = false
    @AppStorage(PrefKey.afterCaptureAnnotate) private var afterAnnotate = false
    @AppStorage(PrefKey.afterCapturePin) private var afterPin = false
    @AppStorage(PrefKey.afterCapturePasteOnce) private var afterPasteOnce = true
    @AppStorage(PrefKey.afterRecordingOverlay) private var recOverlay = true
    @AppStorage(PrefKey.afterRecordingCopy) private var recCopy = false
    @AppStorage(PrefKey.afterRecordingSave) private var recSave = false
    @AppStorage(PrefKey.fileNameTemplate) private var template = "{type} {date} at {time}"
    @AppStorage(PrefKey.askForName) private var askForName = false
    @AppStorage(PrefKey.imageFormat) private var format = ImageFormat.png.rawValue
    @AppStorage(PrefKey.jpegQuality) private var quality = 0.9
    @AppStorage(PrefKey.scaleRetinaTo1x) private var scale1x = false
    @AppStorage(PrefKey.convertToSRGB) private var srgb = false
    @AppStorage(PrefKey.addRetinaSuffix) private var retinaSuffix = false
    @State private var saveLocation = Prefs.saveLocationURL.path
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
    @State private var screenRecording = Permissions.hasScreenRecording
    @State private var accessibility = Permissions.hasAccessibility

    var body: some View {
        Form {
            Section {
                Toggle("Open Facet at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in
                        do {
                            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            Toast.error("Couldn't change login item", detail: error.localizedDescription)
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Toggle("Play sounds", isOn: $playSounds)
                Toggle("Show Facet in the menu bar", isOn: $showMenuBarIcon)
                    .onChange(of: showMenuBarIcon) { _, _ in MenuBarController.shared.updateVisibility() }
            } footer: {
                Text("With the icon hidden, the shortcuts keep working, and it comes back while you record. To return here, open Facet again from Spotlight, Raycast or the Applications folder. You can also ⌘-drag the icon out of the menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("macOS screenshot shortcuts") {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: systemShortcutsOn ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .foregroundStyle(systemShortcutsOn ? .orange : .green)
                    Text(systemShortcutsOn
                         ? "macOS still owns ⇧⌘3, ⇧⌘4 and ⇧⌘5, so Facet can't use them."
                         : "macOS's own screenshot shortcuts are off; ⇧⌘3, ⇧⌘4 and ⇧⌘5 open Facet.")
                    Spacer()
                }
                HStack {
                    if systemShortcutsOn {
                        Button("Turn Off macOS Screenshot Shortcuts") {
                            SystemScreenshotShortcuts.setEnabled(false)
                            systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Turn macOS Shortcuts Back On") {
                            SystemScreenshotShortcuts.setEnabled(true)
                            systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
                        }
                    }
                    Spacer()
                    Text("If a shortcut still opens the macOS tool, log out and back in.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("After a screenshot") {
                Toggle("Show Quick Access Overlay", isOn: $afterOverlay)
                Toggle("Copy to clipboard", isOn: $afterCopy)
                Toggle("Save to the save location", isOn: $afterSave)
                Toggle("Open in Annotate", isOn: $afterAnnotate)
                Toggle("Pin to the screen", isOn: $afterPin)
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Area and window captures: copy, then delete once pasted", isOn: $afterPasteOnce)
                    Text("The capture goes to the clipboard and its card shows. Pasting it closes the card and deletes it; closing the card deletes it too. Save, Annotate or Pin on the card keeps it. The choices above then apply to full-screen captures only.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("After a recording") {
                Toggle("Show Quick Access Overlay", isOn: $recOverlay)
                Toggle("Copy file to clipboard", isOn: $recCopy)
                Toggle("Save to the save location", isOn: $recSave)
            }

            Section("Files") {
                LabeledContent("Save to") {
                    HStack {
                        Text((saveLocation as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…") { chooseFolder() }
                    }
                }
                TextField("File name", text: $template)
                Text("Example: \(FileNamer.baseName(kind: .area, template: template)).\(ImageFormat(rawValue: format)?.fileExtension ?? "png")  ·  Tokens: {type} {date} {time} {yyyy} {MM} {dd} {HH} {mm} {ss} {counter} {width} {height}")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Ask for a name when saving", isOn: $askForName)
                Picker("Image format", selection: $format) {
                    ForEach(ImageFormat.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if ImageFormat(rawValue: format)?.isLossy == true {
                    LabeledContent("Quality") {
                        HStack {
                            Slider(value: $quality, in: 0.3...1)
                            Text("\(Int(quality * 100))%").monospacedDigit().frame(width: 40)
                        }
                    }
                }
                Toggle("Scale Retina screenshots to 1x", isOn: $scale1x)
                Toggle("Convert colors to sRGB", isOn: $srgb)
                Toggle("Add @2x to Retina file names", isOn: $retinaSuffix)
            }

            Section("Permissions") {
                PermissionRow(title: "Screen Recording", detail: "Required for every capture.", granted: screenRecording) {
                    Permissions.ensureScreenRecording()
                    screenRecording = Permissions.hasScreenRecording
                }
                PermissionRow(title: "Accessibility", detail: "Keystroke overlay and auto-scroll.", granted: accessibility) {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            systemShortcutsOn = SystemScreenshotShortcuts.areEnabled
            screenRecording = Permissions.hasScreenRecording
            accessibility = Permissions.hasAccessibility
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = Prefs.saveLocationURL
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            Prefs.saveLocationURL = url
            saveLocation = url.path
        }
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let request: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(granted ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted { Button("Allow…", action: request) }
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutSettings: View {
    @State private var refresh = 0

    var body: some View {
        Form {
            ForEach(FacetAction.shortcutGroups, id: \.0) { group in
                Section(group.0) {
                    ForEach(group.1) { action in
                        LabeledContent {
                            ShortcutRecorder(action: action).frame(width: 160, height: 24)
                        } label: {
                            Label(action.title, systemImage: action.symbol)
                        }
                    }
                }
            }
            Section {
                HStack {
                    Text("In the overlay: Space switches to window capture, Shift keeps a square, Option draws from the center, arrow keys move by a point.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") { HotkeyCenter.shared.resetToDefaults() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Screenshots

private struct ScreenshotSettings: View {
    @AppStorage(PrefKey.freezeScreen) private var freeze = true
    @AppStorage(PrefKey.showMagnifier) private var magnifier = true
    @AppStorage(PrefKey.showCrosshair) private var crosshair = true
    @AppStorage(PrefKey.captureCursor) private var cursor = false
    @AppStorage(PrefKey.hideDesktopIconsWhileCapturing) private var hideIcons = false
    @AppStorage(PrefKey.selfTimerSeconds) private var timer = 5
    @AppStorage(PrefKey.windowShadow) private var shadow = true
    @AppStorage(PrefKey.windowBackground) private var background = WindowBackgroundMode.transparent.rawValue
    @AppStorage(PrefKey.windowPadding) private var padding = 56.0
    @AppStorage(PrefKey.windowBackgroundColor) private var colorHex = "#7C3AED"
    @AppStorage(PrefKey.windowGradient) private var gradient = 0
    @AppStorage(PrefKey.rememberAllInOneSelection) private var rememberAllInOne = true
    @AppStorage(PrefKey.ocrKeepLineBreaks) private var keepLineBreaks = true

    var body: some View {
        Form {
            Section("Selecting") {
                Toggle(isOn: $freeze) {
                    Text("Freeze the screen while selecting")
                    Text("The shot is the screen as it was when you pressed the shortcut, so tooltips, hover states and open menus stay in it.")
                }
                Toggle("Show magnifier", isOn: $magnifier)
                Toggle("Show crosshair lines", isOn: $crosshair)
                Toggle("Include the pointer in screenshots", isOn: $cursor)
                Toggle("Hide desktop icons while capturing", isOn: $hideIcons)
                Toggle("All-In-One remembers the last selection", isOn: $rememberAllInOne)
                Picker("Self-timer", selection: $timer) {
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            }

            Section("Window screenshots") {
                Toggle("Shadow", isOn: $shadow)
                Picker("Background", selection: $background) {
                    ForEach(WindowBackgroundMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if background != WindowBackgroundMode.transparent.rawValue {
                    LabeledContent("Padding") {
                        HStack {
                            Slider(value: $padding, in: 0...200)
                            Text("\(Int(padding)) pt").monospacedDigit().frame(width: 48)
                        }
                    }
                }
                if background == WindowBackgroundMode.color.rawValue {
                    ColorPicker("Color", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: colorHex) ?? .systemPurple) },
                        set: { colorHex = NSColor($0).hexString }
                    ), supportsOpacity: false)
                }
                if background == WindowBackgroundMode.gradient.rawValue {
                    GradientPicker(selection: $gradient)
                }
            }

            Section("Capture Text") {
                Toggle("Keep line breaks", isOn: $keepLineBreaks)
                Text("Text and QR codes are recognized on this Mac; nothing is uploaded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// The gradient presets as swatches.
struct GradientPicker: View {
    @Binding var selection: Int

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 8), count: 10), spacing: 8) {
            ForEach(GradientPresets.all) { preset in
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: preset.colors.map { Color(nsColor: $0.nsColor) }, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 30)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selection == preset.id ? Color.accentColor : .clear, lineWidth: 2.5))
                    .help(preset.name)
                    .onTapGesture { selection = preset.id }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Recording

private struct RecordingSettings: View {
    @AppStorage(PrefKey.recordFPS) private var fps = 30
    @AppStorage(PrefKey.recordQuality) private var quality = VideoQuality.high.rawValue
    @AppStorage(PrefKey.recordMaxResolution) private var maxResolution = MaxVideoResolution.original.rawValue
    @AppStorage(PrefKey.recordCodec) private var codec = VideoCodec.h264.rawValue
    @AppStorage(PrefKey.recordShowCursor) private var showCursor = true
    @AppStorage(PrefKey.recordHighlightClicks) private var clicks = false
    @AppStorage(PrefKey.clickColor) private var clickColor = "#FFCC00"
    @AppStorage(PrefKey.clickStyle) private var clickStyle = ClickHighlightStyle.filled.rawValue
    @AppStorage(PrefKey.clickSize) private var clickSize = 36.0
    @AppStorage(PrefKey.recordShowKeystrokes) private var keystrokes = false
    @AppStorage(PrefKey.keystrokePosition) private var keyPosition = KeystrokePosition.bottomCenter.rawValue
    @AppStorage(PrefKey.keystrokeTheme) private var keyTheme = HUDTheme.dark.rawValue
    @AppStorage(PrefKey.keystrokeOnlyShortcuts) private var onlyShortcuts = false
    @AppStorage(PrefKey.recordMicrophone) private var microphone = false
    @AppStorage(PrefKey.microphoneID) private var microphoneID = ""
    @AppStorage(PrefKey.recordSystemAudio) private var systemAudio = false
    @AppStorage(PrefKey.recordMonoAudio) private var mono = false
    @AppStorage(PrefKey.recordCamera) private var camera = false
    @AppStorage(PrefKey.cameraID) private var cameraID = ""
    @AppStorage(PrefKey.cameraShape) private var cameraShape = CameraShape.circle.rawValue
    @AppStorage(PrefKey.cameraSize) private var cameraSize = CameraSize.medium.rawValue
    @AppStorage(PrefKey.recordCountdown) private var countdown = true
    @AppStorage(PrefKey.countdownSeconds) private var countdownSeconds = 3
    @AppStorage(PrefKey.recordDimOutside) private var dim = true
    @AppStorage(PrefKey.recordHideDesktopIcons) private var hideIcons = false
    @AppStorage(PrefKey.recordStudioData) private var studioData = true
    @AppStorage(PrefKey.gifFPS) private var gifFPS = 15
    @AppStorage(PrefKey.gifMaxWidth) private var gifWidth = 960

    private var microphones: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }

    private var cameras: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
    }

    var body: some View {
        Form {
            Section("Video") {
                Picker("Frame rate", selection: $fps) {
                    ForEach([24, 30, 60], id: \.self) { Text("\($0) fps").tag($0) }
                }
                Picker("Quality", selection: $quality) {
                    ForEach(VideoQuality.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Maximum resolution", selection: $maxResolution) {
                    ForEach(MaxVideoResolution.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Codec", selection: $codec) {
                    ForEach(VideoCodec.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Countdown before recording", isOn: $countdown)
                if countdown {
                    Stepper("Countdown: \(countdownSeconds) s", value: $countdownSeconds, in: 1...10)
                }
                Toggle("Dim the screen outside the recorded area", isOn: $dim)
                Toggle("Hide desktop icons while recording", isOn: $hideIcons)
                Toggle("Record pointer data for Studio", isOn: $studioData)
                    .help("Studio uses it for smart zooms, a smoothed cursor and click effects.")
            }

            Section("Pointer") {
                Toggle("Show the pointer", isOn: $showCursor)
                Toggle("Highlight clicks", isOn: $clicks)
                if clicks {
                    ColorPicker("Click color", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: clickColor) ?? .systemYellow) },
                        set: { clickColor = NSColor($0).hexString }
                    ), supportsOpacity: false)
                    Picker("Click style", selection: $clickStyle) {
                        ForEach(ClickHighlightStyle.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    LabeledContent("Click size") { Slider(value: $clickSize, in: 20...80) }
                }
            }

            Section("Keystrokes") {
                Toggle("Show keystrokes", isOn: $keystrokes)
                    .onChange(of: keystrokes) { _, on in
                        if on, !Permissions.hasAccessibility { Permissions.ensureAccessibility(for: "Showing keystrokes") }
                    }
                if keystrokes {
                    Picker("Position", selection: $keyPosition) {
                        ForEach(KeystrokePosition.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("Style", selection: $keyTheme) {
                        ForEach(HUDTheme.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Toggle("Only shortcuts (keys with ⌘, ⌥ or ⌃)", isOn: $onlyShortcuts)
                }
            }

            Section("Audio") {
                Toggle("Record microphone", isOn: $microphone)
                if microphone {
                    Picker("Microphone", selection: $microphoneID) {
                        Text("System default").tag("")
                        ForEach(microphones, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                }
                Toggle("Record computer audio", isOn: $systemAudio)
                Toggle("Mono audio", isOn: $mono)
            }

            Section("Camera") {
                Toggle("Show camera", isOn: $camera)
                if camera {
                    Picker("Camera", selection: $cameraID) {
                        Text("System default").tag("")
                        ForEach(cameras, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                    Picker("Shape", selection: $cameraShape) {
                        ForEach(CameraShape.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("Size", selection: $cameraSize) {
                        ForEach(CameraSize.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                }
            }

            Section("GIF") {
                Picker("Frame rate", selection: $gifFPS) {
                    ForEach([10, 15, 20, 25], id: \.self) { Text("\($0) fps").tag($0) }
                }
                Picker("Maximum width", selection: $gifWidth) {
                    ForEach([480, 640, 800, 960, 1280], id: \.self) { Text("\($0) px").tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Quick Access

private struct OverlaySettings: View {
    @AppStorage(PrefKey.overlayCorner) private var corner = OverlayCorner.bottomLeft.rawValue
    @AppStorage(PrefKey.overlaySize) private var size = OverlaySize.medium.rawValue
    @AppStorage(PrefKey.overlayAutoClose) private var autoClose = false
    @AppStorage(PrefKey.overlayAutoCloseSeconds) private var seconds = 15
    @AppStorage(PrefKey.overlayCloseAfterAction) private var closeAfter = true
    @AppStorage(PrefKey.historyRetention) private var retention = HistoryRetention.month.rawValue

    var body: some View {
        Form {
            Section("Quick Access Overlay") {
                Picker("Position", selection: $corner) {
                    ForEach(OverlayCorner.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Size", selection: $size) {
                    ForEach(OverlaySize.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Close automatically", isOn: $autoClose)
                if autoClose {
                    Stepper("After \(seconds) seconds", value: $seconds, in: 3...120, step: 1)
                }
                Toggle("Close after copying, saving or dragging", isOn: $closeAfter)
                Text("Hover a card for Copy and Save, drag it into any app, swipe it sideways to close, double-click to edit. ⌘C, ⌘S, ⌘E, ⌘P and ⌘W work on the card you clicked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Capture History") {
                Picker("Keep captures for", selection: $retention) {
                    ForEach(HistoryRetention.allCases) { Text($0.title).tag($0.rawValue) }
                }
                HStack {
                    Button("Open Capture History") { HistoryWindowController.shared.show() }
                    Button("Show Folder") { NSWorkspace.shared.open(HistoryStore.folder) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Advanced

private struct AdvancedSettings: View {
    @AppStorage(PrefKey.urlSchemeEnabled) private var urlScheme = true
    @State private var confirmReset = false

    private let links = [
        "facet://capture-area?action=copy", "facet://capture-fullscreen", "facet://capture-window",
        "facet://capture-previous-area", "facet://all-in-one", "facet://self-timer?seconds=5",
        "facet://scrolling-capture", "facet://capture-text", "facet://record-screen", "facet://record-gif",
        "facet://stop-recording", "facet://open-annotate?filepath=/path/to/image.png",
        "facet://pin?filepath=/path/to/image.png", "facet://open-history", "facet://toggle-desktop-icons",
    ]

    var body: some View {
        Form {
            Section("Automation") {
                Toggle("Allow facet:// links (Shortcuts, Raycast, scripts)", isOn: $urlScheme)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(links, id: \.self) { link in
                        Text(link).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    Text("action= can be overlay, copy, save, annotate or pin.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            Section("Reset") {
                Button("Reset All Settings…", role: .destructive) { confirmReset = true }
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                LabeledContent("Captures are kept in", value: (HistoryStore.folder.path as NSString).abbreviatingWithTildeInPath)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset every setting to its default?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) {
                if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
                Prefs.register()
                Prefs.didOnboard = true
                HotkeyCenter.shared.resetToDefaults()
            }
        } message: {
            Text("Your captures and saved files are not touched.")
        }
    }
}
