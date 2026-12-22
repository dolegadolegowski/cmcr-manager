import Foundation

/// Remote file browser and "Zbierz prace" operations shared by the app and `cmcrctl`.
public extension Operations {

    /// Lists a remote folder (used for browsing, so it is not recorded as a job).
    static func browse(_ path: String, on host: Machine, asRoot: Bool, password: String?, settings: SSHSettings,
                       handle: ProcessHandle? = nil, timeout: TimeInterval = 45) async -> Result<RemoteListing, RemoteBrowseError> {
        let r = await SSH.run(Scripts.listDirectory(path, asRoot: asRoot), on: host, password: password,
                              settings: settings, timeout: timeout, handle: handle)
        guard r.succeeded else { return .failure(RemoteBrowseError.from(r)) }
        guard let listing = Parsers.remoteListing(r.stdout) else {
            return .failure(.failed("Komputer zwrócił nieczytelną listę plików."))
        }
        return .success(listing)
    }

    /// Whether `path` exists as a folder on `host` (quick check used by the folder picker).
    static func folderPresence(_ path: String, on host: Machine, asRoot: Bool, password: String?,
                               settings: SSHSettings, timeout: TimeInterval = 20,
                               handle: ProcessHandle? = nil) async -> FolderPresence {
        let r = await SSH.run(Scripts.folderPresence(path, asRoot: asRoot), on: host, password: password,
                              settings: settings, timeout: timeout, handle: handle)
        guard r.succeeded else {
            switch RemoteBrowseError.from(r) {
            case .noConsoleUser: return .noConsoleUser
            case .unreachable: return .unreachable
            case let e: return .failed(e.localizedDescription)
            }
        }
        switch r.stdoutText.components(separatedBy: "CMCR-FOLDER ").last?
            .trimmingCharacters(in: .whitespacesAndNewlines) {
        case "yes": return .exists
        case "no": return .missing
        case "file": return .notFolder
        default: return .unknown
        }
    }

