import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// A lesson action that covers only part of the lab; one test at a time: the lesson model is shared.
extension AppLogicTests {
    /// Macs that are on with a student, except the last `empty` ones (on, nobody logged in).
    private func lab(_ count: Int, empty: Int = 0) -> (AppModel, [Machine]) {
        StartedLessonStore.shared.update { $0 = [] }
        OutstandingStore.shared.update { $0 = [] }
        classroom.reloadOutstanding()
        let macs = (1...count).map { AppTestEnvironment.closedHost(String(format: "imac%02d", $0)) }
        let model = AppTestEnvironment.makeModel(macs)
        model.settings.localFolder = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-scope-\(UUID().uuidString)").path
        model.portProbe = { _, _ in true }
        model.folderSizes = { _, _, _, _, _ in [:] }
        for (i, m) in macs.enumerated() {
            var st = HostStatus()
            st.reachability = .online
            if i < count - empty { st.info = ["console": "student"] }
            model.statuses[m.id] = st
        }
        return (model, macs)
    }

    private func cleanUp(_ model: AppModel) {
        try? FileManager.default.removeItem(atPath: model.settings.localFolder)
        StartedLessonStore.shared.update { $0 = [] }
        OutstandingStore.shared.update { $0 = [] }
        classroom.setCollectLabel("")
        classroom.reloadOutstanding()
    }

    /// Only collects: nothing in this scenario needed a confirmation before.
    private func collectOnly() {
        endPlan()
        classroom.config.end.warn = false
        classroom.config.end.logout = false
        classroom.config.end.collect = true
    }

    @Test func endingOnPartOfTheLabAsksOnceAlsoWhenNothingIsDisruptive() async throws {
        let (model, macs) = lab(4, empty: 1)
        defer { cleanUp(model) }
        collectOnly()
        #expect(classroom.endConfirmation(model, targets: Array(macs[0..<3]), silent: []) == nil)

        let question = try #require(classroom.endConfirmation(model, targets: [macs[1]], silent: []))
        #expect(question.title == "Zakończyć zajęcia tylko na 1 z 4 komputerów?")
        #expect(question.message.contains("Poza zaznaczeniem: 2 komputery z zalogowanymi uczniami (imac01, imac03)."))
        #expect(!question.destructive && question.targets?.map(\.id) == [macs[1].id])
        let wider = try #require(question.wider)
        #expect(wider.narrowLabel == "Tylko zaznaczone (1)")
        #expect(wider.label == "Także pozostałe z zalogowanymi uczniami (razem 3)")
        #expect(wider.targets.map(\.name) == ["imac01", "imac02", "imac03"])

        // The sheet's „Pomiń komputery…” survives the checks that the added Macs need first.
        model.perform(skipping: [macs[0].id], reason: .loggedInUser, wider.action)
        #expect(await AppTestEnvironment.wait { classroom.run?.machines.count == 3 && classroom.run?.finished == true })
        let batch = try #require(model.batches.first { $0.title == "Zakończenie zajęć" })
        #expect(batch.jobs.first { $0.machine.id == macs[0].id }?.state == .skipped)
        #expect(batch.jobs.filter { $0.state != .skipped }.count == 2)
    }

    @Test func askingToEndPresentsTheQuestionOrStartsAtOnce() async throws {
        let (model, macs) = lab(2)
        defer { cleanUp(model) }
        collectOnly()
        var asked: [ConfirmRequest] = []
        let before = classroom.run?.id
        classroom.askToEnd(model, targets: [macs[0]]) { asked.append($0) }
        #expect(await AppTestEnvironment.wait { asked.count == 1 })
        #expect(classroom.run?.id == before && model.batches.isEmpty)
        classroom.askToEnd(model, targets: macs) { asked.append($0) }
        #expect(await AppTestEnvironment.wait { classroom.run?.id != before && classroom.run?.finished == true })
        #expect(asked.count == 1)
    }

