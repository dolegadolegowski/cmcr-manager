import Foundation
import Testing
@testable import CMCRCore

// Upload progress (lab request „upload”): byte counter, speed, time left, Polish texts, the stdin feeder of
// ProcessRunner and the ssh receive script that replaced scp. The transfer itself is covered end to end by
// Tests/e2e/suites/lab-upload.sh.

/// A clock the test moves by hand.
private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now: TimeInterval = 1_000
    func advance(_ s: TimeInterval) { lock.withLock { now += s } }
    var read: TransferMeter.Clock { { [self] in lock.withLock { now } } }
}

private let MB: Int64 = 1_000_000

struct LabUploadTextTests {
    @Test func sizesAreFormattedInPolishWithBase1000() {
        #expect(TransferText.bytes(0) == "0 B")
        #expect(TransferText.bytes(950) == "950 B")
        #expect(TransferText.bytes(950_000) == "950 KB")
        #expect(TransferText.bytes(999_700) == "1 MB")
        #expect(TransferText.bytes(8_388_608) == "8,4 MB")
        #expect(TransferText.bytes(45_200_000) == "45,2 MB")
        #expect(TransferText.bytes(12_000_000) == "12 MB")
        #expect(TransferText.bytes(120_000_000) == "120 MB")
        #expect(TransferText.bytes(1_200_000_000) == "1,2 GB")
        #expect(TransferText.rate(11_300_000) == "11,3 MB/s")
    }

    @Test func timesLeftAreShortAndPolish() {
        #expect(TransferText.eta(7) == "ok. 7 s")
        #expect(TransferText.eta(65) == "ok. 1 min 05 s")
        #expect(TransferText.eta(80) == "ok. 1 min 20 s")
        #expect(TransferText.duration(3_900) == "1 h 05 min")
    }

    @Test func sendingLineHasBytesPercentSpeedAndTimeLeft() {
        let p = TransferProgress(phase: .sending, sent: 45_200_000, total: 120 * MB, bytesPerSecond: 11_300_000, eta: 7)
        #expect(p.shortText == "45,2 MB z 120 MB · 38% · 11,3 MB/s · ok. 7 s")
        let early = TransferProgress(phase: .sending, sent: 1 * MB, total: 120 * MB)
        #expect(early.shortText == "1 MB z 120 MB · 1%")
        #expect(TransferProgress(phase: .finishing, sent: 120 * MB, total: 120 * MB).shortText == "Kończenie przesyłania…")
        #expect(TransferProgress.packing(1_200_000_000).shortText == "Pakowanie… 1,2 GB")
        #expect(TransferProgress.packing(0).shortText == "Pakowanie…")
    }

    @Test func finishedLineHasTheAverageSpeed() {
        let p = TransferProgress(phase: .done(elapsed: 11), sent: 120 * MB, total: 120 * MB, bytesPerSecond: 10_900_000)
        #expect(p.finishedLine == "✔ Wysłano 120 MB w 11 s (10,9 MB/s)")
    }

    @Test func fractionIsClampedAndNeverFullBeforeTheEnd() {
        #expect(TransferProgress(phase: .sending, sent: 5, total: 0).fraction == 0)
        #expect(TransferProgress(phase: .sending, sent: 50, total: 10).fraction == 1)
        #expect(TransferProgress(phase: .sending, sent: 999, total: 1_000).percent == 99)
        #expect(TransferProgress(phase: .sending, sent: 1_000, total: 1_000).percent == 100)
    }
}

struct LabUploadMeterTests {
    @Test func speedIsMeasuredOverTheWindow() throws {
        let clock = FakeClock()
        let meter = TransferMeter(total: 100 * MB, interval: 0.25, window: 3, clock: clock.read)
        var last: TransferProgress?
        for i in 0...5 {
            if let p = meter.record(sent: Int64(i) * 10 * MB) { last = p }
            clock.advance(1)
        }
        let p = try #require(last)
        #expect(p.sent == 50 * MB)
        #expect(abs((p.bytesPerSecond ?? 0) - 10_000_000) < 1)
        #expect(p.eta == 5)
        // A slower link: after the window only the new rate counts.
        for i in 1...5 {
            if let q = meter.record(sent: 50 * MB + Int64(i) * 2 * MB) { last = q }
            clock.advance(1)
        }
        #expect(abs((last?.bytesPerSecond ?? 0) - 2_000_000) < 1)
    }

