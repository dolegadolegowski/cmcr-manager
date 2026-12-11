import CMCRCore
import Foundation

/// `cmcrctl speedtest` – the speed of each Mac's connection with this Mac (SpeedTest.swift), like „Test prędkości” in
/// the app. Read-only: without KOMP every Mac; Ctrl-C ends at once (nothing to stop on the iMacs, `head`/`wc` end with
/// the session). Always one Mac at a time, and never together with the app's own measurement (SpeedGate). The results
/// are only printed: status-cache.json belongs to the app.
enum SpeedTestCLI {
    static let usage = """
      cmcrctl speedtest [KOMP] [--size MB] [--json]   prędkość połączenia komputerów z tym Makiem przez SSH (z iMaca
                                                      i do iMaca, opóźnienie), zawsze po jednym komputerze (-j jest
                                                      pomijane); --size: próbka w każdą stronę, 1–512 MB (domyślnie 32)
    """

    static let spec = ModuleSpec(flags: ["--json"], values: ["--size"], maxPositional: 1, parallel: true)

    static let serialNote = "Pomiar prędkości działa zawsze po jednym komputerze, aby wyniki się nie zakłócały (-j pominięto)."
    static let waitNote = "Czekam na zakończenie innego pomiaru prędkości…"

    static func run(_ a: ModuleArguments, ssh: SSHSettings) async -> Int32 {
        let list = ModuleHosts.readOnly(a[0])
        let mb = a.int("--size", in: SpeedTestPolicy.sizeRangeMB) ?? SpeedTestPolicy.manualBytes >> 20
        let json = a.has("--json")
        if let jobs = a.jobs, jobs > 1 { Console.err(serialNote) }
        var rows: [[String: Any]] = []
        var code = ExitCode.success
        for h in list {
            guard let lease = await SpeedGate.shared.acquire(onWait: { Console.err(waitNote) }) else {
                return ExitCode.failure
            }
            let o = await SpeedTest.run(on: h, password: Keychain.password(for: h), settings: ssh, bytes: mb << 20,
                                        manual: true)
            lease.release()
            if o.sample == nil { code = ExitCode.failure }
            if json {
                rows.append(row(h, o))
            } else {
                Console.out(line(h, o))
                if o.sample == nil, !o.result.started, HostTrust.refusal(o.result) != nil {
                    Console.out("  W terminalu: cmcrctl trust \(h.name) – pokaże odcisk klucza i zapyta o zaufanie.")
                }
            }
        }
        if json, let data = try? JSONSerialization.data(withJSONObject: rows,
                                                        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            Console.write(.stdout, data + Data("\n".utf8))
        }
        return code
    }

    /// „● imac04: z iMaca 412 Mb/s, do iMaca 380 Mb/s, opóźnienie 2,0 ms (Wi-Fi 5 GHz, 866 Mb/s)”.
    static func line(_ h: Machine, _ o: SpeedTestOutcome) -> String {
        guard let s = o.sample, let down = s.downMbps, let up = s.upMbps else {
            return "○ \(h.name): \(o.error ?? "Pomiar nieudany.")"
        }
        var text = "● \(h.name): z iMaca \(SpeedFormat.mbps(down)) Mb/s, do iMaca \(SpeedFormat.mbps(up)) Mb/s"
        if let rtt = s.rttMs { text += ", opóźnienie \(SpeedFormat.latency(rtt))" }
        // Reported by the iMac: escaped like every remote value shown in the terminal.
        if let link = s.link { text += " (\(TerminalText.escape(link, keepBackslash: true)))" }
        if s.isSlow { text += " – wolne połączenie" }
        return text
    }

    static func row(_ h: Machine, _ o: SpeedTestOutcome) -> [String: Any] {
        let s = o.sample
        func value(_ v: Double?) -> Any { v.map { ($0 * 100).rounded() / 100 } ?? NSNull() }
        return [
            "name": h.name, "address": h.address, "online": s != nil || o.result.started,
            "down_mbps": value(s?.downMbps), "up_mbps": value(s?.upMbps),
            "rtt_ms": value(s?.rttMs), "rtt_max_ms": value(s?.rttMaxMs),
            "bytes": s?.bytes ?? NSNull(), "link": s?.link ?? NSNull(),
            "measured_at": s.map { ISO8601DateFormatter().string(from: $0.measuredAt) } ?? NSNull(),
            "message": o.error ?? "",
        ]
    }
}
