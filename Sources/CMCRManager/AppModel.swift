import AppKit
import CMCRCore
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case dashboard, commands, files, browser, apps, install, updates, screens, power, jobs, setup
    case classroom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "Komputery"
        case .commands: return "Polecenia"
        case .files: return "Pliki"
        case .browser: return "Przeglądarka plików"
        case .apps: return "Aplikacje"
        case .install: return "Instalacja"
        case .updates: return "Aktualizacje"
        case .screens: return "Podgląd ekranów"
        case .power: return "Sesja i zasilanie"
        case .jobs: return "Zadania"
        case .setup: return "Konfiguracja"
        case .classroom: return "Zajęcia"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "desktopcomputer"
        case .commands: return "terminal"
        case .files: return "folder"
        case .browser: return "externaldrive.connected.to.line.below"
        case .apps: return "square.grid.2x2"
        case .install: return "shippingbox"
        case .updates: return "arrow.triangle.2.circlepath"
        case .screens: return "eye"
        case .power: return "power"
        case .jobs: return "list.bullet.rectangle"
        case .setup: return "gearshape"
        case .classroom: return "graduationcap"
        }
    }
}

/// One operation on one Mac. Mutated on the main thread only.
final class Job: ObservableObject, Identifiable, @unchecked Sendable {
    enum State { case queued, running, succeeded, failed, cancelled, skipped }

    /// Why a job never started.
    enum SkipReason: Equatable {
        case unreachable(Reachability)
        case loggedInUser
        /// It answered too late in the end of a lesson for its student to be warned (`OutstandingWork.lateReason`).
        case late(String)

        var text: String {
            switch self {
            case .unreachable(.authFailed):
                return "Pominięto – błąd logowania przy ostatnim sprawdzeniu (sprawdź hasło lub klucz)."
            case .unreachable:
                return "Pominięto – komputer był niedostępny przy ostatnim sprawdzeniu."
            case .loggedInUser:
                return "Pominięto – na komputerze był zalogowany użytkownik."
            case .late(let why):
                return "Pominięto – \(why)."
            }
        }
    }

    let id = UUID()
    let machine: Machine
    let handle = ProcessHandle()
    @Published var state: State = .queued
    @Published var summary = ""
    @Published var startedAt: Date?
    @Published var finishedAt: Date?
    @Published private(set) var lastLine = ""
    /// Full log on disk (history), set once the finished job was archived.
    @Published var logURL: URL?
    var exitCode: Int32?
    private(set) var skipReason: SkipReason?
    /// Digest of the whole output taken before the in-memory log was cut to its tail (`trimAfterArchive`).
    private(set) var trimmedOutputDigest: String?

    /// Error output streamed into the log (from any thread): that part of the result's stderr is not added again.
    let streamedErrors = StreamedErrors()

    // `output` is served straight from the bounded buffer: a second published copy would make every
    // append copy the whole log (copy-on-write).
    private var log = BoundedText(limit: Job.maxOutput)
    private var lines = LastLineTracker()
    private let incoming = OutputCoalescer()

    /// Upload progress of this job (packing, bytes sent, speed, time left; `.done` stays for the batch total).
    @Published private(set) var transfer: TransferProgress?
    private let transferInbox = TransferInbox()
    /// Told (main thread) when `transfer` changed: the batch bumps its tick (header, Aktywność).
    var onTransferChange: (() -> Void)?

    init(machine: Machine) { self.machine = machine }

    static let maxOutput = 300_000
    /// What stays in memory after the job was archived to disk.
    static let keptAfterArchive = 48_000
    static let flushInterval: TimeInterval = 0.1

    var output: String { log.text }
    /// Changes whenever the beginning of `output` is dropped (incremental log views reload then).
    var outputGeneration: Int { log.generation }

    func append(_ text: String) {
        guard !text.isEmpty else { return }
        objectWillChange.send()
        log.append(text)
        lines.consume(text)
        if lines.lastLine != lastLine { lastLine = lines.lastLine }
    }

    func note(_ line: String) { append("▸ \(line)\n") }

    /// Streamed output from any thread; it reaches `output` in batches at most every 100 ms.
    func receive(_ text: String) {
        guard incoming.add(text) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushInterval) { [weak self] in self?.flushIncoming() }
    }

    /// Moves buffered streamed output into the log now (main thread), e.g. before the summary is computed.
    func flushIncoming() { append(incoming.drain()) }

    /// Where `Operations.push/install` report the upload (any thread): only the newest value reaches the main
    /// thread, one hop per burst.
    var transferHandler: TransferHandler { { [weak self] p in self?.receiveTransfer(p) } }

    func receiveTransfer(_ p: TransferProgress) {
        guard transferInbox.put(p) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let p = self.transferInbox.take() else { return }
            self.setTransfer(p)
        }
    }

    /// Main thread.
    func setTransfer(_ p: TransferProgress?) {
        transfer = p
        onTransferChange?()
    }

    /// Main thread: the archive this job waited for is ready (or could not be made) and its upload has not begun – the
    /// packing („Pakowanie… 120 MB”) is over, also a report still on its way to the main thread (przegląd LAB-19).
    func packingEnded() {
        transferInbox.dropPacking()
        if transfer?.isPreparing == true || transfer?.isStopped == true { setTransfer(nil) }
    }

    /// What the Wynik column shows while the job runs: the upload (bar and „45,2 MB z 120 MB · 38% · 11,3 MB/s ·
    /// ok. 7 s”, or „Pakowanie… 1,2 GB” / „Kończenie przesyłania…”) until the Mac has the archive, then the last
    /// output line („→ Rozpakowywanie na komputerze…”). An upload that failed or was interrupted shows the last line
    /// too, also while its partial archive is being removed (przegląd LAB-12).
    var runningDisplay: (text: String, fraction: Double?) {
        if let t = transfer, t.isActive { return (t.shortText, t.barFraction) }
        return (lastLine, nil)
    }

    func skip(_ reason: SkipReason) {
        skipReason = reason
        state = .skipped
        summary = reason.text
        append("▸ \(reason.text)\n")
    }

    /// Keeps only the tail in memory once the saved output (up to `maxOutput`) is on disk.
    func trimAfterArchive() {
        guard log.text.utf8.count > Self.keptAfterArchive else { return }
        objectWillChange.send()
        trimmedOutputDigest = OutputDigest.of(log.text.trimmingCharacters(in: .whitespacesAndNewlines))
        log.keepLast(Self.keptAfterArchive, marker: "…(początek pominięty – dłuższa część wyniku: „Otwórz zapisany wynik”)…\n")
    }

    var isFinished: Bool { state == .succeeded || state == .failed || state == .cancelled || state == .skipped }

    /// Worth repeating: failed, interrupted or skipped because the Mac was unreachable (not skipped on purpose).
    var isRetryable: Bool {
        switch state {
        case .failed, .cancelled: return true
        case .skipped: return skipReason != .loggedInUser
        default: return false
        }
    }

    var duration: TimeInterval? {
        guard let startedAt else { return nil }
        return (finishedAt ?? Date()).timeIntervalSince(startedAt)
    }
}

/// A group of jobs started together (one action on many Macs).
final class Batch: ObservableObject, Identifiable, @unchecked Sendable {
    let id = UUID()
    let title: String
    let createdAt = Date()
    let jobs: [Job]
    let section: AppSection?
    @Published var completed = 0
    @Published var finished = false
    @Published var finishedAt: Date?
    /// Starts the same operation again on other hosts (set by `AppModel.runBatch`); use `AppModel.retry`.
    var rerun: (([Machine]) -> Void)?
    /// The part of the page it was started from (the result is shown under it); a retry keeps it.
    var origin: PagePart?
    /// „Wysłano pliki” – how the finish toast begins; nil: „Zakończono „<title>””. A retry keeps it.
    var doneTitle: String?
    /// A part of a lesson routine that goes on after this batch, and the last part of the end of a lesson.
    var continues = false
    var endsLesson = false
    /// „Przerwij” was used on the whole batch.
    private(set) var cancelRequested = false
    /// The toast, the badge and the notification about the end were made (`AppModel.batchFinished`).
    var endReported = false
    /// Set when the operator had to confirm the action: a retry asks again.
    var confirmation: BatchConfirmation?

