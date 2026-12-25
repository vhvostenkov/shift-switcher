import Foundation
import CryptoKit
var count = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    count += 1
    if !condition() { fatalError(label) }
}
var shortcutGate = ShortcutGate()
check(shortcutGate.accept(3, at: 10), "first character shortcut is accepted")
check(shortcutGate.accept(2, at: 10.05), "undo immediately after a different shortcut is accepted")
check(!shortcutGate.accept(2, at: 10.06), "duplicate undo hotkey is suppressed")
check(shortcutGate.accept(3, at: 10.10), "a new correction after undo is accepted")
check(!shortcutGate.accept(3, at: 10.11), "duplicate correction hotkey is suppressed")
check(shortcutGate.accept(3, at: 10.41), "same shortcut is accepted after debounce interval")
check(Layout.convert("ghbdtn") == "привет", "en to ru")
check(Layout.convert("руддщ") == "hello", "ru to en")
check(Layout.convert("Ghbdtn Vbh") == "Привет Мир", "case")
check(Layout.convert("hello привет") == "руддщ ghbdtn", "mixed selection")
check(Layout.convert("123\n🙂") == "123\n🙂", "unicode and digits")
check(Layout.convert(Layout.convert("Hello Мир")) == "Hello Мир", "roundtrip")
check(Layout.lastWord(in: "🙂 ghbdtn ", caret: 10, skipWhitespace: true) == NSRange(location: 3, length: 6), "utf16 trailing space")
check(Layout.lastWord(in: "one two", caret: 3, skipWhitespace: false) == NSRange(location: 0, length: 3), "caret inside line")
check(Layout.lastWord(in: "", caret: 0, skipWhitespace: true) == nil, "empty")
for word in ["ghj,tkf", "chf,jnfkj", "yf;fnbb", "[jhjij"] {
    check(Layout.permitsAutomaticConversion(word, to: Layout.convert(word)), "punctuation key becomes a Russian letter: \(word)")
}
check(!Layout.permitsAutomaticConversion("hello!", to: Layout.convert("hello!")), "punctuation in converted word blocks automation")
check(!Layout.permitsAutomaticConversion("foo.bar", to: "foo.bar"), "literal punctuation is not a word")
check(!Layout.permitsAutomaticConversion("b", to: "и"), "short word remains excluded")
for word in ["yf", "yt", "lf"] {
    check(Layout.permitsAutomaticConversion(word, to: Layout.convert(word)), "two-letter word is eligible: \(word)")
}
for (before, after) in [("копbz", "копия"), ("helдщ", "hello"), ("копBZ", "копИЯ"), ("mesh wifi копbz", "ьуыр цшаш копия"), ("🙂 копbz\nhelдщ", "🙂 копия\nhello")] {
    check(Layout.convert(before) == after, "mixed suffix preserves the other alphabet: \(before)")
}
check(Layout.language(in: "копbz") == "en", "mixed source uses final typed alphabet")
check(Layout.language(in: "helдщ") == "ru", "reverse mixed source uses final alphabet")
check(Layout.language(in: "копия 🙂") == "ru", "nonletters do not change target language")
check(Layout.language(in: "123 🙂") == nil, "nonletters have no input language")
// Sentence decisions use a fixed bilingual dictionary; native spelling is
// exercised separately by the macOS acceptance fixture.
let contextDictionary: [String: Set<String>] = [
    "ru": ["о", "или", "отзывы", "привет", "как", "дела", "на", "русском", "языке", "и", "я", "а", "в", "к", "с", "копия", "это", "текст"],
    "en": ["voron", "hello", "world", "mesh", "wifi", "please", "write", "in", "english", "i", "a", "b", "f", "z", "c", "r", "d"]
]
func automaticValue(_ value: String, ignored: Set<String> = []) -> String {
    guard let plan = AutomaticCorrection.plan(in: value, caret: value.utf16.count,
        valid: { contextDictionary[$1]?.contains($0.lowercased()) == true }, ignored: { ignored.contains($0.lowercased()) }) else { return value }
    return (value as NSString).replacingCharacters(in: plan.range, with: plan.text)
}
for (before, after) in [
    ("ghbdtn rfr ltkf ", "привет как дела "),
    ("привет как b ", "привет как и "),
    ("b ghbdtn rfr ", "и привет как "),
    ("please write ш ", "please write i "),
    ("hello world ", "hello world "),
    ("привет как hello ", "привет как hello "),
    ("mesh wifi копbz ", "mesh wifi копия "),
    ("ghbdtn, rfr ltkf! ", "привет, как дела! "),
    ("ghbdtn typing", "привет typing"),
    ("ghbdtn", "ghbdtn"),
    ("b ", "b "),
    ("привет b ", "привет b "),
    ("hello world b ", "hello world b "),
    ("привет как\nb ", "привет как\nb "),
    ("ghbdtn@example.com ", "ghbdtn@example.com "),
    ("https://ghbdtn.ru ", "https://ghbdtn.ru "),
    ("ghbdtn123 ", "ghbdtn123 "),
    ("«ghbdtn» ", "«привет» "),
    ("(Ghbdtn) ", "(Привет) "),
    ("🙂 ghbdtn: ", "🙂 привет: "),
    ("(ghbdtn@example.com) ", "(ghbdtn@example.com) "),
    ("🙂 ghbdtn ", "🙂 привет ")
] {
    check(automaticValue(before) == after, "context conversion: \(before)")
}
check(automaticValue("ghbdtn rfr ", ignored: ["ghbdtn"]) == "ghbdtn как ", "ignored words stay unchanged in sentence")
check(automaticValue("ghbdtn ", ignored: ["привет"]) == "ghbdtn ", "ignored target stays unchanged")
check(AutomaticCorrection.plan(in: "hello ", caret: 99, valid: { _,_ in false }, ignored: { _ in false }) == nil, "invalid context caret")

