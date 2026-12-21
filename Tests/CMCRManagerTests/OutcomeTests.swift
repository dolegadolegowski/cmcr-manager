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

    // MARK: Place of the result

    @Test(.enabled(if: AppTestEnvironment.isIsolated))
    func theResultStaysUnderThePartItWasStartedFrom() async throws {
        let host = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([host])
        model.section = .dashboard
        let batch = try #require(model.from(.installUnity) { model.runBatch("Unity", on: [host]) { _, _ in .failure("x") } })
        #expect(model.pendingOrigin == nil)
        #expect(batch.section == .install && model.lastBatch[.install] === batch)
        #expect(batch.place(on: .install) == .installUnity)
        #expect(await AppTestEnvironment.wait { batch.finished })
        // „Powtórz na nieudanych” – also from Zadania – keeps the place.
        model.retry(batch, on: batch.retryableMachines)
        let again = try #require(model.lastBatch[.install])
        #expect(again !== batch && again.place(on: .install) == .installUnity)
        // Started elsewhere: at the bottom of the page.
        let other = try #require(model.runBatch("Inne", on: [host], section: .files) { _, _ in .failure("x") })
        #expect(other.place(on: .files) == nil)
        #expect(await AppTestEnvironment.wait { again.finished && other.finished })
    }

    @Test func aPartOfAnotherPageFallsBackToTheBottom() {
        let batch = Self.batch([.succeeded], section: .files)
        batch.origin = .installBrew
        #expect(batch.place(on: .files) == nil)
        for part in PagePart.allCases {
            batch.origin = part
            #expect(batch.place(on: part.section) == part)
        }
    }

    /// Every part has its place on its page: a part without one would hide the result.
    @Test func everyPartHasAPlaceOnItsPage() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/CMCRManager")
        for part in PagePart.allCases {
            let page = part.section == .files ? "FilesView.swift" : "InstallView.swift"
            let text = try String(contentsOf: sources.appendingPathComponent(page), encoding: .utf8)
            #expect(text.contains("PlacedResult(section: .\(part.section.rawValue), part: .\(part.rawValue))"), "\(part)")
            #expect(text.contains("PlacedResult(section: .\(part.section.rawValue), part: nil)"))
        }
    }
}