    @Test func noSpeedBeforeHalfASecond() {
        let clock = FakeClock()
        let meter = TransferMeter(total: 10 * MB, clock: clock.read)
        let first = meter.record(sent: MB)
        #expect(first?.bytesPerSecond == nil)
        #expect(first?.eta == nil)
        clock.advance(0.3)
        #expect(meter.record(sent: 2 * MB)?.bytesPerSecond == nil)
    }

    @Test func snapshotsAreThrottledButTheLastByteIsAlwaysReported() {
        let clock = FakeClock()
        let meter = TransferMeter(total: 1_000, interval: 0.25, clock: clock.read)
        var emitted = 0
        for i in 1...100 {
            if meter.record(sent: Int64(i)) != nil { emitted += 1 }
            clock.advance(0.002)
        }
        #expect(emitted == 1)
        let end = meter.record(sent: 1_000)
        #expect(end?.phase == .finishing)
        #expect(meter.record(sent: 1_000) == nil)
    }

    @Test func restartStartsFromZero() {
        let clock = FakeClock()
        let meter = TransferMeter(total: 10 * MB, clock: clock.read)
        _ = meter.record(sent: 5 * MB)
        clock.advance(1)
        meter.restart()
        let p = meter.record(sent: MB)
        #expect(p?.sent == MB)
        #expect(p?.bytesPerSecond == nil)
    }

    @Test func finishGivesTheAverageSpeed() {
        let clock = FakeClock()
        let meter = TransferMeter(total: 20 * MB, clock: clock.read)
        _ = meter.record(sent: 0)
        clock.advance(4)
        _ = meter.record(sent: 20 * MB)
        let done = meter.finish()
        #expect(done.phase == .done(elapsed: 4))
        #expect(done.bytesPerSecond == 5_000_000)
        #expect(done.finishedLine == "✔ Wysłano 20 MB w 4 s (5 MB/s)")
    }

    @Test func totalsCountQueuedHostsWithTheArchiveSize() {
        let entries: [TransferProgress?] = [
            TransferProgress(phase: .sending, sent: 30 * MB, total: 100 * MB, bytesPerSecond: 10_000_000),
            TransferProgress(phase: .sending, sent: 10 * MB, total: 100 * MB, bytesPerSecond: 5_000_000),
            TransferProgress(phase: .done(elapsed: 9), sent: 100 * MB, total: 100 * MB, bytesPerSecond: 11_000_000),
            nil,
        ]
        let t = TransferTotals(entries, hosts: 4)
        #expect(t.total == 400 * MB)
        #expect(t.sent == 140 * MB)
        #expect(t.bytesPerSecond == 15_000_000)
        #expect(t.eta == 18)       // 17,3 s rounded up: never „ok. 0 s” before the end
        #expect(t.active == 2)
        #expect(t.done == 1)
        #expect(t.summary == "Wysłano 140 MB z 400 MB (35%) · łącznie 15 MB/s · ok. 18 s")
    }

    @Test func statusLineForOneAndForManyHosts() {
        let p = TransferProgress(phase: .sending, sent: 45_200_000, total: 120 * MB, bytesPerSecond: 11_300_000, eta: 7)
        #expect(TransferText.statusLine([("imac03", p)], hostCount: 1, width: 120)
                == "↑ imac03  45,2 MB z 120 MB (38%) · 11,3 MB/s · ok. 7 s")
        let many = (1...6).map { ("imac0\($0)", TransferProgress(phase: .sending, sent: 200 * MB, total: 600 * MB,
                                                                   bytesPerSecond: 6_400_000)) }
        let line = TransferText.statusLine(many, hostCount: 12, width: 200) ?? ""
        #expect(line.hasPrefix("↑ 6 z 12 komputerów · 1,2 GB z 7,2 GB (17%) · 38,4 MB/s · ok. "))
        #expect(TransferText.statusLine([], hostCount: 3, width: 80) == nil)
        // „z” takes the genitive: „1 z 3 komputerów”, not „1 z 3 komputery”.
        #expect(TransferText.statusLine([("imac01", p)], hostCount: 3, width: 200)?.hasPrefix("↑ 1 z 3 komputerów · ") == true)
    }

    @Test func statusLineNeverWrapsAndEscapesNames() {
        let p = TransferProgress(phase: .sending, sent: 1, total: 2)
        let line = TransferText.statusLine([("zła\u{1B}]0;nazwa\u{7}", p)], hostCount: 1, width: 20) ?? ""
        #expect(line.count <= 19)
        #expect(!line.contains("\u{1B}"))
        #expect(line.hasSuffix("…"))
    }
}

