import CMCRCore
import Foundation
import Testing
@testable import CMCRManager

@Suite @MainActor struct OnceDownloadViewTests {
    @Test func onceIsTheDefaultOnlyForSeveralComputers() {
        let url = "https://x.pl/Gra.pkg"
        #expect(!InstallView.downloadsOnce(nil, computers: 1, url: url))
        #expect(InstallView.downloadsOnce(nil, computers: 2, url: url))
        #expect(!InstallView.downloadsOnce(false, computers: 15, url: url))
        #expect(InstallView.downloadsOnce(true, computers: 1, url: url))
        // Only https can be fetched to this Mac.
        #expect(!InstallView.downloadsOnce(true, computers: 15, url: "file:///tmp/Gra.pkg"))
        #expect(!InstallView.downloadsOnce(nil, computers: 15, url: ""))
    }

    /// The download to this Mac shows a bar like an upload; it ends when the upload begins, and never comes back over it.
    @Test func jobShowsTheDownload() {
        let job = Job(machine: Machine(name: "a", address: "a.invalid", user: "a"))
        job.setTransfer(TransferProgress(phase: .downloading, sent: 50, total: 200))
        #expect(job.runningDisplay.text.hasPrefix("Pobieranie na ten Mac") && job.runningDisplay.fraction == 0.25)
        job.packingEnded()
        #expect(job.transfer == nil)
        let inbox = TransferInbox()
        #expect(inbox.put(TransferProgress(phase: .sending, sent: 1, total: 2)))
        #expect(!inbox.put(TransferProgress(phase: .downloading, sent: 1, total: 2)))
        #expect(inbox.take()?.phase == .sending)
    }

    /// Macs waiting for their turn get the reason of a failed download, they do not repeat it; a retry of the batch does.
    @Test func failedDownloadIsNotRepeatedInABatch() async {
        final class Count: @unchecked Sendable { let lock = NSLock(); var n = 0 }
        let count = Count()
        let shared = SharedPayload(fetchOnce: { _, _ in
            count.lock.withLock { count.n += 1 }
            return .failure(ShareError("Suma się nie zgadza."))
        })
        for _ in 0..<3 {
            let r = await shared.useIfAvailable { url, problem in
                #expect(url == nil && problem == "Suma się nie zgadza.")
                return CommandResult(exitCode: 1)
            }
            #expect(!r.succeeded)
        }
        #expect(count.lock.withLock { count.n } == 1)
        await shared.discardNow()
        _ = await shared.useIfAvailable { _, _ in CommandResult(exitCode: 1) }
        #expect(count.lock.withLock { count.n } == 2)
    }

    @Test func modelsThatCanBeSent() {
        let a = Machine(name: "a", address: "a.invalid", user: "a"), b = Machine(name: "b", address: "b.invalid", user: "b")
        var s = LMStudioHostState()
        s.models = [LMStudioModel(key: "q/m", path: "Pub/M/x.gguf", sizeBytes: 1), LMStudioModel(key: "q/m@2", path: "Pub/M/y.gguf", sizeBytes: 1),
                    LMStudioModel(key: "wbudowany", path: "x.gguf")]
        let origins = LMStudioOrigin.all([a, b], states: [b.id: s], local: nil)
        #expect(origins.map(\.name) == ["b"] && origins.first?.models.map(\.folder) == ["Pub/M"])
        #expect(LMStudioOrigin.all([a], states: [:], local: s).map(\.name) == ["Ten Mac"])
    }
}
