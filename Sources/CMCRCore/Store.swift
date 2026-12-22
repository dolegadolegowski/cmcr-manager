import Foundation
import Security

/// Persists hosts and settings as JSON in Application Support (override with `CMCR_CONFIG_DIR`).
public enum ConfigStore {
    public static var directory: URL { directory(environment: ProcessInfo.processInfo.environment) }

    /// The folder from `CMCR_CONFIG_DIR`; nil when the variable is not set or empty (e.g. an unset variable in a
    /// script), which means the default locations – for the configuration and the log alike (AUDIT KON-08).
    static func customDirectory(_ environment: [String: String]) -> URL? {
        guard let custom = environment["CMCR_CONFIG_DIR"], !custom.isEmpty else { return nil }
        return URL(fileURLWithPath: expandTilde(custom), isDirectory: true)
    }

    static func directory(environment: [String: String]) -> URL {
        if let custom = customDirectory(environment) { return custom }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CMCRManager", isDirectory: true)
    }

    static var hostsURL: URL { directory.appendingPathComponent("hosts.json") }
    static var settingsURL: URL { directory.appendingPathComponent("settings.json") }

    public static var logURL: URL { logURL(environment: ProcessInfo.processInfo.environment) }

    static func logURL(environment: [String: String]) -> URL {
        if let custom = customDirectory(environment) { return custom.appendingPathComponent("actions.log") }
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return lib.appendingPathComponent("Logs/CMCRManager/actions.log")
    }

    private static func ensureDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public static func loadHosts() -> [Machine] {
        loadHosts(at: hostsURL)
    }

    static func loadHosts(at url: URL) -> [Machine] {
        let loaded = loadHosts(from: url)
        let hosts = record(loaded, for: url)
        // Repeated ids were replaced: keep the original next to the list and save the repaired one, so that the new
        // ids (selection, own passwords) stay the same on the next start.
        if loaded.renumbered, !loaded.protect, let data = try? Data(contentsOf: url),
           backupCopy(of: url, data: data) != nil {
            _ = syncHosts(hosts, at: url)
        } else if !loaded.protect {
            // What the list was based on, so that what cmcrctl writes before this program's first save is merged in
            // (AUDIT KON-04, REV-04): the file's bytes – a damaged file's too, its original is kept as .bak – or none
            // when there is no file yet (a file created later counts as a change).
            remember(hosts, data: (try? Data(contentsOf: url)) ?? Data(), at: url)
        }
        return hosts
    }

    /// Returns why the list could not be saved (nil when it was, or when the file is protected – see `loadIssues`).
    @discardableResult
    public static func saveHosts(_ hosts: [Machine]) -> String? {
        syncHosts(hosts).problem
    }

    /// Saves the host list without undoing what another program (cmcrctl) wrote since this one last read or saved
    /// it (AUDIT KON-04): such changes are merged in (`Machine.merge`). Returns the list as saved, why it could not be
    /// saved (`problem`) and what the user must be told although it was saved (`issue`, see `syncHosts(_:at:)`).
    public static func syncHosts(_ hosts: [Machine]) -> (hosts: [Machine], problem: String?, issue: String?) {
        syncHosts(hosts, at: hostsURL)
    }

    /// The list as written by another program since it was last read or saved here, merged with `current`;
    /// nil when the file did not change (or cannot be read – a damaged file is dealt with by the next save, which keeps
    /// it as .bak and reports it, see `syncHosts(_:at:)`).
    public static func hostsChangedOutside(keeping current: [Machine]) -> [Machine]? {
        hostsChangedOutside(keeping: current, at: hostsURL)
    }

    // MARK: Changes made by another program

    /// The host list as this process last read or wrote it, with the file's bytes at that moment.
    struct SyncedHosts {
        var hosts: [Machine]
        var data: Data
    }

    private static let syncedHosts = Locked([String: SyncedHosts]())

    private static func remember(_ hosts: [Machine], data: Data, at url: URL) {
        syncedHosts.withValue { $0[url.path] = SyncedHosts(hosts: hosts, data: data) }
    }

    private enum OutsideChange {
        case none
        /// Changed, but not readable as a host list: the list it was based on and the file's bytes.
        case unreadable(base: [Machine], data: Data)
        /// The other program's list, the list it was based on and the file's bytes.
        case changed(base: [Machine], theirs: [Machine], data: Data)
    }

