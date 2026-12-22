import Foundation

/// One managed Mac. Defaults follow cmcr-helpers.sh: admin account `imacNN` on host `imacNN.local`.
public struct Machine: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var address: String
    public var user: String
    public var port: Int
    public var macAddress: String
    public var notes: String
    /// When false the host uses its own password from the Keychain instead of the shared one.
    public var usesSharedPassword: Bool
    /// Named groups (rows, rooms, classes) used to filter and select hosts.
    public var groups: [String] = []

    public init(id: UUID = UUID(), name: String, address: String, user: String, port: Int = 22,
                macAddress: String = "", notes: String = "", usesSharedPassword: Bool = true, groups: [String] = []) {
        self.id = id
        self.name = name
        self.address = address
        self.user = user
        self.port = port
        self.macAddress = macAddress
        self.notes = notes
        self.usesSharedPassword = usesSharedPassword
        self.groups = groups
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        address = try c.decode(String.self, forKey: .address)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? address
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? NSUserName()
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        macAddress = try c.decodeIfPresent(String.self, forKey: .macAddress) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        usesSharedPassword = try c.decodeIfPresent(Bool.self, forKey: .usesSharedPassword) ?? true
        groups = try c.decodeIfPresent([String].self, forKey: .groups) ?? []
    }

    /// `user@host` as used by ssh/scp.
    public var destination: String { "\(user)@\(address)" }

    /// Name of the per-host local folder (cmcr-helpers uses the host name, e.g. `imac04.local`).
    public var folderKey: String { address }

    /// Mirrors the loop at the top of cmcr-helpers.sh (imac01…imac15 @ imacNN.local).
    public static func generate(prefix: String = "imac", start: Int = 1, count: Int = 15,
                                digits: Int = 2, domain: String = "local") -> [Machine] {
        guard count > 0 else { return [] }
        return (start..<(start + count)).map { i in
            let user = prefix + String(format: "%0\(max(1, digits))d", i)
            let address = domain.isEmpty ? user : "\(user).\(domain)"
            return Machine(name: user, address: address, user: user)
        }
    }

    /// The list with every repeated `id` replaced by a new one (the first entry keeps it). A copied hosts.json entry
    /// keeps the original's id: two Macs with one id share a row, a status and an own password, and the lesson
    /// routines (dictionaries by id) would stop the app. The copy falls back to the shared password, because the
    /// Keychain item of an own password belongs to the old id. `renamed` lists the entries that got a new id.
    public static func withUniqueIDs(_ hosts: [Machine]) -> (hosts: [Machine], renamed: [String]) {
        var seen = Set<UUID>()
        var renamed: [String] = []
        let fixed = hosts.map { host -> Machine in
            guard seen.insert(host.id).inserted else {
                var copy = host
                copy.id = UUID()
                copy.usesSharedPassword = true
                seen.insert(copy.id)
                renamed.append(host.name)
                return copy
            }
            return host
        }
        return (fixed, renamed)
    }

    /// Three-way merge of host lists by id (AUDIT KON-04). `base` is the list both sides started from: the app's
    /// `mine` and `theirs` written meanwhile by cmcrctl (`hosts add/remove/set`, `rename-computer --update-list`).
    /// An entry changed or removed on one side only takes that side's version; one changed on both sides keeps
    /// `mine`; one removed on one side and changed on the other is kept (nothing is lost). Entries keep the order
    /// of `mine`; those added in `theirs` follow the entry they follow there.
    public static func merge(base: [Machine], mine: [Machine], theirs: [Machine]) -> [Machine] {
        func index(_ list: [Machine]) -> [UUID: Machine] {
            Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let b = index(base), t = index(theirs), m = index(mine)
        var result: [Machine] = []
        for mineEntry in mine {
            guard let old = b[mineEntry.id] else { result.append(mineEntry); continue }   // added here
            if let theirEntry = t[mineEntry.id] {
                result.append(mineEntry == old ? theirEntry : mineEntry)
            } else if mineEntry != old {
                result.append(mineEntry)                     // removed there, but changed here: keep
            }
        }
        for (i, theirEntry) in theirs.enumerated() where m[theirEntry.id] == nil {
            if let old = b[theirEntry.id], old == theirEntry { continue }   // removed here, unchanged there
            let after = theirs[..<i].reversed().first { entry in result.contains { $0.id == entry.id } }
            let at = after.flatMap { a in result.firstIndex { $0.id == a.id } }.map { $0 + 1 } ?? 0
            result.insert(theirEntry, at: at)
        }
        return result
    }

    /// Number embedded in the host name (`imac04` → 4); used by the CLI like `cmcr-exec cmd 4`.
    public var number: Int? {
        let digits = name.reversed().prefix { $0.isNumber }
        return digits.isEmpty ? nil : Int(String(digits.reversed()))
    }
}

