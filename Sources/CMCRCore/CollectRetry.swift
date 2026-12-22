import Foundation

/// Repeating a collection whose connection broke off. Collecting only reads on the iMac, so it is safe to start again
/// from the beginning: every attempt has an archive of its own, and only a complete one is unpacked.
public struct CollectRetry: Sendable, Equatable {
    /// Extra attempts after the first one.
    public var attempts: Int
    /// Pause before each of them (Wi‑Fi coming back).
    public var pause: TimeInterval
    /// Also when the Mac could not be reached at all. The end of a lesson has just talked to it; „Zbierz prace” in
    /// Pliki would only wait longer for every Mac that is off.
    public var whenUnreachable: Bool

    public init(attempts: Int = 2, pause: TimeInterval = 5, whenUnreachable: Bool = false) {
        self.attempts = attempts
        self.pause = pause
        self.whenUnreachable = whenUnreachable
    }

    public static let standard = CollectRetry()
    /// The end of a lesson and „Niezebrane prace”.
    public static let lesson = CollectRetry(whenUnreachable: true)

    /// Whether `r` failed because of the connection. A command that ended by itself, a refused key or password and an
    /// iMac without Remote Login fail the same way again.
    func covers(_ r: CommandResult) -> Bool {
        guard !r.succeeded, !r.cancelled else { return false }
        if r.started { return r.exitCode == 255 && r.endCode != 255 }
        guard whenUnreachable, HostTrust.refusal(r) == nil else { return false }
        if SSH.diagnose(r).0 == .offline { return true }
        let err = r.stderrText.lowercased()
        return r.exitCode == 255 && ["network is unreachable", "closed by remote host", "connection reset", "broken pipe",
                                     "kex_exchange_identification", "banner exchange"].contains { err.contains($0) }
    }

    /// Runs `attempt` until it succeeds, fails for another reason than the connection, is cancelled, or the attempts
    /// are used up. `stop` says after a failure that repeating it is pointless (a full disk).
    func run(handle: ProcessHandle?, onOutput: Operations.Output?, stop: () -> Bool = { false },
             _ attempt: () async -> CommandResult) async -> CommandResult {
        var left = attempts
        while true {
            let r = await attempt()
            guard left > 0, covers(r), handle?.isCancelled != true, !stop() else { return r }
            left -= 1
            onOutput?(.stderr, Data(("▸ Połączenie zostało przerwane – zbieram prace jeszcze raz od początku "
                                     + "(próba \(attempts - left + 1) z \(attempts + 1)).\n").utf8))
            let end = Date().addingTimeInterval(pause)
            while Date() < end {
                if handle?.isCancelled == true || Task.isCancelled { return .cancelledResult }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if handle?.isCancelled == true || Task.isCancelled { return .cancelledResult }
        }
    }
}

/// Free space on this Mac's volumes. Tests replace `free`.
public struct DiskSpace: Sendable {
    /// Bytes available to the user on the volume of an existing folder; nil when unknown.
    public var free: @Sendable (URL) -> Int64?

    public init(free: @escaping @Sendable (URL) -> Int64?) { self.free = free }

    public static let live = DiskSpace { url in
        #if DEBUG
        // e2e tests: „<folder>=<bytes>;…” – the free space of folders below <folder>.
        if let fake = ProcessInfo.processInfo.environment["CMCR_TEST_FREE_BYTES"] {
            for entry in fake.split(separator: ";") {
                let pair = entry.split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2, let bytes = Int64(pair[1]), (url.path + "/").hasPrefix(pair[0] + "/") { return bytes }
            }
        }
        #endif
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first counts what macOS can purge; it is 0 on volumes that do not support it (exFAT, network).
        let known = [values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity.map(Int64.init)]
        return known.compactMap { $0 }.max()
    }

    /// The folder itself, or the nearest existing one above it (the folder for collected work is created later).
    static func existing(_ url: URL) -> URL {
        var u = url.standardizedFileURL
        while u.path != "/", !FileManager.default.fileExists(atPath: u.path) { u.deleteLastPathComponent() }
        return URL(fileURLWithPath: u.path, isDirectory: true)
    }

    /// nil also for a folder that cannot be written to: saving there fails with a reason of its own.
    public func available(at url: URL) -> Int64? {
        let folder = Self.existing(url)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
              access(folder.path, W_OK) == 0 else { return nil }
        return free(folder)
    }

    /// Below this a volume counts as full when writing to it has just failed.
    static let fullBelow: Int64 = 16_000_000

    /// Whether writing at `url` failed because the disk is full: the tool said so, or nothing is left there.
    func isFull(at url: URL, after r: CommandResult) -> Bool {
        guard !r.succeeded, !r.cancelled else { return false }
        if !r.started, r.stderrText.contains("No space left on device") { return true }
        return available(at: url).map { $0 < Self.fullBelow } ?? false
    }

    static func isFull(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError { return true }
        if e.domain == NSPOSIXErrorDomain && (e.code == Int(ENOSPC) || e.code == Int(EDQUOT)) { return true }
        return (e.userInfo[NSUnderlyingErrorKey] as? Error).map(isFull) ?? false
    }

    static func volumeName(_ url: URL) -> String {
        (try? existing(url).resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? existing(url).path
    }

    /// The failure of a collection that ran out of space on this Mac.
    static func fullFailure(at url: URL) -> CommandResult {
        .failure("Na tym Macu zabrakło miejsca na zebrane prace (dysk „\(volumeName(url))”). Prace zostały u ucznia. Zwolnij miejsce "
                 + "albo wybierz inny folder w Pliki › Zbierz prace i zbierz jeszcze raz.")
    }
}
