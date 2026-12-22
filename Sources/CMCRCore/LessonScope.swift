import Foundation

/// A Mac a lesson was started on: the end of that lesson says when it leaves the Mac out – also when the app was
/// restarted meanwhile, or cmcrctl ends the lesson.
public struct StartedLesson: Codable, Equatable, Sendable {
    public var machineID: UUID
    /// The Mac's name then.
    public var machineName: String
    public var date: Date

    public init(machineID: UUID, machineName: String, date: Date) {
        self.machineID = machineID
        self.machineName = machineName
        self.date = date
    }
}

public typealias StartedLessonStore = SharedListStore<StartedLesson>

public extension SharedListStore where Element == StartedLesson {
    static var shared: StartedLessonStore { at(ConfigStore.directory) }

    static func at(_ directory: URL) -> StartedLessonStore {
        StartedLessonStore(url: directory.appendingPathComponent("lesson-started.json"), title: "Komputery rozpoczętych zajęć")
    }

    /// A lesson was started on `machines`. The others started the same day stay (a Mac that joined later must not make
    /// the rest forgotten); what is left of earlier days goes.
    @discardableResult
    func started(on machines: [Machine], date: Date = Date()) -> String? {
        guard !machines.isEmpty else { return nil }
        let ids = Set(machines.map(\.id))
        return update { list in
            list.removeAll { ids.contains($0.machineID) || !Calendar.current.isDate($0.date, inSameDayAs: date) }
            list += machines.map { StartedLesson(machineID: $0.id, machineName: $0.name, date: date) }
        }
    }

    /// The lesson that began before `date` ended on `ids`; one started there later (an earlier end is being repeated)
    /// goes on.
    @discardableResult
    func ended(on ids: Set<UUID>, before date: Date = .distantFuture) -> String? {
        func over(_ e: StartedLesson) -> Bool { ids.contains(e.machineID) && e.date <= date }
        guard load().contains(where: over) else { return nil }
        return update { $0.removeAll(where: over) }
    }
}

/// Macs that a lesson action leaves out although a student probably expects it there.
public struct LessonScope: Equatable, Sendable {
    /// Switched on, with somebody logged in, not chosen.
    public var withStudents: [Machine]
    /// The lesson was started on them today, but they are not chosen (without the ones in `withStudents`).
    public var started: [Machine]

    public init(machines: [Machine], chosen: Set<UUID>, started: [StartedLesson] = [], now: Date = Date(),
                hasStudent: (Machine) -> Bool) {
        let rest = machines.filter { !chosen.contains($0.id) }
        let today = Set(started.filter { Calendar.current.isDate($0.date, inSameDayAs: now) }.map(\.machineID))
        withStudents = rest.filter(hasStudent)
        self.started = rest.filter { today.contains($0.id) && !hasStudent($0) }
    }

    public var isComplete: Bool { withStudents.isEmpty && started.isEmpty }
    public var leftOut: [Machine] { withStudents + started }

    /// „Poza zaznaczeniem: 14 komputerów z zalogowanymi uczniami (imac01, imac02…)”; `limit`: how many names (nil: all).
    public func studentsText(limit: Int? = nil) -> String? {
        guard !withStudents.isEmpty else { return nil }
        let n = withStudents.count
        return "Poza zaznaczeniem: \(Polish.computers(n)) z \(n == 1 ? "zalogowanym uczniem" : "zalogowanymi uczniami") "
            + "(\(Self.names(withStudents, limit: limit)))"
    }

    /// „Zajęcia rozpoczęto też na 2 komputerach spoza zaznaczenia (imac03, imac04)”.
    public func startedText(limit: Int? = nil) -> String? {
        guard !started.isEmpty else { return nil }
        return "Zajęcia rozpoczęto też \(Polish.onComputers(started.count)) spoza zaznaczenia "
            + "(\(Self.names(started, limit: limit)))"
    }

    public static func names(_ machines: [Machine], limit: Int? = nil) -> String {
        let shown = machines.prefix(limit ?? machines.count)
        return shown.map(\.name).joined(separator: ", ") + (shown.count < machines.count ? "…" : "")
    }

    /// „Zakończ zajęcia na 1 z 15”; only the plain title when every Mac (or none) is chosen.
    public static func buttonTitle(_ title: String, chosen: Int, of all: Int) -> String {
        chosen == 0 || chosen >= all ? title : "\(title) na \(chosen) z \(all)"
    }
}
