import Foundation
import Testing
@testable import CMCRCore

// LM Studio on the iMacs (LMStudio.swift, LMStudioScripts.swift): what the teacher types, what an iMac reports, whether
// a model fits, the editable list of suggested models and the remote scripts.

private let gib: Int64 = 1_073_741_824

/// A Mac as Scripts.lmStudioStatus reports it.
private func mac(_ ramGB: Int64, arm: Bool? = true, wired: Int? = nil, freeGB: Int64 = 400, totalGB: Int64 = 500,
                 models: [LMStudioModel] = []) -> LMStudioHostState {
    var s = LMStudioHostState()
    s.memBytes = ramGB * gib
    s.appleSilicon = arm
    s.wiredLimitMB = wired
    s.diskFreeKB = freeGB * 1_048_576
    s.diskTotalKB = totalGB * 1_048_576
    s.models = models
    return s
}

@Suite struct LabLmstudioModelRefTests {
    @Test func acceptsKeysQuantizationsAndHuggingFaceAddresses() throws {
        #expect(try LMStudioModelRef("qwen/qwen3-4b").key == "qwen/qwen3-4b")
        #expect(try LMStudioModelRef(" gemma-3-1b ").key == "gemma-3-1b")
        #expect(try LMStudioModelRef("llama-3.1-8b@q4_k_m").key == "llama-3.1-8b@q4_k_m")
        #expect(try LMStudioModelRef("qwen/qwen3-4b", quantization: "q8_0").key == "qwen/qwen3-4b@q8_0")
        let hf = try LMStudioModelRef("https://huggingface.co/lmstudio-community/Qwen3-4B-GGUF/tree/main")
        #expect(hf.key == "https://huggingface.co/lmstudio-community/Qwen3-4B-GGUF")
        #expect(hf.huggingFaceRepo == "lmstudio-community/Qwen3-4B-GGUF")
        #expect(try LMStudioModelRef("https://hf.co/org/repo", quantization: "Q4_K_M").key == "https://huggingface.co/org/repo@Q4_K_M")
        #expect(try LMStudioModelRef("qwen/qwen3-4b@q4_k_m").baseKey == "qwen/qwen3-4b")
        #expect(try LMStudioModelRef("qwen/qwen3-4b@q4_k_m").quantization == "q4_k_m")
    }

    @Test func rejectsAnythingElseBeforeConnecting() {
        let bad = ["", "-rf", "--yes", "../x", "a/../b", "a b", "$(id)", "x;id", "a\nb", "`id`", "qwen/qwen3-4b@", "@q4",
                   "a//b", "http://huggingface.co/a/b", "https://example.com/a/b", "https://huggingface.co/a",
                   String(repeating: "a", count: 201)]
        for raw in bad {
            #expect(throws: LMStudioError.self, "przyjęto „\(raw)”") { try LMStudioModelRef(raw) }
        }
        #expect(throws: LMStudioError.self) { try LMStudioModelRef("qwen/qwen3-4b", quantization: "q4 k") }
        #expect(throws: LMStudioError.self) { try LMStudioModelRef("qwen/qwen3-4b@q4_k_m", quantization: "q8_0") }
        #expect(LMStudioError.invalidModel("x y").localizedDescription.contains("huggingface.co"))
    }

    @Test func contextPortGPUAndFolderAreChecked() throws {
        #expect(try LMStudio.context("8192") == 8192)
        #expect(throws: LMStudioError.self) { try LMStudio.context("100") }
        #expect(throws: LMStudioError.self) { try LMStudio.context("4k") }
        #expect(try LMStudio.port("1234") == 1234)
        #expect(throws: LMStudioError.self) { try LMStudio.port("80") }
        #expect(throws: LMStudioError.self) { try LMStudio.port("70000") }
        #expect(try LMStudioGPU("max").argument == "max")
        #expect(try LMStudioGPU("OFF").argument == "off")
        #expect(try LMStudioGPU("0,5").argument == "0.50")
        #expect(throws: LMStudioError.self) { try LMStudioGPU("1.5") }
        #expect(throws: LMStudioError.self) { try LMStudioGPU("auto") }
        #expect(try LMStudio.folder("lmstudio-community/Qwen3-4B-GGUF") == "lmstudio-community/Qwen3-4B-GGUF")
        for bad in ["a", "a/b/c", "../b", "a/..", ".x/b", "a/ b", "/a/b", "a/"] {
            #expect(throws: LMStudioError.self, "przyjęto „\(bad)”") { try LMStudio.folder(bad) }
        }
    }
}

