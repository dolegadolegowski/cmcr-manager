import AppKit
import CMCRCore
import Combine
import SwiftUI

/// Progress of one lesson routine: one row per Mac, one column per step. Mutated on the main thread only.
final class LessonRun: ObservableObject, Identifiable, @unchecked Sendable {
    let id = UUID()
    let plan: LessonPlan
    let machines: [Machine]
    let startedAt = Date()
    @Published var states: [UUID: [StepState]]
    @Published var countdownEnd: Date?
    @Published var finished = false
    @Published var phase = ""
    /// Upload of the materials per Mac (the lesson table shows it in the „Wyślij materiały” column).
    @Published var transfers: [UUID: TransferProgress] = [:]
    var batches: [Batch] = []
    private(set) var cancelled = false
    var skipCountdown = false
    /// The end-of-lesson countdown (and the steps after it) was started. A repeated warning batch – "Powtórz na
    /// nieudanych" reuses its completion – must not start them a second time.
    var restScheduled = false
    /// Macs on which the warning before the end of the lesson was not shown (off then, or it failed).
    var unwarned: Set<UUID> = []
    /// The student folders already collected per Mac, for one interrupted between two of them.
    var collectedPaths: [UUID: Set<String>] = [:]
    /// Macs left alone because they answered too late (`ClassroomModel.checkLate`), and why.
    @Published var late: [UUID: String] = [:]

    init(plan: LessonPlan, machines: [Machine]) {
        self.plan = plan
        // One row per Mac, also when the host list repeats an id.
        var seen = Set<UUID>()
        let unique = machines.filter { seen.insert($0.id).inserted }
        self.machines = unique
        states = Dictionary(unique.map { ($0.id, Array(repeating: StepState.pending, count: plan.steps.count)) },
                            uniquingKeysWith: { first, _ in first })
    }

    func update(_ host: UUID, _ index: Int, _ state: StepState) {
        guard var row = states[host], row.indices.contains(index) else { return }
        row[index] = state
        states[host] = row
    }

    /// Progress of a Mac's long step (collecting, cleaning) as the lesson table shows it: the step and the text.
    @Published private(set) var stepProgress: [UUID: (step: Int, text: String)] = [:]

    func setProgress(_ host: UUID, _ step: Int, _ p: CollectProgress?) {
        if let p {
            stepProgress[host] = (step, p.label)
        } else if stepProgress[host]?.step == step {
            stepProgress[host] = nil
        }
    }

    /// What was collected from each Mac (the end of a lesson).
    @Published var works: [UUID: CollectedWork] = [:]

    /// The note beside a Mac's steps: how much was collected, or that nothing was and the Mac stayed on. `warning`
    /// marks a student who handed in nothing.
    func collectNote(_ host: UUID) -> (text: String, warning: Bool)? {
        if let work = works[host] { return (work.text, !work.handedIn) }
        if let why = late[host] { return ("pominięto: " + why, true) }
        guard let i = plan.steps.firstIndex(of: .collect), case .failed = state(host, i) else { return nil }
        let keepsOn = plan.steps.contains { [.logout, .sleep, .shutdown].contains($0) }
        return ("nie zebrano prac" + (keepsOn ? " – komputer zostawiono włączony" : ""), true)
    }

    /// The step of `host` that is running now.
    func runningStep(_ host: UUID) -> Int? {
        states[host]?.firstIndex { if case .running = $0 { return true } else { return false } }
    }

    /// The progress text of a step that is running now, if it reports any.
    func progressText(_ host: UUID, _ step: Int) -> String? {
        guard case .running = state(host, step), let p = stepProgress[host], p.step == step else { return nil }
        return p.text
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        countdownEnd = nil
        batches.forEach { $0.cancel() }
    }

    func state(_ host: UUID, _ index: Int) -> StepState { states[host]?[index] ?? .pending }

    /// The upload of the materials to `host` while step `index` runs and bytes are being sent (nil otherwise: the
    /// step's own icon is shown).
    func materialsTransfer(_ host: UUID, _ index: Int) -> TransferProgress? {
        guard state(host, index) == .running, let t = transfers[host], t.isSending else { return nil }
        return t
    }

    /// The time left in the end-of-lesson countdown for `Text(timerInterval:)`. The countdown loop clears
    /// `countdownEnd` up to half a second after the end, and a view drawn in between must not build `now...end`
    /// with `end` already in the past (Swift stops the program on such a range).
    func countdownRange(now: Date = Date()) -> ClosedRange<Date>? {
        countdownEnd.map { now...max(now, $0) }
    }

    /// Marks the run finished; steps that never ran (cancelled, or a phase that was not started) are skipped.
    func complete() {
        for (id, row) in states where row.contains(where: { !$0.isFinished }) {
            states[id] = row.map { $0.isFinished ? $0 : .skipped(cancelled ? "anulowano" : "nie wykonano") }
        }
        countdownEnd = nil
        phase = "Zakończono"
        finished = true
    }

    var progress: Double {
        let total = machines.count * max(1, plan.steps.count)
        let done = states.values.reduce(0) { $0 + $1.filter(\.isFinished).count }
        return Double(done) / Double(max(1, total))
    }

    var failedHosts: Int {
        states.values.filter { $0.contains { if case .failed = $0 { return true } else { return false } } }.count
    }

    /// The state of the steps that a phase of the routine left a Mac out of (unreachable, or with a logged-in
    /// student and „Pomiń komputery z zalogowanym użytkownikiem”); shown in the lesson table.
    static func leftOut(loggedIn: Bool) -> StepState {
        .skipped(leftOutPrefix + (loggedIn ? "zalogowany użytkownik" : "komputer niedostępny"))
    }

    static func leftOut(_ reason: Job.SkipReason?) -> StepState {
        if case .late(let why) = reason { return .skipped(leftOutPrefix + why) }
        return leftOut(loggedIn: reason == .loggedInUser)
    }

    private static let leftOutPrefix = "pominięto – "

    /// Macs that a phase of the routine left out (`leftOut`) and where nothing failed (those count as problems).
    /// A step that ran and had nothing to do („nikt nie jest zalogowany”, an empty materials folder) is not a skip
    /// of the Mac (AUDIT REV-14).
    var skippedHosts: Int {
        states.values.filter { row in
            !row.contains { if case .failed = $0 { return true } else { return false } }
                && row.contains { if case .skipped(let why) = $0 { return why.hasPrefix(Self.leftOutPrefix) } else { return false } }
        }.count
    }

    /// The summary once the routine ended: only a routine that ran everywhere is „Gotowe” (AUDIT ZAJ-13).
    var outcome: (text: String, clean: Bool) {
        if cancelled { return ("Przerwano – pozostałe kroki nie zostały wykonane.", false) }
        var parts: [String] = []
        if failedHosts > 0 { parts.append("problemy \(Polish.onComputers(failedHosts))") }
        if skippedHosts > 0 { parts.append("pominięto \(Polish.computers(skippedHosts))") }
        let collects = plan.steps.contains(.collect)
        // Who handed in nothing matters more than that every step ran.
        let summary = collects ? CollectedWork.summary(machines.map { ($0.name, works[$0.id]) }) : ""
        if parts.isEmpty {
            if works.isEmpty { return ("Gotowe na wszystkich komputerach.", true) }
            return (summary, works.count == machines.count && works.values.allSatisfy(\.handedIn))
        }
        let text = parts.joined(separator: ", ")
        var all = text.prefix(1).uppercased() + text.dropFirst() + " – szczegóły w dziale Zadania."
        if collects {
            all += " " + summary
        } else if !unreachableNames.isEmpty {
            all += " Nie odpowiadały: \(unreachableNames.joined(separator: ", "))."
        }
        if let text = lateText { all += " " + text }
        return (all, false)
    }

