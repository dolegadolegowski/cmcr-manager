import CMCRCore
import SwiftUI

extension AppModel {
    /// Selected Macs thought to be off are checked again with a short port probe before their work is collected: one
    /// that answers takes part (and its state is refreshed), the others are returned to be named.
    func recheckUnreachable(_ targets: [Machine]) async -> [Machine] {
        let off = targets.filter { willSkip($0) }
        guard !off.isEmpty else { return [] }
        let ss = sshSettings, probe = portProbe
        let answers = await CollectSpace.answering(off) { await probe($0, ss) }
        let back = off.filter { answers.contains($0.id) }
        for m in back {
            var st = status(m)
            st.reachability = .unknown       // settled as well: not skipped while the full check runs
            statuses[m.id] = st
        }
        if !back.isEmpty { refreshStatus(back) }
        return off.filter { !answers.contains($0.id) }
    }

    /// Names the Macs that were left out: a number alone does not say whose work is missing.
    func tellSilent(_ silent: [Machine]) {
        guard !silent.isEmpty else { return }
        showToast(ActionToast(message: "Nie odpowiadają i zostały pominięte: \(silent.map(\.name).joined(separator: ", "))",
                              icon: "exclamationmark.triangle.fill"))
    }
}

/// What happens between „Zakończ zajęcia” or „Zbierz prace” and the first step: Macs thought to be off are probed
/// again and the students' folders are measured against the free space on this Mac. Too little space is a question,
/// asked before anything is closed.
@MainActor
final class CollectPreflight: ObservableObject {
    struct Request {
        var targets: [Machine]
        /// The student's folders on each iMac (resolved); nil: nothing is collected, only the Macs are probed.
        var sources: (@Sendable (UUID) -> [LessonSource])?
        var asRoot = true
        /// Read again after the teacher changed something.
        var folder: () -> URL = { FileManager.default.temporaryDirectory }
        var projectFilesOnly: () -> Bool = { false }
        /// nil: this choice is not offered.
        var useProjectFilesOnly: (() -> Void)?
        var chooseFolder: (() -> Void)?
        /// Runs with the Macs that still do not answer.
        var proceed: ([Machine]) -> Void
    }

    struct Question: Identifiable {
        let id = UUID()
        let shortage: SpaceShortage
        let canCollectProjectFilesOnly: Bool
        let canChooseFolder: Bool
    }

    @Published private(set) var phase: String?
    @Published var question: Question?

    private var handle = ProcessHandle()
    private var pending: (model: AppModel, request: Request, silent: [Machine])?

    var isBusy: Bool { phase != nil || pending != nil }

    func start(_ model: AppModel, _ request: Request) {
        guard !isBusy, !request.targets.isEmpty else { return }
        phase = "Sprawdzam komputery…"
        handle = ProcessHandle()
        let handle = handle
        Task {
            let silent = await model.recheckUnreachable(request.targets)
            guard !handle.isCancelled else { return }
            await measure(model, request, silent, handle)
        }
    }

    private func measure(_ model: AppModel, _ request: Request, _ silent: [Machine], _ handle: ProcessHandle) async {
        let off = Set(silent.map(\.id))
        let hosts = request.targets.filter { !off.contains($0.id) }
        var shortage: SpaceShortage?
        if let sources = request.sources, !hosts.isEmpty {
            phase = "Sprawdzam, czy prace zmieszczą się na tym Macu…"
            let sizes = await model.folderSizes(sources, hosts, request.asRoot, request.projectFilesOnly(), handle)
            guard !handle.isCancelled else { return }
            shortage = CollectSpace.shortage(sizes: hosts.map { ($0.name, sizes[$0.id]) }, folder: request.folder(),
                                             parallel: model.settings.maxParallel, disk: model.diskSpace)
        }
        phase = nil
        guard let shortage else {
            request.proceed(silent)
            return
        }
        pending = (model, request, silent)
        question = Question(shortage: shortage,
                            canCollectProjectFilesOnly: request.useProjectFilesOnly != nil && !request.projectFilesOnly(),
                            canChooseFolder: request.chooseFolder != nil)
    }

    /// „Anuluj” during the check or in the question: nothing was started.
    func cancel() {
        handle.cancel()
        phase = nil
        question = nil
        pending = nil
    }

    func goOnAnyway() {
        guard let p = pending else { return }
        pending = nil
        question = nil
        p.request.proceed(p.silent)
    }

    func useProjectFilesOnly() { changeAndCheckAgain { $0.useProjectFilesOnly?() } }
    func chooseFolder() { changeAndCheckAgain { $0.chooseFolder?() } }

    private func changeAndCheckAgain(_ change: @escaping (Request) -> Void) {
        guard let p = pending else { return }
        pending = nil
        question = nil
        phase = "Sprawdzam, czy prace zmieszczą się na tym Macu…"
        handle = ProcessHandle()
        let handle = handle
        Task {
            change(p.request)               // after the question has closed: the folder panel is modal
            await measure(p.model, p.request, p.silent, handle)
        }
    }
}

extension View {
    /// The question about too little space, with every way out.
    func spaceQuestion(_ preflight: CollectPreflight) -> some View { modifier(SpaceQuestionModifier(preflight: preflight)) }
}

private struct SpaceQuestionModifier: ViewModifier {
    @ObservedObject var preflight: CollectPreflight

    func body(content: Content) -> some View {
        content.alert("Za mało miejsca na zebrane prace",
                      isPresented: Binding(get: { preflight.question != nil }, set: { if !$0 { preflight.question = nil } }),
                      presenting: preflight.question) { q in
            if q.canCollectProjectFilesOnly {
                Button("Zbieraj tylko pliki projektów") { preflight.useProjectFilesOnly() }
            }
            if q.canChooseFolder {
                Button("Wybierz inny folder…") { preflight.chooseFolder() }
            }
            Button("Zbieraj mimo to") { preflight.goOnAnyway() }
            Button("Anuluj", role: .cancel) { preflight.cancel() }
        } message: { q in
            Text(q.shortage.message + " Nic nie zostało jeszcze zamknięte ani zebrane.")
        }
    }
}

/// „Sprawdzam komputery…” next to the button while the check runs.
struct PreflightProgress: View {
    @ObservedObject var preflight: CollectPreflight

    var body: some View {
        if let phase = preflight.phase {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(phase).foregroundStyle(.secondary)
                Button("Anuluj") { preflight.cancel() }
                    .controlSize(.small)
                    .help("Przerwij sprawdzanie – nic nie zostanie uruchomione")
            }
            .font(.callout)
        }
    }
}