func early(_ input: String, _ language: String?, caret: Int? = nil, ignored: Set<String> = []) -> String? {
    AutomaticCorrection.plan(in: input, caret: caret ?? input.utf16.count, typingLanguage: language, onlyLast: true,
        valid: { contextDictionary[$1]?.contains($0.lowercased()) == true },
        ignored: { ignored.contains($0.lowercased()) })?.text
}
check(early("Ghbdtn", "en") == "Привет", "early first word")
check(early("руддщ", "ru") == "hello", "early reverse")
check(early("rfr ghbdtn", "en") == "привет", "early edit leaves earlier words alone")
check(early("rfr", "en") == "как", "recognize common three-letter start")
check(early("ghbdtn", nil) == nil, "early disabled")
check(early("ghbdtn", "ru") == nil, "manual layout change")
check(early("ghbdtn", "en", ignored: ["привет"]) == nil, "early target exception")
check(early("ghbdtn.ru", "en", caret: 6) == nil, "editing inside existing token")
check(early("GHBDTN", "en") == nil, "uppercase identifier")
check(early("ghbdtn-100", "en") == nil, "model number")
check(early("ghbdtn zzx", "en") == nil, "no stale earlier edit")
check(early("hello", "en") == nil, "valid source")
check(AutomaticCorrection.plan(in: "вф ", caret: 3, valid: { $0 == "da" && $1 == "en" }, ignored: { _ in false }) == nil, "preserve short marking")
check(AutomaticCorrection.continuesTyping(keyCode: 51), "backspace keeps completed word pending")
check([36, 48, 53, 123, 124].allSatisfy { !AutomaticCorrection.continuesTyping(keyCode: $0) }, "cancel pending on navigation")
check(AutomaticCorrection.nextRead(afterScheduledTime: 0.1) == 0.008, "late callback still requires a second field read")
check(AutomaticCorrection.nextRead(afterScheduledTime: -1) == 0.025, "normal field stability check")
let boundaryDelay = AutomaticCorrection.idleDelay(afterSpace: true, hasBoundary: true) + AutomaticCorrection.settleInterval
check(boundaryDelay < 0.14 && boundaryDelay > 0.05, "settle space before a quick Return, but allow rapid typing to cancel")
check(AutomaticCorrection.idleDelay(afterSpace: false, hasBoundary: true) > boundaryDelay, "longer pause for unfinished second word")
check(AutomaticCorrection.idleDelay(afterSpace: false, hasBoundary: false) >= 0.09, "avoid interrupting rapid input")
check(!AutomaticCorrection.spaceDelivered(in: "ghbdtn rfr", caret: 10), "stale AX value is not a new space")
check(!AutomaticCorrection.spaceDelivered(in: "ghbdtn ", caret: 6), "wait for AX caret")
check(AutomaticCorrection.spaceDelivered(in: "🙂 ghbdtn ", caret: 10), "space delivered at UTF16 caret")
check(AutomaticCorrection.spaceDelivered(in: "ghbdtn\u{00a0}", caret: 7), "browser nonbreaking space")
check(!AutomaticCorrection.spaceDelivered(in: "ghbdtn\n", caret: 7), "never follow Return to a new line")
check(!AutomaticCorrection.spaceDelivered(in: "", caret: 1), "stale AX caret outside field")
let pendingSentence = AutomaticCorrection.plan(in: "ghbdtn rfr ltkf hello руддщ", caret: 27, typingLanguage: "ru",
    valid: { contextDictionary[$1]?.contains($0.lowercased()) == true }, ignored: { _ in false })
