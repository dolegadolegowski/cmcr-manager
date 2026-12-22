import Foundation

/// An application installed as a Homebrew cask that CMCR updates with its own action (Aktualizacje › Aktualizacje
/// aplikacji, `cmcrctl cask-update`, `Scripts.caskUpgrade`): Android Studio, known here, and every other program
/// Homebrew has on the iMacs, described by the check of the Mac itself (`CaskProgram`, CaskPrograms.swift).
///
/// A plain `brew upgrade` is not enough for such apps: casks with their own updater (`auto_updates`) are skipped by
/// it, Homebrew's metadata is not refreshed with HOMEBREW_NO_AUTO_UPDATE, the ~1.5 GB download prints nothing over ssh
/// (Ruby buffers its output, curl is silent without a terminal) and can stall forever, and an app open in a student's
/// session is replaced under the running IDE.
public struct CaskApp: Sendable, Equatable, Hashable {
    /// Homebrew cask token, e.g. `android-studio`.
    public var token: String
    /// The bundle in /Applications, e.g. `Android Studio.app`.
    public var appName: String
    /// Further bundles of the same cask in /Applications: any of them open counts as the program being open.
    public var moreApps: [String] = []
    /// CFBundleIdentifier, for the „Zakończ” Apple Event; empty for a program that is never closed.
    public var bundleID: String
    /// Name shown in messages.
    public var title: String
    /// Approximate download size in GB, for the confirmation („każdy komputer pobierze ok. 1,5 GB”).
    public var downloadGB: Double

    public init(token: String, appName: String, moreApps: [String] = [], bundleID: String = "", title: String,
                downloadGB: Double = 0) {
        self.token = token
        self.appName = appName
        self.moreApps = moreApps
        self.bundleID = bundleID
        self.title = title
        self.downloadGB = downloadGB
    }

    public static let androidStudio = CaskApp(token: "android-studio", appName: "Android Studio.app",
                                              bundleID: "com.google.android.studio", title: "Android Studio",
                                              downloadGB: 1.5)

    /// Owner's decision: only Android Studio may be closed at a student's (after its own confirmation, only for the
    /// accounts named there) or taken over from an installation without Homebrew. Every other program that somebody has
    /// open is skipped; `Scripts.caskUpgrade` ignores the quit policy for it.
    public var mayBeClosed: Bool { token == Self.androidStudio.token }

    /// The name in messages: „Android Studio” (neuter: „jest otwarte”) or „Program Firefox” („jest otwarty”).
    public var subject: String { mayBeClosed ? title : "Program \(title)" }
    var genitive: String { mayBeClosed ? title : "programu \(title)" }
    var accusative: String { mayBeClosed ? title : "program \(title)" }

    /// Casks the app and cmcrctl know by token.
    public static let known: [CaskApp] = [.androidStudio]

    public static func named(_ token: String) -> CaskApp? { known.first { $0.token == token } }

    /// A Homebrew cask token: lowercase letters, digits and `.+@_-`, not starting with `-` (never an option such as
    /// `--force`) and no `..` (never a path). Spaces, `;`, `/` and quotes are refused before anything is built.
    public static func isValidToken(_ token: String) -> Bool {
        guard let first = token.unicodeScalars.first, token.count <= 100, !token.contains("..") else { return false }
        func allowed(_ s: Unicode.Scalar, first: Bool) -> Bool {
            switch s {
            case "a"..."z", "0"..."9": return true
            case ".", "+", "@", "_", "-": return !first
            default: return false
            }
        }
        return allowed(first, first: true) && token.unicodeScalars.dropFirst().allSatisfy { allowed($0, first: false) }
    }

    /// A bundle name such as `Android Studio.app`: no path, no line break.
    public static func isValidAppName(_ name: String) -> Bool {
        name.hasSuffix(".app") && name.count > 4 && !name.contains("/") && name != "..app"
            && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    public static func isValidBundleID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "-"
        }
    }

    public var isValid: Bool {
        Self.isValidToken(token) && Self.isValidAppName(appName) && moreApps.allSatisfy(Self.isValidAppName)
            && (Self.isValidBundleID(bundleID) || (bundleID.isEmpty && !mayBeClosed))
    }
}

/// What the update does with the app open in a student's session.
public enum CaskRunningPolicy: Sendable, Equatable {
    /// The Mac is skipped (exit code `ScriptCode.caskAppRunning`) and the users are named.
    case skip
    /// The app gets the „Zakończ” Apple Event in the sessions of `users`, SIGTERM after `quitWaitSeconds`, never
    /// SIGKILL. Only after a separate destructive confirmation naming the Macs and these accounts (owner's decision).
    /// The check runs right before the install, after the download: when anybody else has the app open by then, the Mac
    /// is skipped (`ScriptCode.caskAppRunning`) and nothing is closed there (przegląd LAB-22).
    case quit(users: [String])

    public var quits: Bool {
        if case .quit = self { return true }
        return false
    }

