import AppKit
import Carbon

final class GlobalShortcuts {
    private let signature: OSType = 0x53535743 // SSWC
    private var handler: EventHandlerRef?
    private var refs: [ShortcutAction: EventHotKeyRef] = [:]
    private(set) var active: [ShortcutAction: Shortcut] = [:]
    var perform: ((UInt32) -> Void)?

    init() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event = event, let context = context else { return OSStatus(eventNotHandledErr) }
            let shortcuts = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == shortcuts.signature else { return OSStatus(eventNotHandledErr) }
            shortcuts.perform?(key.id)
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    // Register the requested binding before dropping the old one. A conflict
    // leaves the working configuration intact and is reported to the user.
    func bind(_ action: ShortcutAction, to shortcut: Shortcut) -> Bool {
        guard shortcut.valid(for: action) else { return false }
        if active[action] == shortcut { return true }
        var replacement: EventHotKeyRef?
        if case let .chord(modifiers, key) = shortcut {
            guard !active.values.contains(shortcut), let code = Shortcut.keys[key], handler != nil else { return false }
            var flags: UInt32 = 0
            if modifiers.contains("⌃") { flags |= UInt32(controlKey) }
            if modifiers.contains("⌥") { flags |= UInt32(optionKey) }
            if modifiers.contains("⇧") { flags |= UInt32(shiftKey) }
            if modifiers.contains("⌘") { flags |= UInt32(cmdKey) }
            let id = EventHotKeyID(signature: signature, id: action.rawValue)
            guard RegisterEventHotKey(code, flags, id, GetApplicationEventTarget(), 0, &replacement) == noErr else { return false }
        }
        if let old = refs[action] { UnregisterEventHotKey(old) }
        refs[action] = replacement
        active[action] = shortcut
        return true
    }
    deinit {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        if let handler = handler { RemoveEventHandler(handler) }
    }
}
