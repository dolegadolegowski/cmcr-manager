import CryptoKit
import Foundation

// „Pobierz raz, roześlij wszystkim”: a file every iMac needs is fetched to this Mac once and sent on over the school
// network, instead of each iMac downloading it from the internet. Here: the installer from an address
// (OnceInstaller) and what it shares with sending an LM Studio model (LMStudioShare.swift) – the private temporary
// folder, the free-space check, the watcher of a growing file and the estimate shown before the start.

/// Why a step on this Mac failed.
public struct ShareError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
    /// The result of an iMac's job: the reason goes to its output like the reasons of the remote scripts.
    func result(_ onOutput: Operations.Output?) -> CommandResult {
        let line = "✘ \(message)"
        onOutput?(.stderr, Data((line + "\n").utf8))
        return .failure(line, code: 1)
    }

    static let interrupted = ShareError("Przerwano pobieranie na ten Mac. Na komputery nic nie wysłano.")
}

/// A temporary folder only this account can open (0700), one per transfer. Its name carries the process id, so the
/// gigabytes left behind by an app that crashed are recognised and removed before the next transfer.
public enum PrivateTemp {
    static let prefix = "cmcr-share-"
    private static let live = Locked<Set<URL>>([])

    public static func make(in base: URL = FileManager.default.temporaryDirectory) throws -> URL {
        sweep(base)
        let url = base.appendingPathComponent("\(prefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
        // mkdir refuses a name that exists, a link too.
        guard mkdir(url.path, 0o700) == 0 else {
            throw ShareError("Nie można utworzyć folderu tymczasowego na tym Macu: \(String(cString: strerror(errno))).")
        }
        live.withValue { _ = $0.insert(url) }
        return url
    }

    /// Removes every folder this process made and still has: cmcrctl ends at once (a second Ctrl-C).
    public static func discardAll() {
        live.withValue { folders in
            folders.forEach { try? FileManager.default.removeItem(at: $0) }
            folders = []
        }
    }

    /// Removes a temporary file: with its whole folder when `make` created that folder.
    public static func discard(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        guard owner(folder.lastPathComponent) != nil else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.removeItem(at: folder)
        live.withValue { $0 = $0.filter { $0.lastPathComponent != folder.lastPathComponent } }
    }

    static func owner(_ name: String) -> pid_t? {
        guard name.hasPrefix(prefix) else { return nil }
        return name.dropFirst(prefix.count).split(separator: "-").first.flatMap { pid_t($0) }
    }

    /// Removes the folders of processes that no longer run.
    static func sweep(_ base: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? [] {
            guard let pid = owner(name), pid != getpid(), kill(pid, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
        }
    }
}

/// Free space on this Mac.
enum LocalSpace {
    /// What stays free on this Mac besides the files of the transfer.
    static let reserve: Int64 = 5_000_000_000

    static func free(at url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfFileSystem(forPath: url.path))?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    /// nil when `need` bytes fit and the reserve stays (or the free space cannot be read).
    static func problem(need: Int64, free: Int64?) -> ShareError? {
        guard let free, free < need + reserve else { return nil }
        return ShareError("Za mało miejsca na tym Macu: wolne \(TransferText.bytes(free)), potrzeba ok. "
                          + "\(TransferText.bytes(need)) i \(TransferText.bytes(reserve)) zapasu. Nic nie pobrano.")
    }
}

/// Reports a growing file as `TransferProgress.downloading` and ends the download that stands still, takes too long or
/// fills this Mac's disk. Time is measured by a clock that stops while the Mac sleeps.
enum DownloadWatch {
    struct Limits: Sendable {
        var stall: TimeInterval = TimeInterval(LongInstallLimits.url.stallSeconds)
        var total: TimeInterval = TimeInterval(LongInstallLimits.url.maxSeconds)
        var interval: TimeInterval = 0.5
    }

    /// Runs `body` with a handle of its own, cancelled with `handle` or by a limit; then the reason is returned.
    static func run(_ file: URL, total: Int64, limits: Limits?, handle: ProcessHandle?, onProgress: TransferHandler?,
                    stallHint: String = "Sprawdź internet na tym Macu", _ body: (ProcessHandle) async -> CommandResult) async -> (CommandResult, ShareError?) {
        let inner = ProcessHandle()
        let token = handle?.addCancelAction {
            inner.cancel()
            await inner.cancellationFinished()
        }
        if handle != nil, token == nil { return (.cancelledResult, nil) }
        defer { if let token { handle?.removeCancelAction(token) } }
        let reason = Locked<ShareError?>(nil)
        onProgress?(TransferProgress(phase: .downloading, sent: 0, total: total))
        let watcher = Task.detached(priority: .utility) {
            let interval = limits?.interval ?? 0.5
            let meter = TransferMeter(total: total, interval: 0)
            let start = TransferMeter.monotonic()
            var size: Int64 = 0, changed = start
            while true {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { return }
                let now = TransferMeter.monotonic(), current = Payload.size(of: file)
                if current != size {
                    size = current
                    changed = now
                }
                if var p = meter.record(sent: current) {
                    p.phase = .downloading
                    onProgress?(p)
                }
                guard let limits else { continue }
                var why: ShareError?
                if now - changed >= limits.stall {
                    why = ShareError("Pobieranie stoi od \(TransferText.duration(limits.stall)) – przerwano. \(stallHint) "
                                     + "i spróbuj ponownie. Na komputery nic nie wysłano.")
                } else if now - start >= limits.total {
                    why = ShareError("Pobieranie trwa ponad \(TransferText.duration(limits.total)) – przerwano. "
                                     + "Na komputery nic nie wysłano.")
                } else if let free = LocalSpace.free(at: file.deletingLastPathComponent()), free < LocalSpace.reserve {
                    why = ShareError("Na tym Macu kończy się miejsce (wolne \(TransferText.bytes(free))) – przerwano pobieranie. "
                                     + "Na komputery nic nie wysłano.")
                }
                if let why {
                    reason.withValue { $0 = why }
                    inner.cancel()
                    return
                }
            }
        }
        let r = await body(inner)
        watcher.cancel()
        await watcher.value     // no report after the caller moved on
        return (r, reason.withValue { $0 })
    }
}

/// An installer fetched once: the archive to send, and what was fetched.
public struct OnceFile: Sendable, Equatable {
    /// The tar for `Operations.install`, in a `PrivateTemp` folder: remove it with `PrivateTemp.discard`.
    public let archive: URL
    public let name: String
    public let bytes: Int64
    public let sha256: String
    /// The given checksum was compared.
    public let verified: Bool

    /// „✔ Pobrano raz na ten Mac: Gra.pkg, 1,2 GB” and the checksum.
    public var line: String {
        "✔ Pobrano raz na ten Mac: \(name), \(TransferText.bytes(bytes))\n  SHA-256: \(sha256)"
            + (verified ? " (zgodna z podaną)" : "") + "\n"
    }
}

/// „Pobierz raz na tym Macu i roześlij”: an installer from an https address, for `Operations.install`. The iMacs then
/// treat it like any file sent from this Mac: each one checks the signature and the notarization itself.
public struct OnceInstaller: Sendable, Equatable {
    public let url: String
    public let sha256: String?
    public let name: String

    /// iMacs that get the file at once.
    public static let parallel = SendSlots.limit

    /// Only https: a `file://` address names a file on the iMacs, which has nothing to download.
    public init(_ text: String, sha256: String? = nil) throws {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: raw), parsed.scheme?.lowercased() == "https", !(parsed.host ?? "").isEmpty,
              !raw.contains(where: { $0.isWhitespace }), !raw.unicodeScalars.contains(where: { $0.value < 0x20 }) else {
            throw ShareError("Pobrać raz na ten Mac można tylko z adresu https:// (bez spacji) – przez http:// ktoś w sieci mógłby "
                             + "podmienić instalator, a file:// to plik, który już jest na iMacach.")
        }
        if let sha256 {
            guard let hex = Scripts.normalizedSHA256(sha256) else {
                throw ShareError("Suma SHA-256 to 64 znaki szesnastkowe (0–9, a–f).")
            }
            self.sha256 = hex
        } else {
            self.sha256 = nil
        }
        url = parsed.absoluteString
        name = Self.fileName(url)
    }

    /// The last part of the path, as the iMacs name it when they download themselves; a name that would be hidden (and
    /// so skipped by the installing script), empty or too long becomes „download” – the type is then told by the content.
    static func fileName(_ url: String) -> String {
        let path = url.prefix { $0 != "?" && $0 != "#" }.split(separator: "/", omittingEmptySubsequences: false)
        let last = path.count > 3 ? String(path.last ?? "") : ""
        return last.isEmpty || last.hasPrefix(".") || last.contains(":") || last.utf8.count > 200 ? "download" : last
    }

    /// curl: no ~/.curlrc (it could switch the certificate check off), https only, also after redirects.
    static let curlOptions = ["-q", "-sSL", "--globoff", "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "20"]

    /// The address goes to curl on stdin: it may hold a token, and arguments are visible to every account in `ps`.
    var curlConfig: Data {
        Data("url = \"\(url.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"\n".utf8)
    }

    /// The size the server gives (HEAD), nil when it does not say.
    public func size(curl: String = "/usr/bin/curl", handle: ProcessHandle? = nil) async -> Int64? {
        let r = await ProcessRunner.run(curl, Self.curlOptions + ["-f", "-I", "--max-time", "15", "-K", "-"], stdin: curlConfig,
                                        timeout: 30, handle: handle)
        return r.succeeded ? Self.contentLength(r.stdoutText) : nil
    }

    /// Content-Length of the last response (the ones before it are redirects). A size no installer has (1 PB and more) is
    /// taken as unknown: the server says what it likes, and the estimates multiply it.
    static func contentLength(_ headers: String) -> Int64? {
        var length: Int64?
        for line in headers.split(whereSeparator: \.isNewline) {
            if line.uppercased().hasPrefix("HTTP/") { length = nil }
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].lowercased() == "content-length" else { continue }
            length = Int64(parts[1].trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 && $0 < 1 << 50 ? $0 : nil }
        }
        return length
    }

    /// Downloads, checks the checksum and packs the file for sending. Everything is in one private folder, removed on
    /// any failure. The file and its archive exist together for a moment: twice the size must be free.
    public func fetch(handle: ProcessHandle? = nil, onProgress: TransferHandler? = nil) async -> Result<OnceFile, ShareError> {
        await fetch(curl: "/usr/bin/curl", limits: DownloadWatch.Limits(), base: FileManager.default.temporaryDirectory,
                    handle: handle, onProgress: onProgress)
    }

    func fetch(curl: String, limits: DownloadWatch.Limits, base: URL, handle: ProcessHandle?,
               onProgress: TransferHandler?) async -> Result<OnceFile, ShareError> {
        let folder: URL
        do { folder = try PrivateTemp.make(in: base) } catch { return .failure(ShareError(error.localizedDescription)) }
        let result = await fetch(into: folder, curl: curl, limits: limits, handle: handle, onProgress: onProgress)
        if case .failure(let e) = result {
            PrivateTemp.discard(folder.appendingPathComponent(name))
            onProgress?(.stopped(after: nil))
            return .failure(handle?.isCancelled == true ? .interrupted : e)
        }
        return result
    }

    private func fetch(into folder: URL, curl: String, limits: DownloadWatch.Limits, handle: ProcessHandle?,
                       onProgress: TransferHandler?) async -> Result<OnceFile, ShareError> {
        let total = await size(curl: curl, handle: handle) ?? 0
        if handle?.isCancelled == true { return .failure(.interrupted) }
        if let problem = LocalSpace.problem(need: 2 * total, free: LocalSpace.free(at: folder)) { return .failure(problem) }
        let file = folder.appendingPathComponent(name)
        let (r, limit) = await DownloadWatch.run(file, total: total, limits: limits, handle: handle, onProgress: onProgress) {
            await ProcessRunner.run(curl, Self.curlOptions + ["-f", "--retry", "2", "-o", file.path, "-K", "-"], stdin: curlConfig,
                                    handle: $0)
        }
        if let limit { return .failure(limit) }
        guard r.succeeded else {
            let why = r.stderrText.split(whereSeparator: \.isNewline).last.map(String.init) ?? "curl zakończył się kodem \(r.exitCode)"
            return .failure(ShareError("Pobieranie na ten Mac nie powiodło się: \(why). Na komputery nic nie wysłano."))
        }
        let bytes = Payload.size(of: file)
        guard bytes > 0 else { return .failure(ShareError("Serwer oddał pusty plik – nic nie wysłano.")) }
        guard let hash = await Self.sha256(of: file, handle: handle) else {
            return .failure(ShareError("Nie udało się odczytać pobranego pliku – nic nie wysłano."))
        }
        if let sha256, sha256 != hash {
            return .failure(ShareError("Suma kontrolna SHA-256 pobranego pliku się nie zgadza – plik mógł zostać podmieniony, nic nie "
                                       + "wysłano. Oczekiwano \(sha256), jest \(hash)."))
        }
        // As a browser marks a download; tar carries the mark to the iMacs.
        Quarantine.mark(file)
        if let problem = LocalSpace.problem(need: bytes, free: LocalSpace.free(at: folder)) { return .failure(problem) }
        switch await Payload.make([file], in: folder, handle: handle, onProgress: onProgress) {
        case .failure(let e): return .failure(ShareError(e.localizedDescription))
        case .success(let archive):
            try? FileManager.default.removeItem(at: file)
            return .success(OnceFile(archive: archive, name: name, bytes: bytes, sha256: hash, verified: sha256 != nil))
        }
    }

    static func sha256(of file: URL, handle: ProcessHandle? = nil) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let input = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? input.close() }
            var hash = SHA256()
            while true {
                if handle?.isCancelled == true { return nil }
                let more: Bool? = autoreleasepool {
                    // read gives nil at the end of the file.
                    do {
                        guard let data = try input.read(upToCount: 4 << 20), !data.isEmpty else { return false }
                        hash.update(data: data)
                        return true
                    } catch { return nil }
                }
                guard let more else { return nil }
                if !more { break }
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}

/// One download for a batch of iMacs and its retries: fetched when the first iMac needs it, removed with `discard`.
public final class OnceShare: Sendable {
    public let installer: OnceInstaller
    private let file: SharedPayload
    private let fetched: Locked<OnceFile?>

    public init(_ installer: OnceInstaller) {
        self.installer = installer
        let fetched = Locked<OnceFile?>(nil)
        self.fetched = fetched
        file = SharedPayload(fetchOnce: { handle, progress in
            switch await installer.fetch(handle: handle, onProgress: progress) {
            case .failure(let e): return .failure(e)
            case .success(let f):
                fetched.withValue { $0 = f }
                return .success(f.archive)
            }
        })
    }

    /// Sends the file to `host` and installs it there exactly as `Operations.install` does with a file of this Mac.
    @MainActor
    public func install(on host: Machine, allowUnsigned: Bool, password: String?, settings: SSHSettings, handle: ProcessHandle?,
                        onOutput: Operations.Output?, onProgress: TransferHandler?) async -> CommandResult {
        await file.useIfAvailable(handle: handle, onPacking: onProgress) { archive, problem in
            guard let archive else { return ShareError(problem ?? "").result(onOutput) }
            if let fetched = self.fetched.withValue({ $0 }) { onOutput?(.stdout, Data(fetched.line.utf8)) }
            return await SendSlots.run(handle: handle, waiting: { onOutput?(.stdout, Data(SendSlots.waitingNote.utf8)) }) {
                let space = await SSH.run(Scripts.uploadSpace(bytes: Payload.size(of: archive)), on: host, password: password,
                                          settings: settings, timeout: 60, handle: handle, onOutput: onOutput)
                guard space.succeeded else { return space }
                return await Operations.install(payload: archive, on: host, allowUnsigned: allowUnsigned, password: password,
                                                settings: settings, handle: handle, onOutput: onOutput, onProgress: onProgress)
            }
        }
    }

    public func discard() { file.discard() }
    public func discardNow() async { await file.discardNow() }
}

extension Scripts {
    /// Refuses (code 1) when the installer would not fit: the uploaded archive, its unpacked copy and the installed
    /// program – about three times `bytes` – and 5 GB that stay free.
    public static func uploadSpace(bytes: Int64) -> RemoteScript {
        RemoteScript(#"""
        NEEDKB=\#((max(0, bytes) + 1023) / 1024 * 3); RESERVE=4882813
        FREE="$(df -Pk /private/tmp 2>/dev/null | awk 'NR == 2 {print $4}')"
        case "$FREE" in ""|*[!0-9]*) exit 0 ;; esac
        if [ "$FREE" -lt $((NEEDKB + RESERVE)) ]; then
          gb() { awk -v k="$1" 'BEGIN {printf "%.1f", k * 1024 / 1000000000}' | tr . ,; }
          echo "✘ Za mało miejsca na tym komputerze: wolne $(gb "$FREE") GB, potrzeba ok. $(gb "$NEEDKB") GB (wysłany plik, rozpakowanie, program) i 5 GB zapasu. Nic nie wysłano." >&2
          exit 1
        fi
        """#)
    }
}

/// Large files go to at most three iMacs at once in the whole app: they share the school's Wi-Fi.
public enum SendSlots {
    public static let limit = 3
    private static let gate = HostGate(limit: limit)

    public static func run(handle: ProcessHandle?, waiting: (@Sendable () -> Void)? = nil,
                           _ body: () async -> CommandResult) async -> CommandResult {
        await DownloadSlots.run(gate, handle: handle, waiting: waiting, body)
    }

    public static let waitingNote = "… Czekam na swoją kolej – duże pliki są wysyłane najwyżej na \(limit) komputery naraz.\n"
}

/// What the teacher sees before „Pobierz raz…” and „Roześlij model…” start: always an estimate, and it says so.
public struct ShareEstimate: Equatable, Sendable {
    /// Size of the file; nil when unknown.
    public var bytes: Int64?
    public var computers: Int
    /// Measured speed to each of the computers (this Mac → iMac, Mb/s); nil where it was not measured.
    public var speeds: [Double?]

    public init(bytes: Int64?, computers: Int, speeds: [Double?]) {
        self.bytes = bytes
        self.computers = computers
        self.speeds = speeds
    }

    /// The speeds were measured one computer at a time and the computers share the network, so the times add up. A
    /// computer without a measurement counts with the average of the others.
    public var seconds: TimeInterval? {
        let known = speeds.compactMap { $0 }.filter { $0 > 0 }
        guard let bytes, bytes > 0, computers > 0, !known.isEmpty else { return nil }
        let each = known.map { Double(bytes) * 8 / ($0 * 1_000_000) }
        return each.reduce(0, +) / Double(each.count) * Double(computers)
    }

    /// „Z internetu: szacunkowo 5 GB raz na ten Mac (zamiast 75 GB, gdyby każdy z 15 komputerów pobierał sam).”
    public func internet(once: Bool) -> String {
        guard let bytes else { return "Rozmiar pliku nieznany – serwer go nie podaje." }
        let all = TransferText.bytes(bytes * Int64(max(1, computers)))
        guard once else {
            return "Z internetu: szacunkowo \(all)"
                + (computers > 1 ? " (\(TransferText.bytes(bytes)) na każdy z \(Polish.ofComputers(computers)))." : ".")
        }
        return "Z internetu: szacunkowo \(TransferText.bytes(bytes)) raz na ten Mac"
            + (computers > 1 ? " (zamiast \(all), gdyby każdy z \(Polish.ofComputers(computers)) pobierał sam)." : ".")
    }

    /// A model that is in the school already.
    public static let nothingFromInternet = "Z internetu: nic – model jest już w szkole."

    /// „Rozsyłanie w sieci szkoły: razem ok. 75 GB, szacunkowo ok. 1 h 40 min…”
    public var sending: String {
        guard let bytes else { return "Czas rozsyłania nieznany." }
        var text = "Rozsyłanie w sieci szkoły: razem ok. \(TransferText.bytes(bytes * Int64(max(1, computers))))"
        guard let seconds else { return text + "; czas nieznany – prędkość połączenia nie była jeszcze mierzona." }
        let measured = speeds.compactMap { $0 }.filter { $0 > 0 }.count
        text += ", szacunkowo \(Self.rough(seconds)) (według prędkości zmierzonej "
        text += measured < computers ? "na \(measured) z \(Polish.ofComputers(computers))" : Polish.onComputers(computers)
        return text + "; w zajętej sieci dłużej)."
    }

    /// „poniżej minuty”, „ok. 7 min”, „ok. 1 h 40 min” – rounded up, no false precision.
    static func rough(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "poniżej minuty" }
        var minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "ok. \(minutes) min" }
        minutes = (minutes + 4) / 5 * 5
        return "ok. \(minutes / 60) h" + (minutes % 60 > 0 ? " \(minutes % 60) min" : "")
    }
}
