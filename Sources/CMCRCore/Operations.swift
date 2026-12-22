import Foundation

/// Multi-step operations shared by the app and the `cmcrctl` command line tool.
public enum Operations {
    public typealias Output = @Sendable (OutputChannel, Data) -> Void

    /// cmcr-push: upload a payload archive and unpack it into `destination`. `onProgress` follows the upload
    /// (bytes, speed, time left); the job's output gets „✔ Wysłano … w … (… MB/s)” when it is done. `existing` says
    /// what happens to files that are already there.
    public static func push(payload: URL, to host: Machine, destination: String, owner: String, mode: String,
                            asRoot: Bool, existing: ExistingFiles = .replace, password: String?, settings: SSHSettings,
                            handle: ProcessHandle? = nil, onOutput: Output? = nil,
                            onProgress: TransferHandler? = nil) async -> CommandResult {
        let (target, up) = await send(payload, what: "→ Wysyłanie", to: host, password: password, settings: settings,
                                      handle: handle, onOutput: onOutput, onProgress: onProgress)
        guard up.succeeded else { return up }
        onOutput?(.stdout, Data("→ Rozpakowywanie na komputerze…\n".utf8))
        let r = await SSH.run(Scripts.pushFinalize(remoteTar: target.tar, destination: destination, owner: owner,
                                                   mode: mode, asRoot: asRoot, existing: existing),
                              on: host, password: password, settings: settings, handle: handle, onOutput: onOutput)
        if !r.succeeded { await discardUpload(target, on: host, password: password, settings: settings) }
        return r
    }

    /// Sends `payload` into a fresh `UploadTarget` on the Mac: „<what> <size>…” first, „✔ Wysłano …” after. A failed
    /// upload that may have left something behind is cleaned up here.
    static func send(_ payload: URL, what: String, to host: Machine, password: String?, settings: SSHSettings,
                     handle: ProcessHandle?, onOutput: Output?,
                     onProgress: TransferHandler?) async -> (UploadTarget, CommandResult) {
        let target = UploadTarget.make()
        onOutput?(.stdout, Data("\(what) \(TransferText.bytes(Payload.size(of: payload)))…\n".utf8))
        // Interrupted or failed: the progress ends with `.stopped` – at once on „Przerwij”/Ctrl-C, not only after ssh
        // and its shared connection let go and the partial archive was removed – so the app and cmcrctl stop showing
        // the last speed and time left (przegląd LAB-11, LAB-12).
        let relay = UploadProgressRelay(onProgress)
        let stopOnCancel = handle?.addCancelAction { relay.stop() }
        let up = await SSH.upload(payload, to: target, on: host, password: password, settings: settings,
                                  handle: handle, onProgress: { relay.report($0) }, onOutput: onOutput)
        if let stopOnCancel { handle?.removeCancelAction(stopOnCancel) }
        guard up.succeeded else {
            relay.stop()
            if uploadMayHaveStarted(up) {
                await discardUpload(target, on: host, password: password, settings: settings)
            }
            return (target, up)
        }
        if let done = relay.latest, done.isDone {
            onOutput?(.stdout, Data((done.finishedLine + "\n").utf8))
        }
        return (target, up)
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

    /// Removes an upload left in the Mac's /tmp (AUDIT PLI-02): after an interrupted upload, or when the script
    /// that unpacks and removes it failed or never ran (sudo refused, connection dropped). Best effort; only a folder
    /// named the way `UploadTarget.make` names them.
    static func discardUpload(_ target: UploadTarget, on host: Machine, password: String?, settings: SSHSettings) async {
        guard UploadTarget.isValid(target.dir) else { return }
        _ = await SSH.run(RemoteScript("rm -rf -- \(shQuote(target.dir))"), on: host, password: password,
                          settings: settings, timeout: 20)
    }

    /// Uploads installers (.pkg/.dmg/.zip/.app) and installs them as root. Without `allowUnsigned`, installers
    /// lacking a valid Apple signature and notarization are refused (see `Scripts.installLibrary`).
    public static func install(payload: URL, on host: Machine, allowUnsigned: Bool = false, password: String?,
                               settings: SSHSettings, handle: ProcessHandle? = nil,
                               onOutput: Output? = nil, onProgress: TransferHandler? = nil) async -> CommandResult {
        let (target, up) = await send(payload, what: "→ Wysyłanie instalatorów", to: host, password: password,
                                      settings: settings, handle: handle, onOutput: onOutput, onProgress: onProgress)
        guard up.succeeded else { return up }
        onOutput?(.stdout, Data("→ Instalowanie…\n".utf8))
        let r = await SSH.run(Scripts.installPayload(remoteTar: target.tar, allowUnsigned: allowUnsigned), on: host,
                              password: password, settings: settings, handle: handle, onOutput: onOutput)
        if !r.succeeded { await discardUpload(target, on: host, password: password, settings: settings) }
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
