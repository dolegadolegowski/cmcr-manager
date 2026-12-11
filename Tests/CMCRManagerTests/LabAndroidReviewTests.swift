import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Review findings of Android Studio in Aktualizacje › Aktualizacje aplikacji (UpdatesView.swift,
/// AppModel+CaskUpdates.swift), przegląd LAB-04/20.
@MainActor
@Suite struct LabAndroidReviewAppTests {
    /// LAB-20: „Zamknij i aktualizuj…” quits Android Studio on the iMacs first – one action, one symbol: the symbol of
    /// Aplikacje › „Zamknij” (xmark.circle), not xmark.app (removed for the same reason in UI-33).
    @Test func quitAndUpdateHasTheSymbolOfQuittingAnApp() throws {
        let quit = try RevR6appTests.symbols(of: "Zamknij", in: "AppsView.swift")
        #expect(quit == ["xmark.circle"])
        #expect(try RevR6appTests.symbols(of: "Zamknij i aktualizuj…", in: "UpdatesView.swift") == quit)
        for file in SymbolAvailabilityTests.appSources {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("\"xmark.app\""), "\(file.lastPathComponent)")
        }
    }

    static func check(_ users: String) -> CommandResult {
        CommandResult(exitCode: 0, stdout: Data("CMCR:CASK\tandroid-studio\t1.0\t2.0\tbrew\t\(users)\t\t1.0\t\n".utf8), started: true)
    }

    /// LAB-04: the quick check right before „Zamknij i aktualizuj…” replaces the accounts remembered from the update
    /// that skipped the Mac; a Mac where the app is closed now leaves the list, one that could not be checked stays.
    @Test func openCheckReplacesTheRememberedAccounts() {
        var s = CaskUpdateState()
        let a = UUID(), b = UUID(), c = UUID()
        s.openOn = [a: ["jan"], b: ["ewa"], c: ["kuba"]]
        #expect(s.recordOpenCheck(Self.check("ola"), on: a, app: .androidStudio) == ["ola"])
        #expect(s.recordOpenCheck(Self.check(""), on: b, app: .androidStudio) == [])
        #expect(s.recordOpenCheck(CommandResult(exitCode: 255, started: false), on: c, app: .androidStudio) == nil)
        #expect(s.openOn == [a: ["ola"], c: ["kuba"]])
    }

    /// LAB-04: the destructive question names the Macs and students where the app is open now (as cmcrctl
    /// cask-update --quit-running does), and only those Macs get the app closed.
    @Test func quitQuestionNamesWhoHasTheAppOpenNow() {
        let m5 = Machine(name: "imac05", address: "imac05.local", user: "admin")
        let m7 = Machine(name: "imac07", address: "imac07.local", user: "admin")
        let m9 = Machine(name: "imac09", address: "imac09.local", user: "admin")
        // At 8:00 jan had it open on imac05; at 11:30 ola has, imac07 is closed now, imac09 could not be checked.
        let plan = CaskQuitPlan(app: .androidStudio, targets: [m5, m7, m9], openNow: [m5.id: ["ola"], m7.id: []])
        #expect(plan.destructive)
        #expect(plan.quitOn == [m5.id])
        #expect(plan.message.contains("zostanie zamknięte u uczniów na: imac05 (ola), a potem zaktualizowane"))
        #expect(!plan.message.contains("jan") && !plan.message.contains("imac07 (") && !plan.message.contains("imac09 ("))
        #expect(plan.message.contains("imac07, imac09") && plan.message.contains("tylko zaktualizowane"))
        // Nobody has it open any more: a plain update, nothing is closed.
        let none = CaskQuitPlan(app: .androidStudio, targets: [m5, m7], openNow: [m5.id: [], m7.id: []])
        #expect(!none.destructive && none.quitOn.isEmpty)
        #expect(none.message.contains("nie jest już otwarte") && none.message.contains("imac05, imac07"))
        // Account names from the Mac are escaped.
        let odd = CaskQuitPlan(app: .androidStudio, targets: [m5], openNow: [m5.id: ["a\u{1B}[2Jb"]])
        #expect(!odd.message.contains("\u{1B}"))
    }
}
