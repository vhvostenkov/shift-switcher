import AppKit
import CryptoKit
import ServiceManagement

private struct SignedUpdate: Decodable {
    let payload: Data
    let signature: Data
}

struct UpdateRelease: Decodable {
    static let feed = URL(string: "https://vhvost.com/shift-switcher/downloads/restart-update.json")!
    static let bundleID = "local.viktor.ShiftSwitcher"
    private static let publicKey = "KWJ0pQmLV+QyNTbiGsi/mU4MGt/ungVsYNfegu4Zzpc="

    struct Package: Decodable {
        let bytes: Int
        let sha256: String
    }

    let schema: Int
    let version: String
    let mac: Package
    let windows: Package

    static func parse(_ data: Data, trustedKey: String? = nil) throws -> Self {
        guard data.count <= 8192 else { throw UpdateError.invalid }
        let envelope = try JSONDecoder().decode(SignedUpdate.self, from: data)
        guard let rawKey = Data(base64Encoded: trustedKey ?? publicKey) else { throw UpdateError.invalid }
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
        guard key.isValidSignature(envelope.signature, for: envelope.payload) else { throw UpdateError.invalid }
        let release = try JSONDecoder().decode(Self.self, from: envelope.payload)
        guard release.schema == 1, components(release.version) != nil,
              (1 ... 32 * 1024 * 1024).contains(release.mac.bytes),
              release.mac.sha256.utf8.count == 64 else { throw UpdateError.invalid }
        return release
    }

    static func components(_ version: String) -> [Int]? {
        let pieces = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = pieces.compactMap { Int($0) }
        guard numbers.count == 3, pieces.count == 3,
              numbers.allSatisfy({ (0...999999).contains($0) }),
              numbers.map(String.init).joined(separator: ".") == version else { return nil }
        return numbers
    }

    func newer(than version: String) -> Bool {
        guard let current = Self.components(version), let next = Self.components(self.version) else { return false }
        return current.lexicographicallyPrecedes(next)
    }

    var macURL: URL {
        URL(string: "https://github.com/vhvostenkov/shift-switcher/releases/download/v\(version)/Shift-Switcher-Mac.zip")!
    }
}

enum UpdateError: Error { case invalid, commandFailed }

// Save feed and ZIP together, so a quit during download cannot leave an installable partial package.
private struct PendingMacUpdate: Codable {
    let feed: Data
    let archive: Data

    func verifiedRelease() throws -> UpdateRelease {
        let release = try UpdateRelease.parse(feed)
        guard archive.count == release.mac.bytes,
              SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == release.mac.sha256 else {
            throw UpdateError.invalid
        }
        return release
    }
}