/// Byte counts reported by the feeder, from its thread.
private final class Counts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    func add(_ n: Int64) { lock.withLock { values.append(n) } }
    var all: [Int64] { lock.withLock { values } }
}

/// One period of the test pattern: byte i is bits 7–14 of i × 2654435761, which depend only on i mod 2^15. Built once;
/// files are copies of it, byte for byte the same as filling every byte – a per-byte loop over 8–16 MB in a debug
/// build held a test thread for seconds on a CI runner.
private let labPatternBlock: Data = {
    var block = Data(count: 1 << 15)
    block.withUnsafeMutableBytes { buf in
        for i in 0..<buf.count { buf[i] = UInt8(truncatingIfNeeded: (i &* 2_654_435_761) >> 7) }
    }
    return block
}()

private func labTemporaryFile(bytes: Int) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-labupload-\(UUID().uuidString)")
    var data = Data(capacity: bytes)
    while data.count + labPatternBlock.count <= bytes { data.append(labPatternBlock) }
    data.append(labPatternBlock.prefix(bytes - data.count))
    try data.write(to: url)
    return url
}

@Suite(.serialized)
struct LabUploadStdinStreamTests {
    @Test func prefixAndFileArriveByteForByteWithAMonotonicCount() async throws {
        let size = 5 * 1_024 * 1_024 + 123
        let file = try labTemporaryFile(bytes: size)
        let out = file.appendingPathExtension("out")
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: out) }
        let counts = Counts()
        let r = await ProcessRunner.run("/bin/sh", ["-c", "IFS= read -r x; [ \"$x\" = haslo ] || exit 9; cat"],
                                        stdinStream: StdinStream(prefix: Data("haslo\n".utf8), file: file,
                                                                 onWritten: { counts.add($0) }),
                                        stdoutFile: out, timeout: 60)
        #expect(r.exitCode == 0)
        #expect(try Data(contentsOf: out) == (try Data(contentsOf: file)))
        let seen = counts.all
        #expect(seen.count > 1)                                  // chunked, not one write
        #expect(seen == seen.sorted())
        #expect(seen.last == Int64(size))
    }

    @Test func aChildThatDoesNotReadDoesNotHangTheFeeder() async throws {
        let file = try labTemporaryFile(bytes: 8 * 1_024 * 1_024)
        defer { try? FileManager.default.removeItem(at: file) }
        let r = await ProcessRunner.run("/usr/bin/true", [], stdinStream: StdinStream(file: file), timeout: 30)
        #expect(r.exitCode == 0)
        #expect(!r.timedOut)   // a hung feeder ends in the timeout; no wall-time bound, which a busy CI run breaks
    }

    @Test func cancellingStopsTheFeederAndTheChild() async throws {
        let size = 16 * 1_024 * 1_024
        let file = try labTemporaryFile(bytes: size)
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = ProcessHandle()
        let counts = Counts()
        // The child reads slowly: the pipe fills and the feeder blocks until the cancel ends the child.
        let task = Task {
            await ProcessRunner.run("/bin/sh", ["-c", "while :; do head -c 65536 >/dev/null || exit; sleep 0.05; done"],
                                    stdinStream: StdinStream(file: file, onWritten: { counts.add($0) }),
                                    timeout: 60, handle: handle)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        handle.cancel()
        let r = await task.value
        #expect(r.cancelled)
        #expect((counts.all.last ?? 0) < Int64(size))
    }

    @Test func aMissingFileClosesStdinAfterThePrefix() async {
        let r = await ProcessRunner.run("/bin/cat", [], stdinStream: StdinStream(
            prefix: Data("tylko-prefiks\n".utf8), file: URL(fileURLWithPath: "/nonexistent/cmcr-\(UUID().uuidString)")),
            timeout: 30)
        #expect(r.exitCode == 0)
        #expect(r.stdoutText == "tylko-prefiks\n")
    }
}

