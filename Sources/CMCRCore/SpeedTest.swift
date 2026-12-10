import Foundation

// Speed of the connection between this Mac and an iMac (Komputery › Prędkość, `cmcrctl speedtest`).
//
// Measured through the same SSH connection (ControlMaster) that sending and collecting files use, so the numbers are
// what those operations get. Nothing is installed or saved on the iMac: the script answers a few pings, sends N random
// bytes (`head -c N /dev/urandom`) and counts N bytes sent from here (`wc -c`). Random data, so a `Compression=yes` in
// the user's ssh options cannot inflate the result. Times are taken here, as the bytes arrive:
//   - z iMaca (download): from the „down N” line to the last of its N bytes;
//   - do iMaca (upload): from the „up N” line to the iMac's „got N”, minus one round trip (the „got” line's way back
//     and the first byte's way there);
//   - opóźnienie: median of the ping-pong round trips over the session.

/// One measurement of an iMac's connection with this Mac. Kept apart from the status info (`HostStatus.speed`), so the
/// 2-minute status refresh does not lose it, and saved with the last-known state (status-cache.json).
public struct SpeedSample: Codable, Equatable, Sendable {
    /// iMac → this Mac, in Mb/s (10^6 bits per second).
    public var downMbps: Double?
    /// This Mac → iMac, in Mb/s.
    public var upMbps: Double?
    /// Median round trip in ms.
    public var rttMs: Double?
    public var rttMaxMs: Double?
    /// Sample size per direction.
    public var bytes: Int
    /// When the numbers were measured (of a failure without earlier numbers: when it was tried).
    public var measuredAt: Date
    /// A „Test prędkości” started by the teacher (bigger sample), not the automatic one.
    public var manual: Bool
    /// The iMac's link as it reported it, e.g. „Wi-Fi 5 GHz, 866 Mb/s” or „Ethernet, 1000 Mb/s”.
    public var link: String?
    /// Why the last attempt failed; the numbers (if any) are then from the attempt before.
    public var error: String?
    public var failedAt: Date?

    public init(downMbps: Double? = nil, upMbps: Double? = nil, rttMs: Double? = nil, rttMaxMs: Double? = nil,
                bytes: Int, measuredAt: Date, manual: Bool, link: String? = nil, error: String? = nil,
                failedAt: Date? = nil) {
        self.downMbps = downMbps
        self.upMbps = upMbps
        self.rttMs = rttMs
        self.rttMaxMs = rttMaxMs
        self.bytes = bytes
        self.measuredAt = measuredAt
        self.manual = manual
        self.link = link
        self.error = error
        self.failedAt = failedAt
    }

    /// A failed attempt: the numbers of `previous` stay (with their time), the reason is added.
    public static func failure(_ message: String, previous: SpeedSample?, at date: Date, manual: Bool,
                               bytes: Int) -> SpeedSample {
        if var kept = previous, kept.hasNumbers {
            kept.error = message
            kept.failedAt = date
            return kept
        }
        return SpeedSample(bytes: bytes, measuredAt: date, manual: manual, error: message, failedAt: date)
    }

    public var hasNumbers: Bool { downMbps != nil && upMbps != nil }
    /// The slower direction.
    public var slowestMbps: Double? {
        guard let d = downMbps, let u = upMbps else { return nil }
        return min(d, u)
    }
    /// Below `SpeedTestPolicy.slowMbps` in either direction (orange in the table).
    public var isSlow: Bool { slowestMbps.map { $0 < SpeedTestPolicy.slowMbps } ?? false }
    /// The last attempt, successful or not.
    public var lastAttempt: Date { max(measuredAt, failedAt ?? .distantPast) }

    /// „↓412 ↑380” (Mb/s), nil without numbers.
    public var shortText: String? {
        guard let d = downMbps, let u = upMbps else { return nil }
        return "↓\(SpeedFormat.mbps(d)) ↑\(SpeedFormat.mbps(u))"
    }

