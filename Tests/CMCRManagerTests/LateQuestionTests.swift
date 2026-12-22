import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Questions asked after a check in the background, whatever section is on screen by then (`AppModel.askLater`).
@MainActor
@Suite(.enabled(if: AppTestEnvironment.isIsolated, "uruchamiaj przez scripts/test.sh (izolowana konfiguracja)"))
struct LateQuestionTests {
    private func question(_ title: String) -> ConfirmRequest { ConfirmRequest(title: title, message: "", button: "OK") {} }

    @Test func aLateQuestionWaitsForTheOneOnScreen() {
        let model = AppTestEnvironment.makeModel([])
        model.retryConfirmation = question("ponowienie")
        model.askLater(question("pierwsze"))
        model.askLater(question("drugie"))
        #expect(model.lateQuestion == nil && model.retryConfirmation?.title == "ponowienie")
        // Closed: `confirmation(_:onClose:)` clears the question, then asks for the next one.
        model.retryConfirmation = nil
        model.showNextQuestion()
        #expect(model.lateQuestion?.title == "pierwsze")
        model.showNextQuestion()
        #expect(model.lateQuestion?.title == "pierwsze")
        model.lateQuestion = nil
        model.showNextQuestion()
        #expect(model.lateQuestion?.title == "drugie")
        model.lateQuestion = nil
        model.showNextQuestion()
        #expect(model.lateQuestion == nil)
    }

    @Test func anUpdateConfirmedInAnotherSectionBelongsToAktualizacje() async throws {
        let mac = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([mac])
        let inventory = try #require(CaskInventory.parse(CaskProgramsStateTests.answer().stdoutText))
        model.section = .jobs
        let batch = try #require(model.updateCaskPrograms(CaskUpdatePlan([(mac, inventory)])))
        #expect(batch.section == .updates && model.lastBatch[.updates]?.id == batch.id && model.lastBatch[.jobs] == nil)
        #expect(await AppTestEnvironment.wait { batch.finished })
    }
}
