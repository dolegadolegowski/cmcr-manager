import AppKit
import CMCRCore
import SwiftUI
import UniformTypeIdentifiers

extension Reachability {
    var color: Color {
        switch self {
        case .online: return .green
        case .offline: return .gray
        case .authFailed: return .orange
        case .error: return .red
        case .checking: return .blue
        case .unknown: return Color.secondary.opacity(0.6)
        }
    }

    /// Distinct shape per state, so the status does not depend on colour alone.
    var symbol: String {
        switch self {
        case .online: return "checkmark.circle.fill"
        case .offline: return "moon.zzz.fill"
        case .authFailed: return "key.slash"
        case .error: return "exclamationmark.triangle.fill"
        case .checking: return "hourglass"
        case .unknown: return "circle.dashed"
        }
    }

    /// One sentence explaining the state, for tooltips.
    var explanation: String {
        switch self {
        case .online: return "Komputer jest włączony i odpowiada."
        case .offline: return "Komputer nie odpowiada – jest wyłączony, uśpiony albo poza siecią."
        case .authFailed: return "Komputer odpowiada, ale nie przyjął hasła ani klucza. Sprawdź hasło w Konfiguracji."
        case .error: return "Nie udało się sprawdzić komputera."
        case .checking: return "Trwa sprawdzanie, czy komputer odpowiada."
        case .unknown: return "Stan nie był jeszcze sprawdzany."
        }
    }
}

/// Status of a Mac: a coloured SF Symbol (or a spinner while checking) with an accessibility label.
struct StatusDot: View {
    let reachability: Reachability

    var body: some View {
        Group {
            if reachability == .checking {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: reachability.symbol)
                    .foregroundStyle(reachability.color)
                    .imageScale(.medium)
            }
        }
        .frame(width: 16, height: 16)
        .help("\(reachability.displayName). \(reachability.explanation)")
        .accessibilityElement()
        .accessibilityLabel("Stan: \(reachability.displayName)")
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Header shown on every action page: the section's name, which Macs the action will reach and a short hint.
struct TargetHeader: View {
    @EnvironmentObject var model: AppModel
    let section: AppSection
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) {
                    title
                    Spacer(minLength: 0)
                    TargetSummary()
                }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    TargetSummary()
                }
            }
            if let subtitle {
                // No fixedSize here: these headers also sit outside scroll views, where a vertically fixed
                // text would inflate the window's minimum height.
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(.bottom, 4)
    }

    var title: some View {
        Label(section.title, systemImage: section.icon)
            .font(.title2.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
    }
}

/// "Działanie obejmie 6 komputerów" – counts only the Macs an action will really reach (the same number the
/// action buttons use), names in the tooltip.
struct TargetSummary: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let selected = model.selectedMachines
        let unreachable = selected.filter { model.knownReachability($0).isUnreachable }
        if selected.isEmpty {
            Label("Zaznacz komputery na liście obok", systemImage: "hand.point.left.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize()
        } else {
            HStack(spacing: 12) {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.headline(reaching: model.actionTargets.count))
                            .font(.callout.weight(.medium))
                        if let note = note(selected: selected.count, unreachable: unreachable.count) {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                } icon: {
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(Color.accentColor)
                }
                .help(names(selected))
                if !unreachable.isEmpty {
                    Toggle("Pomiń niedostępne", isOn: $model.skipUnreachable)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .help("Niedostępne teraz: \(unreachable.map(\.name).joined(separator: ", ")). Pominięte "
                              + "komputery pojawią się w wynikach – później można na nich powtórzyć działanie.")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .fixedSize()
        }
    }

    static func headline(reaching n: Int) -> String {
        n == 0 ? "Żaden zaznaczony komputer nie odpowiada" : "Działanie obejmie \(Polish.computers(n))"
    }

    func note(selected: Int, unreachable: Int) -> String? {
        guard unreachable > 0 else { return nil }
        let count = Polish.count(unreachable, "niedostępny", "niedostępne", "niedostępnych")
        return model.skipUnreachable ? "Pominięte: \(count) z \(selected) \(selected == 1 ? "zaznaczonego" : "zaznaczonych")"
                                     : "W tym \(count) – trzeba będzie poczekać na \(unreachable == 1 ? "jego" : "ich") odpowiedź"
    }

    func names(_ machines: [Machine]) -> String {
        let list = machines.map { m in
            model.willSkip(m) ? "\(m.name) (pominięty – \(model.knownReachability(m).displayName.lowercased()))" : m.name
        }
        return "Zaznaczone: " + list.joined(separator: ", ")
    }
}

