import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Aktualizacje › Programy z Homebrew (AppModel+CaskPrograms.swift): what is remembered of checks and updates.
@Suite struct CaskProgramsStateTests {
    static let mac = Machine(name: "imac01", address: "192.0.2.1", user: "admin")

    static func answer(_ code: Int32 = 0) -> CommandResult {
        let json = #"{"casks":[{"token":"kafle","name":["Kafle"],"installed":"1","version":"2","artifacts":[{"app":["Kafle.app"]}]},"#
            + #"{"token":"lisek","name":["Lisek"],"installed":"1","version":"2","artifacts":[{"app":["Lisek.app"]}]}]}"#
        let out = "CMCR:CASKS\tinfo\t\t\nCMCR:CASKS\tapp\tKafle.app\t1\nCMCR:CASKS\tapp\tLisek.app\t1\nCMCR:CASKS\tjson\t"
            + Data(json.utf8).base64EncodedString() + "\n"
        return CommandResult(exitCode: code, stdout: Data(out.utf8), started: true, endCode: code)
    }

    @Test func updatesCorrectTheList() {
        var s = CaskProgramsState()
        #expect(s.record(Self.answer(), on: Self.mac.id)?.programs.count == 2)
        s.record(["kafle": .updated, "lisek": .open(["jan"])], on: Self.mac.id)
        let overview = CaskOverview(s.checked([Self.mac]))
        #expect(overview.current == ["Kafle"])
        #expect(overview.outdated.map(\.open) == ["otwarty u: imac01 (jan)"])
        // A failed update changes nothing on the list; an unknown Mac is left out.
        s.record(["lisek": .failed], on: Self.mac.id)
        s.record(["lisek": .updated], on: UUID())
        #expect(CaskOverview(s.checked([Self.mac])).outdated.map(\.token) == ["lisek"])
    }

    @Test func failedAndCancelledChecks() {
        var s = CaskProgramsState()
        _ = s.record(Self.answer(), on: Self.mac.id)
        #expect(s.record(CommandResult(exitCode: -1, cancelled: true), on: Self.mac.id) == nil)
        #expect(s.checked([Self.mac]).count == 1, "a cancelled check keeps the last answer")
        #expect(s.record(CommandResult(exitCode: 0, stdout: Data("nic\n".utf8), started: true), on: Self.mac.id) == nil)
        #expect(s.checked([Self.mac]).isEmpty, "an old list must not be offered after a failed check")
        #expect(s.failures([Self.mac]).map(\.error) == ["Nie udało się odczytać listy programów z Homebrew."])
    }
}
