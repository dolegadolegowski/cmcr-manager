import Foundation

/// One program Homebrew has on one Mac (a cask), from `Scripts.caskInventory`: Aktualizacje › Programy z Homebrew and
/// `cmcrctl cask-update … --all / --cask`. Its bundles come from that Mac's Homebrew, so `app` is what
/// `Scripts.caskUpgrade` checks and updates there.
public struct CaskProgram: Sendable, Equatable {
    /// Why CMCR does not update the program: it could not tell whether a student has it open, or Homebrew would refuse
    /// or close programs by itself. Named to the teacher, never updated.
    public enum Problem: Sendable, Equatable {
        case package, noApp, elsewhere, missingApp(String), pinned, disabled, quitsPrograms, badToken

        /// After the program's name and versions.
        public var text: String {
            switch self {
            case .package: return "instaluje się z pakietu .pkg – nie da się sprawdzić, czy uczeń ma go otwartego"
            case .noApp: return "nie jest aplikacją (.app)"
            case .elsewhere: return "aplikacja leży poza folderem Aplikacje"
            case .missingApp(let name): return "w folderze Aplikacje nie ma \(TerminalText.escape(name, keepBackslash: true))"
            case .pinned: return "wersja przypięta (brew pin)"
            case .disabled: return "wycofany z Homebrew"
            case .quitsPrograms: return "podczas aktualizacji Homebrew sam zamyka programy"
            case .badToken: return "nietypowa nazwa pakietu"
            }
        }
    }

    public enum State: Sendable, Equatable { case current, outdated, blocked(Problem) }

    public var token: String
    /// Name for people („Google Chrome”), as Homebrew gives it; one line.
    public var title: String
    public var installed: String
    public var latest: String
    /// CFBundleShortVersionString of the main bundle on disk; newer than `installed` when the program updated itself.
    public var appVersion = ""
    /// The program has an updater of its own (Homebrew's `auto_updates`).
    public var updatesItself = false
    /// nil with a `problem`.
    public var app: CaskApp?
    public var problem: Problem?
    /// Accounts that have the program open now.
    public var openUsers: [String] = []
    /// An update of this program started by CMCR has been running since („10:42”), empty when none.
    public var runningSince = ""

    public init(token: String, title: String, installed: String, latest: String, app: CaskApp? = nil,
                problem: Problem? = nil, openUsers: [String] = []) {
        self.token = token
        self.title = title
        self.installed = installed
        self.latest = latest
        self.app = app
        self.problem = problem
        self.openUsers = openUsers
    }

    public var isAndroidStudio: Bool { token == CaskApp.androidStudio.token }

    public var state: State {
        if CaskStatus.compare(installed, latest) != .orderedAscending { return .current }
        // Updated by itself: Homebrew would download the same version again, or put back an older one.
        if updatesItself, let order = CaskStatus.numericOrder(appVersion, latest), order != .orderedAscending { return .current }
        return problem.map { .blocked($0) } ?? .outdated
    }

    /// The version in use: of the bundle when the program updated itself past what Homebrew installed.
    public var shownVersion: String {
        updatesItself && CaskStatus.numericOrder(appVersion, installed) == .orderedDescending ? appVersion : installed
    }
}

/// Answer of `Scripts.caskInventory` for one Mac.
public struct CaskInventory: Sendable, Equatable {
    public var programs: [CaskProgram]
    /// Another Homebrew command has been running („od 10:42”), empty when none.
    public var busy = ""
    /// E.g. the version list could not be refreshed.
    public var note = ""

    public init(programs: [CaskProgram], busy: String = "", note: String = "") {
        self.programs = programs
        self.busy = busy
        self.note = note
    }

    static let prefix = "CMCR:CASKS\t"

