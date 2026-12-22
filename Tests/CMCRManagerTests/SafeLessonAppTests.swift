import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Answers of the port probe that a test changes while the app runs.
private final class Probe: @unchecked Sendable {
    private let lock = NSLock()
    private var on: Set<UUID> = []
    func wake(_ m: Machine) { lock.withLock { _ = on.insert(m.id) } }
    func answers(_ m: Machine) -> Bool { lock.withLock { on.contains(m.id) } }
}

/// The end of a lesson and work that was not collected; one test at a time: the lesson model is shared.
extension AppLogicTests {
    private func collectPlan(warn: Bool) {
        endPlan()
        classroom.config.end.warn = warn
        classroom.config.end.collect = true
        classroom.config.end.collectLabel = "3A"
    }

    /// A model with Macs known to be off, a probe and a temporary folder for the work.
    private func model(off: [Machine], _ all: [Machine], probe: Probe) -> AppModel {
        OutstandingStore.shared.update { $0 = [] }
        let model = AppTestEnvironment.makeModel(all)
        model.settings.localFolder = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-app-\(UUID().uuidString)").path
        model.portProbe = { m, _ in probe.answers(m) }
        model.skipUnreachable = true
        var gone = HostStatus()
        gone.reachability = .offline
        for m in off { model.statuses[m.id] = gone }
        return model
    }

    private func cleanUp(_ model: AppModel) {
        try? FileManager.default.removeItem(atPath: model.settings.localFolder)
        OutstandingStore.shared.update { $0 = [] }
        classroom.reloadOutstanding()
    }

    @Test func aMacThatIsOffAtTheEndIsNamedAndRemembered() async throws {
        let a = AppTestEnvironment.closedHost("imac01"), b = AppTestEnvironment.closedHost("imac07")
        let model = model(off: [b], [a, b], probe: Probe())
        defer { cleanUp(model) }
        collectPlan(warn: false)
        classroom.endLesson(model, targets: [a, b])
        let run = try #require(classroom.run)
        #expect(await AppTestEnvironment.wait { run.finished })
        #expect(run.unreachableNames == ["imac07"])
        #expect(run.outcome.text.contains("Nie zebrano: imac01, imac07."), "\(run.outcome.text)")
        // imac01 refuses the connection: its collection failed, nobody was logged out.
        #expect(run.state(a.id, 1) == .skipped("nie zebrano prac – komputer zostawiono włączony"))
        #expect(run.collectNote(a.id)?.text == "nie zebrano prac – komputer zostawiono włączony")
        classroom.reloadOutstanding()
        #expect(Set(classroom.outstanding.map(\.machineName)) == ["imac01", "imac07"])
        #expect(classroom.outstanding.first { $0.machineID == b.id }?.reason == OutstandingWork.unreachableReason)

        // The next lesson on such a Mac asks first; another Mac does not.
        classroom.config.start = LessonStartConfig()
        let question = try #require(classroom.startConfirmation(model, targets: [b]))
        #expect(question.message.contains("imac07 (3A, "))
        #expect(question.targets?.map(\.id) == [b.id])
        #expect(classroom.startConfirmation(model, targets: [AppTestEnvironment.closedHost("imac02")]) == nil)

        // „Zbierz teraz” only collects, and what failed again stays on the list.
        let before = model.batches.count
        model.folderSizes = { _, _, _, _, _ in [:] }
        classroom.collectOutstanding(model, classroom.outstanding)
        #expect(await AppTestEnvironment.wait { model.batches.count > before && model.batches[0].finished })
        #expect(model.batches[0].title == "Zbierz niezebrane prace")
        #expect(classroom.outstanding.count == 2)
    }