@Suite struct LabLmstudioParserTests {
    static let sample = """
    account=student
    app=yes
    app_version=0.3.31
    memb=17179869184
    arm64=1
    chip=Apple M1
    wired_mb=0
    cli=yes
    models_dir=/Users/student/.lmstudio/models
    disk=488245288 207000000
    fsmodel=2500000 lmstudio-community/Qwen3-4B-GGUF
    service=running
    --- cmcr lms ls ---
    [{"type":"llm","modelKey":"qwen/qwen3-4b","format":"gguf","displayName":"Qwen3 4B","path":"lmstudio-community/Qwen3-4B-GGUF/Qwen3-4B-Q4_K_M.gguf","sizeBytes":2497280256,"paramsString":"4B","architecture":"qwen3","vision":false,"maxContextLength":40960},{"type":"embedding","modelKey":"text-embedding-nomic-embed-text-v1.5","path":"nomic-ai/nomic-embed-text-v1.5-GGUF/x.gguf","sizeBytes":84106624,"newField":{"a":1}}]
    --- cmcr end ---
    --- cmcr lms ps ---
    [{"type":"llm","modelKey":"qwen/qwen3-4b","identifier":"qwen/qwen3-4b","path":"lmstudio-community/Qwen3-4B-GGUF/Qwen3-4B-Q4_K_M.gguf","contextLength":8192,"sizeBytes":2497280256,"status":"idle"}]
    --- cmcr end ---
    --- cmcr lms server ---
    {"running":true,"port":1234}
    --- cmcr end ---
    """

    @Test func readsTheWholeState() {
        let s = LMStudioParser.parse(Self.sample)
        #expect(s.account == "student")
        #expect(s.appInstalled && s.appVersion == "0.3.31" && s.cli && s.service == true)
        #expect(s.memBytes == 16 * gib && s.appleSilicon == true && s.chip == "Apple M1" && s.wiredLimitMB == nil)
        #expect(s.diskTotalKB == 488_245_288 && s.diskFreeKB == 207_000_000)
        #expect(s.models.map(\.key) == ["qwen/qwen3-4b", "text-embedding-nomic-embed-text-v1.5"])
        #expect(s.models[0].sizeBytes == 2_497_280_256 && s.models[0].format == "gguf" && s.models[0].params == "4B")
        #expect(s.models[0].folder == "lmstudio-community/Qwen3-4B-GGUF")
        #expect(!s.modelsFromFolder)
        #expect(s.loaded == [LMStudioLoaded(identifier: "qwen/qwen3-4b", key: "qwen/qwen3-4b",
                                            path: "lmstudio-community/Qwen3-4B-GGUF/Qwen3-4B-Q4_K_M.gguf",
                                            contextLength: 8192, sizeBytes: 2_497_280_256)])
        #expect(s.serverRunning == true && s.serverPort == 1234 && s.serverText == "działa :1234")
        #expect(s.loadedText == "qwen/qwen3-4b (kontekst 8192)")
        #expect(s.hardwareText == "Apple M1 · 16 GB")
        #expect(s.warnings.isEmpty && s.error == nil)
        #expect(s.has(try! LMStudioModelRef("qwen/qwen3-4b")))
        #expect(s.has(try! LMStudioModelRef("https://huggingface.co/lmstudio-community/qwen3-4b-gguf")))
        #expect(!s.has(try! LMStudioModelRef("qwen/qwen3-4b@q8_0")), "inna kwantyzacja – decyduje lms get")
        #expect(!s.has(try! LMStudioModelRef("qwen/qwen3-8b")))
    }

    @Test func brokenJSONIsAWarningAndTheFoldersStay() {
        let text = """
        cli=yes
        fsmodel=2441406 lmstudio-community/Qwen3-4B-GGUF
        --- cmcr lms ls ---
        LM Studio is not running {
        --- cmcr end ---
        --- cmcr lms ps ---
        [
        --- cmcr end ---
        """
        let s = LMStudioParser.parse(text)
        #expect(s.models.map(\.key) == ["lmstudio-community/Qwen3-4B-GGUF"])
        #expect(s.models[0].sizeBytes == 2_441_406 * 1024 && s.modelsFromFolder)
        #expect(s.warnings.count == 2)
        #expect(s.loaded.isEmpty)
    }

    @Test func serviceStoppedAccountErrorAndNothingInstalled() {
        let stopped = LMStudioParser.parse("app=yes\ncli=yes\nservice=stopped\nfsmodel=100 a/b\n")
        #expect(stopped.service == false && stopped.serverRunning == false && stopped.models.count == 1)
        let none = LMStudioParser.parse("account=student\napp=no\ncli=no\nmemb=8589934592\narm64=0\n")
        #expect(!none.appInstalled && !none.cli && none.appleSilicon == false && none.models.isEmpty)
        #expect(none.loadedText == "—" && none.serverText == "—")
        let failed = LMStudioParser.parse("memb=8589934592\narm64=1\nerror=Brak hasła administratora – zapisz je w Konfiguracji.\n")
        #expect(failed.error?.contains("Brak hasła") == true)
        let empty = LMStudioParser.parse("cli=yes\nservice=running\n--- cmcr lms ls ---\n[]\n--- cmcr end ---\n")
        #expect(empty.models.isEmpty && empty.warnings.isEmpty)
        #expect(LMStudioParser.failure("CMCR\n✘ Na tym komputerze nie ma konta „x”.\n") == "Na tym komputerze nie ma konta „x”.")
        #expect(LMStudioParser.failure("ssh: connect refused\n") == nil)
    }
}

