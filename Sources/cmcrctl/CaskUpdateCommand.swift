import CMCRCore
import Foundation

/// `cmcrctl cask-update check|install`: programs from Homebrew updated like in the app's Aktualizacje. Without `--all`
/// and `--cask` (or with `--cask android-studio`): Android Studio, with its own options; else the other programs
/// Homebrew has on the iMacs (`CaskUpdatePlan`, `Operations.updateCasks`), never closed at a student's.
@MainActor
enum CaskUpdateCLI {
    nonisolated static let usage = """
      cmcrctl cask-update check [KOMP] [--all | --cask NAZWA[,NAZWA…]]
                                                wersja Android Studio na komputerach: zainstalowana, dostępna w Homebrew,
                                                kto ma je otwarte; niczego nie instaluje; --all: wszystkie programy
                                                z Homebrew – które mają nowszą wersję, na których komputerach i kto ma je
                                                otwarte; --cask: tylko te programy (np. firefox,google-chrome)
      cmcrctl cask-update install KOMP [--quit-running] [--adopt] [-j N]
                                                aktualizacja Android Studio przez Homebrew z postępem pobierania (MB, %,
                                                MB/s); naraz pobierają najwyżej 3 komputery (-j N: inna liczba); komputer
                                                z otwartym Android Studio jest pomijany; --quit-running: po osobnym
                                                potwierdzeniu, które wymienia te komputery, Android Studio dostaje
                                                „Zakończ”, a po 30 s SIGTERM (niezapisana praca uczniów może przepaść);
                                                --adopt: Android Studio zainstalowane bez Homebrew zostanie zastąpione
                                                wersją z Homebrew
      cmcrctl cask-update install KOMP --all | --cask NAZWA[,NAZWA…] [-j N]
                                                aktualizacja programów z Homebrew (--all: wszystkich z nowszą wersją oprócz
                                                Android Studio) po sprawdzeniu i potwierdzeniu listy; program otwarty
                                                u ucznia jest pomijany i nigdy nie jest zamykany; programów instalowanych
                                                z pakietu .pkg i takich, które nie są aplikacją, polecenie nie rusza
                                                (kod 1, gdy taki program ma nowszą wersję i jest wymieniony w --cask)
    """

    nonisolated static let spec = ModuleSpec(flags: ["--quit-running", "--adopt", "--all"], values: ["--cask"], maxPositional: 2,
                                             parallel: true)

    static let syntax = "Użycie: cmcrctl cask-update check [KOMP] [--all | --cask NAZWA[,NAZWA…]] | install KOMP "
        + "[--all | --cask NAZWA[,NAZWA…]] [--quit-running] [--adopt] [-j N]"

    static func run(_ a: ModuleArguments) async -> Int32 {
        guard let action = a[0] else { moduleUsageError(a.command, syntax) }
        guard ["check", "install"].contains(action) else {
            moduleUsageError(a.command, "Nieznane polecenie cask-update \(action).\n" + syntax)
        }
        switch selection(a) {
        case .androidStudio: return action == "check" ? await check(a) : await install(a)
        case .programs(let tokens): return action == "check" ? await checkPrograms(a, tokens) : await installPrograms(a, tokens)
        }
    }

    enum Selection {
        case androidStudio
        /// nil: all.
        case programs([String]?)
    }

    static func selection(_ a: ModuleArguments) -> Selection {
        let names = a.value("--cask")?.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if a.has("--all"), names != nil { moduleUsageError(a.command, "Podaj --all albo --cask, nie oba naraz.") }
        for name in names ?? [] where !CaskApp.isValidToken(name) {
            moduleUsageError(a.command, "--cask: niepoprawna nazwa pakietu Homebrew „\(name)”.")
        }
        let studio = CaskApp.androidStudio.token
        if !a.has("--all"), names == nil || names == [studio] { return .androidStudio }
        if a[0] == "install", names?.contains(studio) == true {
            moduleUsageError(a.command, "Android Studio aktualizuje się osobno: cmcrctl cask-update install KOMP.")
        }
        for flag in ["--quit-running", "--adopt"] where a.has(flag) {
            moduleUsageError(a.command, "Opcja \(flag) dotyczy tylko Android Studio – inne programy otwarte u uczniów są pomijane.")
        }
        return .programs(names)
    }

