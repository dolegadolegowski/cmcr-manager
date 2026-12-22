import Foundation

// „Roześlij model…”: a model that one iMac (or this Mac) already has goes to the others over the school network, not from
// the internet again. Its files are listed with SHA-256 on the source, fetched once to a private temporary folder of this
// Mac and streamed to each iMac that does not have them, where the student account unpacks them and compares every
// file before the model gets its name (Scripts.lmStudioModel…).

/// The files of a model folder: „SHA256 SIZE PATH” per line, as Scripts.lmStudioModelFiles prints them. It comes from an
/// iMac and goes into the scripts for the others, so every line is checked.
public struct LMStudioManifest: Equatable, Sendable {
    public static let maxFiles = 1000

    /// The lines, without a newline at the end.
    public let text: String
    public let files: Int
    public let bytes: Int64

    public init(_ output: String) throws {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        var paths = Set<String>()
        var total: Int64 = 0
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0].utf8.count == 64, Scripts.normalizedSHA256(parts[0]) == parts[0],
                  let size = Int64(parts[1]), size >= 0, size < 1 << 50, Self.isSafe(parts[2]), paths.insert(parts[2]).inserted else {
                throw ShareError("Nie udało się odczytać listy plików modelu.")
            }
            total += size
        }
        guard !lines.isEmpty, lines.count <= Self.maxFiles, total > 0 else {
            throw ShareError("Folder modelu jest pusty albo nie wygląda na model.")
        }
        text = lines.joined(separator: "\n")
        files = lines.count
        bytes = total
    }

    /// A relative path inside the folder, printable ASCII only.
    static func isSafe(_ path: String) -> Bool {
        path.utf8.count <= 500 && path.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F && $0 != UInt8(ascii: "\\") }
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Whether a tar of `size` bytes can hold these files and nothing much besides (headers, padding).
    func fits(archive size: Int64) -> Bool { size >= bytes && size <= bytes + Int64(files) * 4096 + 1_048_576 }
}

/// Where the model comes from.
public enum LMStudioSource: Sendable {
    /// LM Studio of the account this Mac's app runs in.
    case thisMac
    case host(Machine, password: String?)

    public var name: String {
        switch self {
        case .thisMac: return "ten Mac"
        case .host(let m, _): return m.name
        }
    }
}

/// One model for a batch of iMacs and its retries. The files are listed when the first iMac asks, and fetched only when
/// one of them needs the model.
public final class LMStudioShare: Sendable {
    public let folder: String
    public let source: LMStudioSource
    private let studentUser: String
    private let settings: SSHSettings
    private let list: SharedPayload
    private let archive: SharedPayload
    private let manifest: Locked<LMStudioManifest?>

    /// `folder`: WYDAWCA/MODEL.
    public init(folder: String, source: LMStudioSource, studentUser: String, settings: SSHSettings) throws {
        let folder = try LMStudio.folder(folder)
        self.folder = folder
        self.source = source
        self.studentUser = studentUser
        self.settings = settings
        let manifest = Locked<LMStudioManifest?>(nil)
        self.manifest = manifest
        list = SharedPayload(fetchOnce: { handle, _ in
            do {
                let found = try await Self.manifest(folder, source, studentUser, settings, handle)
                let file = try PrivateTemp.make().appendingPathComponent("files.txt")
                do { try Data(found.text.utf8).write(to: file) } catch {
                    PrivateTemp.discard(file)
                    throw error
                }
                manifest.withValue { $0 = found }
                return .success(file)
            } catch { return .failure(error) }
        })
        archive = SharedPayload(fetchOnce: { handle, progress in
            guard let files = manifest.withValue({ $0 }) else { return .failure(ShareError("Brak listy plików modelu.")) }
            return await Self.fetch(files, folder, source, studentUser, settings, handle, progress)
        })
    }

    public func discard() {
        list.discard()
        archive.discard()
    }

    public func discardNow() async {
        await list.discardNow()
        await archive.discardNow()
    }

    // MARK: The source

    typealias ForAccount = (String) -> RemoteScript