check(pendingSentence?.text == "привет как дела hello hello", "pending sentence includes final valid conversion without trailing space")
check(early("jgz", "en") == "опя", "Russian prefix before first space")
check(early("hf,", "en") == "раб", "comma on Russian letter key")
check(early("ljl", "en") == "дод", "Russian verb prefix")
check(early("Ghb", "en") == "При", "capitalized prefix")
check(early("руд", "ru") == "hel", "English prefix")
check(early("jg", "en") == nil && early("JGZ", "en") == nil, "short input and acronyms")
check(early("jgz", "ru") == nil && early("jgz", "en", ignored: ["опя"]) == nil, "prefix safeguards")
check(automaticValue("jgz ") == "jgz ", "no prefix-only conversion after space")
check(AutomaticCorrection.plan(in: "ghb", caret: 3, typingLanguage: "en", protectedPrefix: { "привет".hasPrefix($0) },
    valid: { _, _ in false }, ignored: { _ in false }) == nil, "longer exception protects unfinished word")
func deleted(_ expected: String, _ current: String, _ cursor: Int) -> NSRange? {
    AutomaticCorrection.backspaceRange(expected: expected, edit: NSRange(location: 0, length: 3), caret: expected.utf16.count,
        current: current, selection: NSRange(location: cursor, length: 0))
}
check(deleted("при ", "при", 3)?.length == 3, "undo after deleted space")
check(deleted("при", "пр", 2)?.length == 2, "undo deleted last letter of prefix")
check(deleted("при", "др", 2) == nil && deleted("при", "пр", 0) == nil, "wrong value or caret cancels undo")
check(deleted("при x", "при ", 4) == nil && deleted("при.", "при", 3) == nil, "ordinary backspace outside edit")
let undoProtected = AutomaticCorrection.plan(in: "ghbdtn rfr ", caret: 11, minimumLocation: 6,
    valid: { contextDictionary[$1]?.contains($0.lowercased()) == true }, ignored: { _ in false })
check(undoProtected.map { ("ghbdtn rfr " as NSString).replacingCharacters(in: $0.range, with: $0.text) } == "ghbdtn как ", "sentence scan respects the explicitly undone prefix")

