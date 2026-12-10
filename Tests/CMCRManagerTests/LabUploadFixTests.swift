import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

// Review fixes for the upload progress in the app (lab request „upload”, przegląd LAB-10, LAB-12, LAB-19): the
// Zadania header and Aktywność show the byte totals only while something is on its way, and a job's Wynik cell never
// keeps an upload or a packing that is over.

private let MB: Int64 = 1_000_000

private func sending(_ sent: Int64, of total: Int64 = 100 * MB, speed: Double? = 10_000_000) -> TransferProgress {
    TransferProgress(phase: .sending, sent: sent, total: total, bytesPerSecond: speed, eta: speed.map { Double(total - sent) / $0 })
}

private func done(_ total: Int64 = 100 * MB) -> TransferProgress {
    TransferProgress(phase: .done(elapsed: 10), sent: total, total: total, bytesPerSecond: 10_000_000)
}

/// Lets the main-thread hops of `Job.receiveTransfer` run.
@MainActor
private func drainMainQueue() async {
    for _ in 0..<5 {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
}

@MainActor
@Suite struct LabUploadFixAppTests {
    private func jobs(_ n: Int) -> [Job] {
        (1...n).map { Job(machine: Machine(name: String(format: "imac%02d", $0), address: "imac\($0).local", user: "u")) }
    }

    /// LAB-10: once every archive reached its Mac, the installers (unpacking, lesson steps) still run – the header goes
    /// back to the finished-computers bar instead of a full bar with „100% · w toku: 0”.
    @Test func batchTotalsGiveWayToTheComputerCountOnceNothingIsSent() {
        let js = jobs(3)
        let batch = Batch(title: "Instalacja", jobs: js)
        for job in js { job.state = .running; job.setTransfer(sending(40 * MB)) }
        #expect(batch.transferTotals?.active == 3)
        #expect(batch.transferSummary != nil)
        for job in js { job.setTransfer(done()) }           // uploads over, `installer` runs on every Mac
        #expect(batch.transferTotals == nil)
        #expect(batch.transferSummary == nil)
        // A second wave starts sending: the bytes of the whole batch come back.
        let more = jobs(4)
        let wave = Batch(title: "Instalacja", jobs: more)
        for job in more.prefix(2) { job.state = .running; job.setTransfer(done()) }
        more[2].state = .queued
        more[3].state = .running
        #expect(wave.transferTotals == nil)                // waiting for the next Mac: nothing on its way
        more[3].setTransfer(sending(50 * MB))
        let t = wave.transferTotals
        #expect(t?.total == 400 * MB)
        #expect(t?.sent == 250 * MB)
        #expect(t?.active == 1)
    }

    /// LAB-12: a failed or interrupted upload (cleanup of the partial archive still running) shows the job's own last
    /// line, not a frozen „… MB/s · ok. N s”, and its speed leaves the header's total.
    @Test func aStoppedUploadLeavesTheRunningCellAndTheTotals() throws {
        let js = jobs(2)
        let batch = Batch(title: "Wysyłanie", jobs: js)
        js[0].state = .running
        js[0].append("→ Wysyłanie 100 MB…\n")
        js[0].setTransfer(sending(38 * MB, speed: 11_300_000))
        js[1].state = .running
        js[1].setTransfer(sending(20 * MB, speed: 5_000_000))
        #expect(js[0].runningDisplay.fraction != nil)
        // Connection lost (or „Przerwij”): the partial archive is being removed, the job still runs.
        js[0].setTransfer(.stopped(after: js[0].transfer))
        #expect(js[0].runningDisplay.text == "→ Wysyłanie 100 MB…")
        #expect(js[0].runningDisplay.fraction == nil)
        let t = try #require(batch.transferTotals)
        #expect(t.total == 100 * MB)
        #expect(t.sent == 20 * MB)
        #expect(t.bytesPerSecond == 5_000_000)
        #expect(t.active == 1)
    }

    /// LAB-19: a lesson job that waited for the materials to be packed shows the steps before the upload (waking the
    /// Mac) with their own output, not a frozen „Pakowanie… 120 MB”.
    @Test func lessonJobForgetsThePackingOnceTheMaterialsAreReady() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-labfix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(count: 300_000).write(to: dir.appendingPathComponent("materialy.bin"))
        let job = jobs(1)[0]
        job.state = .running
        let shared = SharedPayload([dir])
        var seenInSteps: TransferProgress?
        var lineInSteps = ""
        let r = await shared.useIfAvailable(for: job) { materials, _ in
            #expect(materials != nil)
            job.append("▸ Budzenie komputera…\n")
            await drainMainQueue()
            seenInSteps = job.transfer
            lineInSteps = job.runningDisplay.text
            return CommandResult(exitCode: 0)
        }
        #expect(r.succeeded)
        #expect(seenInSteps == nil)
        #expect(lineInSteps == "▸ Budzenie komputera…")
        shared.discard()
    }

    /// LAB-19: materials that could not be packed leave no „Pakowanie…” either.
    @Test func lessonJobForgetsAFailedPacking() async {
        let job = jobs(1)[0]
        job.state = .running
        let shared = SharedPayload([FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-nie-ma-\(UUID().uuidString)")])
        var seenInSteps: TransferProgress?
        var problem: String?
        _ = await shared.useIfAvailable(for: job) { _, failure in
            problem = failure
            await drainMainQueue()
            seenInSteps = job.transfer
            return CommandResult(exitCode: 0)
        }
        #expect(problem != nil)
        #expect(seenInSteps == nil)
    }

    @Test func browserStatusShowsNoTextForAStoppedUpload() {
        let stopped = TransferProgress.stopped(after: sending(38 * MB))
        #expect(!stopped.isActive)
        #expect(ActivityTransferStatus.caption("Wysyłanie „Projekt”…", stopped) == "Wysyłanie „Projekt”…")
        #expect(ActivityTransferStatus.caption("Wysyłanie „Projekt”…", .packing(5 * MB)) == "Wysyłanie „Projekt”… – Pakowanie… 5 MB")
    }
}