/// A titled group of controls on an action page.
struct SectionBox<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        } label: {
            Label(title, systemImage: icon)
                .font(.headline)
                .padding(.bottom, 2)
        }
    }
}

/// Action button for the selected Macs. Disabled when nothing reachable is selected; the tooltip says on how
/// many Macs it will run (unreachable ones are skipped unless `includeUnreachable`, e.g. Wake-on-LAN) – the
/// same count as `TargetSummary`.
struct TargetButton: View {
    @EnvironmentObject var model: AppModel
    let title: String
    var icon: String = "play.fill"
    var role: ButtonRole?
    var prominent = true
    var includeUnreachable = false
    let action: () -> Void

    var body: some View {
        let selected = model.selectedMachines.count
        let count = includeUnreachable ? selected : model.actionTargets.count
        let destructive = role == .destructive
        let button = Button(role: role, action: action) {
            let label = Label(title, systemImage: icon).labelStyle(.titleAndIcon)
            if destructive && !prominent && count > 0 {
                // A bordered macOS button ignores the tint; red text marks the dangerous ones.
                label.foregroundStyle(.red)
            } else {
                label
            }
        }
        .disabled(count == 0)
        .help(help(selected: selected, count: count))
        if prominent {
            button.buttonStyle(.borderedProminent).tint(destructive ? .red : nil)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    func help(selected: Int, count: Int) -> String {
        if selected == 0 { return "Najpierw zaznacz komputery na liście obok." }
        if count == 0 {
            return "Żaden z zaznaczonych komputerów nie odpowiadał przy ostatnim sprawdzeniu. "
                + "Kliknij „Odśwież” albo wyłącz „Pomiń niedostępne”."
        }
        if count == selected { return "\(title) – \(Polish.onComputers(count))." }
        return "\(title) – \(Polish.onComputers(count)) z \(selected) zaznaczonych (niedostępne zostaną pominięte)."
    }
}

// MARK: - Confirmation

struct ConfirmRequest: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let button: String
    var destructive = true
    /// What exactly is done, one line each (e.g. program, versions, Macs): a scrolling list under the message.
    var details: [String] = []
    /// Macs the action affects, listed in the confirmation sheet. nil = the current action targets; an empty
    /// list means the question is not about Macs (a plain alert is shown).
    var targets: [Machine]?
    /// Starts with "Pomiń komputery z zalogowanym użytkownikiem" switched on (a retry of a batch that skipped them).
    var skipLoggedIn = false
    let action: () -> Void
    /// More Macs than the teacher selected, offered as a choice in the sheet.
    var wider: Wider?

    struct Wider {
        let narrowLabel: String
        let label: String
        let targets: [Machine]
        let action: () -> Void
    }
}

extension View {
    /// Asks before running `request.action`: a sheet listing the affected Macs and their logged-in users, or a
    /// plain alert for questions that do not concern Macs. `onClose` runs once the question is off the screen.
    func confirmation(_ request: Binding<ConfirmRequest?>, onClose: (() -> Void)? = nil) -> some View {
        modifier(ConfirmationModifier(request: request, onClose: onClose))
    }
}

private struct ConfirmationModifier: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Binding var request: ConfirmRequest?
    let onClose: (() -> Void)?

