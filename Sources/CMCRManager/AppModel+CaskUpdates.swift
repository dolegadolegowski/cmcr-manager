import CMCRCore
import Foundation

/// Android Studio (later other Homebrew casks) checked and updated from Aktualizacje › Aktualizacje aplikacji
/// (UpdatesView, Scripts+CaskUpdates.swift). The state lives in `AppModel.caskUpdates`.
struct CaskUpdateState {
    struct Check {
        var status: CaskStatus?
        var error: String?
        var checkedAt = Date()
    }

    /// The last „Sprawdź wersję” per Mac.
    var checks: [UUID: Check] = [:]
    /// Macs the last update left out because a student had the app open, with those accounts. The app is closed there
    /// only after a separate destructive confirmation that names them („Zamknij i aktualizuj…”).
    var openOn: [UUID: [String]] = [:]

    /// The outcome of an update on one Mac.
    /// With the quit policy a Mac is listed again only when somebody the confirmation did not name had the app open
    /// (the „↷” line, przegląd LAB-22) – not when the close was tried and the app stayed.
    mutating func record(_ r: CommandResult, on id: UUID, policy: CaskRunningPolicy) {
        guard !r.cancelled else { return }
        let users = CaskUpdateText.openUsers(in: r.stdoutText)
        if r.started, !r.timedOut, r.exitCode == ScriptCode.caskAppRunning, !policy.quits || !users.isEmpty {
            openOn[id] = users
        } else {
            openOn[id] = nil
        }
        // The versions shown are stale after an update.
        if r.succeeded { checks[id] = nil }
    }

    /// The outcome of „Sprawdź wersję” on one Mac; nil when the check said nothing about `app`.
    mutating func recordCheck(_ r: CommandResult, on id: UUID, app: CaskApp) -> CaskStatus? {
        guard !r.cancelled else { return nil }
        if r.succeeded, let s = CaskStatus.parse(r.stdoutText).first(where: { $0.token == app.token }) {
            checks[id] = Check(status: s)
            return s
        }
        checks[id] = Check(error: r.succeeded ? "Brak odpowiedzi o \(app.title)." : SSH.diagnose(r).1)
        return nil
    }

    /// Macs being checked right before „Zamknij i aktualizuj…” (the button waits for the answer).
    var checkingOpen = false

    /// The quick check right before „Zamknij i aktualizuj…”: the accounts with the app open now replace the ones the
    /// skipped update remembered, and a Mac where it is closed now leaves `openOn`. Returns those accounts ([] = closed
    /// now); nil when the check failed (`openOn` stays as it was, and the app is not closed there).
    mutating func recordOpenCheck(_ r: CommandResult, on id: UUID, app: CaskApp) -> [String]? {
        guard !r.cancelled, r.succeeded, let s = CaskStatus.parse(r.stdoutText).first(where: { $0.token == app.token }) else {
            return nil
        }
        openOn[id] = s.runningUsers.isEmpty ? nil : s.runningUsers
        return s.runningUsers
    }
}

/// What „Zamknij i aktualizuj…” asks and does, from the check made right before the question (owner's rule: the
/// destructive question names the Macs and the students as they are now, like `cmcrctl cask-update --quit-running`).
/// Only the Macs where the app is open now get it closed, and there only for the accounts named (`quitUsers`); the
/// others are only updated (skipped if somebody opens it), and so is a Mac where somebody else opens it (przegląd LAB-22).
struct CaskQuitPlan {
    var quitOn: Set<UUID>
    /// The accounts named in the question per Mac in `quitOn`, as the check returned them.
    var quitUsers: [UUID: [String]]
    var title: String
    var message: String
    var button: String
    var destructive: Bool

    /// `openNow`: the accounts per checked Mac ([] = closed now); a Mac missing there could not be checked.
    init(app: CaskApp, targets: [Machine], openNow: [UUID: [String]]) {
        let open = targets.compactMap { m -> (name: String, users: [String])? in
            guard let users = openNow[m.id], !users.isEmpty else { return nil }
            return (m.name, users.map { TerminalText.escape($0) })
        }
        let others = targets.filter { (openNow[$0.id] ?? []).isEmpty }.map(\.name)
        quitUsers = openNow.filter { id, users in !users.isEmpty && targets.contains { $0.id == id } }
        quitOn = Set(quitUsers.keys)
        let onlyUpdated = "zostanie tylko zaktualizowane (komputer, na którym ktoś je otworzy, zostanie pominięty)."
        if open.isEmpty {
            let closed = targets.filter { openNow[$0.id] != nil }.map(\.name)
            let unknown = targets.filter { openNow[$0.id] == nil }.map(\.name)
            title = "Zaktualizować \(app.title)?"
            message = (closed.isEmpty ? "" : "\(app.title) nie jest już otwarte na: \(closed.joined(separator: ", ")). ")
                + (unknown.isEmpty ? "" : "Nie udało się sprawdzić: \(unknown.joined(separator: ", ")). ")
                + "Na \(others.count == 1 ? "tym komputerze" : "tych komputerach") \(app.title) " + onlyUpdated
            button = "Aktualizuj"
            destructive = false
        } else {
            title = "Zamknąć \(app.title) u uczniów i zaktualizować?"
            message = CaskUpdateText.quitConfirmation(app, hosts: open)
                + (others.isEmpty ? "" : " Na: \(others.joined(separator: ", ")) \(app.title) " + onlyUpdated)
            button = "Zamknij i aktualizuj"
            destructive = true
        }
    }