    /// „Ktoś może nadal pracować, więc niczego nie zamknięto na: imac07.”; nil when no Mac answered too late.
    var lateText: String? {
        let names = machines.filter { late[$0.id] != nil }.map(\.name)
        guard !names.isEmpty else { return nil }
        return "Ktoś może nadal pracować, więc niczego nie zamknięto na: \(names.joined(separator: ", "))."
    }

    /// Macs left out because they did not answer.
    var unreachableNames: [String] {
        machines.filter { late[$0.id] == nil && states[$0.id]?.contains(Self.leftOut(loggedIn: false)) ?? false }.map(\.name)
    }
}

struct LockInfo {
    var mode: String
    var since: Date
    var autoUnlockAt: Date?

    var label: String { mode == "lockscreen" ? "blokada systemowa" : "komunikat na pełnym ekranie" }
}

/// One "Zapytaj uczniów" round. Mutated on the main thread only.
final class QuestionRound: ObservableObject, Identifiable, @unchecked Sendable {
    let id = UUID()
    let question: String
    let machines: [Machine]
    let askedAt = Date()
    @Published var answers: [UUID: StudentAnswer] = [:]
    @Published var answeredAt: [UUID: Date] = [:]
    @Published var errors: [UUID: String] = [:]
    var batch: Batch?

    init(question: String, machines: [Machine]) {
        self.question = question
        self.machines = machines
    }

    var pending: Int { machines.filter { answers[$0.id] == nil && errors[$0.id] == nil }.count }
}

struct ScheduleInfo {
    var events: [RepeatingPowerEvent] = []
    var policy: [String: String] = [:]
    var error: String?
    var checkedAt = Date()
}

struct ComputerNameInfo {
    var computerName: String
    var localHostName: String
    var hostName: String
}

struct AppVersionsResult {
    var appName: String
    var results: [UUID: [AppVersionInfo]] = [:]
    var errors: [UUID: String] = [:]
    var pending: Set<UUID> = []
}

/// State and actions of the classroom features (Zajęcia, tryb uwagi, harmonogram, nazwy, raporty).
/// Lives as long as the app, independent of the visible section.
@MainActor
final class ClassroomModel: ObservableObject {
    static let shared = ClassroomModel()

    @Published var config: ClassroomConfig {
        didSet { if config != oldValue { scheduleSave() } }
    }
    @Published var run: LessonRun?
    /// Work of earlier lessons that is still on the iMacs (`OutstandingStore`).
    @Published private(set) var outstanding: [OutstandingWork] = []
    /// The Macs today's lesson was started on and has not ended on yet (`StartedLessonStore`).
    @Published private(set) var started: [StartedLesson] = []
    /// The checks before „Zakończ zajęcia” and „Zbierz teraz”.
    let endPreflight = CollectPreflight()
    let outstandingPreflight = CollectPreflight()
    @Published var locks: [UUID: LockInfo] = [:]
    @Published var question: QuestionRound?
    @Published var schedules: [UUID: ScheduleInfo] = [:]
    @Published var fileVault: [UUID: Bool] = [:]
    /// The Mac supports the one-time FileVault unlock at restart (`fdesetup supportsauthrestart`).
    @Published var fileVaultAutoUnlock: [UUID: Bool] = [:]
    /// Why the last FileVault or name check of a Mac failed (shown instead of „nie sprawdzono”/„sprawdzanie…”).
    @Published var fileVaultErrors: [UUID: String] = [:]
    @Published var nameErrors: [UUID: String] = [:]
    @Published var lastSeen: [UUID: Date] = [:]
    @Published var names: [UUID: ComputerNameInfo] = [:]
    @Published var appVersions: AppVersionsResult?

    private weak var model: AppModel?
    /// Problems with the lists of the lessons that were shown already.
    private var reportedIssues: Set<String> = []
    private var cancellables: Set<AnyCancellable> = []
    private var saveWork: DispatchWorkItem?

    private init() {
        config = ClassroomStore.loadConfig()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = config
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save(snapshot) } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes classroom.json. A save that failed (read-only configuration folder, full disk) is shown like one of
    /// hosts.json or settings.json: the lesson scenarios, the power schedule and the attention mode would otherwise
    /// look saved and be gone after the next start (AUDIT REV-75).
    func save(_ c: ClassroomConfig) {
        (model ?? AppModel.shared)?.reportSaveProblem(ClassroomStore.saveConfig(c), in: "classroom.json")
    }

    // MARK: - Last-known state