    /// nil when the output has no readable answer.
    public static func parse(_ output: String) -> CaskInventory? {
        var apps: [String: String] = [:], open: [String: [String]] = [:], running: [String: String] = [:]
        var info: (String, String) = ("", ""), casks: [[String: Any]]?
        for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix(prefix) {
            let f = line.dropFirst(prefix.count).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            func field(_ i: Int) -> String { i < f.count ? f[i] : "" }
            switch f.first {
            case "info": info = (field(1), field(2))
            case "app": apps[key(field(1))] = field(2)
            case "open" where !field(2).isEmpty: open[key(field(1)), default: []].append(field(2))
            case "run": running[field(1)] = field(2)
            case "json":
                let json = Data(base64Encoded: field(1)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
                casks = (json as? [String: Any])?["casks"] as? [[String: Any]]
            default: break
            }
        }
        guard let casks else { return nil }
        let programs = casks.compactMap { program($0, apps: apps, open: open, running: running) }
        return CaskInventory(programs: programs.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending },
                             busy: info.0, note: info.1)
    }

    /// Bundle names compared the way the disk does: without regard to letter case and Unicode composition.
    private static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    private static func program(_ cask: [String: Any], apps: [String: String], open: [String: [String]],
                                running: [String: String]) -> CaskProgram? {
        guard let token = cask["token"] as? String, let installed = cask["installed"] as? String, !installed.isEmpty,
              let latest = cask["version"] as? String, !latest.isEmpty else { return nil }
        let name = ((cask["name"] as? [String])?.first ?? token).filter { !$0.isNewline }
        var p = CaskProgram(token: token, title: String((name.isEmpty ? token : name).prefix(80)), installed: installed, latest: latest)
        p.updatesItself = cask["auto_updates"] as? Bool ?? false
        p.runningSince = running[token] ?? ""
        let (bundles, problem) = bundles(cask["artifacts"] as? [[String: Any]] ?? [])
        let known = CaskApp.named(token)
        let names = known.map { [$0.appName] } ?? bundles
        if let first = names.first {
            p.appVersion = apps[key(first)] ?? ""
            var seen = Set<String>()
            p.openUsers = names.flatMap { open[key($0)] ?? [] }.filter { seen.insert($0).inserted }
        }
        let flag = { (name: String) in cask[name] as? Bool ?? false }
        if !CaskApp.isValidToken(token) { p.problem = .badToken }
        else if flag("disabled") { p.problem = .disabled }
        else if flag("pinned") { p.problem = .pinned }
        else if let problem { p.problem = problem }
        else if let missing = names.first(where: { apps[key($0)] == nil }) { p.problem = .missingApp(missing) }
        else {
            p.app = known ?? CaskApp(token: token, appName: names[0], moreApps: Array(names.dropFirst()), title: p.title)
        }
        return p
    }

    /// The cask's bundles in /Applications, or why the program cannot be handled (`cask_apps_problem` checks the same on
    /// the Mac right before the update).
    static func bundles(_ artifacts: [[String: Any]]) -> ([String], CaskProgram.Problem?) {
        var names: [String] = [], problem: CaskProgram.Problem?
        for artifact in artifacts {
            if artifact["pkg"] != nil || artifact["installer"] != nil { return ([], .package) }
            if let steps = artifact["uninstall"] as? [[String: Any]], steps.contains(where: { $0["on_upgrade"] != nil }) {
                problem = .quitsPrograms
            }
            guard let app = artifact["app"] as? [Any] else { continue }
            var target = artifact["target"] as? String
                ?? (app.dropFirst().first as? [String: Any])?["target"] as? String ?? app.first as? String ?? ""
            if target.hasPrefix("/Applications/") { target.removeFirst("/Applications/".count) }
            if CaskApp.isValidAppName(target) { names.append(target) } else { problem = problem ?? .elsewhere }
        }
        if names.isEmpty && problem == nil { problem = .noApp }
        return (names, problem)
    }
}

/// The programs of several Macs side by side: one row per program.
public struct CaskOverview: Sendable {
    public struct Place: Sendable {
        public var host: Machine
        public var program: CaskProgram
    }

    public struct Row: Sendable, Identifiable {
        public var token: String
        public var title: String
        public var places: [Place]
        public var id: String { token }