public struct Snippet: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var category: String
    public var name: String
    public var command: String
    public var asRoot: Bool

    public init(id: UUID = UUID(), category: String, name: String, command: String, asRoot: Bool = false) {
        self.id = id
        self.category = category
        self.name = name
        self.command = command
        self.asRoot = asRoot
    }
}

public extension Snippet {
    static let unityHub = "\"/Applications/Unity Hub.app/Contents/MacOS/Unity Hub\""

    /// Commands collected in cmcr-helpers (README.md and notes.md) plus everyday admin checks.
    static let builtIn: [Snippet] = [
        Snippet(category: "Podstawowe", name: "Kim jestem i katalog domowy (README)", command: "whoami; ls -l ~/"),
        Snippet(category: "Podstawowe", name: "Wolne miejsce na dysku (README)", command: "df -h"),
        Snippet(category: "Podstawowe", name: "Czas pracy i obciążenie", command: "uptime"),
        Snippet(category: "Podstawowe", name: "Wersja macOS", command: "sw_vers"),
        Snippet(category: "Podstawowe", name: "Zalogowany użytkownik", command: "stat -f%Su /dev/console"),
        Snippet(category: "Podstawowe", name: "Konta użytkowników", command: "dscl . list /Users UniqueID | awk '$2 >= 500'"),
        Snippet(category: "Podstawowe", name: "Zawartość folderu cmcr ucznia", command: "ls -la /Users/student/Public/cmcr"),
        Snippet(category: "Unity Hub (notes.md)", name: "Lista zainstalowanych edytorów",
                command: "\(unityHub) -- --headless editors --installed"),
        Snippet(category: "Unity Hub (notes.md)", name: "Instalacja edytora 6000.3.7f1",
                command: "\(unityHub) -- --headless install --version 6000.3.7f1 --architecture $(uname -m)"),
        Snippet(category: "Unity Hub (notes.md)", name: "Moduł Android dla 6000.3.7f1",
                command: "\(unityHub) -- --headless install-modules --version 6000.3.7f1 -m android --childModules"),
        Snippet(category: "Android SDK (notes.md)", name: "sdkmanager – API 32",
                command: "yes | /Applications/Unity/Hub/Editor/6000.3.7f1/PlaybackEngines/AndroidPlayer/SDK/cmdline-tools/16.0/bin/sdkmanager \"platform-tools\" \"platforms;android-32\""),
        Snippet(category: "Android SDK (notes.md)", name: "sdkmanager – API 34",
                command: "yes | /Applications/Unity/Hub/Editor/6000.3.7f1/PlaybackEngines/AndroidPlayer/SDK/cmdline-tools/16.0/bin/sdkmanager \"platform-tools\" \"platforms;android-34\""),
        Snippet(category: "Homebrew (notes.md)", name: "Instalacja Homebrew",
                command: "curl -fsSL -o \"$CMCR_TMP/brew-install.sh\" https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh && with_askpass env NONINTERACTIVE=1 /bin/bash \"$CMCR_TMP/brew-install.sh\" && brew --version"),
        Snippet(category: "Homebrew (notes.md)", name: "Oracle JDK", command: "with_askpass brew install oracle-jdk"),
        Snippet(category: "Homebrew (notes.md)", name: "Aktualizacja narzędzi brew (formuły)",
                command: "with_askpass brew update && with_askpass brew upgrade --formula"),
        Snippet(category: "System (root)", name: "Historia aktualizacji", command: "softwareupdate --history", asRoot: true),
        Snippet(category: "System (root)", name: "Ostatnie wpisy install.log", command: "tail -n 60 /var/log/install.log", asRoot: true),
        Snippet(category: "System (root)", name: "Włącz Wake-on-LAN", command: "pmset -a womp 1 && pmset -g | grep womp", asRoot: true),
    ]
}

