import CMCRCore
import Foundation

/// `cmcrctl lms …`: LM Studio on the student account of the iMacs (the account from the settings). Mirrors the
/// „LM Studio” part of Instalacja: state, the suggested models, fit, download, load/unload, the local server, removal.
/// Every value is checked before anything connects (exit 2); a Mac that failed or was skipped makes the exit code 1.
@MainActor
enum LMStudioCLI {
    nonisolated static let usage = """
      cmcrctl lms status [KOMP] [--json]        LM Studio na koncie ucznia: wersja, lms, pobrane i załadowane
                                                modele, serwer, procesor, RAM i wolne miejsce
      cmcrctl lms models                        lista „Proponowane” (klucz, rozmiar do pobrania)
      cmcrctl lms fit MODEL [KOMP] [--quant Q] [--size GB] [--context N]
                                                czy model zmieści się w pamięci i na dysku (szacunkowo)
      cmcrctl lms get MODEL KOMP [--quant Q] [--size GB] [--allow-tight]
                                                pobierz model (klucz lms lub adres Hugging Face) – każdy komputer
                                                z internetu, najwyżej 3 naraz (-j); pomija komputery z Intelem,
                                                za mało pamięci lub miejsca i „na granicy” (bez --allow-tight)
      cmcrctl lms send MODEL|WYDAWCA/MODEL --from KOMP|ten-mac KOMP [--allow-tight]
                                                roześlij model, który ma już jeden komputer (albo ten Mac): pobrany raz
                                                na ten Mac i wysłany w sieci szkoły, najwyżej na 3 komputery naraz (-j);
                                                sumy SHA-256 sprawdza każdy komputer, ten sam model jest pomijany
      cmcrctl lms load MODEL KOMP [--context N] [--gpu max|off|0-1] [--allow-tight]
                                                załaduj pobrany model do pamięci
      cmcrctl lms unload KOMP                   wyładuj wszystkie modele
      cmcrctl lms server start|stop KOMP [--port N]
                                                lokalny serwer LM Studio – tylko ten komputer (127.0.0.1)
      cmcrctl lms rm MODEL|WYDAWCA/MODEL KOMP [--dry-run]
                                                usuń model z konta ucznia (pyta; w skryptach --yes)
      cmcrctl lms prepare KOMP                  przygotuj lms na koncie ucznia (lms bootstrap, usługa w tle)
    """

    nonisolated static let spec = ModuleSpec(flags: ["--json", "--allow-tight", "--dry-run", "--no-progress"],
                                             values: ["--quant", "--size", "--context", "--gpu", "--port", "--from"],
                                             maxPositional: 4, parallel: true)

    static let syntax = "Użycie: cmcrctl lms status|models|fit|get|send|load|unload|server|rm|prepare … (cmcrctl lms --help)"

    static func run(_ a: ModuleArguments) async -> Int32 {
        switch a[0] {
        case "status": return await status(a)
        case "models": return models(a)
        case "fit": return await fit(a)
        case "get": return await get(a)
        case "send": return await send(a)
        case "load": return await load(a)
        case "unload": return await simple(a, "unload", at: 1) { Scripts.lmStudioUnload(studentUser: $0) }
        case "server": return await server(a)
        case "rm": return await remove(a)
        case "prepare": return await simple(a, "prepare", at: 1) { Scripts.lmStudioPrepare(studentUser: $0) }
        case nil: moduleUsageError(a.command, syntax)
        case let other?: moduleUsageError(a.command, "Nieznane polecenie lms \(other).\n" + syntax)
        }
    }

    static var student: String { settings.studentUser }

    // MARK: Checks before connecting

    /// Options and the number of arguments of one subcommand.
    static func expect(_ a: ModuleArguments, _ sub: String, options: Set<String>, positional: Int) {
        for option in Set(a.values.keys).union(a.flags) where !options.contains(option) {
            moduleUsageError(a.command, "Opcja \(option) nie dotyczy polecenia lms \(sub).")
        }
        if a.positional.count > positional {
            moduleUsageError(a.command, "Nadmiarowy argument „\(a.positional[positional])” w poleceniu lms \(sub) – kilka komputerów "
                             + "podaj razem: 1,5 (albo zakres 1-5).")
        }
    }

