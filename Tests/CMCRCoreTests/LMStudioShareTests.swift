import Foundation
import Testing
@testable import CMCRCore

/// „Roześlij model…”: the list of files that comes from an iMac, which Macs get the model, and the way the archive takes
/// to the student account.
@Suite struct LMStudioShareTests {
    static let sum = String(repeating: "ab", count: 32)

    @Test func manifest() throws {
        let m = try LMStudioManifest("\(Self.sum) 100 model.gguf\n\(Self.sum) 23 a b/mm proj.gguf\n")
        #expect(m.files == 2 && m.bytes == 123 && !m.text.hasSuffix("\n"))
        #expect(m.fits(archive: 123) && m.fits(archive: 10_240) && !m.fits(archive: 122) && !m.fits(archive: 50_000_000))
    }

    @Test func manifestRefusesWhatAnIMacCouldPutThere() {
        let s = Self.sum
        for bad in ["", "\n", "\(s) 0 a", "\(s) -1 a", "\(s) x a", "abc 1 a", "\(s.uppercased()) 1 a", "\(s) 1", "\(s) 1 ",
                    "\(s) 1 /etc/x", "\(s) 1 ../x", "\(s) 1 a/../b", "\(s) 1 a//b", "\(s) 1 ./a", "\(s) 1 a\\b", "\(s) 1 a\u{1B}b", "\(s) 1 ą",
                    "\(s) 1 a\n\(s) 1 a", "\(s) 99999999999999999999 a",
                    (0...LMStudioManifest.maxFiles).map { "\(s) 1 f\($0)" }.joined(separator: "\n")] {
            #expect(throws: ShareError.self, "\(bad.prefix(100))") { _ = try LMStudioManifest(bad) }
        }
    }

    @Test func folderIsChecked() {
        let settings = SSHSettings(askpassPath: "/usr/bin/false")
        for bad in ["model", "../x", "a/b/c", "a/$(id)", "/a"] {
            #expect(throws: LMStudioError.self) { _ = try LMStudioShare(folder: bad, source: .thisMac, studentUser: "u", settings: settings) }
        }
    }

    @Test func whoGetsTheModel() {
        var s = LMStudioHostState()
        s.appleSilicon = true
        s.memBytes = 16 * 1_073_741_824
        s.diskTotalKB = 500_000_000
        s.diskFreeKB = 200_000_000
        #expect(LMStudioDecision.decideSend(bytes: 5_000_000_000, state: s, allowTight: false).runs)
        #expect(!LMStudioDecision.decideSend(bytes: 12_000_000_000, state: s, allowTight: false).runs)
        #expect(LMStudioDecision.decideSend(bytes: 12_000_000_000, state: s, allowTight: true).runs)
        #expect(!LMStudioDecision.decideSend(bytes: 40_000_000_000, state: s, allowTight: true).runs)
        s.diskFreeKB = 51_000_000
        #expect(!LMStudioDecision.decideSend(bytes: 5_000_000_000, state: s, allowTight: true).runs)
        // Not checked yet: the transfer checks the Mac itself. Checked with a problem: no.
        #expect(LMStudioDecision.decideSend(bytes: 5_000_000_000, state: nil, allowTight: false).runs)
        s.error = "Brak konta"
        #expect(!LMStudioDecision.decideSend(bytes: 5_000_000_000, state: s, allowTight: true).runs)
        s = LMStudioHostState()
        s.appleSilicon = false
        #expect(!LMStudioDecision.decideSend(bytes: 1_000_000_000, state: s, allowTight: true).runs)
    }

    /// The student account gets the session's input only for the receiving script, also through sudo; every other
    /// script runs with it closed.
    @Test func inputReachesTheStudentOnlyWhenReceiving() async throws {
        let prelude = Scripts.lmStudioPrelude("uczen")
        let from = try #require(prelude.range(of: "cmcr_lms_as() {"))
        let function = String(prelude[from.lowerBound...])
        for me in ["uczen", "admin"] {
            for (setting, expected) in [("", ""), ("CMCR_LMS_STDIN=/dev/stdin", "archiwum")] {
                let script = """
                U=uczen; H=/; APPS=/Applications
                id() { echo \(me); }
                asroot() { "$@"; }
                sudo() { shift 4; "$@"; }
                for f in cmcr_walk cmcr_link_refusal cmcr_walk_refusal cmcr_pin_dir cmcr_pin_create; do eval "$f() { :; }"; done
                \(function)
                \(setting)
                cmcr_lms_as cat
                """
                let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", script], stdin: Data("archiwum".utf8))
                #expect(r.stdoutText == expected, "\(me) \(setting): \(r.stderrText)")
            }
        }
        let receive = Scripts.lmStudioModelReceive(folder: "a/b", manifest: "x", bytes: 1, studentUser: "uczen").body
        #expect(receive.contains("\nCMCR_LMS_STDIN=/dev/stdin\n"))
        for other in ScriptCatalog.lmStudioSamples where !other.name.hasPrefix("lmStudioModelReceive") {
            #expect(!other.script.body.contains("CMCR_LMS_STDIN=/dev/stdin\n"), "\(other.name)")
        }
    }
}
