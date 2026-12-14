import AppKit
import Carbon

struct LauncherShortcut: Codable {
    let keyCode: UInt16
    let modifiers: UInt32
    let keyLabel: String

    static let defaultShortcut = Self(keyCode: UInt16(kVK_UpArrow), modifiers: UInt32(cmdKey), keyLabel: "↑")
    static let alternatives = [
        Self(keyCode: UInt16(kVK_Space), modifiers: UInt32(optionKey), keyLabel: "Space"),
        Self(keyCode: UInt16(kVK_Space), modifiers: UInt32(controlKey | optionKey), keyLabel: "Space"),
        Self(keyCode: UInt16(kVK_ANSI_F), modifiers: UInt32(cmdKey | optionKey), keyLabel: "F")
    ]
    static let defaultPreview = Self(keyCode: UInt16(kVK_Space), modifiers: 0, keyLabel: "Space")
    private static let requiredModifiers = UInt32(controlKey | optionKey | cmdKey)
    private static let supportedModifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
    static let preferenceKey = "launcherShortcutBinding"
    static let previewPreferenceKey = "previewShortcutBinding"
    private static let modifierPairs: [(NSEvent.ModifierFlags, Int)] = [
        (.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)
    ]
    private static let specialKeys = [
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_Space: "Space", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Escape: "Esc"
    ]
    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    static var preferredLauncher: Self {
        let saved = UserDefaults.standard.data(forKey: preferenceKey)
            .flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
        return saved.flatMap { $0.isValid ? $0 : nil } ?? .defaultShortcut
    }

    var isValid: Bool {
        modifiers & Self.requiredModifiers != 0 && modifiers & ~Self.supportedModifiers == 0 &&
            keyCode < 128 && !keyLabel.isEmpty && keyLabel.count <= 8
    }

    var keycaps: [String] {
        let flags = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        let key = keyCode == UInt16(kVK_Space) ? L10n.text("空格") : keyLabel
        return flags.filter { modifiers & UInt32($0.0) != 0 }.map(\.1) + [key]
    }

    var label: String { keycaps.joined() }

    func matches(_ other: Self) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }

    func matches(_ event: NSEvent) -> Bool {
        event.type == .keyDown && keyCode == event.keyCode && modifiers == Self.modifiers(in: event)
    }

    var isValidForPreview: Bool {
        if matches(Self.defaultPreview) { return true }
        guard isValid, ![kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape].contains(Int(keyCode)) else { return false }
        // Keep the app menu and standard editing accelerators available.
        if modifiers == UInt32(cmdKey) {
            return ![kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_F, kVK_ANSI_R, kVK_ANSI_V, kVK_ANSI_X, kVK_Space].contains(Int(keyCode))
        }
        return modifiers != UInt32(cmdKey | shiftKey) || keyCode != UInt16(kVK_ANSI_C)
    }

    private static func modifiers(in event: NSEvent) -> UInt32 {
        modifierPairs.reduce(UInt32(0)) { $0 | (event.modifierFlags.contains($1.0) ? UInt32($1.1) : 0) }
    }

    static func recorded(from event: NSEvent, forPreview: Bool = false) -> Self? {
        let modifiers = modifiers(in: event)
        let code = Int(event.keyCode)
        let text = specialKeys[code] ?? functionKeys.firstIndex(of: code).map { "F\($0 + 1)" } ??
            event.charactersIgnoringModifiers?.uppercased()
        guard let text, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xE000...0xF8FF).contains($0.value) }) else { return nil }
        let shortcut = Self(keyCode: event.keyCode, modifiers: modifiers, keyLabel: text)
        return (forPreview ? shortcut.isValidForPreview : shortcut.isValid) ? shortcut : nil
    }
}

final class LauncherHotKey {
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    var action: ((TimeInterval) -> Void)?

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<LauncherHotKey>.fromOpaque(context).takeUnretainedValue()
            let eventTime = event.map(GetEventTime) ?? ProcessInfo.processInfo.systemUptime
            if Thread.isMainThread { owner.action?(eventTime) }
            else { DispatchQueue.main.async { [weak owner] in owner?.action?(eventTime) } }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    // Probe separately so suggestions never replace the user's active binding.
    // Registration on click is still authoritative if another app claims it.
    static func isAvailable(_ shortcut: LauncherShortcut) -> Bool {
        var probe: EventHotKeyRef?
        let result = RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.modifiers,
            EventHotKeyID(signature: 0x514C5953, id: 2), GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &probe)
        guard result == noErr, let probe else { return false }
        UnregisterEventHotKey(probe)
        return true
    }

    func register(_ shortcut: LauncherShortcut) -> Bool {
        // Keep the existing binding until the replacement has registered.
        guard handler != nil, shortcut.isValid else { return false }
        var next: EventHotKeyRef?
        let result = RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.modifiers,
            EventHotKeyID(signature: 0x514C5953, id: 1), GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &next)
        guard result == noErr, let next else { return false }
        if let registration { UnregisterEventHotKey(registration) }
        registration = next
        return true
    }

    func suspend() {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
    }

    func resume(_ shortcut: LauncherShortcut) {
        if registration == nil { _ = register(shortcut) }
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}
