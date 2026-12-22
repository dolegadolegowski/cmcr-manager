import Foundation

/// A list in the configuration folder that the app and cmcrctl both change while they run: every change reads the
/// file again under a lock, so neither undoes what the other wrote. 0600, written atomically. A damaged file is
/// treated like hosts.json: the original is kept as `.bak`, the valid entries are used and the problem is reported.
public struct SharedListStore<Element: Codable & Sendable>: Sendable {
    public let url: URL
    /// For messages: „Lista niezebranych prac”.
    let title: String

    init(url: URL, title: String) {
        self.url = url
        self.title = title
    }

    public func load() -> [Element] { ConfigStore.record(read(), for: url) }

    /// Changes the list; returns why it could not be saved (nil when it was).
    @discardableResult
    public func update(_ change: (inout [Element]) -> Void) -> String? {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = Darwin.open(url.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if lock >= 0 { while flock(lock, LOCK_EX) != 0 && errno == EINTR {} }
        defer { if lock >= 0 { Darwin.close(lock) } }
        var list = load()
        change(&list)
        return ConfigStore.savePrivately(list, to: url)
    }

    private func read() -> ConfigStore.Loaded<[Element]> {
        let data: Data
        do {
            guard let d = try ConfigStore.readIfPresent(url) else { return .init(value: []) }
            data = d
        } catch {
            return .init(value: [], issue: "\(title): nie można odczytać pliku \(url.path) (\(error.localizedDescription)). "
                         + "Zmiany tej listy nie będą zapisywane.", protect: true)
        }
        if let list = try? JSONDecoder().decode([Element].self, from: data) { return .init(value: list) }
        let backup = ConfigStore.backupCopy(of: url, data: data)
        let kept = (try? JSONDecoder().decode([Lossy<Element>].self, from: data))?.compactMap(\.value) ?? []
        let what = kept.isEmpty ? "plik \(url.lastPathComponent) jest uszkodzony i nie dało się go wczytać"
            : "część wpisów w pliku \(url.lastPathComponent) była uszkodzona i została pominięta (wczytano \(kept.count))"
        return .init(value: kept, issue: "\(title): \(what). \(ConfigStore.backupNote(backup))", protect: backup == nil)
    }
}

/// Work that the end of a lesson did not collect from one Mac („Niezebrane prace”).
public struct OutstandingWork: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var machineID: UUID
    /// The Mac's name then: it is shown also after the Mac was removed from the list.
    public var machineName: String
    /// „Klasa lub temat” of the lesson.
    public var label: String
    public var date: Date
    public var reason: String
    /// The lesson's folder on this Mac (one subfolder per iMac).
    public var folder: String
    /// The student's folder on the iMac.
    public var source: String
    public var projectFilesOnly: Bool
    /// The student's Desktop of a Mac prepared from a template, not the cmcr folder (`LessonSource.desktop`).
    public var isDesktop: Bool

    public init(id: UUID = UUID(), machineID: UUID, machineName: String, label: String, date: Date, reason: String,
                folder: String, source: String, projectFilesOnly: Bool = false, isDesktop: Bool = false) {
        self.id = id
        self.machineID = machineID
        self.machineName = machineName
        self.label = label
        self.date = date
        self.reason = reason
        self.folder = folder
        self.source = source
        self.projectFilesOnly = projectFilesOnly
        self.isDesktop = isDesktop
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        machineID = try c.decode(UUID.self, forKey: .machineID)
        machineName = try c.decode(String.self, forKey: .machineName)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        date = try c.decode(Date.self, forKey: .date)
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        folder = try c.decode(String.self, forKey: .folder)
        source = try c.decode(String.self, forKey: .source)
        // Entries of versions before the choice existed were to be collected whole.
        projectFilesOnly = try c.decodeIfPresent(Bool.self, forKey: .projectFilesOnly) ?? false
        isDesktop = try c.decodeIfPresent(Bool.self, forKey: .isDesktop) ?? false
    }

    public static let unreachableReason = "komputer nie odpowiadał na koniec zajęć"
    public static let interruptedReason = "zbieranie prac przerwano"

    /// Why a Mac that answered only after the warning – or, without one, after the question about the end of the lesson –
    /// has to be left alone, from its status now (`Scripts.status`); nil: nobody is logged in there, it can take part.
    /// `unwarned`: the lesson warns the students, and this Mac did not show the warning.
    public static func lateReason(_ status: CommandResult, unwarned: Bool) -> String? {
        let what = unwarned ? "na komputerze nie pokazano ostrzeżenia" : "przy pytaniu o zakończenie zajęć nie znano stanu komputera"
        var now = HostStatus()
        now.info = Parsers.keyValues(status.stdoutText)
        guard status.succeeded, now.info["console"] != nil, now.info["sessions"] != nil else {
            return what + ", a nie udało się sprawdzić, czy ktoś jest zalogowany"
        }
        return now.loggedInUsers.isEmpty ? nil : what + ", a ktoś jest na nim zalogowany"
    }

    /// „3A Unity, 21.12.2026 14:30”.
    public var lesson: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pl_PL")
        f.dateFormat = "dd.MM.yyyy HH:mm"
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return (clean.isEmpty ? "" : clean + ", ") + f.string(from: date)
    }

    /// „imac05”, for its Desktop „imac05 – Biurko”: one Mac can have both on the list.
    public var place: String { LessonSource(path: source, isDesktop: isDesktop).copyName(machineName) }

    /// „imac05 (3A, 21.12.2026 14:30), imac09 (…)”.
    public static func list(_ entries: [OutstandingWork]) -> String {
        entries.map { "\($0.place) (\($0.lesson))" }.joined(separator: ", ")
    }

    /// Next to „Zbierz teraz”: the students share one account.
    public static let sharedAccountNote = "Od tamtych zajęć ktoś inny mógł korzystać ze wspólnego konta ucznia – "
        + "w zebranym folderze mogą być też jego pliki, a prace mogły się zmienić."
}