    /// The confirmed accounts the script can match exactly, without repeats. An account the Mac shows as „?” (a name
    /// that is not letters, digits and `._-`) is never among them, so it is never closed.
    public var confirmedUsers: [String] {
        guard case .quit(let users) = self else { return [] }
        var seen = Set<String>()
        return users.filter { Self.isValidAccount($0) && seen.insert($0).inserted }
    }

    /// Letters, digits and `._-` only – the names `cask_app_users` reports as they are.
    public static func isValidAccount(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255 && name.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "_" || $0 == "-"
        }
    }
}

/// Limits of one cask update on an iMac. The script enforces them itself; `OperationTimeout.caskUpgrade` is only the
/// safety net of the ssh session.
public struct CaskUpgradeLimits: Sendable, Equatable {
    /// The download file has not grown for this long: brew is stopped (the partial download is resumed next time).
    public var stallSeconds = 300
    /// The whole update (download and install). In the install phase brew is never killed mid-move: it gets
    /// `installGraceSeconds` more.
    public var maxSeconds = 90 * 60
    public var installGraceSeconds = 15 * 60
    /// One progress line this often.
    public var heartbeatSeconds = 20
    /// `brew update` (metadata only) may take this long.
    public var updateSeconds = 300
    /// Free space needed on the system volume (download + new and old app during the swap).
    public var minFreeGB = 10
    /// After the „Zakończ” Apple Event, before SIGTERM; after SIGTERM, before giving up.
    public var quitWaitSeconds = 30
    public var termWaitSeconds = 15

    public init() {}

    /// Limits for `app`: other programs are much smaller than Android Studio.
    public init(for app: CaskApp) { if !app.mayBeClosed { minFreeGB = 5 } }
}

extension ScriptCode {
    /// The app is open in a student's session (and was left alone, or did not quit).
    public static let caskAppRunning: Int32 = 10
    /// Another Homebrew command is running on the Mac.
    public static let brewBusy: Int32 = 11
    /// The download stopped growing for `CaskUpgradeLimits.stallSeconds`.
    public static let downloadStalled: Int32 = 12
    /// `brew update` or the whole update took longer than allowed.
    public static let caskTimedOut: Int32 = 13
}

extension OperationTimeout {
    /// The read-only check (`brew update` is not part of it).
    public static let caskCheck: TimeInterval = 180
    /// Safety net only: the script stops itself after `CaskUpgradeLimits.maxSeconds` (+ install grace).
    public static let caskUpgrade: TimeInterval = 2 * 3600 + 15 * 60
}

/// How many iMacs download an app update at once (lead's decision: at most 3; fewer when „Jednoczesne operacje” is
/// lower).
public enum CaskUpdateParallel {
    public static let maximum = 3
    public static func limit(maxParallel: Int) -> Int { max(1, min(maxParallel, maximum)) }
}

/// One `CMCR:CASK` record of `Scripts.caskStatus`:
/// `CMCR:CASK<TAB>token<TAB>installed<TAB>latest<TAB>brew|manual|missing<TAB>users<TAB>busy<TAB>appVersion<TAB>note`.
public struct CaskStatus: Sendable, Equatable {
    public enum Source: String, Sendable { case brew, manual, missing }

    public var token: String
    /// Version Homebrew has installed (empty when not installed by Homebrew).
    public var installed: String
    /// Version Homebrew offers now (after `brew update`; empty when unknown).
    public var latest: String
    public var source: Source
    /// Accounts with the app open (comma-separated on the wire).
    public var runningUsers: [String]
    /// Another Homebrew command or CMCR update running since (text from the Mac), empty when none.
    public var busy: String
    /// CFBundleShortVersionString of the app on disk.
    public var appVersion: String
    /// Why the versions are unknown (e.g. brew info failed).
    public var note: String

    public init(token: String, installed: String = "", latest: String = "", source: Source,
                runningUsers: [String] = [], busy: String = "", appVersion: String = "", note: String = "") {
        self.token = token
        self.installed = installed
        self.latest = latest
        self.source = source
        self.runningUsers = runningUsers
        self.busy = busy
        self.appVersion = appVersion
        self.note = note
    }

    public static let prefix = "CMCR:CASK\t"

    /// All records in a script's output; other lines and malformed records are ignored.
    public static func parse(_ output: String) -> [CaskStatus] {
        output.split(whereSeparator: \.isNewline).compactMap { parse(line: String($0)) }
    }

    public static func parse(line: String) -> CaskStatus? {
        guard line.hasPrefix(prefix) else { return nil }
        let f = line.dropFirst(prefix.count).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 7, CaskApp.isValidToken(f[0]), let source = Source(rawValue: f[3]) else { return nil }
        let users = f[4].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return CaskStatus(token: f[0], installed: f[1], latest: f[2], source: source, runningUsers: users, busy: f[5],
                          appVersion: f[6], note: f.count > 7 ? f[7] : "")
    }

    /// Homebrew would install something newer: the numeric parts before Homebrew's „,” suffix are compared
    /// (2026.2.2.9,rabbit2-patch1 → 2026.2.2.9); a version that cannot be compared counts as different = newer.
    public var isOutdated: Bool {
        guard source == .brew, !installed.isEmpty, !latest.isEmpty else { return false }
        return Self.compare(installed, latest) == .orderedAscending
    }