    @Test func theLessonRemembersTheMacsItWasStartedOn() async throws {
        let (model, macs) = lab(3, empty: 3)
        defer { cleanUp(model) }
        var start = LessonStartConfig()
        start.wake = false
        start.sendMaterials = false
        start.openApps = false
        start.greet = true
        classroom.config.start = start
        // imac03 is known to be off: the lesson does not start there.
        var off = HostStatus()
        off.reachability = .offline
        model.statuses[macs[2].id] = off
        model.skipUnreachable = true
        classroom.startLesson(model, targets: macs)
        #expect(await AppTestEnvironment.wait { classroom.run?.finished == true })
        #expect(classroom.started.map(\.machineName) == ["imac01", "imac02"])
        // Switched on later and started with „Powtórz na nieudanych”: remembered like the others.
        let first = try #require(model.batches.first { $0.title == "Rozpoczęcie zajęć" })
        model.retry(first, on: [macs[2]])
        let again = try #require(model.batches.first)
        #expect(await AppTestEnvironment.wait { again.finished && again.doneTitle == "Zajęcia rozpoczęte" })
        #expect(classroom.started.contains { $0.machineID == macs[2].id })
        StartedLessonStore.shared.ended(on: [macs[2].id])
        classroom.reloadOutstanding()

        collectOnly()
        let question = try #require(classroom.endConfirmation(model, targets: [macs[0]], silent: []))
        #expect(question.message.contains("Zajęcia rozpoczęto też na 1 komputerze spoza zaznaczenia (imac02)."))
        #expect(question.wider?.targets.map(\.name) == ["imac01", "imac02"])
        #expect(question.wider?.label == "Także pozostałe z uczniami lub z rozpoczętymi zajęciami (razem 2)")

        // Cancelled during the countdown: the lesson goes on. Ended: forgotten on these Macs only.
        classroom.config.end.warn = true
        classroom.endLesson(model, targets: [macs[0]])
        let cancelled = try #require(classroom.run)
        #expect(await AppTestEnvironment.wait { cancelled.phase == "Odliczanie" })
        cancelled.cancel()
        #expect(await AppTestEnvironment.wait { cancelled.finished })
        #expect(classroom.started.count == 2)
        classroom.config.end.warn = false
        classroom.endLesson(model, targets: [macs[0]])
        let ended = try #require(classroom.run)
        #expect(await AppTestEnvironment.wait { ended.finished })
        #expect(classroom.started.map(\.machineName) == ["imac02"])
        #expect(classroom.endConfirmation(model, targets: [macs[1]], silent: []) == nil)
    }

    @Test func theConfirmationShowsTheClassAndTheFolder() async throws {
        let (model, macs) = lab(1)
        defer { cleanUp(model) }
        collectOnly()
        classroom.config.end.logout = true
        #expect(try #require(classroom.endConfirmation(model, targets: macs, silent: [])).message.contains("Klasa lub temat: nie podano"))
        classroom.setCollectLabel("3A Unity")
        let first = try #require(classroom.endConfirmation(model, targets: macs, silent: []))
        #expect(first.wider == nil && first.destructive && first.title == "Zakończyć zajęcia na 1 komputerze?")
        #expect(first.message.contains("Klasa lub temat: „3A Unity”\n"), "\(first.message)")
        #expect(first.message.contains("Prace trafią do folderu: ") && first.message.contains(" 3A Unity"))
        classroom.endLesson(model, targets: macs)
        let run = try #require(classroom.run)
        #expect(await AppTestEnvironment.wait { run.finished })
        // The label stays, but from now on it is from an earlier lesson – until the teacher types one.
        #expect(classroom.config.end.collectLabel == "3A Unity" && classroom.config.end.labelIsFromEarlierLesson())
        #expect(try #require(classroom.endConfirmation(model, targets: macs, silent: [])).message
            .contains("„3A Unity” – z poprzednich zajęć"))
        classroom.setCollectLabel("3A Unity")
        #expect(classroom.config.end.labelIsFromEarlierLesson())
        classroom.setCollectLabel("3B")
        #expect(!classroom.config.end.labelIsFromEarlierLesson())
    }

    @Test func anAutomaticSelectionChangeCanBeUndone() throws {
        let (model, macs) = lab(3)
        defer { cleanUp(model) }
        let all = Set(macs.map(\.id))
        model.selection = all
        model.changeSelection(to: [macs[1].id])
        let toast = try #require(model.toast)
        #expect(toast.message == "Zmieniono zaznaczenie: imac02 (poprzednio 3)" && toast.previousSelection == all)
        model.restoreSelection(all)
        #expect(model.selection == all && model.toast == nil)
        model.changeSelection(to: all)
        #expect(model.toast == nil)

        // The screen of one Mac: its own window, the selection stays. Several, or no window to open: with the way back.
        var opened: [UUID] = []
        model.openScreenWindow = { opened.append($0) }
        model.showScreens([macs[0].id])
        #expect(opened == [macs[0].id] && model.selection == all && model.toast == nil)
        model.showScreens([macs[0].id, macs[1].id])
        #expect(model.selection.count == 2 && model.toast?.previousSelection == all && model.section == .screens)
        model.selection = all
        #expect(model.dropFiles([URL(fileURLWithPath: "/tmp/a.txt")], on: macs[0]) && model.toast?.previousSelection == nil)
        model.selection = [macs[1].id]
        #expect(model.dropFiles([URL(fileURLWithPath: "/tmp/a.txt")], on: macs[0]) && model.toast?.previousSelection == [macs[1].id])
    }
}
