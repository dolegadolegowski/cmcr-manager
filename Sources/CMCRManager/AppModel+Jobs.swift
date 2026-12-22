import AppKit
import CMCRCore
import SwiftUI
import UserNotifications

/// Short message shown at the bottom of the window right after an action starts and when it ends.
struct ActionToast: Identifiable, Equatable {
    enum Kind { case info, success, failure }

    let id = UUID()
    let message: String
    var icon = "play.circle.fill"
    var batchID: UUID?
    var kind = Kind.info
    /// The selection before an action changed it: offered as „Przywróć poprzednie zaznaczenie”.
    var previousSelection: Set<UUID>?

    /// Long enough to read the message and reach the button.
    var seconds: Double { previousSelection == nil ? 4.5 : 12 }
}

extension Job.State {
    /// Name stored in the job history.
    var historyName: String {
        switch self {
        case .queued: return "queued"
        case .running: return "running"
        case .succeeded: return "succeeded"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        case .skipped: return "skipped"
        }
    }

    var label: String {
        switch self {
        case .queued: return "W kolejce"
        case .running: return "W toku"
        case .succeeded: return "Gotowe"
        case .failed: return "Błąd"
        case .cancelled: return "Przerwano"
        case .skipped: return "Pominięto"
        }
    }
}

/// What the operator confirmed before a batch started (see `ConfirmSheet`); a retry of such a batch asks again.
struct BatchConfirmation {
    let button: String
    let destructive: Bool
}

extension Job {
    /// The whole saved output: once the job is archived, `output` keeps only its tail in memory.
    var fullOutput: String {
        logURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? output
    }

    /// Equal for jobs with the same (whitespace-trimmed) output, also after their logs were cut to the tail.
    var outputComparisonKey: String {
        trimmedOutputDigest.map { "sha256:" + $0 } ?? output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension Batch {
    /// The operator chose to leave out Macs with a logged-in user.
    var skippedLoggedIn: Bool { jobs.contains { $0.skipReason == .loggedInUser } }
}

extension AppModel {
    static weak var shared: AppModel?
    static let maxBatches = 100

    // MARK: - Targets

    /// Selected hosts an action will actually run on (unreachable ones are left out when `skipUnreachable`).
    var actionTargets: [Machine] {
        skipUnreachable ? selectedMachines.filter { !knownReachability($0).isUnreachable } : selectedMachines
    }

    func willSkip(_ m: Machine) -> Bool { skipUnreachable && knownReachability(m).isUnreachable }

    /// Reachability for skip decisions: while a host is being checked again, its last settled state counts,
    /// so an offline Mac keeps being skipped during a refresh instead of costing a connect timeout.
    func knownReachability(_ m: Machine) -> Reachability {
        let r = status(m).reachability
        return r == .checking ? settledReachability[m.id] ?? .checking : r
    }

    func rememberSettledReachability() {
        for (id, st) in statuses where st.reachability != .checking && settledReachability[id] != st.reachability {
            settledReachability[id] = st.reachability
        }
    }

    /// An action changes the selection by itself (a state tile, „Zaznacz nieudane”, „Aplikacje…”): it is said and can
    /// be undone, because the selection decides what every later action runs on.
    func changeSelection(to ids: Set<UUID>) {
        let before = selection
        selection = ids
        guard before != ids, !before.isEmpty else { return }
        let names = selectedMachines
        let what = names.count == 1 ? names[0].name : Polish.computers(names.count)
        showToast(ActionToast(message: "Zmieniono zaznaczenie: \(what) (poprzednio \(before.count))",
                              icon: "checkmark.square", previousSelection: before))
    }

    func restoreSelection(_ ids: Set<UUID>) {
        selection = ids.intersection(machines.map(\.id))
        toast = nil
    }

    /// „Podgląd ekranu”: one Mac opens in its own window and the selection stays; several show in Podgląd ekranów,
    /// which shows the selected Macs.
    func showScreens(_ ids: Set<UUID>) {
        if ids.count == 1, let id = ids.first, let openScreenWindow {
            openScreenWindow(id)
            return
        }
        changeSelection(to: ids)
        section = .screens
    }

    func pruneSelection() {
        let ids = Set(machines.map(\.id))
        if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
        if !highlightedMachines.isSubset(of: ids) { highlightedMachines.formIntersection(ids) }
    }

    var groups: [String] { HostGroups.all(in: machines) }

    func selectGroup(_ group: String, adding: Bool = false) {
        let ids = Set(HostGroups.members(of: group, in: machines).map(\.id))
        selection = adding ? selection.union(ids) : ids
    }

    /// The Macs that are on – during a refresh by their last known state, so ⇧⌘O never empties the selection
    /// just because every Mac is being checked again (AUDIT KOM-05).
    func selectOnline() {
        selection = Set(machines.filter { knownReachability($0) == .online }.map(\.id))
    }

    func invertSelection() {
        selection = Set(machines.map(\.id)).subtracting(selection)
    }

    /// Files dropped on a host in the list: prepare them for sending in Pliki with that host as the target.
    @discardableResult
    func dropFiles(_ urls: [URL], on m: Machine) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return false }
        for url in files where !pushItems.contains(url) { pushItems.append(url) }
        let before = selection
        if !selection.contains(m.id) { selection = [m.id] }
        section = .files
        let target = selection.count == 1 ? m.name : Polish.computers(selection.count)
        showToast(ActionToast(message: "Dodano \(Polish.files(files.count)) do wysłania (cel: \(target)) – sprawdź folder docelowy i wyślij.",
                        icon: "tray.and.arrow.up", previousSelection: before.isEmpty || before == selection ? nil : before))
        return true
    }

