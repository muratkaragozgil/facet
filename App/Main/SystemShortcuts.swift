import AppKit
import Carbon.HIToolbox

/// macOS's own screenshot shortcuts (⇧⌘3, ⇧⌘4, ⇧⌘5 and the clipboard variants with ⌃). While they
/// are on, macOS takes those keys before Facet sees them. Turning them off writes the same setting
/// as System Settings → Keyboard → Keyboard Shortcuts → Screenshots.
enum SystemScreenshotShortcuts {
    private static let domain = "com.apple.symbolichotkeys" as CFString
    private static let key = "AppleSymbolicHotKeys" as CFString

    /// Symbolic hotkey id and its default parameters (character, key code, modifier mask).
    private static let entries: [(id: Int, parameters: [Int])] = [
        (28, [51, 20, 1_179_648]),   // ⇧⌘3 save screen
        (29, [51, 20, 1_441_792]),   // ⌃⇧⌘3 copy screen
        (30, [52, 21, 1_179_648]),   // ⇧⌘4 save area
        (31, [52, 21, 1_441_792]),   // ⌃⇧⌘4 copy area
        (184, [53, 23, 1_179_648]),  // ⇧⌘5 screenshot and recording options
    ]

    private static func current() -> [String: Any] {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue(key, domain) as? [String: Any]) ?? [:]
    }

    /// True while any of macOS's ⇧⌘3/4/5 shortcuts is on (they are on unless turned off).
    static var areEnabled: Bool {
        let hotkeys = current()
        return entries.contains { entry in
            guard let dict = hotkeys[String(entry.id)] as? [String: Any] else { return true }
            return (dict["enabled"] as? Bool) ?? ((dict["enabled"] as? NSNumber)?.boolValue ?? true)
        }
    }

    /// True when one of macOS's screenshot shortcuts that is on uses these keys.
    static func isEnabled(for combo: KeyCombo) -> Bool {
        let hotkeys = current()
        return entries.contains { entry in
            let dict = hotkeys[String(entry.id)] as? [String: Any]
            if let dict, !isOn(dict) { return false }
            let value = dict?["value"] as? [String: Any]
            let parameters = (value?["parameters"] as? [Int]) ?? entry.parameters
            guard parameters.count == 3 else { return false }
            return UInt32(parameters[1]) == combo.keyCode
                && carbonModifiers(fromCocoaMask: parameters[2]) == combo.carbonModifiers
        }
    }

    private static func isOn(_ dict: [String: Any]) -> Bool {
        (dict["enabled"] as? Bool) ?? ((dict["enabled"] as? NSNumber)?.boolValue ?? true)
    }

    /// macOS stores modifiers as Cocoa flags (shift 0x20000, control 0x40000, option 0x80000,
    /// command 0x100000); Facet's shortcuts use Carbon's.
    private static func carbonModifiers(fromCocoaMask mask: Int) -> UInt32 {
        var carbon: UInt32 = 0
        if mask & 0x20000 != 0 { carbon |= UInt32(shiftKey) }
        if mask & 0x40000 != 0 { carbon |= UInt32(controlKey) }
        if mask & 0x80000 != 0 { carbon |= UInt32(optionKey) }
        if mask & 0x100000 != 0 { carbon |= UInt32(cmdKey) }
        return carbon
    }

    private static var isOffering = false

    /// Asks whether to turn macOS's screenshot shortcuts off, after one of Facet's shortcuts was
    /// pressed that macOS also takes. Asks again next time unless "Don't ask again" was ticked.
    static func offerToTurnOff(for combo: KeyCombo) {
        guard !Prefs.skipSystemShortcutPrompt, !isOffering else { return }
        isOffering = true
        defer { isOffering = false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "macOS also uses \(combo.displayString)"
        alert.informativeText = """
        While macOS's own screenshot shortcuts are on, macOS answers ⇧⌘3, ⇧⌘4 and ⇧⌘5 and \
        Facet can't. Turn them off so these keys open Facet? You can turn them back on in \
        Settings → General.
        """
        alert.addButton(withTitle: "Turn Off macOS Shortcuts")
        alert.addButton(withTitle: "Not Now")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { Prefs.skipSystemShortcutPrompt = true }
        if response == .alertFirstButtonReturn { setEnabled(false) }
    }

    /// Turns macOS's screenshot shortcuts off (false) or back on (true).
    static func setEnabled(_ enabled: Bool) {
        var hotkeys = current()
        for entry in entries {
            hotkeys[String(entry.id)] = [
                "enabled": enabled,
                "value": ["parameters": entry.parameters, "type": "standard"],
            ] as [String: Any]
        }
        CFPreferencesSetAppValue(key, hotkeys as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
        applyWithoutLogout()
    }

    /// Asks the system to reload keyboard shortcuts now instead of at the next login.
    private static func applyWithoutLogout() {
        let tool = "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-u"]
        try? process.run()
    }
}