for (source, result) in [("@", "\""), ("#", "№"), ("$", ";"), ("^", ":"), ("&", "?")] {
    check(Layout.convert(source, sourceLanguage: "en") == result, "shifted number row forward: \(source)")
    check(Layout.convert(result, sourceLanguage: "ru") == source, "shifted number row reverse: \(result)")
}
check(Layout.convert(".", sourceLanguage: "ru") == "/", "punctuation uses active input language")
check(Layout.convert("123", sourceLanguage: "ru") == "123", "ordinary digits are identical in RU and EN")
for token in ["DA-10", "X-AB", "AB12", "ghbdtn@example.com"] {
    check(Layout.lastWord(in: token + " ", caret: token.utf16.count + 1, skipWhitespace: true) == nil, "manual last-word preserves complete identifier: \(token)")
}
check(automaticValue("DA АС USB ") == "DA АС USB ", "automation preserves uppercase abbreviations")
check(Layout.previousCharacter(in: "тестю", caret: 5) == NSRange(location: 4, length: 1), "single-character correction does not select whole word")
check(Layout.previousCharacter(in: "x🙂", caret: 3) == NSRange(location: 1, length: 2), "single-character range preserves surrogate pair")
check(Layout.previousCharacter(in: "", caret: 0) == nil, "no character before empty caret")

check(automaticValue("отзывы j мщкщт 400 ") == "отзывы о voron 400 ", "Russian preposition before a known Latin product name")
check(automaticValue("hello j world ") == "hello j world ", "English initial is preserved without a Russian predecessor")
check(automaticValue("bkb vbh ") == "или vbh ", "completed short source word is corrected once")

var detector = DoubleShift()
check(!detector.shift(code: 56, down: true, time: 0, otherModifiers: false), "first down")
check(!detector.shift(code: 56, down: false, time: 0.05, otherModifiers: false), "first tap")
check(!detector.shift(code: 56, down: true, time: 0.1, otherModifiers: false), "second down")
check(detector.shift(code: 56, down: false, time: 0.15, otherModifiers: false), "double tap")
detector.reset()
_ = detector.shift(code: 56, down: true, time: 0, otherModifiers: false)
detector.otherKey()
check(!detector.shift(code: 56, down: false, time: 0.05, otherModifiers: false), "shift letter")
_ = detector.shift(code: 56, down: true, time: 0.1, otherModifiers: false)
check(!detector.shift(code: 56, down: false, time: 0.15, otherModifiers: false), "no false double after chord")
detector.reset()
_ = detector.shift(code: 56, down: true, time: 0, otherModifiers: false)
check(!detector.shift(code: 56, down: false, time: 0.5, otherModifiers: false), "hold")
detector.reset()
_ = detector.shift(code: 56, down: true, time: 0, otherModifiers: false)
_ = detector.shift(code: 60, down: true, time: 0.01, otherModifiers: false)
_ = detector.shift(code: 56, down: false, time: 0.04, otherModifiers: false)
check(!detector.shift(code: 60, down: false, time: 0.06, otherModifiers: false), "both shifts")


