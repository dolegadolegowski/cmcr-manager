import Foundation
import Testing
@testable import CMCRCore

/// Long installations detached on the iMac (LongInstall, Scripts+LongInstall.swift, Operations+LongInstall.swift).
/// What the runner does on a Mac: Tests/e2e/suites/instalacje-w-tle.sh.
@Suite struct LongInstallTests {
    static let install = LongInstall.unityEditor(version: "6000.6.8f1", modules: ["android"])
    static let fast = UpdateFollowPolicy(delays: [0.001], giveUpAfter: 30, countsSleep: false)
    typealias Fake = SoftwareUpdateRunTests.FakeRemote
    typealias Suite = SoftwareUpdateRunTests

    static func run(_ fake: Fake, policy: UpdateFollowPolicy = fast, output: Operations.Output? = nil) async -> CommandResult {
        await Operations.longInstall(install, script: Scripts.startInstall(install, runID: "run-1"), run: "run-1", policy: policy,
                                     handle: fake.handle, onOutput: output, remote: fake.remote)
    }

    @Test func theSameWorkHasTheSameKeyWhateverTheOrderAndTheSizes() {
        let a = LongInstall.unityEditor(version: "6000.6.8f1", modules: ["ios", "android"])
        let b = LongInstall.unityEditor(version: "6000.6.8f1", modules: ["android", "ios"], changeset: "237b6593792b",
                                        diskNeed: UnityDiskNeed(editorKB: 1, modulesKB: ["ios": 2]))
        #expect(a.key == b.key && a.key.count == 64)
        #expect(a.key != LongInstall.unityModules(version: "6000.6.8f1", modules: ["ios", "android"]).key)
        #expect(a.key != LongInstall.unityEditor(version: "6000.6.8f1", modules: ["ios"]).key)
        let url = "https://example.com/a.pkg"
        #expect(LongInstall.url(url).key != LongInstall.url(url, allowUnsigned: true).key)
    }

    @Test func onlyInstallingBrewCommandsAreLongInstallations() {
        #expect(LongInstall.brew("install --cask 'firefox'")?.title == "brew install --cask firefox")
        #expect(LongInstall.brew(" upgrade  --formula ") != nil && LongInstall.brew("reinstall git") != nil)
        #expect(LongInstall.brew("uninstall git") == nil && LongInstall.brew("update && brew upgrade") == nil && LongInstall.brew("") == nil)
    }

    /// The address may carry a token: neither the title nor anything outside the work itself names the query.
    @Test func theTitleOfAnAddressLeavesOutItsQuery() {
        let i = LongInstall.url("https://example.com/Gra.pkg?token=TAJNE#x")
        #expect(i.title == "Gra.pkg")
        #expect(LongInstall.url("https://jan:TAJNE@example.com?plik=1").title == "***@example.com")
        #expect(LongInstall.url("").title == "instalator z internetu" && LongInstall.url("?a").title == "instalator z internetu")
        #expect(!Scripts.followInstall(i, runID: "r").body.contains("TAJNE") && !Scripts.stopInstall(i, runID: "r").body.contains("TAJNE"))
    }

    @Test func programsAreFetchedBeforeHomebrewReplacesThem() throws {
        let cask = Scripts.brew("install --cask 'firefox' vlc").body
        let fetch = try #require(cask.range(of: "brew fetch --cask"))
        let install = try #require(cask.range(of: "with_askpass brew install"))
        #expect(fetch.lowerBound < install.lowerBound && cask.contains("cmcr_phase install 0"))
        #expect(Scripts.brew("install git").body.contains("cmcr_phase unpack 0"))
        #expect(!Scripts.brew("uninstall git").body.contains("cmcr_phase"))
    }

