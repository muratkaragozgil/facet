import AppKit
import Carbon.HIToolbox

/// One key press, described the way the keystroke overlay and the Studio log show it.
struct RecKeystroke {
    /// Modifier symbols in Apple's order: ⌃ ⌥ ⇧ ⌘.
    var modifiers: [String]
    /// The key: "4", "A", "↩", "Space", "F5"…
    var key: String
    /// What the key adds to a run of typed text: "a", "$", "␣", "⌫"…
    var typed: String
    /// ⌘, ⌃ or ⌥ was held: a shortcut rather than typing.
    var isShortcut: Bool
    /// Keys that stand alone even without modifiers (function keys, Escape).
    var isStandalone: Bool

    /// "⌘ ⇧ 4"
    var display: String { (modifiers + [key]).joined(separator: " ") }

    /// For `RecordingEventLog.Key.text`: "⌘⇧4" for shortcuts, the typed text otherwise.
    var logText: String { isShortcut ? modifiers.joined() + key : typed }

    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let shortcut = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
        modifiers = Self.symbols(for: flags)
        isShortcut = shortcut
        if let special = Self.specialKeys[Int(event.keyCode)] {
            key = special.name
            typed = flags.contains(.shift) && !shortcut ? "⇧" + special.typed : special.typed
            isStandalone = special.standalone
        } else {
            // The key itself, without Shift or Option changing it ("4", not "$").
            let base = Self.printable(event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? "")
            guard !base.isEmpty else { return nil }
            key = base.uppercased()
            typed = Self.printable(event.characters ?? "")
            isStandalone = false
        }
    }

    static func symbols(for flags: NSEvent.ModifierFlags) -> [String] {
        var symbols: [String] = []
        if flags.contains(.control) { symbols.append("⌃") }
        if flags.contains(.option) { symbols.append("⌥") }
        if flags.contains(.shift) { symbols.append("⇧") }
        if flags.contains(.command) { symbols.append("⌘") }
        return symbols
    }

    /// Text without control characters or the private-use characters AppKit gives function keys.
    static func printable(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            !(scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value))
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private struct Special {
        var name: String
        var typed: String
        var standalone = false
    }

    private static let specialKeys: [Int: Special] = {
        var keys: [Int: Special] = [
            kVK_Return: Special(name: "↩", typed: "↩"),
            kVK_ANSI_KeypadEnter: Special(name: "⌤", typed: "⌤"),
            kVK_Tab: Special(name: "⇥", typed: "⇥"),
            kVK_Space: Special(name: "Space", typed: "␣"),
            kVK_Delete: Special(name: "⌫", typed: "⌫"),
            kVK_ForwardDelete: Special(name: "⌦", typed: "⌦"),
            kVK_Escape: Special(name: "⎋", typed: "⎋", standalone: true),
            kVK_LeftArrow: Special(name: "←", typed: "←"),
            kVK_RightArrow: Special(name: "→", typed: "→"),
            kVK_UpArrow: Special(name: "↑", typed: "↑"),
            kVK_DownArrow: Special(name: "↓", typed: "↓"),
            kVK_Home: Special(name: "↖", typed: "↖"),
            kVK_End: Special(name: "↘", typed: "↘"),
            kVK_PageUp: Special(name: "⇞", typed: "⇞"),
            kVK_PageDown: Special(name: "⇟", typed: "⇟"),
            kVK_ANSI_KeypadClear: Special(name: "⌧", typed: "⌧"),
            kVK_Help: Special(name: "Help", typed: "Help", standalone: true),
        ]
        let functionKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        for (index, code) in functionKeys.enumerated() {
            keys[code] = Special(name: "F\(index + 1)", typed: "F\(index + 1)", standalone: true)
        }
        return keys
    }()
}

/// Turns key presses into the text of the keystroke bubble: typed characters run together
/// ("Hello"), shortcuts stand alone ("⌘ ⇧ 4"), a repeated shortcut counts up ("⌘ Z ×3"), and
/// held modifiers show while no key is pressed yet.
struct RecKeystrokeBuffer {
    enum Content: Equatable {
        case none
        case typing(String)
        case combo(String, count: Int)
        case modifiers(String)
    }

    /// How long the bubble stays after the last key, and how close keys must be to group.
    static let holdTime: TimeInterval = 1.5
    static let maxTypedCharacters = 24

    private(set) var content: Content = .none
    private var lastTime: TimeInterval = -.greatestFiniteMagnitude

    /// What the bubble shows; nil hides it.
    var text: String? {
        switch content {
        case .none: return nil
        case .typing(let text): return text
        case .combo(let text, let count): return count > 1 ? "\(text) ×\(count)" : text
        case .modifiers(let text): return text
        }
    }

    /// Adds a key press. Returns whether the bubble changed (false for keys it doesn't show).
    mutating func add(_ stroke: RecKeystroke, at time: TimeInterval, onlyShortcuts: Bool) -> Bool {
        let continues = time - lastTime <= Self.holdTime
        if stroke.isShortcut || stroke.isStandalone {
            guard stroke.isShortcut || !onlyShortcuts else { return false }
            if continues, case .combo(let text, let count) = content, text == stroke.display {
                content = .combo(text, count: count + 1)
            } else {
                content = .combo(stroke.display, count: 1)
            }
        } else {
            guard !onlyShortcuts, !stroke.typed.isEmpty else { return false }
            if continues, case .typing(let text) = content {
                content = .typing(Self.clipped(text + stroke.typed))
            } else {
                content = .typing(stroke.typed)
            }
        }
        lastTime = time
        return true
    }

    /// Modifier keys went down or up. Returns whether the bubble changed.
    mutating func modifiersChanged(_ flags: NSEvent.ModifierFlags, at time: TimeInterval) -> Bool {
        let held = flags.intersection([.control, .option, .shift, .command])
        if !held.intersection([.control, .option, .command]).isEmpty {
            // Leave a fresh shortcut up, so pressing it again counts up.
            if time - lastTime <= Self.holdTime, case .combo = content { return false }
            let text = RecKeystroke.symbols(for: held).joined(separator: " ")
            guard content != .modifiers(text) else { return false }
            content = .modifiers(text)
            lastTime = time
            return true
        }
        if case .modifiers = content {
            content = .none
            return true
        }
        return false
    }

    /// The bubble faded out: the next key starts fresh.
    mutating func clear() {
        content = .none
    }

    private static func clipped(_ text: String) -> String {
        guard text.count > maxTypedCharacters else { return text }
        return "…" + String(text.suffix(maxTypedCharacters - 1))
    }
}