    func targets(_ r: ConfirmRequest) -> [Machine] { r.targets ?? model.actionTargets }

    func body(content: Content) -> some View {
        let sheet = Binding<ConfirmRequest?>(
            get: { request.flatMap { targets($0).isEmpty ? nil : $0 } },
            set: { if $0 == nil { request = nil } })
        let alert = Binding<Bool>(
            get: { request.map { targets($0).isEmpty } ?? false },
            set: { if !$0 { request = nil; onClose?() } })
        content
            .sheet(item: sheet, onDismiss: onClose) { r in
                ConfirmSheet(request: r, targets: targets(r)) { request = nil }
                    .environmentObject(model)
            }
            .alert(request?.title ?? "", isPresented: alert, presenting: request) { r in
                Button(r.button, role: r.destructive ? .destructive : nil) { r.action() }
                Button("Anuluj", role: .cancel) {}
            } message: { r in
                Text(r.message)
            }
            .dialogSeverity(request?.destructive == true ? .critical : .automatic)
    }
}

/// Lists the Macs a dangerous action will hit, highlights logged-in users and can leave those Macs out.
struct ConfirmSheet: View {
    @EnvironmentObject var model: AppModel
    let request: ConfirmRequest
    let narrowTargets: [Machine]
    let close: () -> Void
    @ViewState private var skipLoggedIn: Bool
    /// `ConfirmRequest.wider` was chosen.
    @ViewState private var takesWider = false
    @ViewState private var acknowledged = false

    init(request: ConfirmRequest, targets: [Machine], close: @escaping () -> Void) {
        self.request = request
        narrowTargets = targets
        self.close = close
        _skipLoggedIn = ViewState(initialValue: request.skipLoggedIn)
    }

    var targets: [Machine] { takesWider ? request.wider?.targets ?? narrowTargets : narrowTargets }

    /// From this many Macs on, a destructive action needs an explicit "Rozumiem".
    static let acknowledgeFrom = 5

