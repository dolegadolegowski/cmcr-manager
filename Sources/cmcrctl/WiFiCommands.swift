import CMCRCore
import Foundation

/// `cmcrctl wifi [show] [KOMP]` and `cmcrctl wifi forget-others KOMP`: Wi‑Fi of the iMacs against the lab's network
/// („Sieć Wi‑Fi pracowni” in Settings, or `--lab`). The same check and removal as the app (README › Sieć Wi‑Fi).
@MainActor
enum WiFiCLI {
    nonisolated static let usage = """
      cmcrctl wifi [show] [KOMP] [--lab SIEĆ]   Wi‑Fi iMaców: bieżąca sieć („nieznana”, gdy macOS ukrywa nazwę;
                                                z zapisanym hasłem administratora albo z sudo bez hasła
                                                odczytywana też jako root), zapamiętane sieci (* – inne niż sieć
                                                pracowni) i połączenie z aplikacją; kod 1, gdy iMac jest połączony
                                                z inną siecią niż sieć pracowni (z Ustawień albo --lab)
      cmcrctl wifi forget-others KOMP [--lab SIEĆ] [--dry-run]
                                                zapomnij zapamiętane sieci Wi‑Fi inne niż sieć pracowni (razem
                                                z ich hasłami): najpierw lista dla każdego iMaca i pytanie; nigdy
                                                sieci pracowni; sieć, z którą iMac jest teraz połączony, zostaje,
                                                gdy znana jest jej nazwa (inaczej uwaga na liście);
                                                --dry-run: tylko lista
    """

    nonisolated static let spec = ModuleSpec(flags: ["--dry-run"], values: ["--lab"], maxPositional: 2, parallel: true)

    static let syntax = "Użycie: cmcrctl wifi [show] [KOMP] [--lab SIEĆ] | wifi forget-others KOMP [--lab SIEĆ] [--dry-run]"

    static func run(_ a: ModuleArguments) async -> Int32 {
        switch a[0] {
        case "forget-others": return await forgetOthers(a)
        case "show": return await show(a, spec: a[1])
        case nil: return await show(a, spec: nil)
        case let other?:
            guard a.positional.count == 1 else { moduleUsageError(a.command, "Nieznane polecenie wifi \(other).\n" + syntax) }
            return await show(a, spec: other)
        }
    }

    static func labName(_ a: ModuleArguments) -> String { a.value("--lab") ?? settings.labWiFi }

    static func show(_ a: ModuleArguments, spec: String?) async -> Int32 {
        if a.has("--dry-run") { moduleUsageError(a.command, "Opcja --dry-run dotyczy tylko polecenia wifi forget-others.") }
        let lab = labName(a)
        let targets = ModuleHosts.readOnly(spec)
        if lab.isEmpty {
            Console.err("Sieć Wi‑Fi pracowni nie jest ustawiona – bez porównania (ustaw ją w Konfiguracja › Ustawienia › "
                        + "Połączenie z iMacami albo podaj --lab).")
        }
        let ssh = sshSettings
        let timeout = TimeInterval(settings.connectTimeout + 25)
        let codes = await runHosts(targets, jobs: a.jobs ?? 1, prefixLines: a.prefix) { io in
            let r = await SSH.run(Scripts.wifiCheck(), on: io.host, password: Keychain.password(for: io.host),
                                  settings: ssh, timeout: timeout)
            guard r.succeeded else {
                io.out("○ \(io.host.name): \(SSH.diagnose(r).1)")
                if !r.started, HostTrust.refusal(r) != nil {
                    io.out("  W terminalu: cmcrctl trust \(io.host.name) – pokaże odcisk klucza i zapyta o zaufanie.")
                }
                return ExitCode.failure
            }
            let w = WiFiState(info: Parsers.keyValues(r.stdoutText))
            for line in describe(w, lab: lab, name: io.host.name) { io.out(line) }
            return w.isMismatch(lab: lab) ? ExitCode.failure : ExitCode.success
        }
        return codes.allSatisfy { $0 == ExitCode.success } ? ExitCode.success : ExitCode.failure
    }

    /// Names from the iMac, escaped for the terminal (a network can be called anything).
    nonisolated static func quoted(_ name: String) -> String { "„\(TerminalText.escape(name, keepBackslash: true))”" }