    /// A damaged list is reported once, not again after every „OK” – the lists are read after every Mac.
    @Test func aDamagedListIsReportedOnce() throws {
        let model = AppTestEnvironment.makeModel([])
        classroom.attach(model)
        let files = [OutstandingStore.shared.url, StartedLessonStore.shared.url, SentMaterialsStore.shared.url]
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) }; classroom.reloadOutstanding() }
        for url in files { try Data("[{ uszkodzony \(UUID().uuidString)".utf8).write(to: url) }
        model.configIssues = []
        classroom.reloadOutstanding()
        #expect(model.configIssues.count == 3)
        for url in files { #expect(model.configIssues.contains { $0.contains(url.lastPathComponent) }) }
        model.configIssues = []
        classroom.reloadOutstanding()
        #expect(model.configIssues.isEmpty, "ten sam komunikat wrócił po zamknięciu")
    }

    /// Every Mac the lesson runs on, not only the ones with work left – „Pomiń komputery…” applies to all of them.
    @Test func theQuestionAboutLeftWorkListsEveryMacOfTheLesson() throws {
        let macs = ["imac01", "imac02", "imac07"].map { AppTestEnvironment.closedHost($0) }
        let model = model(off: [macs[2]], macs, probe: Probe())
        defer { cleanUp(model) }
        collectPlan(warn: false)
        let plan = LessonPlan.end(classroom.config.end, settings: model.settings)
        OutstandingStore.shared.add([macs[0]], plan: plan, reason: "test")
        var start = LessonStartConfig()
        start.wake = false
        classroom.config.start = start
        let question = try #require(classroom.startConfirmation(model, targets: macs))
        #expect(question.message.contains("imac01 (3A, "))
        #expect(question.targets?.map(\.name) == ["imac01", "imac02"])     // imac07 is off and nobody wakes it
        classroom.config.start.wake = true
        #expect(classroom.startConfirmation(model, targets: macs)?.targets?.count == 3)
    }

    /// „Przerwij” on one Mac, here before its turn came: its work goes on the list, the others' ends as usual.
    @Test func workOfAnInterruptedMacIsRemembered() async throws {
        let a = AppTestEnvironment.closedHost("imac01"), b = AppTestEnvironment.closedHost("imac07")
        let model = model(off: [], [a, b], probe: Probe())
        defer { cleanUp(model) }
        collectPlan(warn: false)
        classroom.endLesson(model, targets: [a, b])
        let run = try #require(classroom.run)
        try #require(run.batches.first?.jobs.first { $0.machine.id == b.id }).handle.cancel()
        #expect(await AppTestEnvironment.wait { run.finished })
        #expect(!run.cancelled)
        #expect(classroom.outstanding.first { $0.machineID == b.id }?.reason == OutstandingWork.interruptedReason)
        #expect(classroom.outstanding.count == 2)

        // Stopped as a whole: the lesson goes on, nothing is remembered.
        OutstandingStore.shared.update { $0 = [] }
        classroom.endLesson(model, targets: [a, b])
        let stopped = try #require(classroom.run)
        stopped.cancel()
        #expect(await AppTestEnvironment.wait { stopped.finished })
        #expect(classroom.outstanding.isEmpty)
    }

    @Test func aMacThatAnswersAfterTheCountdownTakesPart() async throws {
        let a = AppTestEnvironment.closedHost("imac01"), b = AppTestEnvironment.closedHost("imac02")
        let probe = Probe()
        let model = model(off: [a, b], [a, b], probe: probe)
        defer { cleanUp(model) }
        collectPlan(warn: true)
        model.statusProbe = { _, _, _, _ in AppTestEnvironment.status(user: "") }
        try await finishEndLesson(model) {
            classroom.endLesson(model, targets: [a, b])
            probe.wake(a)
        }
        let rest = try #require(model.batches.first { $0.title == "Zakończenie zajęć" })
        #expect(rest.jobs.first { $0.machine.id == a.id }?.state == .failed, "komputer, który odpowiada, pominięto")
        #expect(rest.jobs.first { $0.machine.id == b.id }?.state == .skipped)
        #expect(classroom.run?.unreachableNames == ["imac02"])
        #expect(classroom.run?.late.isEmpty == true)
    }

    /// Back after the warning with a student (who saw none), or impossible to ask: nothing is closed there, whatever the
    /// teacher chose about logged-in students, and its work waits on the list.
    @Test func aMacBackAfterTheWarningWithAStudentIsLeftAlone() async throws {
        let macs = ["imac01", "imac05", "imac06", "imac07"].map { AppTestEnvironment.closedHost($0) }
        let probe = Probe()
        let model = model(off: Array(macs[1...]), macs, probe: probe)
        defer { cleanUp(model); StartedLessonStore.shared.update { $0 = [] } }
        collectPlan(warn: true)
        let empty = macs[0].id, student = macs[1].id, silent = macs[2].id
        model.statusProbe = { m, _, _, _ in
            AppTestEnvironment.status(user: m.id == student ? "uczen" : m.id == silent ? nil : "")
        }
        StartedLessonStore.shared.started(on: macs)
        try await finishEndLesson(model) {
            classroom.endLesson(model, targets: macs)
            macs[1...].forEach { probe.wake($0) }
        }
        let run = try #require(classroom.run)
        let rest = try #require(model.batches.first { $0.title == "Zakończenie zajęć" })
        let states = rest.jobs.map(\.state)
        #expect(states == [.failed, .skipped, .skipped, .failed], "\(states)")
        #expect(rest.skippedLoggedIn)
        #expect(run.unreachableNames.isEmpty && !run.outcome.clean)
        #expect(run.outcome.text.contains("niczego nie zamknięto na: imac05, imac06."), "\(run.outcome.text)")
        #expect(run.collectNote(student)?.text.contains("ktoś jest na nim zalogowany") == true)
        let reasons = Dictionary(uniqueKeysWithValues: classroom.outstanding.map { ($0.machineID, $0.reason) })
        #expect(reasons.count == 4)
        #expect(reasons[student] == "na komputerze nie pokazano ostrzeżenia, a ktoś jest na nim zalogowany")
        #expect(reasons[silent] == "na komputerze nie pokazano ostrzeżenia, a nie udało się sprawdzić, czy ktoś jest zalogowany")
        // The lesson has not ended where it was left alone.
        #expect(Set(classroom.started.map(\.machineID)) == [student, silent])
        #expect(!classroom.started.contains { $0.machineID == empty })
    }

    /// „Pomiń niedostępne” off: the warning is tried on a Mac that is off and fails instead of being skipped.
    @Test func aFailedWarningCountsAsNoWarning() async throws {
        let a = AppTestEnvironment.closedHost("imac01")
        let model = model(off: [a], [a], probe: Probe())
        defer { cleanUp(model) }
        model.skipUnreachable = false
        endPlan()
        model.statusProbe = { _, _, _, _ in AppTestEnvironment.status(user: "uczen") }
        try await finishEndLesson(model) { classroom.endLesson(model, targets: [a]) }
        let rest = try #require(model.batches.first { $0.title == "Zakończenie zajęć" })
        #expect(rest.jobs.map(\.state) == [.skipped])
        #expect(classroom.outstanding.isEmpty)      // the scenario does not collect
        #expect(classroom.run?.outcome.text.contains("niczego nie zamknięto na: imac01.") == true)
    }

    /// Without a warning: only „Pomiń komputery, przy których ktoś jest zalogowany” asks for the check of the Macs the
    /// question could say nothing about.
    @Test func macsSilentInTheQuestionAreCheckedWhenStudentsAreToBeSkipped() async throws {
        let a = AppTestEnvironment.closedHost("imac01"), b = AppTestEnvironment.closedHost("imac07")
        let model = model(off: [b], [a, b], probe: Probe())
        defer { cleanUp(model) }
        collectPlan(warn: false)
        model.statusProbe = { _, _, _, _ in AppTestEnvironment.status(user: "uczen") }
        let question = try #require(classroom.endConfirmation(model, targets: [a, b], silent: [b]))
        #expect(question.message.contains("przed końcem odliczania i nikt nie będzie na nich zalogowany"))
        // Back while the question was on screen.
        model.statuses[b.id] = HostStatus()
        model.perform(skipping: [a.id], reason: .loggedInUser, question.action)
        #expect(await AppTestEnvironment.wait { classroom.run?.finished == true })
        let rest = try #require(model.batches.first { $0.title == "Zakończenie zajęć" })
        #expect(rest.jobs.map(\.state) == [.skipped, .skipped])
        #expect(classroom.outstanding.map(\.machineID) == [b.id])
        #expect(classroom.outstanding.first?.reason
                == "przy pytaniu o zakończenie zajęć nie znano stanu komputera, a ktoś jest na nim zalogowany")

        // It answered, but its status was not known yet when the teacher confirmed.
        OutstandingStore.shared.update { $0 = [] }
        model.statuses[b.id] = HostStatus()
        model.perform(skipping: [a.id], reason: .loggedInUser) { classroom.endLesson(model, targets: [a, b]) }
        #expect(await AppTestEnvironment.wait { classroom.run?.finished == true })
        #expect(model.batches.first { $0.title == "Zakończenie zajęć" }?.jobs.map(\.state) == [.skipped, .skipped])
        #expect(classroom.outstanding.map(\.machineID) == [b.id])

        // Not asked to skip anybody: as before.
        OutstandingStore.shared.update { $0 = [] }
        model.statuses[b.id] = HostStatus()
        classroom.endLesson(model, targets: [b], silent: [b])
        #expect(await AppTestEnvironment.wait { classroom.run?.finished == true })
        #expect(model.batches.first { $0.title == "Zakończenie zajęć" }?.jobs.map(\.state) == [.failed])
    }

    /// A scenario that only collects closes nothing: such a Mac takes part.
    @Test func collectingAloneNeedsNoWarning() async throws {
        let a = AppTestEnvironment.closedHost("imac01")
        let probe = Probe(), model = model(off: [a], [a], probe: probe)
        defer { cleanUp(model) }
        collectPlan(warn: true)
        classroom.config.end.logout = false
        model.statusProbe = { _, _, _, _ in AppTestEnvironment.status(user: "uczen") }
        try await finishEndLesson(model) {
            classroom.endLesson(model, targets: [a])
            probe.wake(a)
        }
        #expect(model.batches.first { $0.title == "Zakończenie zajęć" }?.jobs.map(\.state) == [.failed])
    }

    @Test func tooLittleSpaceIsAQuestionBeforeAnythingStarts() async throws {
        let a = AppTestEnvironment.closedHost("imac01"), b = AppTestEnvironment.closedHost("imac02")
        let model = model(off: [], [a, b], probe: Probe())
        defer { cleanUp(model) }
        model.diskSpace = DiskSpace { _ in 10_000_000_000 }
        // imac02 cannot be measured; without the Unity caches the work is small.
        model.folderSizes = { _, _, _, skip, _ in [a.id: skip ? 1_000_000_000 : 40_000_000_000] }
        let preflight = CollectPreflight()
        var skip = false, started = 0
        let request = CollectPreflight.Request(targets: [a, b], sources: { _ in [LessonSource(path: "/Users/student/Public/cmcr")] },
                                               projectFilesOnly: { skip }, useProjectFilesOnly: { skip = true },
                                               chooseFolder: {}) { _ in started += 1 }
        preflight.start(model, request)
        #expect(await AppTestEnvironment.wait { preflight.question != nil })
        let q = try #require(preflight.question)
        #expect(q.shortage.unknown == ["imac02"] && q.canCollectProjectFilesOnly && q.canChooseFolder)
        #expect(started == 0 && model.batches.isEmpty)
        preflight.cancel()
        #expect(!preflight.isBusy && started == 0)

        preflight.start(model, request)
        #expect(await AppTestEnvironment.wait { preflight.question != nil })
        preflight.goOnAnyway()
        #expect(started == 1 && !preflight.isBusy)

        preflight.start(model, request)
        #expect(await AppTestEnvironment.wait { preflight.question != nil })
        preflight.useProjectFilesOnly()
        #expect(await AppTestEnvironment.wait { started == 2 })
        #expect(skip && preflight.question == nil)

        // Nothing could be measured: nothing blocks.
        model.folderSizes = { _, _, _, _, _ in [:] }
        preflight.start(model, request)
        #expect(await AppTestEnvironment.wait { started == 3 })
    }

    @Test func theFolderChosenInPlikiIsUsedByTheEndOfTheLessonInTheApp() async throws {
        let a = AppTestEnvironment.closedHost("imac01")
        let model = model(off: [], [a], probe: Probe())
        let before = model.files.prefs
        defer { model.files.prefs = before; cleanUp(model) }
        let chosen = model.settings.localFolder + "/inny"
        model.files.collectBase = chosen
        collectPlan(warn: false)
        classroom.endLesson(model, targets: [a])
        let run = try #require(classroom.run)
        #expect(run.plan.collectFolder?.deletingLastPathComponent().path == chosen)
        #expect(await AppTestEnvironment.wait { run.finished })
    }
}

