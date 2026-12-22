import Foundation
import Testing
@testable import CMCRCore

@Suite struct LessonScopeTests {
    private let macs = (1...15).map { Machine(name: String(format: "imac%02d", $0), address: "imac\($0).invalid", user: "a") }
    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_798_000_000))!

    private func started(_ list: ArraySlice<Machine>, _ date: Date) -> [StartedLesson] {
        list.map { StartedLesson(machineID: $0.id, machineName: $0.name, date: date) }
    }

    @Test func studentsOutsideTheSelectionAreCountedAndNamed() {
        let scope = LessonScope(machines: macs, chosen: [macs[14].id]) { _ in true }
        #expect(scope.studentsText(limit: 2) == "Poza zaznaczeniem: 14 komputerów z zalogowanymi uczniami (imac01, imac02…)")
        #expect(scope.studentsText()?.hasSuffix("imac13, imac14)") == true)
        #expect(scope.startedText() == nil && !scope.isComplete)
        let one = LessonScope(machines: macs, chosen: Set(macs.dropFirst().map(\.id))) { _ in true }
        #expect(one.studentsText() == "Poza zaznaczeniem: 1 komputer z zalogowanym uczniem (imac01)")
        #expect(LessonScope(machines: macs, chosen: Set(macs.map(\.id))) { _ in true }.isComplete)
        #expect(LessonScope(machines: macs, chosen: []) { _ in false }.isComplete)
    }

    @Test func macsTheLessonWasStartedOnAreNamedOnlyTheSameDay() {
        let list = started(macs[0..<4], noon)
        let chosen: Set<UUID> = [macs[0].id]
        let student = macs[1].id
        let today = LessonScope(machines: macs, chosen: chosen, started: list, now: noon.addingTimeInterval(3600)) { $0.id == student }
        #expect(today.withStudents.map(\.name) == ["imac02"])
        #expect(today.startedText() == "Zajęcia rozpoczęto też na 2 komputerach spoza zaznaczenia (imac03, imac04)")
        #expect(today.leftOut.count == 3)
        #expect(LessonScope(machines: macs, chosen: chosen, started: list, now: noon.addingTimeInterval(86_400)) { _ in false }.isComplete)
        // A Mac removed from the list is not missing.
        #expect(LessonScope(machines: [macs[0]], chosen: chosen, started: list, now: noon) { _ in false }.isComplete)
    }

    @Test func theButtonSaysHowMany() {
        #expect(LessonScope.buttonTitle("Zakończ zajęcia", chosen: 1, of: 15) == "Zakończ zajęcia na 1 z 15")
        #expect(LessonScope.buttonTitle("Zakończ zajęcia", chosen: 15, of: 15) == "Zakończ zajęcia")
        #expect(LessonScope.buttonTitle("Zakończ zajęcia", chosen: 0, of: 15) == "Zakończ zajęcia")
    }

    @Test func theStoreKeepsTheDayAndForgetsEndedLessons() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-scope-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StartedLessonStore.at(dir)
        #expect(store.started(on: [macs[9]], date: noon.addingTimeInterval(-86_400)) == nil)
        #expect(store.started(on: Array(macs[0..<3]), date: noon) == nil)
        #expect(store.started(on: [macs[3], macs[0]], date: noon.addingTimeInterval(60)) == nil)
        #expect(Set(store.load().map(\.machineName)) == ["imac01", "imac02", "imac03", "imac04"])
        #expect(store.load().count == 4)
        store.ended(on: [macs[0].id, macs[1].id])
        // Read again by another process.
        #expect(Set(StartedLessonStore.at(dir).load().map(\.machineName)) == ["imac03", "imac04"])
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        // The end of an earlier lesson, repeated: the lesson started since goes on.
        store.ended(on: [macs[2].id, macs[3].id], before: noon.addingTimeInterval(30))
        #expect(store.load().map(\.machineName) == ["imac04"])
    }

    @Test func aLabelKnowsWhetherItIsFromAnEarlierLesson() throws {
        // A file from an older version has no date: the label was typed before.
        var end = try JSONDecoder().decode(LessonEndConfig.self, from: Data(#"{"collectLabel": "3A"}"#.utf8))
        #expect(end.labelIsFromEarlierLesson(now: noon))
        end.collectLabelDate = noon
        #expect(!end.labelIsFromEarlierLesson(now: noon.addingTimeInterval(60)))
        #expect(end.labelIsFromEarlierLesson(now: noon.addingTimeInterval(86_400)))
        #expect(try JSONDecoder().decode(LessonEndConfig.self, from: JSONEncoder().encode(end)) == end)
        end.collectLabel = " "
        end.collectLabelDate = nil
        #expect(!end.labelIsFromEarlierLesson(now: noon))
    }
}
