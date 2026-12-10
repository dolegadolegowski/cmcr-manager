import Foundation
import Testing
@testable import CMCRCore

// Review fixes of LM Studio (przegląd LAB-13…LAB-17): the remote scripts and the per-Mac decisions. The behaviour on a
// Mac is checked end to end in Tests/e2e/suites/lab-lmstudio.sh.

@Suite struct LabLmstudioFixTests {
    /// LAB-14: an MLX/safetensors model is a folder – `lms ps --json` gives `"path":"PUB/REPO"` without a file part.
    @Test func aLoadedModelIsFoundAlsoWhenItsPathIsTheFolder() {
        let rm = Scripts.lmStudioDelete(folder: "lmstudio-community/qwen3-4b-mlx-4bit", dryRun: false, studentUser: "student").body
        #expect(rm.contains(#"*"\"path\":\"$LF/"*|*"\"path\":\"$LF\""*)"#))
        let get = Scripts.lmStudioGet(try! LMStudioModelRef("lmstudio-community/qwen3-4b-mlx-4bit"), sizeBytes: nil,
                                      studentUser: "student").body
        #expect(get.contains(#"*"\"path\":\"$MATCH/"*|*"\"path\":\"$MATCH\""*"#))
    }

    static func mac(_ keys: [String], fromFolder: Bool = false) -> LMStudioHostState {
        var s = LMStudioHostState()
        s.memBytes = 8 * 1_073_741_824
        s.appleSilicon = true
        s.models = keys.map { LMStudioModel(key: $0, path: "\($0)/model.gguf", sizeBytes: 2_500_000_000) }
        s.modelsFromFolder = fromFolder
        return s
    }

    /// LAB-15: a load goes only where the model is – `lms load --yes` would otherwise load another model whose key
    /// fuzzily matches (qwen/qwen3-4b is a subsequence of qwen/qwen3-14b).
    @Test func aLoadSkipsMacsWithoutTheModel() throws {
        let ref = try LMStudioModelRef("qwen/qwen3-4b")
        let other = Self.mac(["qwen/qwen3-14b"])
        let d = LMStudioDecision.decide(ref, sizeBytes: 2_500_000_000, context: 4096, state: other, download: false, allowTight: false)
        guard case .skip(let fit) = d else { Issue.record("ładowanie na Macu bez modelu: \(d)"); return }
        #expect(fit.verdict == .notDownloaded && fit.verdict.label == "Nie pobrany")
        #expect(LMStudioDecision.decide(ref, sizeBytes: 2_500_000_000, context: 4096, state: Self.mac([]), download: false,
                                        allowTight: false) == d)
        #expect(LMStudioDecision.summary([("imac01", d)], download: false) == "Ładowanie: 0 z 1 komputera; nie pobrany: imac01.")
        // A download is not affected; the Mac that has the model loads it.
        #expect(LMStudioDecision.decide(ref, sizeBytes: 2_500_000_000, context: 4096, state: other, download: true, allowTight: false).runs)
        #expect(LMStudioDecision.decide(ref, sizeBytes: nil, context: 4096, state: Self.mac(["qwen/qwen3-4b"]), download: false,
                                        allowTight: false).runs)
        // Unknown here – the script checks the exact key on the Mac: models read from their folders (no keys), a quantization.
        #expect(LMStudioDecision.decide(ref, sizeBytes: 2_500_000_000, context: 4096, state: Self.mac(["qwen/qwen3-14b"], fromFolder: true),
                                        download: false, allowTight: false).runs)
        #expect(LMStudioDecision.decide(try LMStudioModelRef("qwen/qwen3-4b@q4_k_m"), sizeBytes: 2_500_000_000, context: 4096,
                                        state: other, download: false, allowTight: false).runs)
        // Intel stays „Wymaga Apple silicon”.
        var intel = other; intel.appleSilicon = false
        guard case .skip(let f) = LMStudioDecision.decide(ref, sizeBytes: 1, context: 4096, state: intel, download: false,
                                                         allowTight: false) else { Issue.record("Intel"); return }
        #expect(f.verdict == .unsupported)
    }

    /// LAB-15: the script loads the model whose key is exactly the one asked for, by its path (`lms load --exact`).
    @Test func theLoadScriptLoadsOnlyTheExactModel() throws {
        let load = Scripts.lmStudioLoad(try LMStudioModelRef("qwen/qwen3-4b"), context: 4096, gpu: .max, studentUser: "student").body
        #expect(load.contains("MATCH='\\''qwen/qwen3-4b'\\''") && load.contains("QUANT='\\'''\\''"))
        #expect(load.contains(#""$LMS" load --exact "$MPATH""#))
        #expect(!load.contains(#""$LMS" load "$KEY""#))
        let hf = Scripts.lmStudioLoad(try LMStudioModelRef("https://huggingface.co/Org/Repo-GGUF", quantization: "Q4_K_M"),
                                      context: 4096, gpu: .max, studentUser: "student").body
        #expect(hf.contains("MATCH='\\''org/repo-gguf'\\''") && hf.contains("QUANT='\\''q4_k_m'\\''"))
    }
}
