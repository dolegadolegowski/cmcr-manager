import CMCRCore
import SwiftUI
import UniformTypeIdentifiers

struct InstallView: View {
    @EnvironmentObject var model: AppModel
    @ViewState private var downloadURL = ""
    @ViewState private var downloadSHA = ""
    /// „Pobierz raz…” chosen by the teacher; nil: decided by the number of computers (`InstallView.downloadsOnce`).
    @ViewState private var onceChoice: Bool?
    /// The size of the file is being asked for (the button waits, no second click asks twice).
    @ViewState private var checkingSize = false
    @ViewState private var brewName = ""
    @ViewState private var brewCask = true
    @ViewState private var unityVersion = "6000.6"
    /// The version is being looked up in the Unity Release API (the buttons wait, no second click starts a second run).
    @ViewState private var resolvingUnity = false
    @ViewState private var unityModules: Set<String> = ["android"]
    @ViewState private var androidAPIs = "32, 34"
    @ViewState private var confirm: ConfirmRequest?

    /// Unity Hub module identifiers with the names shown to the teacher.
    static let modules: [(id: String, title: String)] = [
        ("android", "Android"), ("ios", "iOS"), ("webgl", "WebGL"), ("windows-mono", "Windows"),
        ("mac-il2cpp", "macOS"), ("linux-mono", "Linux"), ("visionos", "visionOS"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TargetHeader(section: .install,
                         subtitle: "Instalowanie nowych aplikacji na zaznaczonych komputerach – z plików na tym Macu, z internetu lub z Homebrew.")
                .alignedWithGroupedForm()
                .padding([.horizontal, .top], 20)
            Form {
                localSection
                PlacedResult(section: .install, part: .installLocal)
                urlSection
                PlacedResult(section: .install, part: .installURL)
                brewSection
                PlacedResult(section: .install, part: .installBrew)
                unitySection
                PlacedResult(section: .install, part: .installUnity)
                LMStudioSection(panel: model.lmStudio)
                PlacedResult(section: .install, part: .installLMStudio)
                signatureSection
                PlacedResult(section: .install, part: nil)
            }
            .formStyle(.grouped)
            .scrollsToNewResult(of: .install)
        }
        .groupedFormPageBackground()
        .confirmation($confirm)
    }

    /// Runs `script` on `targets`, with the result under `part` of this page.
    private func run(_ part: PagePart, _ title: String, on targets: [Machine],
                     _ script: @escaping (Machine) -> RemoteScript) {
        model.from(part) { _ = model.runScript(title, on: targets, script: script) }
    }

    /// The same for a long installation that goes on on the iMacs without the connection.
    private func runInstall(_ part: PagePart, _ title: String, on targets: [Machine], _ install: LongInstall) {
        model.from(part) { _ = model.runInstall(title, on: targets, install) }
    }

    // MARK: From files on this Mac

