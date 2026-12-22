import Foundation
import Testing
@testable import CMCRCore

/// Collecting work at the end of a lesson must not lose anybody's work.
@Suite struct CollectDestinationTests {
    /// The folder chosen in Pliki applies to the end of the lesson; settings that never chose one keep theirs.
    @Test func theFolderChosenInPlikiIsUsedByTheEndOfTheLesson() {
        var settings = AppSettings()
        settings.localFolder = "/tmp/cmcr"
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let old = LessonPlan.end(LessonEndConfig(), settings: settings, date: date)
        #expect(old.collectFolder?.deletingLastPathComponent().path == "/tmp/cmcr/zebrane")
        #expect(LessonPlan.end(LessonEndConfig(), settings: settings, collectBase: FilesPreferences().collectBase(settings),
                               date: date).collectFolder == old.collectFolder)
        var prefs = FilesPreferences()
        prefs.collectFolder = "/Volumes/Dysk/prace"
        let chosen = LessonPlan.end(LessonEndConfig(), settings: settings, collectBase: prefs.collectBase(settings), date: date)
        #expect(chosen.collectFolder?.deletingLastPathComponent().path == "/Volumes/Dysk/prace")
        #expect(chosen.collectFolder?.lastPathComponent == old.collectFolder?.lastPathComponent)
    }
}

/// Results of the attempts, handed out one after another; counts them.
private final class Attempts: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [CommandResult]
    private(set) var count = 0
    init(_ results: [CommandResult]) { self.results = results }
    func next() -> CommandResult {
        lock.lock(); defer { lock.unlock() }
        count += 1
        return results.count > 1 ? results.removeFirst() : results[0]
    }
}

@Suite struct CollectRetryTests {
    static let lost = CommandResult(exitCode: 255, started: true)
    static let ok = CommandResult(exitCode: 0, started: true, endCode: 0)
    let retry = CollectRetry(attempts: 2, pause: 0, whenUnreachable: true)

    @Test func aLostConnectionIsRepeatedAtMostTwice() async {
        let second = Attempts([Self.lost, Self.ok])
        #expect(await retry.run(handle: nil, onOutput: nil) { second.next() }.succeeded)
        #expect(second.count == 2)
        let never = Attempts([Self.lost])
        #expect(await !retry.run(handle: nil, onOutput: nil) { never.next() }.succeeded)
        #expect(never.count == 3)
    }

    @Test func otherFailuresAreNotRepeated() async {
        let failures = [
            CommandResult(exitCode: 2, stderr: Data("Brak folderu: /x".utf8), started: true, endCode: 2),
            CommandResult(exitCode: 255, started: true, endCode: 255),
            CommandResult(exitCode: 255, stderr: Data("admin@x: Permission denied (publickey).".utf8)),
            CommandResult(exitCode: 255, stderr: Data("ssh: connect to host x port 22: Connection refused".utf8)),
            CommandResult.cancelledResult,
        ]
        for f in failures {
            let a = Attempts([f])
            _ = await retry.run(handle: nil, onOutput: nil) { a.next() }
            #expect(a.count == 1, "\(f.stderrText)")
        }
        let full = Attempts([Self.lost])
        _ = await retry.run(handle: nil, onOutput: nil, stop: { true }) { full.next() }
        #expect(full.count == 1)
    }

    /// Only the end of a lesson waits for a Mac that does not answer at all.
    @Test func anUnreachableMacIsRepeatedOnlyInALesson() {
        let off = CommandResult(exitCode: 255, stderr: Data("ssh: connect to host x port 22: No route to host".utf8))
        #expect(CollectRetry.lesson.covers(off))
        #expect(!CollectRetry.standard.covers(off))
        #expect(CollectRetry.standard.covers(Self.lost))
    }

    @Test func cancellingEndsThePauseWithoutAnotherAttempt() async {
        let handle = ProcessHandle()
        let a = Attempts([Self.lost])
        let r = await CollectRetry(attempts: 2, pause: 3600).run(handle: handle, onOutput: { _, _ in handle.cancel() }) { a.next() }
        #expect(r.cancelled)
        #expect(a.count == 1)
    }
}