    /// Runs a read-only script for the account of the source; this Mac runs the same script itself.
    static func run(_ source: LMStudioSource, _ settings: SSHSettings, stdoutFile: URL? = nil, timeout: TimeInterval? = nil,
                    handle: ProcessHandle?, studentUser: String, _ script: ForAccount) async -> CommandResult {
        switch source {
        case .thisMac:
            return await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", script(NSUserName()).render()],
                                           stdin: Data("\n".utf8), stdoutFile: stdoutFile, timeout: timeout, handle: handle)
        case .host(let m, let password):
            var s = script(studentUser)
            // A registered job is also stopped on the iMac when it is cancelled; its output would go through a relay,
            // so the archive – ended by the closed connection anyway – is not one.
            if stdoutFile == nil { s.jobID = RemoteJobs.newID() }
            return await SSH.run(s, on: m, password: password, settings: settings, stdoutFile: stdoutFile, timeout: timeout,
                                 handle: handle)
        }
    }

    /// LM Studio of this Mac: its models can be sent too.
    public static func localState(settings: SSHSettings) async -> LMStudioHostState? {
        let r = await run(.thisMac, settings, timeout: 120, handle: nil, studentUser: "") { Scripts.lmStudioStatus(studentUser: $0) }
        return r.succeeded ? LMStudioParser.parse(r.stdoutText) : nil
    }

    static func problem(_ r: CommandResult, _ source: LMStudioSource) -> ShareError {
        r.cancelled ? .interrupted : ShareError("Źródło (\(source.name)): " + (LMStudioParser.failure(r.stderrText) ?? SSH.diagnose(r).1))
    }

    private static func manifest(_ folder: String, _ source: LMStudioSource, _ user: String, _ settings: SSHSettings,
                                 _ handle: ProcessHandle) async throws -> LMStudioManifest {
        let r = await run(source, settings, handle: handle, studentUser: user) {
            Scripts.lmStudioModelFiles(folder: folder, archive: false, studentUser: $0)
        }
        guard r.succeeded else { throw problem(r, source) }
        return try LMStudioManifest(r.stdoutText)
    }

    private static func fetch(_ files: LMStudioManifest, _ folder: String, _ source: LMStudioSource, _ user: String,
                              _ settings: SSHSettings, _ handle: ProcessHandle, _ progress: @escaping TransferHandler) async -> Result<URL, Error> {
        let file: URL
        do { file = try PrivateTemp.make().appendingPathComponent("model.tar") } catch { return .failure(error) }
        func fail(_ e: ShareError) -> Result<URL, Error> {
            PrivateTemp.discard(file)
            progress(.stopped(after: nil))
            return .failure(e)
        }
        if let problem = LocalSpace.problem(need: files.bytes, free: LocalSpace.free(at: file.deletingLastPathComponent())) {
            return fail(problem)
        }
        let (r, limit) = await DownloadWatch.run(file, total: files.bytes, limits: DownloadWatch.Limits(total: 6 * 3600),
                                                 handle: handle, onProgress: progress,
                                                 stallHint: "Sprawdź połączenie ze źródłem (\(source.name))") { inner in
            await run(source, settings, stdoutFile: file, handle: inner, studentUser: user) {
                Scripts.lmStudioModelFiles(folder: folder, archive: true, studentUser: $0)
            }
        }
        if let limit { return fail(limit) }
        guard r.succeeded else { return fail(problem(r, source)) }
        guard files.fits(archive: Payload.size(of: file)) else {
            return fail(ShareError("Model zmienił się na źródle w trakcie pobierania – spróbuj ponownie."))
        }
        return .success(file)
    }

    // MARK: One iMac

    /// Sends the model to the student account of `host`, unless it has exactly that model or – by the same rules as a
    /// download (LMStudioFit) – would not fit it.
    @MainActor
    public func send(to host: Machine, allowTight: Bool, password: String?, handle: ProcessHandle?,
                     onOutput: Operations.Output?, onProgress: TransferHandler?) async -> CommandResult {
        let say: (String) -> Void = { onOutput?(.stdout, Data(($0 + "\n").utf8)) }
        say("→ Sprawdzanie modelu \(folder) (źródło: \(source.name))…")
        return await list.useIfAvailable(handle: handle) { _, problem in
            guard problem == nil, let files = self.manifest.withValue({ $0 }) else {
                return ShareError(problem ?? "Brak listy plików modelu.").result(onOutput)
            }
            if let stop = await self.check(files, host, allowTight, password, handle, onOutput) { return stop }
            return await self.archive.useIfAvailable(handle: handle, onPacking: onProgress) { tar, problem in
                guard let tar else { return ShareError(problem ?? "").result(onOutput) }
                return await SendSlots.run(handle: handle, waiting: { say(String(SendSlots.waitingNote.dropLast())) }) {
                    await self.stream(tar, files, host, password, handle, onOutput, onProgress)
                }
            }
        }
    }

    /// The result when nothing is to be sent; nil when the model is needed and fits.
    private func check(_ files: LMStudioManifest, _ host: Machine, _ allowTight: Bool, _ password: String?,
                       _ handle: ProcessHandle?, _ onOutput: Operations.Output?) async -> CommandResult? {
        var script = Scripts.lmStudioModelCheck(folder: folder, manifest: files.text, studentUser: studentUser)
        script.jobID = RemoteJobs.newID()
        let errors: Operations.Output = { channel, data in if channel == .stderr { onOutput?(channel, data) } }
        let r = await SSH.run(script, on: host, password: password, settings: settings, handle: handle, onOutput: errors)
        guard r.succeeded else { return r }
        if r.stdoutText.contains("model=already") {
            onOutput?(.stdout, Data("✔ Model \(folder) już tu jest (te same pliki) – pominięto.\n".utf8))
            return r
        }
        guard r.stdoutText.contains("model=ready") else {
            return ShareError("Na tym komputerze jest już folder \(folder) z innymi plikami (np. inna kwantyzacja albo niepełne "
                              + "pobranie) – niczego nie nadpisano. Usuń ten model i wyślij ponownie.").result(onOutput)
        }
        let s = await SSH.run(Scripts.lmStudioStatus(studentUser: studentUser), on: host, password: password, settings: settings,
                              timeout: 180, handle: handle, onOutput: errors)
        guard s.succeeded else { return s }
        switch LMStudioDecision.decideSend(bytes: files.bytes, state: LMStudioParser.parse(s.stdoutText), allowTight: allowTight) {
        case .run, .already: return nil
        case .skip(let fit):
            return ShareError("Pominięto: \(fit.reason)" + (fit.verdict == .tight
                ? " Aby wysłać mimo to, zaznacz „Także komputery „na granicy”” (cmcrctl: --allow-tight)." : "")).result(onOutput)
        }
    }

    private func stream(_ tar: URL, _ files: LMStudioManifest, _ host: Machine, _ password: String?, _ handle: ProcessHandle?,
                        _ onOutput: Operations.Output?, _ onProgress: TransferHandler?) async -> CommandResult {
        let size = Payload.size(of: tar)
        onOutput?(.stdout, Data("→ Wysyłanie modelu \(folder) – \(TransferText.bytes(files.bytes))…\n".utf8))
        let relay = UploadProgressRelay(onProgress)
        let token = handle?.addCancelAction { relay.stop() }
        let meter = TransferMeter(total: size)
        // No job id: a job's input is closed. The end of the connection ends the script, which removes what it wrote.
        let r = await SSH.run(Scripts.lmStudioModelReceive(folder: folder, manifest: files.text, bytes: size, studentUser: studentUser),
                              on: host, password: password, settings: settings, handle: handle, stdinFile: tar,
                              onFileBytes: { sent in
                                  if sent == 0 { meter.restart() } else if let p = meter.record(sent: sent) { relay.report(p) }
                              }, onOutput: onOutput)
        if let token { handle?.removeCancelAction(token) }
        if r.succeeded { relay.report(meter.finish()) } else { relay.stop() }
        return r
    }
}

extension LMStudioDecision {
    /// Whether a model goes to an iMac from this Mac: the fit and the free space of a download. A Mac not checked yet is
    /// checked by the transfer itself (`state` nil: run), and whether it already has the model is told by its files.
    public static func decideSend(bytes: Int64?, state: LMStudioHostState?, allowTight: Bool) -> LMStudioDecision {
        let fit = LMStudioFit.assess(modelBytes: bytes, state: state, download: true)
        switch fit.verdict {
        case .fits, .unknownSize: return .run(fit)
        case .notChecked: return state == nil ? .run(fit) : .skip(fit)
        case .tight: return allowTight ? .run(fit) : .skip(fit)
        case .tooBig, .noDisk, .unsupported, .notDownloaded: return .skip(fit)
        }
    }
}
