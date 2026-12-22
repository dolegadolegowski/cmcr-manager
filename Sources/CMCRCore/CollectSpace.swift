import Foundation

/// Too little space on this Mac for the work that is about to be collected.
public struct SpaceShortage: Equatable, Sendable {
    public var volume: String
    /// The students' folders together, as far as they are known.
    public var work: Int64
    /// The work, the archives being unpacked and the reserve.
    public var needed: Int64
    public var free: Int64
    public var measured: Int
    /// Macs whose folder could not be measured: they do not block anything.
    public var unknown: [String]
    /// The shortage is on the system disk, where the archives wait to be unpacked, not in the chosen folder.
    public var temporaryOnly = false

    public var message: String {
        var s = "Prace z \(Polish.ofComputers(measured)) zajmują około \(CollectProgress.size(work)). "
        s += temporaryOnly
            ? "Pobierane archiwa czekają na dysku „\(volume)”, a jest na nim wolne tylko \(CollectProgress.size(free))"
            : "Na dysku „\(volume)” jest wolne tylko \(CollectProgress.size(free))"
        s += ", a potrzeba około \(CollectProgress.size(needed)) (razem z miejscem na rozpakowanie i zapasem)."
        if !unknown.isEmpty { s += " Nie udało się sprawdzić: \(unknown.joined(separator: ", "))." }
        return s
    }
}

public enum CollectSpace {
    /// Left free on the disk after the collection.
    public static let reserve: Int64 = 2_000_000_000
    /// One Mac's folder is measured for at most this long; then its size is unknown.
    public static let timeout: TimeInterval = 20

    /// Compares the measured sizes with the free space where the work goes (`folder`) and where the archives wait
    /// (`temporary`). `parallel` Macs are collected at once, each with an archive at most as large as its folder. nil:
    /// enough space, or nothing is known.
    public static func shortage(sizes: [(name: String, bytes: Int64?)], folder: URL, parallel: Int,
                                temporary: URL = FileManager.default.temporaryDirectory,
                                disk: DiskSpace = .live) -> SpaceShortage? {
        let known = sizes.compactMap(\.bytes)
        let work = known.reduce(0, +)
        guard work > 0 else { return nil }
        let archives = known.sorted(by: >).prefix(max(1, parallel)).reduce(0, +)
        let unknown = sizes.filter { $0.bytes == nil }.map(\.name)
        func check(_ url: URL, _ needed: Int64, temporaryOnly: Bool) -> SpaceShortage? {
            guard let free = disk.available(at: url), free < needed else { return nil }
            return SpaceShortage(volume: DiskSpace.volumeName(url), work: work, needed: needed, free: free,
                                 measured: known.count, unknown: unknown, temporaryOnly: temporaryOnly)
        }
        if sameVolume(folder, temporary) { return check(folder, work + archives + reserve, temporaryOnly: false) }
        return check(folder, work + reserve, temporaryOnly: false) ?? check(temporary, archives + reserve, temporaryOnly: true)
    }

    private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        func device(_ u: URL) -> Int? {
            (try? FileManager.default.attributesOfItem(atPath: DiskSpace.existing(u).path))?[.systemNumber] as? Int
        }
        return device(a) == device(b)
    }

    static func parse(_ output: String) -> Int64? {
        output.split(whereSeparator: \.isNewline).last { $0.hasPrefix("CMCR-SIZE ") }
            .flatMap { Int64($0.dropFirst("CMCR-SIZE ".count)) }.map { $0 * 1024 }
    }

    /// Measures what `sources` gives for every Mac, all at once (up to 16), nil where that failed or took too long.
    public static func measure(_ sources: @escaping @Sendable (UUID) -> [LessonSource],
                               on hosts: [(machine: Machine, password: String?)], asRoot: Bool,
                               options: CollectOptions, settings: SSHSettings, handle: ProcessHandle? = nil) async -> [UUID: Int64] {
        await forEach(hosts) { host in
            var total: Int64 = 0
            for s in sources(host.machine.id) {
                let r = await SSH.run(Scripts.folderSize(source: s.path, asRoot: asRoot, options: s.options(options)),
                                      on: host.machine, password: host.password, settings: settings, timeout: timeout,
                                      handle: handle)
                guard r.succeeded, let size = parse(r.stdoutText) else { return (host.machine.id, nil) }
                total += size
            }
            return (host.machine.id, total)
        }
    }

    /// Which of `machines` thought to be off answer now: the port probe of the status refresh, all at once. A Mac the
    /// probe cannot judge (ProxyJump) is left as it was.
    public static func answering(_ machines: [Machine],
                                 probe: @escaping @Sendable (Machine) async -> Bool?) async -> Set<UUID> {
        Set(await forEach(machines) { m in (m.id, await probe(m) == true ? true : nil) }.keys)
    }

    private static func forEach<Item: Sendable, Value: Sendable>(
        _ items: [Item], _ body: @escaping @Sendable (Item) async -> (UUID, Value?)) async -> [UUID: Value] {
        await withTaskGroup(of: (UUID, Value?).self) { group in
            var out: [UUID: Value] = [:]
            for (i, item) in items.enumerated() {
                if i >= 16, let (id, value) = await group.next() { out[id] = value }
                group.addTask { await body(item) }
            }
            for await (id, value) in group { out[id] = value }
            return out
        }
    }
}
