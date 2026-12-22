import CMCRCore
import Foundation

/// `install` / `install-url`, plus `_builder`: a hidden hook that runs one remote script builder with
/// explicit parameters, used by the end-to-end tests (Tests/e2e/suites/scripts.sh).
@MainActor
enum ScriptCommands {
    nonisolated static let usage = """
      cmcrctl install plik… KOMP [--allow-unsigned] [--no-progress]
                                                zainstaluj programy (.pkg/.dmg/.zip/.app) jako root; bez
                                                --allow-unsigned tylko z ważnym podpisem i notaryzacją Apple;
                                                --no-progress: bez wiersza postępu wysyłania w terminalu
      cmcrctl install-url https://… KOMP [--sha256 SUMA] [--allow-unsigned] [--once]
                                                pobierz instalator na iMacu (tylko https) i zainstaluj;
                                                działa dalej mimo zerwanego połączenia, naraz pobierają
                                                najwyżej 3 komputery (-j N: inna liczba);
                                                --once: pobierz raz na ten Mac, pokaż sumę SHA-256
                                                i roześlij (najwyżej na 3 komputery naraz)
    """

    /// `--root` is accepted for compatibility: installing always runs as root.
    nonisolated static let specs: [String: ModuleSpec] = [
        "install": ModuleSpec(flags: ["--root", "--allow-unsigned", "--no-progress"], parallel: true),
        "install-url": ModuleSpec(flags: ["--root", "--allow-unsigned", "--once", "--no-progress"], values: ["--sha256"], maxPositional: 2, parallel: true),
        "unity": UnityCLI.spec,
        "lms": LMStudioCLI.spec,
        "cask-update": CaskUpdateCLI.spec,
    ]

    /// Exit status, or nil when `command` is not one of these (`args` without the command word).
    static func run(_ command: String, _ args: [String]) async -> Int32? {
        guard let spec = specs[command] else { return nil }
        let a = ModuleArguments.parse(command, args, spec)
        switch command {
        case "install": return await install(a)
        case "unity": return await UnityCLI.run(a)
        case "lms": return await LMStudioCLI.run(a)
        case "cask-update": return await CaskUpdateCLI.run(a)
        default: return await installURL(a)
        }
    }

    nonisolated static let installerExtensions: Set<String> = ["pkg", "mpkg", "dmg", "zip", "app"]

    static func install(_ a: ModuleArguments) async -> Int32 {
        var files = a.positional
        var spec: String?
        // The host list comes last. It is recognised by what it is – a selection of computers (all, 4, 1-5, @2, a name
        // or address from the list) that is not a path or an installer – and never only because no local file has
        // that name: ~/Public/cmcr holds the folders `all` and `<address>` (cmcr-helpers), and `install X.pkg all`
        // there must not send the folder `all` to every Mac. Any other last argument that is not a local file is
        // taken as the host list too (and reported if it selects nothing).
        if files.count >= 2, let last = files.last {
            let exists = FileManager.default.fileExists(atPath: expandTilde(last))
            let selects = !last.contains("/") && !installerExtensions.contains((last as NSString).pathExtension.lowercased())
                && (try? HostSpec.select(last, from: legacyCLI.hosts)) != nil
            if selects || !exists {
                spec = last
                files.removeLast()
            }
            if selects && exists {
                Console.err("Uwaga: „\(last)” to wybór komputerów – lokalny plik lub folder o tej nazwie podaj jako ./\(last).")
            }
        }
        guard !files.isEmpty else { moduleUsageError(a.command, "Użycie: cmcrctl install plik… KOMP [--allow-unsigned]") }
        let urls = files.map { URL(fileURLWithPath: expandTilde($0)).standardizedFileURL }
        for u in urls where !FileManager.default.fileExists(atPath: u.path) {
            moduleUsageError(a.command, "Brak pliku: \(u.path)")
        }
        let targets = ModuleHosts.changing(spec, a.command)
        // A job of its own: Ctrl-C stops the packing and removes the archive, and nothing is installed (AUDIT REV-44).
        let payload: URL
        switch await Interruption.shared.pack(urls) {
        case .failure(let e) where Interruption.shared.isInterrupted:
            Console.err("✘ \(e.localizedDescription) Na komputerach nic nie zostało zmienione.")
            return ExitCode.failure
        case .failure(let e): fail(e.localizedDescription)
        case .success(let url): payload = url
        }
        defer { Interruption.shared.discard(payload) }
        // Logged once the files are packed, right before anything runs on the iMacs.
        logAction(targets)
        let ssh = sshSettings
        let allowUnsigned = a.has("--allow-unsigned")
        return await eachHost(targets, a) { io in
            // A registered job: Ctrl-C stops the upload or the installer on the iMac too (Interruption).
            let r = await Interruption.shared.job(on: io.host) { handle in
                await Operations.install(payload: payload, on: io.host, allowUnsigned: allowUnsigned,
                                         password: Keychain.password(for: io.host), settings: ssh, handle: handle,
                                         onOutput: io.stream, onProgress: io.transfer)
            }
            return io.report(r)
        }
    }