    /// Macs with a student's session – at the screen or in the background ("Przełącz użytkownika").
    var withUser: [Machine] { targets.filter { !model.status($0).loggedInUsers.isEmpty } }
    var effective: [Machine] {
        skipLoggedIn ? targets.filter { model.status($0).loggedInUsers.isEmpty } : targets
    }
    var needsAcknowledgement: Bool { request.destructive && effective.count >= Self.acknowledgeFrom }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: request.destructive ? "exclamationmark.triangle.fill" : "questionmark.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(request.destructive ? Color.orange : Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(request.title)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(request.message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let wider = request.wider {
                Picker("Na których komputerach", selection: $takesWider) {
                    Text(wider.narrowLabel).tag(false)
                    Text(wider.label).tag(true)
                }
                .pickerStyle(.radioGroup)
                // „Rozumiem” was about the other number of Macs.
                .onChange(of: takesWider) { _, _ in acknowledged = false }
            }
            if !request.details.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(request.details.enumerated()), id: \.offset) { _, line in
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(height: min(180, CGFloat(request.details.count) * 40 + 16))
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Działanie obejmie \(Polish.computers(effective.count)):")
                    .font(.subheadline.weight(.semibold))
                List(targets) { m in row(m) }
                    .listStyle(.bordered(alternatesRowBackgrounds: true))
                    .frame(height: min(220, CGFloat(targets.count) * 24 + 6))
            }
            if !withUser.isEmpty || needsAcknowledgement {
                VStack(alignment: .leading, spacing: 8) {
                    if !withUser.isEmpty {
                        Toggle("Pomiń komputery, przy których ktoś jest zalogowany (\(withUser.count))", isOn: $skipLoggedIn)
                            .help("Zalogowani teraz: " + withUser.map(\.name).joined(separator: ", "))
                    }
                    if needsAcknowledgement {
                        Toggle("Rozumiem – działanie obejmie \(Polish.computers(effective.count)) i nie da się go cofnąć",
                               isOn: $acknowledged)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Anuluj", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                confirmButton
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 500)
    }

    @ViewBuilder var confirmButton: some View {
        let disabled = effective.isEmpty || (needsAcknowledgement && !acknowledged)
        if request.destructive {
            // Never the default action: Return must not restart a classroom.
            Button(role: .destructive, action: confirm) { Text(request.button) }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(disabled)
        } else {
            Button(request.button, action: confirm)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(disabled)
        }
    }

    func row(_ m: Machine) -> some View {
        let reachability = model.status(m).reachability
        let user = model.status(m).loggedInText
        let skipped = skipLoggedIn && user != nil
        return HStack(spacing: 8) {
            StatusDot(reachability: reachability)
            Text(m.name)
                .fontWeight(.medium)
                .strikethrough(skipped)
            Spacer()
            if let user {
                Label(skipped ? "\(user) – pominięty" : "zalogowany: \(user)", systemImage: "person.fill")
                    .foregroundStyle(skipped ? Color.secondary : Color.orange)
                    .font(.callout)
            } else if reachability == .online {
                Text("nikt nie jest zalogowany")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else {
                // Without a successful status check the console user is simply unknown.
                Label("nie wiadomo, czy ktoś jest zalogowany", systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .help("Stan komputera: \(reachability.displayName.lowercased()). Odśwież stan komputerów, aby to sprawdzić.")
            }
        }
        .opacity(skipped ? 0.6 : 1)
        .accessibilityElement(children: .combine)
    }

    func confirm() {
        let skip = skipLoggedIn ? Set(withUser.map(\.id)) : []
        let action = takesWider ? request.wider?.action ?? request.action : request.action
        let confirmation = BatchConfirmation(button: request.button, destructive: request.destructive)
        close()
        model.perform(skipping: skip, reason: .loggedInUser, confirmation: confirmation, action)
    }
}

// MARK: - Results

extension Job.State {
    var symbol: String {
        switch self {
        case .queued: return "clock"
        case .running: return "hourglass"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .cancelled: return "stop.circle"
        case .skipped: return "forward.end.circle"
        }
    }

    var color: Color {
        switch self {
        case .queued, .running: return .secondary
        case .succeeded: return .green
        case .failed: return .red
        case .cancelled: return .orange
        case .skipped: return .gray
        }
    }
}

struct JobStateIcon: View {
    let state: Job.State

    var body: some View {
        Group {
            if state == .running {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: state.symbol).foregroundStyle(state.color)
            }
        }
        .frame(width: 16, height: 16)
        .help(state.label)
        .accessibilityElement()
        .accessibilityLabel(state.label)
    }
}

enum JobDurationText {
    static func format(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s >= 3600 { return "\(s / 3600) h \((s % 3600) / 60) min" }
        return s >= 60 ? "\(s / 60) min \(s % 60) s" : "\(s) s"
    }
}

/// Counts of a batch: "✓ Gotowe: 12  ✗ Błędy: 2", or only the symbols and numbers where there is no room.
struct BatchCounts: View {
    @ObservedObject var batch: Batch

    var body: some View {
        JobCounts(succeeded: batch.succeeded, failed: batch.failed, cancelled: batch.cancelled, skipped: batch.skipped,
                  progress: batch.finished ? nil : "\(batch.completed)/\(batch.jobs.count)")
    }
}

/// Results per state of a running, finished or saved batch, in words when there is room.
struct JobCounts: View {
    var succeeded = 0
    var failed = 0
    var cancelled = 0
    var skipped = 0
    /// "3/12" while the batch runs.
    var progress: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            counts(words: true)
            counts(words: false)
        }
    }

    func counts(words: Bool) -> some View {
        HStack(spacing: words ? 10 : 8) {
            if let progress {
                Text(progress).monospacedDigit().foregroundStyle(.secondary)
            }
            count(succeeded, .succeeded, "Gotowe", words)
            count(failed, .failed, "Błędy", words)
            count(cancelled, .cancelled, "Przerwane", words)
            count(skipped, .skipped, "Pominięte", words)
        }
        .fixedSize()
    }

    @ViewBuilder func count(_ n: Int, _ state: Job.State, _ label: String, _ words: Bool) -> some View {
        if n > 0 {
            Label(words ? "\(label): \(n)" : "\(n)", systemImage: state.symbol)
                .foregroundStyle(state.color)
                .monospacedDigit()
                .help("\(label): \(n)")
                .accessibilityLabel("\(label): \(n)")
        }
    }
}