    static func ref(_ a: ModuleArguments, _ raw: String?) -> LMStudioModelRef {
        guard let raw else { moduleUsageError(a.command, "Podaj model (klucz lms, np. qwen/qwen3-4b, albo adres Hugging Face).") }
        do { return try LMStudioModelRef(raw, quantization: a.value("--quant") ?? "") } catch {
            moduleUsageError(a.command, error.localizedDescription)
        }
    }

    static func context(_ a: ModuleArguments) -> Int {
        guard let raw = a.value("--context") else { return LMStudio.defaultContext }
        do { return try LMStudio.context(raw) } catch { moduleUsageError(a.command, error.localizedDescription) }
    }

    /// The download size: --size, otherwise the list „Proponowane”, otherwise unknown.
    static func size(_ a: ModuleArguments, _ ref: LMStudioModelRef) -> Int64? {
        if let raw = a.value("--size") {
            guard let gb = Double(raw.replacingOccurrences(of: ",", with: ".")), gb > 0, gb <= 500 else {
                moduleUsageError(a.command, "--size: rozmiar modelu w GB (np. 2.5), podano „\(raw)”.")
            }
            return Int64(gb * 1_000_000_000)
        }
        return LMStudioCatalog.find(ref.key, in: LMStudioCatalog.load())?.sizeBytes
    }

    // MARK: State

    /// The state of one Mac (no output of its own); nil after the reason was printed.
    static func state(_ io: HostIO, ssh: SSHSettings) async -> LMStudioHostState? {
        let r = await Interruption.shared.run(Scripts.lmStudioStatus(studentUser: student), on: io.host,
                                              password: Keychain.password(for: io.host), settings: ssh, timeout: 180,
                                              onOutput: nil)
        guard r.succeeded else {
            // The script's own reason (no such account, no home folder) rather than only its exit code.
            if let reason = LMStudioParser.failure(r.stderrText) {
                io.err("✘ \(io.host.name): \(reason)")
            } else {
                io.report(r)
            }
            return nil
        }
        return LMStudioParser.parse(r.stdoutText)
    }

    static func status(_ a: ModuleArguments) async -> Int32 {
        expect(a, "status", options: ["--json"], positional: 2)
        let targets = ModuleHosts.readOnly(a[1])
        let ssh = sshSettings
        let json = a.has("--json")
        return await eachHost(targets, a, header: !json) { io in
            guard let s = await state(io, ssh: ssh) else { return ExitCode.failure }
            if json {
                let enc = JSONEncoder()
                enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let line = ["host": io.host.name, "state": (try? String(data: enc.encode(s), encoding: .utf8)) ?? "{}"]
                io.out("{\"host\":\(quoted(line["host"]!)),\"state\":\(line["state"]!)}")
            } else {
                for line in describe(s) { io.out("  " + line) }
            }
            return s.error == nil ? ExitCode.success : ExitCode.failure
        }
    }

    nonisolated static func quoted(_ s: String) -> String {
        (try? String(data: JSONEncoder().encode(s), encoding: .utf8)) ?? "\"\""
    }

    /// The state as lines for the terminal.
    nonisolated static func describe(_ s: LMStudioHostState) -> [String] {
        var lines: [String] = []
        let app = s.appInstalled ? "LM Studio \(s.appVersion.isEmpty ? "(wersja nieznana)" : s.appVersion)"
            : "brak LM Studio (Instalacja › Homebrew: lm-studio)"
        let cli = s.cli ? "lms: gotowe" : "lms: nieprzygotowane (cmcrctl lms prepare)"
        let service = s.service.map { $0 ? "usługa: działa" : "usługa: wyłączona" }
        lines.append(([app, cli] + (service.map { [$0] } ?? [])).joined(separator: " · ") + " – konto \(s.account)")
        var hw = s.hardwareText.isEmpty ? "?" : s.hardwareText
        if s.appleSilicon == false { hw += " – LM Studio wymaga Apple silicon" }
        if let free = s.diskFreeKB { hw += " · wolne \(LMStudio.gb(free * 1024))" }
        lines.append("Komputer: " + hw)
        if s.models.isEmpty {
            lines.append("Pobrane modele: brak")
        } else {
            lines.append("Pobrane modele (\(s.models.count), razem \(LMStudio.gb(s.modelsBytes))"
                         + (s.modelsFromFolder ? ", z folderu – lms nie działa" : "") + "):")
            for m in s.models {
                let extra = [m.params, m.format.uppercased()].filter { !$0.isEmpty }.joined(separator: ", ")
                lines.append("  \(m.key) – \(LMStudio.gb(m.sizeBytes))" + (extra.isEmpty ? "" : " (\(extra))"))
            }
        }
        lines.append("Załadowany: \(s.loadedText)")
        lines.append("Serwer: \(s.serverText)")
        for w in s.warnings { lines.append("Uwaga: \(w)") }
        if let e = s.error { lines.append("✘ \(e)") }
        return lines
    }