public struct AppSettings: Codable, Equatable, Sendable {
    /// Account used by students (cmcr-helpers: `student`).
    public var studentUser = "student"
    /// Remote shared folder (cmcr-helpers: `/Users/student/Public/cmcr`).
    public var sharedFolder = "/Users/student/Public/cmcr"
    /// Local folder for pulled/pushed files (cmcr-helpers: `~/Public/cmcr`).
    public var localFolder = "~/Public/cmcr"
    /// Private key passed with `-i`; empty uses ssh defaults (~/.ssh/id_*).
    public var identityFile = ""
    public var connectTimeout = 5
    public var maxParallel = 8
    /// Extra `-o` options for ssh/scp, one `Key=Value` per line.
    public var extraSSHOptions = ""
    public var screenshotInterval = 10
    public var screenshotMaxSize = 1280
    public var screenshotQuality = 60
    /// Whether the observed student is told that the preview started. Off by default (the teacher switches it on in
    /// Settings › Podgląd ekranów); a saved value, either way, is always respected. Stored under its own key on
    /// purpose: the old `notifyOnObserve` key (from before the notice was mandatory) is ignored, so it can never
    /// switch the notice on or off by surprise.
    public var observeNotifyStudent = false
    /// Same as `observeNotifyStudent` (the name the preview code has always used).
    public var notifyOnObserve: Bool { observeNotifyStudent }
    /// Refuse to capture sessions of administrator accounts (preview only restricted/standard accounts).
    public var observeOnlyStandardAccounts = true
    /// Comma separated list of accounts that may be observed; empty means any (subject to the rule above).
    public var observeAllowedUsers = ""
    public var snippets: [Snippet] = []
    /// Share one SSH connection per Mac between operations (OpenSSH ControlMaster).
    public var reuseConnections = true
    /// „Sieć Wi‑Fi pracowni”: the network (SSID, exact – case and spaces count) the iMacs should use; empty = no check.
    public var labWiFi = ""
    /// Measure every iMac's connection speed by itself: a small sample after it comes online, then every 30 min.
    public var autoSpeedTest = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = AppSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        studentUser = try c.decodeIfPresent(String.self, forKey: .studentUser) ?? d.studentUser
        sharedFolder = try c.decodeIfPresent(String.self, forKey: .sharedFolder) ?? d.sharedFolder
        localFolder = try c.decodeIfPresent(String.self, forKey: .localFolder) ?? d.localFolder
        identityFile = try c.decodeIfPresent(String.self, forKey: .identityFile) ?? d.identityFile
        connectTimeout = try c.decodeIfPresent(Int.self, forKey: .connectTimeout) ?? d.connectTimeout
        maxParallel = try c.decodeIfPresent(Int.self, forKey: .maxParallel) ?? d.maxParallel
        extraSSHOptions = try c.decodeIfPresent(String.self, forKey: .extraSSHOptions) ?? d.extraSSHOptions
        screenshotInterval = try c.decodeIfPresent(Int.self, forKey: .screenshotInterval) ?? d.screenshotInterval
        screenshotMaxSize = try c.decodeIfPresent(Int.self, forKey: .screenshotMaxSize) ?? d.screenshotMaxSize
        screenshotQuality = try c.decodeIfPresent(Int.self, forKey: .screenshotQuality) ?? d.screenshotQuality
        observeOnlyStandardAccounts = try c.decodeIfPresent(Bool.self, forKey: .observeOnlyStandardAccounts) ?? d.observeOnlyStandardAccounts
        observeNotifyStudent = (try? c.decodeIfPresent(Bool.self, forKey: .observeNotifyStudent)) ?? d.observeNotifyStudent
        observeAllowedUsers = try c.decodeIfPresent(String.self, forKey: .observeAllowedUsers) ?? d.observeAllowedUsers
        snippets = try c.decodeIfPresent([Snippet].self, forKey: .snippets) ?? d.snippets
        reuseConnections = (try? c.decodeIfPresent(Bool.self, forKey: .reuseConnections)) ?? d.reuseConnections
        labWiFi = (try? c.decodeIfPresent(String.self, forKey: .labWiFi)) ?? d.labWiFi
        autoSpeedTest = (try? c.decodeIfPresent(Bool.self, forKey: .autoSpeedTest)) ?? d.autoSpeedTest
    }

    public var extraSSHOptionList: [String] {
        extraSSHOptions
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { $0.hasPrefix("-o") ? String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) : $0 }
    }

    public var observeAllowedUserList: [String] {
        observeAllowedUsers.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Replaces `{student}` with the configured student account.
    public func resolve(_ path: String) -> String {
        path.replacingOccurrences(of: "{student}", with: studentUser)
    }

    /// The student folder on the iMacs with `{student}` replaced (AUDIT PLI-03): what cmcr-push sends to, cmcr-pull
    /// and „Zbierz prace” read and the end of the lesson cleans.
    public var studentFolder: String { resolve(sharedFolder) }
}