        /// „161.0, 160.2 → 162.0.1”.
        public var versions: String {
            func list(_ values: [String]) -> String {
                var seen = Set<String>()
                return values.filter { seen.insert($0).inserted }.map { TerminalText.escape($0, keepBackslash: true) }.joined(separator: ", ")
            }
            return list(places.map(\.program.shownVersion)) + " → " + list(places.map(\.program.latest))
        }
        /// „na 2 komputerach: imac01, imac02”.
        public var location: String { "\(Polish.onComputers(places.count)): \(places.map(\.host.name).joined(separator: ", "))" }
        /// „otwarty u: imac01 (jan)”, empty when nobody has it open.
        public var open: String {
            let list = places.filter { !$0.program.openUsers.isEmpty }.map {
                "\($0.host.name) (\($0.program.openUsers.map { TerminalText.escape($0) }.joined(separator: ", ")))"
            }
            return list.isEmpty ? "" : "otwarty u: " + list.joined(separator: ", ")
        }
        public var problem: CaskProgram.Problem? {
            places.lazy.compactMap { if case .blocked(let p) = $0.program.state { return p } else { return nil } }.first
        }
        public var name: String { TerminalText.escape(title, keepBackslash: true) }
        /// „Firefox: 161.0 → 162.0.1, na 2 komputerach: imac01, imac02; otwarty u: imac01 (jan)”.
        public var line: String { "\(name): \(versions), \(location)" + (open.isEmpty ? "" : "; \(open)") }
    }

    /// Newer version available and CMCR can update it. Without Android Studio, which has its own update.
    public var outdated: [Row]
    /// Newer version available, but not updated by CMCR (`Row.problem`).
    public var blocked: [Row]
    public var androidStudio: Row?
    /// Up to date everywhere it is installed.
    public var current: [String]

    public init(_ checked: [(host: Machine, inventory: CaskInventory)]) {
        func rows(_ keep: (CaskProgram) -> Bool) -> [Row] {
            var rows: [String: Row] = [:]
            for (host, inventory) in checked {
                for p in inventory.programs where keep(p) {
                    rows[p.token, default: Row(token: p.token, title: p.title, places: [])].places.append(Place(host: host, program: p))
                }
            }
            return rows.values.sorted { ($0.title, $0.token) < ($1.title, $1.token) }
        }
        outdated = rows { $0.state == .outdated && !$0.isAndroidStudio }
        blocked = rows { if case .blocked = $0.state { return !$0.isAndroidStudio } else { return false } }
        androidStudio = rows { $0.isAndroidStudio && $0.state != .current }.first
        let behind = Set(rows { $0.state != .current }.map(\.token))
        current = rows { !behind.contains($0.token) }.map(\.name)
    }
}

/// Which programs are updated on which Macs, fixed by what was checked and confirmed.
public struct CaskUpdatePlan: Sendable {
    public var targets: [Machine]
    public var programs: [UUID: [CaskProgram]]
    public var rows: [CaskOverview.Row]

    /// `tokens`: only these programs; nil: all that are outdated. Never Android Studio, never a blocked program.
    public init(_ checked: [(host: Machine, inventory: CaskInventory)], tokens: Set<String>? = nil) {
        rows = CaskOverview(checked).outdated.filter { tokens?.contains($0.token) ?? true }
        var programs: [UUID: [CaskProgram]] = [:]
        for row in rows { for place in row.places { programs[place.host.id, default: []].append(place.program) } }
        self.programs = programs
        targets = checked.map(\.host).filter { programs[$0.id] != nil }
    }

    public var isEmpty: Bool { targets.isEmpty }
    /// What and where, one line per program, for the confirmation.
    public var lines: [String] { rows.map(\.line) }

    public func confirmation(parallel: Int) -> String {
        let n = min(max(1, parallel), max(1, targets.count))
        return "\(Polish.count(rows.count, "program zostanie zaktualizowany", "programy zostaną zaktualizowane", "programów zostanie zaktualizowanych")) "
            + "\(Polish.onComputers(targets.count)); naraz \(Polish.plural(n, "pobiera", "pobierają", "pobiera")) najwyżej \(Polish.computers(n)). "
            + "Program, który uczeń ma otwarty, zostanie na tym komputerze pominięty – nikomu nic nie zostanie zamknięte."
    }
}

/// How the update of one program on one Mac ended.
public enum CaskOutcome: Sendable, Equatable {
    case updated, current, open([String]), failed, notStarted
}