    static func models(_ a: ModuleArguments) -> Int32 {
        expect(a, "models", options: [], positional: 1)
        for s in LMStudioCatalog.load() { Console.out(s.title) }
        Console.out("Listę zmienisz w aplikacji: Instalacja › LM Studio › Proponowane › Edytuj listę…")
        return ExitCode.success
    }

    // MARK: Fit, download, load

    static func fit(_ a: ModuleArguments) async -> Int32 {
        expect(a, "fit", options: ["--quant", "--size", "--context"], positional: 3)
        let model = ref(a, a[1])
        let bytes = size(a, model)
        let ctx = context(a)
        let targets = ModuleHosts.readOnly(a[2])
        let ssh = sshSettings
        Console.out("\(model.key): " + (bytes.map { "ok. \(LMStudio.gb($0))" } ?? "rozmiar nieznany (--size GB)")
                    + ", kontekst \(ctx).")
        return await eachHost(targets, a, header: false) { io in
            guard let s = await state(io, ssh: ssh) else { return ExitCode.failure }
            let decision = LMStudioDecision.decide(model, sizeBytes: bytes, context: ctx, state: s, download: true, allowTight: false)
            io.out("\(io.host.name): " + line(decision, state: s))
            return ExitCode.success
        }
    }

    nonisolated static func line(_ d: LMStudioDecision, state: LMStudioHostState) -> String {
        switch d {
        case .already: return "już pobrany"
        case .run(let fit), .skip(let fit):
            if fit.verdict == .notChecked, let e = state.error { return "\(fit.verdict.label) – \(e)" }
            return "\(fit.verdict.label) – \(fit.reason)"
        }
    }

    static func get(_ a: ModuleArguments) async -> Int32 {
        expect(a, "get", options: ["--quant", "--size", "--allow-tight"], positional: 3)
        let model = ref(a, a[1])
        let bytes = size(a, model)
        let allowTight = a.has("--allow-tight")
        let targets = ModuleHosts.changing(a[2], a.command)
        var b = a
        b.jobs = min(a.jobs ?? 1, LMStudio.downloadParallel)
        if let jobs = a.jobs, jobs > LMStudio.downloadParallel {
            Console.err("Uwaga: najwyżej \(LMStudio.downloadParallel) komputery pobierają naraz (internet szkoły) – -j \(LMStudio.downloadParallel).")
        }
        if let bytes {
            Console.out("\(model.key): ok. \(LMStudio.gb(bytes)) na komputer"
                        + (targets.count > 1 ? ", razem z internetu do ok. \(LMStudio.gb(bytes * Int64(targets.count)))." : "."))
        } else {
            Console.out("\(model.key): rozmiar nieznany – sprawdzany jest tylko zapas miejsca na dysku (podaj --size GB, by ocenić pamięć).")
        }
        logAction(targets)
        let ssh = sshSettings
        let user = student
        return await eachHost(targets, b) { io in
            guard let s = await state(io, ssh: ssh) else { return ExitCode.failure }
            switch LMStudioDecision.decide(model, sizeBytes: bytes, context: LMStudio.defaultContext, state: s, download: true,
                                           allowTight: allowTight) {
            case .already:
                io.out("✔ \(model.key) jest już pobrany – pominięto.")
                return ExitCode.success
            case .skip(let fit):
                io.err("✘ Pominięto: " + line(.skip(fit), state: s)
                       + (fit.verdict == .tight ? " Pobierz mimo to: --allow-tight." : ""))
                return ExitCode.failure
            case .run:
                let r = await Interruption.shared.run(Scripts.lmStudioGet(model, sizeBytes: bytes, studentUser: user), on: io.host,
                                                      password: Keychain.password(for: io.host), settings: ssh,
                                                      onOutput: io.stream)
                return io.report(r)
            }
        }
    }

    /// The name of this Mac in `--from`.
    static let thisMac = "ten-mac"