    /// Bumped (at most four times a second) when a job's upload progress changed: views that observe the batch, not
    /// its jobs (the Zadania header, Aktywność), redraw the byte totals.
    @Published private(set) var transferTick = 0
    private var transferTickPending = false

    init(title: String, jobs: [Job], section: AppSection? = nil) {
        self.title = title
        self.jobs = jobs
        self.section = section
        for job in jobs { job.onTransferChange = { [weak self] in self?.transferChanged() } }
    }

    private func transferChanged() {
        guard !transferTickPending else { return }
        transferTickPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.transferTickPending = false
            self.transferTick &+= 1
        }
    }

    /// Bytes over the whole batch while it uploads: the archive size × the Macs that take part (queued ones counted
    /// with the size of the others). nil when nothing is on its way (packing, sending, finishing) – before the first
    /// upload, and once every archive reached its Mac while the installers, the unpacking or the lesson steps still
    /// run: the views then show the finished-computers bar again (przegląd LAB-10). Skipped Macs, and Macs that
    /// failed or were interrupted before they had the archive, are left out; so are Macs that finished without an
    /// upload (nothing to send to them).
    var transferTotals: TransferTotals? {
        guard jobs.contains(where: { $0.transfer != nil }) else { return nil }
        let taking = jobs.filter { job in
            switch job.state {
            case .skipped: return false
            case .failed, .cancelled: return job.transfer?.isDone == true
            case .succeeded: return job.transfer != nil
            case .queued, .running: return true
            }
        }
        let totals = TransferTotals(taking.map(\.transfer), hosts: taking.count)
        return totals.active > 0 ? totals : nil
    }

    /// „Wysłano 1,2 GB z 3,6 GB (33%) · łącznie 38,4 MB/s · ok. 1 min 05 s · w toku: 6 z 12 komputerów”.
    var transferSummary: String? {
        guard let t = transferTotals, t.total > 0 else { return nil }
        let taking = jobs.filter { $0.state != .skipped }.count
        return t.summary + " · w toku: \(t.active) z \(Polish.ofComputers(taking))"
    }

    var succeeded: Int { jobs.filter { $0.state == .succeeded }.count }
    var failed: Int { jobs.filter { $0.state == .failed }.count }
    var skipped: Int { jobs.filter { $0.state == .skipped }.count }
    var cancelled: Int { jobs.filter { $0.state == .cancelled }.count }
    var running: Int { jobs.filter { $0.state == .running }.count }
    var retryableMachines: [Machine] { jobs.filter(\.isRetryable).map(\.machine) }
    var problemMachines: [Machine] { jobs.filter { $0.state == .failed || $0.state == .cancelled || $0.state == .skipped }.map(\.machine) }

    var duration: TimeInterval { (finishedAt ?? Date()).timeIntervalSince(createdAt) }

    /// Called once by `cancel()`: a batch that is one part of something larger (a lesson routine) stops all of it.
    var onCancel: (() -> Void)?

    func cancel() {
        cancelRequested = true
        jobs.forEach { $0.handle.cancel() }
        let hook = onCancel
        onCancel = nil
        hook?()
    }
}

struct HostApps {
    var user: String?
    var apps: [RunningApp] = []
    var error: String?
    var updatedAt = Date()
}

struct UpdateInfo {
    var check: Parsers.SoftwareUpdateCheck
    var raw = ""
    var checkedAt = Date()

    /// Updates offered by softwareupdate; empty also when the check failed.
    var titles: [String] {
        if case .available(let t) = check { return t }
        return []
    }
}

/// The newest upload progress of a job on its way to the main thread: `put` (any thread) returns true when a hop
/// has to be scheduled, `take` (main thread) hands over the value. A packing report that comes late (the poller
/// stops just as tar ends) never replaces the upload's.
final class TransferInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: TransferProgress?
    private var hopScheduled = false
    private var uploading = false

    func put(_ p: TransferProgress) -> Bool {
        lock.withLock {
            if p.isPreparing && uploading { return false }
            if !p.isPreparing { uploading = true }
            latest = p
            if hopScheduled { return false }
            hopScheduled = true
            return true
        }
    }

    func take() -> TransferProgress? {
        lock.withLock {
            hopScheduled = false
            defer { latest = nil }
            return latest
        }
    }

    /// Forgets a packing report not yet taken (`Job.packingEnded`); a hop already scheduled then hands over nothing.
    func dropPacking() {
        lock.withLock {
            if let p = latest, p.isPreparing || p.isStopped { latest = nil }
        }
    }
}

/// Forwards process output into a job's log; the job coalesces it before it reaches the UI.
final class OutputSink: @unchecked Sendable {
    private weak var job: Job?
    private let out = UTF8StreamDecoder()
    private let err = UTF8StreamDecoder()

    init(_ job: Job) { self.job = job }

    var callback: Operations.Output {
        { [self] channel, data in
            let text = channel == .stdout ? out.decode(data) : err.decode(data)
            guard !text.isEmpty else { return }
            if channel == .stderr { job?.streamedErrors.record(text) }
            job?.receive(TerminalText.visibleDirectionOverrides(text))      // names from the iMacs (AUDIT DOD-13)
        }
    }
}

