import Foundation

/// Receives the progress of one Mac's collection (from any thread).
public typealias CollectProgressHandler = @Sendable (CollectProgress) -> Void

/// Progress of collecting one Mac: shown in Zadania and in the lesson table, printed by `cmcrctl` on a terminal.
public struct CollectProgress: Equatable, Sendable {
    public enum Phase: String, Sendable {
        case packing, downloading, unpacking, cleaning
    }

    public var phase: Phase
    /// Bytes received so far (as they travel – compressed with `compressed`).
    public var bytes: Int64
    public var bytesPerSecond: Double?
    public var compressed: Bool
    /// Cleaning: files checked so far and all files to check.
    public var done: Int
    public var total: Int

    public init(phase: Phase, bytes: Int64 = 0, bytesPerSecond: Double? = nil, compressed: Bool = false,
                done: Int = 0, total: Int = 0) {
        self.phase = phase
        self.bytes = bytes
        self.bytesPerSecond = bytesPerSecond
        self.compressed = compressed
        self.done = done
        self.total = total
    }

    /// 0…1 when the end is known (cleaning), otherwise nil (the size of a packed folder is not known in advance).
    public var fraction: Double? {
        guard phase == .cleaning, total > 0 else { return nil }
        return min(1, Double(done) / Double(total))
    }

    /// „Pobieranie: 340 MB (skompresowane) · 11,3 MB/s”, „Czyszczenie u ucznia: 1 200 z 20 412 plików”…
    public var label: String {
        switch phase {
        case .packing:
            return "Pakowanie na komputerze ucznia…"
        case .downloading:
            var s = "Pobieranie: \(Self.size(bytes))"
            if compressed { s += " (skompresowane)" }
            if let bytesPerSecond, bytesPerSecond > 0 { s += " · \(Self.speed(bytesPerSecond))" }
            return s
        case .unpacking:
            return "Rozpakowywanie…"
        case .cleaning:
            return "Czyszczenie u ucznia: \(Self.number(done)) z \(Self.number(total)) \(Polish.plural(total, "pliku", "plików", "plików"))"
        }
    }

    /// Decimal units with a Polish comma, as Finder shows sizes: 800 B, 12 KB, 3,4 MB, 1,2 GB.
    public static func size(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes))
        var unit = 0
        while value >= 1000 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        if unit == 0 { return "\(Int(value)) B" }
        // 9,96 MB would print as „10,0” with one decimal: such values get none, like 10 MB and up.
        if value < 9.95 { return String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",") + " " + units[unit] }
        return "\(Int(value.rounded())) \(units[unit])"
    }

    public static func speed(_ bytesPerSecond: Double) -> String {
        size(Int64(bytesPerSecond.rounded())) + "/s"
    }

    /// „1 min 52 s”, „4 s”, „1 h 3 min”.
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) s" }
        return "\(s / 3600) h \(s % 3600 / 60) min"
    }

    /// Thousands separated by a space: 20 412.
    public static func number(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(" ") }
            out.append(c)
        }
        return (n < 0 ? "-" : "") + out
    }
}

/// Transfer speed as a moving average over the last few seconds (a single slow second does not make the whole
/// estimate jump). A smaller byte count than before – ssh started the transfer again – starts over.
public struct TransferRateMeter: Sendable {
    public var window: TimeInterval
    private var samples: [(time: TimeInterval, bytes: Int64)] = []

    public init(window: TimeInterval = 5) { self.window = window }

    public mutating func add(_ bytes: Int64, at time: TimeInterval) {
        if let last = samples.last, bytes < last.bytes { samples.removeAll() }
        samples.append((time, bytes))
        while let first = samples.first, time - first.time > window, samples.count > 2 { samples.removeFirst() }
    }

    /// Bytes per second, or nil until two samples at least half a second apart exist.
    public var bytesPerSecond: Double? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= 0.5 else { return nil }
        return Double(last.bytes - first.bytes) / (last.time - first.time)
    }
}

/// Passes progress on at most every `interval` seconds (a phase change and the first report always), so many Macs
/// reporting at once do not flood the main thread.
public final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let interval: TimeInterval
    private let forward: @Sendable (CollectProgress) -> Void
    private var lastSent: TimeInterval = -.infinity
    private var lastPhase: CollectProgress.Phase?

    public init(interval: TimeInterval = 0.5, _ forward: @escaping @Sendable (CollectProgress) -> Void) {
        self.interval = interval
        self.forward = forward
    }

    public func callAsFunction(_ p: CollectProgress) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let send = p.phase != lastPhase || now - lastSent >= interval
        if send { lastSent = now; lastPhase = p.phase }
        lock.unlock()
        if send { forward(p) }
    }
}

/// Takes the `CMCR-PROGRESS <done> <total>` lines the cleanup script prints on stdout out of the output (they are
/// not part of the log) and reports them. Other output passes through unchanged; a partial line waits for its end.
public final class ProgressLineFilter: @unchecked Sendable {
    public static let marker = "CMCR-PROGRESS "

    private let lock = NSLock()
    private var pending = Data()
    private let next: Operations.Output?
    private let report: @Sendable (Int, Int) -> Void

    public init(next: Operations.Output?, report: @escaping @Sendable (Int, Int) -> Void) {
        self.next = next
        self.report = report
    }

    public var output: Operations.Output {
        { [self] channel, data in
            guard channel == .stdout else { next?(channel, data); return }
            lock.lock()
            pending.append(data)
            var pass = Data()
            var found: [(Int, Int)] = []
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex...nl]
                pending.removeSubrange(pending.startIndex...nl)
                if let p = Self.parse(line) { found.append(p) } else { pass.append(line) }
            }
            // A partial line that cannot be a marker goes on at once (prompts, progress of other tools).
            let m = Data(Self.marker.utf8)
            if !pending.isEmpty && !m.starts(with: pending.prefix(m.count)) {
                pass.append(pending)
                pending.removeAll()
            }
            lock.unlock()
            if !pass.isEmpty { next?(.stdout, pass) }
            for (done, total) in found { report(done, total) }
        }
    }

    /// Whatever is still waiting (the last line had no newline).
    public func flush() {
        lock.lock()
        let rest = pending
        pending.removeAll()
        lock.unlock()
        guard !rest.isEmpty else { return }
        if let (done, total) = Self.parse(rest) { report(done, total) } else { next?(.stdout, rest) }
    }

    static func parse<D: DataProtocol>(_ line: D) -> (Int, Int)? {
        let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(marker.trimmingCharacters(in: .whitespaces)) else { return nil }
        let parts = text.split(separator: " ")
        guard parts.count == 3, let done = Int(parts[1]), let total = Int(parts[2]) else { return nil }
        return (done, total)
    }

    /// The text without marker lines (for results that are kept).
    public static func strip(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8), text.contains(marker) else { return data }
        let kept = text.components(separatedBy: "\n").filter { !$0.hasPrefix(marker) }
        return Data(kept.joined(separator: "\n").utf8)
    }
}