@Suite struct DiskSpaceTests {
    @Test func aFullDiskIsNotReportedAsAConnectionProblem() {
        let dir = FileManager.default.temporaryDirectory
        let lost = CommandResult(exitCode: 255, started: true)
        #expect(DiskSpace { _ in 0 }.isFull(at: dir, after: lost))
        #expect(!DiskSpace { _ in 50_000_000_000 }.isFull(at: dir, after: lost))
        #expect(!DiskSpace { _ in nil }.isFull(at: dir, after: lost))
        let tar = CommandResult(exitCode: 1, stderr: Data("tar: a.txt: Write failed: No space left on device".utf8))
        #expect(DiskSpace { _ in 50_000_000_000 }.isFull(at: dir, after: tar))
        #expect(!DiskSpace { _ in 0 }.isFull(at: dir, after: CommandResult(exitCode: 0)))
        #expect(CollectOutcome(result: DiskSpace.fullFailure(at: dir)).problem.contains("zabrakło miejsca"))
        #expect(DiskSpace.isFull(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                         userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])))
    }

    /// The folder of the next collection does not exist yet: its volume is that of the nearest existing folder.
    @Test func freeSpaceIsReadFromTheNearestExistingFolder() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nie-ma-\(UUID().uuidString)/a/b")
        #expect(DiskSpace.existing(missing).path == DiskSpace.existing(FileManager.default.temporaryDirectory).path)
        #expect((DiskSpace.live.available(at: missing) ?? 0) > 0)
        #expect(DiskSpace { _ in 0 }.available(at: URL(fileURLWithPath: "/dev/null/x")) == nil)
    }
}

/// A failed collection leaves the Mac as it is: nothing cleaned, nobody logged out, nothing switched off.
@Suite struct FailedCollectionTests {
    @Test func aFailedCollectionSkipsCleaningLogoutAndPower() async {
        var end = LessonEndConfig()
        end.warn = false
        end.quitApps = false
        end.collect = true
        end.cleanShared = true
        end.cleanDownloads = true
        end.logout = true
        end.power = .shutdown
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let plan = LessonPlan.end(end, settings: AppSettings(), collectBase: folder.path)
        #expect(plan.steps == [.collect, .cleanShared, .cleanDownloads, .logout, .shutdown])
        // Nothing listens on port 1: refused at once.
        let m = Machine(name: "imac05", address: "127.0.0.1", user: "nikt" + UUID().uuidString.prefix(8).lowercased(), port: 1)
        let states = Locked([Int: StepState]())
        let r = await LessonRunner.run(plan, on: .init(machine: m, password: nil, macs: []),
                                       ssh: SSHSettings(askpassPath: "/usr/bin/false"), materials: nil,
                                       onStep: { i, s in states.withValue { $0[i] = s } })
        #expect(!r.succeeded)
        let all = states.withValue { $0 }
        if case .failed = all[0] {} else { Issue.record("zbieranie: \(String(describing: all[0]))") }
        for i in 1...2 { #expect(all[i] == .skipped("nie zebrano prac – folder pozostawiono")) }
        for i in 3...4 { #expect(all[i] == .skipped("nie zebrano prac – komputer zostawiono włączony")) }
    }
}

/// A folder of its own for each test.
private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ files: [String: String], in root: URL) throws {
    for (path, text) in files {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}

@Suite struct OutstandingWorkTests {
    let a = Machine(name: "imac05", address: "imac05.invalid", user: "admin")
    let b = Machine(name: "imac09", address: "imac09.invalid", user: "admin")

    func plan(_ label: String, _ time: TimeInterval) -> LessonPlan {
        var end = LessonEndConfig()
        end.collect = true
        end.collectLabel = label
        return LessonPlan.end(end, settings: AppSettings(), collectBase: "/tmp/zebrane", date: Date(timeIntervalSince1970: time))
    }

    @Test func entriesArePersistedPrivatelyAndGoWhenTheFolderIsCollected() throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OutstandingStore.at(dir)
        #expect(store.load().isEmpty)
        #expect(store.add([a, b], plan: plan("3A", 1_790_000_000), reason: "brak połączenia") == nil)
        // The same lesson again (a retry): one entry with the new reason.
        store.add([a], plan: plan("3A", 1_790_000_000), reason: "Brak folderu")
        store.add([a], plan: plan("2B", 1_790_100_000), reason: "x")
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let list = OutstandingStore.at(dir).load()
        #expect(list.count == 3)
        #expect(list.filter { $0.label == "3A" && $0.machineID == a.id }.map(\.reason) == ["Brak folderu"])
        #expect(list.first?.folder.hasPrefix("/tmp/zebrane/") == true)
        #expect(list.first?.source == AppSettings().studentFolder)
        #expect(store.collected(a.id, source: "/inny/folder").isEmpty)
        #expect(store.collected(a.id, source: AppSettings().studentFolder).count == 2)
        #expect(store.load().map(\.machineName) == ["imac09"])
        store.remove(Set(store.load().map(\.id)))
        #expect(store.load().isEmpty)
    }

    @Test func aDamagedFileIsKeptAndItsValidEntriesAreUsed() throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OutstandingStore.at(dir)
        store.add([a], plan: plan("3A", 1_790_000_000), reason: "x")
        var text = try String(contentsOf: store.url, encoding: .utf8)
        text = String(text.dropLast(1)) + ", {\"machineName\": 5}]"
        try Data(text.utf8).write(to: store.url)
        #expect(store.load().map(\.machineName) == ["imac05"])
        try Data("{popsute".utf8).write(to: store.url)
        #expect(store.load().isEmpty)
        store.add([b], plan: plan("3A", 1_790_000_000), reason: "x")
        #expect(store.load().map(\.machineName) == ["imac09"])
        let copies = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".bak") }
        #expect(copies.count == 2)
    }

    @Test func writersDoNotUndoEachOther() async throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plan = plan("3A", 1_790_000_000)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    OutstandingStore.at(dir).add([Machine(name: "imac\(i)", address: "x.invalid", user: "a")], plan: plan, reason: "x")
                }
            }
        }
        #expect(OutstandingStore.at(dir).load().count == 20)
    }

    @Test func aMacThatAnsweredTooLateIsLeftAloneUnlessItIsEmpty() {
        func why(_ out: String, code: Int32 = 0) -> String? {
            OutstandingWork.lateReason(CommandResult(exitCode: code, stdout: Data(out.utf8)), unwarned: true)
        }
        #expect(why("console=\nsessions=\n") == nil)
        #expect(why("console=uczen\nsessions=uczen\n")?.hasSuffix("a ktoś jest na nim zalogowany") == true)
        #expect(why("console=\nsessions=uczen\n")?.hasSuffix("a ktoś jest na nim zalogowany") == true)      // in the background
        // Failed, or cut short before it said who is there.
        for unknown in [why("console=\nsessions=\n", code: 255), why("name=imac01\n"), why("")] {
            #expect(unknown?.hasSuffix("a nie udało się sprawdzić, czy ktoś jest zalogowany") == true)
        }
    }

    /// A Mac whose work was not collected gets on the list by itself.
    @Test func aFailedCollectionOfALessonIsRemembered() async throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var plan = plan("3A", 1_790_000_000)
        plan.steps = [.collect]
        plan.collectFolder = dir.appendingPathComponent("zebrane/x")
        let m = Machine(name: "imac05", address: "127.0.0.1", user: "nikt" + UUID().uuidString.prefix(8).lowercased(), port: 1)
        let memory = LessonMemory(directory: dir)
        _ = await LessonRunner.run(plan, on: .init(machine: m, password: nil, macs: []),
                                   ssh: SSHSettings(askpassPath: "/usr/bin/false"), materials: nil, memory: memory)
        let entry = try #require(memory.outstanding.load().first)
        #expect(entry.machineID == m.id && entry.folder == plan.collectFolder?.path && !entry.reason.isEmpty)
    }
}

