import AppKit
import CMCRCore
import SwiftUI

// MARK: - Search field

/// Native search field (magnifier, clear button, Esc clears) usable inside lists and panes.
struct NativeSearchField: NSViewRepresentable {
    let prompt: String
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        field.controlSize = .regular
        field.setAccessibilityLabel(prompt)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: NativeSearchField
        init(_ parent: NativeSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { parent.text = field.stringValue }
        }
    }
}

// MARK: - ActionToast

/// „Uruchomiono … na 6 komputerach” right after an action starts, „Wysłano pliki: 14 komputerów” when it ends well.
struct ActionToastOverlay: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let toast = model.toast {
                ActionToastView(toast: toast) { model.toast = nil }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, 36)
                    .padding(.horizontal, 12)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.3), value: model.toast)
    }
}

/// Actions that failed, below the page of the main window until closed: they take room of their own, so they neither
/// cover the results nor get covered by the next message. Only the newest are shown, the others as a number.
struct FailureToasts: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let shown = 2

    var body: some View {
        let failures = model.failureToasts
        let hidden = failures.dropLast(Self.shown)
        VStack(spacing: 6) {
            if let newestHidden = hidden.last {
                HStack(spacing: 10) {
                    Text("Wcześniejsze działania z błędami: \(hidden.count)")
                        .foregroundStyle(.secondary)
                    Button("Otwórz Zadania") { model.showJobs(newestHidden.batchID) }
                    Button("Zamknij wszystkie") { model.closeFailureToasts() }
                        .help("Zamyka powiadomienia o błędach – wyniki zostają w dziale Zadania")
                }
                .controlSize(.small)
            }
            ForEach(failures.suffix(Self.shown)) { toast in
                ActionToastView(toast: toast) { model.closeFailureToasts([toast.id]) }
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, failures.isEmpty ? 0 : 8)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .default, value: failures)
    }
}

private struct ActionToastView: View {
    @EnvironmentObject var model: AppModel
    let toast: ActionToast
    let close: () -> Void

    private var color: Color {
        switch toast.kind {
        case .success: return .green
        case .failure: return .red
        case .info: return toast.icon.hasPrefix("exclamationmark") ? .orange : .accentColor
        }
    }

    /// The Macs „Powtórz na nieudanych” runs on, as in the results box.
    private var retryable: (batch: Batch, machines: [Machine])? {
        guard toast.kind == .failure, let batch = model.batch(toast.batchID), batch.rerun != nil else { return nil }
        let machines = batch.retryableMachines
        return machines.isEmpty ? nil : (batch, machines)
    }

    var body: some View {
        // In a narrow column the buttons go under the text.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                message
                buttons
                closeButton
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    message
                    closeButton
                }
                HStack(spacing: 10) { buttons }
            }
        }
        .modifier(ToastBackground(failure: toast.kind == .failure))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var message: some View {
        Image(systemName: toast.icon)
            .foregroundStyle(color)
            .imageScale(.large)
            .accessibilityHidden(true)
        Text(toast.message)
            .lineLimit(toast.kind == .failure ? 3 : 2)
            .frame(maxWidth: 460, alignment: .leading)
            .help(toast.message)
    }

    @ViewBuilder private var buttons: some View {
        if let previous = toast.previousSelection {
            Button("Przywróć poprzednie zaznaczenie (\(previous.count))") { model.restoreSelection(previous) }
                .help("Zaznacz znowu komputery, które były zaznaczone przed tą zmianą")
        }
        if let id = toast.batchID, model.section != .jobs || model.focusedBatchID != id {
            Button("Pokaż") {
                close()
                model.showJobs(id)
            }
            .help("Otwiera wyniki z każdego komputera w dziale Zadania")
        }
        if let (batch, machines) = retryable {
            // A confirmed action asks again; the toast goes away once it is really repeated (`failureHandled`).
            Button("Powtórz na nieudanych\(batch.confirmation == nil ? "" : "…")") { model.retry(batch, on: machines) }
                .help("Uruchamia to samo jeszcze raz \(Polish.onComputers(machines.count)): "
                      + machines.map(\.name).joined(separator: ", "))
        }
    }

    private var closeButton: some View {
        Button(action: close) {
            Label("Zamknij", systemImage: "xmark")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Zamknij powiadomienie")
    }
}

