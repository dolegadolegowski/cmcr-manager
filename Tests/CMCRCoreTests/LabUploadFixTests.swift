import Foundation
import Testing
@testable import CMCRCore

// Review fixes for the upload progress (lab request „upload”, przegląd LAB-11, LAB-12): an upload or a packing that
// failed or was interrupted must not stay „on its way” – with its last speed and time left – in cmcrctl's status
// line, the job's Wynik cell or the batch totals. The interrupted upload on a terminal is covered end to end by
// Tests/e2e/suites/lab-upload-fix.sh.

private let MB: Int64 = 1_000_000

private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TransferProgress] = []
    func add(_ p: TransferProgress) { lock.withLock { values.append(p) } }
    var all: [TransferProgress] { lock.withLock { values } }
}

/// A host entry ssh could misread: refused before anything is started (no network, no ssh).
private let refusedHost = Machine(name: "imac03", address: "-oProxyCommand=x", user: "u")

/// What a failed packing reports last (an item that does not exist: tar fails).
private func failedPackingReports() async -> [TransferProgress] {
    let reports = Reports()
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-nie-ma-\(UUID().uuidString)")
    let r = await Payload.make([missing], onProgress: { reports.add($0) })
    if case .success(let url) = r { try? FileManager.default.removeItem(at: url) }
    return reports.all
}

struct LabUploadFixTests {
    @Test func aFailedUploadReportsThatNothingIsOnItsWay() async throws {
        let reports = Reports()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-labfix-\(UUID().uuidString).tar")
        try Data(count: 1_000).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let settings = SSHSettings(askpassPath: "/tmp/askpass", reuseConnections: false)
        let (_, r) = await Operations.send(tmp, what: "→ Wysyłanie", to: refusedHost, password: nil, settings: settings,
                                           handle: nil, onOutput: nil, onProgress: { reports.add($0) })
        #expect(!r.succeeded)
        let last = try #require(reports.all.last)
        // Not running: no status line, no speed, nothing active in the totals.
        #expect(TransferText.statusLine([("imac03", last)], hostCount: 1, width: 120) == nil)
        let totals = TransferTotals([last], hosts: 1)
        #expect(totals.active == 0)
        #expect(totals.bytesPerSecond == nil)
        #expect(totals.eta == nil)
    }

    @Test func aFailedPackingReportsThatNothingIsOnItsWay() async throws {
        let reports = await failedPackingReports()
        #expect(reports.first?.phase == .packing)
        let last = try #require(reports.last)
        #expect(TransferText.statusLine([("imac03", last)], hostCount: 1, width: 120) == nil)
        #expect(TransferTotals([last], hosts: 1).active == 0)
    }

    @Test func statusLineLeavesOutAHostWhoseUploadStopped() async throws {
        let stopped = try #require(await failedPackingReports().last)
        let sending = TransferProgress(phase: .sending, sent: 50 * MB, total: 100 * MB, bytesPerSecond: 10_000_000, eta: 5)
        // imac03 lost its connection: only imac01 is sending, and the bytes are those of the Macs still taking part.
        let line = TransferText.statusLine([("imac01", sending), ("imac03", stopped)], hostCount: 2, width: 200)
        #expect(line == "↑ 1 z 2 komputerów · 50 MB z 100 MB (50%) · 10 MB/s · ok. 5 s")
        // Every other Mac finished: the line goes away instead of showing the dropped one for the rest of the run.
        let done = TransferProgress(phase: .done(elapsed: 10), sent: 100 * MB, total: 100 * MB, bytesPerSecond: 10_000_000)
        #expect(TransferText.statusLine([("imac01", done), ("imac03", stopped)], hostCount: 2, width: 200) == nil)
    }

    @Test func totalsLeaveOutTheBytesAndSpeedOfAStoppedUpload() {
        let sending = TransferProgress(phase: .sending, sent: 30 * MB, total: 100 * MB, bytesPerSecond: 10_000_000)
        let dropped = TransferProgress.stopped(after: TransferProgress(phase: .sending, sent: 38 * MB, total: 100 * MB,
                                                                      bytesPerSecond: 11_300_000, eta: 7))
        #expect(dropped.sent == 38 * MB)
        #expect(dropped.bytesPerSecond == nil)
        #expect(dropped.eta == nil)
        #expect(!dropped.isActive && !dropped.isDone && !dropped.isSending)
        #expect(dropped.shortText == "Wysyłanie przerwane")
        // Three Macs: one sending, one dropped, one not started yet (counted with the archive size).
        let t = TransferTotals([sending, dropped, nil], hosts: 3)
        #expect(t.total == 200 * MB)
        #expect(t.sent == 30 * MB)
        #expect(t.bytesPerSecond == 10_000_000)
        #expect(t.active == 1)
        #expect(t.done == 0)
    }

    @Test func anInterruptedUploadStopsAtOnceAndStaysStopped() {
        let reports = Reports()
        let relay = UploadProgressRelay { reports.add($0) }
        let handle = ProcessHandle()
        let token = handle.addCancelAction { relay.stop() }
        #expect(token != nil)
        relay.report(TransferProgress(phase: .sending, sent: 38 * MB, total: 100 * MB, bytesPerSecond: 11_300_000, eta: 7))
        relay.stop()                                        // what the cancel action does on „Przerwij”/Ctrl-C
        // A chunk written just before ssh was stopped: dropped, the upload does not come back on screen.
        relay.report(TransferProgress(phase: .sending, sent: 40 * MB, total: 100 * MB, bytesPerSecond: 11_000_000, eta: 6))
        relay.stop()                                        // the failed result afterwards: no second report
        #expect(reports.all.map(\.phase) == [.sending, .stopped])
        #expect(reports.all.last?.sent == 38 * MB)
        #expect(relay.latest?.isStopped == false)           // `latest` is the last real progress
        // The Mac confirmed the archive just as the stop came: that is still the truth.
        relay.report(TransferProgress(phase: .done(elapsed: 9), sent: 100 * MB, total: 100 * MB))
        #expect(reports.all.last?.isDone == true)
        #expect(relay.latest?.isDone == true)
    }

    @Test func aFinishedUploadIsNotStoppedByALaterCancel() {
        let reports = Reports()
        let relay = UploadProgressRelay { reports.add($0) }
        relay.report(TransferProgress(phase: .done(elapsed: 9), sent: 100 * MB, total: 100 * MB))
        relay.stop()                                        // „Przerwij” while `installer` runs
        #expect(reports.all.count == 1)
        #expect(reports.all.last?.isDone == true)
    }

    @Test func packingReportsNothingAfterItEnded() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-labfix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(count: 200_000).write(to: dir.appendingPathComponent("plik.bin"))
        let reports = Reports()
        let r = await Payload.make([dir], onProgress: { reports.add($0) })
        let url = try r.get()
        defer { try? FileManager.default.removeItem(at: url) }
        let count = reports.all.count
        // The size poller is stopped and waited for: a late „Pakowanie…” cannot come after the archive was handed over.
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(reports.all.count == count)
    }
}
