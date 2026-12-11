import AppKit
import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Fixes from the review of the audit branch in the app model (AUDIT REV-11, REV-12, REV-13, REV-17, REV-22).
@MainActor
@Suite(.serialized, .enabled(if: AppTestEnvironment.isIsolated, "uruchamiaj przez scripts/test.sh (izolowana konfiguracja)"))
struct RevG3appmodelTests {
    /// Every ssh connection of `model` fails at once with `message` on stderr, as ssh itself reports it. The
    /// ProxyCommand runs on this Mac: nothing goes to the network. Without shared connections, because ssh sends
    /// the ProxyCommand's stderr to /dev/null when ControlPersist is set.
    static func failConnections(of model: AppModel, with message: String) {
        model.settings.reuseConnections = false
        model.settings.extraSSHOptions = "UserKnownHostsFile=\(AppTestEnvironment.knownHostsFile.path)\n"
            + "ProxyCommand=/bin/sh -c 'echo \"\(message)\" >&2; exit 255'"
    }

    /// The last check found `jan` at the screen and `ola` in the background.
    static func studentsLoggedIn(on m: Machine, in model: AppModel) {
        var st = HostStatus()
        st.reachability = .online
        st.info = ["console": "jan", "sessions": "jan,ola", "mac": "aa:bb:cc:dd:ee:ff"]
        model.statuses[m.id] = st
    }
}

extension RevG3appmodelTests {
    // REV-11: a Mac whose check failed but which may still take the next action (sshd busy, a refused login that a
    // password fix or an unlocked Keychain undoes) keeps the students logged in before, so „Pomiń komputery
    // z zalogowanym uczniem” still leaves it out of a restart or logout.
    @Test(arguments: [
        ("kex_exchange_identification: read: Connection reset by peer", Reachability.error),
        ("Permission denied (publickey,password,keyboard-interactive).", Reachability.authFailed),
    ])
    func aMacThatMayStillTakeTheActionKeepsItsStudents(failure: String, expected: Reachability) async throws {
        let a = AppTestEnvironment.closedHost("imac07")
        let model = AppTestEnvironment.makeModel([a])
        Self.studentsLoggedIn(on: a, in: model)
        Self.failConnections(of: model, with: failure)
        model.refreshStatus([a])
        // The default 120 s, well above the status limit (30 s): the „reset by peer” case is retried, so a slow run
        // can spend a gate wait and two ssh attempts before the result arrives.
        #expect(await AppTestEnvironment.wait() { ![.online, .checking].contains(model.status(a).reachability) })
        #expect(model.status(a).reachability == expected, "\(model.status(a).message)")
        #expect(model.status(a).loggedInUsers == ["jan", "ola"],
                "komputer z błędem sprawdzenia liczy się jako „nikt nie jest zalogowany” – restart nie pominie ucznia")
        #expect(model.status(a).mac == "aa:bb:cc:dd:ee:ff")
    }
}

extension RevG3appmodelTests {
    // REV-12: „Zbierz prace” and cmcr-pull stream the remote „ls -l” to stderr; a later local failure (a full or
    // read-only disk) is a result never streamed – it goes into the log and the summary, not the last listing line.
    @Test func aLocalFailureAfterStreamedErrorOutputIsInTheLogAndTheSummary() async throws {
        let a = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([a])
        let listing = "remote: ls -l /Users/Shared/Prace\n-rw-r--r--  1 student  staff  2048 29 paź 10:01 projekt.key\n"
        let reason = "Nie można zapisać w /Volumes/Pendrive/Prace/imac01: No space left on device"
        let batch = try #require(model.runBatch("Zbierz prace", on: [a]) { _, job in
            OutputSink(job).callback(.stderr, Data(listing.utf8))
            return .failure(reason)
        })
        #expect(await AppTestEnvironment.wait() { batch.finished })
        let job = try #require(batch.jobs.first)
        #expect(job.output.contains(reason), "\(job.output)")
        #expect(job.summary.contains(reason), "podsumowanie: \(job.summary)")
        #expect(!job.summary.contains("projekt.key"))
        #expect(job.output.components(separatedBy: "projekt.key").count == 2, "\(job.output)")

        // The result repeats what was streamed and adds its own line: only that line is added.
        let both = try #require(model.runBatch("Pobieranie", on: [a]) { _, job in
            OutputSink(job).callback(.stderr, Data(listing.utf8))
            return CommandResult(exitCode: 1, stderr: Data((listing + "tar: Error exit delayed from previous errors\n").utf8))
        })
        #expect(await AppTestEnvironment.wait() { both.finished })
        let other = try #require(both.jobs.first)
        #expect(other.output.components(separatedBy: "projekt.key").count == 2, "\(other.output)")
        #expect(other.output.contains("tar: Error exit delayed"), "\(other.output)")
        #expect(other.summary.hasPrefix("tar: Error exit delayed"), "podsumowanie: \(other.summary)")
    }
}

