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

    /// LAB-01: the download (`brew fetch`) comes first; the check whether a student has the app open runs after it,
    /// right before `brew upgrade` replaces the app (from the cache). With the default policy also before the download.
    @Test func openCheckRunsAfterTheDownloadRightBeforeTheInstall() throws {
        for policy in [CaskRunningPolicy.skip, .quit] {
            let body = Scripts.caskUpgrade(.androidStudio, running: policy).body
            let fetch = try #require(body.range(of: "cask_brew fetch fetch --cask \"$TOKEN\""))
            let check = try #require(body.range(of: "cask_open_check \"nowa wersja jest już pobrana"))
            let install = try #require(body.range(of: "cask_brew install \"$@\""))
            #expect(fetch.upperBound < check.lowerBound && check.upperBound < install.lowerBound)
            #expect(body.contains("[ $QUIT = 1 ] || cask_open_check\n"), "skip: no download for a Mac that is skipped anyway")
            #expect(!body.contains("brew upgrade --cask \"$TOKEN\" ") && body.contains("set -- upgrade --cask \"$TOKEN\""))
        }
    }
}
