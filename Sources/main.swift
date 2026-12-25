import AppKit
import Carbon
import ApplicationServices

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func selection(_ element: AXUIElement) -> NSRange? {
    guard let raw = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    let value = unsafeBitCast(raw, to: AXValue.self)
    guard AXValueGetType(value) == .cfRange else { return nil }
    var range = CFRange()
    guard AXValueGetValue(value, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
    return NSRange(location: range.location, length: range.length)
}
@discardableResult func setSelection(_ element: AXUIElement, _ range: NSRange) -> Bool {
    var cfRange = CFRange(location: range.location, length: range.length)
    guard let value = AXValueCreate(.cfRange, &cfRange) else { return false }
    return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
}
struct Field {
    let element: AXUIElement
    let value: String
    let range: NSRange
    let pid: pid_t
}
struct Edit {
    let element: AXUIElement
    let pid: pid_t
    let before: String
    let after: String
    let range: NSRange
    let originalSelection: NSRange
    let expectedValue: String
    let sourceLanguage: String?
}

final class App: NSObject, NSApplicationDelegate {
    let preferences = CorrectionPreferences()
    let license = LicenseManager()
    let shortcutPreferences = ShortcutPreferences(defaults: .standard)
    let shortcuts = GlobalShortcuts()
    var correctionShortcut: Shortcut { shortcuts.active[.correction] ?? .doubleShift }
    var undoShortcut: Shortcut { shortcuts.active[.undo] ?? .disabled }
    private var shortcutGate = ShortcutGate()
    var settingsWindow: SettingsWindow?
    var acceptance: NativeAcceptance?
    var status: NSStatusItem!
    var tap: CFMachPort?
    var source: CFRunLoopSource?
    private var tapThread: Thread?
    private var recovery: Process?
    private var nextMonitorRetry: TimeInterval = 0
    var detector = DoubleShift()
    var autoItem: NSMenuItem!
    var pauseItem: NSMenuItem!
    var info: NSMenuItem!
    var autoEnabled = UserDefaults.standard.bool(forKey: "autoEnabled")
    private var licenseTimer: Timer?
    var paused = false
    var lastEdit: Edit?
    private var lastEditGeneration: Int?
    private var backspaceUntil: TimeInterval = 0
    var autoGeneration = 0
    private var pendingAutomaticField: Field?
    private var typingLanguage: String?
    private var pendingBoundary = false
    var automaticDiagnostic = "idle"
    var keyboardSpaceCount = 0
    var tapRestartCount = 0
    private var automaticUndoPrefix: Field?
    @MainActor private lazy var updater = MacUpdater()
    private var restartUpdateItem: NSMenuItem!
    private var automaticUpdateItem: NSMenuItem!
    private var startupComplete = false
    private var keyboardConflict = false
    private let diagnostics = ProcessInfo.processInfo.environment["SHIFT_SWITCHER_DIAGNOSTICS"] == "1"
    let excluded = Set(["com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.VSCode", "dev.zed.Zed", "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.apple.dt.Xcode", "com.agilebits.onepassword7", "com.1password.1password", "com.apple.Passwords"])

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let unattendedTest = args.contains("--native-acceptance") || args.contains { $0.hasPrefix("--compatibility-acceptance=") }
        if !unattendedTest, !args.contains("--updated-from"), !args.contains("--skip-staged-update"),
           Bundle.main.bundleIdentifier == UpdateRelease.bundleID, updater.automatic, updater.hasPending {
            let background = args.contains("--background") ||
                NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem))?.booleanValue == true
            Task { @MainActor in
                if !(await updater.installSavedUpdate(background: background)) { finishStartup() }
            }
        } else { finishStartup() }
    }

    @MainActor private func finishStartup() {
        startupComplete = true
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(updateIndicator), name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        updateIndicator()
        let menu = NSMenu()
        info = NSMenuItem(title: "Исправление: выделение / последнее слово", action: nil, keyEquivalent: "")
        menu.addItem(info)
        menu.addItem(.separator())
        _ = item("Открыть Shift Switcher…", #selector(showSettings), menu)
        autoItem = item("Автоисправление RU ↔ EN · Pro", #selector(toggleAuto), menu)
        autoItem.state = autoEnabled && license.hasPro ? .on : .off
        pauseItem = item("Пауза", #selector(togglePause), menu)
        _ = item("Исправить символ слева от курсора", #selector(correctCharacter), menu)
        _ = item("Отменить последнее исправление", #selector(undo), menu)
        menu.addItem(.separator())
        _ = item("Разрешить управление текстом…", #selector(permissions), menu)
        _ = item("Подключить клавиатуру повторно", #selector(connect), menu)
        _ = item("Как пользоваться…", #selector(help), menu)
        if Bundle.main.bundleIdentifier == UpdateRelease.bundleID {
            _ = item("Проверить обновления…", #selector(checkUpdates), menu)
            restartUpdateItem = item("Перезапустить и обновить", #selector(restartForUpdate), menu)
            restartUpdateItem.isHidden = true
            automaticUpdateItem = item("Автоматически проверять обновления", #selector(toggleUpdateChecks), menu)
            automaticUpdateItem.state = updater.automatic ? .on : .off
            updater.onAvailable = { [weak self] ready in self?.restartUpdateItem.isHidden = !ready }
            updater.start()
        }
        menu.addItem(.separator())
        _ = item("Завершить Shift Switcher", #selector(quit), menu)
        status.menu = menu
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(checkKeyboardConflict), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(checkKeyboardConflict), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        checkKeyboardConflict()
        license.renewIfNeeded()
        licenseTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.recoverKeyboardMonitor()
            self?.updateIndicator(); self?.license.renewIfNeeded()
        }
        shortcuts.perform = { [weak self] action in
            guard let self = self, !self.paused else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard self.shortcutGate.accept(action, at: now) else { return }
            self.detector.reset(); self.autoGeneration += 1
            if action == 1 { self.correct(automatic: false) }
            else if action == 2 { self.undo() }
            else if action == 3 { self.correct(automatic: false, character: true) }
        }
        for action in ShortcutAction.allCases {
            let requested = shortcutPreferences[action]
            if !shortcuts.bind(action, to: requested) {
                let fallback: Shortcut = action == .character ? .disabled : action.standard
                _ = shortcuts.bind(action, to: fallback)
                report("\(requested.title) занято. Проверьте раздел «Клавиши».")
            }
        }
        fputs("accessibility=\(AXIsProcessTrusted()) inputMonitoring=\(CGPreflightListenEventAccess())\n", stderr)
        connect()
        finishMacUpdate(CommandLine.arguments)
        if Bundle.main.bundleIdentifier == UpdateRelease.bundleID,
           !CommandLine.arguments.contains(where: { $0.contains("-acceptance") }) {
            // A second crash during startup must not start a relaunch loop.
            let delay: TimeInterval = CommandLine.arguments.contains("--recovered") ? 60 : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.watchForCrash() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(resumeMonitoring),
            name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(resumeMonitoring),
            name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--compatibility-acceptance=") }) {
            let target = String(argument.dropFirst("--compatibility-acceptance=".count))
            acceptance = NativeAcceptance(app: self, target: target)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.acceptance?.start() }
        } else if CommandLine.arguments.contains("--native-acceptance") {
            acceptance = NativeAcceptance(app: self)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.acceptance?.start() }
        } else if !CommandLine.arguments.contains("--background") && NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem))?.booleanValue != true {
            showSettings()
        }
    }
    private func watchForCrash() {
        guard recovery == nil else { return }
        let helper = Process()
        helper.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ShiftRecovery")
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do { try helper.run(); recovery = helper }
        catch { report("Не удалось включить восстановление после сбоя") }
    }

    @objc private func resumeMonitoring() {
        detector.reset(); autoGeneration += 1; pendingAutomaticField = nil
        nextMonitorRetry = 0
        recoverKeyboardMonitor()
        updateIndicator()
    }

    @objc func showSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindow(app: self) }
        settingsWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if startupComplete { showSettings() }
        return true
    }
    func item(_ title: String, _ action: Selector, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self; menu.addItem(item); return item
    }
    func report(_ message: String, failure: Bool = false) {
        fputs("[Shift Switcher] \(message)\n", stderr)
        info.title = message
        updateIndicator()
        status.button?.toolTip = (status.button?.toolTip ?? "") + "\n" + message
        if failure { NSSound.beep() }
    }
    @objc func checkKeyboardConflict() {
        keyboardConflict = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.devdanpro.LangSwitcher").isEmpty
        if keyboardConflict { report("Конфликт клавиш: завершите оригинальный Lang Switcher") }
        else { updateIndicator() }
    }
    private func protectAutomaticPrefix(_ field: Field, value: String, end: Int) {
        automaticUndoPrefix = Field(element: field.element, value: (value as NSString).substring(to: end),
                                    range: NSRange(location: end, length: 0), pid: field.pid)
    }
    @objc func updateIndicator() {
        license.refresh()
        let automatic = autoEnabled && license.hasPro
        let input = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        var layout = "—"
        if let property = TISGetInputSourceProperty(input, kTISPropertyInputSourceLanguages) {
            let languages = Unmanaged<CFArray>.fromOpaque(property).takeUnretainedValue() as! [String]
            layout = languages.first?.uppercased() ?? "—"
        }
        let access = AXIsProcessTrusted(), keyboard = CGPreflightListenEventAccess()
        let permitted = access && keyboard
        let missing = !access && !keyboard ? "Нужны оба разрешения macOS" :
            (!access ? "Нужен Универсальный доступ" : "Нужен Мониторинг ввода")
        let state = keyboardConflict ? "Конфликт: завершите Lang Switcher" : (!permitted ? missing : (!monitorActive ? "Подключаю клавиатуру…" : (paused ? "Пауза" : (automatic ? "Автоисправление включено" : (license.hasPro ? "Ручное исправление" : "Free · ручное исправление")))))
        autoItem?.state = automatic ? .on : .off
        autoItem?.isEnabled = license.hasPro
        status.button?.title = "⇧⇧ \(layout)"
        status.button?.image = NSImage(systemSymbolName: (!permitted || !monitorActive || keyboardConflict) ? "exclamationmark.circle" : (paused ? "pause.circle" : (automatic ? "bolt.circle.fill" : "hand.point.up")), accessibilityDescription: state)
        status.button?.imagePosition = .imageLeading
        status.button?.toolTip = "Shift Switcher · \(layout) · \(state)\nНажмите, чтобы открыть настройки и отмену"
        status.button?.setAccessibilityLabel("Shift Switcher, \(layout), \(state)")
    }
    var monitorActive: Bool {
        guard let tap, CFMachPortIsValid(tap) else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    private func recoverKeyboardMonitor() {
        guard !monitorActive, CGPreflightListenEventAccess(), !IsSecureEventInputEnabled() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextMonitorRetry else { return }
        nextMonitorRetry = now + 5
        connectMonitor(quiet: true)
    }

    @objc func connect() {
        connectMonitor(quiet: false)
    }

    private func connectMonitor(quiet: Bool) {
        if let tap {
            detector.reset()
            pendingAutomaticField = nil
            autoGeneration += 1
            if CFMachPortIsValid(tap) {
                if !CGEvent.tapIsEnabled(tap: tap) {
                    CGEvent.tapEnable(tap: tap, enable: true)
                    tapRestartCount += 1
                }
                return
            }
            if let source { CFRunLoopSourceInvalidate(source) }
            source = nil
            self.tap = nil
        }
        let mask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue) | (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context = context else { return Unmanaged.passUnretained(event) }
            guard event.getIntegerValueField(.eventSourceUserData) != 0x535357,
                  let copy = event.copy() else { return Unmanaged.passUnretained(event) }
            let app = Unmanaged<App>.fromOpaque(context).takeUnretainedValue()
            // Never perform synchronous browser AX calls inside the system's
            // event-tap callback. They can exceed its watchdog deadline.
            DispatchQueue.main.async { app.handle(type, copy) }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap = tap else {
            if !quiet { report("Нужен доступ: Мониторинг ввода", failure: true) }
            return
        }
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let source = self.source
        tapThread = Thread {
            // Keep delivery responsive even while the main thread waits for AX.
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        tapThread?.name = "Shift Switcher keyboard monitor"
        tapThread?.start()
        report(AXIsProcessTrusted() ? "Готово — \(correctionShortcut.title)" : "Нужен доступ: Универсальный доступ")
    }
    func handle(_ type: CGEventType, _ event: CGEvent) {
        guard event.getIntegerValueField(.eventSourceUserData) != 0x535357 else { return }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapRestartCount += 1; detector.reset(); autoGeneration += 1; pendingAutomaticField = nil
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }; return
        }
        guard !paused, !IsSecureEventInputEnabled() else {
            detector.reset(); pendingAutomaticField = nil; autoGeneration += 1; return
        }
        if type == .leftMouseDown { detector.reset(); autoGeneration += 1; pendingAutomaticField = nil; return }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn])
        let time = Double(event.timestamp) / 1_000_000_000
        if type == .flagsChanged {
            if code == 56 || code == 60 {
                // Device-specific flags distinguish left/right releases when both are held.
                let deviceMask: UInt64 = code == 56 ? 0x00000002 : 0x00000004
                let down = event.flags.rawValue & deviceMask != 0
                if detector.shift(code: code, down: down, time: time, otherModifiers: !modifiers.isEmpty), correctionShortcut == .doubleShift {
                    autoGeneration += 1
                    DispatchQueue.main.async { self.correct(automatic: false) }
                }
            } else {
                detector.otherKey()
                if !modifiers.isEmpty { autoGeneration += 1; pendingAutomaticField = nil }
            }
        } else if type == .keyDown {
            detector.otherKey(); autoGeneration += 1
            if code == 49 { keyboardSpaceCount += 1; automaticDiagnostic = "space-observed" }
            // Respect the user's ordinary Undo even in hosts that keep their
            // own editing history. Protect only the exact expected restoration.
            if code == 6, modifiers == .maskCommand, !event.flags.contains(.maskShift),
               let edit = lastEdit, let current = sameField(Field(element: edit.element, value: edit.expectedValue, range: edit.range, pid: edit.pid)),
               current.value == edit.expectedValue {
                let restored = (edit.expectedValue as NSString).replacingCharacters(in: edit.range, with: edit.before)
                protectAutomaticPrefix(current, value: restored, end: edit.range.location + edit.before.utf16.count)
            }
            if diagnostics && code == 49 {
                fputs("[diagnostic] space auto=\(autoEnabled) pro=\(license.hasPro) modifiers=\(modifiers.rawValue) field=\(field() != nil) app=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")\n", stderr)
            }
            guard autoEnabled, license.hasPro, modifiers.isEmpty,
                  let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                  preferences.mode(for: bundle, defaultExclusions: excluded) == .automatic else {
                pendingAutomaticField = nil; return
            }
            let generation = autoGeneration
            if code == 51, shortcutPreferences.quickUndo, event.flags.contains(.maskShift), event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
               time <= backspaceUntil, let edit = lastEdit, lastEditGeneration == generation - 1 {
                pendingAutomaticField = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) {
                    self.undoAfterBackspace(edit, generation: generation)
                }
                return
            }
            guard AutomaticCorrection.continuesTyping(keyCode: code) else {
                pendingAutomaticField = nil
                return
            }
            if pendingAutomaticField == nil { pendingBoundary = false }
            if code == 49 { pendingBoundary = true }
            let beforeSpace = code != 49 && code != 51 && preferences.correctWhileTyping
            typingLanguage = beforeSpace ? currentInputLanguage() : nil
            if code == 49 || (beforeSpace && pendingAutomaticField == nil) {
                // Capture identity only. Chrome can temporarily expose a caret
                // beyond its older AX value while the space is being delivered.
                // Requiring a valid value/range here loses the entire retry.
                let anchor = focusedElement().map {
                    Field(element: $0.element, value: "", range: NSRange(location: 0, length: 0), pid: $0.pid)
                }
                // If AX is temporarily unavailable at the space, the last
                // typing anchor still has to match both settled reads.
                pendingAutomaticField = anchor ?? pendingAutomaticField
            }
            guard let field = pendingAutomaticField else { automaticDiagnostic = "missing-field-anchor"; return }
            automaticDiagnostic = "waiting-for-idle"
            let afterSpace = code == 49
            let delay = AutomaticCorrection.idleDelay(afterSpace: afterSpace, hasBoundary: pendingBoundary)
            let due = ProcessInfo.processInfo.systemUptime + delay
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                self.settleAutomatic(field, generation: generation, afterSpace: afterSpace, due: due)
            }
        }
    }

    private func settleAutomatic(_ field: Field, generation: Int, afterSpace: Bool, due: TimeInterval? = nil, previous: Field? = nil, attempts: Int = 6) {
        guard autoGeneration == generation else { return }
        guard !paused, autoEnabled, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == field.pid,
              typingLanguage == nil || typingLanguage == currentInputLanguage() else {
            pendingAutomaticField = nil
            return
        }
        let current = self.field()
        // A search input may publish its text and caret in separate AX updates.
        // Wait for two matching reads, without following focus to another field.
        if let current = current {
            guard current.pid == field.pid, CFEqual(current.element, field.element), current.range.length == 0 else {
                pendingAutomaticField = nil; automaticDiagnostic = "focus-or-selection-changed"; return
            }
            // Two identical stale reads can still describe the word before
            // the space. Require its delivery before editing any earlier text.
            if let previous, previous.value == current.value, previous.range == current.range,
               !afterSpace || AutomaticCorrection.spaceDelivered(in: current.value, caret: current.range.location) {
                pendingAutomaticField = nil
                correct(automatic: true, settled: current)
                return
            }
        }
        guard attempts > 0 else {
            pendingAutomaticField = nil; automaticDiagnostic = "AX-did-not-settle"; return
        }
        let lateness = due.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + AutomaticCorrection.nextRead(afterScheduledTime: lateness)) {
            self.settleAutomatic(field, generation: generation, afterSpace: afterSpace, previous: current, attempts: attempts - 1)
        }
    }

    private func focusedElement() -> (element: AXUIElement, pid: pid_t)? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              !CorrectionPreferences.protectedApps.contains(app.bundleIdentifier ?? "") else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let raw = attribute(root, kAXFocusedUIElementAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(raw, to: AXUIElement.self)
        guard (attribute(element, kAXSubroleAttribute) as? String) != "AXSecureTextField" else { return nil }
        return (element, app.processIdentifier)
    }
    func field() -> Field? {
        guard let focused = focusedElement(),
              let value = attribute(focused.element, kAXValueAttribute) as? String,
              let range = selection(focused.element), NSMaxRange(range) <= (value as NSString).length else { return nil }
        return Field(element: focused.element, value: value, range: range, pid: focused.pid)
    }
    @objc func correctCharacter() { correct(automatic: false, character: true) }
    func correct(automatic: Bool, character: Bool = false, settled: Field? = nil) {
        if automatic { automaticDiagnostic = "checking" }
        if !automatic { pendingAutomaticField = nil }
        guard !keyboardConflict else {
            if !automatic { report("Сначала завершите оригинальный Lang Switcher", failure: true) }; return
        }
        guard !paused, let field = settled ?? field() else {
            if !automatic { report("Поле недоступно. Проверьте Универсальный доступ", failure: true) }; return
        }
        guard let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return }
        let mode = preferences.mode(for: bundle, defaultExclusions: excluded)
        guard mode != .disabled, !automatic || mode == .automatic else {
            if !automatic { report("Для этого приложения исправление отключено", failure: true) }; return
        }
        // A second manual correction restores the exact edit, including a mixed
        // source word. Re-converting a now-uniform word would change its prefix.
        if !automatic, !character, let edit = lastEdit, field.pid == edit.pid,
           CFEqual(field.element, edit.element), field.value == edit.expectedValue {
            let expectedSelection = edit.originalSelection.length > 0 ? edit.range : NSRange(
                location: edit.originalSelection.location + edit.after.utf16.count - edit.before.utf16.count, length: 0)
            // Chrome may move its caret during input-source handoff. With no
            // intervening user key/click, this command still undoes our last
            // edit. Any user interaction keeps the normal caret-based rule.
            if field.range == expectedSelection || lastEditGeneration.map({ $0 + 1 == autoGeneration }) == true {
                undo(); return
            }
        }
        let ns = field.value as NSString
        let range: NSRange
        let after: String
        if automatic {
            var minimumLocation = 0
            if let undo = automaticUndoPrefix {
                if undo.pid == field.pid, CFEqual(undo.element, field.element), field.value.hasPrefix(undo.value) {
                    minimumLocation = undo.range.location
                } else { automaticUndoPrefix = nil }
            }
            guard license.hasPro, field.range.length == 0,
                  let plan = AutomaticCorrection.plan(in: field.value, caret: field.range.location, minimumLocation: minimumLocation,
                    typingLanguage: preferences.correctWhileTyping ? typingLanguage : nil, onlyLast: !pendingBoundary,
                    protectedPrefix: { self.preferences.protectsPrefix($0) },
                    valid: { self.validWord($0, language: $1) }, ignored: { self.preferences.ignores($0) }) else {
                automaticDiagnostic = "no-plan-or-protected-prefix"; return
            }
            range = plan.range; after = plan.text
        } else if field.range.length > 0 {
            range = field.range; after = Layout.convert(ns.substring(with: range), sourceLanguage: currentInputLanguage())
        } else if character {
            guard let symbol = Layout.previousCharacter(in: field.value, caret: field.range.location) else { return }
            range = symbol; after = Layout.convert(ns.substring(with: symbol), sourceLanguage: currentInputLanguage())
        } else {
            guard let word = Layout.lastWord(in: field.value, caret: field.range.location, skipWhitespace: true) else {
                report("Нет слова перед курсором", failure: true); return
            }
            range = word; after = Layout.convert(ns.substring(with: word))
        }
        let before = ns.substring(with: range)
        guard before != after else {
            if !automatic { report("Этот символ совпадает в RU/EN — заменять нечего") }; return
        }
        let sourceLanguage = Layout.language(in: before) ?? currentInputLanguage()
        let targetLanguage = Layout.language(in: after) ?? (sourceLanguage == "ru" ? "en" : "ru")
        guard replace(field: field, range: range, text: after) else {
            if automatic { automaticDiagnostic = "replacement-not-confirmed" }
            if !automatic { report("Не удалось безопасно заменить текст в этом поле", failure: true) }; return
        }
        let expected = ns.replacingCharacters(in: range, with: after)
        let newRange = NSRange(location: range.location, length: (after as NSString).length)
        if field.range.length > 0 { setSelection(field.element, newRange) }
        else {
            let caret = field.range.location + newRange.length - range.length
            setSelection(field.element, NSRange(location: caret, length: 0))
        }
        lastEdit = Edit(element: field.element, pid: field.pid, before: before, after: after, range: newRange, originalSelection: field.range, expectedValue: expected, sourceLanguage: sourceLanguage)
        lastEditGeneration = autoGeneration
        backspaceUntil = automatic ? ProcessInfo.processInfo.systemUptime + 2 : 0
        if !automatic {
            protectAutomaticPrefix(field, value: expected, end: NSMaxRange(newRange))
            if before.count >= 3, after.count >= 3,
               before.allSatisfy(\.isLetter), after.allSatisfy(\.isLetter),
               !validWord(before, language: sourceLanguage ?? "en"),
               !validWord(after, language: targetLanguage) {
                _ = preferences.addKnownWord(after)
            }
        }
        guard switchInput(for: after, language: targetLanguage) else {
            report("Текст исправлен, но macOS не переключила раскладку", failure: true); return
        }
        if automatic { automaticDiagnostic = "corrected" }
        let undoHint = shortcutPreferences.quickUndo ? "⇧⌫" : (undoShortcut == .disabled ? correctionShortcut.title : undoShortcut.title)
        report(automatic ? "Автоматически исправлено · отменить \(undoHint)" : "Раскладка исправлена · повторите \(correctionShortcut.title) для обратной замены")
    }
    private func sameField(_ field: Field) -> Field? {
        guard let current = self.field(), current.pid == field.pid, CFEqual(current.element, field.element) else { return nil }
        return current
    }
    private func awaitValue(_ expected: String, field: Field, selection expectedSelection: NSRange? = nil) -> Bool {
        for _ in 0..<60 {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == field.pid else { return false }
            if let current = self.field() {
                guard current.pid == field.pid, CFEqual(current.element, field.element) else { return false }
                if current.value == expected && (expectedSelection.map { current.range == $0 } ?? true) { return true }
            }
            // AX may temporarily lack a valid caret while Chrome updates a
            // search input. Missing data is not evidence of a focus change.
            usleep(5000)
        }
        return false
    }
    func replace(field: Field, range: NSRange, text: String) -> Bool {
        guard let current = sameField(field), current.value == field.value, current.range == field.range,
              setSelection(field.element, range) else { return false }
        for _ in 0..<16 {
            guard let selected = sameField(field), selected.value == field.value else { return false }
            if selected.range == range { break }
            usleep(5000)
        }
        guard let selected = sameField(field), selected.value == field.value, selected.range == range else { return false }
        let expected = (field.value as NSString).replacingCharacters(in: range, with: text)
        // Pick exactly one write path. An AX setter may apply late in a web
        // host; following it with Unicode insertion can duplicate the result.
        let hosts: Set<String> = ["com.apple.Safari", "com.google.Chrome", "com.apple.Notes", "com.openai.codex"]
        if !hosts.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") {
            var settable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(field.element, kAXSelectedTextAttribute as CFString, &settable) == .success,
                  settable.boolValue,
                  AXUIElementSetAttributeValue(field.element, kAXSelectedTextAttribute as CFString, text as CFString) == .success else {
                setSelection(field.element, field.range); return false
            }
            return awaitValue(expected, field: field)
        }
        guard hosts.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""),
              CGPreflightPostEventAccess(), text.utf16.count <= 256, let chunks = TextEvents.chunks(text),
              let unchanged = sameField(field), unchanged.value == field.value, unchanged.range == range else {
            if let unchanged = sameField(field), unchanged.value == field.value, unchanged.range == range { setSelection(field.element, field.range) }
            return false
        }
        var value = field.value, replacement = range
        for chunk in chunks {
            guard awaitValue(value, field: field, selection: replacement) else { return false }
            let units = Array(chunk.utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
                event.flags = []
                event.setIntegerValueField(.eventSourceUserData, value: 0x535357)
                if down { units.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress!) } }
                event.postToPid(field.pid)
            }
            value = (value as NSString).replacingCharacters(in: replacement, with: chunk)
            let caret = NSRange(location: replacement.location + units.count, length: 0)
            // Chrome publishes AX value and caret separately. Do not abort the
            // next chunk merely because its value arrived before its caret.
            guard awaitValue(value, field: field, selection: caret) else { return false }
            replacement = caret
        }
        return value == expected
    }
    func validWord(_ word: String, language: String) -> Bool {
        if preferences.knows(word, language: language) { return true }
        let checker = NSSpellChecker.shared
        guard checker.availableLanguages.contains(language) else { return false }
        return checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }
    func currentInputLanguage() -> String? {
        let input = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        guard let property = TISGetInputSourceProperty(input, kTISPropertyInputSourceLanguages) else { return nil }
        return (Unmanaged<CFArray>.fromOpaque(property).takeUnretainedValue() as! [String]).first
    }
    @discardableResult func switchInput(for text: String, language override: String? = nil) -> Bool {
        guard let language = override ?? Layout.language(in: text) else { return true }
        func matches(_ input: TISInputSource) -> Bool {
            guard let property = TISGetInputSourceProperty(input, kTISPropertyInputSourceLanguages) else { return false }
            let languages = Unmanaged<CFArray>.fromOpaque(property).takeUnretainedValue() as! [String]
            return languages.first == language
        }
        if matches(TISCopyCurrentKeyboardInputSource().takeRetainedValue()) { updateIndicator(); return true }
        let filter = [kTISPropertyInputSourceIsSelectCapable as String: true,
                      kTISPropertyInputSourceIsEnabled as String: true,
                      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String] as CFDictionary
        let sources = TISCreateInputSourceList(filter, false).takeRetainedValue() as! [TISInputSource]
        for input in sources where matches(input) {
            if TISSelectInputSource(input) == noErr,
               matches(TISCopyCurrentKeyboardInputSource().takeRetainedValue()) {
                updateIndicator(); return true
            }
        }
        return false
    }
    // The monitor is listen-only. Wait for the host to delete exactly one
    // character, then restore only our own edit in the same field.
    private func undoAfterBackspace(_ edit: Edit, generation: Int, retries: Int = 4) {
        guard generation == autoGeneration, !paused, !keyboardConflict, lastEditGeneration == generation - 1,
              let current = field(), current.pid == edit.pid, CFEqual(current.element, edit.element) else { return }
        let caret = edit.originalSelection.location + edit.range.length - edit.before.utf16.count
        guard let range = AutomaticCorrection.backspaceRange(expected: edit.expectedValue, edit: edit.range,
                caret: caret, current: current.value, selection: current.range) else {
            if retries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
                    self.undoAfterBackspace(edit, generation: generation, retries: retries - 1)
                }
            }
            return
        }
        guard replace(field: current, range: range, text: edit.before) else { return }
        let end = range.location + edit.before.utf16.count
        setSelection(current.element, NSRange(location: end, length: 0))
        let restored = (current.value as NSString).replacingCharacters(in: range, with: edit.before)
        protectAutomaticPrefix(current, value: restored, end: end)
        lastEdit = nil; lastEditGeneration = nil
        switchInput(for: edit.before, language: edit.sourceLanguage)
        report("Автоисправление отменено")
    }

    @objc func undo() {
        guard let edit = lastEdit, let current = field(), current.pid == edit.pid,
              CFEqual(current.element, edit.element), current.value == edit.expectedValue else {
            report("Отмена недоступна: текст или поле изменились", failure: true); return
        }
        guard replace(field: current, range: edit.range, text: edit.before) else { report("Не удалось отменить", failure: true); return }
        setSelection(current.element, edit.originalSelection)
        let restored = (current.value as NSString).replacingCharacters(in: edit.range, with: edit.before) as NSString
        let end = edit.range.location + edit.before.utf16.count
        protectAutomaticPrefix(current, value: restored as String, end: end)
        switchInput(for: edit.before, language: edit.sourceLanguage); lastEdit = nil; lastEditGeneration = nil; report("Исправление отменено")
    }
    @objc func toggleAuto() {
        autoEnabled.toggle(); autoGeneration += 1
        UserDefaults.standard.set(autoEnabled, forKey: "autoEnabled")
        autoItem.state = autoEnabled ? .on : .off
        report(autoEnabled ? "Автоисправление включено" : "Автоисправление выключено")
    }
    @objc func togglePause() {
        paused.toggle(); detector.reset(); autoGeneration += 1
        pauseItem.state = paused ? .on : .off
        updateIndicator()
    }
    @objc func permissions() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func help() {
        let alert = NSAlert()
        alert.messageText = "Shift Switcher"
        alert.informativeText = "Выделите текст и используйте \(correctionShortcut.title). Без выделения исправится последнее слово перед курсором. Повторное сочетание возвращает раскладку. Настройка клавиш — в «Личные правила → Клавиши».\n\nПосле пробела автоматика проверяет до 12 слов текущей строки. После первых трёх букв она распознаёт знакомые начала слов. Повторите сочетание исправления для отмены. Отдельная клавиша отмены настраивается в разделе «Клавиши», момент срабатывания — в разделе «Поведение». Соседние слова помогают различить одиночные буквы RU/EN. Правильные слова, адреса и числа сохраняются. Анализ локальный, по словарям macOS, без облачного ИИ. Для терминалов, редакторов кода и менеджеров паролей она по умолчанию отключена.\n\nНужны разрешения «Универсальный доступ» и «Мониторинг ввода». Подключение клавиатуры восстанавливается автоматически.\n\nТекст обрабатывается в памяти, не отправляется в сеть и не записывается в файлы. Поля без поддержки Accessibility пропускаются. Используйте один переключатель раскладки одновременно."
        alert.runModal()
    }
    @MainActor @objc func restartForUpdate() { updater.restartWithUpdate() }
    @MainActor @objc func checkUpdates() { updater.check(manual: true) }
    @MainActor @objc func toggleUpdateChecks() {
        updater.toggleAutomatic()
        automaticUpdateItem.state = updater.automatic ? .on : .off
    }
    @objc func quit() { NSApp.terminate(nil) }
}
// Inspect a staged bundle under its own signature without starting the
// keyboard monitor, opening a profile or requesting new system permissions.
if CommandLine.arguments.dropFirst().first == "--check-access" {
    print("accessibility=\(AXIsProcessTrusted()) inputMonitoring=\(CGPreflightListenEventAccess())")
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "--install-update" {
    do { try applyMacUpdate(CommandLine.arguments); exit(0) }
    catch { fputs("[Shift Switcher] Update install failed: \(error)\n", stderr); exit(1) }
}
if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.viktor.ShiftSwitcher").contains(where: { $0.processIdentifier != getpid() }) { exit(0) }
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.run()