@MainActor
final class MacUpdater {
    private var busy = false
    private var schedule: Timer?
    private let defaults = UserDefaults.standard
    private let autoKey = "checkForUpdatesAutomatically"
    private var pendingURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(UpdateRelease.bundleID, isDirectory: true)
            .appendingPathComponent("pending-update.plist")
    }
    private var installed: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var automatic: Bool { defaults.object(forKey: autoKey) as? Bool ?? true }
    var hasPending: Bool { FileManager.default.fileExists(atPath: pendingURL.path) }
    var onAvailable: ((Bool) -> Void)?

    func start() {
        guard Bundle.main.bundleIdentifier == UpdateRelease.bundleID else { return }
        if hasPending { onAvailable?(true) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if let self, self.automatic { self.check(manual: false) }
        }
        schedule = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor [weak self] in
                if let self, self.automatic { self.check(manual: false) }
            }
        }
    }

    func toggleAutomatic() {
        defaults.set(!automatic, forKey: autoKey)
        if automatic { check(manual: false) }
    }

    func check(manual: Bool) {
        guard !busy, Bundle.main.bundleIdentifier == UpdateRelease.bundleID else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let feed = try await Self.fetch(UpdateRelease.feed, limit: 8192)
                let release = try UpdateRelease.parse(feed)
                guard release.newer(than: installed) else {
                    if manual { message("У вас актуальная версия Shift Switcher.") }
                    return
                }
                let cached = try? pending()
                if cached?.feed != feed || (try? cached?.verifiedRelease()) == nil {
                    let archive = try await Self.verifiedArchive(release)
                    guard manual || automatic else { return }
                    let encoder = PropertyListEncoder()
                    encoder.outputFormat = .binary
                    let data = try encoder.encode(PendingMacUpdate(feed: feed, archive: archive))
                    try FileManager.default.createDirectory(at: pendingURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try data.write(to: pendingURL, options: .atomic)
                }
                onAvailable?(true)
                if manual { message("Обновление готово. Перезапустите Shift Switcher из меню.") }
            } catch {
                if manual { message("Не удалось проверить или скачать обновление. Попробуйте позже.") }
            }
        }
    }

    func restartWithUpdate() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            if !(await installSavedUpdate(background: false)) {
                message("Не удалось подготовить обновление. Текущая версия продолжает работать.")
            }
        }
    }

    private func pending() throws -> PendingMacUpdate {
        let handle = try FileHandle(forReadingFrom: pendingURL)
        defer { try? handle.close() }
        let limit = 34 * 1024 * 1024
        guard let data = try handle.read(upToCount: limit), !data.isEmpty, data.count < limit else { throw UpdateError.invalid }
        return try PropertyListDecoder().decode(PendingMacUpdate.self, from: data)
    }

    // Only the owner's restart command and startup call this method.
    func installSavedUpdate(background: Bool) async -> Bool {
        guard Bundle.main.bundleIdentifier == UpdateRelease.bundleID, hasPending else { return false }
        do {
            let update = try pending()
            let release = try update.verifiedRelease()
            guard release.newer(than: installed) else { throw UpdateError.invalid }
            try await handOff(release, update: update, background: background)
            // Consume only after the installer has verified the bundle and taken responsibility.
            try? FileManager.default.removeItem(at: pendingURL)
            NSApp.terminate(nil)
            return true
        } catch {
            // A bad or failed pending update must not prevent a normal startup.
            try? FileManager.default.removeItem(at: pendingURL)
            onAvailable?(false)
            return false
        }
    }

    private func message(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    nonisolated static func fetch(_ url: URL, limit: Int) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let (stream, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.expectedContentLength <= limit else { throw UpdateError.invalid }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw UpdateError.invalid }
            data.append(byte)
        }
        return data
    }

    nonisolated static func verifiedArchive(_ release: UpdateRelease) async throws -> Data {
        let bytes = try await Self.fetch(release.macURL, limit: release.mac.bytes)
        guard bytes.count == release.mac.bytes,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == release.mac.sha256 else {
            throw UpdateError.invalid
        }
        return bytes
    }

    private func handOff(_ release: UpdateRelease, update: PendingMacUpdate, background: Bool) async throws {
        let target = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard let executable = Bundle.main.executableURL else { throw UpdateError.invalid }
        let loginEnabled = SMAppService.mainApp.status == .enabled
        let parent = String(getpid())
        try await Task.detached {
            let files = FileManager.default
            let staging = target.deletingLastPathComponent().appendingPathComponent(".shift-switcher-update-" + UUID().uuidString)
            try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                let archive = staging.appendingPathComponent("update.zip")
                try update.archive.write(to: archive)
                try update.feed.write(to: staging.appendingPathComponent("signed-feed.json"))
                let helper = staging.appendingPathComponent("installer")
                try files.copyItem(at: executable, to: helper)
                let process = Process()
                process.executableURL = helper
                process.arguments = ["--install-update", parent, target.path, release.version, loginEnabled ? "login" : "manual", background ? "background" : "show"]
                process.currentDirectoryURL = staging
                try process.run()
                let started = staging.appendingPathComponent("started")
                for _ in 0..<300 where process.isRunning && !files.fileExists(atPath: started.path) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard process.isRunning, files.fileExists(atPath: started.path) else {
                    if process.isRunning { process.terminate(); process.waitUntilExit() }
                    throw UpdateError.commandFailed
                }
            } catch {
                try? files.removeItem(at: staging)
                throw error
            }
        }.value
    }
}

private func runUpdateCommand(_ executable: String, _ arguments: [String]) throws {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw UpdateError.commandFailed }
}

private func validateUpdatedBundle(_ candidate: URL, version: String, bundleID: String) throws {
    guard let app = Bundle(url: candidate), app.bundleIdentifier == bundleID,
          app.infoDictionary?["CFBundleShortVersionString"] as? String == version,
          app.executableURL?.lastPathComponent == "Shift Switcher" else { throw UpdateError.invalid }
    try runUpdateCommand("/usr/bin/codesign", ["--verify", "--deep", "--strict", candidate.path])
}