    /// Runs `action` (which starts batches synchronously) with `ids` turned into skipped jobs; the batches
    /// remember `confirmation`, so that repeating them asks again.
    /// Nested calls (a lesson phase started inside the confirmed action) restore the outer values afterwards.
    func perform(skipping ids: Set<UUID>, reason: Job.SkipReason, confirmation: BatchConfirmation? = nil,
                 _ action: () -> Void) {
        let outer = (pendingSkip, pendingConfirmation)
        pendingSkip = ids.isEmpty ? nil : (ids, reason)
        pendingConfirmation = confirmation
        defer { (pendingSkip, pendingConfirmation) = outer }
        action()
    }

    /// Repeats `batch` on `hosts`. A batch that had to be confirmed (restart, log out, wipe a folder…) is
    /// confirmed again with the hosts and their logged-in users listed, never re-run straight away.
    func retry(_ batch: Batch, on requested: [Machine]) {
        // The batch kept the Macs as they were when it started; a repeat uses the host list as it is now (a fixed
        // address, port or own password) and leaves out Macs removed from the list meanwhile.
        let hosts = requested.compactMap { machine($0.id) }
        let removed = requested.count - hosts.count
        if removed > 0 {
            let participle = Polish.plural(removed, "usunięty", "usunięte", "usuniętych")
            showToast(ActionToast(message: "Pominięto \(Polish.computers(removed)) \(participle) z listy komputerów.",
                                  icon: "exclamationmark.triangle.fill"))
        }
        guard let rerun = batch.rerun, !hosts.isEmpty else { return }
        guard let confirmation = batch.confirmation else {
            rerun(hosts)
            return
        }
        retryConfirmation = ConfirmRequest(
            title: "Powtórzyć „\(batch.title)”?",
            message: (confirmation.destructive
                ? "Ta operacja wymagała potwierdzenia – może przerwać pracę zalogowanych uczniów lub usunąć dane. "
                : "Ta operacja wymagała potwierdzenia. ")
                + "Zostanie wykonana ponownie \(Polish.onComputers(hosts.count)).",
            button: confirmation.button, destructive: confirmation.destructive, targets: hosts,
            skipLoggedIn: batch.skippedLoggedIn) {
            rerun(hosts)
        }
    }

    // MARK: - Status re-checks

