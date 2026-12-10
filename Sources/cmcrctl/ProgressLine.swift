import CMCRCore
import Foundation

/// The live line at the bottom of the terminal while files go to the iMacs (push, install, lesson start with materials,
/// screen-agent install): „↑ imac03  45,2 MB z 120 MB (38%) · 11,3 MB/s · ok. 7 s” or, for several Macs, the total.
///
/// Only when stderr is a terminal, TERM is not „dumb” and `--no-progress` was not given: pipes, files and scripts get
/// nothing of it – just the „✔ Wysłano … w … (… MB/s)” line every Mac prints anyway. The line is redrawn four times a
/// second with „\r” + erase-line and cut to the terminal's width (a wrapped line would break the redraw); every other
/// output first erases it (`Console.write` → `around`), and the next tick draws it again below that output.
final class StatusLine: @unchecked Sendable {
    static let shared = StatusLine()

    let enabled: Bool
    private let lock = NSLock()
    private var entries: [Int: (host: String, progress: TransferProgress)] = [:]
    private var hostCount = 1
    private var shown = false
    private var timer: DispatchSourceTimer?
    private var exitHookInstalled = false

    init(arguments: [String] = CommandLine.arguments, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let options = arguments.dropFirst().prefix { $0 != "--" }
        enabled = isatty(STDERR_FILENO) != 0 && !options.contains("--no-progress") && environment["TERM"] != "dumb"
    }

    /// A run over `hosts` Macs starts (runHosts): the totals count all of them.
    func begin(hosts: Int) {
        guard enabled else { return }
        lock.withLock {
            entries = [:]
            hostCount = max(1, hosts)
        }
    }

    /// The run is over: the line goes away and stays away.
    func end() {
        guard enabled else { return }
        lock.withLock {
            timer?.cancel()
            timer = nil
            entries = [:]
            eraseLocked()
        }
    }

    /// Where a host's `onProgress` goes (`HostIO.transfer`).
    func handler(index: Int, host: String) -> TransferHandler {
        guard enabled else { return { _ in } }
        return { [self] p in update(index: index, host: host, p) }
    }

    func update(index: Int, host: String, _ p: TransferProgress) {
        lock.withLock {
            entries[index] = (host, p)
            startTimerLocked()
        }
    }

    /// A host's work ended (runHosts). Unless its archive arrived, it no longer takes part: an upload left half-way
    /// (or a host that never started one) is neither shown as running – with its last speed and time left – nor
    /// counted in the bytes for the rest of the run (przegląd LAB-11).
    func finish(index: Int, host: String) {
        guard enabled else { return }
        lock.withLock {
            if let entry = entries[index], entry.progress.isDone { return }
            entries[index] = (host, .stopped(after: entries[index]?.progress))
        }
    }

    /// Runs `body` (a write of other output) with the line erased, so the two never share a line.
    func around(_ body: () -> Void) {
        guard enabled else { return body() }
        lock.lock()
        defer { lock.unlock() }
        eraseLocked()
        body()
    }

    private func startTimerLocked() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now(), repeating: .milliseconds(250))
        t.setEventHandler { [weak self] in self?.redraw() }
        timer = t
        t.resume()
        if !exitHookInstalled {
            exitHookInstalled = true
            atexit { StatusLine.shared.atExit() }
        }
    }

    /// At exit (also from inside `around`, when the reader of stdout went away): never waits for the lock.
    private func atExit() {
        if lock.try() {
            timer?.cancel()
            eraseLocked()
            lock.unlock()
        } else {
            raw("\r\u{1B}[K")
        }
    }

    private func redraw() {
        lock.withLock {
            let ordered = entries.keys.sorted().compactMap { entries[$0] }
            guard let text = TransferText.statusLine(ordered, hostCount: hostCount, width: Self.terminalWidth()) else {
                eraseLocked()
                return
            }
            raw("\r\u{1B}[K" + text)
            shown = true
        }
    }

    private func eraseLocked() {
        guard shown else { return }
        raw("\r\u{1B}[K")
        shown = false
    }

    private func raw(_ s: String) {
        let data = Array(s.utf8)
        var offset = 0
        while offset < data.count {
            let n = data[offset...].withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress, $0.count) }
            if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { return }
        }
    }

    static func terminalWidth() -> Int {
        var ws = winsize()
        if ioctl(STDERR_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0 { return Int(ws.ws_col) }
        return 80
    }
}
