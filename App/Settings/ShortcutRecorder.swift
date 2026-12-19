import AppKit
import SwiftUI

/// A field that records a global shortcut: click, press the keys; Delete clears, Esc cancels.
final class ShortcutRecorderField: NSView {
    var action: FacetAction? { didSet { refresh() } }
    private var recording = false { didSet { refresh() } }
    private var monitor: Any?
    private let label = NSTextField(labelWithString: "")
    private let clearButton = NSButton()
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear")
        clearButton.isBordered = false
        clearButton.bezelStyle = .regularSquare
        clearButton.imagePosition = .imageOnly
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clear)
        clearButton.toolTip = "Remove shortcut"
        addSubview(clearButton)
        observer = NotificationCenter.default.addObserver(forName: HotkeyCenter.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        stopRecording()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }

    override func layout() {
        super.layout()
        clearButton.frame = NSRect(x: bounds.maxX - 22, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: 6, y: (bounds.height - height) / 2, width: bounds.width - 30, height: height)
    }

    private func refresh() {
        let combo = action.flatMap { HotkeyCenter.shared.combo(for: $0) }
        if recording {
            label.stringValue = "Type shortcut…"
            label.textColor = .controlAccentColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
        } else {
            label.stringValue = combo?.displayString ?? "Record Shortcut"
            label.textColor = combo == nil ? .placeholderTextColor : .labelColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        }
        clearButton.isHidden = combo == nil || recording
    }

    override func mouseDown(with event: NSEvent) {
        recording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        guard !recording else { return }
        recording = true
        HotkeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.recording else { return event }
            self.handle(event)
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            HotkeyCenter.shared.resume()
        }
    }

    private func handle(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(event.keyCode) {
        case 53: // Esc
            stopRecording()
        case 51 where modifiers.isEmpty, 117 where modifiers.isEmpty: // Delete
            stopRecording()
            if let action { HotkeyCenter.shared.set(nil, for: action) }
        default:
            let functionKeys: Set<Int> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
            let isFunctionKey = functionKeys.contains(Int(event.keyCode))
            guard !modifiers.isEmpty || isFunctionKey else {
                NSSound.beep()
                return
            }
            stopRecording()
            if let action { HotkeyCenter.shared.set(KeyCombo(keyCode: Int(event.keyCode), modifiers: modifiers), for: action) }
        }
    }

    @objc private func clear() {
        if let action { HotkeyCenter.shared.set(nil, for: action) }
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let action: FacetAction

    func makeNSView(context: Context) -> ShortcutRecorderField {
        let field = ShortcutRecorderField(frame: NSRect(x: 0, y: 0, width: 150, height: 24))
        field.action = action
        return field
    }

    func updateNSView(_ nsView: ShortcutRecorderField, context: Context) {
        nsView.action = action
    }
}