    static func send(_ a: ModuleArguments) async -> Int32 {
        let syntax = "Użycie: cmcrctl lms send MODEL|WYDAWCA/MODEL --from KOMP|\(thisMac) KOMP [--allow-tight]"
        expect(a, "send", options: ["--from", "--allow-tight", "--no-progress"], positional: 3)
        guard let raw = a[1], let from = a.value("--from") else { moduleUsageError(a.command, syntax) }
        let asFolder = try? LMStudio.folder(raw)
        let asModel = try? LMStudioModelRef(raw)
        guard asFolder != nil || asModel != nil else { moduleUsageError(a.command, LMStudioError.invalidFolder(raw).localizedDescription) }
        let ssh = sshSettings
        let origin = from == thisMac ? nil : ModuleHosts.one(from, a.command, usage: syntax)
        let chosen = ModuleHosts.changing(a[2], a.command)
        let targets = chosen.filter { $0.id != origin?.id }
        guard !targets.isEmpty else { moduleUsageError(a.command, "Komputer źródłowy to jedyny wybrany komputer – podaj, dokąd wysłać model.") }
        let source: LMStudioSource = origin.map { .host($0, password: Keychain.password(for: $0)) } ?? .thisMac

        // The folder and the size of the model, from the state of the source.
        let state: LMStudioHostState
        if let origin {
            let r = await Interruption.shared.run(Scripts.lmStudioStatus(studentUser: student), on: origin,
                                                  password: Keychain.password(for: origin), settings: ssh, timeout: 180, onOutput: nil)
            guard r.succeeded else {
                Console.err("✘ \(origin.name): \(LMStudioParser.failure(r.stderrText) ?? SSH.diagnose(r).1)")
                return ExitCode.failure
            }
            state = LMStudioParser.parse(r.stdoutText)
        } else {
            guard let local = await LMStudioShare.localState(settings: ssh) else { fail("Nie udało się odczytać modeli LM Studio na tym Macu.") }
            state = local
        }
        let found = asModel.flatMap { state.model(for: $0) } ?? state.models.first { $0.folder.lowercased() == raw.lowercased() }
        guard let found, let share = try? LMStudioShare(folder: found.folder, source: source, studentUser: student, settings: ssh) else {
            Console.err("✘ Modelu \(raw) nie ma na źródle (\(source.name)).")
            return ExitCode.failure
        }
        let estimate = ShareEstimate(bytes: found.sizeBytes > 0 ? found.sizeBytes : nil, computers: targets.count,
                                     speeds: ScriptCommands.measuredSpeeds(targets))
        Console.out("\(share.folder) (źródło: \(source.name)). " + ShareEstimate.nothingFromInternet)
        Console.out(estimate.sending)
        logAction(targets)
        let allowTight = a.has("--allow-tight")
        var b = a
        b.jobs = min(a.jobs ?? 1, SendSlots.limit)
        let code = await eachHost(targets, b) { io in
            let r = await Interruption.shared.job(on: io.host) { handle in
                await share.send(to: io.host, allowTight: allowTight, password: Keychain.password(for: io.host), handle: handle,
                                 onOutput: io.stream, onProgress: io.transfer)
            }
            return io.report(r)
        }
        await share.discardNow()
        return code
    }

    static func load(_ a: ModuleArguments) async -> Int32 {
        expect(a, "load", options: ["--context", "--gpu", "--allow-tight", "--size"], positional: 3)
        let model = ref(a, a[1])
        let ctx = context(a)
        let gpu: LMStudioGPU
        do { gpu = try LMStudioGPU(a.value("--gpu") ?? "max") } catch { moduleUsageError(a.command, error.localizedDescription) }
        let bytes = size(a, model)
        let allowTight = a.has("--allow-tight")
        let targets = ModuleHosts.changing(a[2], a.command)
        logAction(targets)
        let ssh = sshSettings
        let user = student
        return await eachHost(targets, a) { io in
            guard let s = await state(io, ssh: ssh) else { return ExitCode.failure }
            // A Mac without the model is skipped (LMStudioDecision); the script loads only the exact model.
            let local = s.model(for: model)
            switch LMStudioDecision.decide(model, sizeBytes: bytes, context: ctx, state: s, download: false, allowTight: allowTight) {
            case .skip(let fit):
                io.err("✘ Pominięto: " + line(.skip(fit), state: s) + (fit.verdict == .tight ? " Załaduj mimo to: --allow-tight." : ""))
                return ExitCode.failure
            case .run, .already:
                let key = local.flatMap { (try? LMStudioModelRef($0.key)) } ?? model
                let r = await Interruption.shared.run(Scripts.lmStudioLoad(key, context: ctx, gpu: gpu, studentUser: user),
                                                      on: io.host, password: Keychain.password(for: io.host), settings: ssh,
                                                      onOutput: io.stream)
                return io.report(r)
            }
        }
    }