    private static func outsideChange(at url: URL) -> OutsideChange {
        guard let last = syncedHosts.withValue({ $0[url.path] }),
              let disk = try? Data(contentsOf: url), disk != last.data else { return .none }
        guard let theirs = try? JSONDecoder().decode([Machine].self, from: disk) else {
            return .unreadable(base: last.hosts, data: disk)
        }
        return .changed(base: last.hosts, theirs: Machine.withUniqueIDs(theirs).hosts, data: disk)
    }

    static func syncHosts(_ mine: [Machine], at url: URL) -> (hosts: [Machine], problem: String?, issue: String?) {
        if loadState.withValue({ $0.protected.contains(url.path) }) { return (mine, nil, nil) }
        var issue: String?
        var hosts = mine
        switch outsideChange(at: url) {
        case .changed(let base, let theirs, _):
            hosts = Machine.merge(base: base, mine: mine, theirs: theirs)
        case .unreadable(let base, let disk):
            // Changed outside and not readable as a list (a hand edit with a mistake): it is replaced only once its
            // original is kept next to it, and the user is told where (AUDIT REV-05). Its valid entries are taken over;
            // a damaged entry looks the same as a removed one, so nothing missing from it is removed.
            let name = url.lastPathComponent
            guard let backup = backupCopy(of: url, data: disk) else {
                return (mine, "Lista komputerów (\(name)) została zmieniona poza aplikacją i jest uszkodzona, a nie udało się "
                        + "zachować jej kopii, więc nie została zastąpiona. Popraw plik \(url.path).", nil)
            }
            let readable = Machine.withUniqueIDs(
                (try? JSONDecoder().decode([Lossy<Machine>].self, from: disk))?.compactMap(\.value) ?? []).hosts
            if readable.isEmpty {
                issue = "Lista komputerów (\(name)) zmieniona poza aplikacją była uszkodzona i nie dało się jej wczytać – "
                    + "zastąpiono ją listą z aplikacji. \(backupNote(backup))"
            } else {
                let ids = Set(readable.map(\.id))
                hosts = Machine.merge(base: base, mine: mine, theirs: readable + base.filter { !ids.contains($0.id) })
                issue = "Lista komputerów (\(name)) zmieniona poza aplikacją była częściowo uszkodzona – przejęto z niej "
                    + "poprawne wpisy, a wpisy uszkodzone lub usunięte w pliku zostały na liście bez zmian. \(backupNote(backup))"
            }
        case .none:
            break
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(hosts) else { return (hosts, "Nie można zapisać \(url.path)", nil) }
        if let problem = write(data, to: url) { return (hosts, problem, nil) }
        remember(hosts, data: data, at: url)
        return (hosts, nil, issue)
    }

    static func hostsChangedOutside(keeping current: [Machine], at url: URL) -> [Machine]? {
        guard case .changed(let base, let theirs, let data) = outsideChange(at: url) else { return nil }
        remember(theirs, data: data, at: url)
        return Machine.merge(base: base, mine: current, theirs: theirs)
    }

    public static func loadSettings() -> AppSettings {
        record(loadSettings(from: settingsURL), for: settingsURL)
    }

    /// Returns why the settings could not be saved (nil when they were, or when the file is protected).
    @discardableResult
    public static func saveSettings(_ settings: AppSettings) -> String? {
        save(settings, to: settingsURL)
    }

    // MARK: Damaged configuration

    struct Loaded<Value> {
        var value: Value
        var issue: String?
        /// The original could not be preserved, so it must not be overwritten.
        var protect = false
        /// Repeated host ids were replaced (`Machine.withUniqueIDs`).
        var renumbered = false
    }

    private struct LoadState {
        var issues: [String] = []
        var protected = Set<String>()
        var lastSaveError: String?
    }

    private static let loadState = Locked(LoadState())

    /// Problems found while loading the configuration (shown by the app). A damaged file is never replaced
    /// silently: its original is kept next to it as `<name>.<date>.bak`.
    public static var loadIssues: [String] { loadState.withValue { $0.issues } }

    /// Those of the problems that are about one of `files`.
    public static func issues(with files: [URL]) -> [String] {
        loadIssues.filter { issue in files.contains { issue.contains($0.lastPathComponent) } }
    }

    public static var lastSaveError: String? { loadState.withValue { $0.lastSaveError } }

    public static func clearLoadIssues() { loadState.withValue { $0.issues = [] } }

    static func record<Value>(_ r: Loaded<Value>, for url: URL) -> Value {
        loadState.withValue { s in
            if let issue = r.issue, !s.issues.contains(issue) { s.issues.append(issue) }
            if r.protect { s.protected.insert(url.path) }
        }
        return r.value
    }

    /// nil when the file does not exist yet.
    static func readIfPresent(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    static func loadHosts(from url: URL) -> Loaded<[Machine]> {
        var r = loadHostsKeepingIDs(from: url)
        let (hosts, renamed) = Machine.withUniqueIDs(r.value)
        guard !renamed.isEmpty else { return r }
        r.value = hosts
        r.renumbered = true
        let note = "Na liście komputerów powtarzał się identyfikator wpisu (np. skopiowany wpis w pliku): "
            + "\(renamed.joined(separator: ", ")) – nadano nowe. Te komputery używają teraz wspólnego hasła; "
            + "własne hasło ustaw ponownie w Konfiguracji › Komputery."
        r.issue = [r.issue, note].compactMap { $0 }.joined(separator: " ")
        return r
    }

    private static func loadHostsKeepingIDs(from url: URL) -> Loaded<[Machine]> {
        let data: Data
        do {
            guard let d = try readIfPresent(url) else { return Loaded(value: Machine.generate()) }
            data = d
        } catch {
            return Loaded(value: Machine.generate(),
                          issue: "Nie można odczytać listy komputerów (\(url.path)): \(error.localizedDescription). Zmiany listy nie będą zapisywane.",
                          protect: true)
        }
        if let hosts = try? JSONDecoder().decode([Machine].self, from: data) { return Loaded(value: hosts) }
        let backup = backupCopy(of: url, data: data)
        let note = backupNote(backup)
        let kept = (try? JSONDecoder().decode([Lossy<Machine>].self, from: data))?.compactMap(\.value) ?? []
        if !kept.isEmpty {
            return Loaded(value: kept,
                          issue: "Część wpisów listy komputerów była uszkodzona i została pominięta (wczytano \(kept.count)). \(note)",
                          protect: backup == nil)
        }
        return Loaded(value: Machine.generate(),
                      issue: "Lista komputerów (\(url.lastPathComponent)) jest uszkodzona – wczytano listę domyślną. \(note)",
                      protect: backup == nil)
    }

    static func loadSettings(from url: URL) -> Loaded<AppSettings> {
        let data: Data
        do {
            guard let d = try readIfPresent(url) else { return Loaded(value: AppSettings()) }
            data = d
        } catch {
            return Loaded(value: AppSettings(),
                          issue: "Nie można odczytać ustawień (\(url.path)): \(error.localizedDescription). Zmiany ustawień nie będą zapisywane.",
                          protect: true)
        }
        if let s = try? JSONDecoder().decode(AppSettings.self, from: data) { return Loaded(value: s) }
        let backup = backupCopy(of: url, data: data)
        let note = backupNote(backup)
        if let (s, bad) = salvage(AppSettings.self, from: data) {
            return Loaded(value: s,
                          issue: "Niektóre ustawienia były nieprawidłowe i przywrócono im wartości domyślne (\(bad.joined(separator: ", "))). \(note)",
                          protect: backup == nil)
        }
        return Loaded(value: AppSettings(),
                      issue: "Plik ustawień (\(url.lastPathComponent)) jest uszkodzony – przywrócono ustawienia domyślne. \(note)",
                      protect: backup == nil)
    }

    /// Keeps every value of a damaged JSON object that is still valid on its own, also inside nested objects – one
    /// bad field of a lesson routine keeps the routine's other fields (AUDIT REV-03) – and the type's decoder fills in
    /// defaults for the rest. Returns the dropped values as key paths ("start.wakeWaitMinutes"), sorted; nil when the
    /// data is not a JSON object at all.
    static func salvage<T: Decodable>(_ type: T.Type, from data: Data,
                                      decoder: JSONDecoder = JSONDecoder()) -> (value: T, dropped: [String])? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        /// Whether `value` alone, at `path` in an otherwise empty object, decodes.
        func decodes(_ value: Any, at path: [String]) -> Bool {
            let wrapped = path.reversed().reduce(value) { inner, key in [key: inner] }
            guard let one = try? JSONSerialization.data(withJSONObject: wrapped) else { return false }
            return (try? decoder.decode(T.self, from: one)) != nil
        }
        var bad: [String] = []
        /// The valid part of `value` at `path` (nil: none); what is dropped goes to `bad`.
        func kept(_ value: Any, at path: [String]) -> Any? {
            if decodes(value, at: path) { return value }
            guard let nested = value as? [String: Any], !nested.isEmpty else {
                bad.append(path.joined(separator: "."))
                return nil
            }
            var good: [String: Any] = [:]
            for (key, inner) in nested { good[key] = kept(inner, at: path + [key]) }
            if good.isEmpty { return nil }
            if decodes(good, at: path) { return good }
            bad.append(path.joined(separator: "."))
            return nil
        }
        var good: [String: Any] = [:]
        for (key, value) in object { good[key] = kept(value, at: [key]) }
        guard let d = try? JSONSerialization.data(withJSONObject: good), let value = try? decoder.decode(T.self, from: d)
        else { return nil }
        return (value, bad.sorted())
    }

    static func backupNote(_ backup: URL?) -> String {
        if let backup { return "Oryginał zachowano jako \(backup.lastPathComponent) w \(backup.deletingLastPathComponent().path)." }
        return "Nie udało się zachować kopii oryginału, więc zmiany nie będą zapisywane."
    }

    /// Copies a damaged file to `<name>.<date>.bak` (once per distinct content).
    static func backupCopy(of url: URL, data: Data) -> URL? {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let existing = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(name + ".") && $0.pathExtension == "bak" }
        if let same = existing.first(where: { (try? Data(contentsOf: $0)) == data }) {
            // By the path given, not the resolved one of the listing: the same problem has the same text every time.
            return dir.appendingPathComponent(same.lastPathComponent)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        for n in 0..<100 {
            let target = dir.appendingPathComponent("\(name).\(stamp)\(n == 0 ? "" : "-\(n)").bak")
            if fm.fileExists(atPath: target.path) { continue }
            do {
                try data.write(to: target, options: .withoutOverwriting)
                return target
            } catch {
                return nil
            }
        }
        return nil
    }

    public static func exportHosts(_ hosts: [Machine], to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(hosts).write(to: url, options: .atomic)
    }

    /// A host list saved with „Zapisz listę do pliku…”; a broken file names the place (AUDIT KON-13), as in cmcrctl.
    public static func importHosts(from url: URL) throws -> [Machine] {
        try decodeHosts(Data(contentsOf: url))
    }

    /// Writes `value` as JSON; returns the reason when that failed (read-only folder, full disk, locked file).
    @discardableResult
    static func save<T: Encodable>(_ value: T, to url: URL) -> String? {
        if loadState.withValue({ $0.protected.contains(url.path) }) { return nil }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return write(try enc.encode(value), to: url)
        } catch {
            return failedSave(url, error)
        }
    }