let suiteName = "ShiftSwitcher.tests." + UUID().uuidString
let isolatedDefaults = UserDefaults(suiteName: suiteName)!
let prefs = CorrectionPreferences(defaults: isolatedDefaults)
let terminalExclusions: Set<String> = ["com.apple.Terminal"]
check(prefs.mode(for: "com.apple.Terminal", defaultExclusions: terminalExclusions) == .manual, "terminal default is manual")
check(prefs.mode(for: "com.apple.TextEdit", defaultExclusions: terminalExclusions) == .automatic, "normal app default")
check(prefs.mode(for: "com.apple.Passwords", defaultExclusions: []) == .disabled, "password manager always disabled")
check(!prefs.setMode(.automatic, for: "com.1password.1password"), "password manager cannot enable automation")
check(!prefs.setMode(.manual, for: "com.agilebits.onepassword7"), "password manager cannot enable manual correction")
check(prefs.setMode(nil, for: "com.apple.Passwords"), "stale protected app preference can be cleared")
check(prefs.setMode(.disabled, for: "com.apple.TextEdit"), "disable app")
check(prefs.mode(for: "com.apple.TextEdit", defaultExclusions: terminalExclusions) == .disabled, "disabled retained")
check(prefs.setMode(.automatic, for: "com.apple.Terminal"), "explicit override")
check(prefs.mode(for: "com.apple.Terminal", defaultExclusions: terminalExclusions) == .automatic, "override terminal default")
check(prefs.addIgnoredWord("  Winston  "), "normalize word")
check(prefs.ignores("WINSTON"), "case insensitive exception")
check(!prefs.addIgnoredWord("two words"), "reject phrases")
check(!prefs.addIgnoredWord(""), "reject empty exception")
check(!prefs.setMode(.disabled, for: "../invalid/path"), "reject invalid bundle")
let loaded = CorrectionPreferences(defaults: isolatedDefaults)
check(loaded.ignores("winston"), "word survives reload")
check(loaded.mode(for: "com.apple.TextEdit", defaultExclusions: []) == .disabled, "profile survives reload")
check(loaded.correctWhileTyping, "early mode default")
loaded.correctWhileTyping = false
check(!CorrectionPreferences(defaults: isolatedDefaults).correctWhileTyping, "early mode persists")
check(loaded.addWordList("Voron, Радио  Radar", known: true), "batch dictionary")
check(loaded.knows("радио", language: "ru") && loaded.knows("Radar", language: "en"), "batch languages")
check(!loaded.addWordList("Test, 123", known: true) && !loaded.knows("test", language: "en"), "bad list is atomic")
check(loaded.addWordList("X-10, WiFi", known: false) && loaded.ignores("WiFi") && loaded.ignores("x-10"), "batch exceptions")
check(!loaded.addWordList(" , ", known: false), "empty batch")
loaded.removeIgnoredWord("winston")
check(!loaded.ignores("Winston"), "remove exception")
_ = loaded.setMode(nil, for: "com.apple.Terminal")
check(loaded.mode(for: "com.apple.Terminal", defaultExclusions: terminalExclusions) == .manual, "restore app defaults")
isolatedDefaults.set(Data("invalid JSON".utf8), forKey: "correctionPreferences.v1")
let recovered = CorrectionPreferences(defaults: isolatedDefaults)
check(recovered.ignoredWords.isEmpty && recovered.appModes.isEmpty, "corrupt settings fallback")
let legacySuite = "ShiftSwitcher.legacy." + UUID().uuidString
let legacyDefaults = UserDefaults(suiteName: legacySuite)!
legacyDefaults.set(Data("{\"appModes\":{\"com.apple.TextEdit\":\"manual\"},\"ignoredWords\":[\"winston\"]}".utf8), forKey: "correctionPreferences.v1")
let legacyPreferences = CorrectionPreferences(defaults: legacyDefaults)
check(legacyPreferences.ignores("winston"), "new word dictionary preserves old exceptions")
check(legacyPreferences.mode(for: "com.apple.TextEdit", defaultExclusions: []) == .manual, "new dictionary preserves old app modes")
check(legacyPreferences.addKnownWord(" Voron "), "explicit product name can be learned")
check(legacyPreferences.knows("VORON", language: "en"), "learned product name is case insensitive")
check(!legacyPreferences.knows("voron", language: "ru"), "learned word is bound to its alphabet")
check(!legacyPreferences.addKnownWord("two words"), "do not learn phrases")
check(!legacyPreferences.addKnownWord("voроn"), "do not learn mixed keyboard mistakes as valid words")
check(CorrectionPreferences(defaults: legacyDefaults).knows("voron", language: "en"), "learned word survives restart")
legacyPreferences.removeKnownWord("voron")
check(!legacyPreferences.knows("voron", language: "en"), "learned word can be removed")
legacyDefaults.removePersistentDomain(forName: legacySuite)

