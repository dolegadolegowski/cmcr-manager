import CMCRCore
import Foundation

/// LM Studio of the checked Macs (Instalacja › LM Studio): kept by AppModel (`lmStudio`), so the table stays when the
/// teacher switches sections.
@MainActor
final class LMStudioPanel: ObservableObject {
    @Published var states: [UUID: LMStudioHostState] = [:]
    @Published var loading: Set<UUID> = []
    @Published var errors: [UUID: String] = [:]
    /// LM Studio of this Mac (its models can be sent too); nil while unknown or when it has none.
    @Published var local: LMStudioHostState?
    /// „Proponowane” – the teacher's list (lmstudio-models.json) or the built-in one.
    @Published var suggestions: [LMStudioSuggestion] = LMStudioCatalog.load()
}

/// A model „Roześlij model…” can send, and from where.
struct LMStudioOrigin: Identifiable, Hashable {
    /// nil: this Mac.
    let machine: Machine?
    let models: [LMStudioModel]

    var id: String { machine?.id.uuidString ?? "ten-mac" }
    var name: String { machine?.name ?? "Ten Mac" }

    /// The Macs known to have models – all of the list, not only the checked ones – and this Mac. Only models in a folder
    /// WYDAWCA/MODEL count, each folder once.
    static func all(_ machines: [Machine], states: [UUID: LMStudioHostState], local: LMStudioHostState?) -> [LMStudioOrigin] {
        func models(_ s: LMStudioHostState?) -> [LMStudioModel] {
            var seen = Set<String>()
            return (s?.models ?? []).filter { (try? LMStudio.folder($0.folder)) != nil && seen.insert($0.folder.lowercased()).inserted }
        }
        return ([LMStudioOrigin(machine: nil, models: models(local))]
                + machines.map { LMStudioOrigin(machine: $0, models: models(states[$0.id])) }).filter { !$0.models.isEmpty }
    }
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
        refreshLocalLMStudio()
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

    /// The models of this Mac, when LM Studio was ever used here. Isolated runs (tests, UI snapshots) never look into the
    /// user's own LM Studio.
    private func refreshLocalLMStudio() {
        guard ProcessInfo.processInfo.environment["CMCR_CONFIG_DIR"] == nil,
              FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.lmstudio") else { return }
        let ss = sshSettings
        Task { lmStudio.local = await LMStudioShare.localState(settings: ss) }
    }

    /// Sends the model to `targets` (at most three at once): fetched to this Mac once, and only when one of them needs it.
    func sendLMStudioModel(_ model: LMStudioModel, from origin: LMStudioOrigin, to targets: [Machine], allowTight: Bool) {
        let source: LMStudioSource = origin.machine.map { .host($0, password: password(for: $0)) } ?? .thisMac
        guard let share = try? LMStudioShare(folder: model.folder, source: source, studentUser: settings.studentUser,
                                             settings: sshSettings) else { return }
        from(.installLMStudio) {
            _ = runBatch("LM Studio: rozsyłanie \(model.folder)", on: targets, maxParallel: SendSlots.limit, operation: { m, job in
                await share.send(to: m, allowTight: allowTight, password: self.password(for: m), handle: job.handle,
                                 onOutput: OutputSink(job).callback, onProgress: job.transferHandler)
            }, completion: { [weak self] batch in
                share.discard()
                self?.refreshLMStudio(batch.jobs.map(\.machine))
            })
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