    /// After a password change, hosts that failed to log in (or were never checked) are checked again right away,
    /// so their state does not wait for the periodic refresh.
    func recheckAfterCredentialChange(_ hosts: [Machine]) {
        let stale = hosts.filter { [.unknown, .authFailed, .error].contains(status($0).reachability) }
        if !stale.isEmpty { refreshStatus(stale) }
    }

    /// A remote command just logged in to a host the status still shows as not online: refresh that host.
    func recheckAfterLogin(_ m: Machine, _ r: CommandResult) {
        if r.succeeded, ![.online, .checking].contains(status(m).reachability) { refreshStatus([m]) }
    }

    /// Woken Macs need a while to boot: check them again after ~40 s and ~90 s, so that they stop being
    /// skipped as offline as soon as they answer.
    func recheckWhileWaking(_ hosts: [Machine]) {
        let ids = Set(hosts.map(\.id))
        guard !ids.isEmpty else { return }
        Task { @MainActor [weak self] in
            for pause in [40, 50] as [UInt64] {
                try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
                guard let self else { return }
                let pending = self.machines.filter { ids.contains($0.id) && self.status($0).reachability != .online }
                if pending.isEmpty { return }
                self.refreshStatus(pending)
            }
        }
    }

    // MARK: - Batches

    static func retryTitle(_ title: String) -> String {
        title.hasSuffix(" (ponowienie)") ? title : title + " (ponowienie)"
    }

    /// Keeps memory bounded: the oldest finished batches go first (their logs stay in the history).
    func trimBatches() {
        guard batches.count > Self.maxBatches else { return }
        var excess = batches.count - Self.maxBatches
        var i = batches.count - 1
        while excess > 0 && i >= 0 {
            if batches[i].finished {
                batches.remove(at: i)
                excess -= 1
            }
            i -= 1
        }
        let kept = Set(batches.map(\.id))
        lastBatch = lastBatch.filter { kept.contains($0.value.id) }
    }

    func batch(_ id: UUID?) -> Batch? { id.flatMap { id in batches.first { $0.id == id } } }

    func showJobs(_ batchID: UUID?) {
        focusedBatchID = batchID
        section = .jobs
    }

    /// Selects the hosts where the batch did not succeed.
    func selectProblems(of batch: Batch) {
        let ids = Set(batch.problemMachines.map(\.id)).intersection(machines.map(\.id))
        if !ids.isEmpty { changeSelection(to: ids) }
    }

    func showToast(_ toast: ActionToast) {
        self.toast = toast
        speak(toast.message, false)
        toastTask?.cancel()
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(toast.seconds * 1_000_000_000))
            if !Task.isCancelled, self.toast?.id == toast.id { self.toast = nil }
        }
    }

    func announce(_ batch: Batch) {
        let started = batch.jobs.count - batch.skipped
        if started == 0 {
            showToast(ActionToast(message: "Nie uruchomiono „\(batch.title)” – zaznaczone komputery są niedostępne",
                            icon: "exclamationmark.triangle.fill", batchID: batch.id))
            return
        }
        var message = "Uruchomiono „\(batch.title)” \(Polish.onComputers(started))"
        if batch.skipped > 0 { message += " · pominięto \(batch.skipped)" }
        showToast(ActionToast(message: message, batchID: batch.id))
    }

    /// Writes the job to the persistent history; the in-memory log is trimmed once the full one is on disk.
    func archive(_ job: Job, in batch: Batch) {
        let output = job.output
        let record = JobRecord(
            id: job.id, batchID: batch.id, title: batch.title, section: batch.section?.rawValue,
            operatorName: JobHistory.operatorName, hostID: job.machine.id, host: job.machine.name,
            address: job.machine.address, state: job.state.historyName, exitCode: job.exitCode,
            batchStartedAt: batch.createdAt, startedAt: job.startedAt, finishedAt: job.finishedAt ?? Date(),
            summary: job.summary,
            outputFile: output.isEmpty ? nil : JobHistory.outputPath(batchID: batch.id, batchStartedAt: batch.createdAt,
                                                                     host: job.machine.name, jobID: job.id),
            outputBytes: output.utf8.count)
        JobHistory.record(record, output: output.isEmpty ? nil : output) { url in
            guard let url else { return }
            DispatchQueue.main.async {
                job.logURL = url
                job.trimAfterArchive()
            }
        }
    }

    // MARK: - Running jobs: sleep, Dock badge

    func runningJobsChanged(from old: Int) {
        if hasRunningWork, sleepActivity == nil {
            // An idle-sleeping admin Mac would drop every ssh connection and leave installs half done (or never
            // run the rest of a lesson after its countdown).
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "CMCR Manager: trwają zadania na iMacach")
        } else if !hasRunningWork, let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
        NSApp?.dockTile.badgeLabel = runningJobCount > 0 ? "\(runningJobCount)" : nil
    }
}