    private static func write(_ data: Data, to url: URL) -> String? {
        ensureDirectory(url.deletingLastPathComponent())
        do {
            try data.write(to: url, options: .atomic)
            loadState.withValue { $0.lastSaveError = nil }
            return nil
        } catch {
            return failedSave(url, error)
        }
    }

    /// `save` for files that only their owner may read (0600 from the first byte): written next to `url`, then renamed.
    static func savePrivately<T: Encodable>(_ value: T, to url: URL) -> String? {
        if loadState.withValue({ $0.protected.contains(url.path) }) {
            return "Nie można zapisać \(url.path): plik jest uszkodzony, a nie udało się zachować jego kopii."
        }
        ensureDirectory(url.deletingLastPathComponent())
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        do {
            let data = try enc.encode(value)
            let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.close()
            guard rename(temp.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            return nil
        } catch {
            unlink(temp.path)
            return failedSave(url, error)
        }
    }

    private static func failedSave(_ url: URL, _ error: Error) -> String {
        let message = "Nie można zapisać \(url.path): \(error.localizedDescription)"
        loadState.withValue { $0.lastSaveError = message }
        NSLog("CMCR: %@", message)
        return message
    }

    /// Writes the SSH_ASKPASS helper used to answer ssh password prompts from the Keychain-backed password.
    @discardableResult
    public static func ensureAskpass() -> String {
        ensureDirectory(directory)
        let url = directory.appendingPathComponent("askpass.sh")
        let script = "#!/bin/sh\nprintf '%s\\n' \"$CMCR_SSH_PASSWORD\"\n"
        if (try? String(contentsOf: url, encoding: .utf8)) != script {
            try? script.write(to: url, atomically: true, encoding: .utf8)
        }
        chmod(url.path, 0o700)
        return url.path
    }

    private static let logLock = NSLock()

    /// Appends one line to the audit log of performed actions.
    public static func log(_ line: String) {
        logLock.lock()
        defer { logLock.unlock() }
        let url = logURL
        ensureDirectory(url.deletingLastPathComponent())
        let data = logEntry(line, at: Date())
        if !append(data, to: url) {
            NSLog("CMCR: nie można dopisać do %@: %s", url.path, strerror(errno))
        }
    }

    /// One entry is one line: names from the iMacs (files, folders) may hold line breaks or other control
    /// characters that would forge entries, so they are written visibly escaped (AUDIT PLI-17).
    static func logEntry(_ line: String, at date: Date) -> Data {
        Data("\(ISO8601DateFormatter().string(from: date)) \(TerminalText.escape(line, keepBackslash: true))\n".utf8)
    }

    /// Appends `data` to the file (created when missing, never truncated) and reports whether it worked. A full
    /// disk only loses the line: the old FileHandle.write(_:) raised an Objective-C exception there, which Swift
    /// cannot catch, so the app or cmcrctl stopped in the middle of the work.
    static func append(_ data: Data, to url: URL) -> Bool {
        let fd = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        return data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, base + offset, buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }
}

/// Stores admin passwords in the login Keychain.
///
/// Values are cached in memory: every SSH call needs a password, and each Keychain read of an app whose
/// signature changed (rebuild, update) can show an access prompt. Misses are remembered for a minute.
public enum Keychain {
    /// `CMCR_KEYCHAIN_SERVICE` keeps tests away from the real items.
    static let defaultService = ProcessInfo.processInfo.environment["CMCR_KEYCHAIN_SERVICE"].flatMap { $0.isEmpty ? nil : $0 } ?? "pl.cmcr.manager"
    public static let sharedAccount = "admin-shared"
    static let missLifetime: TimeInterval = 60