/// Retry / select-failed actions shared by the results box and the Jobs view.
struct BatchActions: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var batch: Batch

    var body: some View {
        if !batch.finished {
            Button(role: .destructive) { batch.cancel() } label: {
                Label("Przerwij", systemImage: "stop.circle")
            }
            .help("Przerywa to działanie na wszystkich komputerach")
        } else {
            let retry = batch.retryableMachines
            if !retry.isEmpty, batch.rerun != nil {
                // The ellipsis tells that a confirmed (dangerous) operation asks again before it runs.
                Button { model.retry(batch, on: retry) } label: {
                    Label("Powtórz na nieudanych (\(retry.count))\(batch.confirmation == nil ? "" : "…")",
                          systemImage: "arrow.counterclockwise")
                }
                .help("Uruchamia to samo jeszcze raz \(Polish.onComputers(retry.count)): "
                      + retry.map(\.name).joined(separator: ", ")
                      + (batch.confirmation == nil ? "" : ". Przed uruchomieniem trzeba to ponownie potwierdzić."))
            }
            if !batch.problemMachines.isEmpty {
                Button { model.selectProblems(of: batch) } label: {
                    Label("Zaznacz nieudane", systemImage: "checkmark.square")
                }
                .help("Zaznacza na liście komputery, na których działanie się nie udało lub zostało pominięte")
            }
        }
    }
}

/// Progress of a running batch, the same in the results box and in the Zadania header: while files are sent the bytes
/// over the whole batch („Wysłano 1,2 GB z 3,6 GB (33%) · łącznie 38,4 MB/s…”), otherwise the finished computers.
struct BatchProgress: View {
    @ObservedObject var batch: Batch

    var body: some View {
        if let totals = batch.transferTotals, let summary = batch.transferSummary {
            ProgressView(value: totals.fraction)
                .accessibilityLabel("Postęp wysyłania")
            Text(summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
        } else {
            ProgressView(value: Double(batch.completed), total: Double(max(1, batch.jobs.count)))
                .accessibilityLabel("Postęp: \(batch.completed) z \(batch.jobs.count)")
        }
    }
}

/// What a running job does now, the same in the results box and in the Zadania table: a bar with „45 MB z 120 MB · 38% ·
/// 11 MB/s · ok. 7 s” while its files are sent, otherwise the last line of its output (`Job.runningDisplay`).
struct JobRunningLabel: View {
    @ObservedObject var job: Job

    var body: some View {
        let shown = job.runningDisplay
        HStack(spacing: 6) {
            if let fraction = shown.fraction {
                ProgressView(value: fraction)
                    .controlSize(.small)
                    .frame(width: 90)
            }
            Text(shown.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .monospacedDigit()
        }
        .help(shown.text)
    }
}

extension Job {
    /// The row of this Mac for VoiceOver: name, state and the progress or the result.
    var accessibilityText: String {
        [machine.name, state.label, state == .running ? runningDisplay.text : summary]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

struct BatchResultsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var batch: Batch
    @ViewState private var expanded: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    heading
                    Spacer(minLength: 8)
                    controls
                }
                VStack(alignment: .leading, spacing: 6) {
                    heading
                    HStack(spacing: 10) { controls }
                }
            }
            if !batch.finished { BatchProgress(batch: batch) }
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(batch.jobs) { job in
                    JobRow(job: job, expanded: Binding(
                        get: { expanded.contains(job.id) },
                        set: { if $0 { expanded.insert(job.id) } else { expanded.remove(job.id) } }))
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
    }

