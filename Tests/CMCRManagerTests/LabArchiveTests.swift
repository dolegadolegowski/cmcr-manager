import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

// Lab updates, „archive”: the lesson table and Zadania show how far collecting and cleaning are.
@MainActor
@Suite struct LabArchiveAppTests {
    private func endPlan() -> LessonPlan {
        var c = LessonEndConfig()
        c.collect = true
        c.cleanShared = true
        return LessonPlan.end(c, settings: AppSettings())
    }

    @Test func theLessonTableShowsTheProgressOfTheRunningStep() throws {
        let m = Machine(name: "imac01", address: "imac01.local", user: "admin")
        let plan = endPlan()
        let collect = try #require(plan.steps.firstIndex(of: .collect))
        let clean = try #require(plan.steps.firstIndex(of: .cleanShared))
        let run = LessonRun(plan: plan, machines: [m])
        let p = CollectProgress(phase: .downloading, bytes: 3_400_000, bytesPerSecond: 1_000_000, compressed: true)
        run.setProgress(m.id, collect, p)
        #expect(run.progressText(m.id, collect) == nil, "only a running step shows progress")
        run.update(m.id, collect, .running)
        #expect(run.runningStep(m.id) == collect)
        #expect(run.progressText(m.id, collect) == "Pobieranie: 3,4 MB (skompresowane) · 1,0 MB/s")
        #expect(run.progressText(m.id, clean) == nil)
        // A late clear of another step does not remove it; the end of the step does.
        run.setProgress(m.id, clean, nil)
        #expect(run.progressText(m.id, collect) != nil)
        run.setProgress(m.id, collect, nil)
        #expect(run.progressText(m.id, collect) == nil)
        run.update(m.id, collect, .done("zebrano 2 pliki"))
        #expect(run.runningStep(m.id) == nil)
    }

    @Test func lessonProgressReachesTheTableAndZadaniaAndIsClearedAtTheEnd() async throws {
        let m = Machine(name: "imac01", address: "imac01.local", user: "admin")
        let plan = endPlan()
        let clean = try #require(plan.steps.firstIndex(of: .cleanShared))
        let run = LessonRun(plan: plan, machines: [m])
        let job = UUID()
        run.update(m.id, clean, .running)
        let report = ClassroomModel.progressReporter(run: run, host: m.id, job: job)
        report(clean, CollectProgress(phase: .cleaning, done: 500, total: 2000))
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(run.progressText(m.id, clean) == "Czyszczenie u ucznia: 500 z 2 000 plików")
        #expect(CollectProgressBoard.shared.byJob[job]?.done == 500)
        report(clean, nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(run.progressText(m.id, clean) == nil)
        #expect(CollectProgressBoard.shared.byJob[job] == nil)
    }

    @Test func zadaniaProgressIsThrottledAndCleared() async throws {
        let job = UUID()
        let report = CollectProgressBoard.reporter(for: job)
        report(CollectProgress(phase: .downloading, bytes: 1))
        report(CollectProgress(phase: .downloading, bytes: 2))  // within half a second: dropped
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(CollectProgressBoard.shared.byJob[job]?.bytes == 1)
        CollectProgressBoard.clear(job)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(CollectProgressBoard.shared.byJob[job] == nil)
    }
}