@Suite struct LabLmstudioFitTests {
    func verdict(_ modelGB: Double, _ m: LMStudioHostState?, context: Int = 4096, download: Bool = true) -> LMStudioVerdict {
        LMStudioFit.assess(modelBytes: Int64(modelGB * 1_000_000_000), context: context, state: m, download: download).verdict
    }

    @Test func twoThirdsOfTheMemoryFitUpTo85PercentIsTight() {
        let m8 = mac(8)
        #expect(verdict(3.9, m8) == .fits)
        #expect(verdict(5.0, m8) == .fits)
        #expect(verdict(5.5, m8) == .tight)
        #expect(verdict(7.5, m8) == .tooBig)
        #expect(verdict(12.1, mac(16)) == .tight)
        #expect(verdict(8.1, mac(16)) == .fits)
        #expect(verdict(12.1, mac(24)) == .fits)
        // Above 36 GB macOS lets the GPU use 3/4.
        #expect(verdict(46, mac(64)) == .fits)
        #expect(verdict(46, mac(36)) == .tooBig)
    }

    @Test func wiredLimitContextIntelAndUnknowns() {
        #expect(verdict(5.5, mac(8, wired: 7000)) == .fits)
        #expect(verdict(5.0, mac(8), context: 32768) == .tooBig)
        #expect(verdict(5.0, mac(16), context: 32768) == .fits)
        #expect(verdict(1, mac(16, arm: false)) == .unsupported)
        #expect(verdict(1, nil) == .notChecked)
        var failed = mac(16); failed.error = "x"
        #expect(verdict(1, failed) == .notChecked)
        #expect(LMStudioFit.assess(modelBytes: nil, state: mac(16), download: true).verdict == .unknownSize)
        #expect(LMStudioFit.assess(modelBytes: 1, state: mac(8, arm: false), download: true).reason.contains("Apple silicon"))
        #expect(LMStudioFit.assess(modelBytes: 7_500_000_000, state: mac(8), download: true).reason.contains("8 GB"))
    }

    @Test func aDownloadKeepsTenPercentAtLeastTenGBFree() {
        // 500 GB volume: 50 GB reserve.
        #expect(verdict(5, mac(16, freeGB: 54)) == .noDisk)
        #expect(verdict(5, mac(16, freeGB: 56)) == .fits)
        // 60 GB volume: the 10 GB minimum.
        #expect(verdict(5, mac(16, freeGB: 14, totalGB: 60)) == .noDisk)
        #expect(verdict(5, mac(16, freeGB: 16, totalGB: 60)) == .fits)
        // Loading needs no disk.
        #expect(verdict(5, mac(16, freeGB: 1), download: false) == .fits)
    }

