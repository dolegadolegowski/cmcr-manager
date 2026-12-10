import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

// Upload progress in the app (lab request „upload”): what Zadania, Aktywność, Przeglądarka plików and the lesson
// table show while files go to the iMacs.

private let MB: Int64 = 1_000_000

private func sending(_ sent: Int64, of total: Int64 = 100 * MB, speed: Double? = 10_000_000) -> TransferProgress {
    TransferProgress(phase: .sending, sent: sent, total: total, bytesPerSecond: speed, eta: speed.map { Double(total - sent) / $0 })
}

private func done(_ total: Int64 = 100 * MB) -> TransferProgress {
    TransferProgress(phase: .done(elapsed: 10), sent: total, total: total, bytesPerSecond: 10_000_000)
}

@MainActor
@Suite struct LabUploadAppTests {
    private func jobs(_ n: Int) -> [Job] {
        (1...n).map { Job(machine: Machine(name: String(format: "imac%02d", $0), address: "imac\($0).local", user: "u")) }
    }

    @Test func batchTotalsCountTheArchiveForEveryMacThatTakesPart() throws {
        let js = jobs(5)
        let batch = Batch(title: "Wysyłanie", jobs: js)
        #expect(batch.transferTotals == nil)                // nothing uploads yet: the count bar stays
        js[0].state = .running; js[0].setTransfer(sending(30 * MB))
        js[1].state = .running; js[1].setTransfer(sending(10 * MB, speed: 5_000_000))
        js[2].state = .succeeded; js[2].setTransfer(done())
        js[3].state = .queued                               // not started: counted with the archive size
        js[4].skip(.unreachable(.offline))                  // left out
        let t = try #require(batch.transferTotals)
        #expect(t.total == 400 * MB)
        #expect(t.sent == 140 * MB)
        #expect(t.bytesPerSecond == 15_000_000)
        #expect(t.active == 2)
        #expect(batch.transferSummary == "Wysłano 140 MB z 400 MB (35%) · łącznie 15 MB/s · ok. 18 s · w toku: 2 z 4 komputerów")
        // A Mac that failed before it had the archive no longer counts.
        js[1].state = .failed
        #expect(batch.transferTotals?.total == 300 * MB)
    }

    @Test func runningCellShowsTheUploadThenTheNextStep() {
        let job = jobs(1)[0]
        job.state = .running
        job.append("→ Wysyłanie 120 MB…\n")
        job.setTransfer(TransferProgress.packing(1_200_000_000))
        #expect(job.runningDisplay.text == "Pakowanie… 1,2 GB")
        #expect(job.runningDisplay.fraction == nil)
        job.setTransfer(TransferProgress(phase: .sending, sent: 45_200_000, total: 120 * MB, bytesPerSecond: 11_300_000, eta: 7))
        #expect(job.runningDisplay.text == "45,2 MB z 120 MB · 38% · 11,3 MB/s · ok. 7 s")
        #expect(abs((job.runningDisplay.fraction ?? 0) - 0.3767) < 0.001)
        job.setTransfer(TransferProgress(phase: .finishing, sent: 120 * MB, total: 120 * MB))
        #expect(job.runningDisplay.text == "Kończenie przesyłania…")
        job.setTransfer(done(120 * MB))
        job.append("✔ Wysłano 120 MB w 10 s (12 MB/s)\n→ Rozpakowywanie na komputerze…\n")
        #expect(job.runningDisplay.text == "→ Rozpakowywanie na komputerze…")
        #expect(job.runningDisplay.fraction == nil)
    }

    @Test func progressFromAnyThreadReachesTheJobAndTheBatch() async throws {
        let js = jobs(1)
        let batch = Batch(title: "Wysyłanie", jobs: js)
        let tick = batch.transferTick
        let handler = js[0].transferHandler
        await Task.detached { for i in 1...50 { handler(sending(Int64(i) * MB)) } }.value
        for _ in 0..<50 where batch.transferTick == tick { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(js[0].transfer?.sent == 50 * MB)            // only the newest value, after one hop
        #expect(batch.transferTick == tick + 1)            // one tick for the burst
    }

    @Test func aLatePackingReportNeverHidesTheUpload() {
        let inbox = TransferInbox()
        #expect(inbox.put(.packing(5)))
        #expect(!inbox.put(sending(MB)))                    // a hop is already on its way
        #expect(inbox.take()?.phase == .sending)
        #expect(!inbox.put(.packing(9)))                    // dropped: the upload has begun
        #expect(inbox.take() == nil)
    }

    @Test func lessonTableShowsTheMaterialsUploadOnlyWhileItRuns() {
        var start = LessonStartConfig()
        start.sendMaterials = true
        let plan = LessonPlan.start(start, settings: AppSettings())
        let m = Machine(name: "imac01", address: "imac01.local", user: "u")
        let run = LessonRun(plan: plan, machines: [m])
        guard let i = plan.steps.firstIndex(of: .materials) else {
            Issue.record("brak kroku materiałów")
            return
        }
        run.transfers[m.id] = sending(50 * MB)
        #expect(run.materialsTransfer(m.id, i) == nil)      // step not running
        run.update(m.id, i, .running)
        #expect(run.materialsTransfer(m.id, i)?.percent == 50)
        run.transfers[m.id] = done()
        #expect(run.materialsTransfer(m.id, i) == nil)      // sent: the step's spinner again
    }

    @Test func browserStatusLineTellsPercentSpeedAndTimeLeft() {
        let t = TransferProgress(phase: .sending, sent: 45 * MB, total: 100 * MB, bytesPerSecond: 11_300_000, eta: 5)
        #expect(ActivityTransferStatus.line("Wysyłanie „Projekt”…", t) == "Wysyłanie „Projekt”… – 45% · 11,3 MB/s · ok. 5 s")
    }

    @Test func sharedPackingIsReportedToTheWaitingJob() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-labupload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(count: 100_000).write(to: dir.appendingPathComponent("plik.bin"))
        let shared = SharedPayload([dir])
        let seen = LabReports()
        let r = await shared.use(handle: ProcessHandle(), onPacking: { seen.add($0) }) { _ in CommandResult(exitCode: 0) }
        #expect(r.succeeded)
        #expect(seen.all.first?.phase == .packing)
        shared.discard()
    }
}

private final class LabReports: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TransferProgress] = []
    func add(_ p: TransferProgress) { lock.withLock { values.append(p) } }
    var all: [TransferProgress] { lock.withLock { values } }
}