    // MARK: - All programs

    /// Asks every Mac; prints the failures. Read-only (only Homebrew's version list is refreshed).
    static func inventories(_ targets: [Machine], jobs: Int?) async -> [(host: Machine, inventory: CaskInventory)] {
        let ssh = sshSettings, box = ResultBox(count: targets.count)
        _ = await runHosts(targets, jobs: jobs ?? max(1, settings.maxParallel), prefixLines: false) { io in
            let r = await SSH.run(Scripts.caskInventory(), on: io.host, password: Keychain.password(for: io.host), settings: ssh,
                                  timeout: OperationTimeout.caskCheck)
            box.set(io.index, r)
            guard r.succeeded else { return io.report(r) }
            guard let inventory = CaskInventory.parse(r.stdoutText) else {
                io.err("✘ \(io.host.name): nie udało się odczytać listy programów z Homebrew.")
                return ExitCode.failure
            }
            if !inventory.busy.isEmpty { io.err("⚠︎ \(io.host.name): trwa inne polecenie Homebrew (\(TerminalText.escape(inventory.busy))).") }
            if !inventory.note.isEmpty { io.err("⚠︎ \(io.host.name): \(TerminalText.escape(inventory.note)).") }
            return ExitCode.success
        }
        return zip(targets, box.all()).compactMap { h, r in
            r.flatMap { $0.succeeded ? CaskInventory.parse($0.stdoutText) : nil }.map { (h, $0) }
        }
    }

    static func only(_ tokens: [String]?, _ checked: [(host: Machine, inventory: CaskInventory)]) -> [(host: Machine, inventory: CaskInventory)] {
        guard let tokens else { return checked }
        return checked.map { ($0.host, CaskInventory(programs: $0.inventory.programs.filter { tokens.contains($0.token) })) }
    }

    /// Names from `--cask` that Homebrew has on none of the Macs asked.
    static func reportUnknown(_ tokens: [String]?, _ checked: [(host: Machine, inventory: CaskInventory)]) -> Bool {
        let there = Set(checked.flatMap { $0.inventory.programs.map(\.token) })
        let unknown = (tokens ?? []).filter { !there.contains($0) }
        if !unknown.isEmpty, !checked.isEmpty {
            Console.err("✘ Homebrew nie ma na tych komputerach programu: \(unknown.joined(separator: ", ")).")
        }
        return !unknown.isEmpty
    }

    static func printBlocked(_ overview: CaskOverview) {
        guard !overview.blocked.isEmpty else { return }
        Console.out("Nowsza wersja, ale nie do aktualizacji tym poleceniem:")
        for row in overview.blocked { Console.out("  \(row.line) – \(row.problem?.text ?? "")") }
    }

    static func checkPrograms(_ a: ModuleArguments, _ tokens: [String]?) async -> Int32 {
        let targets = ModuleHosts.readOnly(a[1])
        let checked = only(tokens, await inventories(targets, jobs: a.jobs))
        let unknown = reportUnknown(tokens, checked)
        guard !checked.isEmpty else { return ExitCode.failure }
        let overview = CaskOverview(checked)
        if !overview.outdated.isEmpty {
            Console.out("Do aktualizacji (cmcrctl cask-update install KOMP --all):")
            for row in overview.outdated { Console.out("  \(row.token) – \(row.line)") }
        }
        if let row = overview.androidStudio {
            Console.out("Osobno (cmcrctl cask-update install KOMP):")
            Console.out("  \(row.line)" + (row.problem.map { " – \($0.text)" } ?? ""))
        }
        printBlocked(overview)
        if !overview.current.isEmpty { Console.out("Aktualne: \(overview.current.joined(separator: ", "))") }
        if overview.outdated.isEmpty, overview.blocked.isEmpty, overview.androidStudio == nil, overview.current.isEmpty, !unknown {
            Console.out("Homebrew nie ma na tych komputerach żadnych programów.")
        }
        return unknown || checked.count < targets.count ? ExitCode.failure : ExitCode.success
    }