// MARK: - Persistence of small UI choices

enum TargetUIState {
    /// Isolated runs (CMCR_CONFIG_DIR, tests, UI snapshots) never read or write the user's preferences.
    private static var defaults: UserDefaults? {
        ProcessInfo.processInfo.environment["CMCR_CONFIG_DIR"] == nil ? .standard : nil
    }

    static var selection: Set<UUID> {
        get { Set((defaults?.stringArray(forKey: "selectedHosts") ?? []).compactMap(UUID.init(uuidString:))) }
        set { defaults?.set(newValue.map(\.uuidString).sorted(), forKey: "selectedHosts") }
    }

    static var skipUnreachable: Bool {
        get { defaults?.object(forKey: "skipUnreachable") as? Bool ?? true }
        set { defaults?.set(newValue, forKey: "skipUnreachable") }
    }
}

// MARK: - Payload shared by a batch and its retries

/// Archive of local files used by every job of a batch and of its retries: packed on first use, packed again
/// when a retry needs it after cleanup, and deleted once its batch finished and no job uses it.
final class SharedPayload: @unchecked Sendable {
    /// Jobs that wait for the archive and want to show the packing („Pakowanie… 1,2 GB”); one tar serves them all.
    private final class PackingListeners: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [UUID: TransferHandler] = [:]
        func add(_ h: @escaping TransferHandler) -> UUID {
            let id = UUID()
            lock.withLock { handlers[id] = h }
            return id
        }
        func remove(_ id: UUID) { lock.withLock { _ = handlers.removeValue(forKey: id) } }
        func send(_ p: TransferProgress) { lock.withLock { Array(handlers.values) }.forEach { $0(p) } }
    }

    private actor Store {
        let items: [URL]
        let packing: PackingListeners
        var file: URL?
        var building: Task<Result<URL, PayloadFailure>, Never>?
        /// Stops tar once every job waiting for the archive was interrupted (AUDIT WSP-04).
        var buildHandle = ProcessHandle()
        /// Jobs waiting for the archive being packed, with their handles (nil: cannot be interrupted).
        var waiters: [UUID: ProcessHandle?] = [:]
        var users = 0
        var discardWhenIdle = false

        init(_ items: [URL], packing: PackingListeners) {
            self.items = items
            self.packing = packing
        }

        func acquire(_ handle: ProcessHandle?) async -> Result<URL, PayloadFailure> {
            users += 1
            discardWhenIdle = false
            if let file, FileManager.default.fileExists(atPath: file.path) { return .success(file) }
            let id = UUID()
            waiters[id] = handle
            defer { waiters[id] = nil }
            if let building { return await building.value }
            let items = self.items
            if buildHandle.isCancelled { buildHandle = ProcessHandle() }
            let packing = buildHandle
            let listeners = self.packing
            let task = Task { () -> Result<URL, PayloadFailure> in
                switch await Payload.make(items, handle: packing, onProgress: { listeners.send($0) }) {
                case .success(let url): return .success(url)
                case .failure(let error): return .failure(PayloadFailure(message: error.localizedDescription))
                }
            }
            building = task
            let result = await task.value
            building = nil
            if case .success(let url) = result { file = url }
            return result
        }

        /// A job was interrupted: when every job still waiting for the archive is, packing stops.
        func waiterCancelled() {
            guard building != nil, !waiters.isEmpty, waiters.values.allSatisfy({ $0?.isCancelled == true }) else { return }
            buildHandle.cancel()
        }

        func release() {
            users = max(0, users - 1)
            if users == 0 && discardWhenIdle { removeFile() }
        }

        func discard() {
            discardWhenIdle = true
            if users == 0 { removeFile() }
        }

        private func removeFile() {
            if let file { try? FileManager.default.removeItem(at: file) }
            file = nil
            discardWhenIdle = false
        }
    }

    struct PayloadFailure: Error { let message: String }

    private let store: Store
    private let packing = PackingListeners()

    init(_ items: [URL]) { store = Store(items, packing: packing) }

    /// The archive for one job; an interrupted job does not wait for the packing to finish. `onPacking` follows
    /// the packing while this job waits for it.
    @MainActor
    private func acquire(for handle: ProcessHandle?, onPacking: TransferHandler?) async -> Result<URL, PayloadFailure> {
        let store = self.store
        let token = handle?.addCancelAction { await store.waiterCancelled() }
        let listener = onPacking.map { packing.add($0) }
        let result = await store.acquire(handle)
        if let listener { packing.remove(listener) }
        if let token { handle?.removeCancelAction(token) }
        return result
    }

    @MainActor
    func use(handle: ProcessHandle? = nil, onPacking: TransferHandler? = nil,
             _ body: @MainActor (URL) async -> CommandResult) async -> CommandResult {
        let acquired = await acquire(for: handle, onPacking: onPacking)
        if handle?.isCancelled == true {
            await store.release()
            return .cancelledResult
        }
        switch acquired {
        case .failure(let failure):
            await store.release()
            return .failure(failure.message)
        case .success(let url):
            let result = await body(url)
            await store.release()
            return result
        }
    }

    /// Like `use`, but a packing failure does not stop the job: `body` gets nil and the reason (a lesson then
    /// skips only its materials step and still wakes the Mac, opens apps and greets).
    @MainActor
    func useIfAvailable(handle: ProcessHandle? = nil, onPacking: TransferHandler? = nil,
                        _ body: @MainActor (URL?, String?) async -> CommandResult) async -> CommandResult {
        let acquired = await acquire(for: handle, onPacking: onPacking)
        if handle?.isCancelled == true {
            await store.release()
            return .cancelledResult
        }
        switch acquired {
        case .failure(let failure):
            await store.release()
            return await body(nil, failure.message)
        case .success(let url):
            let result = await body(url, nil)
            await store.release()
            return result
        }
    }

    /// `useIfAvailable` for a job of a lesson: the job shows the packing while it waits for the archive, and nothing
    /// of it once `body` runs – the steps before the upload (waking the Mac) show their own output, not a frozen
    /// „Pakowanie… 120 MB”, and so do the steps after materials that could not be packed (przegląd LAB-19).
    @MainActor
    func useIfAvailable(for job: Job, _ body: @MainActor (URL?, String?) async -> CommandResult) async -> CommandResult {
        await useIfAvailable(handle: job.handle, onPacking: job.transferHandler) { url, failure in
            job.packingEnded()
            return await body(url, failure)
        }
    }

    func discard() {
        Task { await store.discard() }
    }
}

