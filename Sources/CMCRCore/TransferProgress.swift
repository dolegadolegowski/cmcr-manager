import Foundation

/// Progress of one upload to one Mac: packing the archive, sending it, waiting for the Mac to confirm it, done.
/// Produced by `TransferMeter` (at most four times a second) and shown by the app (Zadania, Aktywność, Zajęcia,
/// Przeglądarka plików) and by cmcrctl's status line.
public struct TransferProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// The local archive is being written; `sent` is its size so far, `total` 0 (unknown).
        case packing
        /// The file is being fetched to this Mac, once for every iMac (from the internet, or a model from one iMac);
        /// `total` 0 when the size is not known.
        case downloading
        /// Bytes are being written into the ssh session.
        case sending
        /// Every byte was handed to ssh; the Mac is still receiving the last ones and checking the size.
        case finishing
        /// The Mac has the whole archive.
        case done(elapsed: TimeInterval)
        /// Nothing is on its way any more and the Mac does not have the archive: the upload or the packing failed or
        /// was interrupted. Not shown and not counted (no speed, no time left), so a dropped upload does not stay on
        /// screen as if it were still running (przegląd LAB-11, LAB-12).
        case stopped
    }

    public var phase: Phase
    public var sent: Int64
    public var total: Int64
    /// Over the last few seconds; nil until there is enough data (and after packing).
    public var bytesPerSecond: Double?
    /// Seconds left at the current speed; nil when the speed is unknown or zero.
    public var eta: TimeInterval?

    public init(phase: Phase, sent: Int64, total: Int64, bytesPerSecond: Double? = nil, eta: TimeInterval? = nil) {
        self.phase = phase
        self.sent = sent
        self.total = total
        self.bytesPerSecond = bytesPerSecond
        self.eta = eta
    }

    public static func packing(_ bytes: Int64) -> TransferProgress { TransferProgress(phase: .packing, sent: bytes, total: 0) }

    /// The upload (or packing) ended without the archive reaching the Mac; `last` is what was reported before.
    public static func stopped(after last: TransferProgress?) -> TransferProgress {
        TransferProgress(phase: .stopped, sent: last?.sent ?? 0, total: last?.total ?? 0)
    }

    /// 0…1; 0 while the total is unknown.
    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(sent) / Double(total)))
    }

    /// Whole percent; never 100 before the last byte.
    public var percent: Int {
        let p = Int((fraction * 100).rounded())
        return sent < total && p >= 100 ? 99 : p
    }

    public var isSending: Bool { phase == .sending }
    /// Work on this Mac before anything goes to the iMac: packing, or fetching the file every iMac will get.
    public var isPreparing: Bool { phase == .packing || phase == .downloading }
    /// How much of a bar to fill; nil when there is nothing to measure (packing, an unknown size, finishing).
    public var barFraction: Double? { (isSending || phase == .downloading) && total > 0 ? fraction : nil }
    public var isDone: Bool { if case .done = phase { return true }; return false }
    public var isStopped: Bool { phase == .stopped }
    /// Packing, sending or finishing: something is on its way to the Mac now.
    public var isActive: Bool { !isDone && !isStopped }

    /// One line for a table cell, a tooltip or a status bar:
    /// „45,2 MB z 120 MB · 38% · 11,3 MB/s · ok. 7 s”, „Pakowanie… 1,2 GB”, „Kończenie przesyłania…”.
    public var shortText: String {
        switch phase {
        case .packing:
            return sent > 0 ? "Pakowanie… \(TransferText.bytes(sent))" : "Pakowanie…"
        case .downloading:
            guard sent > 0 else { return "Pobieranie na ten Mac…" }
            var parts = ["Pobieranie na ten Mac: \(TransferText.bytes(sent))"]
            if total > 0 {
                parts[0] += " z \(TransferText.bytes(total))"
                parts.append("\(percent)%")
            }
            if let bytesPerSecond { parts.append(TransferText.rate(bytesPerSecond)) }
            if let eta { parts.append(TransferText.eta(eta)) }
            return parts.joined(separator: " · ")
        case .finishing:
            return TransferText.finishing
        case .done:
            return finishedLine
        case .stopped:
            return TransferText.stopped
        case .sending:
            var parts = ["\(TransferText.bytes(sent)) z \(TransferText.bytes(total))", "\(percent)%"]
            if let bytesPerSecond { parts.append(TransferText.rate(bytesPerSecond)) }
            if let eta { parts.append(TransferText.eta(eta)) }
            return parts.joined(separator: " · ")
        }
    }

    /// „✔ Wysłano 120 MB w 11 s (10,9 MB/s)” – the line a finished upload leaves in the job's output.
    public var finishedLine: String {
        guard case .done(let elapsed) = phase else { return shortText }
        var line = "✔ Wysłano \(TransferText.bytes(total)) w \(TransferText.duration(elapsed))"
        if let bytesPerSecond, bytesPerSecond > 0 { line += " (\(TransferText.rate(bytesPerSecond)))" }
        return line
    }
}