let shortcutPrefs = ShortcutPreferences(defaults: isolatedDefaults)
check(shortcutPrefs[.correction] == .doubleShift, "double shift remains default")
check(shortcutPrefs.quickUndo && shortcutPrefs[.undo] == .disabled, "only quick undo enabled by default")
check(shortcutPrefs[.character] == .chord("⌃⌥", "."), "single character default")
isolatedDefaults.set("controlOptionSpace", forKey: "correctionShortcut.v1")
isolatedDefaults.set(true, forKey: "keyboardUndo.v1")
check(shortcutPrefs[.correction] == .chord("⌃⌥", "Пробел"), "legacy correction preserved")
check(shortcutPrefs[.undo] == .chord("⌃⌥", "Z"), "legacy undo preserved")
isolatedDefaults.set("unknownShortcut", forKey: "correctionShortcut.v1")
check(shortcutPrefs[.correction] == .doubleShift, "unknown shortcut falls back safely")
shortcutPrefs[.correction] = .chord("⌃⇧", "G")
shortcutPrefs[.undo] = .disabled
shortcutPrefs[.character] = .chord("⌥⇧", "2")
let loadedShortcuts = ShortcutPreferences(defaults: isolatedDefaults)
check(loadedShortcuts.quickUndo, "custom actions do not disable quick undo")
shortcutPrefs.quickUndo = false
check(!loadedShortcuts.quickUndo, "quick undo opt out persists")
shortcutPrefs[.undo] = .chord("⌃⌥", "Z")
check(!loadedShortcuts.quickUndo && loadedShortcuts[.undo] == .chord("⌃⌥", "Z"), "normal undo independent of quick undo")
shortcutPrefs[.undo] = .disabled
check(loadedShortcuts[.correction] == .chord("⌃⇧", "G"), "custom correction survives reload")
check(loadedShortcuts[.undo] == .disabled, "disabled undo survives reload")
check(loadedShortcuts[.character] == .chord("⌥⇧", "2"), "custom character survives reload")
shortcutPrefs[.correction] = .disabled
shortcutPrefs[.correction] = .chord("", "A")
shortcutPrefs[.correction] = .chord("⌘", "Q")
shortcutPrefs[.correction] = .chord("⌃⌥", "unknown")
check(loadedShortcuts[.correction] == .chord("⌃⇧", "G"), "unsafe or invalid bindings rejected")
for action in ShortcutAction.allCases {
    shortcutPrefs[action] = action.standard
    check(loadedShortcuts[action] == action.standard, "reset overrides legacy binding")
}
isolatedDefaults.set(Data([0]), forKey: "shortcut.v2.1")
check(loadedShortcuts[.correction] == .doubleShift, "corrupt preference falls back")
isolatedDefaults.removePersistentDomain(forName: suiteName)