// MARK: - Notifications

/// Notifications about batches finished while the app is in the background.
enum JobNotifier {
    /// Successes shorter than this are not notified.
    static let longEnough: TimeInterval = 30

    /// Every failure, the end of a lesson, and a success that took long; nothing the teacher stopped.
    static func shouldPost(_ batch: Batch, appIsActive: Bool) -> Bool {
        guard !appIsActive else { return false }
        switch batch.ending {
        case .stopped: return false
        case .failed: return true
        case .succeeded: return batch.endsLesson || batch.duration >= longEnough
        case .nothingRan: return batch.endsLesson
        }
    }

    static func title(for batch: Batch) -> String {
        if batch.endsLesson { return batch.failed > 0 ? "Zajęcia zakończone z błędami" : "Zajęcia zakończone" }
        return batch.failed > 0 ? "Zakończono z błędami: \(batch.title)" : "Zakończono: \(batch.title)"
    }

    private final class Router: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                    withCompletionHandler completionHandler: @escaping () -> Void) {
            let id = UUID(uuidString: response.notification.request.identifier)
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                MainActor.assumeIsolated {
                    // The main window may be closed while the app goes on with the jobs (AUDIT WSP-05).
                    if let open = AppModel.shared?.openWindowAction { MainWindow.bringToFront(open) }
                    AppModel.shared?.showJobs(id)
                }
            }
            completionHandler()
        }
    }

    private static let router = Router()

    /// Set at launch, so that clicking a notification from an earlier run is handled too.
    static func installDelegate() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().delegate = router
    }

    /// UNUserNotificationCenter needs an app bundle; the bare `swift run` executable has none.
    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    /// „Gotowe na 3 komputerach · błąd na 2 komputerach”; no „Gotowe na 0 komputerach” when nothing worked (AUDIT ZAD-08).
    static func body(for batch: Batch) -> String {
        var parts: [String] = []
        if batch.succeeded > 0 { parts.append("Gotowe \(Polish.onComputers(batch.succeeded))") }
        if batch.failed > 0 { parts.append("błąd \(Polish.onComputers(batch.failed))") }
        if batch.skipped > 0 { parts.append("pominięto: \(Polish.computers(batch.skipped))") }
        if batch.cancelled > 0 { parts.append("przerwano \(Polish.onComputers(batch.cancelled))") }
        let text = parts.joined(separator: " · ")
        return text.isEmpty ? "" : text.prefix(1).uppercased() + text.dropFirst()
    }

    static func post(_ batch: Batch) {
        guard isAvailable else { return }
        let title = title(for: batch)
        let body = body(for: batch)
        let id = batch.id.uuidString
        let center = UNUserNotificationCenter.current()
        center.delegate = router
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }
}