    /// Restores the statuses saved by the previous run and keeps saving them (debounced).
    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        // A damaged classroom.json is reported with the other configuration problems (AUDIT KOM-02).
        if let issue = ClassroomStore.loadIssue, !model.configIssues.contains(issue) { model.configIssues.append(issue) }
        reloadOutstanding()
        let snapshots = ClassroomStore.loadSnapshots()
        for m in model.machines {
            guard model.statuses[m.id] == nil, let snap = snapshots[m.id] else { continue }
            model.statuses[m.id] = snap.restored
        }
        lastSeen = snapshots.compactMapValues(\.lastSeen)
        model.$statuses
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] statuses in self?.persist(statuses) }
            .store(in: &cancellables)
    }

    private func persist(_ statuses: [UUID: HostStatus]) {
        guard let model else { return }
        var snapshots: [UUID: HostSnapshot] = [:]
        for m in model.machines {
            guard let st = statuses[m.id] else { continue }
            if st.reachability == .online { lastSeen[m.id] = st.updatedAt ?? Date() }
            if st.info.isEmpty && lastSeen[m.id] == nil { continue }
            var snap = HostSnapshot(st, lastSeen: lastSeen[m.id])
            if snap.reachability == .checking { snap.reachability = .unknown }
            snapshots[m.id] = snap
        }
        DispatchQueue.global(qos: .utility).async { ClassroomStore.saveSnapshots(snapshots) }
    }

    // MARK: - Wake-on-LAN

    /// MAC addresses to wake a Mac with: the Ethernet MAC reported by the status script first, then the one
    /// stored in the host list, then the MAC of the default-route interface.
    func wakeMACs(_ m: Machine, status: HostStatus) -> [String] {
        var out: [String] = []
        for candidate in [status.info["mac_ethernet"], m.macAddress, status.mac] {
            guard let c = candidate, let mac = WakeOnLAN.normalizeMAC(c), !out.contains(mac) else { continue }
            out.append(mac)
        }
        return out
    }

    private func lessonHost(_ m: Machine, _ model: AppModel) -> LessonRunner.Host {
        let st = model.status(m)
        return LessonRunner.Host(machine: m, password: model.password(for: m), macs: wakeMACs(m, status: st),
                                 extraBroadcasts: st.ip.flatMap(WakeOnLAN.subnetBroadcast).map { [$0] } ?? [])
    }

    /// Sends magic packets for all hosts concurrently, off the main thread. Returns per-host errors.
    nonisolated static func sendWake(_ hosts: [LessonRunner.Host]) async -> [UUID: String] {
        await Task.detached(priority: .userInitiated) { () -> [UUID: String] in
            let lock = NSLock()
            var errors: [UUID: String] = [:]
            DispatchQueue.concurrentPerform(iterations: hosts.count) { i in
                let h = hosts[i]
                var failure: String? = h.macs.isEmpty
                    ? "Brak adresu MAC – odśwież stan, gdy komputer jest włączony, lub wpisz MAC w Konfiguracji." : nil
                var sent = false
                for mac in h.macs {
                    do {
                        try WakeOnLAN.wake(mac: mac, extraBroadcasts: h.extraBroadcasts)
                        sent = true
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                if sent { failure = nil }
                if let failure {
                    lock.lock()
                    errors[h.machine.id] = failure
                    lock.unlock()
                }
            }
            return errors
        }.value
    }

    /// Sends the magic packets (`sendWake`); tests replace it so that nothing goes out on the network.
    static var wakeSender: @Sendable ([LessonRunner.Host]) async -> [UUID: String] = { await sendWake($0) }

    /// Sends magic packets to every target at once, then waits (per Mac) until it answers over SSH.
    func wake(_ model: AppModel, _ targets: [Machine], section: AppSection? = nil) {
        let ss = model.sshSettings
        let send = Self.wakeSender
        // Waiting is cheap (a probe every few seconds), so every Mac waits at once – and every job starts at once,
        // so the packets still go out together. Each job sends its own packet: "Powtórz na nieudanych" reuses this
        // closure and must send again, with the MAC the host list has now (e.g. typed in Konfiguracja after a
        // "Brak adresu MAC"), not repeat the first attempt's result.
        model.runBatch("Wake-on-LAN", on: targets, section: section, maxParallel: targets.count,
                       includeUnreachable: true) { m, job in
            // A retry passes the batch's copy of the Mac; the host list entry may have changed since.
            let host = self.lessonHost(model.machine(m.id) ?? m, model)
            if let error = await send([host])[m.id] { return .failure(error) }
            job.note("Wysłano pakiet Wake-on-LAN (\(host.macs.joined(separator: ", "))) – czekam do 3 min, aż komputer odpowie.")
            let state = await LessonRunner.wake(host, ssh: ss, minutes: 3, handle: job.handle, onOutput: OutputSink(job).callback)
            switch state {
            case .done(let s):
                job.note(s.prefix(1).uppercased() + s.dropFirst())
                model.refreshStatus([m])
                return CommandResult(exitCode: 0)
            case .skipped(let s):
                return CommandResult(exitCode: -1, stderr: Data((s + "\n").utf8), cancelled: true)
            case .failed(let s):
                return .failure("Pakiet wysłany, ale komputer \(s).")
            default:
                return CommandResult(exitCode: 0)
            }
        }
    }

    // MARK: - Work not collected

    /// Reads the list again (changed by a lesson, Pliki or cmcrctl); a damaged file is reported like the others.
    func reloadOutstanding() {
        let store = OutstandingStore.shared
        let list = store.load()
        if list != outstanding { outstanding = list }
        let startedStore = StartedLessonStore.shared
        let startedList = startedStore.load()
        if startedList != started { started = startedList }
        let materials = SentMaterialsStore.shared, desktops = PreparedDesktopStore.shared
        _ = (materials.load(), desktops.load())
        guard let model else { return }
        // Once per problem: the list is read again after every Mac, and ConfigStore remembers what it found.
        for issue in ConfigStore.issues(with: [store.url, startedStore.url, materials.url, desktops.url])
        where reportedIssues.insert(issue).inserted && !model.configIssues.contains(issue) {
            model.configIssues.append(issue)
        }
    }

    func removeOutstanding(_ model: AppModel, _ ids: Set<UUID>) {
        model.reportSaveProblem(OutstandingStore.shared.remove(ids), in: "outstanding-work.json")
        reloadOutstanding()
    }

    /// „Zbierz teraz”: only collects `entries` into the folders of their lessons.
    func collectOutstanding(_ model: AppModel, _ entries: [OutstandingWork]) {
        let ids = Set(entries.map(\.id))
        let machines = model.machines.filter { m in entries.contains { $0.machineID == m.id } }
        guard let first = entries.first(where: { e in machines.contains { $0.id == e.machineID } }),
              !outstandingPreflight.isBusy else { return }
        let projectFilesOnly = entries.allSatisfy(\.projectFilesOnly)
        let sources = Dictionary(grouping: entries, by: \.machineID)
            .mapValues { $0.map { LessonSource(path: $0.source, isDesktop: $0.isDesktop) } }
        outstandingPreflight.start(model, CollectPreflight.Request(
            targets: machines, sources: { sources[$0] ?? [] }, folder: { URL(fileURLWithPath: first.folder, isDirectory: true) },
            projectFilesOnly: { projectFilesOnly }) { silent in
            let compress = model.files.prefs.compressTransfers
            model.runBatch("Zbierz niezebrane prace", on: machines, section: .classroom, operation: { m, job in
                // Read again: a repeat must not collect what the first attempt already did.
                let mine = OutstandingStore.shared.load().filter { ids.contains($0.id) && $0.machineID == m.id }
                let r = await Operations.collectOutstanding(mine, from: model.machine(m.id) ?? m, compress: compress,
                                                            password: model.password(for: m), settings: model.sshSettings,
                                                            handle: job.handle, onOutput: OutputSink(job).callback,
                                                            onProgress: CollectProgressBoard.reporter(for: job.id))
                CollectProgressBoard.clear(job.id)
                self.reloadOutstanding()
                return r
            }, completion: { _ in self.reloadOutstanding() })
            model.tellSilent(silent)
        })
    }

    // MARK: - Lesson routines

    /// What a lesson action on `chosen` leaves out: Macs that are on (by their last known state) with a student logged
    /// in and, for the end of a lesson, the ones it was started on.
    func scope(_ model: AppModel, chosen: Set<UUID>, ending: Bool) -> LessonScope {
        LessonScope(machines: model.machines, chosen: chosen, started: ending ? started : []) { m in
            model.knownReachability(m) == .online && !model.status(m).loggedInUsers.isEmpty
        }
    }

    /// „Klasa lub temat” typed by the teacher: from now on it belongs to the coming lesson.
    func setCollectLabel(_ label: String) {
        guard label != config.end.collectLabel else { return }      // a text field also reports an unchanged text
        config.end.collectLabel = label
        config.end.collectLabelDate = Date()
    }

    /// „Zakończ zajęcia”: first the checks (Macs thought to be off, free space), then one question if there is
    /// anything to ask about (`present`).
    func askToEnd(_ model: AppModel, targets: [Machine], present: @escaping (ConfirmRequest) -> Void) {
        reloadOutstanding()
        checkBeforeEnd(model, targets: targets) { [weak self] silent in
            guard let self else { return }
            if let request = self.endConfirmation(model, targets: targets, silent: silent) {
                present(request)
            } else {
                self.endLesson(model, targets: targets)
            }
        }
    }

    private func checkBeforeEnd(_ model: AppModel, targets: [Machine], proceed: @escaping ([Machine]) -> Void) {
        let plan = LessonPlan.end(config.end, settings: model.settings)
        let label = config.end.collectLabel, files = model.files
        let prepared = PreparedDesktopStore.shared.load()
        let collects = plan.steps.contains(.collect)
        let sources: @Sendable (UUID) -> [LessonSource] = { plan.collectSources(on: $0, prepared: prepared) }
        endPreflight.start(model, CollectPreflight.Request(
            targets: targets, sources: collects ? sources : nil,
            folder: { LessonPlan.collectFolder(in: files.collectBase, label: label, date: Date()) },
            projectFilesOnly: { ClassroomModel.shared.config.end.collectProjectFilesOnly },
            useProjectFilesOnly: { ClassroomModel.shared.config.end.collectProjectFilesOnly = true },
            chooseFolder: { files.chooseCollectFolder() }, proceed: proceed))
    }

    /// The question before the end of a lesson: always for a disruptive scenario, and for any scenario when Macs with
    /// students or ones the lesson was started on are left out – the teacher then chooses which Macs it ends on. nil
    /// when there is nothing to ask about. `silent`: chosen Macs that do not answer.
    func endConfirmation(_ model: AppModel, targets: [Machine], silent: [Machine]) -> ConfirmRequest? {
        let scope = scope(model, chosen: Set(targets.map(\.id)), ending: true)
        let disruptive = config.end.isDisruptive
        guard disruptive || !scope.isComplete else { return nil }
        let plan = LessonPlan.end(config.end, settings: model.settings, collectBase: model.files.collectBase)
        let off = Set(silent.map(\.id))
        let reached = targets.filter { !off.contains($0.id) }
        var lines = [scope.studentsText(), scope.startedText()].compactMap { $0.map { $0 + "." } }
        if !lines.isEmpty { lines.append("") }
        lines += plan.steps.map { "• \($0.title)" }
        if let folder = plan.collectFolder {
            let label = config.end.collectLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("\nKlasa lub temat: " + (label.isEmpty ? "nie podano"
                : "„\(label)”" + (config.end.labelIsFromEarlierLesson() ? " – z poprzednich zajęć, sprawdź, czy się zgadza" : "")))
            lines.append("Prace trafią do folderu: \((folder.path as NSString).abbreviatingWithTildeInPath)")
        }
        let users = reached.filter { !model.status($0).loggedInUsers.isEmpty }.count
        if disruptive, users > 0 || !scope.withStudents.isEmpty {
            // With a choice of Macs the list below says where somebody is logged in; one number would fit one choice only.
            lines.append("\n" + (scope.isComplete ? "Zalogowani uczniowie: \(users). " : "")
                         + "Niezapisane prace w otwartych aplikacjach przepadną.")
        }
        if !silent.isEmpty {
            lines.append("\nNie odpowiadają: \(silent.map(\.name).joined(separator: ", ")). Zostaną pominięte, chyba że zaczną odpowiadać "
                         + "przed końcem odliczania" + (disruptive ? " i nikt nie będzie na nich zalogowany." : ".") + (plan.steps.contains(.collect) ? " Ich prace trafią na listę niezebranych." : ""))
        }
        var request = ConfirmRequest(
            title: scope.isComplete ? "Zakończyć zajęcia \(Polish.onComputers(reached.count))?"
                : "Zakończyć zajęcia tylko na \(targets.count) z \(Polish.ofComputers(model.machines.count))?",
            message: lines.joined(separator: "\n"),
            button: "Zakończ zajęcia", destructive: disruptive, targets: reached.isEmpty ? targets : reached) { [weak self] in
            self?.endLesson(model, targets: targets, silent: silent)
        }
        guard !scope.isComplete else { return request }
        let chosen = Set((targets + scope.leftOut).map(\.id))
        let all = model.machines.filter { chosen.contains($0.id) }
        // Nobody could tell in the question whether a student is logged in there.
        let unknown = all.filter { off.contains($0.id) || model.willSkip($0) }
        request.wider = .init(
            narrowLabel: "Tylko zaznaczone (\(targets.count))",
            label: (scope.started.isEmpty ? "Także pozostałe z zalogowanymi uczniami"
                    : "Także pozostałe z uczniami lub z rozpoczętymi zajęciami") + " (razem \(all.count))",
            targets: all) { [weak self] in
            // The added Macs were not checked yet. The choices of the sheet hold only during this call: kept for later.
            let skip = model.pendingSkip, confirmation = model.pendingConfirmation
            self?.checkBeforeEnd(model, targets: all) { silent in
                model.perform(skipping: skip ?? [:], confirmation: confirmation) {
                    self?.endLesson(model, targets: all, silent: unknown + silent)
                }
                model.tellSilent(silent)
            }
        }
        return request
    }

    /// „Przerwij” on single Macs of the end of a lesson, running or still waiting: their work was not collected and
    /// nothing else would say so. The whole routine stopped: the lesson goes on, nothing to remember.
    private func rememberInterrupted(_ model: AppModel, _ batch: Batch, _ run: LessonRun) {
        guard !run.cancelled, let collect = run.plan.steps.firstIndex(of: .collect) else { return }
        let left = batch.jobs.map { ($0.machine, $0.state) }.filter { m, state in
            if case .done = run.state(m.id, collect) { return false }
            return state == .cancelled
        }.map(\.0)
        let prepared = PreparedDesktopStore.shared.load()
        for m in left {
            let missed = run.plan.collectSources(on: m.id, prepared: prepared)
                .filter { !(run.collectedPaths[m.id]?.contains($0.path) ?? false) }
            guard !missed.isEmpty else { continue }
            model.reportSaveProblem(OutstandingStore.shared.add([m], plan: run.plan, reason: OutstandingWork.interruptedReason,
                                                                sources: missed), in: "outstanding-work.json")
        }
        reloadOutstanding()
    }

    /// The lesson ended on every Mac of `run` that was not left out for its (possible) student: they are no longer
    /// expected at the next end, and the class label belongs to an earlier lesson from now on.
    private func lessonEnded(_ model: AppModel, _ run: LessonRun) {
        guard !run.cancelled else { return }
        let kept = LessonRun.leftOut(loggedIn: true)
        let ids = run.machines.map(\.id).filter { run.late[$0] == nil && !(run.states[$0]?.contains(kept) ?? false) }
        model.reportSaveProblem(StartedLessonStore.shared.ended(on: Set(ids), before: run.startedAt), in: "lesson-started.json")
        reloadOutstanding()
        // Not a label typed for the next class while this lesson was ending.
        if run.plan.steps.contains(.collect), let typed = config.end.collectLabelDate, typed <= run.startedAt {
            config.end.collectLabelDate = nil
        }
    }

    /// Asks before a lesson on Macs that still hold uncollected work, or whose materials replace the students' files;
    /// nil when there is nothing to ask about.
    func startConfirmation(_ model: AppModel, targets: [Machine]) -> ConfirmRequest? {
        reloadOutstanding()
        let replace = replaceMaterialsConfirmation(model, targets: targets)
        let left = outstanding.filter { e in targets.contains { $0.id == e.machineID } }
        guard !left.isEmpty else { return replace }
        let message = "Prac z wcześniejszych zajęć nie udało się zebrać: \(OutstandingWork.list(left)). Zbierz je najpierw "
            + "przyciskiem „Zbierz teraz” – uczniowie na kolejnych zajęciach mogą je zmienić lub usunąć."
        // The Macs the lesson runs on, not only the ones with work left: „Pomiń komputery…” applies to all of them.
        let wakes = LessonPlan.start(config.start, settings: model.settings).steps.contains(.wake)
        let affected = wakes ? targets : targets.filter { !model.willSkip($0) }
        return ConfirmRequest(
            title: "Rozpocząć zajęcia mimo niezebranych prac?",
            message: message + (replace.map { "\n\n" + $0.message } ?? ""),
            button: replace?.button ?? "Rozpocznij mimo to", destructive: replace != nil,
            targets: affected.isEmpty ? targets : affected) { [weak self] in
            self?.startLesson(model, targets: targets)
        }
    }

    /// Tells the app whether a lesson routine is still in progress (quitting and closing the last window ask
    /// first, also during the end-of-lesson countdown when no job runs).
    private func syncLessonState(_ model: AppModel) {
        model.lessonInProgress = !(run?.finished ?? true)
    }

    /// Asks before a lesson whose materials replace the students' files („Zastąp pliki uczniów”); nil when they do not.
    func replaceMaterialsConfirmation(_ model: AppModel, targets: [Machine]) -> ConfirmRequest? {
        let plan = LessonPlan.start(config.start, settings: model.settings)
        // A lesson that wakes the Macs runs on the unreachable ones too.
        let affected = plan.steps.contains(.wake) ? targets : targets.filter { !model.willSkip($0) }
        guard plan.replacesStudentFiles, !affected.isEmpty else { return nil }
        let title = RemotePaths.friendlyName(plan.materialsDestination, settings: model.settings).title
        return ConfirmRequest(
            title: "Zastąpić pliki uczniów materiałami?",
            message: "Pliki o tych samych nazwach w folderze „\(title)” zostaną zastąpione, także te, które uczniowie zmienili, "
                + "a do folderów o tych samych nazwach zostanie dodana nowa zawartość. "
                + "Aby zachować prace uczniów, wyłącz „Zastąp pliki uczniów”.",
            button: "Zastąp i rozpocznij", targets: affected) { [weak self] in
            self?.startLesson(model, targets: targets)
        }
    }

    /// The template chosen in Zajęcia › Przygotowanie.
    var template: LessonTemplate? {
        config.templates.first { $0.id == config.chosenTemplate } ?? config.templates.first
    }

    /// „Nowy szablon…”: named after its folder.
    func addTemplate(folder: URL) {
        let t = LessonTemplate(name: folder.lastPathComponent, folder: folder.path)
        config.templates.append(t)
        config.chosenTemplate = t.id
    }

    func removeTemplate(_ id: UUID) {
        config.templates.removeAll { $0.id == id }
        config.chosenTemplate = config.templates.first?.id
    }

    /// „Przygotuj komputery…”: always asked, because everything on the students' Desktops moves.
    func prepareConfirmation(_ model: AppModel, _ template: LessonTemplate, targets: [Machine]) -> ConfirmRequest {
        reloadOutstanding()
        let plan = LessonPlan.prepare(template, start: config.start, settings: model.settings)
        let affected = template.wake ? targets : targets.filter { !model.willSkip($0) }
        var lines = ["Na Biurku każdego ucznia pojawi się folder „\(template.folderOnDesktop)” z plikami szablonu. Wszystko inne "
            + "z Biurka trafi do folderu „\(LessonTemplate.oldFolder)/\(plan.setAsideStamp)”. Nic nie zostanie usunięte."]
        let users = affected.filter { !model.status($0).loggedInUsers.isEmpty }.map(\.name)
        if !users.isEmpty {
            lines.append("Ktoś jest zalogowany na: \(users.joined(separator: ", ")). Otwarte projekty i pliki z Biurka zmienią miejsce, "
                         + "więc najpierw poproś o ich zapisanie i zamknięcie.")
        }
        let left = outstanding.filter { e in e.isDesktop && targets.contains { $0.id == e.machineID } }
        if !left.isEmpty {
            lines.append("Z tych Biurek nie zebrano jeszcze prac: \(OutstandingWork.list(left)). Zbierzesz je przyciskiem "
                         + "„Zbierz teraz” – także później, bo lista będzie wskazywać folder „\(LessonTemplate.oldFolder)”.")
        }
        let listed = Set(left.map(\.machineID))
        let waiting = PreparedDesktopStore.shared.uncollected(on: targets).filter { !listed.contains($0.id) }
        if !waiting.isEmpty {
            lines.append(PreparedDesktop.uncollectedNote(waiting))
        }
        return ConfirmRequest(title: "Przygotować komputery do zajęć „\(template.name)”?", message: lines.joined(separator: "\n\n"),
                              button: left.isEmpty ? "Przygotuj" : "Przygotuj mimo to", destructive: !left.isEmpty,
                              targets: affected.isEmpty ? targets : affected) { [weak self] in
            self?.prepareComputers(model, template, targets: targets)
        }
    }

    func prepareComputers(_ model: AppModel, _ template: LessonTemplate, targets: [Machine]) {
        begin(LessonPlan.prepare(template, start: config.start, settings: model.settings), model, targets: targets,
            files: template.items())
    }

    func startLesson(_ model: AppModel, targets: [Machine]) {
        let plan = LessonPlan.start(config.start, settings: model.settings)
        guard let run = begin(plan, model, targets: targets,
                            files: plan.steps.contains(.materials) ? materials(config.start.materialsFolder) : nil) else { return }
        // Left-out Macs (off, or skipped for their student) are not part of the lesson.
        let machines = run.batches.first?.jobs.filter { $0.state != .skipped }.map(\.machine) ?? []
        model.reportSaveProblem(StartedLessonStore.shared.started(on: machines, date: run.startedAt), in: "lesson-started.json")
        reloadOutstanding()
    }

    /// Runs a routine that comes before the lesson; `files` go to every Mac (nil: the routine sends nothing).
    @discardableResult
    private func begin(_ plan: LessonPlan, _ model: AppModel, targets: [Machine],
                     files: Result<[URL], LessonMaterials.Problem>?) -> LessonRun? {
        guard !plan.steps.isEmpty, !targets.isEmpty else { NSSound.beep(); return nil }
        let run = LessonRun(plan: plan, machines: targets)
        run.phase = "W toku"
        self.run = run
        syncLessonState(model)
        if plan.steps.contains(.wake) {
            // Wake everything at once; each Mac's job then only waits for its machine.
            let sleeping = targets.filter { model.status($0).reachability != .online }.map { lessonHost($0, model) }
            let send = Self.wakeSender
            if !sleeping.isEmpty { Task { _ = await send(sleeping) } }
        }
        var items: [URL] = []
        var materialsProblem: String?
        switch files {
        case .success(let found)?: items = found
        case .failure(let problem)?: materialsProblem = problem.message
        case nil: break
        }
        // Packed on first use and again for "Powtórz na nieudanych" after the cleanup (a retry reuses the batch's
        // operation, so a one-off archive would already be deleted then).
        let payload = items.isEmpty ? nil : SharedPayload(items)
        // Macs that are still waking up must not hold back the ones that are ready: waking runs for all Macs at
        // once, the other steps share the usual number of parallel connections.
        let limiter = plan.steps.contains(.wake) ? ConcurrencyLimiter(limit: model.settings.maxParallel) : nil
        launch(plan, run: run, title: plan.kind.title, range: nil, model: model, payload: payload,
               materialsProblem: materialsProblem, limiter: limiter) { [weak self] _ in
            payload?.discard()          // deferred until no job (a retry included) uses the archive
            run.complete()
            self?.syncLessonState(model)
            model.refreshStatus(targets)
        }
        return run
    }

    /// What to do now with `machines`, which nobody warned or asked about because they did not answer then. A student may
    /// have come back with one of them (a short loss of Wi-Fi, a Mac woken up), so each is asked who is logged in:
    /// with nobody there it takes part; otherwise nothing may be closed, logged out or switched off on it.
    private func checkLate(_ model: AppModel, _ machines: [Machine], run: LessonRun) async -> [UUID: Job.SkipReason] {
        // Known to be off: not worth a connection timeout, and not to be woken into the steps meanwhile either.
        var skips = Dictionary(machines.map { ($0.id, Job.SkipReason.unreachable(model.knownReachability($0))) },
                               uniquingKeysWith: { first, _ in first })
        let back = machines.filter { !model.willSkip($0) }
        for (id, r) in await model.checkStatus(back) {
            if let why = OutstandingWork.lateReason(r, unwarned: run.unwarned.contains(id)) {
                skips[id] = !r.succeeded && SSH.diagnose(r).0 == .offline ? .unreachable(.offline) : .late(why)
            } else {
                skips[id] = nil
            }
        }
        return skips
    }

    /// `silent`: Macs that did not answer when the question was asked, so it did not say who is logged in there.
    func endLesson(_ model: AppModel, targets: [Machine], silent: [Machine] = []) {
        var routine = LessonPlan.end(config.end, settings: model.settings, collectBase: model.files.collectBase)
        routine.collectOptions.compress = model.files.prefs.compressTransfers
        let plan = routine
        guard !plan.steps.isEmpty, !targets.isEmpty else { NSSound.beep(); return }
        if let folder = plan.collectFolder {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // What the confirmation sheet decided ("Pomiń komputery z zalogowanym użytkownikiem", the confirmed
        // button) is set only while this call runs; the steps after the countdown start later and need it too.
        let skip = model.pendingSkip ?? [:]
        let confirmation = model.pendingConfirmation
        // Asked to leave out the Macs with a student, but the question could not say whether these have one: silent then,
        // or their state was not known yet (one that has just answered is still being checked).
        let unknown = skip.values.contains(.loggedInUser)
            ? Set(silent.map(\.id) + targets.filter { model.knownReachability($0) != .online }.map(\.id)) : []
        let run = LessonRun(plan: plan, machines: targets)
        self.run = run
        syncLessonState(model)
        let finish = { [weak self] in
            self?.lessonEnded(model, run)
            run.complete()
            self?.syncLessonState(model)
            model.refreshStatus(targets)
        }
        let rest = { [weak self] (late: [UUID: Job.SkipReason]) in
            guard let self, !run.cancelled else { finish(); return }
            let first = plan.steps.first == .warn ? 1 : 0
            guard first < plan.steps.count else { finish(); return }
            run.phase = "W toku"
            model.perform(skipping: skip.merging(late) { chosen, _ in chosen }, confirmation: confirmation) {
                self.launch(plan, run: run, title: "Zakończenie zajęć", range: first..<plan.steps.count, model: model,
                            completion: { batch in
                    self.rememberInterrupted(model, batch, run)
                    finish()
                })
            }
            if let text = run.lateText {
                model.showToast(ActionToast(message: text + (plan.steps.contains(.collect) ? " Prace zbierzesz przyciskiem „Zbierz teraz”." : ""),
                                            icon: "exclamationmark.triangle.fill"))
            }
        }
        // Nothing is closed or lost where the scenario only collects.
        let checkedRest = { [weak self] in
            let ids = run.unwarned.union(unknown)
            let machines = targets.filter { ids.contains($0.id) && skip[$0.id] == nil }
            guard let self, plan.end.isDisruptive, !run.cancelled, !machines.isEmpty else { rest([:]); return }
            run.phase = "Sprawdzanie komputerów"
            Task { @MainActor in rest(await self.checkLate(model, machines, run: run)) }
        }
        guard plan.steps.first == .warn else { checkedRest(); return }
        run.phase = "Ostrzeżenie"
        launch(plan, run: run, title: "Zakończenie zajęć – ostrzeżenie", range: 0..<1, model: model) { batch in
            for job in batch.jobs where job.skipReason != .loggedInUser {
                if job.state == .succeeded { run.unwarned.remove(job.machine.id) } else { run.unwarned.insert(job.machine.id) }
            }
            // A retry of the warning only shows the message again: the countdown and the steps after it run once.
            guard !run.restScheduled else { return }
            run.restScheduled = true
            guard !run.cancelled else { finish(); return }
            let end = Date().addingTimeInterval(TimeInterval(max(1, plan.end.warnMinutes) * 60))
            run.countdownEnd = end
            run.phase = "Odliczanie"
            Task { @MainActor in
                while Date() < end && !run.skipCountdown && !run.cancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                run.countdownEnd = nil
                // A Mac that was off for the warning and answers now takes part if nobody is logged in there; nobody's
                // work is left behind for a state that is out of date.
                if !run.cancelled { _ = await model.recheckUnreachable(targets) }
                checkedRest()
            }
        }
    }

    /// Collecting and cleaning report their progress to the lesson table and to Zadania (job `job`): at most two
    /// updates a second, on the main thread; the end of a step clears it.
    static func progressReporter(run: LessonRun, host: UUID, job: UUID) -> LessonRunner.ProgressUpdate {
        // One Mac runs one step at a time, and a new step starts with a new phase, which the throttle lets through.
        let throttle = ProgressThrottle { p in
            DispatchQueue.main.async {
                CollectProgressBoard.shared.set(job, p)
                if let step = run.runningStep(host) { run.setProgress(host, step, p) }
            }
        }
        return { step, p in
            guard let p else {
                DispatchQueue.main.async {
                    run.setProgress(host, step, nil)
                    CollectProgressBoard.shared.set(job, nil)
                }
                return
            }
            throttle(p)
        }
    }

    private func launch(_ plan: LessonPlan, run: LessonRun, title: String, range: Range<Int>?, model: AppModel,
                        payload: SharedPayload? = nil, materialsProblem: String? = nil,
                        limiter: ConcurrencyLimiter? = nil, completion: @escaping @MainActor (Batch) -> Void) {
        let ss = model.sshSettings
        // A lesson that starts by waking the Macs must not skip the ones that are still asleep.
        let batch = model.runBatch(title, on: run.machines, section: .classroom,
                                   maxParallel: limiter == nil ? nil : run.machines.count,
                                   includeUnreachable: plan.steps.contains(.wake), operation: { m, job in
            // A retry passes the batch's copy of the Mac; the host list entry may have changed since.
            let host = self.lessonHost(model.machine(m.id) ?? m, model)
            // Repeated on purpose, after a question that named who is logged in.
            if range?.contains(plan.steps.count - 1) == true { run.late[m.id] = nil }
            if plan.kind == .start, run.batches.first?.jobs.contains(where: { $0 === job }) != true {
                // „Powtórz na nieudanych” may start the lesson on a Mac left out at first.
                model.reportSaveProblem(StartedLessonStore.shared.started(on: [m]), in: "lesson-started.json")
                self.reloadOutstanding()
            }
            let steps: @MainActor (URL?, String?) async -> CommandResult = { materials, problem in
                let r = await LessonRunner.run(plan, on: host, ssh: ss, materials: materials, materialsProblem: problem,
                                               memory: .shared,
                                               range: range, limiter: limiter,
                                               handle: job.handle, onOutput: OutputSink(job).callback,
                                               onProgress: Self.progressReporter(run: run, host: m.id, job: job.id),
                                               onStep: { index, state in
                    DispatchQueue.main.async { run.update(m.id, index, state) }
                }, onTransfer: { p in
                    job.receiveTransfer(p)
                    DispatchQueue.main.async { run.transfers[m.id] = p }
                }, onCollected: { work in
                    DispatchQueue.main.async { run.works[m.id] = work }
                }, onSource: { source in
                    DispatchQueue.main.async { run.collectedPaths[m.id, default: []].insert(source.path) }
                })
                CollectProgressBoard.clear(job.id)
                self.reloadOutstanding()
                return r
            }
            guard let payload else { return await steps(nil, materialsProblem) }
            return await payload.useIfAvailable(for: job) { materials, failure in
                await steps(materials, failure.map { "nie udało się spakować materiałów: \($0)" })
            }
        }, completion: { batch in
            // Also a repeated batch: its toast and notification say what ended.
            batch.isPart(of: plan, range: range)
            // Step updates are queued on the main queue; run the completion after them.
            DispatchQueue.main.async { completion(batch) }
        })
        guard let batch else { return }
        run.batches.append(batch)
        batch.isPart(of: plan, range: range)
        // „Przerwij” on any of the routine's batches (Zadania, Aktywność, the result box) stops the whole routine:
        // otherwise a cancelled warning would still be followed by the countdown, logging out and switching off.
        batch.onCancel = { [weak run] in run?.cancel() }
        // Macs left out on purpose or known to be off never run their steps: say why in the lesson table.
        for job in batch.jobs where job.state == .skipped {
            let state = LessonRun.leftOut(job.skipReason)
            if case .late(let why) = job.skipReason { run.late[job.machine.id] = why }
            for i in range ?? 0..<plan.steps.count { run.update(job.machine.id, i, state) }
        }
        let steps = range ?? 0..<plan.steps.count
        // Back after the warning: it was not left out of the lesson.
        for job in batch.jobs where job.state != .skipped {
            for i in 0..<steps.lowerBound where run.state(job.machine.id, i) == LessonRun.leftOut(loggedIn: false) {
                run.update(job.machine.id, i, .skipped("komputer nie odpowiadał"))
            }
        }
        guard let collect = plan.steps.firstIndex(of: .collect), steps.contains(collect) else { return }
        // Its work stays on the Mac: remembered, so that it can be collected once the Mac answers.
        let left = batch.jobs.filter { $0.state == .skipped && $0.skipReason != .loggedInUser }.map(\.machine)
        for (reason, machines) in Dictionary(grouping: left, by: { run.late[$0.id] ?? OutstandingWork.unreachableReason }) {
            model.reportSaveProblem(OutstandingStore.shared.add(machines, plan: plan, reason: reason), in: "outstanding-work.json")
        }
        reloadOutstanding()
    }

    /// Files and folders inside the materials folder (the folder itself is not sent), or why it cannot be read;
    /// see `LessonMaterials`.
    func materials(_ folder: String) -> Result<[URL], LessonMaterials.Problem> {
        LessonMaterials.items(in: folder)
    }

    // MARK: - Attention mode

    func lock(_ model: AppModel, _ targets: [Machine]) {
        let message = config.lockMessage, mode = config.lockMode, minutes = config.autoUnlockMinutes
        model.runScript("Tryb uwagi: zablokuj ekrany", on: targets, section: .classroom,
                        script: { _ in Scripts.lockScreen(message: message, mode: mode, autoUnlockMinutes: minutes) }) { m, r in
            guard r.succeeded else {
                // The script takes the old lock off before starting the new one: once it ran, a failure leaves the
                // screen unlocked – the app must not keep showing it as locked (AUDIT ZAJ-10).
                if r.started { self.locks[m.id] = nil }
                return
            }
            let used = r.stdoutText.split(whereSeparator: \.isNewline)
                .first { $0.hasPrefix("CMCR:LOCK:") }.map { String($0.dropFirst("CMCR:LOCK:".count)) } ?? ""
            if used == "lockscreen" || used == "overlay" {
                self.locks[m.id] = LockInfo(mode: used, since: Date(),
                                            autoUnlockAt: minutes > 0 ? Date().addingTimeInterval(TimeInterval(minutes * 60)) : nil)
            }
        }
    }

    func unlock(_ model: AppModel, _ targets: [Machine]) {
        model.runScript("Tryb uwagi: odblokuj ekrany", on: targets, section: .classroom,
                        script: { _ in Scripts.unlockScreen() }) { m, r in
            if r.succeeded { self.locks[m.id] = nil }
        }
    }

    func isLocked(_ id: UUID) -> Bool {
        guard let info = locks[id] else { return false }
        if let end = info.autoUnlockAt, end < Date() { return false }
        return true
    }

    // MARK: - Questions

    /// Shows the question on every target at once (each dialog keeps its connection open until the student
    /// answers, so the usual parallel limit would delay the question on the remaining Macs). Without `buttons`
    /// the student types the answer.
    func ask(_ model: AppModel, _ targets: [Machine], buttons: [String]) {
        let text = config.lastQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !targets.isEmpty else { return }
        let seconds = max(1, config.questionTimeoutMinutes) * 60
        let round = QuestionRound(question: text, machines: targets)
        question = round
        round.batch = model.runBatch("Pytanie: \(text.prefix(50))", on: targets, section: .classroom,
                                     maxParallel: targets.count) { m, job in
            // „Powtórz na nieudanych” asks again on the same round: until this Mac answers, it waits for the answer
            // instead of showing the earlier skip, error or answer (AUDIT REV-20).
            round.errors[m.id] = nil
            round.answers[m.id] = nil
            round.answeredAt[m.id] = nil
            let r = await model.ssh(Scripts.ask(title: "Pytanie od nauczyciela", prompt: text, buttons: buttons,
                                                 timeoutSeconds: seconds),
                                    on: m, job: job, timeout: TimeInterval(seconds + 60))
            if let answer = StudentAnswer.parse(r.stdoutText) {
                round.answers[m.id] = answer
                round.answeredAt[m.id] = Date()
            } else if !r.succeeded {
                round.errors[m.id] = SSH.diagnose(r).1
            }
            return r
        }
        // Macs left out (unreachable, „Pomiń niedostępne”) never answer: say so instead of waiting for them forever
        // (AUDIT ZAJ-11).
        for job in round.batch?.jobs ?? [] where job.state == .skipped {
            round.errors[job.machine.id] = job.skipReason == .loggedInUser ? "pominięto – zalogowany użytkownik"
                : "pominięto – komputer niedostępny"
        }
    }

    // MARK: - Delayed power

    func delayedPower(_ model: AppModel, _ action: PowerAction, minutes: Int, warning: String?, evenDuringInstall: Bool,
                      _ targets: [Machine]) {
        let title = minutes > 0 ? "\(action.label) za \(minutes) min" : action.label
        model.runScript(title, on: targets, section: .power) { _ in
            minutes > 0 ? Scripts.delayedPower(action, minutes: minutes, warning: warning, evenDuringInstall: evenDuringInstall)
                : Scripts.power(action, evenDuringInstall: evenDuringInstall)
        }
    }

    func cancelDelayedPower(_ model: AppModel, _ targets: [Machine]) {
        model.runScript("Odwołaj zaplanowane uśpienie/restart/wyłączenie", on: targets, section: .power) { _ in
            Scripts.cancelDelayedPower()
        }
    }

    /// Asks each target (without a job entry) whether FileVault is on.
    func checkFileVault(_ model: AppModel, _ targets: [Machine]) {
        let ss = model.sshSettings
        for m in targets {
            let pw = model.password(for: m)
            Task {
                let r = await SSH.run(Scripts.fileVaultStatus(), on: m, password: pw, settings: ss, timeout: 25)
                guard r.succeeded else {
                    self.fileVaultErrors[m.id] = SSH.diagnose(r).1      // AUDIT KOM-06
                    return
                }
                self.fileVaultErrors[m.id] = nil
                let kv = Parsers.keyValues(r.stdoutText)
                self.fileVault[m.id] = kv["fv"] == "on"
                self.fileVaultAutoUnlock[m.id] = kv["authrestart"] == "yes"
                var st = model.statuses[m.id] ?? HostStatus()
                st.info["fv"] = kv["fv"]
                model.statuses[m.id] = st
            }
        }
    }

    // MARK: - Energy schedule

    func applySchedule(_ model: AppModel, _ targets: [Machine]) {
        let s = config.schedule, restart = config.autoRestartAfterPowerLoss, womp = config.wakeOnLAN
        model.runScript("Harmonogram zasilania: \(s.summary)", on: targets, section: .power,
                        script: { _ in Scripts.applyEnergySchedule(s, autoRestart: restart, wakeOnLAN: womp) }) { m, r in
            self.storeSchedule(m, r)
        }
    }

    func cancelSchedule(_ model: AppModel, _ targets: [Machine]) {
        model.runScript("Usuń harmonogram zasilania", on: targets, section: .power,
                        script: { _ in Scripts.cancelEnergySchedule() }) { m, r in
            self.storeSchedule(m, r)
        }
    }

    func loadSchedules(_ model: AppModel, _ targets: [Machine]) {
        let ss = model.sshSettings
        for m in targets {
            let pw = model.password(for: m)
            Task {
                let r = await SSH.run(Scripts.energyScheduleStatus(), on: m, password: pw, settings: ss, timeout: 30)
                self.storeSchedule(m, r)
            }
        }
    }

    private func storeSchedule(_ m: Machine, _ r: CommandResult) {
        if r.succeeded {
            schedules[m.id] = ScheduleInfo(events: PowerScheduleParser.repeating(r.stdoutText),
                                           policy: PowerScheduleParser.policy(r.stdoutText))
        } else {
            schedules[m.id] = ScheduleInfo(error: SSH.diagnose(r).1)
        }
    }

    // MARK: - Computer names

    func loadNames(_ model: AppModel, _ targets: [Machine]) {
        let ss = model.sshSettings
        for m in targets {
            let pw = model.password(for: m)
            Task {
                let r = await SSH.run(Scripts.computerNames(), on: m, password: pw, settings: ss, timeout: 25)
                guard r.succeeded else {
                    self.nameErrors[m.id] = SSH.diagnose(r).1           // AUDIT KOM-06
                    return
                }
                self.nameErrors[m.id] = nil
                let kv = Parsers.keyValues(r.stdoutText)
                self.names[m.id] = ComputerNameInfo(computerName: kv["cn"] ?? "", localHostName: kv["lhn"] ?? "",
                                                    hostName: kv["hn"] ?? "")
            }
        }
    }

    struct RenameEntry {
        var machine: Machine
        var computerName: String
        var localHostName: String
    }

    /// Renames the Macs; on success optionally updates the app's host list (name and `.local` address).
    func rename(_ model: AppModel, _ entries: [RenameEntry], updateList: Bool) {
        let byID = Dictionary(entries.map { ($0.machine.id, $0) }, uniquingKeysWith: { first, _ in first })
        model.runScript("Zmiana nazw komputerów", on: entries.map(\.machine), section: .dashboard,
                        script: { m in
                            let e = byID[m.id]!
                            return Scripts.renameComputer(computerName: e.computerName, localHostName: e.localHostName)
                        }) { m, r in
            guard r.succeeded, let e = byID[m.id] else { return }
            self.renamed(e, model: model, updateList: updateList)
        }
    }

    /// A Mac was renamed: shows its new names and, with `updateList`, updates its host list entry.
    func renamed(_ e: RenameEntry, model: AppModel, updateList: Bool) {
        let id = e.machine.id
        names[id] = ComputerNameInfo(computerName: e.computerName, localHostName: e.localHostName, hostName: e.localHostName)
        guard updateList, let before = model.machine(id) else { return }
        var updated = before
        updated.name = e.computerName
        if let address = ComputerNames.addressAfterRename(before.address, localHostName: e.localHostName) {
            updated.address = address
        }
        guard updated != before else { return }
        // One write, by id: saving the list takes over what cmcrctl changed in hosts.json meanwhile and may replace
        // the whole array (AUDIT KON-04), so an index taken before a write can point at another Mac after it
        // (AUDIT REV-18).
        if let i = model.machines.firstIndex(where: { $0.id == id }) { model.machines[i] = updated }
        guard updated.address != before.address else { return }
        // The Mac keeps its host keys: trust them under the new address too, so the next connection is not
        // refused as an unknown Mac (AUDIT KOM-07).
        let after = model.machine(id) ?? updated, ss = model.sshSettings
        Task { await HostTrust.carryTrust(from: before, to: after, settings: ss) }
    }

    // MARK: - App versions

    func queryAppVersions(_ model: AppModel, name: String, _ targets: [Machine]) {
        let app = name.trimmingCharacters(in: .whitespaces)
        guard !app.isEmpty else { return }
        config.lastAppVersionQuery = app
        var result = AppVersionsResult(appName: app)
        result.pending = Set(targets.map(\.id))
        appVersions = result
        let ss = model.sshSettings
        for m in targets {
            let pw = model.password(for: m)
            Task {
                let r = await SSH.run(Scripts.appVersion(app), on: m, password: pw, settings: ss, timeout: 40)
                guard self.appVersions?.appName == app else { return }
                self.appVersions?.pending.remove(m.id)
                if r.succeeded {
                    self.appVersions?.results[m.id] = AppVersionInfo.parse(r.stdoutText)
                } else {
                    self.appVersions?.errors[m.id] = SSH.diagnose(r).1
                }
            }
        }
    }

    // MARK: - Reports

    func inventoryCSV(_ model: AppModel) -> String {
        CSV.render(InventoryReport.rows(machines: model.machines, status: { model.status($0) },
                                        lastSeen: { self.lastSeen[$0.id] }))
    }

    func exportInventory(_ model: AppModel) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let url = Pickers.save(name: "pracownia-\(f.string(from: Date())).csv") else { return }
        do {
            try inventoryCSV(model).write(to: url, atomically: true, encoding: .utf8)
            ConfigStore.log("Raport CSV → \(url.path)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            model.reportFailure("Nie udało się zapisać raportu", error)
        }
    }

    func exportCSV(_ rows: [[String]], suggestedName: String) {
        guard let url = Pickers.save(name: suggestedName) else { return }
        do {
            try CSV.render(rows).write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            AppModel.shared?.reportFailure("Nie udało się zapisać pliku CSV", error)
        }
    }
}