/// Error output a job streamed into its log (recorded from any thread; only the last `limit` characters are kept).
/// The job's result repeats it in its stderr, and may add a message of its own that was never streamed – a local
/// step that failed after the remote part, such as unpacking „Zbierz prace” on a full disk.
final class StreamedErrors: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var bytes = 0
    private var cut = false
    static let limit = Job.maxOutput

    func record(_ s: String) {
        lock.withLock {
            text += s
            bytes += s.utf8.count
            if bytes > 2 * Self.limit {
                text = String(text.suffix(Self.limit))
                bytes = text.utf8.count
                cut = true
            }
        }
    }

    /// The part of `stderr` (a result's error output, trimmed) the log does not have yet: nothing when it was all
    /// streamed (AUDIT ZAD-10), what follows the streamed text, or – when it was never streamed – all of it
    /// (AUDIT REV-12).
    func missing(from stderr: String) -> String {
        let (seen, wasCut) = lock.withLock { (text.trimmingCharacters(in: .whitespacesAndNewlines), cut) }
        guard !seen.isEmpty, !stderr.isEmpty else { return stderr }
        if seen.contains(stderr) || (wasCut && stderr.hasSuffix(seen)) { return "" }
        if stderr.hasPrefix(seen) {
            return String(stderr.dropFirst(seen.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return stderr
    }

    /// Frees the recorded text once the job's result is in.
    func discard() {
        lock.withLock {
            text = ""
            bytes = 0
            cut = false
        }
    }
}

/// A message for an alert: what failed and why.
struct AppNotice: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

enum OwnerChoice: String, CaseIterable, Identifiable {
    case keep, student, console, admin, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .keep: return "Bez zmian"
        case .student: return "Konto ucznia"
        case .console: return "Zalogowany użytkownik"
        case .admin: return "Administrator (root:admin)"
        case .custom: return "Inny…"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var machines: [Machine] {
        didSet {
            if !applyingSavedHosts {
                // cmcrctl may have changed hosts.json meanwhile: its changes are merged in, not overwritten.
                let saved = ConfigStore.syncHosts(machines)
                reportSaveProblem(saved.problem, in: "hosts.json")
                if let issue = saved.issue, !configIssues.contains(issue) { configIssues.append(issue) }
                if saved.hosts != machines { applySavedHosts(saved.hosts) }
            }
            pruneSelection()
            closeStaleConnections(oldMachines: oldValue)
        }
    }
    private var applyingSavedHosts = false
    @Published var settings: AppSettings {
        didSet {
            if settings != oldValue {
                reportSaveProblem(ConfigStore.saveSettings(settings), in: "settings.json")
                closeStaleConnections(oldSettings: oldValue)
            }
        }
    }
    /// Problems with hosts.json/settings.json (found at start or by a save) and classroom.json; shown once, by the
    /// window the user works in (ConfigIssuesNotice).
    @Published var configIssues: [String] = []
    /// A password could not be saved in (or removed from) the Keychain; shown as an alert.
    @Published var keychainError: String?
    /// A problem to tell the user about in an alert (an action could not be done, a file could not be saved).
    @Published var notice: AppNotice?
    @Published var statuses: [UUID: HostStatus] = [:] {
        didSet { rememberSettledReachability() }
    }
    @Published var selection: Set<UUID> = [] {
        didSet { if selection != oldValue { TargetUIState.selection = selection } }
    }
    @Published var section: AppSection? = .dashboard
    /// The Mac whose details the inspector shows: the one clicked in the host list or the Komputery table, or else
    /// the only checked one.
    var inspectedMachine: Machine? {
        if highlightedMachines.count == 1, let id = highlightedMachines.first, let m = machine(id) { return m }
        if highlightedMachines.isEmpty, selection.count == 1, let id = selection.first { return machine(id) }
        return nil
    }

    /// Rows highlighted (clicked) in the host list or the Komputery table – not the checked targets. In the file browser one clicked Mac
    /// shows the same folder on that Mac (README, AUDIT PLI-23), even when several Macs are checked.
    @Published var highlightedMachines: Set<UUID> = [] {
        didSet {
            guard highlightedMachines != oldValue, section == .browser, highlightedMachines.count == 1,
                  let id = highlightedMachines.first, machine(id) != nil else { return }
            files.browser.setHost(id)
        }
    }
    @Published var batches: [Batch] = []
    @Published var lastBatch: [AppSection: Batch] = [:]
    /// Jobs started and not finished yet (stored, so that the sidebar badge and Dock badge stay current).
    @Published private(set) var runningJobCount = 0 {
        didSet { runningJobsChanged(from: oldValue) }
    }
    /// A lesson routine has not finished – also during the end-of-lesson countdown, when no job runs. Set by
    /// ClassroomModel; quitting or closing the last window must not silently drop its remaining steps.
    @Published var lessonInProgress = false {
        didSet { if lessonInProgress != oldValue { runningJobsChanged(from: runningJobCount) } }
    }
    /// Jobs or a lesson routine are running: quitting the app would cut them short.
    var hasRunningWork: Bool { runningJobCount > 0 || lessonInProgress }
    /// Host keys waiting for the user's decision (HostTrustSheet).
    @Published var hostTrustReview: HostTrustReview?
    /// Macs whose first-contact question was answered with "Nie teraz" in this session: not asked again automatically.
    var hostTrustPostponed = Set<UUID>()
    /// Macs whose last status check was refused because their key was never trusted.
    var untrustedHosts = Set<UUID>()
    /// Of those, the ones found since the last offer (`offerTrustForNewHosts`).
    var newlyUntrustedHosts = Set<UUID>()
    /// Skip hosts known to be offline or failing to log in instead of waiting for their timeouts.
    @Published var skipUnreachable = TargetUIState.skipUnreachable {
        didSet { TargetUIState.skipUnreachable = skipUnreachable }
    }
    @Published var toast: ActionToast?
    /// Actions that failed: these toasts stay until closed, whatever else finishes meanwhile.
    @Published var failureToasts: [ActionToast] = []
    /// Batches that failed and were not looked at yet (Zadania, Aktywność): the red badge.
    @Published var unseenFailures: Set<UUID> = []
    /// VoiceOver, the system notification and whether the app is in front; replaced in the app's tests.
    var speak: (_ text: String, _ important: Bool) -> Void = { VoiceOver.announce($0, important: $1) }
    var postNotification: (Batch) -> Void = { JobNotifier.post($0) }
    var isAppActive: () -> Bool = { NSApp.isActive }
    /// Batch the Jobs view should show (set by "Pokaż" in the toast or the activity popover).
    @Published var focusedBatchID: UUID?
    var pendingSkip: [UUID: Job.SkipReason]?
    var pendingConfirmation: BatchConfirmation?
    var pendingOrigin: PagePart?
    /// Confirmation asked before repeating a confirmed batch (presented by ContentView).
    @Published var retryConfirmation: ConfirmRequest?
    /// A question that could be asked only after a check of the Macs (`askLater`); presented by ContentView.
    @Published var lateQuestion: ConfirmRequest?
    var waitingQuestions: [ConfirmRequest] = []
    /// Last reachability other than `.checking`: a re-check must not make offline hosts count as reachable.
    var settledReachability: [UUID: Reachability] = [:]
    var sleepActivity: NSObjectProtocol?
    var toastTask: Task<Void, Never>?
    @Published var runningApps: [UUID: HostApps] = [:]
    /// Installed applications per Mac (Scripts.appInventory); package receipts only while `installedAppsWithPackages`.
    @Published var installedApps: [UUID: HostInventory] = [:]
    @Published var installedAppsWithPackages = false
    /// Lists being read now, and why the last reading of a Mac failed (AUDIT WSP-06, UI-07).
    @Published var runningAppsLoading: Set<UUID> = []
    @Published var installedAppsLoading: Set<UUID> = []
    @Published var installedAppsErrors: [UUID: String] = [:]
    /// Instalacja › LM Studio (AppModel+LMStudio.swift).
    let lmStudio = LMStudioPanel()
    @Published var updates: [UUID: UpdateInfo] = [:]
    /// Android Studio updates through Homebrew: last check and Macs skipped with the app open (AppModel+CaskUpdates.swift).
    @Published var caskUpdates = CaskUpdateState()
    /// Every other program from Homebrew: the last check (AppModel+CaskPrograms.swift).
    @Published var caskPrograms = CaskProgramsState()
    @Published var hasSharedPassword = false

    // Drafts kept while switching sections.
    @Published var commandDraft = "whoami; ls -l ~/"
    @Published var commandAsRoot = false
    @Published var pushItems: [URL] = []
    @Published var installItems: [URL] = []
    /// Installs also packages and apps without a valid Apple signature and notarization (in-house installers).
    /// Off by default and not saved: the teacher switches it on for a trusted installer only.
    @Published var installAllowUnsigned = false
    lazy var files = FilesState(app: self)

    /// Screen preview engine (ScreenCenter.swift).
    lazy var screens = ScreenCenter(model: self)
    let askpassPath = ConfigStore.ensureAskpass()

    init() {
        machines = ConfigStore.loadHosts()
        settings = ConfigStore.loadSettings()
        configIssues = ConfigStore.loadIssues
        hasSharedPassword = Keychain.exists(Keychain.sharedAccount)
        selection = TargetUIState.selection.intersection(machines.map(\.id))
        AppModel.shared = self
        JobHistory.purgeInBackground()
        observeAppActivation()
        // Start-up hooks for scripted UI checks: CMCR_SECTION=<section>, CMCR_SELECT_ALL=1.
        let env = ProcessInfo.processInfo.environment
        if let s = env["CMCR_SECTION"].flatMap(AppSection.init(rawValue:)) { section = s }
        if env["CMCR_SELECT_ALL"] == "1" { selection = Set(machines.map(\.id)) }
    }

    // MARK: - Basics

    var sshSettings: SSHSettings { SSHSettings(settings, askpassPath: askpassPath) }

    var selectedMachines: [Machine] { machines.filter { selection.contains($0.id) } }

    func status(_ m: Machine) -> HostStatus { statuses[m.id] ?? HostStatus() }

    /// The password of the Mac as the host list has it now: a copy kept by a job or a sheet may still say "shared
    /// password" after the teacher set an own one (or the other way round).
    func password(for m: Machine) -> String? { Keychain.password(for: current(m)) }

    func machine(_ id: UUID) -> Machine? { machines.first { $0.id == id } }

    /// The current host list entry of `m` (address, port, account, password choice), or `m` itself once removed.
    func current(_ m: Machine) -> Machine { machine(m.id) ?? m }

    /// Shows the host list as it was saved (merged with changes made by cmcrctl) without saving it again.
    private func applySavedHosts(_ hosts: [Machine]) {
        applyingSavedHosts = true
        defer { applyingSavedHosts = false }
        machines = hosts
    }

    /// Takes over what other programs changed while the app was in the background (AUDIT KON-04): the host list
    /// written by cmcrctl and passwords set or removed with `cmcrctl password` (the Keychain cache would keep
    /// serving the old ones until the next start).
    func syncWithOtherPrograms() {
        Keychain.invalidateCache()
        hasSharedPassword = Keychain.exists(Keychain.sharedAccount)
        if let hosts = ConfigStore.hostsChangedOutside(keeping: machines), hosts != machines {
            machines = hosts
        }
    }

    /// Opens windows from code that has no SwiftUI environment (notifications); set by the first window.
    var openWindowAction: OpenWindowAction? {
        didSet { openScreenWindow = openWindowAction.map { open in { open(id: ScreenWindowView.windowID, value: $0) } } }
    }
    /// Opens the screen of one Mac in its own window (`ScreenWindowView`).
    var openScreenWindow: ((UUID) -> Void)?
    private var backgroundRefresh: Task<Void, Never>?

    /// One refresh of the overview every 2 minutes for the whole app, whichever window is open – also with only the
    /// Screen Wall left on a projector (AUDIT WSP-03). Later calls (another window) change nothing.
    func startBackgroundRefresh() {
        guard backgroundRefresh == nil else { return }
        ClassroomModel.shared.attach(self)
        refreshStatus()
        backgroundRefresh = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120 * 1_000_000_000)
                self?.refreshStatus(quietly: true)
            }
        }
    }

    /// The save error last shown for each file, so a folder that stays read-only does not raise an alert on every
    /// keystroke – nor again for one file whenever another one was saved or failed in between.
    private var shownSaveProblems: [String: String] = [:]

    /// Tells the user once that `file` – hosts.json, settings.json or classroom.json – could not be saved (AUDIT
    /// KON-03, REV-75): the table, the settings, the lesson scenarios and the power schedule would otherwise look
    /// saved, and the changes would be gone after the next start.
    func reportSaveProblem(_ problem: String?, in file: String) {
        defer { shownSaveProblems[file] = problem }
        guard let problem, problem != shownSaveProblems[file] else { return }
        notice = AppNotice(
            title: "Nie udało się zapisać konfiguracji",
            message: problem + "\n\nZmiany obowiązują do zamknięcia aplikacji, ale nie zostaną zachowane. "
                + "Sprawdź uprawnienia folderu konfiguracji i wolne miejsce na dysku.")
    }

    func setSharedPassword(_ pw: String) {
        let saved = Keychain.set(pw, for: Keychain.sharedAccount)
        hasSharedPassword = saved ? !pw.isEmpty : Keychain.exists(Keychain.sharedAccount)
        if !saved { keychainError = Self.keychainFailure(removing: pw.isEmpty) }
        if saved && !pw.isEmpty { recheckAfterCredentialChange(machines) }
    }

    /// Says in an alert what could not be done and why, instead of only a beep (AUDIT UI-14).
    func reportFailure(_ title: String, _ error: Error? = nil, hint: String = "") {
        let reason = error.map { $0.localizedDescription } ?? ""
        notice = AppNotice(title: title, message: [reason, hint].filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    /// An own password the Keychain does not have (a list imported from another Mac, a failed save): such a Mac
    /// quietly uses the shared password (AUDIT KON-12). Checked without reading the secret.
    func ownPasswordMissing(_ m: Machine) -> Bool {
        !m.usesSharedPassword && !Keychain.exists(Keychain.account(for: m))
    }

    /// Replaces the whole host list (a file, the generator) and removes from the Keychain the own passwords of the
    /// entries that are gone – they could not be removed from the app afterwards (AUDIT KON-15).
    func replaceHostList(with hosts: [Machine]) {
        let kept = Set(hosts.map(\.id))
        for m in machines where !kept.contains(m.id) && !m.usesSharedPassword { setPassword("", for: m) }
        machines = hosts
        selection.formIntersection(kept)
        refreshStatus()
    }

    func setPassword(_ pw: String, for m: Machine) {
        if !Keychain.set(pw, for: Keychain.account(for: m)) {
            keychainError = Self.keychainFailure(removing: pw.isEmpty)
        } else if !pw.isEmpty {
            recheckAfterCredentialChange([m])
        }
    }

    private static func keychainFailure(removing: Bool) -> String {
        (removing ? "Nie udało się usunąć hasła z Pęku kluczy." : "Nie udało się zapisać hasła w Pęku kluczy.")
            + " Sprawdź, czy pęk kluczy „login” jest odblokowany (aplikacja Dostęp do pęku kluczy), i spróbuj ponownie."
    }

    // MARK: - Batch execution

    /// Runs `operation` on every target with limited parallelism and records the results as a batch.
    /// Hosts known to be unreachable are skipped (unless `includeUnreachable`, e.g. Wake-on-LAN) when
    /// `skipUnreachable` is on; they stay in the batch as skipped jobs, so "Powtórz" can pick them up later.
    /// A retry is an explicit request and always tries every host it is given.
    /// `maxParallel` overrides the setting for jobs that mostly wait (questions, waking up).
    @discardableResult
    func runBatch(_ title: String, on targets: [Machine], section: AppSection? = nil, maxParallel: Int? = nil,
                  includeUnreachable: Bool = false, doneTitle: String? = nil,
                  operation: @escaping @MainActor (Machine, Job) async -> CommandResult,
                  completion: (@MainActor (Batch) -> Void)? = nil) -> Batch? {
        guard !targets.isEmpty else { return nil }
        let jobs = targets.map { Job(machine: $0) }
        for job in jobs {
            if let reason = pendingSkip?[job.machine.id] {
                job.skip(reason)
            } else if !includeUnreachable, willSkip(job.machine) {
                job.skip(.unreachable(knownReachability(job.machine)))
            }
        }
        // An action that first asks the internet (Unity) starts later, maybe with another section on screen.
        let owner = section ?? pendingOrigin?.section ?? self.section
        let batch = Batch(title: title, jobs: jobs, section: owner)
        batch.completed = batch.skipped
        batch.confirmation = pendingConfirmation
        let origin = pendingOrigin
        batch.origin = origin
        batch.doneTitle = doneTitle
        let id = batch.id
        batch.rerun = { [weak self] hosts in
            guard let self else { return }
            self.failureHandled(id)
            let retry = self.from(origin) {
                self.runBatch(Self.retryTitle(title), on: hosts, section: owner, maxParallel: maxParallel,
                              includeUnreachable: true, doneTitle: doneTitle, operation: operation,
                              completion: completion)
            }
            if self.section == .jobs, let retry { self.focusedBatchID = retry.id }
        }
        batches.insert(batch, at: 0)
        trimBatches()
        if let owner { lastBatch[owner] = batch }
        let active = jobs.filter { !$0.isFinished }
        runningJobCount += active.count
        ConfigStore.log("\(title) → \(targets.map(\.name).joined(separator: ", "))"
                        + (batch.skipped > 0 ? " (pominięto: \(jobs.filter { $0.state == .skipped }.map(\.machine.name).joined(separator: ", ")))" : ""))
        jobs.filter { $0.state == .skipped }.forEach { archive($0, in: batch) }
        announce(batch)
        let limit = max(1, maxParallel ?? settings.maxParallel)

        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                var running = 0
                for job in active {
                    if running >= limit {
                        await group.next()
                        running -= 1
                    }
                    group.addTask { await self.execute(job, in: batch, operation: operation) }
                    running += 1
                }
            }
            batch.finishedAt = Date()
            batch.finished = true
            // Views that only observe the model (sidebar sections, "Wyczyść zakończone") must see the change.
            objectWillChange.send()
            completion?(batch)
            batchFinished(batch)
        }
        return batch
    }

    private func execute(_ job: Job, in batch: Batch,
                         operation: @MainActor (Machine, Job) async -> CommandResult) async {
        defer {
            job.streamedErrors.discard()
            batch.completed += 1
            runningJobCount -= 1
            archive(job, in: batch)
        }
        if job.handle.isCancelled {
            job.state = .cancelled
            job.summary = "Przerwano"
            return
        }
        job.state = .running
        job.startedAt = Date()
        let r = await operation(job.machine, job)
        let cancelled = r.cancelled || job.handle.isCancelled
        // The local ssh ends at once; the stop on the iMac runs after it. The job counts as running until that stop
        // is done, and its result goes into the summary and the history (AUDIT ZAD-03).
        if cancelled { await job.handle.cancellationFinished() }
        job.flushIncoming()
        job.finishedAt = Date()
        // Only a command that ended by itself has an exit code of its own; a stopped or timed-out one would show the
        // local ssh's status or -1 in the history (AUDIT ZAD-16).
        job.exitCode = cancelled || r.timedOut ? nil : r.exitCode
        if cancelled {
            job.state = .cancelled
            job.summary = RemoteCancelOutcome.mayStillRun(in: job.output)
                ? "Przerwano – polecenie może nadal działać na komputerze" : "Przerwano"
        } else if r.succeeded {
            job.state = .succeeded
            job.summary = job.lastLine.isEmpty ? "OK" : job.lastLine
        } else {
            job.state = .failed
            let (reach, message) = SSH.diagnose(r)
            // A connection that failed or broke off under the command ends with ssh's own 255 (or a refusal's code):
            // the command may still be running on the Mac and has no exit code of its own, so the history and the
            // exports show the connection error, not „kod 255” (AUDIT REV-51, ZAD-16).
            if reach != .online { job.exitCode = nil }
            // Streamed error output is in the log already; adding it again doubled it (AUDIT ZAD-10). What the result
            // has beyond it (a local step that failed afterwards) is the reason of the failure (AUDIT REV-12).
            let missing = job.streamedErrors.missing(from: r.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
            if !missing.isEmpty && !job.output.contains(missing) { job.append(missing + "\n") }
            let detail = message.hasPrefix("Polecenie zakończone") && !job.lastLine.isEmpty
                ? "\(job.lastLine) (kod \(r.exitCode))" : message
            job.summary = detail
            job.note(detail)
            if reach != .online {
                var st = statuses[job.machine.id] ?? HostStatus()
                st.reachability = reach
                st.message = message
                if reach == .offline { Self.forgetStudents(in: &st) }
                statuses[job.machine.id] = st
            }
        }
    }

    /// A Mac that is off has nobody at it: the list, the details, searches and confirmations do not show the student
    /// from before (KOM-04) – after a status check as after an action that found it off (AUDIT REV-74). After any
    /// other failure (the status script ran too long on a busy Mac, sshd refused a session for a moment, a login
    /// failed until the password is fixed) the Mac may still take the next action, so the last known users stay:
    /// „Pomiń komputery z zalogowanym uczniem” must still leave it out of a restart or logout (AUDIT REV-11).
    private static func forgetStudents(in st: inout HostStatus) {
        st.info["console"] = nil
        st.info["sessions"] = nil
    }

    /// Output kept per job result; the job log itself is capped separately (Job.maxOutput).
    static let jobCapture = 4 << 20

    /// Runs a remote script on one Mac, streaming its output into the job. Cancelling the job also stops
    /// the command on the Mac; a lost connection does not.
    func ssh(_ script: RemoteScript, on m: Machine, job: Job, timeout: TimeInterval? = nil,
             stdoutFile: URL? = nil) async -> CommandResult {
        await SSH.run(script, on: m, password: password(for: m), settings: sshSettings, stdoutFile: stdoutFile,
                      timeout: timeout, handle: job.handle, retry: .job, maxCapture: Self.jobCapture,
                      onOutput: OutputSink(job).callback)
    }

    @discardableResult
    func runScript(_ title: String, on targets: [Machine], section: AppSection? = nil, includeUnreachable: Bool = false,
                   timeout: TimeInterval? = nil,
                   script: @escaping (Machine) -> RemoteScript,
                   onResult: (@MainActor (Machine, CommandResult) -> Void)? = nil) -> Batch? {
        runBatch(title, on: targets, section: section, includeUnreachable: includeUnreachable) { m, job in
            let r = await self.ssh(script(m), on: m, job: job, timeout: timeout)
            onResult?(m, r)
            return r
        }
    }

    func clearFinishedBatches() {
        batches.removeAll { $0.finished }
        lastBatch = lastBatch.filter { !$0.value.finished }
        // The shown batch stays shown: it is in the history now (AUDIT ZAD-11).
    }

    // MARK: - Status

    /// Macs whose check is running: a new refresh skips them (no duplicate probes, no out-of-order results).
    private var statusInFlight = Set<UUID>()
    /// Macs that are off whose ssh port is being probed in the background.
    private var portProbes = Set<UUID>()
    /// Failed background checks in a row of Macs that are off, and when to check them again.
    private var offlineStreak: [UUID: Int] = [:]
    private var nextQuietProbe: [UUID: Date] = [:]
    private var lastQuietRefresh = Date.distantPast
    private var activationObserver: NSObjectProtocol?

    // Speed test (AppModel+Speed.swift).
    /// Macs whose connection is being measured now (a spinner in the Prędkość column).
    @Published var speedInFlight = Set<UUID>()
    /// Macs waiting for their automatic sample, and the loop that measures them one at a time.
    var speedQueue: [UUID] = []
    var speedDrain: Task<Void, Never>?
    // Checks before collecting work (CollectPreflight); the app's tests replace them.
    var portProbe: @Sendable (Machine, SSHSettings) async -> Bool? = { await SSH.portAnswers($0, settings: $1) }
    var diskSpace = DiskSpace.live
    /// The status script on one Mac (`checkStatus`).
    var statusProbe: @Sendable (Machine, String?, SSHSettings, TimeInterval) async -> CommandResult = { m, password, settings, timeout in
        await SSH.run(Scripts.status(), on: m, password: password, settings: settings, timeout: timeout)
    }
    lazy var folderSizes: @MainActor (_ sources: @escaping @Sendable (UUID) -> [LessonSource], _ hosts: [Machine], _ asRoot: Bool, _ projectFilesOnly: Bool,
                                      _ handle: ProcessHandle) async -> [UUID: Int64] = { [unowned self] sources, hosts, asRoot, projectFilesOnly, handle in
        await CollectSpace.measure(sources, on: hosts.map { ($0, self.password(for: $0)) }, asRoot: asRoot,
                                   options: CollectOptions(projectFilesOnly: projectFilesOnly), settings: self.sshSettings, handle: handle)
    }
    /// Replaces the measurement in the app's tests.
    var speedRunnerOverride: ((Machine, Int, Bool, ProcessHandle?) async -> SpeedTestOutcome)?
    /// A status check is running: the automatic speed test waits for the round to end.
    var statusChecksRunning: Bool { !statusInFlight.isEmpty }

    /// `quietly` is the background refresh: it pauses while no window can be seen, and a Mac that is off gets
    /// a full check less and less often (up to every 10 min); in between only its ssh port is probed (a TCP
    /// connect, no login), so a Mac that was switched on shows up in the next background round. An explicit
    /// refresh always checks every target.
    func refreshStatus(_ targets: [Machine]? = nil, quietly: Bool = false) {
        let now = Date()
        if quietly {
            // Every window runs its own refresh loop; one background round per minute is enough.
            guard isWindowVisible, now.timeIntervalSince(lastQuietRefresh) >= 60 else { return }
            lastQuietRefresh = now
        }
        let list = (targets ?? machines).filter {
            !statusInFlight.contains($0.id) && !(quietly && portProbes.contains($0.id))
        }
        guard !list.isEmpty else { return }
        let probeFirst = Set(list.filter { quietly && (nextQuietProbe[$0.id] ?? .distantPast) > now }.map(\.id))
        statusInFlight.formUnion(list.map(\.id).filter { !probeFirst.contains($0) })
        portProbes.formUnion(probeFirst)
        for m in list where !probeFirst.contains(m.id) && (!quietly || statuses[m.id] == nil) {
            var st = statuses[m.id] ?? HostStatus()
            st.reachability = .checking
            statuses[m.id] = st
        }
        let ss = sshSettings
        let timeout = OperationTimeout.status(connectTimeout: settings.connectTimeout)
        let jobs = list.map { ($0, password(for: $0)) }
        Task {
            defer { offerTrustForNewHosts() }
            await withTaskGroup(of: Void.self) { group in
                var active = 0
                for (m, pw) in jobs {
                    if active >= 16 {
                        await group.next()
                        active -= 1
                    }
                    group.addTask {
                        if probeFirst.contains(m.id) {
                            // nil: the probe cannot tell (ProxyJump, nc failed) – check fully (AUDIT DOD-10).
                            let answers = await SSH.portAnswers(m, settings: ss) != false
                            guard await self.finishPortProbe(m, answered: answers) else { return }
                        }
                        let r = await SSH.run(Scripts.status(), on: m, password: pw, settings: ss, timeout: timeout)
                        await self.applyStatus(m, r)
                    }
                    active += 1
                }
            }
        }
    }

    /// The full status of `targets` as it is now, whatever other check is running: for a decision that must not rest on
    /// what was known before. The answers are kept like those of any other check.
    func checkStatus(_ targets: [Machine]) async -> [UUID: CommandResult] {
        let ss = sshSettings, probe = statusProbe
        let timeout = OperationTimeout.status(connectTimeout: settings.connectTimeout)
        let jobs = targets.map { ($0, password(for: $0)) }
        let answers = await withTaskGroup(of: (UUID, CommandResult).self) { group in
            var out: [UUID: CommandResult] = [:]
            for (i, (m, pw)) in jobs.enumerated() {
                if i >= 16, let (id, r) = await group.next() { out[id] = r }
                group.addTask { (m.id, await probe(m, pw, ss, timeout)) }
            }
            for await (id, r) in group { out[id] = r }
            return out
        }
        for m in targets { if let r = answers[m.id] { applyStatus(m, r) } }
        return answers
    }

    /// Returns whether to run the full check now (the port answered and no other check has started meanwhile).
    private func finishPortProbe(_ m: Machine, answered: Bool) -> Bool {
        portProbes.remove(m.id)
        guard answered, !statusInFlight.contains(m.id) else { return false }
        statusInFlight.insert(m.id)
        return true
    }

    /// After a status check: Macs that have just been refused because their key was never trusted (first contact
    /// at start, a Mac added to the list) are offered in HostTrustSheet – once, and not again after "Nie teraz"
    /// in this session. A changed key is never offered by itself: it needs a deliberate look in
    /// Konfiguracja › Przygotowanie iMaców.
    private func offerTrustForNewHosts() {
        let candidates = machines.filter { newlyUntrustedHosts.contains($0.id) && !hostTrustPostponed.contains($0.id) }
        newlyUntrustedHosts = []
        guard !candidates.isEmpty else { return }
        reviewHostKeys(candidates, automatic: true)
    }

    private func applyStatus(_ m: Machine, _ r: CommandResult) {
        statusInFlight.remove(m.id)
        if !r.started, HostTrust.refusal(r) == .unknown {
            if untrustedHosts.insert(m.id).inserted { newlyUntrustedHosts.insert(m.id) }
        } else {
            untrustedHosts.remove(m.id)
        }
        var st = HostStatus()
        st.updatedAt = Date()
        st.speed = statuses[m.id]?.speed
        if r.succeeded {
            st.reachability = .online
            st.info = Parsers.keyValues(r.stdoutText)
            if let mac = st.mac, let i = machines.firstIndex(where: { $0.id == m.id }), machines[i].macAddress.isEmpty {
                machines[i].macAddress = mac
            }
            offlineStreak[m.id] = nil
            nextQuietProbe[m.id] = nil
        } else {
            let (reach, message) = SSH.diagnose(r)
            st.reachability = reach == .online ? .error : reach
            st.message = message
            st.info = statuses[m.id]?.info ?? [:]
            if reach == .offline {
                Self.forgetStudents(in: &st)
                // Full background checks after 2, 4, 8 and then every 10 min (minus slack for the 2 min timer).
                let n = (offlineStreak[m.id] ?? 0) + 1
                offlineStreak[m.id] = n
                let delay = min(120 * pow(2, Double(min(n, 4) - 1)), 600) - 30
                nextQuietProbe[m.id] = Date().addingTimeInterval(delay)
            }
        }
        statuses[m.id] = st
        if r.succeeded { queueAutoSpeedTest(m) }
    }

    private var isWindowVisible: Bool {
        NSApp.isActive || NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
    }

    /// Catches up on the background refresh that was skipped while the app was hidden; Macs that were off
    /// get a full check again (they may have been switched on in the meantime).
    private func observeAppActivation() {
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncWithOtherPrograms()
                ClassroomModel.shared.reloadOutstanding()
                guard let self, Date().timeIntervalSince(self.lastQuietRefresh) > 120 else { return }
                self.nextQuietProbe = [:]
                self.refreshStatus(quietly: true)
            }
        }
    }

    // MARK: - Shared SSH connections

    /// Settings and Mac entries as they were before the latest edits. Every keystroke in a settings field
    /// changes the model, so the shared connections opened with them are retired once editing pauses.
    private var sshSettingsBeforeEdit: SSHSettings?
    private var machinesBeforeEdit: [UUID: Machine] = [:]
    private var retireConnectionsTask: Task<Void, Never>?

    /// A shared connection keeps the key, options and address it was opened with; retire it when they change.
    private func closeStaleConnections(oldSettings: AppSettings) {
        if sshSettingsBeforeEdit == nil { sshSettingsBeforeEdit = SSHSettings(oldSettings, askpassPath: askpassPath) }
        scheduleStaleConnectionClose()
    }

    private func closeStaleConnections(oldMachines: [Machine]) {
        let current = Dictionary(machines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for old in oldMachines where machinesBeforeEdit[old.id] == nil {
            let now = current[old.id]
            if now?.destination != old.destination || now?.port != old.port {
                machinesBeforeEdit[old.id] = old
                changed = true
            }
        }
        if changed { scheduleStaleConnectionClose() }
    }

    private func scheduleStaleConnectionClose() {
        retireConnectionsTask?.cancel()
        retireConnectionsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.closeStaleConnectionsNow()
        }
    }

    private func closeStaleConnectionsNow() {
        let new = sshSettings
        let old = sshSettingsBeforeEdit ?? new
        let current = Dictionary(machines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var hosts = machinesBeforeEdit.values.filter { before in
            let now = current[before.id]
            return now?.destination != before.destination || now?.port != before.port
        }
        if old.identityFile != new.identityFile || old.extraOptions != new.extraOptions
            || old.reuseConnections != new.reuseConnections {
            hosts += machines
        }
        sshSettingsBeforeEdit = nil
        machinesBeforeEdit = [:]
        guard !hosts.isEmpty else { return }
        Task.detached { await SSH.closeMasters(hosts, settings: old) }
    }

    // MARK: - Commands

    func runCommand(_ text: String, asRoot: Bool, on targets: [Machine]) {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let title = "\(asRoot ? "[root] " : "")\(firstLine.prefix(60))"
        runScript(title, on: targets) { _ in RemoteScript(text, asRoot: asRoot) }
    }

    /// cmcr-go: interactive ssh session in Terminal.app. Every host field in the script is quoted
    /// (`SSH.terminalScript`): an address from an imported list must never run as shell code.
    func openTerminal(_ m: Machine) {
        let script = SSH.terminalScript(for: m, settings: sshSettings)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(SSH.terminalFileName(for: m))
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            chmod(url.path, 0o755)
            NSWorkspace.shared.open(url)
            ConfigStore.log("Sesja SSH (Terminal) → \(m.name)")
        } catch {
            reportFailure("Nie udało się otworzyć sesji SSH w Terminalu", error)
        }
    }

    /// Opens the built-in Screen Sharing app (VNC) – full remote view/control, if enabled on the Mac – through an
    /// ssh tunnel with the strict host key check (`SSH.screenSharingTunnel`): a device answering to the Mac's
    /// `.local` name never gets the administrator's name or password.
    func openScreenSharing(_ m: Machine) {
        let host = current(m)
        if let message = SSH.refusalMessage(for: host) {
            notice = AppNotice(title: "Nie można połączyć z \(host.name)", message: message)
            return
        }
        showToast(ActionToast(message: "Łączenie z \(host.name) przez szyfrowany tunel SSH…", icon: "lock.shield"))
        let ss = sshSettings, pw = password(for: host)
        Task {
            switch await SSH.screenSharingTunnel(to: host, password: pw, settings: ss) {
            case .success(let port):
                if let url = SSH.screenSharingURL(user: host.user, localPort: port) { NSWorkspace.shared.open(url) }
                ConfigStore.log("Udostępnianie ekranu (VNC, tunel SSH) → \(host.name)")
            case .failure(let r):
                notice = AppNotice(title: "Nie można połączyć z \(host.name)",
                                   message: SSH.diagnose(r).1 + " Udostępnianie ekranu łączy się tylko przez SSH, "
                                       + "więc działa wyłącznie z komputerami o zaufanym kluczu.")
            }
        }
    }

    // MARK: - Files

    func ownerString(_ choice: OwnerChoice, custom: String) -> String {
        switch choice {
        case .keep: return ""
        case .student: return settings.studentUser
        case .console: return "{console}"
        case .admin: return "root:admin"
        case .custom: return custom
        }
    }

    func pushFiles(_ items: [URL], destination: String, owner: String, mode: String, asRoot: Bool,
                   on targets: [Machine]) {
        guard !targets.isEmpty, !items.isEmpty else { return }
        let dest = settings.resolve(destination)
        let payload = SharedPayload(items)
        runBatch("Wysyłanie \(items.count) el. → \(dest)", on: targets, doneTitle: "Wysłano pliki", operation: { m, job in
            await payload.use(handle: job.handle, onPacking: job.transferHandler) { url in
                await Operations.push(payload: url, to: m, destination: dest, owner: owner, mode: mode,
                                      asRoot: asRoot, password: self.password(for: m),
                                      settings: self.sshSettings, handle: job.handle,
                                      onOutput: OutputSink(job).callback, onProgress: job.transferHandler)
            }
        }, completion: { _ in payload.discard() })
    }

    /// cmcr-push convention: `<local>/all/*` and `<local>/<host>/*` → shared folder on each host.
    func pushConvention(on targets: [Machine], includeAll: Bool) {
        let base = settings.localFolder
        let dest = settings.studentFolder
        let owner = settings.studentUser
        runBatch("cmcr-push → \(dest)", on: targets) { m, job in
            let items = Operations.conventionItems(base: base, host: m, includeAll: includeAll)
            if items.isEmpty {
                job.note("Brak plików w \(base)/all ani \(base)/\(m.folderKey) – nic do wysłania.")
                return CommandResult(exitCode: 0)
            }
            job.note("Elementy: \(items.map(\.lastPathComponent).joined(separator: ", "))")
            switch await Payload.make(items, handle: job.handle, onProgress: job.transferHandler) {
            case .failure(let e):
                return .failure(e.localizedDescription)
            case .success(let payload):
                defer { try? FileManager.default.removeItem(at: payload) }
                return await Operations.push(payload: payload, to: m, destination: dest, owner: owner, mode: "777",
                                             asRoot: true, password: self.password(for: m),
                                             settings: self.sshSettings, handle: job.handle,
                                             onOutput: OutputSink(job).callback, onProgress: job.transferHandler)
            }
        }
    }

    /// cmcr-pull: remote folder → `<local>/<host>`.
    func pullFiles(source: String, localBase: String, asRoot: Bool, on targets: [Machine]) {
        let src = settings.resolve(source)
        let base = URL(fileURLWithPath: expandTilde(localBase), isDirectory: true)
        let options = CollectOptions(compress: files.prefs.compressTransfers)
        runBatch("Pobieranie \(src) → \(localBase)", on: targets, doneTitle: "Pobrano pliki") { m, job in
            let r = await Operations.pull(source: src, from: m, into: base.appendingPathComponent(m.folderKey),
                                          asRoot: asRoot, options: options, password: self.password(for: m),
                                          settings: self.sshSettings, handle: job.handle,
                                          onOutput: OutputSink(job).callback,
                                          onProgress: CollectProgressBoard.reporter(for: job.id))
            CollectProgressBoard.clear(job.id)
            return r
        }
    }

    func prepareLocalFolders() {
        do {
            let url = try Operations.prepareLocalFolders(base: settings.localFolder, hosts: machines)
            NSWorkspace.shared.open(url)
        } catch {
            reportFailure("Nie udało się przygotować folderów all i komputerów", error,
                          hint: "Sprawdź folder na tym Macu w Konfiguracji › Ustawienia.")
        }
    }

    func openLocalFolder(_ path: String) {
        let url = URL(fileURLWithPath: expandTilde(path), isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    // MARK: - Applications

    func refreshRunningApps(_ targets: [Machine]) {
        let ss = sshSettings
        let jobs = targets.map { ($0, password(for: $0)) }
        runningAppsLoading.formUnion(targets.map(\.id))
        Task {
            await withTaskGroup(of: Void.self) { group in
                for (m, pw) in jobs {
                    group.addTask {
                        let r = await SSH.run(Scripts.runningApps(), on: m, password: pw, settings: ss,
                                              timeout: OperationTimeout.list)
                        await MainActor.run {
                            self.runningAppsLoading.remove(m.id)
                            if r.succeeded {
                                let parsed = Parsers.runningApps(r.stdoutText)
                                self.runningApps[m.id] = HostApps(user: parsed.user, apps: parsed.apps)
                            } else {
                                self.runningApps[m.id] = HostApps(error: SSH.diagnose(r).1)
                            }
                        }
                    }
                }
            }
        }
    }

    func refreshInstalledApps(_ targets: [Machine]) {
        let ss = sshSettings
        let script = Scripts.appInventory(studentUser: settings.studentUser, receipts: installedAppsWithPackages)
        let jobs = targets.map { ($0, password(for: $0)) }
        installedAppsLoading.formUnion(targets.map(\.id))
        Task {
            await withTaskGroup(of: Void.self) { group in
                for (m, pw) in jobs {
                    group.addTask {
                        let r = await SSH.run(script, on: m, password: pw, settings: ss,
                                              timeout: Self.inventoryTimeout)
                        await MainActor.run {
                            self.installedAppsLoading.remove(m.id)
                            if r.succeeded {
                                self.installedApps[m.id] = AppInventory.parse(r.stdoutText)
                                self.installedAppsErrors[m.id] = nil
                            } else {
                                self.installedAppsErrors[m.id] = SSH.diagnose(r).1
                            }
                        }
                    }
                }
            }
        }
    }

    func launchApp(_ name: String, arguments: String = "", on targets: [Machine]) {
        runScript("Uruchom: \(name)", on: targets, script: { _ in Scripts.launchApp(name, arguments: arguments) }) { m, _ in
            self.scheduleAppsRefresh(m)
        }
    }

    func quitApp(_ name: String, force: Bool, on targets: [Machine]) {
        runScript("\(force ? "Wymuś zamknięcie" : "Zamknij"): \(name)", on: targets,
                  script: { _ in Scripts.quitApp(name, force: force) }) { m, _ in
            self.scheduleAppsRefresh(m)
        }
    }

    func kill(_ app: RunningApp, on m: Machine, force: Bool) {
        runScript("\(force ? "Wymuś zamknięcie" : "Zamknij"): \(app.name) (PID \(app.pid))", on: [m],
                  script: { _ in force ? Scripts.killProcess(app.pid, force: true, bundlePath: app.bundlePath) : Scripts.quitApp(app.bundlePath, force: false) }) { m, _ in
            self.scheduleAppsRefresh(m)
        }
    }

    func openURL(_ url: String, on targets: [Machine]) {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)        // AUDIT APL-12
        runScript("Otwórz: \(url)", on: targets) { _ in Scripts.openURL(url) }
    }

    // Uninstalling: AppModel+Uninstall.swift.

    private func scheduleAppsRefresh(_ m: Machine) {
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self.refreshRunningApps([m])
        }
    }

    // MARK: - Installing

    func installPackages(_ items: [URL], on targets: [Machine]) {
        guard !targets.isEmpty else { return }
        let payload = SharedPayload(items)
        let allowUnsigned = installAllowUnsigned
        runBatch("Instalacja: \(items.map(\.lastPathComponent).joined(separator: ", "))", on: targets,
                 doneTitle: "Zakończono instalację", operation: { m, job in
            await payload.use(handle: job.handle, onPacking: job.transferHandler) { url in
                await Operations.install(payload: url, on: m, allowUnsigned: allowUnsigned, password: self.password(for: m),
                                         settings: self.sshSettings, handle: job.handle,
                                         onOutput: OutputSink(job).callback, onProgress: job.transferHandler)
            }
        }, completion: { _ in payload.discard() })
    }

    // MARK: - Updates

    func checkUpdates(_ targets: [Machine]) {
        runScript("Sprawdzanie aktualizacji macOS", on: targets, timeout: OperationTimeout.updateList,
                  script: { _ in Scripts.listUpdates() }) { m, r in
            // A cancelled check keeps the previous answer; a failed one replaces it, so an old "up to date" never
            // stays on screen after softwareupdate could not reach Apple's server.
            if !r.cancelled {
                self.updates[m.id] = UpdateInfo(check: Parsers.softwareUpdateCheck(r), raw: r.stdoutText)
            }
        }
    }

    // MARK: - Power & session

    func power(_ action: PowerAction, on targets: [Machine]) {
        runScript(action.label, on: targets) { _ in Scripts.power(action) }
    }

    func wake(_ targets: [Machine]) {
        ClassroomModel.shared.wake(self, targets)
    }

    // MARK: - Setup

    func distributeKey(_ targets: [Machine]) {
        guard let key = SSHKeys.currentPrivateKey(settings: settings) else {
            notice = AppNotice(title: "Brak klucza logowania",
                               message: "Utwórz klucz w Konfiguracji › Dostęp i hasła albo wybierz istniejący w Ustawieniach › Połączenie.")
            return
        }
        guard let pub = SSHKeys.publicKey(for: key) else {
            notice = AppNotice(title: "Brak klucza publicznego",
                               message: "Obok klucza \(key.path) nie ma pliku \(key.lastPathComponent).pub, więc nie ma czego rozesłać. "
                                   + "Odtworzysz go w Terminalu: ssh-keygen -y -f \(key.path) > \(key.path).pub")
            return
        }
        runScript("Dystrybucja klucza SSH (\(key.lastPathComponent).pub)", on: targets, includeUnreachable: true,
                  script: { _ in Scripts.distributeKey(pub) },
                  onResult: { [weak self] m, r in self?.recheckAfterLogin(m, r) })
    }

    // MARK: - Host keys (first contact, reinstalled Macs)

    /// Fetches the key each Mac presents (no login, no password) and asks the user to trust it in
    /// HostTrustSheet, with its fingerprint and – for a changed key – the one trusted before.
    /// `automatic`: offered after a status check found Macs that were never trusted.
    func reviewHostKeys(_ targets: [Machine], automatic: Bool = false) {
        guard !targets.isEmpty else { return }
        if let open = hostTrustReview {
            // One sheet at a time: add the Macs to the one already shown.
            let known = Set(open.entries.map(\.machine.id))
            let added = targets.filter { !known.contains($0.id) }
            guard !added.isEmpty else { return }
            open.entries += added.map { HostTrustReview.Entry(machine: $0) }
            scanHostKeys(added, into: open)
            return
        }
        let review = HostTrustReview(machines: targets, automatic: automatic)
        hostTrustReview = review
        scanHostKeys(targets, into: review)
    }

    private func scanHostKeys(_ targets: [Machine], into review: HostTrustReview) {
        let ss = sshSettings
        Task {
            await withTaskGroup(of: Void.self) { group in
                var active = 0
                for m in targets {
                    if active >= 8 {
                        await group.next()
                        active -= 1
                    }
                    group.addTask {
                        let scan = await HostTrust.scan(m, settings: ss)
                        await MainActor.run { review.setScan(scan) }
                    }
                    active += 1
                }
            }
        }
    }

    /// Trusts the keys the user confirmed in `review` (exactly the scanned ones), then checks those Macs again.
    /// The sheet closes when every key was saved; otherwise it stays open with the reason next to the Mac.
    func trustHostKeys(in review: HostTrustReview) async {
        let scans = review.chosenScans
        guard !scans.isEmpty, !review.saving else { return }
        review.saving = true
        defer { review.saving = false }
        let ss = sshSettings
        var trusted: [Machine] = []
        // One after another: every trust rewrites the same known_hosts file.
        for scan in scans {
            let r = await HostTrust.trust(scan, settings: ss)
            if r.succeeded {
                trusted.append(scan.host)
                review.markTrusted(scan.host.id)
            } else {
                review.setError(scan.host.id, r.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        hostTrustPostponed.subtract(trusted.map(\.id))
        if !trusted.isEmpty {
            showToast(ActionToast(message: "Zaufano kluczom: \(trusted.map(\.name).joined(separator: ", "))",
                                  icon: "checkmark.shield.fill"))
            refreshStatus(trusted)
        }
        if trusted.count == scans.count, hostTrustReview === review { hostTrustReview = nil }
    }

    /// "Nie teraz": the automatic question is not repeated for these Macs until the app restarts.
    func postponeHostTrust(_ review: HostTrustReview) {
        if review.automatic { hostTrustPostponed.formUnion(review.entries.map(\.machine.id)) }
    }

    /// Removes the Macs' trusted keys (cmcrctl __forget-host-key does the same); connections are then refused
    /// until a key is trusted again. Kept for scripted checks; the app offers `reviewHostKeys` instead.
    func forgetHostKeys(_ targets: [Machine]) {
        runBatch("Zapomnij klucz komputera (known_hosts)", on: targets, includeUnreachable: true) { m, job in
            let r = await SSHKeys.forgetHostKey(m, settings: self.sshSettings)
            job.append(r.stdoutText + r.stderrText)
            return r
        }
    }
}