    /// Lines for the tooltip and the details panel.
    public var detailLines: [String] {
        var lines: [String] = []
        if let d = downMbps { lines.append("Z iMaca do tego Maca: \(SpeedFormat.mbps(d)) Mb/s (\(SpeedFormat.megabytes(d)))") }
        if let u = upMbps { lines.append("Z tego Maca do iMaca: \(SpeedFormat.mbps(u)) Mb/s (\(SpeedFormat.megabytes(u)))") }
        if let rtt = rttMs { lines.append("Opóźnienie: \(SpeedFormat.latency(rtt, max: rttMaxMs))") }
        if let link { lines.append("Łącze iMaca: \(link)") }
        if hasNumbers {
            lines.append("Zmierzono: \(SpeedFormat.time(measuredAt)) (\(manual ? "test prędkości" : "automatycznie"), "
                         + "próbka \(SpeedFormat.size(bytes)) w każdą stronę, przez SSH z tym Makiem)")
        }
        if isSlow { lines.append("Wolne połączenie – poniżej \(Int(SpeedTestPolicy.slowMbps)) Mb/s.") }
        if let error {
            lines.append("Ostatni pomiar nieudany (\(SpeedFormat.time(failedAt ?? measuredAt))): \(error)")
        }
        return lines
    }
}

/// Polish number formats of the speed test (decimal comma).
public enum SpeedFormat {
    static func number(_ v: Double, decimals: Int) -> String {
        String(format: "%.\(decimals)f", v).replacingOccurrences(of: ".", with: ",")
    }

    /// „412”, „38”, „4,2”, „0,35”.
    public static func mbps(_ v: Double) -> String {
        v >= 10 ? number(v, decimals: 0) : v >= 1 ? number(v, decimals: 1) : number(v, decimals: 2)
    }

    /// The same speed in megabytes per second: „51,5 MB/s”.
    public static func megabytes(_ mbps: Double) -> String {
        let v = mbps / 8
        return (v >= 100 ? number(v, decimals: 0) : v >= 1 ? number(v, decimals: 1) : number(v, decimals: 2)) + " MB/s"
    }

    /// „2 ms (maks. 5 ms)”, „0,4 ms”.
    public static func latency(_ ms: Double, max: Double? = nil) -> String {
        func one(_ v: Double) -> String { (v >= 10 ? number(v, decimals: 0) : number(v, decimals: 1)) + " ms" }
        guard let max, one(max) != one(ms), max > ms else { return one(ms) }
        return "\(one(ms)) (maks. \(one(max)))"
    }

    /// Sample size: „4 MB”, „512 kB”.
    public static func size(_ bytes: Int) -> String {
        bytes >= 1 << 20 && bytes % (1 << 20) == 0 ? "\(bytes >> 20) MB"
            : bytes >= 1 << 20 ? number(Double(bytes) / 1_048_576, decimals: 1) + " MB" : "\(max(1, bytes >> 10)) kB"
    }

    /// „10:42”, or „3 gru, 10:42” for another day.
    public static func time(_ date: Date, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pl_PL")
        f.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMM, HH:mm"
        return f.string(from: date)
    }

    /// „0,62 s”.
    public static func seconds(_ s: Double) -> String { number(s, decimals: s >= 10 ? 0 : 2) + " s" }
}

/// When the app measures by itself, and the sizes.
public enum SpeedTestPolicy {
    /// The automatic sample per direction.
    public static let autoBytes = 4 << 20
    /// „Test prędkości” (app, `cmcrctl speedtest` without --size).
    public static let manualBytes = 32 << 20
    /// `cmcrctl speedtest --size` in MB.
    public static let sizeRangeMB = 1...512
    /// Automatic measurement of every iMac this often; after a failure again after half of it.
    public static let interval: TimeInterval = 30 * 60
    /// Below this in either direction a connection is shown as slow.
    public static let slowMbps = 20.0
    /// The time limit assumes at least this speed; slower links end with `slowMessage`.
    public static let floorMbps = 2.0

    /// Whether an automatic sample of a Mac is due: it answers, and it has none yet, the last one is older than
    /// `interval`, or the last attempt failed more than half of it ago.
    public static func autoDue(last: SpeedSample?, reachability: Reachability, now: Date,
                               interval: TimeInterval = interval) -> Bool {
        guard reachability == .online else { return false }
        guard let last else { return true }
        if last.error != nil, let failed = last.failedAt {
            return now.timeIntervalSince(failed) >= interval / 2
        }
        return now.timeIntervalSince(last.measuredAt) >= interval
    }

    /// Time limit of one run: connecting and the pings, plus both directions at `floorMbps`.
    public static func timeout(bytes: Int, connectTimeout: Int) -> TimeInterval {
        TimeInterval(connectTimeout) + 20 + Double(bytes) * 2 * 8 / (floorMbps * 1_000_000)
    }

    public static var slowMessage: String {
        "Połączenie wolniejsze niż ok. \(Int(floorMbps)) Mb/s – przekroczono limit czasu pomiaru."
    }
}