    /// The numeric parts before „,”; nil when a version cannot be compared this way.
    static func numericOrder(_ a: String, _ b: String) -> ComparisonResult? {
        func parts(_ v: String) -> [Int]? {
            let core = v.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? v
            let p = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard !p.isEmpty, p.allSatisfy({ $0 != nil }) else { return nil }
            return p.map { $0! }
        }
        guard let x = parts(a), let y = parts(b) else { return nil }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        if a == b { return .orderedSame }
        // Same numbers, different suffix after the comma: Homebrew sees a new version.
        guard let order = numericOrder(a, b), order != .orderedSame else { return .orderedAscending }
        return order
    }

    /// One line for the app's row and cmcrctl (values from the Mac escaped).
    public func summary(title: String) -> String {
        let e = { TerminalText.escape($0, keepBackslash: true) }
        var parts: [String] = []
        switch source {
        case .missing:
            parts.append("\(title) nie jest zainstalowane")
        case .manual:
            parts.append("\(title) \(appVersion.isEmpty ? "" : e(appVersion) + " ")zainstalowano bez Homebrew"
                         + (latest.isEmpty ? "" : " (Homebrew ma \(e(latest)))"))
        case .brew where latest.isEmpty:
            parts.append("\(title) \(e(installed)) – nie udało się sprawdzić dostępnej wersji")
        case .brew where isOutdated:
            parts.append("\(e(installed)) → dostępna \(e(latest))")
        case .brew:
            parts.append("\(title) \(e(installed)) jest aktualne")
        }
        if !runningUsers.isEmpty { parts.append("otwarte u: \(runningUsers.map(e).joined(separator: ", "))") }
        if !busy.isEmpty { parts.append("trwa inne polecenie Homebrew (\(e(busy)))") }
        if !note.isEmpty { parts.append(e(note)) }
        return parts.joined(separator: "; ")
    }
}

/// Polish texts of the update action shared by the app and cmcrctl.
public enum CaskUpdateText {
    /// „1,5 GB”.
    public static func gigabytes(_ gb: Double) -> String {
        String(format: "%.1f", gb).replacingOccurrences(of: ".", with: ",") + " GB"
    }

    /// The question before an update with the default policy (the app open in a session → that Mac is skipped).
    public static func confirmation(_ app: CaskApp, computers: Int, parallel: Int) -> String {
        "\(app.title) zostanie zaktualizowane \(Polish.onComputers(computers)). Każdy komputer pobierze ok. "
            + "\(gigabytes(app.downloadGB)) z internetu; naraz \(Polish.plural(parallel, "pobiera", "pobierają", "pobiera")) "
            + "najwyżej \(Polish.computers(parallel)). Komputery, na których ktoś ma otwarte \(app.title), zostaną pominięte."
    }

    /// „Przejmij (zainstaluj przez Homebrew)”: an app installed without Homebrew is replaced by Homebrew's copy.
    public static func adoptConfirmation(_ app: CaskApp, computers: Int) -> String {
        "\(app.title) zainstalowane bez Homebrew (np. z obrazu .dmg) zostanie zastąpione wersją z Homebrew "
            + "\(Polish.onComputers(computers)) (brew install --cask --force); tam, gdzie zainstalowano je przez Homebrew, "
            + "zostanie tylko zaktualizowane."
    }

    /// The separate destructive question before the app is closed in students' sessions; names every Mac and who
    /// has the app open there.
    public static func quitConfirmation(_ app: CaskApp, hosts: [(name: String, users: [String])]) -> String {
        let list = hosts.map { h in h.users.isEmpty ? h.name : "\(h.name) (\(h.users.joined(separator: ", ")))" }
        return "\(app.title) zostanie zamknięte u uczniów na: \(list.joined(separator: ", ")), a potem zaktualizowane. "
            + "Najpierw dostaje polecenie „Zakończ”, a po 30 s jest zamykane (SIGTERM) – niezapisane zmiany i trwająca "
            + "kompilacja mogą przepaść. Jeśli \(app.title) mimo to się nie zamknie, komputer zostanie pominięty."
    }

    /// The marker of the line `Scripts.caskUpgrade` prints when the app is open: „↷ Android Studio jest otwarte u:
    /// jan, ola – …”, „↷ Program Firefox jest otwarty u: jan – …”. Account names listed by the script are letters,
    /// digits and `._-` only.
    public static let openMarkers = [" jest otwarte u: ", " jest otwarty u: "]

    /// Accounts with the app open, from the output of a run that ended with `ScriptCode.caskAppRunning`.
    public static func openUsers(in output: String) -> [String] {
        for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix("↷ ") {
            guard let r = openMarkers.compactMap({ line.range(of: $0) }).first else { continue }
            let rest = line[r.upperBound...]
            let list = rest.range(of: " – ").map { rest[..<$0.lowerBound] } ?? rest
            return list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return []
    }
}
