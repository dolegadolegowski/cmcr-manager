import AppKit
import Foundation
import Testing
import UserNotifications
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

    // MARK: Texts

    @Test func theToastSaysWhatHappenedAndWhere() {
        let push = Self.batch(Array(repeating: .succeeded, count: 14) + [.failed], title: "Wysyłanie 3 el. → /Users/student")
        push.doneTitle = "Wysłano pliki"
        #expect(push.outcomeText == "Wysłano pliki: 14 komputerów · błąd na imac15")
        #expect(Self.batch([.succeeded, .succeeded]).outcomeText == "Zakończono „Test”: 2 komputery")
        #expect(Self.batch([.succeeded]).outcomeText == "Zakończono „Test”: imac01")
        #expect(Self.batch([.failed, .failed]).outcomeText == "Nie udało się: „Test” · błąd na imac01, imac02")
        #expect(Self.batch([.failed, .failed, .failed, .failed]).outcomeText == "Nie udało się: „Test” · błąd na 4 komputerach")
        #expect(Self.batch([.succeeded, .failed, .skipped, .cancelled]).outcomeText
                == "Zakończono „Test”: 1 komputer · błąd na imac02 · pominięto: 1 · przerwano: 1")
        // A long title never pushes the failure out of the toast.
        let long = Self.batch([.failed], title: String(repeating: "a", count: 300)).outcomeText
        #expect(long.count < 100 && long.hasSuffix("…” · błąd na imac01"))
    }

    @Test func lessonPartsAreToldApart() {
        var end = LessonEndConfig()
        end.warn = true
        end.logout = true
        let plan = LessonPlan.end(end, settings: AppSettings())
        #expect(plan.steps.first == .warn && plan.steps.count > 1)
        let warning = Self.batch([.succeeded]), rest = Self.batch([.succeeded]), start = Self.batch([.succeeded])
        warning.isPart(of: plan, range: 0..<1)
        rest.isPart(of: plan, range: 1..<plan.steps.count)
        start.isPart(of: LessonPlan.start(LessonStartConfig(), settings: AppSettings()), range: nil)
        #expect(warning.continues && !warning.endsLesson)
        #expect(!rest.continues && rest.endsLesson && rest.outcomeText == "Zajęcia zakończone: imac01")
        #expect(!start.continues && !start.endsLesson && start.outcomeText == "Zajęcia rozpoczęte: imac01")
        #expect(JobNotifier.title(for: rest) == "Zajęcia zakończone")
        #expect(JobNotifier.title(for: Self.batch([.failed])) == "Zakończono z błędami: Test")
    }

    // MARK: Toasts, badge, VoiceOver

    /// A model that records what it says and posts instead of doing it.
    final class Recorder {
        var spoken: [(text: String, important: Bool)] = []
        var posted: [UUID] = []
    }

    static func model(active: Bool = true) -> (AppModel, Recorder) {
        let model = AppTestEnvironment.makeModel([]), log = Recorder()
        model.speak = { log.spoken.append(($0, $1)) }
        model.postNotification = { log.posted.append($0.id) }
        model.isAppActive = { active }
        return (model, log)
    }

    @Test(.enabled(if: AppTestEnvironment.isIsolated))
    func aFailureStaysOnScreenWhateverFinishesAfterIt() {
        let (model, log) = Self.model()
        let failed = Self.batch([.succeeded, .failed]), other = Self.batch([.failed]), fine = Self.batch([.succeeded])
        model.toast = ActionToast(message: "Uruchomiono „Test”", batchID: failed.id)
        model.batchFinished(failed)
        #expect(model.toast == nil)
        model.batchFinished(fine)
        model.batchFinished(other)
        #expect(model.failureToasts.map(\.batchID) == [failed.id, other.id])
        #expect(model.toast?.batchID == fine.id && model.toast?.kind == .success)
        #expect(model.unseenFailures == [failed.id, other.id])
        #expect(model.unseenFailuresText == "Nieobejrzane działania z błędami: 2")
        #expect(log.spoken.map(\.text) == [failed.outcomeText, fine.outcomeText, other.outcomeText])
        #expect(log.spoken.map(\.important) == [true, false, true])
        // Never twice for one batch.
        model.batchFinished(failed)
        model.batchFinished(fine)
        #expect(model.failureToasts.count == 2 && log.spoken.count == 3)
        // Closing a toast is not looking at the results.
        model.closeFailureToasts([model.failureToasts[0].id])
        #expect(model.failureToasts.map(\.batchID) == [other.id] && model.unseenFailures.count == 2)
        model.failuresSeen([failed.id, other.id])
        #expect(model.unseenFailures.isEmpty && model.unseenFailuresText == nil)
    }

    @Test(.enabled(if: AppTestEnvironment.isIsolated))
    func noToastForWhatTheTeacherStoppedOrWhatNeverRan() {
        let (model, log) = Self.model(active: false)
        let stopped = Self.batch([.running, .running])
        stopped.cancel()
        stopped.jobs[0].state = .failed
        stopped.jobs[1].state = .cancelled
        stopped.finishedAt = stopped.createdAt.addingTimeInterval(100)
        #expect(stopped.ending == .stopped)
        model.batchFinished(stopped)
        model.batchFinished(Self.batch([.skipped, .skipped]))
        let warning = Self.batch([.succeeded])
        warning.continues = true
        model.batchFinished(warning)
        #expect(model.toast == nil && model.failureToasts.isEmpty && model.unseenFailures.isEmpty && log.posted.isEmpty)
        #expect(log.spoken.map(\.text) == ["Przerwano „Test”"])
        // „Przerwij” clicked when every Mac had ended already: the failure still counts.
        let late = Self.batch([.failed])
        late.cancel()
        #expect(late.ending == .failed)
    }

    @Test(.enabled(if: AppTestEnvironment.isIsolated))
    func aRealBatchReportsItsEndAndARepeatTakesTheFailureBack() async throws {
        let host = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([host])
        model.speak = { _, _ in }
        model.isAppActive = { true }
        var works = false
        let batch = try #require(model.runBatch("Test", on: [host], doneTitle: "Wysłano pliki") { _, _ in
            works ? CommandResult(exitCode: 0) : .failure("x")
        })
        #expect(await AppTestEnvironment.wait { !model.failureToasts.isEmpty })
        #expect(model.failureToasts.map(\.message) == ["Nie udało się: „Test” · błąd na imac01"])
        #expect(model.unseenFailures == [batch.id])
        works = true
        model.retry(batch, on: batch.retryableMachines)
        #expect(model.failureToasts.isEmpty && model.unseenFailures.isEmpty)
        let again = try #require(model.batches.first)
        #expect(again !== batch && again.doneTitle == "Wysłano pliki")
        #expect(await AppTestEnvironment.wait { again.endReported })
        #expect(model.failureToasts.isEmpty && again.outcomeText == "Wysłano pliki: imac01")
    }

    @Test(.enabled(if: AppTestEnvironment.isIsolated))
    func aRepeatThatMustBeConfirmedKeepsTheFailureUntilItRuns() async throws {
        let host = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([host])
        model.speak = { _, _ in }
        model.isAppActive = { true }
        var batch: Batch?
        model.perform(skipping: [], reason: .loggedInUser, confirmation: BatchConfirmation(button: "Usuń", destructive: true)) {
            batch = model.runBatch("Wyczyść", on: [host]) { _, _ in .failure("x") }
        }
        let first = try #require(batch)
        #expect(await AppTestEnvironment.wait { !model.failureToasts.isEmpty })
        model.retry(first, on: first.retryableMachines)
        #expect(model.retryConfirmation != nil && model.failureToasts.count == 1)
        model.retryConfirmation?.action()
        #expect(model.failureToasts.isEmpty)
        #expect(await AppTestEnvironment.wait { model.failureToasts.count == 1 })
    }

    // MARK: System notifications

    @Test func notificationsInTheBackground() {
        func lasting(_ seconds: TimeInterval, _ states: [Job.State]) -> Batch {
            let batch = Self.batch(states)
            batch.finishedAt = batch.createdAt.addingTimeInterval(seconds)
            return batch
        }
        #expect(JobNotifier.shouldPost(lasting(1, [.succeeded, .failed]), appIsActive: false))
        #expect(!JobNotifier.shouldPost(lasting(1, [.succeeded]), appIsActive: false))
        #expect(JobNotifier.shouldPost(lasting(31, [.succeeded]), appIsActive: false))
        let end = lasting(1, [.succeeded]), skipped = lasting(0, [.skipped])
        end.endsLesson = true
        skipped.endsLesson = true
        #expect(JobNotifier.shouldPost(end, appIsActive: false) && JobNotifier.shouldPost(skipped, appIsActive: false))
        for batch in [lasting(90, [.failed]), lasting(90, [.succeeded]), end] {
            #expect(!JobNotifier.shouldPost(batch, appIsActive: true))
        }
    }

    @Test func theSettingsRowSaysWhetherMacOSAllowsNotifications() {
        #expect(NotificationPermission(.authorized, alerts: .enabled) == .allowed)
        #expect(NotificationPermission(.authorized, alerts: .disabled) == .noBanners)
        #expect(NotificationPermission(.denied, alerts: .disabled) == .denied)
        #expect(NotificationPermission(.notDetermined, alerts: .notSupported) == .notAsked)
        #expect(NotificationPermission.denied.needsAttention && !NotificationPermission.allowed.needsAttention)
        #expect(NotificationPermission.systemSettingsURL(bundleID: "pl.cmcr.manager").absoluteString
                == "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=pl.cmcr.manager")
    }

    /// Room for two digits, and an image that keeps its red (a template image would be drawn in one colour).
    @Test func theToolbarBadgeIsDrawnIntoTheImage() {
        let one = FailureBadge.toolbarImage(symbol: "hourglass", count: 1)
        let many = FailureBadge.toolbarImage(symbol: "hourglass", count: 12)
        #expect(!one.isTemplate && many.size.width > one.size.width)
    }
}