// MARK: - Quitting while jobs run

/// What the app asks before quitting with work in progress.
struct QuitQuestion: Equatable {
    let title: String
    let message: String
    let quitButton: String
}

extension AppModel {
    /// The question to ask before quitting; nil quits right away. An update restart was confirmed in the update
    /// sheet already ("Przerwać trwające zadania?"), so it is not asked twice – a second modal question would
    /// also outlast the installer, which waits only 60 s for the app to quit.
    func quitQuestion(quittingForUpdate: Bool) -> QuitQuestion? {
        guard hasRunningWork, !quittingForUpdate else { return nil }
        let n = runningJobCount
        if n == 0 {
            return QuitQuestion(
                title: "Trwa zakończenie zajęć",
                message: "Uczniowie zostali uprzedzeni; po odliczaniu aplikacja wykona pozostałe kroki (zamknięcie aplikacji, "
                    + "zbieranie prac, porządki, wylogowanie, uśpienie lub wyłączenie – według ustawień). Zakończenie "
                    + "aplikacji je pominie. Zamknięcie samego okna nie przerywa zajęć.",
                quitButton: "Przerwij zajęcia i zakończ")
        }
        return QuitQuestion(
            title: "\(Polish.plural(n, "Trwa", "Trwają", "Trwa")) \(Polish.jobs(n)) na iMacach",
            message: "Zakończenie aplikacji przerwie zadania i zatrzyma polecenia na iMacach – wysyłanie plików "
                + "i instalacje pozostaną niedokończone. Zamknięcie samego okna nie przerywa zadań.",
            quitButton: "Przerwij zadania i zakończ")
    }

    /// "Na iMacach trwają 3 zadania" / "Trwa zakończenie zajęć" for warnings before a restart.
    var runningWorkSummary: String {
        let n = runningJobCount
        if n == 0 { return lessonInProgress ? "Trwa zakończenie zajęć (odliczanie)" : "Nic nie jest wykonywane" }
        return "Na iMacach \(Polish.plural(n, "trwa", "trwają", "trwa")) \(Polish.jobs(n))"
    }

