import Foundation
import SwiftUI
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Instalacja › LM Studio: which Macs an action runs on, what the table shows per Mac.
@MainActor
@Suite struct LabLmstudioPanelTests {
    static func state(ramGB: Int64, arm: Bool = true, models: [String] = []) -> LMStudioHostState {
        var s = LMStudioHostState()
        s.memBytes = ramGB * 1_073_741_824
        s.appleSilicon = arm
        s.diskTotalKB = 500 * 1_048_576
        s.diskFreeKB = 300 * 1_048_576
        s.models = models.map { LMStudioModel(key: $0, path: "pub/\($0.split(separator: "/").last!)/m.gguf", sizeBytes: 5_000_000_000) }
        return s
    }

    @Test func planRunsOnlyWhereTheModelFits() throws {
        let macs = (1...5).map { Machine(name: String(format: "imac%02d", $0), address: "10.0.0.\($0)", user: "admin") }
        let states: [UUID: LMStudioHostState] = [
            macs[0].id: Self.state(ramGB: 16),
            macs[1].id: Self.state(ramGB: 8),
            macs[2].id: Self.state(ramGB: 16, arm: false),
            macs[3].id: Self.state(ramGB: 16, models: ["qwen/qwen3-8b"]),
        ]
        let ref = try LMStudioModelRef("qwen/qwen3-8b")
        let plan = LMStudioPlan.make(ref, sizeBytes: 5_500_000_000, context: 4096, machines: macs, states: states, download: true,
                                     allowTight: false)
        #expect(plan.run.map(\.name) == ["imac01"])
        #expect(plan.summary == "Pobieranie: 1 z 5 komputerów; już pobrany: imac04; na granicy (pominięte bez przełącznika): imac02; "
                + "wymaga Apple silicon: imac03; nie sprawdzono: imac05.")
        let tight = LMStudioPlan.make(ref, sizeBytes: 5_500_000_000, context: 4096, machines: macs, states: states, download: true,
                                      allowTight: true)
        #expect(tight.run.map(\.name) == ["imac01", "imac02"])
        // Loading: the Mac that has the model loads it, with its own size.
        let load = LMStudioPlan.make(ref, sizeBytes: nil, context: 4096, machines: [macs[3]], states: states, download: false,
                                     allowTight: false)
        #expect(load.run.map(\.name) == ["imac04"])
    }

    @Test func tableRowsShowTheFitOfTheChosenModel() throws {
        let macs = (1...2).map { Machine(name: "imac0\($0)", address: "10.0.0.\($0)", user: "admin") }
        let panel = LMStudioPanel()
        panel.states[macs[0].id] = Self.state(ramGB: 8)
        panel.loading.insert(macs[1].id)
        panel.errors[macs[1].id] = "Na tym komputerze nie ma konta „student”."
        let rows = LMStudioSection.rows(macs, panel: panel, ref: try LMStudioModelRef("pub/big"), sizeBytes: 7_500_000_000,
                                        context: 4096, allowTight: false)
        #expect(rows.count == 2 && rows[1].loading && rows[1].error != nil && rows[1].state == nil)
        let fit = try #require(rows[0].fit)
        #expect(LMStudioSection.fitLabel(fit) == "Za mało pamięci")
        #expect(LMStudioSection.fitColor(fit) == .red)
        #expect(LMStudioSection.fitHelp(fit).contains("8 GB RAM"))
        #expect(LMStudioSection.fitLabel(.already) == "Już pobrany")
        #expect(LMStudioSection.rows(macs, panel: panel, ref: nil, sizeBytes: nil, context: 4096, allowTight: false)[0].fit == nil)
        #expect(LMStudioGPU.parse("0.5")?.argument == "0.50" && LMStudioGPU.parse("x") == nil)
    }
}

/// The state is read from the Macs; a Mac that cannot be reached says why. Needs the isolated configuration.
@Suite(.serialized, .enabled(if: AppTestEnvironment.isIsolated, "uruchamiaj przez scripts/test.sh (izolowana konfiguracja)"))
@MainActor
struct LabLmstudioModelTests {
    @Test func unreachableMacGetsAReason() async throws {
        let a = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([a])
        model.refreshLMStudio([a])
        #expect(model.lmStudio.loading.contains(a.id))
        for _ in 0..<200 where model.lmStudio.loading.contains(a.id) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(!model.lmStudio.loading.contains(a.id))
        #expect(model.lmStudio.states[a.id] == nil)
        #expect(model.lmStudio.errors[a.id]?.isEmpty == false)
    }

    @Test func theSuggestedListIsKeptInTheConfiguration() throws {
        defer { LMStudioCatalog.save([]) }
        let mine = [LMStudioSuggestion(key: "pub/model", sizeGB: 1.5, note: "test")]
        #expect(LMStudioCatalog.save(mine) == nil)
        #expect(LMStudioCatalog.load() == mine)
        #expect(LMStudioCatalog.save([]) == nil)
        #expect(LMStudioCatalog.load() == LMStudioCatalog.builtIn)
    }
}