let testSigner = Curve25519.Signing.PrivateKey()
let testDevice = String(repeating: "a", count: 64)
let testNow: Int64 = 1_800_000_000
func encoded(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
func certificate(_ changes: [String: Any] = [:], signer: Curve25519.Signing.PrivateKey? = nil) -> String {
    var body: [String: Any] = ["schema": 1, "product": "shift-switcher-pro-v1", "license": "test-order", "device": testDevice, "issued_at": testNow, "valid_until": testNow + 30 * 86400, "key_id": "test", "environment": "DEMO"]
    for (key, value) in changes { body[key] = value }
    let message = "ss1." + encoded(try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]))
    return message + "." + encoded(try! (signer ?? testSigner).signature(for: Data(message.utf8)))
}
let testKeys = ["DEMO:test": testSigner.publicKey.rawRepresentation.base64EncodedString()]
check(LicenseCheck.verify(certificate(), device: testDevice, keys: testKeys, environment: "DEMO", now: testNow) != nil, "valid Ed25519 certificate")
check(LicenseCheck.verify(certificate(), device: String(repeating: "b", count: 64), keys: testKeys, environment: "DEMO", now: testNow) == nil, "certificate bound to device")
check(LicenseCheck.verify(certificate(), device: testDevice, keys: testKeys, environment: "LIVE", now: testNow) == nil, "demo certificate cannot activate live app")
check(LicenseCheck.verify(certificate(["environment": "LIVE"]), device: testDevice, keys: testKeys, environment: "LIVE", now: testNow) == nil, "demo signing key cannot mint live certificate")
check(LicenseCheck.verify(certificate(["valid_until": testNow]), device: testDevice, keys: testKeys, environment: "DEMO", now: testNow) == nil, "expired certificate")
check(LicenseCheck.verify(certificate(["issued_at": testNow + 86400]), device: testDevice, keys: testKeys, environment: "DEMO", now: testNow) == nil, "future certificate rejected")
check(LicenseCheck.verify(certificate() + "tampered", device: testDevice, keys: testKeys, environment: "DEMO", now: testNow) == nil, "tampered signature rejected")
check(LicenseCheck.verify(certificate(["kind": "owner", "license": "owner_test", "valid_until": testNow + 365 * 86400]), device: testDevice, keys: testKeys, environment: "DEMO", now: testNow) != nil, "signed device-bound owner license")
check(LicenseCheck.verify(certificate(["kind": "owner", "license": "ordinary_order", "valid_until": testNow + 365 * 86400]), device: testDevice, keys: testKeys, environment: "DEMO", now: testNow) == nil, "owner term is not granted to normal orders")
check(LicenseCheck.verify(certificate(["valid_until": testNow + 365 * 86400]), device: testDevice, keys: testKeys, environment: "DEMO", now: testNow) == nil, "normal certificates retain 31-day ceiling")
check(LicenseCheck.verify(certificate(["kind": "owner", "license": "owner_test", "valid_until": testNow + 367 * 86400]), device: testDevice, keys: testKeys, environment: "DEMO", now: testNow) == nil, "owner lifetime bounded")
check(LicenseCheck.verify(certificate(["kind": "owner", "license": "owner_test"]), device: String(repeating: "b", count: 64), keys: testKeys, environment: "DEMO", now: testNow) == nil, "owner license is bound to one installation")
let liveTestSigner = Curve25519.Signing.PrivateKey()
let liveTestKeys = ["LIVE:test": liveTestSigner.publicKey.rawRepresentation.base64EncodedString()]
let liveOwnerClaims: [String: Any] = ["environment": "LIVE", "kind": "owner", "license": "owner_test", "valid_until": testNow + 365 * 86400]
check(LicenseCheck.verify(certificate(liveOwnerClaims, signer: liveTestSigner), device: testDevice, keys: liveTestKeys, environment: "LIVE", now: testNow) != nil, "explicit LIVE owner grant uses LIVE trust key")
check(LicenseCheck.verify(certificate(liveOwnerClaims), device: testDevice, keys: liveTestKeys, environment: "LIVE", now: testNow) == nil, "DEMO signer cannot mint LIVE owner grant")
check(LicenseCheck.validKey(String(repeating: "k", count: 43)), "server format license key")
check(!LicenseCheck.validKey("email@example.com"), "mistyped email is not sent as a license key")
check(!LicenseCheck.validKey(String(repeating: "k", count: 32) + "\ntext"), "multiline clipboard text is not sent as a license key")
var extremeTrial = TrialState(started: Int64.max, latest: Int64.max)
check(extremeTrial.daysRemaining(now: 1000) == 0, "extreme corrupt trial timestamps do not overflow or grant access")

var trialTest = TrialState(started: testNow, latest: testNow)
check(trialTest.daysRemaining(now: testNow) == 14, "full 14 day trial")
check(trialTest.daysRemaining(now: testNow + 13 * 86400) == 1, "trial last day")
check(trialTest.daysRemaining(now: testNow) == 0, "trial rollback rejected")
check(trialTest.daysRemaining(now: testNow + 15 * 86400) == 0, "trial expired")
check(!trialTest.validTime(now: testNow), "paid access also rejects clock rollback")

let storeFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let localStore = LicenseStore(folder: storeFolder)
check(localStore.write("installation", "test-installation"), "private license storage saves")
let storedTestCertificate = certificate()
check(localStore.write("certificate", storedTestCertificate), "private license storage saves certificate")
let reopenedStore = LicenseStore(folder: storeFolder)
check(reopenedStore.read("installation") == "test-installation", "installation survives restart")
check(reopenedStore.read("certificate") == storedTestCertificate, "certificate survives restart")
check((try! FileManager.default.attributesOfItem(atPath: storeFolder.path)[.posixPermissions] as! NSNumber).intValue == 0o700, "license folder is private")
check((try! FileManager.default.attributesOfItem(atPath: storeFolder.appendingPathComponent("license-state.json").path)[.posixPermissions] as! NSNumber).intValue == 0o600, "license file is private")
check(localStore.write(["license_key": "test-key", "certificate": storedTestCertificate]), "license key and certificate save together")
check(LicenseStore(folder: storeFolder).read("license_key") == "test-key", "batch survives reopening")
try! Data("corrupt state".utf8).write(to: storeFolder.appendingPathComponent("license-state.json"))
let corruptStore = LicenseStore(folder: storeFolder)
check(!corruptStore.write("installation", "replacement"), "corrupt store cannot mint a new installation or trial")
check(try! String(contentsOf: storeFolder.appendingPathComponent("license-state.json"), encoding: .utf8) == "corrupt state", "failed load preserves original file for recovery")