    @Test func decisionsSkipWhatIsThereAndWhatDoesNotFit() throws {
        let ref = try LMStudioModelRef("qwen/qwen3-8b")
        let there = mac(16, models: [LMStudioModel(key: "qwen/qwen3-8b", path: "lmstudio-community/Qwen3-8B-GGUF/x.gguf",
                                                   sizeBytes: 5_000_000_000)])
        #expect(LMStudioDecision.decide(ref, sizeBytes: 5_000_000_000, context: 4096, state: there, download: true, allowTight: false) == .already)
        #expect(LMStudioDecision.decide(ref, sizeBytes: nil, context: 4096, state: there, download: false, allowTight: false).runs,
                "ładowanie bierze rozmiar z pobranego modelu")
        let tight = LMStudioDecision.decide(ref, sizeBytes: 5_500_000_000, context: 4096, state: mac(8), download: true, allowTight: false)
        #expect(!tight.runs)
        #expect(LMStudioDecision.decide(ref, sizeBytes: 5_500_000_000, context: 4096, state: mac(8), download: true, allowTight: true).runs)
        #expect(!LMStudioDecision.decide(ref, sizeBytes: 1, context: 4096, state: mac(8, arm: false), download: true, allowTight: true).runs)
        #expect(LMStudioDecision.decide(ref, sizeBytes: nil, context: 4096, state: mac(8), download: true, allowTight: false).runs,
                "rozmiar nieznany: pobieranie z kontrolą zapasu na iMacu")

        let summary = LMStudioDecision.summary([
            ("imac01", .run(LMStudioFit(verdict: .fits, reason: ""))),
            ("imac02", tight),
            ("imac03", .skip(LMStudioFit(verdict: .tooBig, reason: ""))),
            ("imac04", .already),
        ], download: true)
        #expect(summary == "Pobieranie: 1 z 4 komputerów; już pobrany: imac04; na granicy (pominięte bez przełącznika): imac02; "
                + "za mało pamięci: imac03.")
        #expect(LMStudioDecision.summary([("imac01", .run(LMStudioFit(verdict: .fits, reason: "")))], download: false)
                == "Ładowanie na 1 komputerze.")
    }
}

@Suite struct LabLmstudioCatalogTests {
    @Test func theListRoundTripsAsTextAndBadLinesAreNamed() throws {
        let text = LMStudioCatalog.text(LMStudioCatalog.builtIn)
        #expect(try LMStudioCatalog.parse(text) == LMStudioCatalog.builtIn)
        let parsed = try LMStudioCatalog.parse("""
        # komentarz
        qwen/qwen3-4b 2,5 od 8 GB RAM

        https://huggingface.co/org/repo/tree/main 1.2
        qwen/qwen3-4b 9
        """)
        #expect(parsed == [LMStudioSuggestion(key: "qwen/qwen3-4b", sizeGB: 2.5, note: "od 8 GB RAM"),
                           LMStudioSuggestion(key: "https://huggingface.co/org/repo", sizeGB: 1.2)])
        #expect(parsed[0].title == "qwen/qwen3-4b – ok. 2,5 GB (od 8 GB RAM)")
        do {
            _ = try LMStudioCatalog.parse("qwen/qwen3-4b 2.5\n$(id) 3")
            Issue.record("przyjęto zły wiersz")
        } catch {
            #expect(error.localizedDescription.contains("Wiersz 2"))
        }
        #expect(throws: LMStudioError.self) { try LMStudioCatalog.parse("qwen/qwen3-4b") }
        #expect(throws: LMStudioError.self) { try LMStudioCatalog.parse("qwen/qwen3-4b 9000") }
        #expect(LMStudioCatalog.find("QWEN/qwen3-4b", in: LMStudioCatalog.builtIn)?.sizeGB == 2.5)
    }

    @Test func theBuiltInListIsValidAndSorted() throws {
        for s in LMStudioCatalog.builtIn { _ = try LMStudioModelRef(s.key) }
        #expect(LMStudioCatalog.builtIn.map(\.sizeGB) == LMStudioCatalog.builtIn.map(\.sizeGB).sorted())
    }
}

