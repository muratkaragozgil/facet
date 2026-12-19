import AppKit
import Carbon.HIToolbox

/// Return (Done) and Esc (Cancel) while a session runs, without taking keyboard or scroll focus
/// from the app being captured.
///
/// The keys are registered as Carbon hot keys, which need no permission and reach Facet while
/// another app is in front; they only fire with no modifier held, so ⌘Return and the like still
/// reach that app. If macOS refuses one (another app holds it), a global key monitor stands in,
/// which works when Facet has Accessibility permission. A local monitor covers the moments when
/// Facet itself is active.
final class ScrollKeyShortcuts {
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?

    private enum Key: UInt32, CaseIterable {
        case returnKey = 1
        case keypadEnter = 2
        case escape = 3

        var keyCode: Int {
            switch self {
            case .returnKey: return kVK_Return
            case .keypadEnter: return kVK_ANSI_KeypadEnter
            case .escape: return kVK_Escape
            }
        }
    }

    /// "FSCR". Ids are offset so Facet's own shortcut handler, which looks at ids only, never
    /// mistakes these for one of its actions.
    private static let signature = OSType(0x4653_4352)
    private static let idBase: UInt32 = 0x5C00

    private var handler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private var failedKeys: [Key] = []
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private(set) var isActive = false

    deinit {
        deactivate()
    }

    /// Starts listening. Call `deactivate()` when the session ends.
    func activate() {
        guard !isActive else { return }
        isActive = true
        installHandler()
        registerHotKeys()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let key = Self.key(for: event) else { return event }
            self.fire(key)
            return nil
        }
        if !failedKeys.isEmpty, Permissions.hasAccessibility {
            let fallback = Set(failedKeys.map(\.keyCode))
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let key = Self.key(for: event), fallback.contains(key.keyCode) else { return }
                self?.fire(key)
            }
        }
    }

    /// Stops listening; the keys go back to the apps.
    func deactivate() {
        guard isActive else { return }
        isActive = false
        unregisterHotKeys()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
    }

    // MARK: Keys

    private static func key(for event: NSEvent) -> Key? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty else { return nil }
        return Key.allCases.first { $0.keyCode == Int(event.keyCode) }
    }

    private func fire(_ key: Key) {
        guard isActive else { return }
        switch key {
        case .returnKey, .keypadEnter: onDone?()
        case .escape: onCancel?()
        }
    }

    // MARK: Carbon

    private func registerHotKeys() {
        failedKeys = []
        for key in Key.allCases {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: Self.idBase + key.rawValue)
            let status = RegisterEventHotKey(UInt32(key.keyCode), 0, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                hotKeys.append(ref)
            } else {
                failedKeys.append(key)
            }
        }
    }

    private func unregisterHotKeys() {
        hotKeys.forEach { UnregisterEventHotKey($0) }
        hotKeys.removeAll()
    }

    /// Installed after Facet's own shortcut handler, so Carbon asks this one first; events with
    /// another signature are passed on.
    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context -> OSStatus in
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard status == noErr, id.signature == ScrollKeyShortcuts.signature, let context,
                  let key = Key(rawValue: id.id &- ScrollKeyShortcuts.idBase) else {
                return OSStatus(eventNotHandledErr)
            }
            let shortcuts = Unmanaged<ScrollKeyShortcuts>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { shortcuts.fire(key) }
            return noErr
        }, 1, &spec, context, &handler)
    }
}
