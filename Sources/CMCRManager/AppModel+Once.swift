import CMCRCore
import Foundation

/// „Pobierz raz, roześlij wszystkim”: a file fetched to this Mac once and sent to the Macs of a batch (OnceDownload.swift).
extension AppModel {
    /// The last measured speed of each Mac (this Mac → iMac, Mb/s), nil where it was not measured.
    func measuredSpeeds(_ targets: [Machine]) -> [Double?] { targets.map { statuses[$0.id]?.speed?.upMbps } }

    /// Downloads an installer to this Mac once, then sends it to `targets` (at most three at once) and installs it there
    /// like a local file: every Mac checks the signature and the notarization itself.
    func installOnce(_ installer: OnceInstaller, on targets: [Machine]) {
        let share = OnceShare(installer)
        let allowUnsigned = installAllowUnsigned
        runBatch("Instalacja z URL (pobranie raz): \(installer.name)", on: targets, maxParallel: SendSlots.limit, operation: { m, job in
            await share.install(on: m, allowUnsigned: allowUnsigned, password: self.password(for: m), settings: self.sshSettings,
                                handle: job.handle, onOutput: OutputSink(job).callback, onProgress: job.transferHandler)
        }, completion: { _ in share.discard() })
    }
}
