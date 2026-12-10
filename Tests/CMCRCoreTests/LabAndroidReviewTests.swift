import Foundation
import Testing
@testable import CMCRCore

/// Review findings of the Android Studio update (CaskUpdate.swift, Scripts+CaskUpdates.swift), przegląd LAB-01/02/05.
@Suite struct LabAndroidReviewTests {

    /// LAB-05: the verb agrees with the number of Macs („naraz pobierają najwyżej 3 komputery”).
    @Test func confirmationVerbAgreesWithTheNumber() {
        let app = CaskApp.androidStudio
        #expect(CaskUpdateText.confirmation(app, computers: 1, parallel: 1).contains("naraz pobiera najwyżej 1 komputer."))
        for n in [2, 3, 4, 22] {
            #expect(CaskUpdateText.confirmation(app, computers: 12, parallel: n)
                .contains("naraz pobierają najwyżej \(Polish.computers(n))."), "\(n)")
        }
        for n in [5, 12, 13] {
            #expect(CaskUpdateText.confirmation(app, computers: 12, parallel: n)
                .contains("naraz pobiera najwyżej \(n) komputerów."), "\(n)")
        }
    }
}
