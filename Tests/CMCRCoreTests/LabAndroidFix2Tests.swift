import Foundation
import Testing
@testable import CMCRCore

/// Przegląd LAB-22: „Zamknij i aktualizuj…” / `--quit-running` closes Android Studio only for the accounts the
/// destructive confirmation named. The check runs right before the install (after the download, which can take many
/// minutes); a Mac where somebody else has the app open by then is skipped and nothing is closed there.
@Suite struct LabAndroidFix2Tests {

    /// The confirmed accounts reach the script as one quoted, space-separated list; names the script would not match
    /// exactly (spaces, quotes, „?” for an odd account, empty) are left out, so such an account is never closed.
    @Test func confirmedAccountsAreRenderedAndValidated() {
        let quit = Scripts.caskUpgrade(.androidStudio,
                                       running: .quit(users: ["jan", "ola.k", "jan", "a b", "?", "x;rm -rf /", "", "o'k", "kuba_2-a"]))
            .body
        #expect(quit.contains("QUIT=1; ADOPT=0"))
        #expect(quit.contains("QUITUSERS='jan ola.k kuba_2-a'\n"))
        let skip = Scripts.caskUpgrade(.androidStudio).body
        #expect(skip.contains("QUIT=0; ADOPT=0") && skip.contains("QUITUSERS=''\n"))
        #expect(CaskRunningPolicy.quit(users: ["ola", "?"]).confirmedUsers == ["ola"])
        #expect(CaskRunningPolicy.skip.confirmedUsers.isEmpty && !CaskRunningPolicy.skip.quits)
        #expect(CaskRunningPolicy.quit(users: []).quits)
    }

    @Test func unconfirmedAccounts() async throws {
        let r = try await LabAndroidTests.bash("""
        USERS="jan, ola, ?"; QUITUSERS="jan"; echo "1:$(cask_unconfirmed)"
        USERS="jan"; QUITUSERS="jan ola"; echo "2:$(cask_unconfirmed)"
        USERS="jan.k"; QUITUSERS="jan"; echo "3:$(cask_unconfirmed)"
        USERS="jan"; QUITUSERS=""; echo "4:$(cask_unconfirmed)"
        """)
        #expect(r.out == "1:ola, ?\n2:\n3:jan.k\n4:jan\n", "\(r.err)")
    }

    // MARK: - Step 5 run locally, with the processes and root stubbed

    /// Runs step 5 of the update with the policy, then (unless the early check ended the run) the check after the
    /// download. `before` and `after` are the processes from the app's bundle („pid uid user” lines) at the two checks;
    /// a SIGTERM ends the processes it names. Returns the output and the calls to root.
    static func step5(_ policy: CaskRunningPolicy, before: String, after: String) async throws -> (out: String, root: String) {
        let body = Scripts.caskUpgrade(.androidStudio, running: policy).body
        let vars = try PlutilMacOS15Tests.fragment(body, from: "TOKEN=", to: "TWAIT=")
        let step = try PlutilMacOS15Tests.fragment(body, from: "# 5. The app open", to: "# 6. The update")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lab22-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try before.write(to: tmp.appendingPathComponent("procs"), atomically: true, encoding: .utf8)
        try after.write(to: tmp.appendingPathComponent("after"), atomically: true, encoding: .utf8)
        let r = try await LabAndroidTests.bash("""
        T='\(tmp.path)'
        \(vars)1
        QWAIT=1; TWAIT=1
        cask_app_procs() { cat "$T/procs"; }
        asroot() {
          echo "asroot $*" >> "$T/root"
          if [ "$1" = kill ]; then
            shift 2
            for p in "$@"; do grep -v "^$p " "$T/procs" > "$T/p2"; mv "$T/p2" "$T/procs"; done
          fi
          return 0
        }
        (
        \(step)
        cp "$T/after" "$T/procs"
        cask_open_check "pobrane"
        echo "ZAINSTALOWANO"
        )
        echo "rc=$?"
        cat "$T/root" 2>/dev/null | sed 's/^/ROOT: /'
        """)
        let lines = r.out.split(separator: "\n", omittingEmptySubsequences: false)
        return (lines.filter { !$0.hasPrefix("ROOT: ") }.joined(separator: "\n") + r.err,
                lines.filter { $0.hasPrefix("ROOT: ") }.joined(separator: "\n"))
    }

