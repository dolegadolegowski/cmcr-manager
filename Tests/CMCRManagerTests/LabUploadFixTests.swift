import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

// Review fixes for the upload progress in the app (lab request „upload”, przegląd LAB-10): the Zadania header and
// Aktywność show the byte totals only while something is on its way.

private let MB: Int64 = 1_000_000

private func sending(_ sent: Int64, of total: Int64 = 100 * MB, speed: Double? = 10_000_000) -> TransferProgress {
    TransferProgress(phase: .sending, sent: sent, total: total, bytesPerSecond: speed, eta: speed.map { Double(total - sent) / $0 })
}

private func done(_ total: Int64 = 100 * MB) -> TransferProgress {
    TransferProgress(phase: .done(elapsed: 10), sent: total, total: total, bytesPerSecond: 10_000_000)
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

}