extension Scripts {
    /// The iMac's side of the speed test (see the top of SpeedTest.swift). Reads only from stdin, writes only to stdout;
    /// nothing is saved on the iMac. Before the measurement it reports the link of the default route (`link_*=` lines;
    /// for Wi-Fi the rate and channel from system_profiler, which hides the network name – not needed here).
    public static func speedTest(bytes: Int, pings: Int = SpeedTest.pings) -> RemoteScript {
        RemoteScript(#"""
        export LC_ALL=C
        N=\#(max(1, bytes)); P=\#(max(1, pings))
        IF="$(route -n get default 2>/dev/null | awk '/interface:/ { print $2; exit }')"
        if [ -n "$IF" ]; then
          PORT="$(networksetup -listallhardwareports 2>/dev/null | awk -v d="$IF" '/^Hardware Port:/ { sub(/^Hardware Port: */, ""); p = $0 } /^Device:/ && $2 == d { print p; exit }')"
          echo "link_if=$IF"
          echo "link_port=$PORT"
          echo "link_media=$(ifconfig "$IF" 2>/dev/null | awk '/media:/ { sub(/^[ \t]*media: */, ""); print; exit }')"
          case "$PORT" in
            Wi-Fi|AirPort)
              system_profiler -timeout 8 -detailLevel basic SPAirPortDataType 2>/dev/null | awk '
                /Current Network Information:/ { c = 1 }
                c && /Transmit Rate:/ && r == "" { sub(/.*Transmit Rate: */, ""); r = $0 }
                c && /Channel:/ && ch == "" { sub(/.*Channel: */, ""); ch = $0 }
                END { print "link_rate=" r; print "link_channel=" ch }' ;;
          esac
        fi
        echo "CMCR-SPEED 1"
        i=0
        while [ "$i" -lt "$P" ]; do
          IFS= read -r L || exit 3
          echo "pong $L"
          i=$((i + 1))
        done
        echo "down $N"
        head -c "$N" /dev/urandom || exit 4
        echo "up $N"
        GOT="$(head -c "$N" | wc -c | tr -d ' ')"
        echo "got ${GOT:-0}"
        """#)
    }
}

/// Splits the iMac's output into lines and the binary payload that follows „down N” (they may share a chunk).
struct SpeedStreamParser {
    enum Event: Equatable {
        case ready(Int)
        case pong(Int)
        case down(Int)
        /// The last byte of the payload arrived (its count).
        case downDone(Int)
        case up(Int)
        case got(Int)
        case link(String, String)
        case other(String)
    }

    private var line = Data()
    private var payloadLeft = 0
    private var payloadTotal = 0
    /// Payload bytes received so far (while it lasts).
    private(set) var payloadReceived = 0
    var inPayload: Bool { payloadLeft > 0 }

    mutating func feed(_ chunk: Data) -> [Event] {
        var events: [Event] = []
        var rest = chunk[...]
        while !rest.isEmpty {
            if payloadLeft > 0 {
                let n = min(payloadLeft, rest.count)
                payloadLeft -= n
                payloadReceived += n
                rest = rest.dropFirst(n)
                if payloadLeft == 0 { events.append(.downDone(payloadTotal)) }
                continue
            }
            guard let nl = rest.firstIndex(of: 0x0A) else {
                line.append(contentsOf: rest)
                // A line never gets this long: protection against a stream that is not this protocol.
                if line.count > 4096 { line.removeAll() }
                break
            }
            line.append(contentsOf: rest[rest.startIndex..<nl])
            rest = rest[rest.index(after: nl)...]
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            let event = Self.event(text)
            events.append(event)
            if case .down(let n) = event, n > 0 {
                payloadLeft = n
                payloadTotal = n
                payloadReceived = 0
            }
        }
        return events
    }

    static func event(_ text: String) -> Event {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2, let n = Int(parts[1]) {
            switch parts[0] {
            case "CMCR-SPEED": return .ready(n)
            case "pong": return .pong(n)
            case "down": return .down(n)
            case "up": return .up(n)
            case "got": return .got(n)
            default: break
            }
        }
        if text.hasPrefix("link_"), let eq = text.firstIndex(of: "=") {
            return .link(String(text[text.index(text.startIndex, offsetBy: 5)..<eq]), String(text[text.index(after: eq)...]))
        }
        return .other(text)
    }
}

/// The local side of one run as a state machine: it is fed the iMac's output with the time it arrived and says what to
/// send. Pure (no clock, no I/O), so the measurement arithmetic is tested with made-up times.
struct SpeedSession {
    enum Action: Equatable {
        case send(Data)
        /// Send that many bytes, then end the input.
        case upload(Int)
    }

    struct Measurement: Equatable {
        var downMbps: Double
        var upMbps: Double
        var rttMs: Double
        var rttMaxMs: Double
        var downSeconds: Double
        var upSeconds: Double
        var link: [String: String]
    }

    let bytes: Int
    let pings: Int
    private var parser = SpeedStreamParser()
    private var pingSent: [Int: Double] = [:]
    private(set) var rtts: [Double] = []
    private var downStart: Double?
    private var downEnd: Double?
    private var upStart: Double?
    private var upEnd: Double?
    private var got: Int?
    private(set) var link: [String: String] = [:]
    private(set) var failure: String?
    /// Shortest time a direction is taken to have lasted (timer resolution, one chunk).
    static let minimumSeconds = 0.001

    init(bytes: Int, pings: Int) {
        self.bytes = bytes
        self.pings = max(1, pings)
    }

    var downloading: Bool { parser.inPayload }
    var downloaded: Int { parser.payloadReceived }

    mutating func feed(_ chunk: Data, at t: Double) -> [Action] {
        var actions: [Action] = []
        for event in parser.feed(chunk) where failure == nil {
            switch event {
            case .ready(let version):
                guard version == 1 else {
                    failure = "Nieobsługiwana wersja pomiaru na iMacu (\(version))."
                    continue
                }
                pingSent[1] = t
                actions.append(.send(Data("1\n".utf8)))
            case .pong(let k):
                guard k == rtts.count + 1, let sent = pingSent[k] else {
                    failure = "Nieoczekiwana odpowiedź iMaca podczas pomiaru opóźnienia."
                    continue
                }
                rtts.append((t - sent) * 1000)
                if k < pings {
                    pingSent[k + 1] = t
                    actions.append(.send(Data("\(k + 1)\n".utf8)))
                }
            case .down(let n):
                guard n == bytes, rtts.count == pings else {
                    failure = "Nieoczekiwana odpowiedź iMaca podczas pomiaru (down \(n))."
                    continue
                }
                downStart = t
            case .downDone:
                downEnd = t
            case .up(let n):
                guard n == bytes, downEnd != nil else {
                    failure = "Nieoczekiwana odpowiedź iMaca podczas pomiaru (up \(n))."
                    continue
                }
                upStart = t
                actions.append(.upload(n))
            case .got(let m):
                got = m
                upEnd = t
            case .link(let k, let v):
                link[k] = v
            case .other:
                break
            }
        }
        return actions
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// The result once the script ended: the numbers, or why there are none.
    func measurement() -> Result<Measurement, SpeedTestError> {
        if let failure { return .failure(SpeedTestError(failure)) }
        guard rtts.count == pings, let rtt = Self.median(rtts) else {
            return .failure(SpeedTestError("Pomiar przerwany – iMac nie odpowiedział na pomiar opóźnienia."))
        }
        guard let downStart, let downEnd else {
            if downStart != nil {
                return .failure(SpeedTestError("Pomiar przerwany – z iMaca dotarło \(downloaded) z \(bytes) bajtów."))
            }
            return .failure(SpeedTestError("Pomiar przerwany – iMac nie wysłał danych."))
        }
        guard let upStart, let upEnd, let got else {
            return .failure(SpeedTestError("Pomiar przerwany – iMac nie potwierdził odebrania danych."))
        }
        guard got == bytes else {
            return .failure(SpeedTestError("Pomiar przerwany – iMac odebrał \(got) z \(bytes) bajtów."))
        }
        let down = max(downEnd - downStart, Self.minimumSeconds)
        let up = max(upEnd - upStart - rtt / 1000, Self.minimumSeconds)
        let bits = Double(bytes) * 8
        return .success(Measurement(downMbps: bits / down / 1_000_000, upMbps: bits / up / 1_000_000, rttMs: rtt,
                                    rttMaxMs: rtts.max() ?? rtt, downSeconds: down, upSeconds: up, link: link))
    }
}

public struct SpeedTestError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// What one run gives: a sample, or why there is none, plus the ssh result (for the job and the reachability).
public struct SpeedTestOutcome: Sendable {
    public var sample: SpeedSample?
    public var error: String?
    /// The ssh result, without the measured data.
    public var result: CommandResult
    /// Lines for a job log or the terminal (the measured times).
    public var details: [String]

    /// The result for a job: success with a sample, otherwise a failure carrying the reason. A connection that failed
    /// or broke off stays as ssh reported it (the job then marks the Mac as off, a login error…); a measurement that
    /// ran and failed (cut off, too slow) becomes the script's failure with its own message.
    public var jobResult: CommandResult {
        guard sample == nil, !result.cancelled else { return result }
        var r = result
        guard r.started, r.exitCode != 255 || r.timedOut else { return r }
        r.exitCode = 1
        r.timedOut = false
        if let error { r.stderr = Data((error + "\n").utf8) }
        return r
    }
}

public enum SpeedTest {
    /// Ping-pong round trips per run.
    public static let pings = 5

    /// „Wi-Fi 5 GHz, 866 Mb/s”, „Ethernet, 1000 Mb/s”, „Ethernet”; nil without a port.
    public static func linkText(_ kv: [String: String]) -> String? {
        let port = (kv["port"] ?? "").trimmingCharacters(in: .whitespaces)
        let name = port.isEmpty ? (kv["if"] ?? "") : port
        guard !name.isEmpty else { return nil }
        var parts: [String] = []
        if name == "Wi-Fi" || name == "AirPort" {
            var wifi = "Wi-Fi"
            let channel = kv["channel"] ?? ""
            if let band = channel.range(of: #"\((2|5|6)GHz"#, options: .regularExpression) {
                let digit = channel[band].dropFirst().prefix(1)
                wifi += digit == "2" ? " 2,4 GHz" : " \(digit) GHz"
            }
            parts.append(wifi)
            if let rate = kv["rate"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), rate > 0 {
                parts.append("\(rate) Mb/s")
            }
        } else {
            parts.append(name)
            let media = kv["media"] ?? ""
            if let r = media.range(of: #"\(?(\d+)(G?)base"#, options: .regularExpression) {
                let token = media[r].trimmingCharacters(in: CharacterSet(charactersIn: "("))
                let digits = token.prefix { $0.isNumber }
                if let n = Int(digits) {
                    parts.append(token.dropFirst(digits.count).hasPrefix("G") ? "\(n) Gb/s" : "\(n) Mb/s")
                }
            }
        }
        return parts.joined(separator: ", ")
    }

    /// 1 MiB of random bytes, repeated for the upload.
    static func randomBlock(_ size: Int = 1 << 20) -> Data {
        var data = Data(count: size)
        data.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress { arc4random_buf(base, size) }
        }
        return data
    }

    /// Runs the iMac's side through `launch` (ssh, or a local bash in the tests) and answers its output as it arrives.
    static func drive(bytes: Int, pings: Int,
                      launch: (StdinChannel, @escaping @Sendable (OutputChannel, Data) -> Void) async -> CommandResult)
        async -> (CommandResult, SpeedSession) {
        let channel = StdinChannel()
        let session = Locked(SpeedSession(bytes: bytes, pings: pings))
        let block = randomBlock()
        let clock = ContinuousClock()
        let start = clock.now
        let onOutput: @Sendable (OutputChannel, Data) -> Void = { kind, data in
            guard kind == .stdout else { return }
            let elapsed = clock.now - start
            let t = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let actions = session.withValue { $0.feed(data, at: t) }
            for action in actions {
                switch action {
                case .send(let d): channel.send(d)
                case .upload(let n): channel.sendRepeating(block, total: n) { _ in channel.finish() }
                }
            }
        }
        let r = await launch(channel, onOutput)
        return (r, session.withValue { $0 })
    }

    /// Measures one Mac. Not a registered remote job: the script only reads and writes its own streams, so cancelling
    /// (`handle`, or the calling Task) just ends the local ssh, and on the iMac `head`/`wc` end with the session.
    /// Callers keep runs apart with `SpeedGate`.
    public static func run(on host: Machine, password: String?, settings: SSHSettings, bytes: Int,
                           pings: Int = pings, manual: Bool, handle: ProcessHandle? = nil,
                           now: @escaping @Sendable () -> Date = { Date() }) async -> SpeedTestOutcome {
        let timeout = SpeedTestPolicy.timeout(bytes: bytes, connectTimeout: settings.connectTimeout)
        let script = Scripts.speedTest(bytes: bytes, pings: pings)
        let task = Task {
            await drive(bytes: bytes, pings: pings) { channel, onOutput in
                await SSH.run(script, on: host, password: password, settings: settings, timeout: timeout,
                              maxCapture: 256 << 10, stdinChannel: channel, onOutput: onOutput)
            }
        }
        let token = handle?.addCancelAction { task.cancel() }
        if handle != nil && token == nil { task.cancel() }
        let (result, state) = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        var r = result
        if let token { handle?.removeCancelAction(token) }
        // The random bytes are no output anybody reads.
        r.stdout = Data()
        r.truncated = false
        if handle?.isCancelled == true { r.cancelled = true }

        let attempt = now()
        func failed(_ message: String) -> SpeedTestOutcome {
            SpeedTestOutcome(sample: nil, error: message, result: r, details: [])
        }
        if r.cancelled { return failed("Anulowano.") }
        if r.timedOut && r.started { return failed(SpeedTestPolicy.slowMessage) }
        if !r.succeeded {
            // A broken stream explains more than the script's exit code (it ends with 3 or 4 when cut off).
            if r.started, r.exitCode != 255, case .failure(let e) = state.measurement() { return failed(e.message) }
            return failed(SSH.diagnose(r).1)
        }
        switch state.measurement() {
        case .failure(let e):
            return failed(e.message)
        case .success(let m):
            let link = linkText(m.link)
            let sample = SpeedSample(downMbps: m.downMbps, upMbps: m.upMbps, rttMs: m.rttMs, rttMaxMs: m.rttMaxMs,
                                     bytes: bytes, measuredAt: attempt, manual: manual, link: link)
            var details = [
                "Opóźnienie: \(SpeedFormat.latency(m.rttMs, max: m.rttMaxMs))",
                "Z iMaca do tego Maca: \(SpeedFormat.mbps(m.downMbps)) Mb/s, \(SpeedFormat.megabytes(m.downMbps)) "
                    + "(\(SpeedFormat.size(bytes)) w \(SpeedFormat.seconds(m.downSeconds)))",
                "Z tego Maca do iMaca: \(SpeedFormat.mbps(m.upMbps)) Mb/s, \(SpeedFormat.megabytes(m.upMbps)) "
                    + "(\(SpeedFormat.size(bytes)) w \(SpeedFormat.seconds(m.upSeconds)))",
            ]
            if let link { details.append("Łącze iMaca: \(link)") }
            return SpeedTestOutcome(sample: sample, error: nil, result: r, details: details)
        }
    }
}

/// Keeps speed tests apart: one at a time in this process, and – through an advisory lock in the private folder of the
/// shared ssh connections – one at a time between the app and cmcrctl. Two measurements at once would share the network
/// and both be wrong.
public final class SpeedGate: @unchecked Sendable {
    public static let shared = SpeedGate()

    private let lock = NSLock()
    private var held = false
    private let lockFile: @Sendable () -> String?

    public init(lockFile: @escaping @Sendable () -> String? = { SSH.controlDirectory().map { $0 + "/speedtest.lock" } }) {
        self.lockFile = lockFile
    }

    /// A taken gate; `release()` (or dropping it) opens it again.
    public final class Lease: @unchecked Sendable {
        private let gate: SpeedGate
        private var fd: Int32
        private var released = false
        private let lock = NSLock()

        fileprivate init(gate: SpeedGate, fd: Int32) {
            self.gate = gate
            self.fd = fd
        }

        public func release() {
            let first: Bool = lock.withLock {
                defer { released = true }
                return !released
            }
            guard first else { return }
            if fd >= 0 {
                flock(fd, LOCK_UN)
                close(fd)
                fd = -1
            }
            gate.lock.withLock { gate.held = false }
        }

        deinit { release() }
    }

    /// The gate if it is free now, else nil. Without the lock folder only this process is kept in order.
    public func tryAcquire() -> Lease? {
        let mine: Bool = lock.withLock {
            if held { return false }
            held = true
            return true
        }
        guard mine else { return nil }
        guard let path = lockFile() else { return Lease(gate: self, fd: -1) }
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return Lease(gate: self, fd: -1) }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            lock.withLock { held = false }
            return nil
        }
        return Lease(gate: self, fd: fd)
    }

    /// Waits for the gate (`onWait` is called once if it has to); nil when cancelled.
    public func acquire(handle: ProcessHandle? = nil, onWait: (@Sendable () -> Void)? = nil) async -> Lease? {
        var told = false
        while true {
            if handle?.isCancelled == true || Task.isCancelled { return nil }
            if let lease = tryAcquire() { return lease }
            if !told {
                told = true
                onWait?()
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
}
