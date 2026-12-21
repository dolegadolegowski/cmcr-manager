import AppKit
import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Progress and results where the teacher clicked, and failures that cannot be missed: the results box, its place on
/// the page, the finish toasts, the badge of unseen failures and the system notifications.
@MainActor
@Suite struct OutcomeTests {
    static func machine(_ n: Int) -> Machine {
        let name = String(format: "imac%02d", n)
        return Machine(name: name, address: "\(name).invalid", user: name)
    }

    /// A finished (or, with `.running`, unfinished) batch with one job per state.
    static func batch(_ states: [Job.State], title: String = "Test", section: AppSection? = nil) -> Batch {
        let jobs = states.enumerated().map { i, state in
            let job = Job(machine: machine(i + 1))
            job.state = state
            return job
        }
        let batch = Batch(title: title, jobs: jobs, section: section)
        batch.finished = !states.contains(.running)
        return batch
    }

    // MARK: Progress in the results box

    @Test func aRowReadsItsProgressAndThenItsResult() {
        let batch = Self.batch([.running, .queued])
        let job = batch.jobs[0]
        job.setTransfer(TransferProgress(phase: .sending, sent: 45_000_000, total: 120_000_000, bytesPerSecond: 11_000_000, eta: 7))
        #expect(job.runningDisplay.fraction == 0.375)
        #expect(job.accessibilityText == "imac01, W toku, 45 MB z 120 MB · 38% · 11 MB/s · ok. 7 s")
        // The header counts bytes of both Macs, not finished computers.
        #expect(batch.transferSummary?.hasPrefix("Wysłano 45 MB z 240 MB (19%)") == true)
        job.state = .failed
        job.summary = "Brak miejsca na dysku"
        #expect(job.accessibilityText == "imac01, Błąd, Brak miejsca na dysku")
        #expect(batch.jobs[1].accessibilityText == "imac02, W kolejce")
    }
}