private struct ToastBackground: ViewModifier {
    let failure: Bool

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: failure ? 10 : 20, style: .continuous)
        let padded = content.padding(.horizontal, 14).padding(.vertical, 10)
        if failure {
            padded
                .background(Color.red.opacity(0.08), in: shape)
                .overlay(shape.strokeBorder(Color.red.opacity(0.5)))
        } else if #available(macOS 26, *) {
            padded.glassEffect(.regular, in: shape)
        } else {
            padded
                .background(.regularMaterial, in: shape)
                .overlay(shape.stroke(Color.secondary.opacity(0.2)))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        }
    }
}

// MARK: - Toolbar activity

/// Toolbar item: spinner with the number of running jobs and a popover of current/recent operations.
struct ActivityToolbarButton: View {
    @EnvironmentObject var model: AppModel
    @ViewState private var showing = false

    var body: some View {
        let running = model.runningJobCount
        Button {
            showing.toggle()
        } label: {
            let title = running > 0 ? "W toku: \(running)" : "Aktywność"
            let symbol = running > 0 ? "hourglass" : "list.bullet.rectangle"
            if model.unseenFailures.isEmpty {
                Label(title, systemImage: symbol)
            } else {
                Label {
                    Text(title)
                } icon: {
                    Image(nsImage: FailureBadge.toolbarImage(symbol: symbol, count: model.unseenFailures.count))
                }
            }
        }
        .help([running > 0 ? "W toku: \(Polish.jobs(running)). Kliknij, aby zobaczyć postęp lub przerwać."
                           : "Ostatnie działania i ich wyniki", model.unseenFailuresText].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityLabel([running > 0 ? "Działania w toku: \(running)" : "Ostatnie działania", model.unseenFailuresText]
            .compactMap { $0 }.joined(separator: ". "))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ActivityPopover(close: { showing = false })
                .environmentObject(model)
        }
    }
}

private struct ActivityPopover: View {
    @EnvironmentObject var model: AppModel
    let close: () -> Void
    /// Older failures nobody has looked at are listed too, and stay listed once they count as seen.
    @ViewState private var older: Set<UUID> = []

    static let recent = 8

    private var shown: [Batch] {
        model.batches.enumerated().filter { $0.offset < Self.recent || older.contains($0.element.id) }.map(\.element)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Ostatnie działania").font(.headline).padding([.horizontal, .top], 14).padding(.bottom, 6)
            if model.batches.isEmpty {
                Text("W tej sesji nie uruchomiono jeszcze żadnego działania. Wcześniejsze wyniki są w historii zadań.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { batch in
                            ActivityRow(batch: batch) {
                                close()
                                model.showJobs(batch.id)
                            }
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
            HStack {
                Spacer()
                Button {
                    close()
                    model.showJobs(nil)
                } label: {
                    Label("Otwórz Zadania", systemImage: AppSection.jobs.icon)
                }
            }
            .padding(10)
        }
        .frame(width: 380)
        .onChange(of: model.unseenFailures, initial: true) { _, unseen in
            guard !unseen.isEmpty else { return }
            older.formUnion(unseen)
            model.failuresSeen(unseen)
        }
    }
}

private struct ActivityRow: View {
    @ObservedObject var batch: Batch
    let open: () -> Void

