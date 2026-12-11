import Foundation
import Testing
@testable import CMCRCore

/// Android Studio (and later other Homebrew casks) updated by CMCR's own action: CaskUpdate.swift and
/// Scripts+CaskUpdates.swift. The bash helpers run locally in /bin/bash, without ssh.
@Suite struct LabAndroidTests {

    // MARK: - Tokens and the app description

    @Test func tokenValidation() {
        for ok in ["android-studio", "visual-studio-code", "temurin@21", "font-jetbrains-mono", "a", "c++"] {
            #expect(CaskApp.isValidToken(ok), "\(ok)")
        }
        for bad in ["--force", "-x", "a;b", "a b", "", "../x", "a/b", "Android-Studio", "a'b", "a\nb", "x..y", "$(id)"] {
            #expect(!CaskApp.isValidToken(bad), "\(bad)")
        }
        #expect(CaskApp.androidStudio.isValid)
        #expect(CaskApp.named("android-studio") == .androidStudio)
        #expect(CaskApp.named("firefox") == nil)
        #expect(!CaskApp(token: "x", appName: "../Evil.app", bundleID: "a.b", title: "x", downloadGB: 1).isValid)
        #expect(!CaskApp(token: "x", appName: "X.app", bundleID: "a b", title: "x", downloadGB: 1).isValid)
    }

    @Test func exitCodesDoNotCollide() {
        // ScriptCode values, the wrapper's 90/91, usage 2 and the shell's 126/127/128+n.
        let taken: Set<Int32> = [1, 2, ScriptCode.noConsoleUser, ScriptCode.observeDenied, ScriptCode.captureFailed,
                                 ScriptCode.captureSudoFailed, ScriptCode.observeNotNotified, ScriptCode.agentUnavailable,
                                 90, 91, 126, 127, 130, 143, 255]
        let mine: [Int32] = [ScriptCode.caskAppRunning, ScriptCode.brewBusy, ScriptCode.downloadStalled, ScriptCode.caskTimedOut]
        #expect(Set(mine).count == mine.count && taken.isDisjoint(with: mine))
        #expect([ScriptCode.caskAppRunning, ScriptCode.brewBusy, ScriptCode.downloadStalled, ScriptCode.caskTimedOut] == [10, 11, 12, 13])
    }

    @Test func limitsAndTimeouts() {
        let l = CaskUpgradeLimits()
        #expect(l.stallSeconds == 300 && l.maxSeconds == 5400 && l.heartbeatSeconds == 20 && l.updateSeconds == 300)
        #expect(l.quitWaitSeconds == 30 && l.minFreeGB == 10)
        // The ssh safety net is longer than everything the script allows itself.
        let scriptMax = TimeInterval(l.maxSeconds + l.installGraceSeconds + l.updateSeconds + l.quitWaitSeconds + l.termWaitSeconds)
        #expect(OperationTimeout.caskUpgrade > scriptMax)
        #expect(OperationTimeout.caskCheck == 180)
        #expect(CaskUpdateParallel.limit(maxParallel: 8) == 3)
        #expect(CaskUpdateParallel.limit(maxParallel: 2) == 2)
        #expect(CaskUpdateParallel.limit(maxParallel: 0) == 1)
    }

    // MARK: - Status records

    @Test func statusRecords() {
        let out = """
        → Homebrew 7.0.15
        CMCR:CASK\tandroid-studio\t2026.1.1.29\t2026.2.2.9\tbrew\tjan.kowalski,ola\t\t2026.1\t
        CMCR:CASK\tandroid-studio\t2026.2.2.9\t2026.2.2.9\tbrew\t\tod 10:42\t2026.2\t
        CMCR:CASK\tandroid-studio\t\t2026.2.2.9\tmanual\t\t\t2025.3\t
        CMCR:CASK\tandroid-studio\t\t\tmissing\t\t\t\tbrew info: Error
        CMCR:CASK\t--force\t1\t2\tbrew\t\t\t\t
        CMCR:CASK\tandroid-studio\t1\t2\tbogus\t\t\t\t
        CMCR:CASK\tandroid-studio\t1
        """
        let s = CaskStatus.parse(out)
        #expect(s.count == 4)
        #expect(s[0].isOutdated && s[0].runningUsers == ["jan.kowalski", "ola"] && s[0].appVersion == "2026.1")
        #expect(s[0].summary(title: "Android Studio") == "2026.1.1.29 → dostępna 2026.2.2.9; otwarte u: jan.kowalski, ola")
        #expect(!s[1].isOutdated && s[1].busy == "od 10:42")
        #expect(s[1].summary(title: "Android Studio") == "Android Studio 2026.2.2.9 jest aktualne; trwa inne polecenie Homebrew (od 10:42)")
        #expect(s[2].source == .manual && !s[2].isOutdated)
        #expect(s[2].summary(title: "Android Studio") == "Android Studio 2025.3 zainstalowano bez Homebrew (Homebrew ma 2026.2.2.9)")
        #expect(s[3].source == .missing && s[3].note == "brew info: Error")
        #expect(s[3].summary(title: "Android Studio") == "Android Studio nie jest zainstalowane; brew info: Error")
    }