public typealias TransferHandler = @Sendable (TransferProgress) -> Void

/// Polish formatting of sizes, speeds and times, independent of the system locale (decimal comma, base 1000 as
/// Finder shows sizes), so the app, cmcrctl and the tests always print the same text.
public enum TransferText {
    public static let finishing = "Kończenie przesyłania…"
    public static let stopped = "Wysyłanie przerwane"

    /// „950 B”, „950 KB”, „8,4 MB”, „120 MB”, „1,2 GB”.
    public static func bytes(_ n: Int64) -> String {
        let v = Double(max(0, n))
        if v < 1_000 { return "\(Int(v)) B" }
        if v < 1_000_000 {
            let kb = Int((v / 1_000).rounded())
            return kb >= 1_000 ? "1 MB" : "\(kb) KB"
        }
        if v < 1_000_000_000 { return scaled(v / 1_000_000, "MB", next: "GB") }
        return scaled(v / 1_000_000_000, "GB", next: "TB")
    }

    /// One decimal below 100 (without a trailing „,0”), none above.
    private static func scaled(_ x: Double, _ unit: String, next: String) -> String {
        if x >= 99.95 {
            let whole = Int(x.rounded())
            return whole >= 1_000 ? "1 \(next)" : "\(whole) \(unit)"
        }
        let tenths = Int((x * 10).rounded())
        let text = tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10),\(tenths % 10)"
        return "\(text) \(unit)"
    }

    /// „11,3 MB/s”.
    public static func rate(_ bytesPerSecond: Double) -> String {
        bytes(Int64(max(0, bytesPerSecond).rounded())) + "/s"
    }

    /// „7 s”, „1 min 05 s”, „1 h 05 min”.
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s) s" }
        if s < 3_600 { return "\(s / 60) min \(String(format: "%02d", s % 60)) s" }
        return "\(s / 3_600) h \(String(format: "%02d", (s % 3_600) / 60)) min"
    }

    /// „ok. 7 s”.
    public static func eta(_ seconds: TimeInterval) -> String { "ok. " + duration(seconds) }

    /// cmcrctl's status line, cut to `width` columns so it never wraps (a wrapped line breaks the redraw with „\r”).
    /// `entries`: every host that has reported progress (finished ones too, for the totals); `hostCount`: how many
    /// hosts the command runs on. One host: „↑ imac03  45,2 MB z 120 MB (38%) · 11,3 MB/s · ok. 7 s”; several:
    /// „↑ 6 z 12 komputerów · 1,2 GB z 3,6 GB (33%) · 38,4 MB/s · ok. 1 min 05 s” (6 sending now). Host names are
    /// escaped, so a name from hosts.json cannot send escape sequences to the terminal. nil when nothing is running.
    /// A host whose upload stopped (failed, interrupted) is neither running nor counted in the bytes (przegląd LAB-11).
    public static func statusLine(_ entries: [(host: String, progress: TransferProgress)], hostCount: Int,
                                  width: Int) -> String? {
        let active = entries.filter { $0.progress.isActive }
        guard let first = active.first else { return nil }
        var text: String
        if hostCount <= 1 && active.count == 1 {
            let p = first.progress
            text = "↑ " + TerminalText.escape(first.host) + "  "
            if p.phase == .sending {
                var parts = ["\(bytes(p.sent)) z \(bytes(p.total)) (\(p.percent)%)"]
                if let r = p.bytesPerSecond { parts.append(rate(r)) }
                if let e = p.eta { parts.append(eta(e)) }
                text += parts.joined(separator: " · ")
            } else {
                text += p.shortText
            }
        } else if active.allSatisfy({ $0.progress.phase == .downloading }) {
            // One download serves them all.
            text = "↓ " + first.progress.shortText
        } else {
            let hosts = max(hostCount, entries.count)
            let t = TransferTotals(entries.map(\.progress), hosts: hosts)
            text = "↑ \(active.count) z \(Polish.ofComputers(hosts))"
            if t.total > 0 { text += " · \(bytes(t.sent)) z \(bytes(t.total)) (\(t.percent)%)" }
            if let r = t.bytesPerSecond { text += " · " + rate(r) }
            if let e = t.eta { text += " · " + eta(e) }
        }
        return truncate(text, to: width)
    }

    /// At most `width` characters, „…” at the end when cut.
    public static func truncate(_ text: String, to width: Int) -> String {
        let w = max(1, width - 1)       // the last column stays free: some terminals wrap on it
        guard text.count > w else { return text }
        return String(text.prefix(max(0, w - 1))) + "…"
    }
}

