import CMCRCore
import Foundation

extension AppModel {
    /// Runs a long installation (Unity, Homebrew, an installer from an address) on `targets`. It goes on on the iMac when
    /// the connection or this Mac goes away; the same button pressed again joins it. „Przerwij” stops it there, unless it
    /// is installing something that would be left half done. At most three iMacs download at once in the whole app.
    @discardableResult
    func runInstall(_ title: String, on targets: [Machine], _ install: LongInstall) -> Batch? {
        runBatch(title, on: targets, maxParallel: CaskUpdateParallel.limit(maxParallel: settings.maxParallel)) { m, job in
            await self.inDownloadSlot(job) {
                await Operations.longInstall(install, on: m, password: self.password(for: m), settings: self.sshSettings,
                                             handle: job.handle, maxCapture: Self.jobCapture, onOutput: OutputSink(job).callback)
            }
        }
    }

    /// One of the three download slots of the app, also for the updates of Homebrew programs.
    func inDownloadSlot(_ job: Job, _ body: @MainActor () async -> CommandResult) async -> CommandResult {
        let output = OutputSink(job).callback
        return await DownloadSlots.run(handle: job.handle, waiting: { output(.stdout, Data(DownloadSlots.waitingNote.utf8)) }, body)
    }
}