    @Test func versionsWithHomebrewSuffix() {
        #expect(CaskStatus.compare("2026.1.1.29", "2026.2.2.9") == .orderedAscending)
        #expect(CaskStatus.compare("2026.2.2.9,rabbit2-patch1", "2026.2.2.9,rabbit2-patch1") == .orderedSame)
        #expect(CaskStatus.compare("2026.2.2.10", "2026.2.2.9") == .orderedDescending)
        #expect(CaskStatus.compare("2026.2.2.9", "2026.2.2.9,patch2") == .orderedAscending)
        #expect(CaskStatus.compare("latest", "2026.1") == .orderedAscending)
        let newer = CaskStatus(token: "android-studio", installed: "2026.3", latest: "2026.2.2.9", source: .brew)
        #expect(!newer.isOutdated)
    }

    @Test func valuesFromTheMacAreEscaped() {
        let s = CaskStatus(token: "android-studio", installed: "1\u{1B}[2J", latest: "2", source: .brew,
                           runningUsers: ["a\u{202E}b"])
        let line = s.summary(title: "Android Studio")
        #expect(!line.contains("\u{1B}") && line.contains("\\x1B"))
        #expect(!line.contains("\u{202E}"))
    }

    // MARK: - Texts

    @Test func confirmationTexts() {
        let one = CaskUpdateText.confirmation(.androidStudio, computers: 1, parallel: 1)
        #expect(one == "Android Studio zostanie zaktualizowane na 1 komputerze. Każdy komputer pobierze ok. 1,5 GB z internetu; "
                + "naraz pobiera najwyżej 1 komputer. Komputery, na których ktoś ma otwarte Android Studio, zostaną pominięte.")
        let many = CaskUpdateText.confirmation(.androidStudio, computers: 12, parallel: 3)
        #expect(many.contains("na 12 komputerach") && many.contains("najwyżej 3 komputery"))
        let quit = CaskUpdateText.quitConfirmation(.androidStudio, hosts: [("imac03", ["jan"]), ("imac07", ["ola", "ewa"])])
        #expect(quit.contains("imac03 (jan), imac07 (ola, ewa)"))
        #expect(quit.contains("niezapisane zmiany") && quit.contains("po 30 s") && quit.contains("SIGTERM"))
        #expect(!quit.contains("SIGKILL"))
        let adopt = CaskUpdateText.adoptConfirmation(.androidStudio, computers: 2)
        #expect(adopt.contains("zostanie zastąpione wersją z Homebrew na 2 komputerach") && adopt.contains("--force"))
    }

    @Test func openUsersFromTheSkipLine() {
        let out = """
        → Homebrew 7.0.15
        ↷ Android Studio jest otwarte u: jan.kowalski, ola – pominięto (uczeń mógłby stracić niezapisaną pracę).
        """
        #expect(CaskUpdateText.openUsers(in: out) == ["jan.kowalski", "ola"])
        #expect(CaskUpdateText.openUsers(in: "✔ Android Studio jest aktualne") == [])
    }

    // MARK: - The update script

    @Test func upgradeScriptContents() throws {
        let body = Scripts.caskUpgrade(.androidStudio).body
        #expect(body.contains("TOKEN='android-studio'") && body.contains("APPNAME='Android Studio.app'"))
        #expect(body.contains("BID='com.google.android.studio'"))
        #expect(body.contains("HOMEBREW_NO_AUTO_UPDATE=1") && body.contains("HOMEBREW_CURLRC=") && body.contains("speed-limit = 10240"))
        #expect(body.contains("( with_askpass brew \"$@\" </dev/null"))
        #expect(body.contains("set -- upgrade --cask \"$TOKEN\""))
        #expect(body.contains("brew update --quiet </dev/null"))
        #expect(body.contains("brew cleanup \"$TOKEN\""))
        #expect(body.contains("QUIT=0; ADOPT=0"))
        #expect(!body.contains("--no-quarantine"))
        #expect(!body.contains("CMCR_PW="), "the password reaches Homebrew only through with_askpass")
        // The quarantine flag goes only after Gatekeeper accepted the app.
        let spctl = try #require(body.range(of: "spctl --assess --type execute"))
        let xattr = try #require(body.range(of: "xattr -dr com.apple.quarantine"))
        #expect(spctl.lowerBound < xattr.lowerBound)
        let quit = Scripts.caskUpgrade(.androidStudio, running: .quit(users: ["jan"]), adoptManual: true).body
        #expect(quit.contains("QUIT=1; ADOPT=1"))
        #expect(!body.contains("asroot rm") && !quit.contains("asroot rm"))
    }

    /// Owner's decision: the app in a student's session gets „Zakończ”, then SIGTERM – never SIGKILL.
    @Test func closingTheAppNeverKills() throws {
        let body = Scripts.caskUpgrade(.androidStudio, running: .quit(users: ["jan"])).body
        let step = try PlutilMacOS15Tests.fragment(body, from: "# 5. The app open", to: "# 6. The update")
        #expect(step.contains("tell application id (item 1 of argv) to quit"))
        #expect(step.contains("asroot kill -TERM $PIDS"))
        #expect(!step.contains("KILL") && !step.contains("kill -9") && !step.contains("cask_kill_tree"))
        #expect(step.contains("exit \(ScriptCode.caskAppRunning)"))
    }

    @Test func invalidAppIsRefusedBeforeAnything() {
        let script = Scripts.caskUpgrade(CaskApp(token: "--force; rm -rf /", appName: "X.app", bundleID: "a.b", title: "X",
                                                 downloadGB: 1))
        #expect(!script.body.contains("brew "))
        #expect(script.body.contains("exit 2"))
        let status = Scripts.caskStatus([CaskApp(token: "a b", appName: "X.app", bundleID: "a.b", title: "X", downloadGB: 1)])
        #expect(!status.body.contains("cask_status_one 'a b'"))
    }

    @Test func samplesPassBashSyntaxCheck() async {
        let samples = ScriptCatalog.samples.filter { $0.name.hasPrefix("cask") }
        #expect(samples.count == 4)
        let problems = await ScriptCatalog.syntaxCheck(samples)
        #expect(problems.isEmpty, "\(problems)")
    }

    // MARK: - Bash helpers, run locally

    /// Asynchronous (ProcessRunner), never a blocking `waitUntilExit`: a test thread blocked while bash sleeps holds a
    /// thread of the cooperative pool, which on a 4-core CI runner starved the time-sensitive tests of the whole run.
    static func bash(_ script: String) async throws -> (out: String, err: String) {
        let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c",
                                                      RemoteScript.library + "\n" + Scripts.caskLibrary + "\n" + script],
                                        environment: ["BASH_ENV": ""], timeout: 60)
        if r.timedOut { throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "bash: przekroczony czas"]) }
        return (r.stdoutText, r.stderrText)
    }

    @Test func progressLine() async throws {
        let r = try await Self.bash("""
        cask_progress 412000000 1400000000 6800000
        cask_progress 412000000 0 6800000
        cask_progress 1390000000 1400000000 20000000
        cask_progress 5000000 1400000000 0
        cask_dur 45; cask_dur 190; cask_dur 3900
        cask_size 1500000000; cask_size 3000000
        """)
        #expect(r.out == """
            412 MB z 1,4 GB (29%), 6,8 MB/s, zostało ok. 2 min
            412 MB, 6,8 MB/s
            1,4 GB z 1,4 GB (99%), 20,0 MB/s, zostało mniej niż minuta
            5 MB z 1,4 GB (0%), 0,0 MB/s
            45 s
            3 min 10 s
            1 h 5 min
            1,5 GB
            3 MB

            """, "\(r.out) \(r.err)")
    }

    /// A process run from the app's bundle – a path with a space – is found with its account; one from another app is not.
    @Test func appProcessesAreFoundByPath() async throws {
        let dir = URL(fileURLWithPath: "/private/tmp/cmcr-lab-android-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["Android Studio.app", "Android Studio Preview.app"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("\(name)/Contents/MacOS"),
                                                    withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: dir.appendingPathComponent("\(name)/Contents/MacOS/studio").path)
        }
        let r = try await Self.bash("""
        D=\(shQuote(dir.path))
        # A copy of a system binary keeps Apple's signature and is killed at start; signed again (ad hoc) it runs.
        for a in "$D"/*.app; do codesign --force --sign - "$a/Contents/MacOS/studio" >/dev/null 2>&1; done
        "$D/Android Studio.app/Contents/MacOS/studio" 30 & P1=$!
        "$D/Android Studio Preview.app/Contents/MacOS/studio" 30 & P2=$!
        sleep 0.3
        APP="$D/Android Studio.app"
        cask_app_procs | awk '{print $1}' | tr '\\n' ' '; echo "|$P1|$P2"
        echo "users=$(cask_app_users)"
        APP="$D/Nie ma.app"; echo "none=[$(cask_app_procs)]"
        kill $P1 $P2
        """)
        let lines = r.out.split(separator: "\n").map(String.init)
        let parts = lines.first?.split(separator: "|").map(String.init) ?? []
        #expect(parts.count == 3, "\(r.out) \(r.err)")
        if parts.count == 3 {
            #expect(parts[0].trimmingCharacters(in: .whitespaces) == parts[1], "\(r.out)")
        }
        #expect(lines.contains("users=\(NSUserName())"), "\(r.out)")
        #expect(lines.contains("none=[]"), "\(r.out)")
    }

    /// The stall watchdog stops Homebrew with everything it started.
    @Test func killTreeStopsChildren() async throws {
        let r = try await Self.bash("""
        ( sleep 30 & sleep 30; ) & P=$!
        sleep 0.3
        KIDS="$(pgrep -P $P | tr '\\n' ' ')"
        cask_kill_tree $P
        sleep 0.2
        left=""; for k in $KIDS $P; do ps -p $k >/dev/null 2>&1 && left="$left $k"; done
        echo "kids=[$KIDS] left=[$left]"
        """)
        #expect(r.out.contains("left=[]"), "\(r.out) \(r.err)")
        #expect(!r.out.contains("kids=[]"), "\(r.out)")
    }
}
