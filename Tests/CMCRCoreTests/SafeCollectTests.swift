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