/// The receiving side of an upload, run here with bash exactly as the iMac runs it (the whole wrapper).
@Suite(.serialized)
struct LabUploadReceiveTests {
    private func receive(_ target: UploadTarget, expected: Int64, sending file: URL) async -> CommandResult {
        let script = Scripts.receiveUpload(dir: target.dir, expectedBytes: expected)
        return await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", script.render()],
                                       environment: ["BASH_ENV": ""],
                                       stdinStream: StdinStream(prefix: Data("\n".utf8), file: file), timeout: 60)
    }

    private func mode(_ path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func uploadTargetsArePrivateFoldersInTmp() {
        let t = UploadTarget.make()
        #expect(UploadTarget.isValid(t.dir))
        #expect(t.tar == t.dir + "/payload.tar")
        #expect(UploadTarget.make() != t)
        for bad in ["/tmp/cmcr-up-1234567", "/tmp/cmcr-up-1234567g", "/tmp/cmcr-up-12345678/..", "/tmp", "/",
                    "/tmp/cmcr-up-12345678 /", "/var/tmp/cmcr-up-12345678", "/tmp/cmcr-up-ABCDEF12"] {
            #expect(!UploadTarget.isValid(bad), "\(bad)")
        }
    }

    @Test func receiveScriptChecksTheSizeAndDeletesAShortFile() {
        let body = Scripts.receiveUpload(dir: "/tmp/cmcr-up-0123abcd", expectedBytes: 42).body
        #expect(body.contains("umask 077"))
        #expect(body.contains(#"mkdir -- "$D""#))
        #expect(body.contains("N=42"))
        let remove = body.range(of: #"rm -rf -- "$D""#)
        let message = body.range(of: "niepełny plik usunięty")
        #expect(remove != nil && message != nil && remove!.lowerBound < message!.lowerBound)
        // The scripts that unpack an upload remove its folder too.
        for script in [Scripts.pushFinalize(remoteTar: "/tmp/cmcr-up-0123abcd/payload.tar", destination: "/Users/x",
                                            owner: "", mode: "", asRoot: true),
                       Scripts.installPayload(remoteTar: "/tmp/cmcr-up-0123abcd/payload.tar"),
                       Scripts.installScreenAgent(remoteTar: "/tmp/cmcr-up-0123abcd/payload.tar")] {
            #expect(script.body.contains(#"rmdir "${TAR%/*}""#))
        }
    }

    @Test func wholeArchiveLandsIn0700FolderAs0600File() async throws {
        let file = try labTemporaryFile(bytes: 3 * 1_024 * 1_024 + 7)
        defer { try? FileManager.default.removeItem(at: file) }
        let target = UploadTarget.make()
        defer { try? FileManager.default.removeItem(atPath: target.dir) }
        let r = await receive(target, expected: Payload.size(of: file), sending: file)
        #expect(r.exitCode == 0, "\(r.stderrText)")
        #expect(mode(target.dir) == 0o700)
        #expect(mode(target.tar) == 0o600)
        #expect(FileManager.default.contentsEqual(atPath: target.tar, andPath: file.path))
    }

    @Test func aShortStreamLeavesNothingBehind() async throws {
        let file = try labTemporaryFile(bytes: 1_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let target = UploadTarget.make()
        defer { try? FileManager.default.removeItem(atPath: target.dir) }
        let r = await receive(target, expected: 5_000, sending: file)
        #expect(r.exitCode == 4)
        #expect(r.stderrText.contains("Przesłano 1000 z 5000 bajtów"))
        #expect(!FileManager.default.fileExists(atPath: target.dir))
    }

    @Test func anExistingNameIsNotReused() async throws {
        let file = try labTemporaryFile(bytes: 10)
        defer { try? FileManager.default.removeItem(at: file) }
        let target = UploadTarget.make()
        let planted = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-labupload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: target.dir, withDestinationPath: planted.path)
        defer {
            try? FileManager.default.removeItem(atPath: target.dir)
            try? FileManager.default.removeItem(at: planted)
        }
        let r = await receive(target, expected: 10, sending: file)
        #expect(r.exitCode == 2)
        #expect(!FileManager.default.fileExists(atPath: planted.appendingPathComponent("payload.tar").path))
    }
}

/// Packing before the upload reports the archive's growing size.
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TransferProgress] = []
    func add(_ p: TransferProgress) { lock.withLock { values.append(p) } }
    var all: [TransferProgress] { lock.withLock { values } }
}

struct LabUploadPackingTests {
    @Test func packingReportsItsPhaseAndStopsWithTar() async throws {
        let file = try labTemporaryFile(bytes: 2 * 1_024 * 1_024)
        defer { try? FileManager.default.removeItem(at: file) }
        let reports = Reports()
        let made = await Payload.make([file], onProgress: { reports.add($0) })
        let archive = try made.get()
        defer { try? FileManager.default.removeItem(at: archive) }
        #expect(Payload.size(of: archive) > 2 * 1_024 * 1_024)
        let seen = reports.all
        #expect(!seen.isEmpty)
        #expect(seen.allSatisfy { $0.phase == .packing })
        // Nothing more once tar is done.
        let count = seen.count
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(reports.all.count == count)
    }
}
