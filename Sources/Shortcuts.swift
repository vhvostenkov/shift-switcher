import Foundation

struct ShortcutGate {
    private var lastAction: UInt32?
    private var lastTime: TimeInterval = 0
    mutating func accept(_ action: UInt32, at time: TimeInterval) -> Bool {
        guard action != lastAction || time - lastTime >= 0.3 else { return false }
        lastAction = action; lastTime = time
        return true
    }
}

enum ShortcutAction: UInt32, CaseIterable {
    case correction = 1, undo, character

    var title: String {
        switch self {
        case .correction: return "Слово или выделение"
        case .undo: return "Отмена исправления"
        case .character: return "Один символ слева"
        }
    }
    var standard: Shortcut {
        switch self {
        case .correction: return .doubleShift
        case .undo: return .disabled
        case .character: return .chord("⌃⌥", ".")
        }
    }
}

enum Shortcut: Hashable, Codable {
    case doubleShift, disabled
    case chord(String, String)

    // Physical ANSI keys keep the binding stable when the input language changes.
    static let keys: [String: UInt32] = [
        "A":0, "S":1, "D":2, "F":3, "H":4, "G":5, "Z":6, "X":7, "C":8, "V":9,
        "B":11, "Q":12, "W":13, "E":14, "R":15, "Y":16, "T":17, "1":18, "2":19,
        "3":20, "4":21, "6":22, "5":23, "=":24, "9":25, "7":26, "-":27, "8":28,
        "0":29, "]":30, "O":31, "U":32, "[":33, "I":34, "P":35, "L":37, "J":38,
        "K":40, ",":43, "/":44, "N":45, "M":46, ".":47, "Пробел":49
    ]
    static let modifiers = ["⌃⌥","⌃⇧","⌥⇧","⌃⌘","⌥⌘","⌃⌥⇧","⌃⌥⌘","⌃⇧⌘","⌥⇧⌘","⌃⌥⇧⌘"]

    var title: String {
        switch self {
        case .doubleShift: return "Двойной Shift"
        case .disabled: return "Выключено"
        case let .chord(modifiers, key): return modifiers + key
        }
    }

    func valid(for action: ShortcutAction) -> Bool {
        switch self {
        case .doubleShift: return action == .correction
        case .disabled: return action != .correction
        case let .chord(modifiers, key): return Self.modifiers.contains(modifiers) && Self.keys[key] != nil
        }
    }
}

struct ShortcutPreferences {
    let defaults: UserDefaults
    var quickUndo: Bool {
        get { defaults.object(forKey: "quickUndo.v1") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "quickUndo.v1") }
    }

    subscript(action: ShortcutAction) -> Shortcut {
        get {
            if let data = defaults.data(forKey: "shortcut.v2.\(action.rawValue)") {
                guard let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data),
                      shortcut.valid(for: action) else { return action.standard }
                return shortcut
            }
            if action == .correction && defaults.string(forKey: "correctionShortcut.v1") == "controlOptionSpace" {
                return .chord("⌃⌥", "Пробел")
            }
            if action == .undo && defaults.bool(forKey: "keyboardUndo.v1") { return .chord("⌃⌥", "Z") }
            return action.standard
        }
        nonmutating set {
            guard newValue.valid(for: action), let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: "shortcut.v2.\(action.rawValue)")
        }
    }
}