@Suite struct CollectedWorkTests {
    func work(_ files: [String: String], materials: [String: String]?) throws -> CollectedWork {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("kopia"), source = dir.appendingPathComponent("materiały")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try write(files, in: copy)
        if let materials { try write(materials, in: source) }
        return CollectedWork.examine(copy, manifest: Operations.collectManifest(copy), materials: materials == nil ? nil : source)
    }

    @Test func unchangedMaterialsAreNotAStudentsWork() throws {
        let materials = ["projekt.txt": "materiał", "Lekcja 1/zadanie ą.txt": "zadanie", "dane.tar.gz": "abc", "Makefile": "all:"]
        #expect(try work(materials, materials: materials).verdict == .onlyMaterials)
        // Some of them removed, the Finder's files, versions put beside a file (also inside a folder and a second time).
        #expect(try work(["Lekcja 1/zadanie ą.txt": "zadanie", ".DS_Store": "x", "._projekt.txt": "y"], materials: materials).verdict
                == .onlyMaterials)
        #expect(try work(["projekt (materiały 2026-12-21).txt": "materiał", "Makefile (materiały 2026-12-21 2)": "all:",
                          "dane (materiały 2026-12-21).tar.gz": "abc", "Lekcja 1 (materiały 2026-12-21)/zadanie ą.txt": "zadanie"],
                         materials: materials).verdict == .onlyMaterials)
    }

    @Test func changedOrNewFilesAreWork() throws {
        let materials = ["projekt.txt": "materiał", "Lekcja 1/zadanie.txt": "zadanie"]
        #expect(try work(["projekt.txt": "Materiał"], materials: materials).handedIn)          // the same size
        #expect(try work(["projekt.txt": "praca", "projekt (materiały 2026-12-21).txt": "materiał"], materials: materials).handedIn)
        #expect(try work(["projekt.txt": "materiał", "moje.txt": "x"], materials: materials).handedIn)
        #expect(try work(["projekt.txt": "materiał"], materials: nil).handedIn)
        #expect(try work(["projekt.txt": "materiał"], materials: [:]).handedIn)
    }

    @Test func aLongNameCutForTheLabelIsStillMaterial() throws {
        let name = String(repeating: "ą", count: 120)                                     // 240 bytes + .txt
        let cut = String(repeating: "ą", count: 113) + " (materiały 2026-12-21).txt"
        #expect(try work([cut: "materiał"], materials: [name + ".txt": "materiał"]).verdict == .onlyMaterials)
    }

    @Test func emptyFoldersHoldNoWork() throws {
        #expect(try work([".DS_Store": "x"], materials: nil).verdict == .empty)
        #expect(CollectedWork.examine(nil, manifest: nil, materials: nil).verdict == .empty)
        #expect(CollectedWork(files: 0, bytes: 0, verdict: .empty).text == "pusty folder")
    }

    @Test func theSummaryNamesTheMacsWithoutWork() {
        let w = CollectedWork(files: 2, bytes: 10, verdict: .work), e = CollectedWork(files: 0, bytes: 0, verdict: .empty)
        #expect(CollectedWork.summary([("imac01", w), ("imac05", e), ("imac02", w), ("imac09", e)])
                == "Zebrano z 2 komputerów; bez pracy ucznia: imac05, imac09.")
        #expect(CollectedWork.summary([("imac01", w), ("imac07", nil)]) == "Zebrano z 1 komputera; nie zebrano: imac07.")
        #expect(CollectedWork.summary([("imac05", e)]) == "Bez pracy ucznia: imac05.")
    }

    @Test func theMaterialsOfTheLastLessonAreRemembered() throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        SentMaterialsStore.at(dir).sent(to: id, folder: "/a", date: Date())
        SentMaterialsStore.at(dir).sent(to: id, folder: "/b", date: Date())
        #expect(SentMaterialsStore.at(dir).folder(for: id)?.path == "/b")
        #expect(SentMaterialsStore.at(dir).folder(for: UUID()) == nil)
    }
}