public typealias OutstandingStore = SharedListStore<OutstandingWork>

public extension SharedListStore where Element == OutstandingWork {
    static var shared: OutstandingStore { at(ConfigStore.directory) }

    static func at(_ directory: URL) -> OutstandingStore {
        OutstandingStore(url: directory.appendingPathComponent("outstanding-work.json"), title: "Lista niezebranych prac")
    }

    /// Notes that `machines` still hold the work of the lesson `plan` (one entry per lesson folder, Mac and source).
    /// `sources`: only these folders were not collected (nil: all that the lesson collects from the Mac).
    @discardableResult
    func add(_ machines: [Machine], plan: LessonPlan, reason: String, sources: [LessonSource]? = nil) -> String? {
        guard let folder = plan.collectFolder?.path, !machines.isEmpty else { return nil }
        let prepared = PreparedDesktopStore.at(url.deletingLastPathComponent()).load()
        return update { list in
            for m in machines {
                for s in sources ?? plan.collectSources(on: m.id, prepared: prepared) {
                    list.removeAll { $0.machineID == m.id && $0.folder == folder && $0.source == s.path }
                    list.append(OutstandingWork(machineID: m.id, machineName: m.name, label: plan.end.collectLabel,
                                                date: plan.startedAt, reason: reason, folder: folder, source: s.path,
                                                projectFilesOnly: plan.collectOptions.projectFilesOnly, isDesktop: s.isDesktop))
                }
            }
        }
    }

    /// `source` of Mac `id` was collected (in a lesson, Pliki or cmcrctl): earlier work waiting in the same folder came
    /// with it. Entries from before `since` stay (a Desktop prepared again since then). Returns the entries removed.
    @discardableResult
    func collected(_ id: UUID, source: String, since: Date = .distantPast) -> [OutstandingWork] {
        let came: (OutstandingWork) -> Bool = { $0.machineID == id && $0.source == source && $0.date >= since }
        // Nearly always there is nothing: no lock and no write then.
        guard load().contains(where: came) else { return [] }
        var removed: [OutstandingWork] = []
        update { list in
            removed = list.filter(came)
            list.removeAll(where: came)
        }
        return removed
    }

    /// The preparation of Mac `id` moved the Desktop's items to `folder`: work not collected from it is there now.
    /// `perhaps`: it may be there or still on the Desktop, so both are listed.
    @discardableResult
    func movedAside(_ id: UUID, desktop: String, to folder: String, perhaps: Bool = false) -> String? {
        guard load().contains(where: { $0.machineID == id && $0.source == desktop }) else { return nil }
        return update { list in
            for i in list.indices where list[i].machineID == id && list[i].source == desktop {
                var e = list[i]
                e.source = folder
                e.isDesktop = true
                if !perhaps { list[i] = e; continue }
                e.id = UUID()
                if !list.contains(where: { $0.machineID == id && $0.source == folder && $0.folder == e.folder }) { list.append(e) }
            }
        }
    }

    @discardableResult
    func remove(_ ids: Set<UUID>) -> String? { update { $0.removeAll { ids.contains($0.id) } } }
}

public extension Operations {
    /// „Zbierz teraz”: only collects each of one Mac's entries into its lesson's folder and takes it off the list.
    /// Nothing is closed, cleaned, logged out or switched off. An entry that failed stays with the new reason.
    static func collectOutstanding(_ entries: [OutstandingWork], from host: Machine, store: OutstandingStore = .shared,
                                   compress: Bool, password: String?, settings: SSHSettings, handle: ProcessHandle? = nil,
                                   onOutput: Output? = nil, onProgress: CollectProgressHandler? = nil) async -> CommandResult {
        func say(_ s: String) { onOutput?(.stdout, Data((s + "\n").utf8)) }
        var failure: CommandResult?
        for e in entries {
            say("▸ Zajęcia: \(e.lesson)" + (e.isDesktop ? " – Biurko" : ""))
            let source = LessonSource(path: e.source, isDesktop: e.isDesktop)
            let c = await collectDetailed(source: e.source, from: host, into: URL(fileURLWithPath: e.folder, isDirectory: true),
                                          name: source.copyName(host.name), asRoot: true, cleanAfter: false,
                                          options: source.options(CollectOptions(compress: compress, projectFilesOnly: e.projectFilesOnly)),
                                          retry: .lesson, password: password, settings: settings, handle: handle,
                                          onOutput: onOutput, onProgress: onProgress)
            if handle?.isCancelled == true { return .cancelledResult }
            if c.result.succeeded {
                if c.folder == nil { say("Folder ucznia jest pusty – nie ma już czego zbierać, wpis zdjęto z listy niezebranych prac.") }
                let desktops = PreparedDesktopStore.at(store.url.deletingLastPathComponent())
                if desktops.load().contains(where: { $0.machineID == e.machineID && $0.desktop == e.source && $0.date <= e.date }) {
                    desktops.collected(e.machineID)
                }
                if let problem = store.remove([e.id]) { onOutput?(.stderr, Data("⚠︎ \(problem)\n".utf8)) }
            } else {
                failure = c.result
                store.update { list in
                    if let i = list.firstIndex(where: { $0.id == e.id }) { list[i].reason = c.problem }
                }
            }
        }
        return failure ?? CommandResult(exitCode: 0)
    }
}