/// Totals over the uploads of one batch: what the Zadania header, the Aktywność popover and cmcrctl show.
public struct TransferTotals: Sendable, Equatable {
    public var sent: Int64
    public var total: Int64
    /// Sum of the speeds of the hosts sending now; nil when none has a speed yet.
    public var bytesPerSecond: Double?
    public var eta: TimeInterval?
    /// Hosts sending (or packing, or finishing) now.
    public var active: Int
    /// Hosts that have their archive.
    public var done: Int

    /// `entries`: the transfers seen so far (nil: a host that has not started); `hosts`: how many hosts take part.
    /// A host that has not started counts with the average archive size of the others – the same archive for every
    /// host in most batches, so the total is „archive size × computers” from the start. A host whose upload stopped
    /// (failed, interrupted) no longer takes part: neither its bytes nor its last speed count (przegląd LAB-11).
    public init(_ entries: [TransferProgress?], hosts: Int) {
        let stopped = entries.filter { $0?.isStopped == true }.count
        let live = entries.compactMap { $0 }.filter { !$0.isStopped }
        let known = live.filter { $0.total > 0 && !$0.isPreparing }
        let packing = live.filter(\.isPreparing)
        sent = known.reduce(0) { $0 + ($1.isDone ? $1.total : min($1.sent, $1.total)) }
        let knownTotal = known.reduce(Int64(0)) { $0 + $1.total }
        let missing = max(0, hosts - stopped - known.count)
        total = knownTotal + (known.isEmpty ? 0 : knownTotal / Int64(known.count) * Int64(missing))
        let speeds = known.filter(\.isSending).compactMap(\.bytesPerSecond)
        bytesPerSecond = speeds.isEmpty ? nil : speeds.reduce(0, +)
        if let r = bytesPerSecond, r > 0, total > sent {
            eta = (Double(total - sent) / r).rounded(.up)
        } else {
            eta = nil
        }
        active = known.filter { !$0.isDone }.count + packing.count
        done = known.filter(\.isDone).count
    }

    public var fraction: Double { total > 0 ? min(1, Double(sent) / Double(total)) : 0 }
    public var percent: Int {
        let p = Int((fraction * 100).rounded())
        return sent < total && p >= 100 ? 99 : p
    }

    /// „Wysłano 1,2 GB z 3,6 GB (33%) · łącznie 38,4 MB/s · ok. 1 min 05 s”.
    public var summary: String {
        var text = "Wysłano \(TransferText.bytes(sent)) z \(TransferText.bytes(total)) (\(percent)%)"
        if let r = bytesPerSecond { text += " · łącznie \(TransferText.rate(r))" }
        if let e = eta { text += " · \(TransferText.eta(e))" }
        return text
    }
}