@MainActor
@Suite struct LessonOutcomeTests {
    @Test func theSummarySaysWhoHandedInNothing() {
        let machines = ["imac01", "imac05", "imac09"].map { Machine(name: $0, address: "\($0).invalid", user: "a") }
        var end = LessonEndConfig()
        end.warn = false
        end.collect = true
        end.logout = true
        let run = LessonRun(plan: LessonPlan.end(end, settings: AppSettings()), machines: machines)
        for m in machines { for i in run.plan.steps.indices { run.update(m.id, i, .done("ok")) } }
        for m in machines { run.works[m.id] = CollectedWork(files: 3, bytes: 1_200_000, verdict: .work) }
        #expect(run.outcome.text == "Zebrano z 3 komputerów." && run.outcome.clean)
        #expect(run.collectNote(machines[0].id)?.text == "3 pliki, 1,2 MB")
        run.works[machines[1].id] = CollectedWork(files: 0, bytes: 0, verdict: .empty)
        run.works[machines[2].id] = CollectedWork(files: 2, bytes: 14_000, verdict: .onlyMaterials)
        #expect(run.outcome.text == "Zebrano z 1 komputera; bez pracy ucznia: imac05, imac09.")
        #expect(!run.outcome.clean)
        #expect(run.collectNote(machines[1].id)?.warning == true)
        #expect(run.collectNote(machines[2].id)?.text == "tylko materiały (2 pliki, 14 KB)")
    }
}