    /// Downloads items of one remote folder into `localDirectory`. Existing local items are never overwritten:
    /// copies get a " (2)", " (3)"… suffix. Returns the saved items (also after a partial failure).
    static func download(_ names: [String], in folder: String, from host: Machine, into localDirectory: URL,
                         asRoot: Bool, password: String?, settings: SSHSettings, handle: ProcessHandle? = nil,
                         onOutput: Output? = nil) async -> (result: CommandResult, saved: [URL]) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-get-\(UUID().uuidString).tar")
        defer { try? FileManager.default.removeItem(at: tmp) }
        onOutput?(.stdout, Data("→ Pobieranie \(names.count == 1 ? "„\(names[0])”" : "\(names.count) elementów") z \(folder)…\n".utf8))
        let r = await SSH.run(Scripts.archiveItems(in: folder, names: names, asRoot: asRoot), on: host,
                              password: password, settings: settings, stdoutFile: tmp, handle: handle, onOutput: onOutput)
        // tar reports unreadable files with exit code 1 but still sends everything else.
        let partial = !r.succeeded && r.exitCode == 1 && Payload.size(of: tmp) > 0 && !r.cancelled && !r.timedOut
        guard r.succeeded || partial else { return (r, []) }
        let (error, saved) = await extract(tmp, into: localDirectory)
        for url in saved { onOutput?(.stdout, Data("✔ \(url.path)\n".utf8)) }
        if let error { return (error, saved) }
        return (partial ? r : CommandResult(exitCode: 0, stderr: r.stderr), saved)
    }

    /// "Zbierz prace": copies the contents of a remote folder into `<folder>/<name>` (a new folder, never merged
    /// with earlier collections). With `cleanAfter`, the collected files that are still unchanged on the Mac are
    /// then deleted there (see `Scripts.removeCollected`), so work saved in the meantime survives.
    /// Returns the local folder with the collected work.
    static func collect(source: String, from host: Machine, into folder: URL, name: String, asRoot: Bool,
                        cleanAfter: Bool, options: CollectOptions = CollectOptions(), password: String?,
                        settings: SSHSettings, handle: ProcessHandle? = nil, onOutput: Output? = nil,
                        onProgress: CollectProgressHandler? = nil) async -> (result: CommandResult, folder: URL?) {
        let c = await collectDetailed(source: source, from: host, into: folder, name: name, asRoot: asRoot,
                                      cleanAfter: cleanAfter, options: options, password: password, settings: settings,
                                      handle: handle, onOutput: onOutput, onProgress: onProgress)
        return (c.result, c.folder)
    }

    /// `collect` that also returns what was collected, read from the copy once: the summary, the lesson table and
    /// the cleanup all use it (they used to walk the copy three times). `onProgress` hears how much has arrived
    /// (once a second, with the speed), the unpacking and the cleanup.
    static func collectDetailed(source: String, from host: Machine, into folder: URL, name: String, asRoot: Bool,
                                cleanAfter: Bool, options: CollectOptions = CollectOptions(),
                                retry: CollectRetry = .standard, disk: DiskSpace = .live, password: String?,
                                settings: SSHSettings, handle: ProcessHandle? = nil, onOutput: Output? = nil,
                                onProgress: CollectProgressHandler? = nil) async -> CollectOutcome {
        let fm = FileManager.default
        var archive: URL?
        defer { if let archive { try? fm.removeItem(at: archive) } }
        var started = Date()
        var full = false
        let r = await retry.run(handle: handle, onOutput: onOutput, stop: { full }) {
            // An archive of its own for every attempt: what a lost connection left is never continued or unpacked.
            if let archive { try? fm.removeItem(at: archive) }
            let file = fm.temporaryDirectory.appendingPathComponent("cmcr-collect-\(UUID().uuidString).tar")
            archive = file
            started = Date()
            let r = await downloadWatched(file, compressed: options.compress, onProgress: onProgress) {
                await SSH.run(Scripts.pullArchive(source: source, asRoot: asRoot, options: options), on: host,
                              password: password, settings: settings, stdoutFile: file, handle: handle, onOutput: onOutput)
            }
            // ssh cannot write the archive on a full disk and only reports a broken session.
            full = disk.isFull(at: fm.temporaryDirectory, after: r)
            return r
        }
        guard r.succeeded, let tmp = archive else {
            return CollectOutcome(result: full ? DiskSpace.fullFailure(at: fm.temporaryDirectory) : r)
        }
        let received = Payload.size(of: tmp)
        let transfer = Date().timeIntervalSince(started)
        onProgress?(CollectProgress(phase: .unpacking, bytes: received, compressed: options.compress))

        let staging = folder.appendingPathComponent(".cmcr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            if DiskSpace.isFull(error) { return CollectOutcome(result: DiskSpace.fullFailure(at: folder)) }
            return CollectOutcome(result: .failure("Nie można utworzyć \(folder.path): \(error.localizedDescription)"))
        }
        if let x = await unpackUntrusted(tmp, into: staging) {
            let full = disk.isFull(at: folder, after: x)      // before the unfinished copy gives its space back
            try? fm.removeItem(at: staging)
            return CollectOutcome(result: full ? DiskSpace.fullFailure(at: folder) : x)
        }
        let items = ((try? fm.contentsOfDirectory(atPath: staging.path)) ?? []).sorted()
        if items.isEmpty {
            try? fm.removeItem(at: staging)
            rmdir(folder.path)  // only when no other Mac has written into it
            onOutput?(.stdout, Data("Folder \(source) jest pusty – nic do zebrania.\n".utf8))
            return CollectOutcome(result: CommandResult(exitCode: 0))
        }
        let dest = uniqueURL(folder.appendingPathComponent(collectFolderName(name), isDirectory: true))
        do {
            try fm.moveItem(at: staging, to: dest)
            // The archive's "./" entry carries the remote folder's mode (e.g. 0700); make the copy browsable.
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
        } catch {
            try? fm.removeItem(at: staging)
            return CollectOutcome(result: .failure("Nie można zapisać w \(dest.path): \(error.localizedDescription)"))
        }
        let manifest = collectManifest(dest)
        let files = manifest.fileCount
        onOutput?(.stdout, Data("✔ Zebrano \(files) \(plural(files, "plik", "pliki", "plików")) (\(manifest.bytes.formatted(.byteCount(style: .file)))) → \(dest.path)\n".utf8))
        onOutput?(.stdout, Data((transferSummary(received: received, seconds: transfer, compressed: options.compress) + "\n").utf8))

        guard cleanAfter else { return CollectOutcome(result: CommandResult(exitCode: 0), folder: dest, manifest: manifest) }
        let c = await removeCollected(from: source, manifest: manifest, on: host, password: password,
                                      settings: settings, handle: handle, onOutput: onOutput, onProgress: onProgress)
        return CollectOutcome(result: c, folder: dest, manifest: manifest)
    }

    /// „Przesłano 3,4 MB (skompresowane) w 12 s (290 KB/s)” – what travelled over the network for one collection.
    static func transferSummary(received: Int64, seconds: TimeInterval, compressed: Bool) -> String {
        let size = received.formatted(.byteCount(style: .file))
        var s = "Przesłano \(size)\(compressed ? " (skompresowane)" : "") w \(Int(seconds.rounded())) s"
        if seconds >= 1 {
            s += " (\(Int64(Double(received) / seconds).formatted(.byteCount(style: .file)))/s)"
        }
        return s
    }

    /// Runs `body` (an ssh session writing the archive into `file`) while reporting, once a second, how much of
    /// it has arrived and how fast (average over the last seconds). Without `onProgress` it only runs `body`.
    static func downloadWatched(_ file: URL, compressed: Bool, onProgress: CollectProgressHandler?,
                                interval: TimeInterval = 1,
                                _ body: () async -> CommandResult) async -> CommandResult {
        guard let onProgress else { return await body() }
        onProgress(CollectProgress(phase: .packing, compressed: compressed))
        let watcher = Task.detached(priority: .utility) {
            var meter = TransferRateMeter()
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { break }
                let size = Payload.size(of: file)
                meter.add(size, at: ProcessInfo.processInfo.systemUptime - start)
                guard size > 0 else { continue }
                onProgress(CollectProgress(phase: .downloading, bytes: size, bytesPerSecond: meter.bytesPerSecond,
                                           compressed: compressed))
            }
        }
        let r = await body()
        watcher.cancel()
        await watcher.value  // no report after the caller moved on (unpacking, a cleared progress line)
        return r
    }

    /// Deletes on the Mac the files that were collected into `dest` and have not changed there since
    /// (`Scripts.removeCollected`): work saved after the folder was packed stays with the student.
    static func removeCollected(from source: String, collectedIn dest: URL, on host: Machine, password: String?,
                                settings: SSHSettings, handle: ProcessHandle? = nil, onOutput: Output? = nil,
                                onProgress: CollectProgressHandler? = nil) async -> CommandResult {
        await removeCollected(from: source, manifest: collectManifest(dest), on: host, password: password,
                              settings: settings, handle: handle, onOutput: onOutput, onProgress: onProgress)
    }

    /// `removeCollected` with the list of the copy already read (`collectManifest`). The script's progress lines
    /// go to `onProgress`, not into the log.
    static func removeCollected(from source: String, manifest: CollectManifest, on host: Machine, password: String?,
                                settings: SSHSettings, handle: ProcessHandle? = nil, onOutput: Output? = nil,
                                onProgress: CollectProgressHandler? = nil) async -> CommandResult {
        onOutput?(.stdout, Data("→ Czyszczenie: usuwanie zebranych plików z \(source)…\n".utf8))
        let started = Date()
        let total = manifest.files.count
        onProgress?(CollectProgress(phase: .cleaning, done: 0, total: total))
        var done = 0
        // The script travels on the ssh command line, so large collections are cleaned in a few parts.
        for part in cleanupParts(manifest) {
            let filter = ProgressLineFilter(next: onOutput) { d, t in
                onProgress?(CollectProgress(phase: .cleaning, done: d, total: t))
            }
            var c = await SSH.run(Scripts.removeCollected(in: source, files: part.files, folders: part.folders,
                                                          asRoot: true, progress: (done, total)),
                                  on: host, password: password, settings: settings, handle: handle,
                                  onOutput: filter.output)
            filter.flush()
            c.stdout = ProgressLineFilter.strip(c.stdout)
            if !c.succeeded { return c }
            done += part.files.count
        }
        onOutput?(.stdout, Data("Czyszczenie trwało \(CollectProgress.duration(Date().timeIntervalSince(started))).\n".utf8))
        return CommandResult(exitCode: 0)
    }

    /// The cleanup of one collection split into scripts whose lists stay well below what one ssh command line
    /// carries (`budget` bytes of names and numbers each): files in their folder order, then the folders to remove
    /// (deepest first), so a later part never removes a folder whose files an earlier part still has to check.
    static func cleanupParts(_ m: CollectManifest, budget: Int = 140_000) -> [(files: [CollectedFile], folders: [String])] {
        var parts: [(files: [CollectedFile], folders: [String])] = []
        var files: [CollectedFile] = [], folders: [String] = []
        var used = 0
        var dirs = Set<String>()
        func reserve(_ path: String, entry: Int) {
            let dir = CleanupTables.split(path).dir
            var cost = entry + (dirs.contains(dir) ? 0 : shQuote(dir).utf8.count + 1)
            if used + cost > budget && !(files.isEmpty && folders.isEmpty) {
                parts.append((files, folders))
                files = []; folders = []; used = 0; dirs = []
                cost = entry + shQuote(dir).utf8.count + 1
            }
            used += cost
            dirs.insert(dir)
        }
        for f in m.files {
            // Quoted name, time, size and folder index with their separators.
            reserve(f.path, entry: shQuote(CleanupTables.split(f.path).base).utf8.count + 26)
            files.append(f)
        }
        for d in m.folders {
            reserve(d, entry: shQuote(CleanupTables.split(d).base).utf8.count + 8)
            folders.append(d)
        }
        if !files.isEmpty || !folders.isEmpty || parts.isEmpty { parts.append((files, folders)) }
        return parts
    }

    /// Files (with the size and time they were collected with) and folders below `root`, folders deepest first.
    static func collectedContents(_ root: URL) -> (files: [CollectedFile], folders: [String]) {
        let m = collectManifest(root)
        return (m.files, m.folders)
    }

    /// Everything the cleanup and the summary need from a collected copy, in one walk: the files grouped by folder
    /// (the walk lists a folder's files around its subfolders), the folders deepest first, the count and size.
    static func collectManifest(_ root: URL) -> CollectManifest {
        var groups: [String: [CollectedFile]] = [:]
        var order: [String] = []
        var folders: [String] = []
        var count = 0
        var bytes: Int64 = 0
        guard let e = FileManager.default.enumerator(atPath: root.path) else { return CollectManifest() }
        while let rel = e.nextObject() as? String {
            guard let attrs = e.fileAttributes, let type = attrs[.type] as? FileAttributeType else { continue }
            switch type {
            case .typeDirectory:
                folders.append(rel)
            case .typeRegular, .typeSymbolicLink:
                let date = attrs[.modificationDate] as? Date ?? .distantPast
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let file = CollectedFile(path: rel, modified: Int(date.timeIntervalSince1970.rounded(.down)),
                                         size: size, isLink: type == .typeSymbolicLink)
                let dir = CleanupTables.split(rel).dir
                if groups[dir] == nil { order.append(dir) }
                groups[dir, default: []].append(file)
                if type == .typeRegular {
                    bytes += size
                    if (rel as NSString).lastPathComponent != ".DS_Store" { count += 1 }
                }
            default:
                continue
            }
        }
        folders.sort { a, b in
            let da = a.split(separator: "/").count, db = b.split(separator: "/").count
            return da != db ? da > db : a < b
        }
        return CollectManifest(files: order.flatMap { groups[$0] ?? [] }, folders: folders, fileCount: count, bytes: bytes)
    }

    /// `<base>/<yyyy-MM-dd HH.mm>` – the folder one "Zbierz prace" run writes into (one subfolder per Mac).
    static func collectionFolder(base: String, date: Date = Date(), timestamped: Bool = true) -> URL {
        let root = URL(fileURLWithPath: expandTilde(base), isDirectory: true)
        guard timestamped else { return root }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return root.appendingPathComponent(f.string(from: date), isDirectory: true)
    }

    /// Unpacks an archive into `directory` without overwriting anything that is already there.
    /// Returns the failure (if any) and the items saved before it.
    static func extract(_ archive: URL, into directory: URL) async -> (error: CommandResult?, saved: [URL]) {
        let fm = FileManager.default
        let staging = directory.appendingPathComponent(".cmcr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            return (.failure("Nie można utworzyć \(directory.path): \(error.localizedDescription)"), [])
        }
        defer { try? fm.removeItem(at: staging) }
        if let x = await unpackUntrusted(archive, into: staging) { return (x, []) }
        var saved: [URL] = []
        for name in ((try? fm.contentsOfDirectory(atPath: staging.path)) ?? []).sorted() {
            let dest = uniqueURL(directory.appendingPathComponent(name))
            do {
                try fm.moveItem(at: staging.appendingPathComponent(name), to: dest)
                saved.append(dest)
            } catch {
                return (.failure("Nie można zapisać \(dest.path): \(error.localizedDescription)"), saved)
            }
        }
        return (nil, saved)
    }

    /// Unpacks a tar archive that came from an iMac into `directory` (created when missing), every item marked with
    /// the quarantine attribute (see `Quarantine`). Returns the failure, or nil. Nothing is unpacked without the mark.
    static func unpackUntrusted(_ archive: URL, into directory: URL) async -> CommandResult? {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .failure("Nie można utworzyć \(directory.path): \(error.localizedDescription)")
        }
        guard Quarantine.mark(archive) else {
            return .failure("Nie udało się oznaczyć pobranych plików kwarantanną (com.apple.quarantine) – nie zapisano ich.")
        }
        let x = await ProcessRunner.run("/usr/bin/tar", ["-xf", archive.path, "-C", directory.path])
        return x.succeeded ? nil : x
    }

    /// `url` itself, or the first free `name (2).ext`, `name (3).ext`… next to it.
    /// Folder name for the work collected from one Mac: its name as one path component – "/" and ":" replaced,
    /// never hidden or empty. A name such as "Sala 3/iMac" pointed into a folder that does not exist, so the
    /// collected work from that Mac was dropped (AUDIT PLI-06).
    static func collectFolderName(_ name: String) -> String {
        var s = String(name.map { $0 == "/" || $0 == ":" ? "-" : $0 }).trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix(".") { s = "_" + s.dropFirst() }
        return s.isEmpty ? "komputer" : s
    }

    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        func taken(_ u: URL) -> Bool { (try? fm.attributesOfItem(atPath: u.path)) != nil }
        guard taken(url) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let candidate = dir.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)"))
            if !taken(candidate) { return candidate }
            n += 1
        }
    }

    /// Polish plural: 1 plik, 2 pliki, 5 plików, 22 pliki, 12 plików.
    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        if n == 1 { return one }
        let d = n % 10, dd = n % 100
        return (2...4).contains(d) && !(12...14).contains(dd) ? few : many
    }
}

