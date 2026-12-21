import Foundation
import Testing
@testable import CMCRCore

/// Collecting work at the end of a lesson must not lose anybody's work.
@Suite struct CollectDestinationTests {
    /// The folder chosen in Pliki applies to the end of the lesson; settings that never chose one keep theirs.
    @Test func theFolderChosenInPlikiIsUsedByTheEndOfTheLesson() {
        var settings = AppSettings()
        settings.localFolder = "/tmp/cmcr"
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let old = LessonPlan.end(LessonEndConfig(), settings: settings, date: date)
        #expect(old.collectFolder?.deletingLastPathComponent().path == "/tmp/cmcr/zebrane")
        #expect(LessonPlan.end(LessonEndConfig(), settings: settings, collectBase: FilesPreferences().collectBase(settings),
                               date: date).collectFolder == old.collectFolder)
        var prefs = FilesPreferences()
        prefs.collectFolder = "/Volumes/Dysk/prace"
        let chosen = LessonPlan.end(LessonEndConfig(), settings: settings, collectBase: prefs.collectBase(settings), date: date)
        #expect(chosen.collectFolder?.deletingLastPathComponent().path == "/Volumes/Dysk/prace")
        #expect(chosen.collectFolder?.lastPathComponent == old.collectFolder?.lastPathComponent)
    }
}