    static func installURL(_ a: ModuleArguments) async -> Int32 {
        guard let url = a[0], url.contains("://") else {
            moduleUsageError(a.command, "Użycie: cmcrctl install-url https://… KOMP [--sha256 SUMA] [--allow-unsigned] [--once]")
        }
        guard Scripts.isSecureDownloadURL(url) else {
            moduleUsageError(a.command, "Dozwolone są tylko adresy https:// (lub file://) – przez http:// ktoś w sieci "
                             + "szkolnej mógłby podmienić instalator.")
        }
        let sha256: String? = a.value("--sha256").map { raw in
            guard let hex = Scripts.normalizedSHA256(raw) else {
                moduleUsageError(a.command, "--sha256: oczekiwano 64 znaków szesnastkowych (suma SHA-256), podano „\(raw)”.")
            }
            return hex
        }
        let allowUnsigned = a.has("--allow-unsigned")
        if a.has("--once") {
            do { return await installOnce(a, try OnceInstaller(url, sha256: sha256), allowUnsigned: allowUnsigned) } catch {
                moduleUsageError(a.command, "--once: \(error.localizedDescription)")
            }
        }
        let targets = ModuleHosts.changing(a[1], a.command)
        logAction(targets)
        let codes = await runInstalls(targets, jobs: a.jobs, prefix: a.prefix, settings: settings, ssh: sshSettings,
                                      .url(url, sha256: sha256, allowUnsigned: allowUnsigned))
        return codes.allSatisfy { $0 == ExitCode.success } ? ExitCode.success : ExitCode.failure
    }

    /// `install-url --once`: one download to this Mac, then sent to the iMacs and installed like a local file.
    static func installOnce(_ a: ModuleArguments, _ installer: OnceInstaller, allowUnsigned: Bool) async -> Int32 {
        let targets = ModuleHosts.changing(a[1], a.command)
        let estimate = ShareEstimate(bytes: await installer.size(), computers: targets.count, speeds: measuredSpeeds(targets))
        Console.out(estimate.internet(once: true))
        Console.out(estimate.sending)
        logAction(targets)
        let share = OnceShare(installer)
        let ssh = sshSettings
        var b = a
        b.jobs = min(a.jobs ?? SendSlots.limit, SendSlots.limit)
        let code = await eachHost(targets, b) { io in
            let r = await Interruption.shared.job(on: io.host) { handle in
                await share.install(on: io.host, allowUnsigned: allowUnsigned, password: Keychain.password(for: io.host), settings: ssh,
                                    handle: handle, onOutput: io.stream, onProgress: io.transfer)
            }
            return io.report(r)
        }
        await share.discardNow()
        return code
    }

    /// The last measured speed of each Mac (the app's speed tests are kept with the Mac's last status).
    static func measuredSpeeds(_ hosts: [Machine]) -> [Double?] {
        let known = ClassroomStore.loadSnapshots()
        return hosts.map { known[$0.id]?.speed?.upMbps }
    }

    /// `_builder` only: the remote exit code is kept, the e2e suites check the codes of the script builders.
    static func runRaw(_ script: RemoteScript, _ spec: String, render: Bool = false) async -> Int32 {
        var status: Int32 = 0
        for h in legacyCLI.targets(spec) {
            Console.out("\(h.name):")
            let renderer = UninstallReport.StreamRenderer()
            let r = await SSH.run(script, on: h, password: Keychain.password(for: h), settings: sshSettings,
                                  onOutput: render ? renderer.wrap(Console.printer) : Console.printer)
            if render {
                for channel in [OutputChannel.stdout, .stderr] { Console.write(channel, renderer.finish(channel)) }
            }
            status = max(status, rawCode(r))
        }
        return status
    }

    static func rawCode(_ r: CommandResult) -> Int32 {
        if !r.succeeded { Console.err("✘ \(SSH.diagnose(r).1)") }
        return r.succeeded ? 0 : (r.exitCode == 0 ? 1 : r.exitCode)
    }

