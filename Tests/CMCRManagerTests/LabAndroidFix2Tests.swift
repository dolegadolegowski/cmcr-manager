import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Przegląd LAB-22: „Zamknij i aktualizuj…” passes the accounts named in the confirmation to each Mac, and a Mac
/// where somebody else opened Android Studio meanwhile is listed again for a new confirmation.
@Suite struct LabAndroidFix2AppTests {
    static let m5 = Machine(name: "imac05", address: "imac05.local", user: "admin")
    static let m7 = Machine(name: "imac07", address: "imac07.local", user: "admin")

    /// The plan keeps the accounts as the check returned them (not the escaped text of the question) per Mac it closes.
    @Test func planCarriesTheConfirmedAccounts() {
        let plan = CaskQuitPlan(app: .androidStudio, targets: [Self.m5, Self.m7],
                                openNow: [Self.m5.id: ["jan", "ola"], Self.m7.id: []])
        #expect(plan.quitOn == [Self.m5.id])
        #expect(plan.quitUsers == [Self.m5.id: ["jan", "ola"]])
        #expect(plan.policy(for: Self.m5.id) == .quit(users: ["jan", "ola"]))
        #expect(plan.policy(for: Self.m7.id) == .skip, "a Mac where nobody had it open is only updated")
        let none = CaskQuitPlan(app: .androidStudio, targets: [Self.m5], openNow: [:])
        #expect(none.quitUsers.isEmpty && none.policy(for: Self.m5.id) == .skip)
    }

    /// Closing was confirmed for jan, but ola opened the app during the download: the Mac is skipped and listed with
    /// who has it open, so „Zamknij i aktualizuj…” can ask again.
    @Test func aMacSkippedForANewAccountIsListedAgain() {
        var s = CaskUpdateState()
        let id = UUID()
        let out = """
            → Homebrew 7.0.15
            ↷ Android Studio jest otwarte u: ola – pominięto: zamknięcia nie potwierdzono dla: ola (uczeń mógłby stracić niezapisaną pracę).
            """
        s.record(CommandResult(exitCode: ScriptCode.caskAppRunning, stdout: Data(out.utf8), started: true), on: id,
                 policy: .quit(users: ["jan"]))
        #expect(s.openOn[id] == ["ola"])
        // A close that was tried and failed (no „↷” line) is still not offered again.
        s.record(CommandResult(exitCode: ScriptCode.caskAppRunning, stderr: Data("✘ Android Studio nie zamknęło się u: jan".utf8),
                               started: true), on: id, policy: .quit(users: ["jan"]))
        #expect(s.openOn[id] == nil)
    }
}
