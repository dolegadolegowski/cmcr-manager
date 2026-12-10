import Foundation

/// Multi-step operations shared by the app and the `cmcrctl` command line tool.
public enum Operations {
    public typealias Output = @Sendable (OutputChannel, Data) -> Void

    static func remoteTempPath() -> String {
        "/tmp/cmcr-up-\(UUID().uuidString.prefix(8).lowercased()).tar"
    }

    /// cmcr-push: upload a payload archive and unpack it into `destination`.
    public static func push(payload: URL, to host: Machine, destination: String, owner: String, mode: String,
                            asRoot: Bool, password: String?, settings: SSHSettings,
                            handle: ProcessHandle? = nil, onOutput: Output? = nil) async -> CommandResult {
        let remoteTar = remoteTempPath()
        onOutput?(.stdout, Data("→ Wysyłanie \(ByteCountFormatter.string(fromByteCount: Payload.size(of: payload), countStyle: .file))…\n".utf8))
        let up = await SSH.upload([payload], to: remoteTar, on: host, password: password, settings: settings, handle: handle)
        guard up.succeeded else {
            if uploadMayHaveStarted(up) {
                await discardUpload(remoteTar, on: host, password: password, settings: settings)
            }
            return up
        }
        let r = await SSH.run(Scripts.pushFinalize(remoteTar: remoteTar, destination: destination, owner: owner,
                                                   mode: mode, asRoot: asRoot),
                              on: host, password: password, settings: settings, handle: handle, onOutput: onOutput)
        if !r.succeeded { await discardUpload(remoteTar, on: host, password: password, settings: settings) }
        return r
    }

    /// Whether a failed upload may have left part of the archive in the Mac's /tmp: not when the Mac could not be
    /// reached or refused the login (nothing was written there), otherwise yes (cancelled, timed out, dropped).
    static func uploadMayHaveStarted(_ r: CommandResult) -> Bool {
        if r.succeeded { return false }
        switch SSH.diagnose(r).0 {
        case .offline, .authFailed: return false
        default: return true
        }
    }

    /// Removes an archive left in the Mac's /tmp (AUDIT PLI-02): after an interrupted upload, or when the script
    /// that unpacks and removes it failed or never ran (sudo refused, connection dropped). Best effort.
    static func discardUpload(_ remoteTar: String, on host: Machine, password: String?, settings: SSHSettings) async {
        _ = await SSH.run(RemoteScript("rm -f -- \(shQuote(remoteTar))"), on: host, password: password,
                          settings: settings, timeout: 20)
    }

    /// Uploads installers (.pkg/.dmg/.zip/.app) and installs them as root. Without `allowUnsigned`, installers
    /// lacking a valid Apple signature and notarization are refused (see `Scripts.installLibrary`).
    public static func install(payload: URL, on host: Machine, allowUnsigned: Bool = false, password: String?,
                               settings: SSHSettings, handle: ProcessHandle? = nil,
                               onOutput: Output? = nil) async -> CommandResult {
        let remoteTar = remoteTempPath()
        onOutput?(.stdout, Data("→ Wysyłanie instalatorów (\(ByteCountFormatter.string(fromByteCount: Payload.size(of: payload), countStyle: .file)))…\n".utf8))
        let up = await SSH.upload([payload], to: remoteTar, on: host, password: password, settings: settings, handle: handle)
        guard up.succeeded else {
            if uploadMayHaveStarted(up) {
                await discardUpload(remoteTar, on: host, password: password, settings: settings)
            }
            return up
        }
        let r = await SSH.run(Scripts.installPayload(remoteTar: remoteTar, allowUnsigned: allowUnsigned), on: host,
                              password: password, settings: settings, handle: handle, onOutput: onOutput)
        if !r.succeeded { await discardUpload(remoteTar, on: host, password: password, settings: settings) }
        return r
    }

    /// cmcr-pull: fetch the contents of a remote folder into `localDirectory`.
    public static func pull(source: String, from host: Machine, into localDirectory: URL, asRoot: Bool,
                            options: CollectOptions = CollectOptions(), password: String?, settings: SSHSettings,
                            handle: ProcessHandle? = nil, onOutput: Output? = nil,
                            onProgress: CollectProgressHandler? = nil) async -> CommandResult {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-pull-\(UUID().uuidString).tar")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let r = await downloadWatched(tmp, compressed: options.compress, onProgress: onProgress) {
            await SSH.run(Scripts.pullArchive(source: source, asRoot: asRoot, options: options), on: host,
                          password: password, settings: settings, stdoutFile: tmp, handle: handle, onOutput: onOutput)
        }
        guard r.succeeded else { return r }
        if let x = await unpackUntrusted(tmp, into: localDirectory) { return x }
        let ls = await ProcessRunner.run("/bin/ls", ["-l", localDirectory.path])
        onOutput?(.stdout, Data("Pobrano do \(localDirectory.path):\n".utf8) + ls.stdout)
        return CommandResult(exitCode: 0, stdout: ls.stdout, stderr: r.stderr)
    }

    // Screen capture (`screenshot`): see ScreenCapture.swift.

    /// Local folder layout from README "Prepare files moving": ~/Public/cmcr/{all,<host>}.
    public static func prepareLocalFolders(base: String, hosts: [Machine]) throws -> URL {
        let root = URL(fileURLWithPath: expandTilde(base), isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("all"), withIntermediateDirectories: true)
        for h in hosts {
            try fm.createDirectory(at: root.appendingPathComponent(h.folderKey), withIntermediateDirectories: true)
        }
        return root
    }

    /// Items cmcr-push would send to a host: everything in `<base>/all` plus `<base>/<host>`.
    public static func conventionItems(base: String, host: Machine, includeAll: Bool = true) -> [URL] {
        let root = URL(fileURLWithPath: expandTilde(base), isDirectory: true)
        var dirs = [root.appendingPathComponent(host.folderKey)]
        if includeAll { dirs.insert(root.appendingPathComponent("all"), at: 0) }
        return dirs.flatMap { dir in
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent != ".DS_Store" }
        }
    }
}