    private struct Cache {
        var service = Keychain.defaultService
        var values: [String: String] = [:]
        var misses: [String: Date] = [:]
    }

    private static let cache = Locked(Cache())
    private static let environmentPassword = ProcessInfo.processInfo.environment["CMCR_PASSWORD"]

    /// Keychain service of the items; tests switch it so they never touch the app's real entries.
    static var service: String {
        get { cache.withValue { $0.service } }
        set { cache.withValue { $0 = Cache(service: newValue) } }
    }

    public static func account(for host: Machine) -> String { "admin-\(host.id.uuidString)" }

    public static func get(_ account: String) -> String? {
        let (service, cached, recentMiss) = cache.withValue { c in
            (c.service, c.values[account], c.misses[account].map { Date().timeIntervalSince($0) < missLifetime } ?? false)
        }
        if let cached { return cached }
        if recentMiss { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        var value: String?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data {
            value = String(data: data, encoding: .utf8)
        }
        cache.withValue { c in
            guard c.service == service else { return }
            if let value { c.values[account] = value } else { c.misses[account] = Date() }
        }
        return value
    }

    /// Whether an entry exists, checked without reading the secret (so it never shows an access prompt).
    public static func exists(_ account: String) -> Bool {
        let (service, cached) = cache.withValue { ($0.service, $0.values[account]) }
        if cached != nil { return true }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    @discardableResult
    public static func set(_ value: String?, for account: String) -> Bool {
        let service = cache.withValue { $0.service }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let ok: Bool
        if let value, !value.isEmpty {
            let data = Data(value.utf8)
            let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status == errSecItemNotFound {
                var add = base
                add[kSecValueData as String] = data
                add[kSecAttrLabel as String] = "CMCR Manager – hasło administratora"
                ok = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
            } else {
                ok = status == errSecSuccess
            }
        } else {
            let status = SecItemDelete(base as CFDictionary)
            ok = status == errSecSuccess || status == errSecItemNotFound
        }
        cache.withValue { c in
            guard c.service == service else { return }
            c.values[account] = nil
            c.misses[account] = nil
            if ok, let value, !value.isEmpty { c.values[account] = value }
        }
        return ok
    }

    /// Forgets cached values (e.g. after the Keychain was edited outside the app).
    public static func invalidateCache() {
        cache.withValue { c in
            c.values = [:]
            c.misses = [:]
        }
    }

    /// Password to use for a host: its own entry, or the shared one. `CMCR_PASSWORD` overrides both.
    public static func password(for host: Machine) -> String? {
        if let env = environmentPassword, !env.isEmpty { return env }
        if !host.usesSharedPassword, let own = get(account(for: host)), !own.isEmpty { return own }
        return get(sharedAccount)
    }
}

/// A value guarded by a lock.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withValue<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Decodes an array element, turning a damaged one into nil instead of failing the whole array.
struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