    var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(batch.title).font(.headline).lineLimit(2)
            Text(batch.createdAt.formatted(date: .omitted, time: .standard))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder var controls: some View {
        BatchCounts(batch: batch).font(.callout)
        BatchActions(batch: batch)
            .controlSize(.small)
        let allExpanded = expanded.count == batch.jobs.count
        Button {
            expanded = allExpanded ? [] : Set(batch.jobs.map(\.id))
        } label: {
            Label(allExpanded ? "Zwiń wszystkie" : "Rozwiń wszystkie",
                  systemImage: allExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
        }
        .controlSize(.small)
        .help(allExpanded ? "Zwiń wyniki wszystkich komputerów" : "Pokaż pełne wyniki wszystkich komputerów")
        Button {
            model.showJobs(batch.id)
        } label: {
            Label("Pokaż w Zadaniach", systemImage: AppSection.jobs.icon)
        }
        .controlSize(.small)
        .help("Otwiera to działanie w dziale Zadania: pełne wyniki, grupowanie takich samych wyników, eksport")
    }
}

struct JobRow: View {
    @ObservedObject var job: Job
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .frame(width: 10)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    JobStateIcon(state: job.state)
                    Text(job.machine.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 70, alignment: .leading)
                    CollectProgressOr(jobID: job.id, running: job.state == .running) {
                        if job.state == .running {
                            JobRunningLabel(job: job)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(job.summary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(job.state == .failed ? Color.red : Color.secondary)
                                .help(job.summary)
                        }
                    }
                    Spacer()
                    if let duration = job.duration {
                        Text(JobDurationText.format(duration))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(job.accessibilityText)
            .accessibilityHint(expanded ? "Zwija wynik" : "Rozwija wynik")
            if expanded {
                JobLogView(job: job)
                    .frame(minHeight: 80, idealHeight: 200, maxHeight: 280)
                JobLogButtons(job: job)
                    .controlSize(.small)
            }
        }
    }
}

/// Copy / open the saved output / stop for one job.
struct JobLogButtons: View {
    @ObservedObject var job: Job

    var body: some View {
        HStack {
            Spacer()
            if let url = job.logURL {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label("Otwórz zapisany wynik", systemImage: "doc.text.magnifyingglass")
                }
                .help("Wynik zapisany w historii zadań (przy bardzo długim wyniku – jego ostatnie ok. 300 kB): \(url.path)")
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(job.fullOutput, forType: .string)
            } label: {
                Label("Kopiuj wynik", systemImage: "doc.on.doc")
            }
            .disabled(job.output.isEmpty)
            if !job.isFinished {
                Button(role: .destructive) { job.handle.cancel() } label: {
                    Label("Przerwij", systemImage: "stop.circle")
                }
            }
        }
    }
}

/// Live log of one job (appends incrementally, so long outputs stay fast).
struct JobLogView: View {
    @ObservedObject var job: Job

    var body: some View {
        LogTextView(text: job.output.isEmpty ? "(brak wyjścia)" : job.output,
                generation: job.output.isEmpty ? -1 : job.outputGeneration)
    }
}

/// Read-only monospaced text view with Find (⌘F) that appends new text instead of re-laying out everything.
struct LogTextView: NSViewRepresentable {
    let text: String
    /// Change it whenever `text` is not just `previous text + more` (a different log, or a trimmed beginning).
    var generation = 0

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.setAccessibilityLabel("Wynik działania")
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 6
        context.coordinator.reload(tv, text: text, generation: generation)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        context.coordinator.update(tv, scroll: scroll, text: text, generation: generation)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var generation = Int.min
        private var length = 0  // UTF-8 bytes shown

        static var attributes: [NSAttributedString.Key: Any] {
            [.font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
             .foregroundColor: NSColor.textColor]
        }