    var localSection: some View {
        Section {
            FileListEditor(items: $model.installItems,
                           placeholder: "Przeciągnij tutaj instalatory (.pkg, .dmg, .zip) lub aplikacje (.app) albo użyj „Dodaj…”.")
            HStack(spacing: 12) {
                Text("Aplikacje trafią do folderu Aplikacje na każdym komputerze.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help(".pkg → instalator systemowy, .dmg → zamontowanie i instalacja pakietu lub skopiowanie aplikacji, .zip → rozpakowanie, .app → skopiowanie do /Applications (z usunięciem kwarantanny). Instalacja z uprawnieniami administratora.")
                Spacer(minLength: 12)
                TargetButton(title: "Wyślij i zainstaluj", icon: "square.and.arrow.down.on.square.fill") {
                    model.from(.installLocal) { model.installPackages(model.installItems, on: model.selectedMachines) }
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(model.installItems.isEmpty)
            }
        } header: {
            Label("Z plików na tym Macu", systemImage: "shippingbox")
        }
    }

    // MARK: Signature check

    var signatureSection: some View {
        Section {
            Toggle(isOn: $model.installAllowUnsigned) {
                Text("Zezwalaj na instalatory bez podpisu Apple")
                Text("Domyślnie instalowane są tylko programy z ważnym podpisem i notaryzacją Apple. Włącz tylko dla "
                     + "zaufanych plików, np. przygotowanych w szkole.")
            }
        } header: {
            Label("Bezpieczeństwo", systemImage: "checkmark.shield")
        }
    }

    // MARK: From a web address

    /// Whether the file is downloaded once to this Mac. Several computers: yes, unless the teacher chose otherwise – the
    /// school's internet carries the file once. One computer: nothing would be saved, and the present way goes on on the
    /// iMac when the connection breaks. A file:// address names a file on the iMacs.
    static func downloadsOnce(_ choice: Bool?, computers: Int, url: String) -> Bool {
        guard (try? OnceInstaller(url)) != nil else { return false }
        return choice ?? (computers > 1)
    }

    var urlSection: some View {
        let once = Self.downloadsOnce(onceChoice, computers: model.selectedMachines.count, url: downloadURL)
        let sha = downloadSHA.trimmingCharacters(in: .whitespacesAndNewlines)
        let shaValid = sha.isEmpty || Scripts.normalizedSHA256(sha) != nil
        return Section {
            TextField("Adres instalatora", text: $downloadURL, prompt: Text("https://…/Instalator.pkg"))
            TextField(text: $downloadSHA, prompt: Text("opcjonalnie, 64 znaki")) {
                Text("Suma SHA-256")
                if !shaValid { Text("To nie jest suma SHA-256 (64 znaki 0–9, a–f).").foregroundStyle(.orange) }
            }
            .help("Jeśli producent podaje sumę kontrolną pliku, wklej ją – plik z inną sumą nie zostanie zainstalowany.")
            Picker("Pobieranie", selection: Binding(get: { once }, set: { onceChoice = $0 })) {
                Text("Każdy komputer pobiera sam").tag(false)
                Text("Pobierz raz na tym Macu i roześlij").tag(true)
            }
            .disabled((try? OnceInstaller(downloadURL)) == nil)
            HStack(spacing: 12) {
                Text(once ? "Ten Mac pobierze plik raz, pokaże jego sumę SHA-256 i wyśle go w sieci szkoły (najwyżej na 3 komputery "
                     + "naraz). Podpis i notaryzację każdy komputer sprawdza sam. Zostaw ten Mac włączony do końca."
                     : "Każdy komputer pobierze plik sam z internetu (.pkg, .dmg lub .zip) – także gdy ten Mac się rozłączy. Tylko "
                     + "adresy https:// (albo file:// – plik, który już jest na iMacu).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                if checkingSize { ProgressView().controlSize(.small) }
                TargetButton(title: "Pobierz i zainstaluj", icon: "arrow.down.app") { installFromAddress(once: once) }
                    .disabled(!Scripts.isSecureDownloadURL(downloadURL) || !shaValid || checkingSize)
            }
        } header: {
            Label("Z internetu", systemImage: "link")
        }
    }

    /// One computer that downloads by itself starts at once; otherwise the size is asked for first and the estimate shown.
    private func installFromAddress(once: Bool) {
        // A pasted address often has a space or a line break around it (AUDIT APL-12).
        let url = downloadURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let sha = Scripts.normalizedSHA256(downloadSHA)
        let targets = model.actionTargets
        let direct = LongInstall.url(url, sha256: sha, allowUnsigned: model.installAllowUnsigned)
        // Without the query, which may hold a token: the title goes to the actions log and the notifications.
        let title = "Instalacja z URL: \(direct.title)"
        guard let installer = try? OnceInstaller(url, sha256: sha), !targets.isEmpty, once || targets.count > 1 else {
            runInstall(.installURL, title, on: model.selectedMachines, direct)
            return
        }
        checkingSize = true
        Task {
            let bytes = await installer.size()
            checkingSize = false
            let estimate = ShareEstimate(bytes: bytes, computers: targets.count, speeds: model.measuredSpeeds(targets))
            // Asked by the window: another section may be on screen by now.
            model.askLater(ConfirmRequest(
                title: once ? "Pobrać \(installer.name) raz i rozesłać?" : "Pobrać \(installer.name) na każdy komputer?",
                message: estimate.internet(once: once) + (once ? " " + estimate.sending : ""),
                button: "Pobierz i zainstaluj", destructive: false, targets: targets) {
                if once {
                    model.from(.installURL) { model.installOnce(installer, on: targets) }
                } else {
                    runInstall(.installURL, title, on: targets, direct)
                }
            })
        }
    }

    // MARK: Homebrew

    /// Names separated by spaces or commas, as the field's example shows (AUDIT APL-13).
    var brewArguments: String { Self.brewArguments(brewName) }

    static func brewArguments(_ names: String) -> String {
        names.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { shQuote(String($0)) }.joined(separator: " ")
    }

    var brewSection: some View {
        Section {
            TextField("Nazwa pakietu", text: $brewName, prompt: Text("np. google-chrome, visual-studio-code"))
                .help("Nazwy pakietów Homebrew, oddzielone spacjami lub przecinkami (np. google-chrome, visual-studio-code, unity-hub, oracle-jdk)")
            Picker(selection: $brewCask) {
                Text("Aplikacja").tag(true)
                Text("Narzędzie Terminala").tag(false)
            } label: {
                Text("Rodzaj")
                Text("Programy z oknem, np. przeglądarki, to „Aplikacja”.")
            }
            .pickerStyle(.segmented)
            .help("„Aplikacja” instaluje pakiet --cask, „Narzędzie Terminala” – zwykłą formułę Homebrew.")
            HStack(spacing: 10) {
                TargetButton(title: "Odinstaluj…", icon: "trash", role: .destructive, prominent: false) {
                    let args = "uninstall \(brewCask ? "--cask " : "")\(brewArguments)"
                    confirm = ConfirmRequest(
                        title: "Odinstalować „\(brewName)” (Homebrew)?",
                        message: "Pakiet zostanie usunięty \(Polish.onComputers(model.actionTargets.count)).",
                        button: "Odinstaluj") {
                        run(.installBrew, "brew \(args)", on: model.selectedMachines) { _ in Scripts.brew(args) }
                    }
                }
                .disabled(brewName.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer(minLength: 12)
                TargetButton(title: "Zainstaluj pakiet", icon: "plus.circle") {
                    let args = "install \(brewCask ? "--cask " : "")\(brewArguments)"
                    if let install = LongInstall.brew(args) {
                        runInstall(.installBrew, "brew \(args)", on: model.selectedMachines, install)
                    }
                }
                .disabled(brewName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            FormActionRow("Przygotowanie komputerów",
                          caption: "Homebrew trzeba zainstalować raz na każdym komputerze. Java (Oracle JDK) – z Homebrew.") {
                TargetButton(title: "Zainstaluj Homebrew", icon: "hammer", prominent: false) {
                    run(.installBrew, "Instalacja Homebrew", on: model.selectedMachines) { _ in Scripts.installHomebrew() }
                }
                TargetButton(title: "Zainstaluj Javę", icon: "cup.and.saucer", prominent: false) {
                    if let install = LongInstall.brew("install oracle-jdk") {
                        runInstall(.installBrew, "brew install oracle-jdk", on: model.selectedMachines, install)
                    }
                }
            }
        } header: {
            Label("Homebrew – katalog darmowych programów", systemImage: "mug")
        } footer: {
            FormSectionNote("Program, który już jest na komputerze, zostaje bez zmian. Nowsze wersje instaluje się w dziale Aktualizacje.")
        }
    }

    // MARK: Unity

    var unitySection: some View {
        Section {
            TextField(text: $unityVersion, prompt: Text("6000.6 lub 6000.6.8f1")) {
                Text("Wersja edytora Unity")
                Text("Linia (6000.6) to jej najnowsza wersja – ta sama na wszystkich komputerach.")
            }
            .font(.body.monospacedDigit())
            LabeledContent {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)], alignment: .leading,
                          spacing: 6) {
                    ForEach(Self.modules, id: \.id) { module in
                        Toggle(module.title, isOn: Binding(
                            get: { unityModules.contains(module.id) },
                            set: { if $0 { unityModules.insert(module.id) } else { unityModules.remove(module.id) } }))
                            .toggleStyle(.checkbox)
                            .help("Moduł Unity: \(module.id)")
                    }
                }
                .frame(maxWidth: 440)
            } label: {
                Text("Moduły")
                Text("Platformy, na które uczniowie będą budować gry.")
            }
            FormActionRow("Edytor Unity",
                          caption: "Instaluje edytor razem z zaznaczonymi modułami. Komputery, które go mają, są pomijane "
                              + "(dostają tylko brakujące moduły); bez wolnego miejsca na dysku nic nie jest pobierane.") {
                TargetButton(title: "Pokaż zainstalowane", icon: "list.bullet", prominent: false) {
                    // --installed: only the editors on the iMac (--all also lists every release in the Hub, APL-14).
                    run(.installUnity, "Unity Hub: editors --installed", on: model.selectedMachines) { _ in
                        Scripts.unityHub(["editors", "--installed"])
                    }
                }
                TargetButton(title: "Zainstaluj edytor", icon: "square.and.arrow.down") {
                    let mods = Array(unityModules).sorted()
                    let targets = model.selectedMachines
                    withUnityRelease("Nie można zainstalować edytora Unity", modules: mods) { v, release in
                        runInstall(.installUnity, "Unity \(v)" + (mods.isEmpty ? "" : " + \(mods.joined(separator: ","))"), on: targets,
                                         .unityEditor(version: v, modules: mods, changeset: release?.changeset ?? "",
                                                      diskNeed: release?.diskNeed(modules: mods)))
                    }
                }
                .disabled(unityVersion.isEmpty || resolvingUnity)
            }
            FormActionRow("Moduły do zainstalowanego edytora",
                          caption: "Dodaje zaznaczone moduły, gdy edytor w tej wersji już jest na komputerach (linia, np. 6000.6, "
                              + "to najnowsza wersja zainstalowana na danym komputerze). Moduły, które już są, są pomijane.") {
                TargetButton(title: "Dodaj moduły", icon: "plus.square", prominent: false) {
                    let mods = Array(unityModules).sorted()
                    guard let v = installedUnityVersion("Nie można dodać modułów Unity") else { return }
                    let targets = model.selectedMachines
                    resolvingUnity = true
                    Task { @MainActor in
                        // Only for the modules' sizes; without an answer the Mac installs without checking the disk.
                        let release = try? await UnityReleases.resolve(UnityVersionInput(v) ?? .exact(v))
                        resolvingUnity = false
                        runInstall(.installUnity, "Unity \(v): moduły \(mods.joined(separator: ","))", on: targets,
                                         .unityModules(version: v, modules: mods, diskNeed: release?.diskNeed(modules: mods)))
                    }
                }
                .disabled(unityModules.isEmpty || unityVersion.isEmpty || resolvingUnity)
            }
            TextField(text: $androidAPIs, prompt: Text("32, 34")) {
                Text("Wersje Android API")
                Text("Numery oddzielone przecinkami.")
            }
            .font(.body.monospacedDigit())
            FormActionRow("Android SDK",
                          caption: "Narzędzia do budowania gier na Androida – w podanych wersjach API, dla edytora Unity z modułem Android.") {
                TargetButton(title: "Zainstaluj Android SDK", icon: "cpu", prominent: false) {
                    let apis = androidAPIs.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
                    guard let v = installedUnityVersion("Nie można zainstalować Android SDK") else { return }
                    runInstall(.installUnity, "sdkmanager API \(apis.joined(separator: ","))", on: model.selectedMachines,
                                     .androidSDK(unityVersion: v, apiLevels: apis))
                }
                .disabled(androidAPIs.isEmpty || unityVersion.isEmpty)
            }
        } header: {
            Label("Unity Hub i Android SDK", systemImage: "cube")
        } footer: {
            FormSectionNote("Instalacje Unity trwają długo (edytor to ok. 5 GB do pobrania na każdym komputerze, z modułem Android ok. 8 GB) "
                            + "– postęp widać w dziale Zadania. Naraz pobierają najwyżej 3 komputery; instalacja działa dalej, gdy połączenie "
                            + "się zerwie albo ten Mac zaśnie, a to samo działanie pokaże wtedy jej postęp. Wcześniej zainstaluj Unity Hub (Homebrew: pakiet unity-hub). "
                            + "Licencję (logowanie ucznia w Unity Hub albo licencja edukacyjna szkoły) aktywuje się osobno.")
        }
    }

    /// The field for actions on an editor that is already installed (modules, Android SDK): an exact version, or a line
    /// that each iMac resolves to its newest installed editor – never the newest release on Unity's servers, which the
    /// lab may not have yet. Nil (after an alert) when the field is neither.
    private func installedUnityVersion(_ failure: String) -> String? {
        guard let input = UnityVersionInput(unityVersion) else {
            model.reportFailure(failure, UnityReleaseError.invalidInput(unityVersion.trimmingCharacters(in: .whitespaces)))
            return nil
        }
        return input.text
    }

    /// Runs `body` with the field as one exact version. A line (6000.6) becomes its newest final release, asked once,
    /// here, so every iMac gets the same one; an exact version is looked up for its changeset and download size.
    /// When Unity cannot be asked, an exact version still goes ahead (Unity Hub has its own release list), a line not.
    private func withUnityRelease(_ failure: String, modules: [String],
                                  _ body: @escaping @MainActor (String, UnityRelease?) -> Void) {
        guard let input = UnityVersionInput(unityVersion) else {
            model.reportFailure(failure, UnityReleaseError.invalidInput(unityVersion.trimmingCharacters(in: .whitespaces)))
            return
        }
        resolvingUnity = true
        Task { @MainActor in
            defer { resolvingUnity = false }
            do {
                let release = try await UnityReleases.resolve(input)
                let unknown = release.unknownModules(modules)
                guard unknown.isEmpty else {
                    model.reportFailure(failure, hint: "Unity \(release.version) nie ma modułów: \(unknown.joined(separator: ", ")).")
                    return
                }
                body(release.version, release)
            } catch let e as UnityReleaseError where e.isLookupUnavailable {
                if case .exact(let v) = input { body(v, nil) } else { model.reportFailure(failure, e) }
            } catch {
                model.reportFailure(failure, error)
            }
        }
    }
}
