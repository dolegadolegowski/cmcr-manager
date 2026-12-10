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
    mutating func record(_ r: CommandResult, on id: UUID, policy: CaskRunningPolicy) {
        guard !r.cancelled else { return }
        if policy == .skip, r.started, !r.timedOut, r.exitCode == ScriptCode.caskAppRunning {
            openOn[id] = CaskUpdateText.openUsers(in: r.stdoutText)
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

    /// Updates `app` on `targets`, at most `CaskUpdateParallel.limit` Macs downloading at once. A Mac where a student
    /// has the app open is skipped and listed (`caskUpdates.openOn`), except the Macs in `quitOn`: those were named in
    /// the destructive confirmation and the app is closed there („Zakończ”, SIGTERM after 30 s, never SIGKILL).
    @discardableResult
    func updateCaskApp(_ app: CaskApp, on targets: [Machine], quitOn: Set<UUID> = [], adopt: Bool) -> Batch? {
        let title = quitOn.isEmpty ? "Aktualizacja: \(app.title)" : "Zamknięcie i aktualizacja: \(app.title)"
        return runBatch(title, on: targets, maxParallel: CaskUpdateParallel.limit(maxParallel: settings.maxParallel)) { m, job in
            let policy: CaskRunningPolicy = quitOn.contains(m.id) ? .quit : .skip
            let r = await self.ssh(Scripts.caskUpgrade(app, running: policy, adoptManual: adopt), on: m, job: job,
                                   timeout: OperationTimeout.caskUpgrade)
            self.caskUpdates.record(r, on: m.id, policy: policy)
            return r
        }
    }
}
