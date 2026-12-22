import Foundation

/// What one Mac's collected copy holds: how much, and whether any of it is the student's.
public struct CollectedWork: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable { case work, empty, onlyMaterials }

    public var files: Int
    public var bytes: Int64
    public var verdict: Verdict

    public init(files: Int, bytes: Int64, verdict: Verdict) {
        self.files = files
        self.bytes = bytes
        self.verdict = verdict
    }

    public var handedIn: Bool { verdict == .work }

    /// „12 plików, 3,4 MB”, „pusty folder”, „tylko materiały (2 pliki, 14 KB)”.
    public var text: String {
        let amount = "\(Polish.files(files)), \(CollectProgress.size(bytes))"
        switch verdict {
        case .work: return amount
        case .empty: return "pusty folder"
        case .onlyMaterials: return "tylko materiały (\(amount))"
        }
    }

    /// The folders of one Mac as one result: work in any of them is work.
    static func together(_ parts: [CollectedWork]) -> CollectedWork {
        let verdicts = parts.map(\.verdict)
        return CollectedWork(files: parts.reduce(0) { $0 + $1.files }, bytes: parts.reduce(0) { $0 + $1.bytes },
                             verdict: verdicts.contains(.work) ? .work : verdicts.contains(.onlyMaterials) ? .onlyMaterials : .empty)
    }

    /// `under`: the folder of the copy that the materials were put into (nil: the copy itself).
    /// The copy in `folder` (nil: the student's folder was empty), compared with the materials of the lesson start.
    static func examine(_ folder: URL?, manifest: CollectManifest?, materials: URL?, under: String? = nil) -> CollectedWork {
        guard let folder, let manifest else { return CollectedWork(files: 0, bytes: 0, verdict: .empty) }
        let files = manifest.files.filter { !MaterialsComparison.isClutter($0.path) }
        let verdict: Verdict
        if files.isEmpty {
            verdict = .empty
        } else if let materials, MaterialsComparison(materials: materials, under: under).covers(files, in: folder) {
            verdict = .onlyMaterials
        } else {
            verdict = .work
        }
        return CollectedWork(files: manifest.fileCount, bytes: manifest.bytes, verdict: verdict)
    }

    /// „Zebrano z 13 komputerów; bez pracy ucznia: imac05, imac09; nie zebrano: imac07.” `nil` marks a Mac whose work
    /// was not collected.
    public static func summary(_ results: [(name: String, work: CollectedWork?)]) -> String {
        let handedIn = results.filter { $0.work?.handedIn == true }.count
        let without = results.filter { $0.work.map { !$0.handedIn } ?? false }.map(\.name)
        let missing = results.filter { $0.work == nil }.map(\.name)
        var parts: [String] = []
        if handedIn > 0 { parts.append("zebrano z \(Polish.ofComputers(handedIn))") }
        if !without.isEmpty { parts.append("bez pracy ucznia: \(without.joined(separator: ", "))") }
        if !missing.isEmpty { parts.append("nie zebrano: \(missing.joined(separator: ", "))") }
        guard !parts.isEmpty else { return "" }
        let text = parts.joined(separator: "; ") + "."
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// Tells unchanged teacher materials from a student's work: a collected file is material when the materials folder has
/// a file with its name and content – or with the name it had before it was put beside a student's file („projekt
/// (materiały 2026-12-21).txt”, see `Scripts.keepProgram`). Anything that cannot be compared counts as work.
struct MaterialsComparison {
    let root: URL
    /// Paths below `root` by their comparable form (NFC, lower case – as the file systems of both Macs match names).
    private let index: [String: String]

    static func isClutter(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name == ".DS_Store" || name == ".localized" || name.hasPrefix("._")
    }

    private static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    init(materials: URL, under: String? = nil) {
        root = materials
        var index: [String: String] = [:]
        if let e = FileManager.default.enumerator(atPath: materials.path) {
            while let rel = e.nextObject() as? String {
                guard let type = e.fileAttributes?[.type] as? FileAttributeType, type != .typeDirectory else { continue }
                index[Self.key(under.map { $0 + "/" + rel } ?? rel)] = rel
            }
        }
        self.index = index
    }

    private static let label = try! NSRegularExpression(
        pattern: #"^(.+) \(materiały \d{4}-\d{2}-\d{2}(?: \d+)?\)((?:\.tar)?\.[^.\s]{1,16})?$"#)

    /// `name` without the label of materials put beside a student's file; nil when it has none.
    static func withoutLabel(_ name: String) -> (base: String, ext: String)? {
        let s = name.precomposedStringWithCanonicalMapping
        guard let m = label.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let base = Range(m.range(at: 1), in: s) else { return nil }
        return (String(s[base]), Range(m.range(at: 2), in: s).map { String(s[$0]) } ?? "")
    }

    /// The material a collected path may be: its own path, or the one it had before a label was added to a component.
    private func original(_ path: String) -> [String] {
        let parts = path.split(separator: "/").map(String.init)
        var found = [Self.key(path)].compactMap { index[$0] }
        for (i, part) in parts.enumerated() {
            guard let (base, ext) = Self.withoutLabel(part) else { continue }
            let head = parts[..<i].map { $0 + "/" }.joined(), tail = parts[(i + 1)...].map { "/" + $0 }.joined()
            if let hit = index[Self.key(head + base + ext + tail)] {
                found.append(hit)
            } else if part.utf8.count > 240 {
                // The end of a very long name was cut to make room for the label.
                let start = Self.key(head + base), end = Self.key(ext + tail)
                found += index.filter { $0.key.hasPrefix(start) && $0.key.hasSuffix(end) }.map(\.value)
            }
        }
        return found
    }

    /// Whether every one of `files` in the collected copy is unchanged material. Stops at the first that is not;
    /// names and sizes are checked for all files before any content is read.
    func covers(_ files: [CollectedFile], in folder: URL) -> Bool {
        guard !index.isEmpty else { return false }
        let fm = FileManager.default
        var pairs: [(copy: String, originals: [String])] = []
        for f in files {
            let same = original(f.path).map { root.appendingPathComponent($0).path }.filter { path in
                guard let a = try? fm.attributesOfItem(atPath: path), let type = a[.type] as? FileAttributeType else { return false }
                if f.isLink { return type == .typeSymbolicLink }
                return type == .typeRegular && (a[.size] as? NSNumber)?.int64Value == f.size
            }
            if same.isEmpty { return false }
            pairs.append((folder.appendingPathComponent(f.path).path, same))
        }
        // contentsEqual compares links by their target and files byte by byte.
        return pairs.allSatisfy { copy, originals in originals.contains { fm.contentsEqual(atPath: copy, andPath: $0) } }
    }
}

/// Which materials a Mac got at the start of its last lesson, so that its end can tell them from the student's work –
/// also when the app was restarted meanwhile, or cmcrctl ends the lesson.
public struct SentMaterials: Codable, Equatable, Sendable {
    public var machineID: UUID
    public var folder: String
    public var date: Date

    public init(machineID: UUID, folder: String, date: Date) {
        self.machineID = machineID
        self.folder = folder
        self.date = date
    }
}

public typealias SentMaterialsStore = SharedListStore<SentMaterials>

public extension SharedListStore where Element == SentMaterials {
    static var shared: SentMaterialsStore { at(ConfigStore.directory) }

    static func at(_ directory: URL) -> SentMaterialsStore {
        SentMaterialsStore(url: directory.appendingPathComponent("lesson-materials.json"), title: "Materiały ostatnich zajęć")
    }

    func sent(to id: UUID, folder: String, date: Date) {
        update { list in
            list.removeAll { $0.machineID == id }
            list.append(SentMaterials(machineID: id, folder: folder, date: date))
        }
    }

    func folder(for id: UUID) -> URL? {
        load().last { $0.machineID == id }.map { URL(fileURLWithPath: $0.folder, isDirectory: true) }
    }
}

/// What lessons remember between their start and end; the routines keep nothing without it (tests).
public struct LessonMemory: Sendable {
    public var outstanding: OutstandingStore
    public var materials: SentMaterialsStore
    public var started: StartedLessonStore
    public var prepared: PreparedDesktopStore

    public init(directory: URL) {
        outstanding = .at(directory)
        materials = .at(directory)
        started = .at(directory)
        prepared = .at(directory)
    }

    public static var shared: LessonMemory { LessonMemory(directory: ConfigStore.directory) }

    /// Reads the lists and says which of them are damaged: the first change of such a list replaces the file.
    public func damage() -> [String] {
        _ = (outstanding.load(), materials.load(), started.load(), prepared.load())
        return ConfigStore.issues(with: [outstanding.url, materials.url, started.url, prepared.url])
    }
}
