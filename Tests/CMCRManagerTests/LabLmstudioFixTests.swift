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
}
