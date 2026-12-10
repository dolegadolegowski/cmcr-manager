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
}
