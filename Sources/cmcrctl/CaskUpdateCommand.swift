import CMCRCore
import Foundation

/// `cmcrctl cask-update check|install`: Android Studio (and later other Homebrew casks) updated like the app's
/// Aktualizacje › Aktualizacje aplikacji › Android Studio (Scripts+CaskUpdates.swift).
@MainActor
enum CaskUpdateCLI {
    nonisolated static let usage = """
      cmcrctl cask-update check [KOMP] [--cask NAZWA]
                                                wersja Android Studio na komputerach: zainstalowana, dostępna w Homebrew,
                                                kto ma je otwarte; niczego nie instaluje (--cask: inny program, domyślnie
                                                android-studio)
      cmcrctl cask-update install KOMP [--cask NAZWA] [--quit-running] [--adopt] [-j N]
                                                aktualizacja przez Homebrew z postępem pobierania (MB, %, MB/s); naraz
                                                pobierają najwyżej 3 komputery (-j N: inna liczba); komputer z otwartym
                                                Android Studio jest pomijany; --quit-running: po osobnym potwierdzeniu, które
                                                wymienia te komputery, Android Studio dostaje „Zakończ”, a po 30 s SIGTERM
                                                (niezapisana praca uczniów może przepaść); --adopt: Android Studio
                                                zainstalowane bez Homebrew zostanie zastąpione wersją z Homebrew
    """

    nonisolated static let spec = ModuleSpec(flags: ["--quit-running", "--adopt"], values: ["--cask"], maxPositional: 2,
                                             parallel: true)

    static let syntax = "Użycie: cmcrctl cask-update check [KOMP] [--cask NAZWA] | install KOMP [--cask NAZWA] [--quit-running] [--adopt] [-j N]"

    static func run(_ a: ModuleArguments) async -> Int32 {
        switch a[0] {
        case "check": return await check(a)
        case "install": return await install(a)
        case nil: moduleUsageError(a.command, syntax)
        case let other?: moduleUsageError(a.command, "Nieznane polecenie cask-update \(other).\n" + syntax)
        }
    }

    static func app(_ a: ModuleArguments) -> CaskApp {
        guard let token = a.value("--cask") else { return .androidStudio }
        guard CaskApp.isValidToken(token), let app = CaskApp.named(token) else {
            moduleUsageError(a.command, "--cask: nieobsługiwany program „\(token)”. Obsługiwane: "
                             + CaskApp.known.map(\.token).joined(separator: ", ") + ".")
        }
        return app
    }

    static func check(_ a: ModuleArguments) async -> Int32 {
        for flag in ["--quit-running", "--adopt"] where a.has(flag) {
            moduleUsageError(a.command, "Opcja \(flag) dotyczy tylko polecenia cask-update install.")
        }
        let app = app(a)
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
        let app = app(a)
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
