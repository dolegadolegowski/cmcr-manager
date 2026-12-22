import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// „Zastąp pliki uczniów” in Zajęcia and the replacement question in Pliki › Wyślij. Part of `AppLogicTests`, which runs
/// one test at a time: the lesson model is shared.
extension AppLogicTests {
    private func setMaterials(replace: Bool) {
        var start = LessonStartConfig()
        start.wake = false
        start.greet = false
        start.sendMaterials = true
        start.materialsFolder = "/nie/ma/takiego"
        start.replaceMaterials = replace
        classroom.config.start = start
    }

    @Test func keepingStudentsFilesNeedsNoQuestion() {
        let a = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([a])
        setMaterials(replace: false)
        #expect(classroom.replaceMaterialsConfirmation(model, targets: [a]) == nil)
        // Without the materials step there is nothing to replace either.
        setMaterials(replace: true)
        classroom.config.start.sendMaterials = false
        #expect(classroom.replaceMaterialsConfirmation(model, targets: [a]) == nil)
    }

    @Test func replacingIsConfirmedAtTheStartAndAtARetry() async throws {
        let a = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([a])
        setMaterials(replace: true)
        let request = try #require(classroom.replaceMaterialsConfirmation(model, targets: [a]))
        #expect(request.destructive && request.targets?.map(\.id) == [a.id])
        #expect(request.message.contains("zostaną zastąpione") && request.button == "Zastąp i rozpocznij")
        #expect(model.batches.isEmpty, "zajęcia zaczęły się przed potwierdzeniem")
        // As the confirmation sheet runs it.
        model.perform(skipping: [], reason: .loggedInUser,
                      confirmation: BatchConfirmation(button: request.button, destructive: request.destructive),
                      request.action)
        let run = try #require(classroom.run)
        #expect(await AppTestEnvironment.wait { run.finished })
        // The mode belongs to the run: switching it off meanwhile does not change what a retry does.
        classroom.config.start.replaceMaterials = false
        #expect(run.plan.materialsExisting == .replace)
        let batch = try #require(model.batches.first { $0.title == "Rozpoczęcie zajęć" })
        model.retry(batch, on: [a])
        #expect(model.retryConfirmation?.button == "Zastąp i rozpocznij")
    }

    /// A Mac left out as unreachable is not listed; a lesson that wakes the Macs lists them all.
    @Test func theQuestionListsTheMacsTheLessonRunsOn() {
        let a = AppTestEnvironment.closedHost("imac01"), b = AppTestEnvironment.closedHost("imac02")
        let model = AppTestEnvironment.makeModel([a, b])
        model.skipUnreachable = true
        var off = HostStatus()
        off.reachability = .offline
        model.statuses = [b.id: off]
        setMaterials(replace: true)
        #expect(classroom.replaceMaterialsConfirmation(model, targets: [a, b])?.targets?.map(\.name) == ["imac01"])
        #expect(classroom.replaceMaterialsConfirmation(model, targets: [b]) == nil)
        classroom.config.start.wake = true
        #expect(classroom.replaceMaterialsConfirmation(model, targets: [a, b])?.targets?.count == 2)
    }

    @Test func pushingFromFilesAsksAboutReplacedFiles() {
        let a = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([a])
        var sent = false
        let request = model.files.pushConfirmation(to: model.settings.sharedFolder, on: [a]) { sent = true }
        #expect(request.targets?.map(\.id) == [a.id] && request.destructive && !sent)
        #expect(request.message.contains("Pliki o tych samych nazwach") && request.message.contains("zostaną zastąpione"))
        request.action()
        #expect(sent)
    }
}