extension RevG3appmodelTests {
    // REV-13, REV-22: a notice (a screenshot that could not be saved, a refused or failed Screen Sharing tunnel,
    // settings that could not be saved) is shown in every window that can raise it, not only in the main one – the
    // Screen Wall may be the only window left open on a projector (AUDIT WSP-03).
    @Test func everyWindowShowsNotices() {
        let roots: [(String, Any.Type)] = [
            ("Ściana ekranów", ScreenWallView.Body.self),
            ("Podgląd ekranu", ScreenWindowView.Body.self),
            ("Ustawienia", AppSettingsWindow.Body.self),
            ("okno główne", ConfigIssuesAlert.Body.self),
        ]
        for (name, type) in roots {
            #expect(String(reflecting: type).contains("NoticeAlert"), "\(name): \(String(reflecting: type))")
        }
    }

    // …and only one window shows it: the one the user works in.
    @Test func aNoticeIsShownInTheWindowInUse() {
        final class Window {}
        let main = Window(), wall = Window(), savePanel = Window()
        let open = [main, wall]
        #expect(NoticeWindows.pick(open, key: wall, main: wall, frontToBack: [wall, main]) === wall)
        #expect(NoticeWindows.pick(open, key: main, main: main, frontToBack: [main, wall]) === main)
        // The save panel of „Zapisz zrzut ekranu…” is still key: the Screen Wall it belongs to (main) shows it.
        #expect(NoticeWindows.pick(open, key: savePanel, main: wall, frontToBack: [savePanel, wall, main]) === wall)
        // The app is in the background: the front-most of its windows.
        #expect(NoticeWindows.pick(open, key: nil, main: nil, frontToBack: [wall, main]) === wall)
        // The main window is closed: only the Screen Wall is open.
        #expect(NoticeWindows.pick([wall], key: nil, main: main, frontToBack: [wall]) === wall)
        #expect(NoticeWindows.pick([Window](), key: nil, main: nil, frontToBack: []) == nil)
    }
}

extension RevG3appmodelTests {
    // REV-17: „Powtórz” on Macs removed from the list meanwhile – the participle agrees with the number.
    @Test(arguments: [
        (1, "Pominięto 1 komputer usunięty z listy komputerów."),
        (3, "Pominięto 3 komputery usunięte z listy komputerów."),
        (5, "Pominięto 5 komputerów usuniętych z listy komputerów."),
        (12, "Pominięto 12 komputerów usuniętych z listy komputerów."),
    ])
    func repeatingOnRemovedMacsSaysHowManyWereLeftOut(removed: Int, message: String) async throws {
        let hosts = (1...removed).map { AppTestEnvironment.closedHost(String(format: "imac%02d", $0)) }
        let model = AppTestEnvironment.makeModel(hosts)
        let batch = try #require(model.runBatch("Test", on: hosts) { _, _ in .failure("x") })
        #expect(await AppTestEnvironment.wait { batch.finished })
        model.machines = []
        model.retry(batch, on: batch.retryableMachines)
        #expect(model.toast?.message == message)
        #expect(!model.batches.contains { $0.title == "Test (ponowienie)" })
    }
}
