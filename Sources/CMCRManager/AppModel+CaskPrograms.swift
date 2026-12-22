import CMCRCore
import Foundation

/// Aktualizacje › Programy z Homebrew: every program Homebrew has on the Macs, checked and updated as safely as Android
/// Studio (CaskPrograms.swift in the core, CaskProgramsSection). The state lives in `AppModel.caskPrograms`.
struct CaskProgramsState {
    struct Check {
        var inventory: CaskInventory?
        var error: String?
        var checkedAt = Date()
    }

    /// The last „Sprawdź programy” per Mac, corrected by the updates done since.
    var checks: [UUID: Check] = [:]

    /// The outcome of a check on one Mac; nil when there is no readable answer.
    mutating func record(_ r: CommandResult, on id: UUID) -> CaskInventory? {
        guard !r.cancelled else { return nil }
        if r.succeeded, let inventory = CaskInventory.parse(r.stdoutText) {
            checks[id] = Check(inventory: inventory)
            return inventory
        }
        checks[id] = Check(error: r.succeeded ? "Nie udało się odczytać listy programów z Homebrew." : SSH.diagnose(r).1)
        return nil
    }

    /// The outcome of an update on one Mac: what was updated is no longer offered, what was skipped shows its accounts.
    mutating func record(_ outcomes: [String: CaskOutcome], on id: UUID) {
        guard var inventory = checks[id]?.inventory else { return }
        for i in inventory.programs.indices {
            switch outcomes[inventory.programs[i].token] {
            case .updated, .current:
                inventory.programs[i].installed = inventory.programs[i].latest
                inventory.programs[i].appVersion = ""
                inventory.programs[i].openUsers = []
            case .open(let users): inventory.programs[i].openUsers = users
            case .failed, .notStarted, nil: break
            }
        }
        checks[id]?.inventory = inventory
    }

    func checked(_ machines: [Machine]) -> [(host: Machine, inventory: CaskInventory)] {
        machines.compactMap { m in checks[m.id]?.inventory.map { (m, $0) } }
    }

    func failures(_ machines: [Machine]) -> [(host: Machine, error: String)] {
        machines.compactMap { m in checks[m.id]?.error.map { (m, $0) } }
    }
}

extension AppModel {
    /// „Sprawdź programy”. Nothing is installed (only Homebrew's own version list is refreshed). `then` gets the answers
    /// of this check only – never an older list – unless it was cancelled.
    @discardableResult
    func checkCaskPrograms(on targets: [Machine],
                           then: (@MainActor ([(host: Machine, inventory: CaskInventory)]) -> Void)? = nil) -> Batch? {
        var answers: [UUID: CaskInventory] = [:]
        return runBatch("Sprawdzanie programów z Homebrew", on: targets, operation: { m, job in
            answers[m.id] = nil
            let r = await SSH.run(Scripts.caskInventory(), on: m, password: self.password(for: m), settings: self.sshSettings,
                                  timeout: OperationTimeout.caskCheck, handle: job.handle, retry: .job, maxCapture: Self.jobCapture)
            guard let inventory = self.caskPrograms.record(r, on: m.id) else {
                return r.succeeded ? .failure("Nie udało się odczytać listy programów z Homebrew.") : r
            }
            answers[m.id] = inventory
            let overview = CaskOverview([(m, inventory)])
            var lines = overview.blocked.map { "\($0.line) – \($0.problem?.text ?? "")" }
            lines += ([overview.androidStudio].compactMap { $0 } + overview.outdated).map(\.line)
            if !inventory.busy.isEmpty { lines.append("⚠︎ Trwa inne polecenie Homebrew (\(TerminalText.escape(inventory.busy))).") }
            if !inventory.note.isEmpty { lines.append("⚠︎ \(TerminalText.escape(inventory.note).capitalizedFirst).") }
            lines.append(overview.outdated.isEmpty ? "Nie ma programów do zaktualizowania."
                         : "Do aktualizacji: \(overview.outdated.map(\.name).joined(separator: ", "))")
            job.append(lines.joined(separator: "\n") + "\n")
            return CommandResult(exitCode: 0, started: true, endCode: 0)
        }, completion: { batch in
            guard !batch.jobs.contains(where: { $0.state == .cancelled }) else { return }
            then?(batch.jobs.compactMap { job in answers[job.machine.id].map { (job.machine, $0) } })
        })
    }

    /// Updates what `plan` lists, at most `CaskUpdateParallel.limit` Macs at once. A program somebody has open is skipped.
    @discardableResult
    func updateCaskPrograms(_ plan: CaskUpdatePlan) -> Batch? {
        let title = plan.rows.count == 1 ? "Aktualizacja: \(plan.rows[0].name)" : "Aktualizacja programów z Homebrew"
        // The question may be answered with another section on screen.
        return runBatch(title, on: plan.targets, section: .updates, maxParallel: CaskUpdateParallel.limit(maxParallel: settings.maxParallel)) { m, job in
            await self.inDownloadSlot(job) {
                let (r, outcomes) = await Operations.updateCasks(plan.programs[m.id] ?? [], on: m, password: self.password(for: m),
                                                                 settings: self.sshSettings, handle: job.handle,
                                                                 maxCapture: Self.jobCapture, onOutput: OutputSink(job).callback)
                self.caskPrograms.record(outcomes, on: m.id)
                return r
            }
        }
    }
}