public extension Operations {
    /// Updates `programs` on one Mac one after another (`Scripts.caskUpgrade`, skipping what a student has open). An open
    /// or failed program does not stop the others; a lost connection, a cancel, another Homebrew command and a dead
    /// internet connection do. The last line of the output sums the run up; the exit code is 0, that of the first
    /// failure, or `ScriptCode.caskAppRunning` when programs were only skipped.
    static func updateCasks(_ programs: [CaskProgram], on host: Machine, password: String?, settings: SSHSettings,
                            handle: ProcessHandle? = nil, limits: CaskUpgradeLimits? = nil, maxCapture: Int = ProcessRunner.defaultMaxCapture,
                            onOutput: Output? = nil) async -> (result: CommandResult, outcomes: [String: CaskOutcome]) {
        await updateCasks(programs, handle: handle, onOutput: onOutput) { app, refresh in
            await SSH.run(Scripts.caskUpgrade(app, limits: limits, refreshMetadata: refresh), on: host, password: password,
                          settings: settings, timeout: OperationTimeout.caskUpgrade, handle: handle, retry: .job,
                          maxCapture: maxCapture, onOutput: onOutput)
        }
    }

    internal static func updateCasks(_ programs: [CaskProgram], handle: ProcessHandle?, onOutput: Output?,
                                     run: (CaskApp, Bool) async -> CommandResult) async
        -> (result: CommandResult, outcomes: [String: CaskOutcome]) {
        var outcomes = Dictionary(programs.map { ($0.token, CaskOutcome.notStarted) }, uniquingKeysWith: { a, _ in a })
        var refresh = true, failure: CommandResult?, stopped: CommandResult?
        for (i, program) in programs.enumerated() {
            guard let app = program.app, !app.mayBeClosed else { continue }
            if handle?.isCancelled == true { stopped = .cancelledResult; break }
            if programs.count > 1 { onOutput?(.stdout, Data("── \(app.title) (\(i + 1) z \(programs.count))\n".utf8)) }
            let r = await run(app, refresh)
            if r.cancelled || r.timedOut || !r.started || SSH.diagnose(r).0 != .online {
                outcomes[program.token] = .failed
                stopped = r
                break
            }
            let users = CaskUpdateText.openUsers(in: r.stdoutText)
            if r.succeeded {
                outcomes[program.token] = r.stdoutText.contains(" jest aktualny (") ? .current : .updated
                refresh = false
            } else if r.exitCode == ScriptCode.caskAppRunning {
                outcomes[program.token] = .open(users)
                refresh = false
            } else {
                outcomes[program.token] = .failed
                failure = failure ?? r
                if [ScriptCode.brewBusy, ScriptCode.downloadStalled, ScriptCode.caskTimedOut].contains(r.exitCode) { break }
            }
        }
        let text = summary(programs, outcomes)
        onOutput?(.stdout, Data((text + "\n").utf8))
        if let stopped { return (stopped, outcomes) }
        let open = outcomes.values.contains { if case .open = $0 { return true } else { return false } }
        let code = failure?.exitCode ?? (open ? ScriptCode.caskAppRunning : 0)
        return (CommandResult(exitCode: code, stdout: Data((text + "\n").utf8), started: true, endCode: code), outcomes)
    }

    /// „Zaktualizowane: Firefox; pominięte, bo otwarte: VLC (jan); nieudane: Zoom”.
    internal static func summary(_ programs: [CaskProgram], _ outcomes: [String: CaskOutcome]) -> String {
        var groups: [(String, [String])] = [("zaktualizowane", []), ("już aktualne", []), ("pominięte, bo otwarte", []),
                                            ("nieudane", []), ("nierozpoczęte", [])]
        for p in programs {
            switch outcomes[p.token] ?? .notStarted {
            case .updated: groups[0].1.append(p.title)
            case .current: groups[1].1.append(p.title)
            case .open(let users): groups[2].1.append(p.title + (users.isEmpty ? "" : " (\(users.joined(separator: ", ")))"))
            case .failed: groups[3].1.append(p.title)
            case .notStarted: groups[4].1.append(p.title)
            }
        }
        let text = groups.filter { !$0.1.isEmpty }.map { "\($0.0): \($0.1.joined(separator: ", "))" }.joined(separator: "; ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