    /// Bytes of a run's log are counted across markers, split chunks and a log started anew.
    @Test func theFilterCountsTheBytesOfTheLog() {
        let first = "poza dziennikiem\nCMCR:SU-RUN run-1 10\nżółw\nabc"
        for cut in 0...first.utf8.count {
            let f = UpdateRunMarkerFilter(), data = Data(first.utf8)
            var out = f.feed(data.prefix(cut)); out.append(f.feed(data.dropFirst(cut))); out.append(f.finish())
            #expect(String(decoding: out, as: UTF8.self) == "poza dziennikiem\nżółw\nabc", "cięcie \(cut)")
            #expect(f.position == Int64(10 + "żółw\nabc".utf8.count), "cięcie \(cut)")
        }
        let f = UpdateRunMarkerFilter()
        _ = f.feed(Data("CMCR:SU-RUN run-1 0\nabc\nCMCR:SU-RUN run-1 500\nxy".utf8)); _ = f.finish()
        #expect(f.position == 502)
        let plain = UpdateRunMarkerFilter()
        _ = plain.feed(Data("CMCR:SU-RUN run-1\nabc".utf8)); _ = plain.finish()
        #expect(plain.position == nil)
    }

    @Test func aLostConnectionContinuesAtTheExactByte() async {
        let fake = Fake([Suite.broken("CMCR:SU-RUN joined 100\n→ Unity\n"), Suite.offline,
                         Suite.broken("CMCR:SU-RUN joined 109\nabc\n"), Suite.ended(7, "CMCR:SU-RUN joined 113\nkoniec\n")])
        let out = Suite.Collected()
        let r = await Self.run(fake, output: out.output)
        #expect(r.exitCode == 7)
        #expect(r.stdoutText == "→ Unity\nabc\nkoniec\n")
        #expect(fake.scripts.count == 4)
        #expect(fake.scripts[1].contains("RUN='joined'; RUN_OFF=110") && fake.scripts[2].contains("RUN_OFF=110"))
        #expect(fake.scripts[3].contains("RUN_OFF=113"))
        #expect(out.text.contains("instalacja trwa na nim dalej") && !out.text.contains("CMCR:SU-RUN") && !out.text.contains("macOS"))
    }

    @Test func aMacSilentForTooLongIsNotASuccess() async {
        let fake = Fake([Suite.broken("CMCR:SU-RUN run-1 0\n")] + Array(repeating: Suite.offline, count: 50))
        let r = await Self.run(fake, policy: UpdateFollowPolicy(delays: [0.05], giveUpAfter: 0.08, countsSleep: false))
        #expect(!r.succeeded && SSH.diagnose(r).1.contains("nie wiadomo, jak skończyła się instalacja (Unity 6000.6.8f1 (android))"))
    }

    @Test func cancellingStopsTheRunOnTheMac() async {
        let handle = ProcessHandle()
        let fake = Fake([Suite.broken("CMCR:SU-RUN joined 0\n"), Suite.offline], handle: handle)
        fake.cancelAt = 1
        let r = await Self.run(fake)
        #expect(r.cancelled && fake.stopped == ["joined"])
    }

    @Test func aRefusedStopIsReportedAsStillRunning() {
        let body = Scripts.stopInstall(Self.install, runID: "r").body
        #expect(body.contains(RemoteCancelOutcome.finishesByItself))
        #expect(RemoteCancelOutcome.mayStillRun(in: "nie przerywam go w połowie, \(RemoteCancelOutcome.finishesByItself)."))
        #expect(!RemoteCancelOutcome.mayStillRun(in: "▸ Zatrzymano instalację na komputerze."))
    }

    @Test func thePasswordAndTheIDNeverReachTheScriptUnchecked() {
        let s = Scripts.startInstall(Self.install, runID: "a'; rm -rf /")
        #expect(!s.body.contains("rm -rf /\n") && !s.body.contains("a'; rm"))
        #expect(!Scripts.runLibrary.contains("CMCR_PW"))
        #expect(Scripts.followInstall(Self.install, runID: "$(id)").body.contains("RUN='-'"))
        #expect(s.asRoot == false && Scripts.startInstall(.url("https://example.com/a.pkg")).asRoot)
    }

