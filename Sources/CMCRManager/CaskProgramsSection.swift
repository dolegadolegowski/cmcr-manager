import CMCRCore
import SwiftUI

/// Aktualizacje › Programy z Homebrew: what Homebrew has on the selected Macs, per program, and the update of all or of
/// the chosen ones after a confirmation that lists what and where (AppModel+CaskPrograms.swift).
struct CaskProgramsSection: View {
    @EnvironmentObject var model: AppModel
    @Binding var confirm: ConfirmRequest?
    @ViewState private var chosen: Set<String> = []

    var body: some View {
        let machines = model.selectedMachines
        let checked = model.caskPrograms.checked(machines)
        let overview = CaskOverview(checked)
        Section {
            FormActionRow("Aktualizacja programów",
                          caption: "Najpierw sprawdza wersje i pyta o zgodę, wymieniając programy i komputery. Program otwarty "
                              + "u ucznia jest pomijany – nikomu nic nie jest zamykane. Android Studio ma osobny przycisk poniżej.") {
                TargetButton(title: "Sprawdź programy", icon: "magnifyingglass", prominent: false) {
                    model.checkCaskPrograms(on: model.selectedMachines)
                }
                TargetButton(title: "Aktualizuj wszystkie…", icon: "mug.fill", prominent: false) {
                    model.checkCaskPrograms(on: model.selectedMachines) { answers in
                        guard !answers.isEmpty else { return }
                        // Minutes may have passed: asked by the window, whatever section is on screen.
                        ask(CaskUpdatePlan(answers), title: "Zaktualizować wszystkie programy z Homebrew?", present: model.askLater)
                    }
                }
            }
            ForEach(overview.outdated) { row in outdatedRow(row) }
            if !overview.outdated.isEmpty {
                let tokens = chosen.intersection(overview.outdated.map(\.token))
                HStack {
                    Text(tokens.isEmpty ? "Zaznacz programy, które chcesz zaktualizować."
                         : "Zaznaczono: \(Polish.count(tokens.count, "program", "programy", "programów"))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Button {
                        ask(CaskUpdatePlan(checked, tokens: tokens), title: "Zaktualizować zaznaczone programy?") { confirm = $0 }
                    } label: {
                        Label("Aktualizuj zaznaczone…", systemImage: "arrow.down.app")
                    }
                    .disabled(tokens.isEmpty)
                }
            }
            if let row = overview.androidStudio {
                infoRow(row, icon: "arrow.down.circle.fill", color: .orange,
                        note: row.problem?.text ?? "aktualizuj osobnym przyciskiem w części Aktualizacje aplikacji")
            }
            ForEach(overview.blocked) { row in
                infoRow(row, icon: "nosign", color: .secondary, note: "nie do aktualizacji stąd: \(row.problem?.text ?? "")")
            }
            if !overview.current.isEmpty {
                LabeledContent("Aktualne") {
                    Text(overview.current.joined(separator: ", ")).textSelection(.enabled)
                }
            }
            ForEach(model.caskPrograms.failures(machines), id: \.host.id) { host, error in
                Label("\(host.name): nie udało się sprawdzić – \(error)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Label("Programy z Homebrew", systemImage: "mug")
        }
    }

    func outdatedRow(_ row: CaskOverview.Row) -> some View {
        Toggle(isOn: Binding(get: { chosen.contains(row.token) },
                             set: { if $0 { chosen.insert(row.token) } else { chosen.remove(row.token) } })) {
            details(row, note: "")
        }
        .toggleStyle(.checkbox)
    }

    func infoRow(_ row: CaskOverview.Row, icon: String, color: Color, note: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            details(row, note: note)
        }
        .accessibilityElement(children: .combine)
    }

    func details(_ row: CaskOverview.Row, note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.name).fontWeight(.medium)
                Text(row.versions).foregroundStyle(.secondary).monospacedDigit()
            }
            Text(row.location).font(.callout).foregroundStyle(.secondary)
            if !row.open.isEmpty { Text(row.open.capitalizedFirst).font(.callout).foregroundStyle(.orange) }
            if !note.isEmpty { Text(note.capitalizedFirst).font(.callout).foregroundStyle(.secondary) }
        }
    }

    func ask(_ plan: CaskUpdatePlan, title: String, present: (ConfirmRequest) -> Void) {
        guard !plan.isEmpty else {
            model.notice = AppNotice(title: "Nie ma programów do zaktualizowania",
                                     message: "Programy z Homebrew na sprawdzonych komputerach są aktualne albo nie da się ich zaktualizować "
                                         + "stąd – powody są na liście programów.")
            return
        }
        present(ConfirmRequest(title: title,
                               message: plan.confirmation(parallel: CaskUpdateParallel.limit(maxParallel: model.settings.maxParallel)),
                               button: "Aktualizuj", destructive: false, details: plan.lines, targets: plan.targets) {
            model.updateCaskPrograms(plan)
        })
    }
}