        func reload(_ tv: NSTextView, text: String, generation: Int) {
            tv.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.attributes))
            self.generation = generation
            length = text.utf8.count
        }

        func update(_ tv: NSTextView, scroll: NSScrollView, text: String, generation: Int) {
            let count = text.utf8.count
            if generation == self.generation && count == length { return }
            let clip = scroll.contentView
            let atBottom = clip.bounds.maxY >= (tv.frame.height - 24)
            if generation == self.generation && count > length {
                let u = text.utf8
                let tail = String(decoding: u[u.index(u.startIndex, offsetBy: length)...], as: UTF8.self)
                tv.textStorage?.append(NSAttributedString(string: tail, attributes: Self.attributes))
                length = count
            } else {
                reload(tv, text: text, generation: generation)
            }
            if atBottom { tv.scrollToEndOfDocument(nil) }
        }
    }
}

struct OutputView: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// Results of the last action started from a given section.
struct LastBatchView: View {
    @EnvironmentObject var model: AppModel
    let section: AppSection

    var body: some View {
        if let batch = model.lastBatch[section] {
            VStack(alignment: .leading, spacing: 6) {
                Text("Wynik ostatniego działania").font(.headline)
                BatchResultsView(batch: batch)
            }
            .id(batch.id)
        }
    }
}

// MARK: - File pickers

enum Pickers {
    static func files(allowFolders: Bool = true, types: [UTType]? = nil, message: String? = nil) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = allowFolders
        panel.treatsFilePackagesAsDirectories = false
        if let types { panel.allowedContentTypes = types }
        panel.message = message ?? ""
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func folder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func save(name: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Editable list of local files with drag & drop.
struct FileListEditor: View {
    @Binding var items: [URL]
    var placeholder = "Przeciągnij tutaj pliki lub foldery albo użyj „Dodaj…”."
    var types: [UTType]?
    @ViewState private var targeted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.doc")
                            .font(.title2)
                            .foregroundStyle(targeted ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                        Text(placeholder)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 70)
                } else {
                    ForEach(items, id: \.self) { url in
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable()
                                .frame(width: 20, height: 20)
                                .accessibilityHidden(true)
                            Text(url.lastPathComponent)
                                .lineLimit(1)
                            Text(url.deletingLastPathComponent().path)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                items.removeAll { $0 == url }
                            } label: {
                                Label("Usuń z listy", systemImage: "minus.circle.fill")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Usuń \(url.lastPathComponent) z listy (plik na dysku zostaje)")
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(targeted ? Color.accentColor.opacity(0.08) : Color.clear))
            .overlay(shape
                .strokeBorder(style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [5]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.5)))
            .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                for p in providers {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        if let url {
                            DispatchQueue.main.async { if !items.contains(url) { items.append(url) } }
                        }
                    }
                }
                return true
            }
            HStack {
                Button {
                    for url in Pickers.files(types: types) where !items.contains(url) { items.append(url) }
                } label: {
                    Label("Dodaj…", systemImage: "plus")
                }
                .help("Wybierz pliki lub foldery z tego Maca")
                Button {
                    items.removeAll()
                } label: {
                    Label("Wyczyść listę", systemImage: "eraser")
                }
                .disabled(items.isEmpty)
                .help("Usuwa wszystkie pozycje z listy (pliki na dysku zostają)")
                Spacer()
                if !items.isEmpty {
                    Text("Na liście: \(Polish.count(items.count, "pozycja", "pozycje", "pozycji"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Small label with a key/value pair used in the dashboard and details.
struct InfoPair: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.monospacedDigit())
        }
    }
}

/// Plain-text editor for shell code: no smart quotes/dashes or autocorrect, which would break scripts.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.delegate = context.coordinator
        tv.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if let tv = scroll.documentView as? NSTextView, tv.string != text {
            tv.string = text
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            if let tv = notification.object as? NSTextView { parent.text = tv.string }
        }
    }
}