    // MARK: Server, unload, prepare, removal

    static func simple(_ a: ModuleArguments, _ sub: String, at index: Int,
                       _ script: @escaping @Sendable (String) -> RemoteScript) async -> Int32 {
        expect(a, sub, options: [], positional: index + 1)
        let targets = ModuleHosts.changing(a[index], a.command)
        let s = script(student)
        return await runEach(targets, a, ssh: sshSettings) { _ in s }
    }

    static func server(_ a: ModuleArguments) async -> Int32 {
        expect(a, "server", options: ["--port"], positional: 3)
        let start: Bool
        switch a[1] {
        case "start": start = true
        case "stop": start = false
        default: moduleUsageError(a.command, "Użycie: cmcrctl lms server start|stop KOMP [--port N]")
        }
        var port = LMStudio.defaultPort
        if let raw = a.value("--port") {
            guard start else { moduleUsageError(a.command, "--port dotyczy tylko lms server start.") }
            do { port = try LMStudio.port(raw) } catch { moduleUsageError(a.command, error.localizedDescription) }
        }
        let targets = ModuleHosts.changing(a[2], a.command)
        let script = Scripts.lmStudioServer(start: start, port: port, studentUser: student)
        return await runEach(targets, a, ssh: sshSettings) { _ in script }
    }

    static func remove(_ a: ModuleArguments) async -> Int32 {
        expect(a, "rm", options: ["--dry-run"], positional: 3)
        guard let raw = a[1] else { moduleUsageError(a.command, "Użycie: cmcrctl lms rm MODEL|WYDAWCA/MODEL KOMP [--dry-run]") }
        // A model key, or the folder itself: both are checked here, the folder is found per Mac.
        let asFolder = try? LMStudio.folder(raw)
        let asModel = try? LMStudioModelRef(raw)
        guard asFolder != nil || asModel != nil else { moduleUsageError(a.command, LMStudioError.invalidFolder(raw).localizedDescription) }
        let targets = ModuleHosts.changing(a[2], a.command)
        let dry = a.has("--dry-run")
        if !dry && !a.yes && isatty(STDIN_FILENO) != 0 {
            Console.err("Podgląd – na komputerach nic jeszcze nie zostało zmienione:")
            _ = await removeEach(targets, a, raw: raw, folder: asFolder, model: asModel, dryRun: true)
        }
        if !dry {
            CLI.confirm("Usunąć model \(raw) z konta „\(student)” na: \(ModuleHosts.names(targets))? Tego nie można cofnąć – "
                        + "trzeba go będzie pobrać ponownie.", yes: a.yes)
            logAction(targets)
        }
        return await removeEach(targets, a, raw: raw, folder: asFolder, model: asModel, dryRun: dry)
    }

    static func removeEach(_ targets: [Machine], _ a: ModuleArguments, raw: String, folder: String?, model: LMStudioModelRef?,
                           dryRun: Bool) async -> Int32 {
        let ssh = sshSettings
        let user = student
        return await eachHost(targets, a) { io in
            guard let s = await state(io, ssh: ssh) else { return ExitCode.failure }
            let found = model.flatMap { s.model(for: $0) }
                ?? s.models.first { $0.folder.lowercased() == raw.lowercased() }
            guard let target = found.map(\.folder).flatMap({ try? LMStudio.folder($0) }) ?? folder else {
                io.out("✔ Modelu \(raw) nie ma na koncie \(user) – nic do usunięcia.")
                return ExitCode.success
            }
            let r = await Interruption.shared.run(Scripts.lmStudioDelete(folder: target, dryRun: dryRun, studentUser: user),
                                                  on: io.host, password: Keychain.password(for: io.host), settings: ssh,
                                                  timeout: 600, onOutput: io.stream)
            return io.report(r)
        }
    }
}