    nonisolated static func describe(_ w: WiFiState, lab: String, name: String) -> [String] {
        let verdict = w.verdict(lab: lab)
        let current: String
        switch verdict {
        case .lab(let s): current = "Wi‑Fi \(quoted(s)) ✔ sieć pracowni"
        case .connected(let s): current = "Wi‑Fi \(quoted(s))"
        case .other(let s): current = "Wi‑Fi \(quoted(s)) – inna sieć niż sieć pracowni \(quoted(lab))"
        default: current = "Wi‑Fi: \(TerminalText.escape(verdict.text, keepBackslash: true))"
        }
        let mark = w.isMismatch(lab: lab) ? "⚠" : "●"
        var lines = ["\(mark) \(name): \(current)"
                     + (w.device == nil ? "" : " (połączenie z aplikacją: \(w.managementText))")]
        guard w.device != nil else { return lines }
        if w.remembered.isEmpty {
            lines.append("  zapamiętane: brak")
        } else {
            lines.append("  zapamiętane: " + w.remembered.map { quoted($0) + (!lab.isEmpty && $0 != lab ? "*" : "") }
                .joined(separator: ", "))
        }
        if !lab.isEmpty, !w.remembered.contains(lab) {
            lines.append("  ⚠ sieć pracowni \(quoted(lab)) nie jest zapamiętana na tym iMacu")
        }
        return lines
    }

    static func forgetOthers(_ a: ModuleArguments) async -> Int32 {
        let lab = labName(a)
        guard !lab.isEmpty else {
            moduleUsageError(a.command, "Nie ustawiono sieci Wi‑Fi pracowni – ustaw ją w aplikacji (Konfiguracja › Ustawienia › "
                             + "Połączenie z iMacami) albo podaj --lab \"nazwa sieci\".")
        }
        let targets = ModuleHosts.changing(a[1], "wifi forget-others")
        let ssh = sshSettings
        let timeout = TimeInterval(settings.connectTimeout + 25)
        let results = ResultBox(count: targets.count)
        // 1. What would go, on fresh data from every iMac (the script checks the same rules again before it removes).
        Console.out("Sieć pracowni: \(quoted(lab)). Sieci, które zostaną zapomniane (razem z zapisanymi hasłami):")
        let checks = await runHosts(targets, jobs: a.jobs ?? 1, prefixLines: a.prefix) { io in
            let r = await SSH.run(Scripts.wifiCheck(), on: io.host, password: Keychain.password(for: io.host),
                                  settings: ssh, timeout: timeout)
            results.set(io.index, r)
            guard r.succeeded else {
                io.out("○ \(io.host.name): \(SSH.diagnose(r).1)")
                return ExitCode.failure
            }
            let plan = WiFiForgetPlan(state: WiFiState(info: Parsers.keyValues(r.stdoutText)), lab: lab)
            io.out("  \(io.host.name): \(TerminalText.escape(plan.summary(lab: lab), keepBackslash: true))")
            return plan.refusal == nil ? ExitCode.success : ExitCode.failure
        }
        var work: [(host: Machine, networks: [String])] = []
        for (host, r) in zip(targets, results.all()) {
            guard let r, r.succeeded else { continue }
            let plan = WiFiForgetPlan(state: WiFiState(info: Parsers.keyValues(r.stdoutText)), lab: lab)
            if !plan.remove.isEmpty { work.append((host, plan.remove)) }
        }
        let checked = checks.allSatisfy { $0 == ExitCode.success } ? ExitCode.success : ExitCode.failure
        if a.has("--dry-run") { return checked }
        guard !work.isEmpty else {
            Console.out("Nie ma czego zapominać.")
            return checked
        }
        CLI.confirm("Zapomnieć te sieci Wi‑Fi \(Polish.onComputers(work.count)) (\(work.map(\.host.name).joined(separator: ", ")))? "
                    + "Ich hasła zostaną usunięte – aby znów się z nimi połączyć, trzeba je wpisać przy komputerze.",
                    yes: a.yes)
        let hosts = work.map(\.host)
        let networks = Dictionary(uniqueKeysWithValues: work.map { ($0.host.id, $0.networks) })
        logAction(hosts)
        let codes = await eachHost(hosts, a) { io in
            let script = Scripts.wifiForgetOthers(lab: lab, networks: networks[io.host.id] ?? [])
            let r = await Interruption.shared.run(script, on: io.host, password: Keychain.password(for: io.host),
                                                  settings: ssh, onOutput: io.stream)
            return io.report(r)
        }
        return checked == ExitCode.success && codes == ExitCode.success ? ExitCode.success : ExitCode.failure
    }
}