    /// The work running now: unfinished batches, and a lesson routine in progress as one item (its own batches,
    /// such as the steps after the countdown, belong to it). An update restart confirmed for this work asks
    /// again when anything else starts before the installer does.
    var runningWorkIDs: Set<UUID> {
        let lesson = lessonInProgress ? ClassroomModel.shared.run : nil
        let lessonBatches = Set(lesson?.batches.map(\.id) ?? [])
        var ids = Set(batches.filter { !$0.finished && !lessonBatches.contains($0.id) }.map(\.id))
        if let lesson { ids.insert(lesson.id) }
        return ids
    }

    /// Stops every batch and a lesson routine in progress (its countdown included).
    func stopAllWork() {
        ClassroomModel.shared.run?.cancel()
        batches.forEach { $0.cancel() }
    }

    /// How long quitting waits for the iMacs to stop their commands and for the history to be saved.
    nonisolated static let quitWaitLimit: TimeInterval = 15

    /// Stops all work and waits, at most `limit`, until the iMacs were told to stop their commands (the remote
    /// stop runs in the background and would die with the app), the stopped jobs are archived and the history
    /// is on disk (AUDIT ZAD-02).
    func stopAllWorkBeforeQuitting(limit: TimeInterval = AppModel.quitWaitLimit) async {
        let open = batches.filter { !$0.finished }
        stopAllWork()
        let handles = open.flatMap { $0.jobs.map(\.handle) }
        let stopping = Task.detached {
            await withTaskGroup(of: Void.self) { group in
                for h in handles { group.addTask { await h.cancellationFinished() } }
            }
        }
        let deadline = Date().addingTimeInterval(limit)
        let stopped = QuitProgress()
        Task.detached {
            await stopping.value
            stopped.markDone()
        }
        while Date() < deadline, !(stopped.isDone && open.allSatisfy(\.finished)) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        await JobHistory.waitForPendingWrites()
    }
}

/// Set once the remote stops started by quitting are done.
private final class QuitProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func markDone() { lock.withLock { done = true } }
    var isDone: Bool { lock.withLock { done } }
}

/// How the last `applicationShouldTerminate` ended – `NSApp.terminate(nil)` returns to its caller both when quitting
/// was cancelled and when it was only put off (running work is stopped first, the app then quits by itself), and the
/// update installer must tell the two apart: after a cancellation it takes its helper back, after a delay it waits.
enum TerminateOutcome: Equatable {
    case none, cancelled, deferred
    /// Set by the delegate, read by whoever called `terminate` once it returns.
    @MainActor static var last: TerminateOutcome = .none
}

/// What quitting does first (a pure decision, so it can be tested without quitting).
enum QuitPlan: Equatable {
    case quitNow
    /// Stop the work on the iMacs, then quit (the update restart: it was confirmed in the update sheet already).
    case stopWorkThenQuit
    case ask
    static func decide(updating: Bool, hasRunningWork: Bool, hasQuestion: Bool) -> QuitPlan {
        if hasQuestion { return .ask }
        return updating && hasRunningWork ? .stopWorkThenQuit : .quitNow
    }
}

extension AppDelegate {
    @MainActor @objc
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        TerminateOutcome.last = .none
        guard let model = AppModel.shared else { return .terminateNow }
        let updating = Updater.shared.isQuittingForUpdate
        let question = model.quitQuestion(quittingForUpdate: updating)
        switch QuitPlan.decide(updating: updating, hasRunningWork: model.hasRunningWork, hasQuestion: question != nil) {
        case .quitNow: return .terminateNow
        case .stopWorkThenQuit: return Self.quitAfterStopping(model)
        case .ask: break
        }
        guard let question else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question.title
        alert.informativeText = question.message
        alert.addButton(withTitle: "Nie kończ")
        let quit = alert.addButton(withTitle: question.quitButton)
        quit.hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else {
            TerminateOutcome.last = .cancelled
            return .terminateCancel
        }
        return Self.quitAfterStopping(model)
    }

    /// Quits once the iMacs were told to stop and the history is saved (at most `AppModel.quitWaitLimit`).
    @MainActor
    private static func quitAfterStopping(_ model: AppModel) -> NSApplication.TerminateReply {
        TerminateOutcome.last = .deferred
        Task { @MainActor in
            await model.stopAllWorkBeforeQuitting()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