    /// `_builder NAME HOST [arguments…]`
    static func builder(_ args: [String]) async -> Int32 {
        // Test hook: never against the real lab configuration and Keychain by accident.
        guard let dir = ProcessInfo.processInfo.environment["CMCR_CONFIG_DIR"], !dir.isEmpty else {
            fail("_builder służy do testów i wymaga CMCR_CONFIG_DIR (osobnej konfiguracji).")
        }
        guard args.count >= 2 else { fail("Użycie: cmcrctl _builder NAZWA all|nr [argumenty…]") }
        let name = args[0], spec = args[1]
        var a = Array(args.dropFirst(2))
        func flag(_ f: String) -> Bool {
            guard let i = a.firstIndex(of: f) else { return false }
            a.remove(at: i)
            return true
        }
        func option(_ o: String, _ fallback: Int) -> Int {
            guard let i = a.firstIndex(of: o), i + 1 < a.count else { return fallback }
            let v = Int(a[i + 1]) ?? fallback
            a.removeSubrange(i...(i + 1))
            return v
        }
        func arg(_ i: Int) -> String {
            guard i < a.count else { fail("Brak argumentu nr \(i + 1) dla \(name).") }
            return a[i]
        }
        let script: RemoteScript
        switch name {
        case "status": script = Scripts.status(checkSudo: flag("--sudo"))
        case "clean-folder": script = Scripts.cleanFolder(arg(0), dryRun: flag("--dry-run"))
        case "list-folder": script = Scripts.listFolder(arg(0), asRoot: root)
        case "distribute-key": script = Scripts.distributeKey(arg(0), authorizedKeys: arg(1))
        case "launch-app":
            let newInstance: Bool? = flag("--new") ? true : (flag("--same") ? false : nil)
            script = Scripts.launchApp(arg(0), arguments: a.count > 1 ? a[1] : "", newInstance: newInstance)
        case "quit-app":
            let term = flag("--term")
            let wait = option("--wait", 10)
            script = Scripts.quitApp(arg(0), force: force, terminateIfRunning: term, wait: wait)
        case "uninstall":
            // _builder uninstall HOST TARGET… [--dry-run] [--with-package-files] – output as cmcrctl uninstall shows it.
            let dry = flag("--dry-run"), pkg = flag("--with-package-files")
            guard !a.isEmpty else { fail("Podaj aplikacje do odinstalowania.") }
            return await runRaw(Scripts.uninstallApps(a, studentUser: settings.studentUser, dryRun: dry, packageFiles: pkg),
                                spec, render: true)
        case "logout": script = Scripts.logoutUser(force: force, wait: option("--wait", 30))
        case "message": script = Scripts.message(title: arg(0), text: arg(1), asDialog: !flag("--notify"))
        case "power":
            guard let action = PowerAction(rawValue: arg(0)) else { fail("Nieznana akcja: \(arg(0))") }
            script = Scripts.power(action)
        case "prepare-shared": script = Scripts.prepareSharedFolder(arg(0), owner: arg(1))
        case "install-url":
            // No checks on this side: the remote script must refuse http:// by itself.
            script = Scripts.installFromURL(arg(0), allowUnsigned: flag("--allow-unsigned"))
        case "remove-collected":
            // _builder remove-collected HOST SRC MTIME:SIZE:REL… (MTIME "L" = link) [--root]
            let files = a.dropFirst().map { spec -> CollectedFile in
                let parts = spec.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 3 else { fail("Oczekiwano MTIME:SIZE:ŚCIEŻKA, podano „\(spec)”.") }
                return CollectedFile(path: parts[2], modified: Int(parts[0]) ?? 0, size: Int64(parts[1]) ?? 0,
                                     isLink: parts[0] == "L")
            }
            script = Scripts.removeCollected(in: arg(0), files: files, folders: [], asRoot: root)
        case "install-updates":
            script = Scripts.installUpdates(restart: flag("--restart"), recommendedOnly: flag("--recommended"),
                                            downloadOnly: flag("--download"), allowMajorUpgrade: flag("--major"))
        case "mas-upgrade": script = Scripts.masUpgrade()
        case "brew": script = Scripts.brew(arg(0))
        case "unity-install": script = Scripts.unityInstallEditor(version: arg(0), modules: Array(a.dropFirst()))
        case "unity-modules": script = Scripts.unityInstallModules(version: arg(0), modules: Array(a.dropFirst()))
        case "android-sdk": script = Scripts.androidSDK(unityVersion: arg(0), apiLevels: Array(a.dropFirst()))
        // App updates through Homebrew casks (Scripts+CaskUpdates.swift), with short limits for the tests (seconds).
        case "cask-status": script = Scripts.caskStatus([.androidStudio], updateSeconds: option("--update-timeout", 90))
        case "brew-formula": script = Scripts.brewFormulaUpgrade()
        // _builder long unity|modules|sdk|brew|formulae|url HOST-args… – a long installation with short limits (seconds).
        case "long":
            var l = LongInstallLimits(stallSeconds: option("--stall", 600), maxSeconds: option("--max", 3600),
                                      heartbeatSeconds: option("--heartbeat", 1))
            l.graceSeconds = option("--grace", l.graceSeconds)
            l.maxLogBytes = option("--log", l.maxLogBytes)
            let unsigned = flag("--allow-unsigned")
            let rest = Array(a.dropFirst(2))
            let install: LongInstall
            switch arg(0) {
            case "unity": install = .unityEditor(version: arg(1), modules: rest)
            case "modules": install = .unityModules(version: arg(1), modules: rest)
            case "sdk": install = .androidSDK(unityVersion: arg(1), apiLevels: rest)
            case "formulae": install = .brewFormulaUpgrade()
            case "url": install = .url(arg(1), allowUnsigned: unsigned)
            default:
                guard let brew = LongInstall.brew(arg(1)) else { fail("To nie jest instalacja: brew \(arg(1))") }
                install = brew
            }
            return await runInstalls(legacyCLI.targets(spec), jobs: 1, prefix: false, settings: settings, ssh: sshSettings,
                                     keepCode: true, limits: l, install).max() ?? 0
        case "lms-receive":
            // _builder lms-receive HOST FOLDER MANIFEST-FILE BYTES TAR – what lms send does on the receiving Mac.
            let files = ((try? String(contentsOfFile: arg(1), encoding: .utf8)) ?? "").trimmingCharacters(in: .newlines)
            script = Scripts.lmStudioModelReceive(folder: arg(0), manifest: files, bytes: Int64(arg(2)) ?? 0, studentUser: settings.studentUser)
            guard let h = legacyCLI.targets(spec).first else { fail("Podaj komputer.") }
            return rawCode(await SSH.run(script, on: h, password: Keychain.password(for: h), settings: sshSettings,
                                         stdinFile: URL(fileURLWithPath: arg(3)), onOutput: Console.printer))
        case "upload-space": script = Scripts.uploadSpace(bytes: Int64(arg(0)) ?? 0)
        case "cask-inventory": script = Scripts.caskInventory(updateSeconds: option("--update-timeout", 90))
        case "cask-upgrade":
            var l = CaskUpgradeLimits()
            l.stallSeconds = option("--stall", l.stallSeconds)
            l.heartbeatSeconds = option("--heartbeat", l.heartbeatSeconds)
            l.maxSeconds = option("--max", l.maxSeconds)
            l.installGraceSeconds = option("--grace", l.installGraceSeconds)
            l.updateSeconds = option("--update-timeout", l.updateSeconds)
            l.quitWaitSeconds = option("--quit-wait", l.quitWaitSeconds)
            l.termWaitSeconds = option("--term-wait", l.termWaitSeconds)
            l.minFreeGB = option("--min-free", l.minFreeGB)
            // --quit-running closes the app only for the accounts of --quit-users A,B (przegląd LAB-22).
            var users: [String] = []
            if let i = a.firstIndex(of: "--quit-users"), i + 1 < a.count {
                users = a[i + 1].split(separator: ",").map(String.init)
                a.removeSubrange(i...(i + 1))
            }
            // --program TOKEN NAME.app: any other program, as the check of the Mac describes it.
            var app = CaskApp.androidStudio
            if let i = a.firstIndex(of: "--program"), i + 2 < a.count {
                app = CaskApp(token: a[i + 1], appName: a[i + 2], title: (a[i + 2] as NSString).deletingPathExtension)
                a.removeSubrange(i...(i + 2))
            }
            script = Scripts.caskUpgrade(app, running: flag("--quit-running") ? .quit(users: users) : .skip,
                                         adoptManual: flag("--adopt"), limits: l)
        case "screen-sharing": script = Scripts.enableScreenSharing()
        // CMCR Screen Agent (docs/screen-agent.md): the scripts behind `cmcrctl screen-agent` with their own exit codes.
        case "screen-agent-status": script = Scripts.screenAgentStatus()
        case "screen-agent-permission": script = Scripts.requestScreenAgentPermission()
        case "screen-agent-remove": script = Scripts.removeScreenAgent()
        case "push":
            // _builder push HOST DEST OWNER MODE file…
            let dest = arg(0), owner = arg(1), mode = arg(2)
            let urls = a.dropFirst(3).map { URL(fileURLWithPath: expandTilde($0)).standardizedFileURL }
            guard !urls.isEmpty else { fail("Podaj pliki do wysłania.") }
            let payload: URL
            switch await Payload.make(urls) {
            case .failure(let e): fail(e.localizedDescription)
            case .success(let url): payload = url
            }
            defer { try? FileManager.default.removeItem(at: payload) }
            var status: Int32 = 0
            for h in legacyCLI.targets(spec) {
                let r = await Operations.push(payload: payload, to: h, destination: dest, owner: owner, mode: mode,
                                              asRoot: root, password: Keychain.password(for: h),
                                              settings: sshSettings, onOutput: Console.printer)
                status = max(status, rawCode(r))
            }
            return status
        default:
            fail("Nieznany generator: \(name)")
        }
        return await runRaw(script, spec)
    }
}