    /// Runs the runner's functions locally, with their state in a folder of the test.
    static func runner(_ script: String, kind: String = "unity") async throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-long-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("install/\(kind)"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("script.sh")
        try """
        \(RemoteScript.library)
        CMCR_TMP=\(shQuote(dir.path)); CMCR_INSTALL_STATE_DIR="$CMCR_TMP/install"; KIND=\(kind)
        \(Scripts.runLibrary)
        \(script)
        """.write(to: file, atomically: true, encoding: .utf8)
        let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", file.path], environment: ["BASH_ENV": "", "LC_ALL": "C"],
                                        timeout: 120)
        return r.stdoutText + r.stderrText
    }

    /// A corrected clock moves kern.boottime by the same amount; only another start of the system ends a run.
    @Test func aCorrectedClockDoesNotEndARun() async throws {
        let out = try await Self.runner("""
        BOOT=100; SESSION=A
        sysctl() { case "$*" in *boottime*) echo "{ sec = $BOOT, usec = 0 } x" ;; *bootsessionuuid*) echo "$SESSION" ;; esac; }
        cmcr_run_put pid=$$ "born=$(cmcr_run_born $$)" "boot=$(cmcr_run_boot)" phase=run
        cmcr_run_alive && echo działa
        BOOT=101; cmcr_run_alive && echo "działa po zmianie zegara"
        SESSION=B; cmcr_run_alive || echo "nie działa po restarcie"
        """)
        #expect(out == "działa\ndziała po zmianie zegara\nnie działa po restarcie\n", "\(out)")
    }

    /// `brew upgrade` goes on with the next program after a failed download: what that left behind is not a download.
    @Test func aLeftoverDownloadDoesNotMakeInstallingInterruptible() async throws {
        let out = try await Self.runner("""
        CMCR_PHASE_FILE="$CMCR_TMP/phase"; WORKER=1; DL="$CMCR_TMP/dl"; mkdir "$DL"
        : > "$CMCR_TMP/start"; touch -t 200001010000 "$CMCR_TMP/start"; printf 1234 > "$DL/a.incomplete"
        cmcr_run_procs() { printf '10 bash\\n11 %s\\n' "$NAME"; }
        for p in install unpack download; do for NAME in ruby curl; do
          cmcr_phase $p 0 "$DL"; cmcr_run_phase; echo "$p $NAME: $PHASE ${PART:--}"
        done; done
        """, kind: "brew")
        #expect(out == """
            install ruby: install -
            install curl: download 4
            unpack ruby: download 4
            unpack curl: download 4
            download ruby: download 4
            download curl: download 4

            """, "\(out)")
    }

    /// Installations found before the Mac is switched off: only those whose recorded process lives; the state is read as
    /// text, and never through a link.
    @Test func onlyALivingInstallationKeepsTheMacOn() async throws {
        let out = try await Self.runner("""
        \(Scripts.installingLibrary)
        S="$CMCR_TMP/install/unity"; BORN="$(cmcr_run_born $$)"; BOOT="$(cmcr_run_boot)"
        put() { printf '%s\\n' 'title=Unity $(touch "$CMCR_TMP/zle") `id`' started=0 "$@" > "$S/state"; }
        check() { local r; r="$(cmcr_installing)"; echo "$1: ${r:--}"; }
        put pid=$$ "born=$BORN" "boot=$BOOT" phase=run; check trwa
        put pid=$$ "born=$BORN" "boot=$BOOT" phase=done; check skończona
        put pid=$$ "born=$BORN" boot=inny phase=run; check "przed restartem"
        put pid=$$ "born=Thu Jan  1 00:00:00 1970" "boot=$BOOT" phase=run; check "inny proces"
        put "born=" "boot=$BOOT" phase=run; check "bez procesu"
        put pid=$$ "born=$BORN" "boot=$BOOT" phase=run
        mv "$S/state" "$CMCR_TMP/obcy"; ln -s "$CMCR_TMP/obcy" "$S/state"; check "plik jako dowiązanie"
        rm "$S/state"; mv "$CMCR_TMP/obcy" "$S/state"; mv "$S" "$CMCR_TMP/gdzie indziej"; ln -s "$CMCR_TMP/gdzie indziej" "$S"
        check "folder jako dowiązanie"
        rm "$S"; check "brak stanu"
        [ ! -e "$CMCR_TMP/zle" ] || echo "WYKONANO TREŚĆ"
        """)
        let lines = out.split(separator: "\n").map(String.init)
        #expect(lines.first?.hasPrefix("trwa: Unity $(touch \"$CMCR_TMP/zle\") `id` (od ") == true, "\(out)")
        #expect(lines.dropFirst() == ["skończona: -", "przed restartem: -", "inny proces: -", "bez procesu: -", "plik jako dowiązanie: -",
                                      "folder jako dowiązanie: -", "brak stanu: -"], "\(out)")
    }

    /// Restart and shutdown, now and later: refused while an installation is going on – also one that began before the
    /// time came – and done anyway when the teacher chose so.
    @Test func powerIsRefusedDuringAnInstallation() async throws {
        func power(_ script: RemoteScript, running: Bool, startsLater: Bool = false) async throws -> String {
            try await Self.runner("""
            export CMCR_TMP CMCR_INSTALL_STATE_DIR ID=$$
            fdesetup() { return 1; }; pkill() { :; }
            shutdown() { echo "SHUTDOWN $*" >> "$CMCR_TMP/log"; }
            state() { printf '%s\\n' title=$1 pid=$ID "born=$(cmcr_run_born $ID)" "boot=$(cmcr_run_boot)" phase=run > "$CMCR_INSTALL_STATE_DIR/$2/state"; }
            sleep() { [ -z "$LATER" ] || state Unity unity; }
            export -f shutdown sleep state cmcr_run_born cmcr_run_boot
            export LATER=\(startsLater ? "1" : "")
            mkdir "$CMCR_INSTALL_STATE_DIR/brew"
            \(running ? "state Unity unity; state Firefox brew" : "")
            ( \(script.body)
            wait )
            echo "kod $?"; cat "$CMCR_TMP/log" 2>/dev/null
            """)
        }
        for (action, done) in [(PowerAction.shutdown, "SHUTDOWN -h now"), (.restart, "SHUTDOWN -r now")] {
            for script in [Scripts.power(action), Scripts.delayedPower(action, minutes: 0, warning: nil)] {
                let refused = try await power(script, running: true)
                #expect(refused.contains("✘ Trwa instalacja: Unity, Firefox – nie ") && refused.contains("--force"), "\(refused)")
                #expect(refused.contains("kod 14") && !refused.contains("SHUTDOWN"), "\(refused)")
                let free = try await power(script, running: false)
                #expect(free.contains(done) && free.contains("kod 0"), "\(free)")
            }
            for script in [Scripts.power(action, evenDuringInstall: true),
                           Scripts.delayedPower(action, minutes: 0, warning: nil, evenDuringInstall: true)] {
                let forced = try await power(script, running: true)
                #expect(forced.contains(done) && forced.contains("kod 0"), "\(forced)")
            }
            let later = try await power(Scripts.delayedPower(action, minutes: 0, warning: nil), running: false, startsLater: true)
            #expect(later.contains("Jeśli o tej porze będzie trwała instalacja") && !later.contains("SHUTDOWN"), "\(later)")
        }
        for action in [PowerAction.sleep, .displaySleep] { #expect(!Scripts.power(action).body.contains("cmcr_installing")) }
    }

    /// The step of a lesson names the installation instead of an exit code.
    @Test func theLessonNamesTheInstallation() {
        let refusal = "uwaga\n✘ Trwa instalacja: Unity – nie wyłączam komputera.\n  Aby wyłączyć…\n"
        let r = CommandResult(exitCode: ScriptCode.installBusy, stderr: Data(refusal.utf8), started: true, endCode: ScriptCode.installBusy)
        #expect(Scripts.installRefusal(r) == "Trwa instalacja: Unity – nie wyłączam komputera.")
        #expect(Scripts.installRefusal(CommandResult(exitCode: 1, stderr: Data(refusal.utf8), started: true, endCode: 1)) == nil)
    }

    /// Three slots for the whole app; the fourth waits, is told so, and gives up when it is cancelled.
    @Test func theFourthMacWaitsForASlot() async {
        let gate = HostGate(limit: 1), handle = ProcessHandle(), told = Suite.Collected()
        #expect(CaskUpdateParallel.maximum == 3 && DownloadSlots.gate.limit == 3)
        #expect(await gate.acquire("download"))
        let r = await DownloadSlots.run(gate, handle: handle, waiting: {
            told.output(.stdout, Data("czeka".utf8)); handle.cancel()
        }) { CommandResult(exitCode: 0, started: true, endCode: 0) }
        #expect(r.cancelled && told.text == "czeka")
        gate.release("download")
        let ok = await DownloadSlots.run(gate, handle: nil, waiting: nil) { CommandResult(exitCode: 0, started: true, endCode: 0) }
        #expect(ok.succeeded && gate.sessions("download") == 0)
    }
}