    /// The scenario of the review: jan was named and confirmed; while the new version downloaded he logged out and ola
    /// opened Android Studio on the same Mac. She is not closed: the Mac is skipped, she is named, nothing is installed.
    @Test func anAccountOpenedDuringTheDownloadIsNotClosed() async throws {
        let r = try await Self.step5(.quit(users: ["jan"]), before: "101 501 jan\n", after: "202 502 ola\n")
        #expect(r.root.isEmpty, "nothing may be closed: \(r.root)")
        #expect(r.out.contains("↷ Android Studio jest otwarte u: ola – pominięto: zamknięcia nie potwierdzono dla: ola"))
        #expect(r.out.contains("pobrane") && r.out.contains("„Zamknij i aktualizuj…”"))
        #expect(r.out.contains("rc=\(ScriptCode.caskAppRunning)") && !r.out.contains("ZAINSTALOWANO"))
        #expect(CaskUpdateText.openUsers(in: r.out) == ["ola"], "the app lists the Mac again, for a new confirmation")
        // jan still at work and ola joined: nobody is closed either – not even jan.
        let both = try await Self.step5(.quit(users: ["jan"]), before: "101 501 jan\n", after: "101 501 jan\n202 502 ola\n")
        #expect(both.root.isEmpty, "\(both.root)")
        #expect(both.out.contains("otwarte u: jan, ola – pominięto: zamknięcia nie potwierdzono dla: ola"))
        #expect(CaskUpdateText.openUsers(in: both.out) == ["jan", "ola"])
    }

    /// The confirmed account still has the app open after the download: it is closed there („Zakończ”, then SIGTERM
    /// to its own processes only), and the update goes on. Before the download nothing is closed.
    @Test func theConfirmedAccountIsClosedRightBeforeTheInstall() async throws {
        let r = try await Self.step5(.quit(users: ["jan"]), before: "101 501 jan\n", after: "101 501 jan\n102 501 jan\n")
        #expect(r.out.contains("→ Zamykanie Android Studio u: jan") && r.out.contains("✔ Zamknięto Android Studio."))
        #expect(r.out.contains("ZAINSTALOWANO") && r.out.contains("rc=0"), "\(r.out)")
        #expect(r.root.contains("asroot launchctl asuser 501 sudo -H -u jan -- /usr/bin/osascript"))
        #expect(r.root.contains("asroot kill -TERM 101 102"))
        #expect(!r.root.contains("KILL"))
        // Nobody has it open after the download: nothing is closed.
        let gone = try await Self.step5(.quit(users: ["jan"]), before: "101 501 jan\n", after: "")
        #expect(gone.root.isEmpty && gone.out.contains("ZAINSTALOWANO"))
    }

    /// An account that the confirmation did not name already has the app open when the update starts: the Mac is
    /// skipped before the download (as with the default policy), nothing is closed.
    @Test func anUnconfirmedAccountBeforeTheDownloadSkipsTheMac() async throws {
        let r = try await Self.step5(.quit(users: ["jan"]), before: "101 501 jan\n303 503 kuba\n", after: "")
        #expect(r.root.isEmpty, "\(r.root)")
        #expect(r.out.contains("otwarte u: jan, kuba – pominięto: zamknięcia nie potwierdzono dla: kuba"))
        #expect(r.out.contains("rc=\(ScriptCode.caskAppRunning)") && !r.out.contains("ZAINSTALOWANO"))
        // An account the script shows as „?” is never closed.
        let odd = try await Self.step5(.quit(users: ["jan", "?"]), before: "", after: "404 504 a+b\n")
        #expect(odd.root.isEmpty && odd.out.contains("nie potwierdzono dla: ?"))
        // The default policy is unchanged: skipped as soon as anybody has the app open.
        let skip = try await Self.step5(.skip, before: "101 501 jan\n", after: "")
        #expect(skip.root.isEmpty && skip.out.contains("↷ Android Studio jest otwarte u: jan – pominięto (uczeń mógłby stracić"))
    }

    /// The Apple Event, SIGTERM and the waits reach only the confirmed accounts' processes (an account that opened the
    /// app between the check and SIGTERM is not hit).
    @Test func closingTargetsOnlyConfirmedProcesses() throws {
        let body = Scripts.caskUpgrade(.androidStudio, running: .quit(users: ["jan"])).body
        let step = try PlutilMacOS15Tests.fragment(body, from: "# 5. The app open", to: "# 6. The update")
        #expect(step.contains("for U in $(cask_confirmed_procs | awk"))
        #expect(step.contains("PIDS=\"$(cask_confirmed_procs | awk '{print $1}')\""))
        #expect(!step.contains("PIDS=\"$(cask_app_procs"))
        #expect(step.contains("cask_open_check \"\" early\n"))
    }
}