    static func installPrograms(_ a: ModuleArguments, _ tokens: [String]?) async -> Int32 {
        let targets = ModuleHosts.changing(a[1], a.command)
        let checked = await inventories(targets, jobs: nil)
        let unknown = reportUnknown(tokens, checked)
        let overview = CaskOverview(only(tokens, checked))
        printBlocked(overview)
        // A program named with --cask that could not be updated is not a success.
        let incomplete = unknown || checked.count < targets.count || (tokens != nil && !overview.blocked.isEmpty)
        let plan = CaskUpdatePlan(checked, tokens: tokens.map(Set.init))
        guard !plan.isEmpty else {
            if !checked.isEmpty { Console.out("Nie ma programów do zaktualizowania.") }
            return incomplete ? ExitCode.failure : ExitCode.success
        }
        let parallel = a.jobs ?? CaskUpdateParallel.limit(maxParallel: settings.maxParallel)
        CLI.confirm("Zaktualizować programy z Homebrew?\n" + plan.lines.map { "  \($0)\n" }.joined()
                    + plan.confirmation(parallel: parallel), yes: a.yes)
        logAction(plan.targets)
        let ssh = sshSettings
        let codes = await runHosts(plan.targets, jobs: parallel, prefixLines: a.prefix) { io in
            io.out("\(io.host.name):")
            let (r, _) = await Interruption.shared.job(on: io.host) { handle in
                await Operations.updateCasks(plan.programs[io.host.id] ?? [], on: io.host, password: Keychain.password(for: io.host),
                                             settings: ssh, handle: handle, onOutput: io.stream)
            }
            return io.report(r)
        }
        return incomplete || codes.contains { $0 != ExitCode.success } ? ExitCode.failure : ExitCode.success
    }

    // MARK: - Android Studio

    static func check(_ a: ModuleArguments) async -> Int32 {
        for flag in ["--quit-running", "--adopt"] where a.has(flag) {
            moduleUsageError(a.command, "Opcja \(flag) dotyczy tylko polecenia cask-update install.")
        }
        let app = CaskApp.androidStudio
        let targets = ModuleHosts.readOnly(a[1])
        let ssh = sshSettings
        let codes = await runHosts(targets, jobs: a.jobs ?? max(1, settings.maxParallel), prefixLines: a.prefix) { io in
            let h = io.host
            let r = await SSH.run(Scripts.caskStatus([app]), on: h, password: Keychain.password(for: h), settings: ssh,
                                  timeout: OperationTimeout.caskCheck)
            guard r.succeeded, let s = CaskStatus.parse(r.stdoutText).first else {
                if r.succeeded { io.err("✘ \(h.name): brak odpowiedzi o \(app.title).") }
                return r.succeeded ? ExitCode.failure : io.report(r)
            }
            io.out("\(h.name): \(s.summary(title: app.title))")
            return ExitCode.success
        }
        return codes.allSatisfy { $0 == ExitCode.success } ? ExitCode.success : ExitCode.failure
    }