    /// What the update does on the Mac `id`: close the app for the accounts named, or only update.
    func policy(for id: UUID) -> CaskRunningPolicy {
        quitUsers[id].map { .quit(users: $0) } ?? .skip
    }
}

extension AppModel {
    /// „Sprawdź wersję”: what is installed and offered, and who has the app open. Nothing is installed (only Homebrew's
    /// own version list is refreshed).
    @discardableResult
    func checkCaskApp(_ app: CaskApp, on targets: [Machine]) -> Batch? {
        runBatch("Sprawdzanie wersji: \(app.title)", on: targets) { m, job in
            let r = await SSH.run(Scripts.caskStatus([app]), on: m, password: self.password(for: m), settings: self.sshSettings,
                                  timeout: OperationTimeout.caskCheck, handle: job.handle, retry: .job, maxCapture: Self.jobCapture)
            guard let s = self.caskUpdates.recordCheck(r, on: m.id, app: app) else {
                return r.succeeded ? .failure("Brak odpowiedzi o \(app.title) – sprawdź, czy Homebrew działa na komputerze.") : r
            }
            job.append(s.summary(title: app.title) + "\n")
            return r
        }
    }

    /// Who has `app` open on `targets` now (Scripts.caskStatus without `brew update`), for „Zamknij i aktualizuj…”:
    /// updates `caskUpdates.openOn` and returns the accounts per Mac that answered ([] = closed now).
    func checkCaskOpenNow(_ app: CaskApp, on targets: [Machine]) async -> [UUID: [String]] {
        let ss = sshSettings
        let jobs = targets.map { ($0, password(for: $0)) }
        caskUpdates.checkingOpen = true
        defer { caskUpdates.checkingOpen = false }
        let results = await withTaskGroup(of: (UUID, CommandResult).self) { group in
            for (m, pw) in jobs {
                group.addTask {
                    (m.id, await SSH.run(Scripts.caskStatus([app], updateSeconds: 0), on: m, password: pw, settings: ss,
                                         timeout: OperationTimeout.caskCheck))
                }
            }
            var all: [(UUID, CommandResult)] = []
            for await r in group { all.append(r) }
            return all
        }
        var open: [UUID: [String]] = [:]
        for (id, r) in results {
            if let users = caskUpdates.recordOpenCheck(r, on: id, app: app) { open[id] = users }
        }
        return open
    }

    /// Updates `app` on `targets`, at most `CaskUpdateParallel.limit` Macs downloading at once. A Mac where a student
    /// has the app open is skipped and listed (`caskUpdates.openOn`), except the Macs in `quitOn`: those were named in
    /// the destructive confirmation with the accounts, and the app is closed there for those accounts only („Zakończ”,
    /// SIGTERM after 30 s, never SIGKILL); somebody else with it open → skipped and listed (przegląd LAB-22).
    @discardableResult
    func updateCaskApp(_ app: CaskApp, on targets: [Machine], quitOn: [UUID: [String]] = [:], adopt: Bool) -> Batch? {
        let title = quitOn.isEmpty ? "Aktualizacja: \(app.title)" : "Zamknięcie i aktualizacja: \(app.title)"
        return runBatch(title, on: targets, maxParallel: CaskUpdateParallel.limit(maxParallel: settings.maxParallel)) { m, job in
            let policy: CaskRunningPolicy = quitOn[m.id].map { .quit(users: $0) } ?? .skip
            let r = await self.inDownloadSlot(job) {
                await self.ssh(Scripts.caskUpgrade(app, running: policy, adoptManual: adopt), on: m, job: job,
                               timeout: OperationTimeout.caskUpgrade)
            }
            self.caskUpdates.record(r, on: m.id, policy: policy)
            return r
        }
    }
}
