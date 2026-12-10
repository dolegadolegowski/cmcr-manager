import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Review fixes of Instalacja › LM Studio (przegląd LAB-16, LAB-17): the size and the context the fit is judged with.
@MainActor
@Suite struct LabLmstudioFixPanelTests {
    /// LAB-16: a size filled in from „Proponowane” belongs to that model; typing another model clears it, so the fit,
    /// the disk check and the confirmation use the new model's size (the list's, or unknown) – not the old one.
    @Test func aSuggestedSizeGoesWithItsModel() {
        let filled = LMStudioSection.SuggestedSize(key: "google/gemma-3-1b", text: "0,8")
        // The suggestion itself (also its own .onChange): kept.
        var r = LMStudioSection.afterModelChange(model: "google/gemma-3-1b", size: "0,8", filled: filled)
        #expect(r.size == "0,8" && r.filled == filled)
        r = LMStudioSection.afterModelChange(model: " Google/Gemma-3-1B ", size: "0,8", filled: filled)
        #expect(r.size == "0,8" && r.filled == filled)
        // Another model typed: the old size goes.
        r = LMStudioSection.afterModelChange(model: "google/gemma-3-12b", size: "0,8", filled: filled)
        #expect(r.size == "" && r.filled == nil)
        // A size the teacher typed is theirs: kept for any model.
        r = LMStudioSection.afterModelChange(model: "google/gemma-3-12b", size: "9", filled: filled)
        #expect(r.size == "9" && r.filled == nil)
        r = LMStudioSection.afterModelChange(model: "pub/other", size: "3", filled: nil)
        #expect(r.size == "3" && r.filled == nil)
    }

    /// LAB-17: the table, the summary and „Pobierz model” judge a download at one context – LM Studio's default, as
    /// `cmcrctl lms get` – never the „Długość kontekstu” field, which is for loading.
    @Test func theTableAndTheDownloadUseTheSameContext() throws {
        let macs = (1...2).map { Machine(name: "imac0\($0)", address: "10.0.0.\($0)", user: "admin") }
        let panel = LMStudioPanel()
        for m in macs {
            var s = LMStudioHostState()
            s.memBytes = 8 * 1_073_741_824
            s.appleSilicon = true
            s.diskTotalKB = 500 * 1_048_576
            s.diskFreeKB = 300 * 1_048_576
            panel.states[m.id] = s
        }
        let ref = try LMStudioModelRef("qwen/qwen3-4b")
        let plan = LMStudioSection.downloadPlan(ref, sizeBytes: 2_500_000_000, machines: macs, states: panel.states, allowTight: false)
        let rows = LMStudioSection.rows(macs, panel: panel, ref: ref, sizeBytes: 2_500_000_000, allowTight: false)
        #expect(rows.map(\.fit) == plan.decisions.map { Optional($0.decision) })
        #expect(plan.run.count == 2 && rows.allSatisfy { $0.fit?.runs == true })
        // At 32768 tokens (the field, for loading) the same 8 GB Macs would be „na granicy” – not for a download.
        #expect(LMStudioFit.assess(modelBytes: 2_500_000_000, context: 32768, state: panel.states[macs[0].id],
                                   download: true).verdict == .tight)
    }
}