// Only invoked by the old app from a private staging directory on the same volume.
func applyMacUpdate(_ arguments: [String], bundleID: String = UpdateRelease.bundleID, trustedKey: String? = nil) throws {
    guard (6...7).contains(arguments.count), let oldPID = pid_t(arguments[2]), oldPID > 1 else { throw UpdateError.invalid }
    let files = FileManager.default
    let staging = URL(fileURLWithPath: arguments[0]).deletingLastPathComponent().resolvingSymlinksInPath()
    let target = URL(fileURLWithPath: arguments[3]).resolvingSymlinksInPath()
    guard staging.lastPathComponent.hasPrefix(".shift-switcher-update-"),
          staging.deletingLastPathComponent().path == target.deletingLastPathComponent().path,
          target.pathExtension == "app", Bundle(url: target)?.bundleIdentifier == bundleID else {
        throw UpdateError.invalid
    }
    let candidate = staging.appendingPathComponent("Shift Switcher.app")
    guard NSRunningApplication(processIdentifier: oldPID)?.bundleURL?.resolvingSymlinksInPath().path == target.path else {
        throw UpdateError.invalid
    }
    let feed = staging.appendingPathComponent("signed-feed.json")
    let feedSize = try feed.resourceValues(forKeys: [.fileSizeKey]).fileSize
    guard let feedSize, feedSize <= 8192 else { throw UpdateError.invalid }
    let release = try UpdateRelease.parse(Data(contentsOf: feed), trustedKey: trustedKey)
    let oldVersion = Bundle(url: target)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    let archive = staging.appendingPathComponent("update.zip")
    let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize
    guard release.version == arguments[4], release.newer(than: oldVersion), size == release.mac.bytes,
          SHA256.hash(data: try Data(contentsOf: archive)).map({ String(format: "%02x", $0) }).joined() == release.mac.sha256 else {
        throw UpdateError.invalid
    }
    try runUpdateCommand("/usr/bin/ditto", ["-x", "-k", archive.path, staging.path])
    try validateUpdatedBundle(candidate, version: release.version, bundleID: bundleID)
    try Data().write(to: staging.appendingPathComponent("started"), options: .withoutOverwriting)
    for _ in 0..<150 where kill(oldPID, 0) == 0 { Thread.sleep(forTimeInterval: 0.1) }
    guard kill(oldPID, 0) != 0 else { throw UpdateError.commandFailed }

    // APFS can exchange two directories atomically. The previous app remains in staging.
    func exchange() -> Bool { renameatx_np(AT_FDCWD, target.path, AT_FDCWD, candidate.path, UInt32(RENAME_SWAP)) == 0 }
    guard exchange() else {
        try? runUpdateCommand("/usr/bin/open", ["-g", "-a", target.path, "--args", "--background", "--skip-staged-update"])
        throw UpdateError.commandFailed
    }
    let ready = staging.appendingPathComponent("ready")
    let launchMode = arguments.last == "show" ? [] : ["--background"]
    do {
        try runUpdateCommand("/usr/bin/open", ["-g", "-n", "-a", target.path, "--args"] + launchMode + ["--updated-from", staging.path, arguments[5]])
        for _ in 0..<100 where !files.fileExists(atPath: ready.path) { Thread.sleep(forTimeInterval: 0.1) }
        if files.fileExists(atPath: ready.path) {
            try? files.removeItem(at: staging)
            return
        }
        // Keep the backup if the replacement is still running but has not reported readiness.
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains(where: { $0.bundleURL?.resolvingSymlinksInPath().path == target.path }) { return }
    } catch {}
    guard exchange() else { throw UpdateError.commandFailed }
    try runUpdateCommand("/usr/bin/open", ["-g", "-a", target.path, "--args", "--background", "--skip-staged-update"])
}

func finishMacUpdate(_ arguments: [String], bundleID: String = UpdateRelease.bundleID) {
    guard let flag = arguments.firstIndex(of: "--updated-from"), arguments.count == flag + 3 else { return }
    let staging = URL(fileURLWithPath: arguments[flag + 1]).resolvingSymlinksInPath()
    guard staging.lastPathComponent.hasPrefix(".shift-switcher-update-"),
          staging.deletingLastPathComponent().path == Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path,
          Bundle(url: staging.appendingPathComponent("Shift Switcher.app"))?.bundleIdentifier == bundleID else { return }
    if arguments[flag + 2] == "login", SMAppService.mainApp.status == .notRegistered {
        try? SMAppService.mainApp.register()
    }
    try? Data().write(to: staging.appendingPathComponent("ready"), options: .withoutOverwriting)
}
