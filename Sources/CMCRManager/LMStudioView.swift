import CMCRCore
import SwiftUI

/// Instalacja › LM Studio: local language models on the student account of the checked Macs (the account from the
/// settings, LM Studio's default models folder). Per Mac: LM Studio and its version, lms, downloaded models, the loaded
/// model, the server, chip/RAM/free space and whether the chosen model fits. Actions: download (each iMac from the
/// internet, at most 3 at once), send a model one Mac has to the others, load/unload, start/stop the local server (this Mac only), remove a model.
struct LMStudioSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var panel: LMStudioPanel
    @ViewState private var modelText = ""
    @ViewState private var quantization = ""
    @ViewState private var sizeText = ""
    /// The size in the field came from „Proponowane” for this model (it goes when another model is typed).
    @ViewState private var suggestedSize: SuggestedSize?
    @ViewState private var contextText = String(LMStudio.defaultContext)
    @ViewState private var gpu = "max"
    @ViewState private var allowTight = false
    @ViewState private var portText = String(LMStudio.defaultPort)
    @ViewState private var confirm: ConfirmRequest?
    @ViewState private var editingList = false
    /// „Roześlij model…”: the chosen source and model folder (empty: the first one).
    @ViewState private var originID = ""
    @ViewState private var sendFolder = ""

    /// A size „Proponowane” wrote into the size field, and for which model.
    struct SuggestedSize: Equatable {
        let key: String
        let text: String
    }

    /// The size field after the model field changed: a size from „Proponowane” belongs to its model only – another
    /// model clears it (then the list's size of that model, or unknown, counts). A size the teacher typed stays.
    static func afterModelChange(model: String, size: String, filled: SuggestedSize?) -> (size: String, filled: SuggestedSize?) {
        guard let filled, size == filled.text else { return (size, nil) }
        if model.trimmingCharacters(in: .whitespaces).lowercased() == filled.key.lowercased() { return (size, filled) }
        return ("", nil)
    }

    /// One row of the table: a checked Mac and what is known about it.
    struct Row: Identifiable {
        let machine: Machine
        let state: LMStudioHostState?
        let loading: Bool
        let error: String?
        let fit: LMStudioDecision?
        var id: UUID { machine.id }
    }

    var body: some View {
        let machines = model.selectedMachines
        let ref = try? LMStudioModelRef(modelText, quantization: quantization)
        let rows = Self.rows(machines, panel: panel, ref: ref, sizeBytes: sizeBytes(ref), allowTight: allowTight)
        let checked = rows.filter { $0.state != nil }.count
        let loading = rows.filter(\.loading).count
        let failed = rows.compactMap { r in r.error.map { (r.machine.name, $0) } }
        return Section {
            FormActionRow("Stan LM Studio na zaznaczonych komputerach",
                          caption: loading > 0 ? "Sprawdzanie \(Polish.onComputers(loading))…"
                              : checked == 0 ? "Sprawdź: wersja LM Studio, lms, pobrane i załadowane modele, serwer, procesor, pamięć i wolne miejsce."
                              : "Sprawdzono \(Polish.computers(checked)). Konto: \(model.settings.studentUser) (z Ustawień).") {
                TargetButton(title: "Przygotuj LM Studio", icon: "wrench.and.screwdriver", prominent: false) {
                    model.runLMStudio("LM Studio: przygotowanie lms", on: model.selectedMachines) { [student] _ in
                        Scripts.lmStudioPrepare(studentUser: student)
                    }
                }
                .help("Udostępnia lms na koncie ucznia (lms bootstrap) i uruchamia usługę LM Studio w tle (lms daemon up).")
                TargetButton(title: checked == 0 ? "Sprawdź stan LM Studio" : "Odśwież stan LM Studio", icon: "arrow.clockwise",
                             prominent: false) {
                    model.refreshLMStudio(machines)
                }
            }
            ForEach(failed.prefix(4), id: \.0) { name, error in
                Label("\(name): \(error)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            if failed.count > 4 {
                Text("… i \(Polish.computers(failed.count - 4)) z błędem").font(.callout).foregroundStyle(.secondary)
            }
            if checked > 0 || loading > 0 {
                table(rows).frame(height: min(320, CGFloat(80 + 28 * rows.count)))
            }
            modelChooser(ref)
            if let ref, checked > 0 {
                Text(Self.downloadPlan(ref, sizeBytes: sizeBytes(ref), machines: machines, states: panel.states,
                                       allowTight: allowTight).summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FormActionRow("Pobieranie modelu",
                          caption: "Każdy komputer pobiera z internetu sam, najwyżej 3 naraz. Komputery z Intelem, z za małą "
                              + "pamięcią lub miejscem są pomijane, już pobrany model – też.") {
                TargetButton(title: "Pobierz model", icon: "arrow.down.circle") { download() }
                    .disabled(ref == nil)
            }
            sendRow
            FormActionRow("Model w pamięci", caption: "Ładowanie z długością kontekstu i akceleracją GPU podanymi wyżej.") {
                TargetButton(title: "Usuń model…", icon: "trash", role: .destructive, prominent: false) { remove() }
                    .disabled(ref == nil)
                TargetButton(title: "Wyładuj wszystkie", icon: "eject", prominent: false) {
                    model.runLMStudio("LM Studio: wyładowanie modeli", on: model.selectedMachines) { [student] _ in
                        Scripts.lmStudioUnload(studentUser: student)
                    }
                }
                TargetButton(title: "Załaduj model", icon: "memorychip", prominent: false) { load() }
                    .disabled(ref == nil || context == nil || LMStudioGPU.parse(gpu) == nil)
            }
            serverRow
        } header: {
            Label("LM Studio – lokalne modele językowe", systemImage: "brain")
        } footer: {
            FormSectionNote("LM Studio działa na koncie ucznia z Ustawień, modele są w jego domyślnym folderze (~/.lmstudio/models). "
                            + "Tylko Maki z Apple silicon. Ocena „zmieści się” jest szacunkowa: model z kontekstem do ok. 2/3 pamięci RAM. "
                            + "Modele mają po kilka GB – pobieranie na wielu komputerach obciąża internet szkoły. Zainstaluj najpierw "
                            + "LM Studio (Homebrew: lm-studio).")
        }
        .sheet(isPresented: $editingList) {
            LMStudioListEditor(panel: panel)
        }
        .confirmation($confirm)
    }

    var student: String { model.settings.studentUser }
    var context: Int? { try? LMStudio.context(contextText) }

    /// The download size: the field (GB), otherwise the list „Proponowane”, otherwise unknown.
    func sizeBytes(_ ref: LMStudioModelRef?) -> Int64? {
        if let gb = Double(sizeText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), gb > 0 {
            return Int64(gb * 1_000_000_000)
        }
        return ref.flatMap { LMStudioCatalog.find($0.key, in: panel.suggestions)?.sizeBytes }
    }

    /// Which Macs „Pobierz model” downloads to. A download is judged at LM Studio's default context (as `cmcrctl lms
    /// get`), the same in the table, the summary under the chooser and the action; the „Długość kontekstu” field is
    /// for loading only.
    static func downloadPlan(_ ref: LMStudioModelRef, sizeBytes: Int64?, machines: [Machine], states: [UUID: LMStudioHostState],
                             allowTight: Bool) -> LMStudioPlan {
        LMStudioPlan.make(ref, sizeBytes: sizeBytes, context: LMStudio.defaultContext, machines: machines, states: states,
                          download: true, allowTight: allowTight)
    }

    /// The table: per Mac its state and the column „Dopasowanie” – the decision of downloadPlan.
    static func rows(_ machines: [Machine], panel: LMStudioPanel, ref: LMStudioModelRef?, sizeBytes: Int64?,
                     allowTight: Bool) -> [Row] {
        let plan = ref.map { downloadPlan($0, sizeBytes: sizeBytes, machines: machines, states: panel.states, allowTight: allowTight) }
        return machines.enumerated().map { i, m in
            Row(machine: m, state: panel.states[m.id], loading: panel.loading.contains(m.id), error: panel.errors[m.id],
                fit: plan?.decisions[i].decision)
        }
    }

    // MARK: Table

    func table(_ rows: [Row]) -> some View {
        Table(rows) {
            TableColumn("Komputer") { r in
                HStack(spacing: 4) {
                    Text(r.machine.name)
                    if r.loading { ProgressView().controlSize(.small) }
                }
            }
            .width(min: 70, ideal: 90)
            TableColumn("Procesor i pamięć") { r in Text(r.state?.hardwareText ?? "—").foregroundStyle(.secondary) }
                .width(min: 90, ideal: 120)
            TableColumn("Wolne") { r in
                Text(r.state?.diskFreeKB.map { LMStudio.gb($0 * 1024) } ?? "—").monospacedDigit()
            }
            .width(min: 50, ideal: 60)
            TableColumn("LM Studio") { r in
                if let s = r.state {
                    Text(s.appInstalled ? (s.appVersion.isEmpty ? "jest" : s.appVersion) : "brak")
                        .foregroundStyle(s.appInstalled ? Color.primary : Color.orange)
                        .help(s.appInstalled ? "LM Studio \(s.appVersion)" : "Zainstaluj: Instalacja › Homebrew, pakiet lm-studio (aplikacja).")
                } else { Text("—") }
            }
            .width(min: 60, ideal: 70)
            TableColumn("lms") { r in
                if let s = r.state {
                    Text(s.cli ? (s.service == false ? "usługa wyłączona" : "gotowe") : "nieprzygotowane")
                        .foregroundStyle(s.cli && s.service != false ? Color.primary : Color.orange)
                        .help(s.cli ? "lms na koncie \(s.account)" : "Użyj „Przygotuj LM Studio” albo uruchom raz LM Studio na koncie ucznia.")
                } else { Text("—") }
            }
            .width(min: 70, ideal: 100)
            TableColumn("Pobrane modele") { r in
                if let s = r.state {
                    Text(s.models.isEmpty ? "brak" : "\(s.models.count) · \(LMStudio.gb(s.modelsBytes))")
                        .help(([s.modelsFromFolder ? "Odczytane z folderu (lms nie działa):" : "Pobrane modele:"]
                               + s.models.map { "\($0.key) – \(LMStudio.gb($0.sizeBytes))" } + s.warnings).joined(separator: "\n"))
                } else { Text("—") }
            }
            .width(min: 80, ideal: 110)
            TableColumn("Załadowany") { r in Text(r.state?.loadedText ?? "—").lineLimit(1).help(r.state?.loadedText ?? "") }
                .width(min: 80, ideal: 140)
            TableColumn("Serwer") { r in Text(r.state?.serverText ?? "—") }
                .width(min: 60, ideal: 80)
            TableColumn("Dopasowanie") { r in
                if let d = r.fit {
                    Text(Self.fitLabel(d)).foregroundStyle(Self.fitColor(d)).help(Self.fitHelp(d))
                } else { Text("—").foregroundStyle(.secondary) }
            }
            .width(min: 90, ideal: 120)
        }
    }

    static func fitLabel(_ d: LMStudioDecision) -> String {
        switch d {
        case .already: return "Już pobrany"
        case .run(let f), .skip(let f): return f.verdict.label
        }
    }

    static func fitHelp(_ d: LMStudioDecision) -> String {
        switch d {
        case .already: return "Ten model jest już na tym komputerze."
        case .run(let f), .skip(let f): return f.reason
        }
    }

    static func fitColor(_ d: LMStudioDecision) -> Color {
        switch d {
        case .already: return .secondary
        case .run(let f), .skip(let f):
            switch f.verdict {
            case .fits: return .green
            case .tight: return .orange
            case .tooBig, .noDisk: return .red
            case .unsupported, .unknownSize, .notChecked, .notDownloaded: return .secondary
            }
        }
    }

    // MARK: Model chooser

    func modelChooser(_ ref: LMStudioModelRef?) -> some View {
        let downloaded = Array(Set(model.selectedMachines.compactMap { panel.states[$0.id] }.flatMap { $0.models.map(\.key) })).sorted()
        return Group {
            LabeledContent {
                HStack(spacing: 8) {
                    TextField("Model", text: $modelText, prompt: Text("qwen/qwen3-4b albo https://huggingface.co/…"))
                        .labelsHidden()
                        .onChange(of: modelText) { _, new in
                            (sizeText, suggestedSize) = Self.afterModelChange(model: new, size: sizeText, filled: suggestedSize)
                        }
                    Menu {
                        ForEach(panel.suggestions) { s in
                            Button(s.title) {
                                let text = String(format: "%.1f", s.sizeGB).replacingOccurrences(of: ".", with: ",")
                                suggestedSize = SuggestedSize(key: s.key, text: text)
                                modelText = s.key
                                sizeText = text
                            }
                        }
                        Divider()
                        Button("Edytuj listę…") { editingList = true }
                    } label: {
                        Text("Proponowane")
                    }
                    .fixedSize()
                    if !downloaded.isEmpty {
                        Menu {
                            ForEach(downloaded, id: \.self) { key in
                                Button(key) { modelText = key; sizeText = ""; suggestedSize = nil }
                            }
                        } label: {
                            Text("Pobrane")
                        }
                        .fixedSize()
                    }
                }
            } label: {
                Text("Model")
                Text(modelText.isEmpty || ref != nil ? "Klucz LM Studio albo adres repozytorium Hugging Face."
                     : "To nie wygląda na model LM Studio (np. qwen/qwen3-4b).")
            }
            HStack(spacing: 16) {
                TextField("Kwantyzacja", text: $quantization, prompt: Text("np. q4_k_m (opcjonalnie)"))
                TextField("Rozmiar (GB)", text: $sizeText, prompt: Text("z listy albo wpisz"))
                    .help("Rozmiar do pobrania – do oceny, czy model zmieści się w pamięci i na dysku.")
            }
            HStack(spacing: 16) {
                TextField("Długość kontekstu", text: $contextText, prompt: Text("4096"))
                    .font(.body.monospacedDigit())
                Picker("Akceleracja GPU", selection: $gpu) {
                    Text("Maksymalna").tag("max")
                    Text("Połowa").tag("0.5")
                    Text("Wyłączona").tag("off")
                }
                .fixedSize()
            }
            Toggle(isOn: $allowTight) {
                Text("Także komputery „na granicy”")
                Text("Model powyżej ok. 2/3 pamięci RAM: część pracy na procesorze, wolniej, a uczniowi zostaje mało pamięci.")
            }
        }
    }

    // MARK: Actions

    func download() {
        guard let ref = try? LMStudioModelRef(modelText, quantization: quantization) else { return }
        let size = sizeBytes(ref)
        let plan = Self.downloadPlan(ref, sizeBytes: size, machines: model.actionTargets, states: panel.states, allowTight: allowTight)
        guard !plan.run.isEmpty else {
            model.reportFailure("Nie pobrano modelu \(ref.key)", hint: plan.summary)
            return
        }
        let total = size.map { " (razem z internetu ok. \(LMStudio.gb($0 * Int64(plan.run.count))))" } ?? ""
        let each = size.map { "Każdy komputer pobierze ok. \(LMStudio.gb($0))\(total), najwyżej 3 naraz – to obciąży internet szkoły. " }
            ?? "Rozmiar nieznany – każdy komputer sprawdzi tylko zapas miejsca na dysku. "
        let student = student
        confirm = ConfirmRequest(title: "Pobrać \(ref.key) na konto „\(student)”?", message: each + plan.summary,
                                 button: "Pobierz", destructive: false, targets: plan.run) {
            model.runLMStudio("LM Studio: pobieranie \(ref.key)", on: plan.run, maxParallel: LMStudio.downloadParallel) { _ in
                Scripts.lmStudioGet(ref, sizeBytes: size, studentUser: student)
            }
        }
    }

    // MARK: Sending a model from one Mac to the others

    var sendRow: some View {
        let origins = LMStudioOrigin.all(model.machines, states: panel.states, local: panel.local)
        let origin = origins.first { $0.id == originID } ?? origins.first
        let chosen = origin?.models.first { $0.folder == sendFolder } ?? origin?.models.first
        return Group {
            FormActionRow("Rozsyłanie modelu",
                          caption: origins.isEmpty
                              ? "Model, który ma już jeden komputer, można rozesłać bez internetu. Najpierw „Sprawdź stan LM Studio”."
                              : "Model z jednego komputera trafia raz na ten Mac i dalej w sieci szkoły (najwyżej na 3 komputery naraz). "
                                  + "Każdy komputer sprawdza sumy SHA-256; ten sam model jest pomijany.") {
                TargetButton(title: "Roześlij model…", icon: "arrow.triangle.branch", prominent: false) {
                    if let origin, let chosen { send(chosen, from: origin) }
                }
                .disabled(chosen == nil)
            }
            if let origin, let chosen {
                HStack(spacing: 16) {
                    Picker("Źródło", selection: Binding(get: { origin.id }, set: { originID = $0; sendFolder = "" })) {
                        ForEach(origins) { Text($0.name).tag($0.id) }
                    }
                    .fixedSize()
                    Picker("Model do rozesłania", selection: Binding(get: { chosen.folder }, set: { sendFolder = $0 })) {
                        ForEach(origin.models, id: \.folder) { m in
                            Text("\(m.folder) – \(LMStudio.gb(m.sizeBytes))").tag(m.folder)
                        }
                    }
                }
            }
        }
    }

    func send(_ chosen: LMStudioModel, from origin: LMStudioOrigin) {
        let targets = model.actionTargets.filter { $0.id != origin.machine?.id }
        let bytes = chosen.sizeBytes > 0 ? chosen.sizeBytes : nil
        let decisions = targets.map { m in
            (name: m.name, decision: LMStudioDecision.decideSend(bytes: bytes, state: panel.states[m.id], allowTight: allowTight))
        }
        let run = zip(targets, decisions).filter { $0.1.decision.runs }.map(\.0)
        let summary = LMStudioDecision.summary(decisions, download: true).replacingOccurrences(of: "Pobieranie", with: "Wysyłanie")
        guard !run.isEmpty else {
            model.reportFailure("Nie rozesłano modelu \(chosen.folder)", hint: targets.isEmpty
                                ? "Zaznacz komputery inne niż źródło (\(origin.name))." : summary)
            return
        }
        let estimate = ShareEstimate(bytes: bytes, computers: run.count, speeds: model.measuredSpeeds(run))
        let allowTight = allowTight
        confirm = ConfirmRequest(title: "Rozesłać \(chosen.folder) na konto „\(student)”?",
                                 message: "Źródło: \(origin.name). \(ShareEstimate.nothingFromInternet) \(estimate.sending) \(summary)",
                                 button: "Roześlij", destructive: false, targets: run) {
            model.sendLMStudioModel(chosen, from: origin, to: run, allowTight: allowTight)
        }
    }

    func load() {
        guard let ref = try? LMStudioModelRef(modelText, quantization: quantization), let context,
              let gpu = LMStudioGPU.parse(gpu) else { return }
        let plan = LMStudioPlan.make(ref, sizeBytes: sizeBytes(ref), context: context, machines: model.actionTargets,
                                     states: panel.states, download: false, allowTight: allowTight)
        guard !plan.run.isEmpty else {
            model.reportFailure("Nie załadowano modelu \(ref.key)", hint: plan.summary)
            return
        }
        let student = student
        let states = panel.states
        confirm = ConfirmRequest(title: "Załadować \(ref.key) do pamięci?",
                                 message: "Model zajmie dużą część pamięci – komputer ucznia może zwolnić. Kontekst \(context), "
                                     + "GPU: \(gpu.argument). " + plan.summary,
                                 button: "Załaduj", destructive: false, targets: plan.run) {
            model.runLMStudio("LM Studio: ładowanie \(ref.key)", on: plan.run) { m in
                // The key LM Studio itself gave the model on that Mac, when it is there.
                let key = states[m.id]?.model(for: ref).flatMap { try? LMStudioModelRef($0.key) } ?? ref
                return Scripts.lmStudioLoad(key, context: context, gpu: gpu, studentUser: student)
            }
        }
    }

    func remove() {
        guard let ref = try? LMStudioModelRef(modelText, quantization: quantization) else { return }
        let folderText = (try? LMStudio.folder(modelText)).map { $0.lowercased() }
        var folders: [UUID: (folder: String, bytes: Int64)] = [:]
        for m in model.actionTargets {
            guard let s = panel.states[m.id],
                  let found = s.model(for: ref) ?? s.models.first(where: { $0.folder.lowercased() == folderText }),
                  let folder = try? LMStudio.folder(found.folder) else { continue }
            folders[m.id] = (folder, found.sizeBytes)
        }
        let targets = model.actionTargets.filter { folders[$0.id] != nil }
        guard !targets.isEmpty else {
            model.reportFailure("Nie usunięto modelu \(ref.key)",
                                hint: "Na zaznaczonych, sprawdzonych komputerach nie ma tego modelu. Najpierw „Sprawdź stan LM Studio”.")
            return
        }
        let total = targets.reduce(Int64(0)) { $0 + (folders[$1.id]?.bytes ?? 0) }
        let student = student
        confirm = ConfirmRequest(
            title: "Usunąć model \(ref.key) z konta „\(student)”?",
            message: "Model zostanie usunięty \(Polish.onComputers(targets.count)) (razem ok. \(LMStudio.gb(total))): "
                + targets.map { "\($0.name) – \(folders[$0.id]!.folder)" }.joined(separator: ", ")
                + ". Tego nie można cofnąć – trzeba go będzie pobrać ponownie. Załadowany model nie zostanie usunięty.",
            button: "Usuń", targets: targets) {
            model.runLMStudio("LM Studio: usuwanie \(ref.key)", on: targets) { m in
                Scripts.lmStudioDelete(folder: folders[m.id]?.folder ?? "", dryRun: false, studentUser: student)
            }
        }
    }

    // MARK: Server

    var serverRow: some View {
        let port = try? LMStudio.port(portText)
        return FormActionRow("Serwer LM Studio",
                             caption: "Interfejs API zgodny z OpenAI – tylko na tym komputerze (http://127.0.0.1:port), nie w sieci.") {
            TextField("Port", text: $portText, prompt: Text("1234"))
                .labelsHidden()
                .frame(width: 70)
                .font(.body.monospacedDigit())
            TargetButton(title: "Zatrzymaj serwer", icon: "stop.circle", prominent: false) {
                model.runLMStudio("LM Studio: zatrzymanie serwera", on: model.selectedMachines) { [student] _ in
                    Scripts.lmStudioServer(start: false, port: LMStudio.defaultPort, studentUser: student)
                }
            }
            TargetButton(title: "Uruchom serwer", icon: "server.rack", prominent: false) {
                guard let port else { return }
                model.runLMStudio("LM Studio: serwer na porcie \(port)", on: model.selectedMachines) { [student] _ in
                    Scripts.lmStudioServer(start: true, port: port, studentUser: student)
                }
            }
            .disabled(port == nil)
        }
    }
}

extension LMStudioGPU {
    /// nil instead of an error (the picker only offers valid values).
    static func parse(_ raw: String) -> LMStudioGPU? { try? LMStudioGPU(raw) }
}

/// „Proponowane › Edytuj listę…”: the list as text, one model per line („klucz rozmiar-GB opis”).
struct LMStudioListEditor: View {
    @ObservedObject var panel: LMStudioPanel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var text = ""
    @ViewState private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Proponowane modele LM Studio").font(.headline)
            Text("Jeden model w wierszu: klucz LM Studio (albo adres Hugging Face), rozmiar do pobrania w GB i opcjonalny opis, "
                 + "np. „qwen/qwen3-4b 2.5 od 8 GB RAM”. O wyborze modeli (licencje, treści) decyduje szkoła.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 200)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
            }
            HStack {
                Button("Przywróć domyślną listę") { text = LMStudioCatalog.text(LMStudioCatalog.builtIn) }
                Spacer()
                Button("Anuluj", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Zachowaj") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { text = LMStudioCatalog.text(panel.suggestions) }
    }

    func save() {
        do {
            let list = try LMStudioCatalog.parse(text)
            if let error = LMStudioCatalog.save(list == LMStudioCatalog.builtIn ? [] : list) {
                problem = error
                return
            }
            panel.suggestions = list.isEmpty ? LMStudioCatalog.builtIn : list
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