public enum Reachability: String, Codable, Sendable {
    case unknown, checking, online, offline, authFailed, error

    /// State in plain words for the window and the reports a teacher opens (the CLI keeps the short `label`).
    public var displayName: String {
        switch self {
        case .online: return "Włączony"
        case .offline: return "Niedostępny"
        case .authFailed: return "Błąd logowania"
        case .error: return "Błąd połączenia"
        case .checking: return "Sprawdzanie…"
        case .unknown: return "Nie sprawdzono"
        }
    }

    public var label: String {
        switch self {
        case .unknown: return "nieznany"
        case .checking: return "sprawdzanie…"
        case .online: return "online"
        case .offline: return "offline"
        case .authFailed: return "błąd logowania"
        case .error: return "błąd"
        }
    }
}

public struct HostStatus: Sendable {
    public var reachability: Reachability = .unknown
    public var message = ""
    public var info: [String: String] = [:]
    public var updatedAt: Date?
    /// Last speed test of the connection with this Mac (SpeedTest.swift); kept across status refreshes.
    public var speed: SpeedSample?

    public init() {}

    public var osVersion: String? { info["os"].flatMap { $0.isEmpty ? nil : $0 } }
    public var consoleUser: String? { info["console"].flatMap { $0.isEmpty ? nil : $0 } }
    /// Accounts with a GUI session, also the ones left running in the background after "Przełącz użytkownika"
    /// (empty for a status from an older version, which knew only the console).
    public var sessionUsers: [String] {
        (info["sessions"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// Sessions running in the background, not at the screen.
    public var backgroundUsers: [String] { sessionUsers.filter { $0 != consoleUser } }
    /// Everyone whose unsaved work is at stake on this Mac: the account at the screen first, then the background ones.
    public var loggedInUsers: [String] { (consoleUser.map { [$0] } ?? []) + backgroundUsers }
    /// "uczen", "uczen2 (w tle)", "uczen, uczen2 (w tle)".
    public var loggedInText: String? {
        let background = backgroundUsers.isEmpty ? [] : [backgroundUsers.joined(separator: ", ") + " (w tle)"]
        let parts = (consoleUser.map { [$0] } ?? []) + background
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    public var model: String? { info["model"] }
    public var ip: String? { info["ip"].flatMap { $0.isEmpty ? nil : $0 } }
    /// MAC for Wake-on-LAN: the wired (Ethernet) port when there is one, otherwise the interface of the
    /// default route (which may be Wi-Fi).
    public var mac: String? { ethernetMAC ?? primaryMAC }
    /// MAC of the interface that carries the default route.
    public var primaryMAC: String? { value("mac") }
    public var ethernetMAC: String? { value("mac_ethernet") }
    /// All hardware ports as (device, MAC), from `macs=en0:aa:bb:…,en1:…`.
    public var macAddresses: [(device: String, mac: String)] {
        (info["macs"] ?? "").split(separator: ",").compactMap { item -> (device: String, mac: String)? in
            let parts = item.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), String(parts[1]))
        }
    }
    public var arch: String? { info["arch"] }
    public var isAdmin: Bool { info["admin"] == "yes" }

    public var serialNumber: String? { value("serial") }
    /// Bonjour name (`imac04` → imac04.local); a conflict shows up as `imac04-2`.
    public var localHostName: String? { value("lhn") }
    public var fileVaultOn: Bool? { flag("filevault") }
    public var sipEnabled: Bool? { flag("sip") }
    /// `on`, `off` or `blockall` (blocks all incoming connections, including SSH).
    public var firewall: String? { value("firewall") }
    public var wakeOnLANEnabled: Bool? { info["womp"].map { $0 == "1" } }
    public var autoRestartEnabled: Bool? { info["autorestart"].map { $0 == "1" } }
    /// Repeating `pmset` events, e.g. "wakepoweron at 7:30AM weekdays only; shutdown at 5:00PM weekdays only".
    public var powerSchedule: String? { value("power_schedule") }
    public var lastConsoleUser: String? { value("last_user") }
    public var lastConsoleLogin: Date? {
        guard let s = value("last_login") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)
    }
    public var loadAverage: String? { value("load") }
    public var unityEditors: [String] {
        (info["unity"] ?? "").split(separator: ",").map(String.init)
    }
    public var hasHomebrew: Bool? { info["brew"].map { $0 == "yes" } }
    /// Version of the setup script recorded in /Library/Application Support/CMCR/setup.json.
    public var setupVersion: String? { value("setup_version") }
    public var setupResult: String? { value("setup_result") }
    public var setupTodo: Int? { value("setup_todo").flatMap { Int($0) } }
    /// Whether the SSH session has "Full Disk Access for remote users" (needed for Desktop/Documents).
    public var remoteFullDiskAccess: Bool? { info["fda"].map { $0 == "yes" } }
    /// Only reported by `Scripts.status(checkSudo: true)`.
    public var sudoWithoutPassword: Bool? { info["sudo_nopass"].map { $0 == "yes" } }

    private func value(_ key: String) -> String? { info[key].flatMap { $0.isEmpty ? nil : $0 } }
    private func flag(_ key: String) -> Bool? {
        switch info[key] {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }

    public var bootDate: Date? {
        guard let s = info["boot"], let t = TimeInterval(s) else { return nil }
        return Date(timeIntervalSince1970: t)
    }

    public var uptimeText: String? {
        guard let boot = bootDate else { return nil }
        let secs = Int(Date().timeIntervalSince(boot))
        let d = secs / 86_400, h = (secs % 86_400) / 3600, m = (secs % 3600) / 60
        return d > 0 ? "\(d) d \(h) h" : "\(h) h \(m) min"
    }

    public var diskText: String? {
        guard let parts = info["disk"]?.split(separator: " "), parts.count == 2,
              let total = Double(parts[0]), let free = Double(parts[1]), total > 0 else { return nil }
        return String(format: "%.0f / %.0f GB wolne", free / 1_048_576, total / 1_048_576)
    }
}

public struct RunningApp: Identifiable, Hashable, Sendable {
    public var pid: Int
    public var name: String
    public var bundlePath: String
    public var id: Int { pid }
    /// Background agents and system UI services (Finder, Dock, menu extras, agents in Library folders). Everything else
    /// is the student's app: Safari (since macOS 13 it runs from a cryptex), apps started from Downloads, a disk
    /// image (Gatekeeper's App Translocation copy) or a USB stick.
    public var isSystem: Bool {
        let p = bundlePath
        if p.contains("/AppTranslocation/") { return false }
        if p.hasPrefix("/System/Volumes/Preboot/Cryptexes/") { return !p.contains("/Applications/") }
        if p.hasPrefix("/System/Applications/") { return false }
        if ["/System/", "/Library/", "/usr/", "/private/", "/opt/", "/bin/", "/sbin/"].contains(where: { p.hasPrefix($0) }) {
            return true
        }
        return p.hasPrefix("/Users/") && p.contains("/Library/")
    }
}