@Suite struct CollectSpaceTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zebrane-\(UUID().uuidString)")
    let gb: Int64 = 1_000_000_000

    @Test func theSizeIsComparedWithTheFreeSpaceAndAReserve() throws {
        let sizes: [(name: String, bytes: Int64?)] = [("imac01", 10 * gb), ("imac02", 5 * gb), ("imac03", 1 * gb), ("imac04", nil)]
        // 16 GB of work, two archives at once (15 GB) and the reserve (2 GB).
        #expect(CollectSpace.shortage(sizes: sizes, folder: folder, parallel: 2, disk: DiskSpace { _ in 33 * 1_000_000_000 }) == nil)
        let s = try #require(CollectSpace.shortage(sizes: sizes, folder: folder, parallel: 2, disk: DiskSpace { _ in 32 * 1_000_000_000 }))
        #expect(s.needed == 33 * gb && s.work == 16 * gb && s.unknown == ["imac04"])
        #expect(s.message.contains("Prace z 3 komputerów zajmują około 16 GB"))
        #expect(s.message.contains("wolne tylko 32 GB"))
        #expect(s.message.contains("Nie udało się sprawdzić: imac04"))
    }

    @Test func unknownSizesAndSpaceDoNotBlock() {
        #expect(CollectSpace.shortage(sizes: [("imac01", nil)], folder: folder, parallel: 2, disk: DiskSpace { _ in 0 }) == nil)
        #expect(CollectSpace.shortage(sizes: [("imac01", gb)], folder: folder, parallel: 2, disk: DiskSpace { _ in nil }) == nil)
        #expect(CollectSpace.parse("CMCR-SIZE 12\n") == Int64(12_288))
        #expect(CollectSpace.parse("śmieci") == nil)
    }

    @Test func onlyMacsThatAnswerNowAreTakenBack() async {
        let on = Machine(name: "a", address: "a.invalid", user: "x"), off = Machine(name: "b", address: "b.invalid", user: "x")
        let unsure = Machine(name: "c", address: "c.invalid", user: "x")
        let answers: [UUID: Bool] = [on.id: true, off.id: false]
        #expect(await CollectSpace.answering([on, off, unsure]) { answers[$0.id] } == [on.id])
    }
}
