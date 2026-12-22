import CMCRCore
import Foundation

/// Long installations (`LongInstall`: Unity, `brew install`, `install-url`): they run on the iMac on their own, and
/// cmcrctl follows them over a lost connection. At most `CaskUpdateParallel.maximum` iMacs download at once unless -j
/// says otherwise, as for cask-update.
func runInstalls(_ list: [Machine], jobs: Int?, prefix: Bool, settings: AppSettings, ssh: SSHSettings,
                 header: @escaping @Sendable (Machine) -> String = { "\($0.name):" }, keepCode: Bool = false,
                 limits: LongInstallLimits? = nil, _ install: LongInstall) async -> [Int32] {
    let parallel = jobs ?? CaskUpdateParallel.limit(maxParallel: settings.maxParallel)
    return await runHosts(list, jobs: parallel, prefixLines: prefix) { io in
        io.out(header(io.host))
        // Ctrl-C stops the installation on the iMac, not only the watching (Interruption).
        let r = await Interruption.shared.job(on: io.host) { handle in
            await Operations.longInstall(install, on: io.host, password: Keychain.password(for: io.host), settings: ssh,
                                         handle: handle, limits: limits, onOutput: io.stream)
        }
        return io.report(r, passThrough: keepCode)
    }
}
