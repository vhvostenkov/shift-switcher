import AppKit
let application = NSApplication.shared
let first = GlobalShortcuts()
let second = GlobalShortcuts()
func require(_ passed: Bool, _ label: String) {
    guard passed else { fatalError(label) }
}
let a = Shortcut.chord("⌃⌥", "Пробел")
let b = Shortcut.chord("⌃⌥", "Z")
let c = Shortcut.chord("⌃⌥⇧", "G")
require(first.bind(.correction, to: a), "reserve correction")
require(!second.bind(.correction, to: a), "external conflict")
require(first.bind(.undo, to: b), "reserve undo")
require(!first.bind(.character, to: b), "internal conflict")
require(!second.bind(.undo, to: b), "external undo conflict")
require(second.bind(.character, to: c), "custom symbol")
require(!first.bind(.correction, to: c), "rebinding conflict")
require(!second.bind(.correction, to: a), "original still reserved")
require(second.bind(.character, to: .disabled), "disable")
require(first.bind(.correction, to: c), "replace registered binding")
require(second.bind(.character, to: a), "old key reusable")
require(first.bind(.correction, to: .doubleShift), "reset correction")
require(first.bind(.undo, to: .disabled), "reset undo")
require(second.bind(.undo, to: b), "old undo reusable")
require(!second.bind(.undo, to: .doubleShift), "invalid gesture")
print("PASS: 15 native hotkey checks (no keyboard events)")
