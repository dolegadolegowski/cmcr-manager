import Foundation
import Testing
@testable import CMCRCore

// Review fixes for the upload progress (lab request „upload”, przegląd LAB-12): an upload that failed or was
// interrupted must not stay „on its way” – with its last speed and time left – in the job's Wynik cell or the batch
// totals.

private let MB: Int64 = 1_000_000

private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TransferProgress] = []
    func add(_ p: TransferProgress) { lock.withLock { values.append(p) } }
    var all: [TransferProgress] { lock.withLock { values } }
}

/// A host entry ssh could misread: refused before anything is started (no network, no ssh).
private let refusedHost = Machine(name: "imac03", address: "-oProxyCommand=x", user: "u")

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
        // Not running: no speed, nothing active in the totals.
        #expect(last.isStopped)
        let totals = TransferTotals([last], hosts: 1)
        #expect(totals.active == 0)
        #expect(totals.bytesPerSecond == nil)
        #expect(totals.eta == nil)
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

}