/// Passes one upload's progress on (`Operations.send`) and ends it with `.stopped`, once: when the operation is
/// interrupted (a cancel action – ssh and its shared connection can take a second more to let go) or the upload
/// failed. After that nothing but `.done` goes through (the Mac confirmed the archive just as the stop came), so a
/// last „11,3 MB/s” written meanwhile cannot bring the upload back on screen (przegląd LAB-11, LAB-12).
final class UploadProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let forward: TransferHandler?
    private var last: TransferProgress?
    private var stopped = false

    init(_ forward: TransferHandler?) { self.forward = forward }

    /// The newest progress passed on.
    var latest: TransferProgress? { lock.withLock { last } }

    func report(_ p: TransferProgress) {
        // Forwarded under the lock: a report and the stop never overtake each other on their way to the handler.
        lock.withLock {
            if stopped && !p.isDone { return }
            last = p
            forward?(p)
        }
    }

    func stop() {
        lock.withLock {
            guard !stopped, last?.isDone != true else { return }
            stopped = true
            forward?(.stopped(after: last))
        }
    }
}

/// Turns a growing byte count into `TransferProgress` snapshots: speed over a sliding window, time left, and at most
/// one snapshot per `interval` (the last byte is always reported). Thread-safe; `record` is called by the thread
/// that feeds ssh.
public final class TransferMeter: @unchecked Sendable {
    public typealias Clock = @Sendable () -> TimeInterval

    public let total: Int64
    private let interval: TimeInterval
    private let window: TimeInterval
    private let clock: Clock
    private let lock = NSLock()
    private var samples: [(t: TimeInterval, bytes: Int64)] = []
    private var start: TimeInterval?
    private var lastEmit: TimeInterval?
    private var sent: Int64 = 0
    private var reachedTotal = false

    public static let monotonic: Clock = { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    public init(total: Int64, interval: TimeInterval = 0.25, window: TimeInterval = 3, clock: @escaping Clock = TransferMeter.monotonic) {
        self.total = total
        self.interval = interval
        self.window = window
        self.clock = clock
    }

    /// `sent`: bytes written so far (cumulative). Returns a snapshot when one is due.
    public func record(sent newValue: Int64) -> TransferProgress? {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        if start == nil {
            start = now
            samples = [(now, 0)]
        }
        sent = max(sent, newValue)
        samples.append((now, sent))
        while samples.count > 2, let first = samples.first, now - first.t > window, now - samples[1].t >= window {
            samples.removeFirst()
        }
        let atTotal = total > 0 && sent >= total
        if atTotal {
            if reachedTotal { return nil }
            reachedTotal = true
        } else if let lastEmit, now - lastEmit < interval {
            return nil
        }
        lastEmit = now
        return snapshot(now: now)
    }

    private func snapshot(now: TimeInterval) -> TransferProgress {
        var speed: Double?
        if let first = samples.first, now - first.t >= 0.5 {
            speed = Double(sent - first.bytes) / (now - first.t)
        }
        var eta: TimeInterval?
        if let s = speed, s > 0, total > sent { eta = (Double(total - sent) / s).rounded(.up) }
        let phase: TransferProgress.Phase = total > 0 && sent >= total ? .finishing : .sending
        return TransferProgress(phase: phase, sent: sent, total: total, bytesPerSecond: speed, eta: phase == .sending ? eta : nil)
    }

    /// The current state, whether or not a snapshot is due.
    public func current() -> TransferProgress {
        lock.withLock { snapshot(now: clock()) }
    }

    /// Back to zero: a retry reopens the archive and sends it again.
    public func restart() {
        lock.withLock {
            samples = []
            start = nil
            lastEmit = nil
            sent = 0
            reachedTotal = false
        }
    }

    /// The final snapshot with the average speed of the whole transfer.
    public func finish() -> TransferProgress {
        lock.withLock {
            let elapsed = start.map { max(0, clock() - $0) } ?? 0
            let average = elapsed > 0 ? Double(total) / elapsed : nil
            return TransferProgress(phase: .done(elapsed: elapsed), sent: total, total: total, bytesPerSecond: average)
        }
    }
}