    static func install(_ a: ModuleArguments) async -> Int32 {
        let app = CaskApp.androidStudio
        let targets = ModuleHosts.changing(a[1], a.command)
        let parallel = a.jobs ?? CaskUpdateParallel.limit(maxParallel: settings.maxParallel)
        let ssh = sshSettings
        // Closing the app is a decision about named Macs (owner's rule): a quick check finds where it is open now, the
        // question names those Macs and their students, and only they get the „quit” policy, for those accounts only – a
        // Mac where somebody else has the app open by the time it is closed (after the download) is skipped, not closed
        // (przegląd LAB-22).
        var quitOn: [UUID: [String]] = [:]
        if a.has("--quit-running") {
            let open = await openNow(app, on: targets, ssh: ssh)
            if open.isEmpty {
                Console.out("\(app.title) nie jest teraz otwarte na żadnym z tych komputerów – nic nie trzeba zamykać.")
            } else {
                CLI.confirm("Zamknąć \(app.title) u uczniów? " + CaskUpdateText.quitConfirmation(
                    app, hosts: open.map { ($0.host.name, $0.users.map { TerminalText.escape($0) }) }), yes: a.yes)
                quitOn = Dictionary(open.map { ($0.host.id, $0.users) }, uniquingKeysWith: { a, _ in a })
            }
        }
        if a.has("--adopt") {
            CLI.confirm("Przejąć \(app.title) przez Homebrew na: \(ModuleHosts.names(targets))? "
                        + CaskUpdateText.adoptConfirmation(app, computers: targets.count), yes: a.yes)
        }
        let adopt = a.has("--adopt"), quitting = quitOn
        Console.out(CaskUpdateText.confirmation(app, computers: targets.count, parallel: min(parallel, targets.count)))
        logAction(targets)
        let results = ResultBox(count: targets.count)
        let codes = await runHosts(targets, jobs: parallel, prefixLines: a.prefix) { io in
            io.out("\(io.host.name):")
            let script = Scripts.caskUpgrade(app, running: quitting[io.host.id].map { .quit(users: $0) } ?? .skip,
                                             adoptManual: adopt)
            let r = await Interruption.shared.run(script, on: io.host, password: Keychain.password(for: io.host),
                                                  settings: ssh, timeout: OperationTimeout.caskUpgrade, onOutput: io.stream)
            results.set(io.index, r)
            return io.report(r)
        }
        // Macs skipped because a student has the app open: listed with the way to close it there.
        let skipped = zip(targets, results.all()).compactMap { h, r -> (Machine, [String])? in
            guard let r, r.started, !r.cancelled, r.exitCode == ScriptCode.caskAppRunning else { return nil }
            return (h, CaskUpdateText.openUsers(in: r.stdoutText))
        }
        let open = skipped.filter { !$0.1.isEmpty }
        if !open.isEmpty {
            Console.err("↷ Pominięto – \(app.title) otwarte u uczniów: "
                        + open.map { "\($0.0.name) (\($0.1.map { TerminalText.escape($0) }.joined(separator: ", ")))" }
                            .joined(separator: ", ") + ".")
            let list = open.map { $0.0.number.map(String.init) ?? $0.0.name }.joined(separator: ",")
            Console.err("  Aby zamknąć je i zaktualizować: cmcrctl cask-update install \(list) --quit-running")
        }
        return codes.allSatisfy { $0 == ExitCode.success } ? ExitCode.success : ExitCode.failure
    }

    /// Macs where the app is open now, with the accounts as the Mac reported them (escape them before printing; no
    /// `brew update`: only who has it open matters here).
    static func openNow(_ app: CaskApp, on targets: [Machine], ssh: SSHSettings) async -> [(host: Machine, users: [String])] {
        let box = ResultBox(count: targets.count)
        _ = await runHosts(targets, jobs: max(1, settings.maxParallel), prefixLines: false) { io in
            let r = await SSH.run(Scripts.caskStatus([app], updateSeconds: 0), on: io.host,
                                  password: Keychain.password(for: io.host), settings: ssh, timeout: OperationTimeout.caskCheck)
            box.set(io.index, r)
            return ExitCode.success
        }
        return zip(targets, box.all()).compactMap { h, r in
            guard let r, r.succeeded, let s = CaskStatus.parse(r.stdoutText).first, !s.runningUsers.isEmpty else { return nil }
            return (h, s.runningUsers)
        }
    }
}