@Suite struct LabLmstudioScriptTests {
    /// The part that runs as the administrator, before the student's body.
    func adminPart(_ s: RemoteScript) -> String { s.body.components(separatedBy: "\ncmcr_lms_as '").first ?? s.body }

    var all: [RemoteScript] { ScriptCatalog.lmStudioSamples.map(\.script) }

    @Test func lmsRunsOnlyAsTheStudentAccount() {
        #expect(all.count >= 8)
        for s in all {
            #expect(!s.asRoot)
            let admin = adminPart(s)
            #expect(admin != s.body, "brak wywołania cmcr_lms_as")
            #expect(!admin.contains("$LMS") && !admin.contains("bin/lms"), "lms poza kontem ucznia")
            #expect(admin.contains(#"asroot sudo -H -u "$U" -- /usr/bin/env -i"#))
            #expect(admin.contains(#"[ "$UID_T" -lt 501 ]"#))
            // The password never reaches the student's environment.
            #expect(!admin.contains("CMCR_PW=") )
        }
    }

    @Test func valuesAreQuotedAndTheServerStaysLocal() throws {
        let ref = try LMStudioModelRef("qwen/qwen3-4b", quantization: "q4_k_m")
        let get = Scripts.lmStudioGet(ref, sizeBytes: 2_500_000_000, studentUser: "student")
        #expect(get.body.contains("KEY='\\''qwen/qwen3-4b@q4_k_m'\\''"))
        #expect(get.body.contains("NEEDKB=2441407"))
        #expect(get.body.contains("\"$LMS\" get \"$KEY\" --yes <\"$CMCR_LMS_T/get.in\""))
        #expect(get.body.contains("STALL=600"))
        #expect(Scripts.lmStudioGet(ref, sizeBytes: nil, studentUser: "student").body.contains("NEEDKB=0"))
        #expect(Scripts.lmStudioStatus(studentUser: "o'neil").body.contains(#"U='o'\''neil'"#))
        let start = Scripts.lmStudioServer(start: true, port: 1234, studentUser: "student").body
        #expect(start.contains("--bind 127.0.0.1") && !start.contains("0.0.0.0") && start.contains("PORT=1234"))
        #expect(Scripts.lmStudioServer(start: true, port: 80, studentUser: "student").body.contains("PORT=1024"))
        let load = Scripts.lmStudioLoad(ref, context: 8192, gpu: .ratio(0.25), studentUser: "student").body
        #expect(load.contains("CTX=8192") && load.contains("GPU='\\''0.25'\\''") && load.contains("--yes"))
        let rm = Scripts.lmStudioDelete(folder: "lmstudio-community/Qwen3-4B-GGUF", dryRun: true, studentUser: "student").body
        #expect(rm.contains("cmcr_pin_dir \"$MODELS\"") && rm.contains("cmcr_link_refusal") && rm.contains("DRY=1"))
    }

    @Test func everyScriptPassesBashSyntaxCheck() async {
        let problems = await ScriptCatalog.syntaxCheck(ScriptCatalog.lmStudioSamples)
        #expect(problems.isEmpty, "\(problems)")
        #expect(ScriptCatalog.samples.contains { $0.name == "lmStudioStatus" })
    }

    /// The student's body is bash too: checked on its own (it is a quoted string in the outer script).
    @Test func theStudentBodiesPassBashSyntaxCheck() async throws {
        for s in all {
            let call = try #require(s.body.components(separatedBy: "\ncmcr_lms_as ").last)
            let script = "CMCR_LMS_ERR=/dev/null\ncmcr_lms_as() { printf '%s' \"$1\"; exit 0; }\ncmcr_lms_as " + call
            let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", script])
            let inner = r.stdoutText
            #expect(inner.contains("cmcr_t()"))
            #expect(await ScriptCatalog.check(inner, bash: "/bin/bash") == nil)
        }
    }
}
