import AppKit
import Carbon.HIToolbox

/// A global keyboard shortcut: a virtual key code plus Carbon modifier flags.
struct KeyCombo: Codable, Hashable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    init(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = UInt32(keyCode)
        var carbon: UInt32 = 0
        if modifiers.contains(.command) { carbon |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { carbon |= UInt32(shiftKey) }
        if modifiers.contains(.option) { carbon |= UInt32(optionKey) }
        if modifiers.contains(.control) { carbon |= UInt32(controlKey) }
        self.carbonModifiers = carbon
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        return flags
    }

    /// For example "⌃⌥⇧⌘4".
    var displayString: String {
        var text = ""
        if carbonModifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + KeyNames.name(for: Int(keyCode))
    }

    /// The key as a menu item key equivalent (lowercase character), when it has one.
    var keyEquivalent: String {
        let name = KeyNames.name(for: Int(keyCode))
        return name.count == 1 ? name.lowercased() : ""
    }
}

/// Names of keys for display, following the current keyboard layout.
enum KeyNames {
    private static let special: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_DownArrow: "↓", kVK_UpArrow: "↑",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20", kVK_ANSI_KeypadEnter: "⌤",
    ]

    static func name(for keyCode: Int) -> String {
        if let name = special[keyCode] { return name }
        if let typed = translate(keyCode), !typed.isEmpty { return typed.uppercased() }
        return "Key \(keyCode)"
    }

    /// What the key types with no modifiers in the current (ASCII-capable) layout.
    private static func translate(_ keyCode: Int) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars
            )
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }
}

/// Registers global shortcuts with Carbon (no Accessibility permission needed).
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var refs: [FacetAction: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    private var suspended = false
    /// Shortcuts macOS refused (taken by the system or another app).
    private(set) var failed: Set<FacetAction> = []

    private init() {}

    func start() {
        installHandler()
        registerAll()
    }

    /// The stored shortcut, the default if never changed, or nil when cleared.
    func combo(for action: FacetAction) -> KeyCombo? {
        let key = PrefKey.shortcut(action.rawValue)
        guard let data = Prefs.store.data(forKey: key) else { return action.defaultCombo }
        if data.isEmpty { return nil }
        return try? JSONDecoder().decode(KeyCombo.self, from: data)
    }

    func set(_ combo: KeyCombo?, for action: FacetAction) {
        let key = PrefKey.shortcut(action.rawValue)
        if let combo, let data = try? JSONEncoder().encode(combo) {
            Prefs.store.set(data, forKey: key)
            // A shortcut belongs to one action only.
            for other in FacetAction.allCases where other != action && self.combo(for: other) == combo {
                Prefs.store.set(Data(), forKey: PrefKey.shortcut(other.rawValue))
            }
        } else {
            Prefs.store.set(Data(), forKey: key)
        }
        registerAll()
        NotificationCenter.default.post(name: HotkeyCenter.didChange, object: nil)
    }

    func resetToDefaults() {
        FacetAction.allCases.forEach { Prefs.store.removeObject(forKey: PrefKey.shortcut($0.rawValue)) }
        registerAll()
        NotificationCenter.default.post(name: HotkeyCenter.didChange, object: nil)
    }

    static let didChange = Notification.Name("FacetHotkeysDidChange")

    /// Runs a shortcut's action, unless macOS takes the same keys for its own screenshot tool: then
    /// both would start, macOS would get the clicks and Facet's crosshair would stay behind. Facet
    /// offers to turn macOS's shortcuts off instead.
    func fire(_ action: FacetAction) {
        if let combo = combo(for: action), SystemScreenshotShortcuts.isEnabled(for: combo) {
            SystemScreenshotShortcuts.offerToTurnOff(for: combo)
            return
        }
        action.perform()
    }

    /// While the shortcut recorder listens, shortcuts must not fire.
    func suspend() {
        suspended = true
        unregisterAll()
    }

    func resume() {
        suspended = false
        registerAll()
    }

    private func registerAll() {
        unregisterAll()
        guard !suspended else { return }
        failed = []
        for (index, action) in FacetAction.allCases.enumerated() {
            guard let combo = combo(for: action) else { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x46_43_54_48), id: UInt32(index)) // "FCTH"
            let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[action] = ref
            } else {
                failed.insert(action)
            }
        }
    }

    private func unregisterAll() {
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }

    private func installHandler() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard status == noErr else { return status }
            // Other hot keys (Scrolling Capture's Return and Esc) carry their own signature.
            guard id.signature == OSType(0x46_43_54_48) else { return OSStatus(eventNotHandledErr) }
            let actions = FacetAction.allCases
            let index = Int(id.id)
            if index >= 0, index < actions.count {
                DispatchQueue.main.async { HotkeyCenter.shared.fire(actions[index]) }
            }
            return noErr
        }, 1, &spec, nil, &handlerRef)
    }
}
