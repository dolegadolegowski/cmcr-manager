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
        for policy in [CaskRunningPolicy.skip, .quit(users: ["jan"])] {
            let body = Scripts.caskUpgrade(.androidStudio, running: policy).body
            let fetch = try #require(body.range(of: "cask_brew fetch fetch --cask \"$TOKEN\""))
            let check = try #require(body.range(of: "cask_open_check \"nowa wersja jest już pobrana"))
            let install = try #require(body.range(of: "cask_brew install \"$@\""))
            #expect(fetch.upperBound < check.lowerBound && check.upperBound < install.lowerBound)
            #expect(body.contains("cask_open_check \"\" early\n"), "no download for a Mac that is skipped anyway")
            #expect(!body.contains("brew upgrade --cask \"$TOKEN\" ") && body.contains("set -- upgrade --cask \"$TOKEN\""))
        }
    }

    /// LAB-02: Zatrzymaj / Ctrl-C / the ssh safety net signal the job's process group. brew gets a group of its own,
    /// and on exit the script stops it only while it downloads – never while Homebrew moves the app.
    @Test func brewIsNotStoppedInTheMiddleOfInstalling() throws {
        let body = Scripts.caskUpgrade(.androidStudio).body
        let run = try PlutilMacOS15Tests.fragment(body, from: "cask_brew() {", to: "BREW_PID=$!")
        #expect(run.contains("set -m") && run.contains("( with_askpass brew \"$@\" </dev/null"))
        let flat = body.replacingOccurrences(of: "\n *", with: "\n", options: .regularExpression)
        #expect(flat.contains("BREW_PID=$!\nset +m"))
        let finish = try PlutilMacOS15Tests.fragment(flat, from: "cask_finish() {", to: "trap cask_finish EXIT")
        #expect(finish.contains("if [ \"$BREW_KIND\" = fetch ] || [ \"$PHASE\" = download ]; then\ncask_kill_tree \"$BREW_PID\" 2\nelse"))
        #expect(finish.contains("nie przerywam go w trakcie kopiowania"))
    }

    /// The same `set -m` … `&` … `set +m` in a non-interactive bash without a terminal (as over ssh): the background
    /// job leads a process group of its own, its children stay in it, a later job is back in the shell's group, and
    /// nothing is printed.
    @Test func backgroundJobGetsItsOwnProcessGroup() async throws {
        let r = try await LabAndroidTests.bash("""
        G=$(ps -o pgid= -p $$ | tr -d ' ')
        set -m
        ( sleep 2; : ) &
        P=$!
        set +m
        # Output elsewhere: its sleep outlives `kill $Q` and would keep the test's output open for 2 s.
        ( sleep 2; : ) >/dev/null 2>&1 &
        Q=$!
        sleep 0.3
        echo "own=$(ps -o pgid= -p $P | tr -d ' ')/$P kids=$(ps -o pgid= -p $(pgrep -P $P) | tr -d ' ') back=$(ps -o pgid= -p $Q | tr -d ' ')/$G"
        kill -TERM -- -$P; kill $Q; wait 2>/dev/null
        """)
        let line = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = Dictionary(uniqueKeysWithValues: line.split(separator: " ").compactMap { part -> (String, String)? in
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        })
        let own = (f["own"] ?? "").split(separator: "/").map(String.init)
        let back = (f["back"] ?? "").split(separator: "/").map(String.init)
        #expect(own.count == 2 && own[0] == own[1], "\(r.out) \(r.err)")
        #expect(f["kids"] == own.first, "\(r.out)")
        #expect(back.count == 2 && back[0] == back[1], "\(r.out)")
        // Nothing printed – except, now and then, bash 3.2's own report of a job-control race in the forked child
        // („child setpgid (P to P): Operation not permitted”), after which the parent's setpgid still put the job in
        // its own group (checked above).
        let printed = r.err.split(separator: "\n").filter { !$0.contains("child setpgid") || !$0.contains("Operation not permitted") }
        #expect(printed.isEmpty, "\(r.err)")
    }
}
