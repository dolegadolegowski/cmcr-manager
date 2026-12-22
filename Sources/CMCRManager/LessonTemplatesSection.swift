import CMCRCore
import SwiftUI

/// Zajęcia › Przygotowanie: the templates of lessons and „Przygotuj komputery”.
struct PrepareLessonSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var classroom = ClassroomModel.shared
    @Binding var confirm: ConfirmRequest?

    var body: some View {
        let chosen = classroom.template
        Section {
            if classroom.config.templates.isEmpty {
                Text("Szablon to folder z plikami na jedne zajęcia. Przed lekcją aplikacja położy go na Biurku każdego ucznia, a to, co na nim było, przeniesie do folderu „\(LessonTemplate.oldFolder)”.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Szablon", selection: Binding(get: { chosen?.id }, set: { classroom.config.chosenTemplate = $0 })) {
                    ForEach(classroom.config.templates) { t in
                        Text(t.name.isEmpty ? "Bez nazwy" : t.name).tag(Optional(t.id))
                    }
                }
            }
            HStack {
                Button {
                    if let url = Pickers.folder() { classroom.addTemplate(folder: url) }
                } label: {
                    Label("Nowy szablon…", systemImage: "plus")
                }
                .help("Wybierz na tym Macu folder z plikami na zajęcia")
                if let chosen {
                    Button {
                        confirm = ConfirmRequest(
                            title: "Usunąć szablon „\(chosen.name)”?",
                            message: "Zniknie tylko z listy szablonów. Folder z plikami na tym Macu i pliki na iMakach zostaną.",
                            button: "Usuń szablon", targets: []) { classroom.removeTemplate(chosen.id) }
                    } label: {
                        Label("Usuń szablon…", systemImage: "minus")
                    }
                    .help("Usuń wybrany szablon z listy")
                }
            }
        } header: {
            Label("Szablony zajęć", systemImage: "doc.on.doc")
        }
        if let chosen { TemplateEditor(template: binding(chosen), confirm: $confirm) }
    }

    private func binding(_ t: LessonTemplate) -> Binding<LessonTemplate> {
        Binding(get: { classroom.config.templates.first { $0.id == t.id } ?? t },
                set: { new in
                    guard let i = classroom.config.templates.firstIndex(where: { $0.id == t.id }) else { return }
                    classroom.config.templates[i] = new
                })
    }
}

private struct TemplateEditor: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var classroom = ClassroomModel.shared
    @Binding var template: LessonTemplate
    @Binding var confirm: ConfirmRequest?

    var body: some View {
        let files = template.items()
        Section {
            TextField("Nazwa szablonu", text: $template.name, prompt: Text("np. 3A – pierwsza gra"))
            LabeledContent("Folder z plikami") {
                HStack {
                    Text(describe(files))
                        .foregroundStyle(problem(files) == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Button("Wybierz…") {
                        if let url = Pickers.folder() { template.folder = url.path }
                    }
                    .help("Wybierz folder na tym Macu; jego zawartość dostanie każdy uczeń")
                }
            }
            TextField(text: $template.desktopName, prompt: Text(defaultName)) {
                Text("Folder na Biurku")
                Text("Pod tą nazwą zobaczą go uczniowie.")
            }
            Toggle(isOn: $template.wake) {
                StepLabel(.wake, "Obudź komputery i poczekaj, aż będą gotowe",
                          caption: "Uśpione komputery dostaną sygnał budzenia przez sieć (Wake-on-LAN).")
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reszta Biurka trafi do „\(LessonTemplate.oldFolder)/<data i godzina>”. Nic nie jest usuwane.")
                    if model.selection.isEmpty { SelectFirstHint() }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    confirm = classroom.prepareConfirmation(model, template, targets: model.selectedMachines)
                } label: {
                    Label(LessonScope.buttonTitle("Przygotuj komputery", chosen: model.selectedMachines.count, of: model.machines.count) + "…",
                          systemImage: "menubar.dock.rectangle")
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(targetCount == 0 || problem(files) != nil || classroom.run.map { !$0.finished } ?? false)
                .help(help(files))
            }
        } header: {
            Label("Przygotuj komputery do zajęć", systemImage: "menubar.dock.rectangle")
        } footer: {
            Text("Zrób to, zanim uczniowie zaczną pracę. Na koniec lekcji aplikacja zbierze razem z folderem cmcr także Biurko (bez folderu „\(LessonTemplate.oldFolder)”).")
                .foregroundStyle(.secondary)
        }
    }

    private var defaultName: String {
        var t = template
        t.desktopName = ""
        return t.folderOnDesktop
    }

    private var targetCount: Int { template.wake ? model.selectedMachines.count : model.actionTargets.count }

    private func problem(_ files: Result<[URL], LessonMaterials.Problem>) -> String? {
        if case .failure(let p) = files { return p.message }
        return nil
    }

    private func describe(_ files: Result<[URL], LessonMaterials.Problem>) -> String {
        switch files {
        case .success(let items):
            return "\((template.folder as NSString).abbreviatingWithTildeInPath) – \(Polish.count(items.count, "element", "elementy", "elementów"))"
        case .failure(let p): return p.message
        }
    }

    private func help(_ files: Result<[URL], LessonMaterials.Problem>) -> String {
        if model.selection.isEmpty { return "Najpierw zaznacz komputery na liście." }
        if let p = problem(files) { return p }
        if targetCount == 0 { return "Wszystkie zaznaczone komputery są niedostępne – włącz budzenie albo odśwież stan komputerów." }
        return "Przygotuje Biurka \(Polish.onComputers(targetCount)) – najpierw poprosi o potwierdzenie."
    }
}
