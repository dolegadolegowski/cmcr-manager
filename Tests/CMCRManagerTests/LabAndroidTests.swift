import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Android Studio in Aktualizacje › Aktualizacje aplikacji (AppModel+CaskUpdates.swift): which Macs an update skipped
/// because a student had the app open (offered „Zamknij i aktualizuj…” after a separate confirmation), and the checks.
@Suite struct LabAndroidStateTests {
    static let skippedOutput = """
        → Homebrew 7.0.15
        ↷ Android Studio jest otwarte u: jan, ola – pominięto (uczeń mógłby stracić niezapisaną pracę).
        """

    @Test func aSkippedMacIsListedWithItsStudents() {
        var s = CaskUpdateState()
        let id = UUID()
        s.record(CommandResult(exitCode: ScriptCode.caskAppRunning, stdout: Data(Self.skippedOutput.utf8), started: true),
                 on: id, policy: .skip)
        #expect(s.openOn[id] == ["jan", "ola"])
        // Updated afterwards (closed by the student, or by „Zamknij i aktualizuj…”): no longer listed, check stale.
        s.checks[id] = .init(status: CaskStatus(token: "android-studio", installed: "1", latest: "2", source: .brew))
        s.record(CommandResult(exitCode: 0, started: true), on: id, policy: .quit(users: ["jan"]))
        #expect(s.openOn[id] == nil && s.checks[id] == nil)
    }

    /// Closing was tried and the app stayed (e.g. „Czy zakończyć?”): the Mac is not offered for closing again.
    @Test func aFailedCloseIsNotOfferedAgain() {
        var s = CaskUpdateState()
        let id = UUID()
        s.openOn[id] = ["jan"]
        s.record(CommandResult(exitCode: ScriptCode.caskAppRunning, stderr: Data("✘ Android Studio nie zamknęło się u: jan".utf8),
                               started: true), on: id, policy: .quit(users: ["jan"]))
        #expect(s.openOn[id] == nil)
    }

    /// A cancelled job, a connection that broke off and other failures leave what is known as it was or clear it.
    @Test func otherOutcomes() {
        var s = CaskUpdateState()
        let id = UUID()
        s.openOn[id] = ["jan"]
        s.record(CommandResult(exitCode: -1, cancelled: true), on: id, policy: .skip)
        #expect(s.openOn[id] == ["jan"])
        s.record(CommandResult(exitCode: ScriptCode.caskAppRunning, stdout: Data(Self.skippedOutput.utf8)), on: id, policy: .skip)
        #expect(s.openOn[id] == nil, "a code from a session that never started is not the script's")
        s.record(CommandResult(exitCode: ScriptCode.downloadStalled, started: true), on: id, policy: .skip)
        #expect(s.openOn[id] == nil)
    }

    @Test func checks() {
        var s = CaskUpdateState()
        let id = UUID()
        let ok = CommandResult(exitCode: 0, stdout: Data("CMCR:CASK\tandroid-studio\t1.0\t2.0\tbrew\tjan\t\t1.0\t\n".utf8), started: true)
        let status = s.recordCheck(ok, on: id, app: .androidStudio)
        #expect(status?.isOutdated == true && s.checks[id]?.status?.runningUsers == ["jan"])
        #expect(s.recordCheck(CommandResult(exitCode: 0, stdout: Data("nic\n".utf8), started: true), on: id, app: .androidStudio) == nil)
        #expect(s.checks[id]?.error == "Brak odpowiedzi o Android Studio.")
        #expect(s.recordCheck(CommandResult(exitCode: -1, cancelled: true), on: id, app: .androidStudio) == nil)
        #expect(s.checks[id]?.error == "Brak odpowiedzi o Android Studio.", "a cancelled check keeps the last answer")
    }
}