check(TextEvents.chunks("привет hello")?.joined() == "привет hello", "Unicode chunks preserve text")
let emojiText = String(repeating: "😀привет ", count: 8)
check(TextEvents.chunks(emojiText)?.joined() == emojiText, "Unicode chunks preserve surrogate pairs")
check(TextEvents.chunks(emojiText)?.allSatisfy { $0.utf16.count <= 16 } == true, "Unicode event chunks stay bounded")
check(TextEvents.chunks("a" + String(repeating: "\u{0301}", count: 30)) == nil, "oversized composed character is rejected before input")

final class RevokedLicenseProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard request.url?.host == "vhvost.com", request.url?.path == "/pay/api/activate", request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"error":"license_revoked"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
let activationFolder = FileManager.default.temporaryDirectory.appendingPathComponent("shift-activation-" + UUID().uuidString)
let activationStore = LicenseStore(folder: activationFolder)
let activationInstallation = "isolated-revocation-test"
let activationDevice = SHA256.hash(data: Data(activationInstallation.utf8)).map { String(format: "%02x", $0) }.joined()
let currentActivationKey = String(repeating: "k", count: 43)
let activationNow = Int64(Date().timeIntervalSince1970)
let originalActivationTrial = TrialState(started: activationNow - 15 * 86400, latest: activationNow)
let activationCertificate = certificate(["environment": "LIVE", "device": activationDevice,
    "issued_at": activationNow, "valid_until": activationNow + 30 * 86400], signer: liveTestSigner)
check(activationStore.write(["installation": activationInstallation, "license_key": currentActivationKey,
    "certificate": activationCertificate, "trial": String(data: try! JSONEncoder().encode(originalActivationTrial), encoding: .utf8)!]), "isolated active Pro fixture")
let activationConfiguration = URLSessionConfiguration.ephemeral
activationConfiguration.protocolClasses = [RevokedLicenseProtocol.self]
let activationSession = URLSession(configuration: activationConfiguration)
let activationManager = LicenseManager(storage: activationStore, session: activationSession, publicKeys: liveTestKeys)
check(activationManager.licensed && activationManager.hasPro && activationManager.days == 0, "active Pro without remaining trial")
let beforeForeignRevocation = try! Data(contentsOf: activationFolder.appendingPathComponent("license-state.json"))
func runRevokedActivation(_ key: String) -> Bool {
    var completed = false
    activationManager.activate(key) { completed = true }
    let deadline = Date().addingTimeInterval(3)
    while !completed && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    return completed
}
check(runRevokedActivation(String(repeating: "r", count: 43)), "other revoked key response completes")
check(activationManager.licensed && activationManager.hasPro, "other revoked key preserves active Pro")
check(activationStore.read("license_key") == currentActivationKey && activationStore.read("certificate") == activationCertificate, "other revoked key preserves original credentials")
check(try! Data(contentsOf: activationFolder.appendingPathComponent("license-state.json")) == beforeForeignRevocation, "other revoked key makes no state write")
check(runRevokedActivation(currentActivationKey), "current revoked key response completes")
check(!activationManager.licensed && !activationManager.hasPro, "current key revocation still removes Pro")
check(activationStore.read("license_key") == "" && activationStore.read("certificate") == "", "current revoked credentials are cleared")
let afterRevocationTrial = try! JSONDecoder().decode(TrialState.self, from: Data(activationStore.read("trial")!.utf8))
check(afterRevocationTrial.started == originalActivationTrial.started, "revocation never restarts trial")
activationSession.invalidateAndCancel()

print("PASS: \(count) checks")
