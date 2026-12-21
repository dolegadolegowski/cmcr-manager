import CMCRCore
import Foundation

/// LM Studio of the checked Macs (Instalacja › LM Studio): kept by AppModel (`lmStudio`), so the table stays when the
/// teacher switches sections.
@MainActor
final class LMStudioPanel: ObservableObject {
    @Published var states: [UUID: LMStudioHostState] = [:]
    @Published var loading: Set<UUID> = []
    @Published var errors: [UUID: String] = [:]
    /// „Proponowane” – the teacher's list (lmstudio-models.json) or the built-in one.
    @Published var suggestions: [LMStudioSuggestion] = LMStudioCatalog.load()
}

/// Which Macs an action runs on, and what happens to the others.
struct LMStudioPlan {
    var run: [Machine]
    var decisions: [(name: String, decision: LMStudioDecision)]

    var summary: String { LMStudioDecision.summary(decisions, download: download) }
    let download: Bool

    /// `states`: the last LM Studio state of each Mac (a Mac without one is „Nie sprawdzono” and skipped).
    static func make(_ ref: LMStudioModelRef, sizeBytes: Int64?, context: Int, machines: [Machine],
                     states: [UUID: LMStudioHostState], download: Bool, allowTight: Bool) -> LMStudioPlan {
        var run: [Machine] = []
        var decisions: [(String, LMStudioDecision)] = []
        for m in machines {
            let d = LMStudioDecision.decide(ref, sizeBytes: sizeBytes, context: context, state: states[m.id], download: download,
                                            allowTight: allowTight)
            if d.runs { run.append(m) }
            decisions.append((m.name, d))
        }
        return LMStudioPlan(run: run, decisions: decisions, download: download)
    }
}

extension AppModel {
    static let lmStudioStatusTimeout: TimeInterval = 180

    /// Reads the LM Studio state of `targets` (Scripts.lmStudioStatus), like the list of installed apps: one check per Mac.
    func refreshLMStudio(_ targets: [Machine]) {
        let ss = sshSettings
        let script = Scripts.lmStudioStatus(studentUser: settings.studentUser)
        let jobs = targets.map { ($0, password(for: $0)) }
        let panel = lmStudio
        panel.loading.formUnion(targets.map(\.id))
        Task {
            await withTaskGroup(of: Void.self) { group in
                for (m, pw) in jobs {
                    group.addTask {
                        let r = await SSH.run(script, on: m, password: pw, settings: ss, timeout: Self.lmStudioStatusTimeout)
                        await MainActor.run {
                            panel.loading.remove(m.id)
                            if r.succeeded {
                                let state = LMStudioParser.parse(r.stdoutText)
                                panel.states[m.id] = state
                                panel.errors[m.id] = state.error
                            } else {
                                panel.states[m.id] = nil
                                panel.errors[m.id] = LMStudioParser.failure(r.stderrText) ?? SSH.diagnose(r).1
                            }
                        }
                    }
                }
            }
        }
    }

    /// Runs one LM Studio action as a batch (Zadania, „Wynik ostatniego działania”), then reads the state of those Macs again.
    @discardableResult
    func runLMStudio(_ title: String, on targets: [Machine], maxParallel: Int? = nil,
                     script: @escaping (Machine) -> RemoteScript) -> Batch? {
        from(.installLMStudio) {
            runBatch(title, on: targets, maxParallel: maxParallel, operation: { m, job in
                await self.ssh(script(m), on: m, job: job)
            }, completion: { [weak self] batch in
                self?.refreshLMStudio(batch.jobs.map(\.machine))
            })
        }
    }
}