/// Result of `Operations.folderPresence`.
public enum FolderPresence: Equatable, Sendable {
    case exists, missing, notFolder
    /// No permission to look (e.g. a private folder checked without sudo).
    case unknown
    case noConsoleUser, unreachable
    case failed(String)

    public var label: String {
        switch self {
        case .exists: return "jest"
        case .missing: return "brak folderu"
        case .notFolder: return "to plik, nie folder"
        case .unknown: return "brak dostępu"
        case .noConsoleUser: return "nikt nie jest zalogowany"
        case .unreachable: return "niedostępny"
        case .failed(let m): return m
        }
    }
}

/// Preferences of the Files section and the file browser (stored next to settings.json).
public struct FilesPreferences: Codable, Equatable, Sendable {
    /// Local folder for collected work; empty means `<local folder>/zebrane`.
    public var collectFolder = ""
    /// Each collection goes into its own `<date time>` subfolder.
    public var collectTimestamped = true
    public var downloadFolder = "~/Downloads"
    public var recentRemoteFolders: [String] = []
    /// „Kompresuj przesyłanie”: collected folders travel gzip -1 (Pliki, end of the lesson, cmcrctl collect/pull).
    public var compressTransfers = true
    /// „Zbieraj tylko pliki projektów” in Pliki › Zbierz prace (`CollectOptions.projectFilesOnly`).
    public var collectProjectFilesOnly = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = FilesPreferences()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        collectFolder = try c.decodeIfPresent(String.self, forKey: .collectFolder) ?? d.collectFolder
        collectTimestamped = try c.decodeIfPresent(Bool.self, forKey: .collectTimestamped) ?? d.collectTimestamped
        downloadFolder = try c.decodeIfPresent(String.self, forKey: .downloadFolder) ?? d.downloadFolder
        recentRemoteFolders = try c.decodeIfPresent([String].self, forKey: .recentRemoteFolders) ?? d.recentRemoteFolders
        compressTransfers = try c.decodeIfPresent(Bool.self, forKey: .compressTransfers) ?? d.compressTransfers
        collectProjectFilesOnly = try c.decodeIfPresent(Bool.self, forKey: .collectProjectFilesOnly) ?? d.collectProjectFilesOnly
    }

    static var url: URL { ConfigStore.directory.appendingPathComponent("files.json") }

    public static func load() -> FilesPreferences {
        guard let data = try? Data(contentsOf: url),
              let p = try? JSONDecoder().decode(FilesPreferences.self, from: data) else { return FilesPreferences() }
        return p
    }

    public func save() {
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) { try? data.write(to: Self.url, options: .atomic) }
    }

    public func collectBase(_ s: AppSettings) -> String {
        collectFolder.isEmpty ? RemotePaths.join(s.localFolder, "zebrane") : collectFolder
    }

    /// Remembers a remote folder in "Ostatnio używane" (newest first, at most 8).
    public mutating func remember(_ path: String) {
        guard !path.isEmpty else { return }
        recentRemoteFolders.removeAll { $0 == path }
        recentRemoteFolders.insert(path, at: 0)
        if recentRemoteFolders.count > 8 { recentRemoteFolders.removeLast(recentRemoteFolders.count - 8) }
    }
}
