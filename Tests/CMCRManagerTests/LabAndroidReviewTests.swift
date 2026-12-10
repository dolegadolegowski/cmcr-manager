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
}