    /// „38% · 38,4 MB/s · ok. 1 min 05 s”.
    static func transferCaption(_ t: TransferTotals) -> String {
        var parts = ["\(t.percent)%"]
        if let r = t.bytesPerSecond { parts.append(TransferText.rate(r)) }
        if let e = t.eta { parts.append(TransferText.eta(e)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            BatchStatusIcon(batch: batch)
            VStack(alignment: .leading, spacing: 2) {
                Text(batch.title).lineLimit(1)
                if batch.finished {
                    BatchCounts(batch: batch).font(.caption)
                } else if let totals = batch.transferTotals, totals.total > 0 {
                    // Files on their way: bytes of the whole batch, speed and time left.
                    ProgressView(value: totals.fraction)
                        .controlSize(.small)
                    Text(Self.transferCaption(totals))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    ProgressView(value: Double(batch.completed), total: Double(max(1, batch.jobs.count)))
                        .controlSize(.small)
                }
            }
            Spacer()
            if !batch.finished {
                Button(role: .destructive) { batch.cancel() } label: {
                    Label("Przerwij", systemImage: "stop.circle")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Przerwij „\(batch.title)”")
            }
            Button(action: open) {
                Label("Pokaż", systemImage: "chevron.right")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Pokaż wyniki")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }
}

/// A status bar entry for one running change (Przeglądarka plików): a spinner and its text, or – while it sends
/// files – a bar that fills and „Wysyłanie „X”… – 45% · 11,3 MB/s · ok. 7 s”.
struct ActivityTransferStatus: View {
    @ObservedObject var job: Job
    let text: String

    var body: some View {
        if let t = job.transfer, t.isSending {
            ProgressView(value: t.fraction)
                .controlSize(.small)
                .frame(width: 120)
            Text(Self.line(text, t))
                .monospacedDigit()
        } else {
            ProgressView().controlSize(.small)
            Text(job.transfer.map { Self.caption(text, $0) } ?? text)
        }
    }

    /// The text beside the spinner: „Wysyłanie „X”… – Pakowanie… 1,2 GB” while something is on its way, the plain text
    /// once the upload is done or stopped (przegląd LAB-12).
    static func caption(_ text: String, _ t: TransferProgress) -> String {
        t.isActive ? "\(text) – \(t.shortText)" : text
    }

    static func line(_ text: String, _ t: TransferProgress) -> String {
        var parts = ["\(t.percent)%"]
        if let r = t.bytesPerSecond { parts.append(TransferText.rate(r)) }
        if let e = t.eta { parts.append(TransferText.eta(e)) }
        return text + " – " + parts.joined(separator: " · ")
    }
}

/// Circular progress while running, then the overall result.
struct BatchStatusIcon: View {
    @ObservedObject var batch: Batch

    var body: some View {
        Group {
            if !batch.finished {
                ProgressView(value: Double(batch.completed), total: Double(max(1, batch.jobs.count)))
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            } else {
                BatchOutcomeIcon(outcome: outcome)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityElement()
        .accessibilityLabel(accessibility)
    }

    var outcome: BatchOutcome {
        BatchOutcome(succeeded: batch.succeeded, failed: batch.failed, cancelled: batch.cancelled, skipped: batch.skipped)
    }

    var accessibility: String {
        if !batch.finished { return "W toku: \(batch.completed) z \(batch.jobs.count)" }
        return "\(outcome.label): gotowe \(batch.succeeded), błędy \(batch.failed)"
    }
}

extension BatchOutcome {
    var label: String {
        switch self {
        case .failed: return "Z błędami"
        case .nothingRan: return "Nie uruchomiono (pominięte lub przerwane)"
        case .partial: return "Częściowo (część pominięta lub przerwana)"
        case .succeeded: return "Zakończono pomyślnie"
        }
    }
}

/// Status symbol of a finished batch – the same in the live list and in the history.
struct BatchOutcomeIcon: View {
    let outcome: BatchOutcome

    var body: some View {
        switch outcome {
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .nothingRan: Image(systemName: "forward.end.circle").foregroundStyle(.gray)
        case .partial: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}

// MARK: - Missing password

/// Banner on action pages when no administrator password is stored (sudo operations would fail).
struct PasswordBanner: View {
    @EnvironmentObject var model: AppModel
    @ViewState private var editing = false

    var body: some View {
        // Side by side when there is room; in a narrow column (e.g. next to the inspector) the button goes below.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                icon
                texts.frame(minWidth: 300, idealWidth: 380, maxWidth: .infinity, alignment: .leading)
                button
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    icon
                    texts
                }
                button.padding(.leading, 30)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $editing) {
            MissingPasswordSheet().environmentObject(model)
        }
    }

    var icon: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.title3)
            .foregroundStyle(.orange)
            .accessibilityHidden(true)
    }

    var texts: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Nie zapisano hasła administratora")
                .font(.callout.weight(.semibold))
            Text("Bez niego instalowanie programów, aktualizacje i inne działania wymagające uprawnień administratora nie zadziałają.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var button: some View {
        Button {
            editing = true
        } label: {
            Label("Wpisz hasło…", systemImage: "key.fill")
        }
        .fixedSize()
        .help("Zapisz hasło kont administratorów (imacNN) w Pęku kluczy tego Maca")
    }

    /// Sections where the window does not put the banner above the page: Konfiguracja asks for the password
    /// itself, and the dashboard shows it above its table only (not across the inspector).
    static let notAbove: Set<AppSection> = [.setup, .dashboard]

    /// Only when some Mac really has no password: a lab where every iMac has its own one needs no shared password
    /// (AUDIT KON-09).
    static func isNeeded(_ model: AppModel) -> Bool {
        !model.hasSharedPassword && (ProcessInfo.processInfo.environment["CMCR_PASSWORD"] ?? "").isEmpty
            && model.machines.contains { $0.usesSharedPassword || model.ownPasswordMissing($0) }
    }
}

struct MissingPasswordSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var password = ""

    var body: some View {
        Form {
            Section {
                SecureField("Hasło", text: $password, prompt: Text("Hasło kont administracyjnych (imacNN)"))
            } header: {
                Text("Hasło administratora")
            } footer: {
                Text("Zapisywane w Pęku kluczy tego Maca. Wspólne dla wszystkich komputerów, które nie mają własnego hasła (Konfiguracja › Komputery).")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Anuluj") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Zapisz") {
                    model.setSharedPassword(password)
                    dismiss()
                }
                .disabled(password.isEmpty)
            }
        }
    }
}

// MARK: - Groups

/// Menu items toggling membership of `ids` in every existing group, plus "Nowa grupa…".
struct GroupMembershipMenu: View {
    @EnvironmentObject var model: AppModel
    let ids: Set<UUID>
    var newGroup: (() -> Void)?

    var body: some View {
        let members = model.machines.filter { ids.contains($0.id) }
        ForEach(model.groups, id: \.self) { group in
            let inGroup = !members.isEmpty && members.allSatisfy { $0.isMember(of: group) }
            Toggle(group, isOn: Binding(
                get: { inGroup },
                set: { on in
                    if on { HostGroups.add(group, to: ids, in: &model.machines) }
                    else { HostGroups.remove(group, from: ids, in: &model.machines) }
                }))
        }
        if let newGroup {
            if !model.groups.isEmpty { Divider() }
            Button(action: newGroup) { Label("Nowa grupa…", systemImage: "plus") }
        } else if model.groups.isEmpty {
            Text("Brak grup – utwórz je w Konfiguracji › Komputery")
        }
    }
}

/// Asks for a group name; used to create a group from a set of hosts or to rename one.
struct GroupNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    var initial = ""
    let save: (String) -> Void
    @ViewState private var name = ""

    var body: some View {
        Form {
            Section {
                TextField("Nazwa", text: $name, prompt: Text("np. Rząd 1, Pracownia B, 3A"))
                    .onSubmit(commit)
            } header: {
                Text(title)
            } footer: {
                Text("Grupy pozwalają jednym kliknięciem zaznaczać lub filtrować komputery (np. rząd ławek, klasa).")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { name = initial }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Anuluj") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Zapisz", action: commit)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        save(trimmed)
        dismiss()
    }
}
