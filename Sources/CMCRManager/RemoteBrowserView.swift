import AppKit
import CMCRCore
import SwiftUI

/// "Przeglądarka plików": Finder-like browsing of one iMac – download, upload by drag & drop, new folder,
/// rename and delete.
struct RemoteBrowserView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        RemoteBrowserPage(browser: model.files.browser, files: model.files)
    }
}

private struct RemoteBrowserPage: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var browser: RemoteBrowserModel
    @ObservedObject var files: FilesState
    @ViewState private var confirm: ConfirmRequest?
    @ViewState private var prompt: NamePrompt?
    @ViewState private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            locationBar
            Divider()
            RemoteFileTable(browser: browser, onOpen: open) { ids in contextMenu(ids) }
                .overlay { RemoteBrowserStatus(browser: browser) }
                .overlay {
                    if dropTargeted {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(3)
                            .allowsHitTesting(false)
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    let local = urls.filter(\.isFileURL)
                    guard browser.listing != nil, !local.isEmpty else { return false }
                    startUpload(local)
                    return true
                } isTargeted: { dropTargeted = $0 && browser.listing != nil }
                .onDeleteCommand { confirmDelete(browser.selectedEntries) }
            Divider()
            statusBar
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                RemoteNavigationButtons(browser: browser)
            }
        }
        .searchable(text: $browser.search, placement: .toolbar, prompt: "Szukaj w tym folderze")
        .navigationSubtitle(browser.host.map { "\($0.name) — \(browser.path)" } ?? "")
        .confirmation($confirm)
        .namePrompt($prompt, folder: browser.path) { p, name in
            switch p.kind {
            case .newFolder: browser.makeFolder(named: name)
            case .rename(let e): browser.rename(e, to: name)
            }
        }
        .onAppear {
            if browser.path.isEmpty {
                browser.open(RemotePaths.favorites(model.settings)[0].path, on: browser.preferredHostID())
            }
        }
        .onChange(of: model.selection) { _, _ in
            // Clicking a single Mac in the list shows the same folder on that Mac.
            let selected = model.selectedMachines
            if selected.count == 1, selected[0].id != browser.hostID { browser.setHost(selected[0].id) }
        }
    }

    // MARK: Location and actions

    /// Which Mac and folder are shown, and what can be done here. In a narrow window the view toggles show
    /// only their icons.
    var locationBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                RemoteHostPicker(browser: browser)
                    .labelsHidden()
                favoritesMenu
                Divider().frame(height: 18)
                RemotePathBar(browser: browser)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button {
                    prompt = NamePrompt(kind: .newFolder, text: "Nowy folder")
                } label: {
                    Label("Nowy folder", systemImage: "folder.badge.plus")
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(browser.listing == nil)
                .help("Utwórz nowy folder w tym miejscu (⇧⌘N)")
                .fixedSize()
                Button {
                    download(browser.selectedEntries)
                } label: {
                    Label("Pobierz…", systemImage: "arrow.down.doc")
                }
                .disabled(browser.selection.isEmpty)
                .help("Pobierz zaznaczone elementy na ten Mac")
                .fixedSize()
                Button {
                    uploadWithPanel()
                } label: {
                    Label("Wyślij tutaj…", systemImage: "arrow.up.doc")
                }
                .buttonStyle(.borderedProminent)
                .disabled(browser.listing == nil)
                .help("Wyślij pliki z tego Maca do bieżącego folderu (możesz też przeciągnąć je z Findera)")
                .fixedSize()
                // The destructive action stands apart from the others (AUDIT UI-24).
                Divider().frame(height: 18)
                Button(role: .destructive) {
                    confirmDelete(browser.selectedEntries)
                } label: {
                    Label("Usuń…", systemImage: "trash")
                        .destructiveLabel()
                }
                .disabled(browser.selection.isEmpty)
                .help("Usuń zaznaczone elementy z komputera – nie trafią do Kosza (z potwierdzeniem; także klawisz Delete)")
                .fixedSize()
                Spacer(minLength: 12)
                ViewThatFits(in: .horizontal) {
                    viewToggles
                    viewMenu
                }
            }
            .labelStyle(.titleAndIcon)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// "Ukryte pliki" and "Jako administrator" as toggle buttons that show their state.
    var viewToggles: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $browser.showHidden) {
                Label("Ukryte pliki", systemImage: "eye.slash")
            }
            .toggleStyle(.button)
            .help(hiddenHelp)
            Toggle(isOn: asRoot) {
                Label("Jako administrator", systemImage: "lock.shield")
            }
            .toggleStyle(.button)
            .help(asRootHelp)
        }
        .fixedSize()
    }

    /// The same two switches in a "Widok" menu when the window is too narrow for both buttons.
    var viewMenu: some View {
        Menu {
            Toggle(isOn: $browser.showHidden) {
                Label("Pokaż ukryte pliki", systemImage: "eye.slash")
            }
            .help(hiddenHelp)
            Toggle(isOn: asRoot) {
                Label("Przeglądaj jako administrator", systemImage: "lock.shield")
            }
            .help(asRootHelp)
        } label: {
            Label("Widok", systemImage: "slider.horizontal.3")
        }
        .fixedSize()
        .help("Pokazywanie ukrytych plików i przeglądanie z uprawnieniami administratora")
    }

    var asRoot: Binding<Bool> {
        Binding(get: { browser.asRoot }, set: { browser.setAsRoot($0) })
    }

    var hiddenHelp: String {
        browser.showHidden ? "Nie pokazuj ukrytych plików i folderów (np. zaczynających się od kropki)"
            : "Pokaż także ukryte pliki i foldery (np. zaczynające się od kropki)"
    }

    var asRootHelp: String {
        "Przeglądaj z uprawnieniami administratora (sudo) – widać wtedy także prywatne foldery innych kont"
    }

    var favoritesMenu: some View {
        Menu {
            ForEach(RemotePaths.favorites(model.settings)) { f in
                Button { browser.open(f.path) } label: { Label(f.title, systemImage: f.icon) }
            }
            let recents = files.prefs.recentRemoteFolders
            if !recents.isEmpty {
                Divider()
                Section("Ostatnio używane") {
                    ForEach(recents, id: \.self) { path in
                        Button { browser.open(path) } label: {
                            Label(RemotePaths.friendlyName(path, settings: model.settings).title, systemImage: "clock")
                        }
                    }
                }
            }
        } label: {
            Label("Ulubione", systemImage: "star")
        }
        .fixedSize()
        .help("Przejdź do często używanego folderu")
    }

    // MARK: Status bar

    var statusBar: some View {
        HStack(spacing: 8) {
            if let activity = browser.activity {
                if let job = browser.activityJob {
                    ActivityTransferStatus(job: job, text: activity)
                } else {
                    ProgressView().controlSize(.small)
                    Text(activity)
                }
            } else if let notice = browser.notice {
                Image(systemName: notice.isError ? "xmark.octagon.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.isError ? .red : .green)
                    .accessibilityHidden(true)
                Text(notice.text)
                    .truncationMode(.middle)
                // Only a result of a job has details; without one, Zadania would show an unrelated action (AUDIT UI-17).
                if let batchID = notice.batchID {
                    Button("Szczegóły") { model.showJobs(batchID) }
                        .buttonStyle(.link)
                        .help("Pełny wynik w dziale Zadania")
                }
            } else {
                Text(summary)
            }
            Spacer(minLength: 8)
            if browser.asRoot {
                Label("Jako administrator", systemImage: "lock.shield.fill")
                    .foregroundStyle(.orange)
                    .help("Folder jest przeglądany z uprawnieniami administratora (sudo) – zmiany też są wykonywane z tymi uprawnieniami.")
            }
            if let l = browser.listing {
                if !l.writable && !browser.asRoot {
                    Label("Tylko do odczytu", systemImage: "lock")
                        .help("Konto administratora nie może tu zapisywać; nowe pliki i foldery zostaną utworzone z uprawnieniami administratora (sudo).")
                }
                Text("Właściciel: \(l.owner)")
                    .help("Właściciel tego folderu na komputerze")
            }
            if browser.isLoading && browser.listing != nil {
                ProgressView().controlSize(.small)
            }
            Button {
                browser.reload()
            } label: {
                Label("Odśwież", systemImage: "arrow.clockwise")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(browser.path.isEmpty)
            .help("Wczytaj folder ponownie")
        }
        .lineLimit(1)
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }

    var summary: String {
        guard let l = browser.listing else { return browser.isLoading ? "Wczytywanie…" : "" }
        let n = browser.visibleEntries.count
        var parts = [Polish.count(n, "element", "elementy", "elementów")]
        if browser.hiddenCount > 0 { parts.append("ukryte: \(browser.hiddenCount)") }
        if !browser.selection.isEmpty { parts.append("zaznaczono: \(browser.selection.count)") }
        if l.truncated { parts.append("pokazano \(l.entries.count) z \(l.total)") }
        return parts.joined(separator: " · ")
    }

    // MARK: Menu & actions

    @ViewBuilder func contextMenu(_ ids: Set<RemoteEntry.ID>) -> some View {
        let entries = browser.listing?.entries.filter { ids.contains($0.id) } ?? []
        if entries.isEmpty {
            Button { prompt = NamePrompt(kind: .newFolder, text: "Nowy folder") } label: {
                Label("Nowy folder…", systemImage: "folder.badge.plus")
            }
            Button { uploadWithPanel() } label: { Label("Wyślij tutaj pliki…", systemImage: "arrow.up.doc") }
            Divider()
            Button { browser.reload() } label: { Label("Odśwież", systemImage: "arrow.clockwise") }
        } else {
            if entries.count == 1, let e = entries.first, e.isFolder {
                Button { browser.enter(e) } label: { Label("Otwórz", systemImage: "folder") }
                Button { uploadWithPanel(into: e) } label: {
                    Label("Wyślij pliki do tego folderu…", systemImage: "arrow.up.doc")
                }
                Button {
                    files.useDestination(browser.portablePathFor(e))
                    model.section = .files
                } label: {
                    Label("Ustaw jako cel wysyłania (Pliki)", systemImage: "paperplane")
                }
                Divider()
            }
            Button { download(entries) } label: { Label("Pobierz…", systemImage: "arrow.down.doc") }
            if entries.count == 1, let e = entries.first {
                Button { prompt = NamePrompt(kind: .rename(e), text: e.name) } label: {
                    Label("Zmień nazwę…", systemImage: "pencil")
                }
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entries.map { RemotePaths.join(browser.path, $0.name) }.joined(separator: "\n"),
                                               forType: .string)
            } label: {
                Label("Kopiuj ścieżkę", systemImage: "doc.on.doc")
            }
            Divider()
            Button(role: .destructive) { confirmDelete(entries) } label: { Label("Usuń…", systemImage: "trash") }
        }
    }

    func open(_ entry: RemoteEntry) {
        if entry.isFolder {
            browser.enter(entry)
        } else {
            download([entry])
        }
    }

    func download(_ entries: [RemoteEntry]) {
        guard !entries.isEmpty else { return }
        let source = browser.host.map { "z komputera \(TerminalText.escape($0.name, keepBackslash: true))" } ?? "z komputera"
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Pobierz tutaj"
        panel.message = entries.count == 1
            ? "Gdzie zapisać „\(entries[0].displayName)” \(source)?"
            : "Gdzie zapisać \(Polish.count(entries.count, "element", "elementy", "elementów")) \(source)?"
        panel.directoryURL = URL(fileURLWithPath: expandTilde(files.prefs.downloadFolder), isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        files.prefs.downloadFolder = (url.path as NSString).abbreviatingWithTildeInPath
        browser.download(entries, to: url)
    }

    func uploadWithPanel(into folder: RemoteEntry? = nil) {
        let target = folder.map { "„\($0.displayName)”" } ?? "bieżącego folderu"
        let urls = Pickers.files(message: "Wybierz pliki lub foldery do wysłania do \(target)\(browser.onComputer).")
        guard !urls.isEmpty else { return }
        if let folder {
            confirm = browser.uploadConfirmation(urls, into: folder)
        } else {
            startUpload(urls)
        }
    }

    func startUpload(_ urls: [URL]) {
        guard let request = browser.replaceConfirmation(urls) else {
            browser.upload(urls)
            return
        }
        confirm = request
    }

    func confirmDelete(_ entries: [RemoteEntry]) {
        confirm = browser.deleteConfirmation(entries)
    }
}

extension RemoteBrowserModel {
    /// "„a”, „b” i 3 inne" – at most five names, then how many more.
    static func names(_ names: [String]) -> String {
        let shown = names.prefix(5).map { "„\($0)”" }.joined(separator: ", ")
        let more = names.count - 5
        return more > 0 ? shown + " i " + Polish.count(more, "inny", "inne", "innych") : shown
    }

    /// The browsed Mac as its questions name it, „ na komputerze imac04” (empty before one is chosen). The name is from
    /// the host list, which an imported or hand-edited hosts.json fills: a direction override in it is shown, not
    /// applied to the rest of the question, as in the names read from the iMac (AUDIT UI-31, REV-19).
    var onComputer: String { host.map { " na komputerze \(TerminalText.escape($0.name, keepBackslash: true))" } ?? "" }

    /// Asks before uploading into a subfolder: files (and apps) with the same names there are replaced, folders are
    /// merged (pushFinalize) – said as for the current folder (AUDIT PLI-18, REV-31), on the one Mac being browsed
    /// (a plain alert, see `replaceConfirmation`) and named like there (AUDIT UI-31, UI-04).
    func uploadConfirmation(_ urls: [URL], into folder: RemoteEntry) -> ConfirmRequest {
        ConfirmRequest(
            title: "Wysłać do folderu „\(folder.displayName)”?",
            message: "Pliki o tych samych nazwach w folderze „\(folder.displayName)”\(onComputer) zostaną zastąpione, "
                + "a do folderów o tych samych nazwach zostanie dodana nowa zawartość.",
            button: "Wyślij", targets: []) { [weak self] in
            self?.upload(urls, into: folder)
        }
    }

    /// Asks before replacing items of the same name; nil when nothing would be replaced. The question is about the
    /// one Mac being browsed (a plain alert): the checked Macs of the list have nothing to do with it.
    func replaceConfirmation(_ urls: [URL]) -> ConfirmRequest? {
        let conflicts = conflicts(for: urls)
        guard !conflicts.isEmpty else { return nil }
        let place = onComputer
        // The names are those already on the iMac: direction overrides are shown, not applied (AUDIT DOD-13).
        let existing = Self.names(conflicts.map { TerminalText.escape($0, keepBackslash: true) })
        return ConfirmRequest(
            title: "Zastąpić istniejące elementy?",
            message: "W tym folderze\(place) są już: \(existing). Pliki o tych samych nazwach zostaną zastąpione, a do folderów zostanie dodana nowa zawartość.",
            button: "Zastąp", targets: []) { [weak self] in
            self?.upload(urls)
        }
    }

    /// Asks before deleting on the browsed Mac (a plain alert, see `replaceConfirmation`).
    func deleteConfirmation(_ entries: [RemoteEntry]) -> ConfirmRequest? {
        guard !entries.isEmpty else { return nil }
        let title = entries.count == 1
            ? "Usunąć „\(entries[0].displayName)”?"
            : "Usunąć \(Polish.count(entries.count, "element", "elementy", "elementów"))?"
        // The folder and the names are read from the iMac: direction overrides are shown, not applied (AUDIT DOD-13).
        let computer = TerminalText.escape(host?.name ?? "", keepBackslash: true)
        let place = "z komputera \(computer) (\(TerminalText.escape(path, keepBackslash: true)))"
        let message = entries.count == 1
            ? "Element zostanie trwale usunięty \(place). Nie trafi do Kosza – tej operacji nie można cofnąć."
            : "Zostaną trwale usunięte \(place): \(Self.names(entries.map(\.displayName))). Nie trafią do Kosza – tej operacji nie można cofnąć."
        return ConfirmRequest(title: title, message: message, button: "Usuń", targets: []) { [weak self] in
            self?.delete(entries)
        }
    }

    /// A subfolder of the current folder written with placeholders.
    func portablePathFor(_ entry: RemoteEntry) -> String {
        RemotePaths.tokenize(RemotePaths.join(path, entry.name), studentUser: app.settings.studentUser,
                             consoleUser: listing?.consoleUser, adminHome: listing?.adminHome)
    }
}
