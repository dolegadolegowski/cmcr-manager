import Foundation

/// One step of the "Rozpocznij zajęcia" / "Zakończ zajęcia" routines.
public enum LessonStepKind: String, Codable, CaseIterable, Sendable {
    case wake, materials, openApps, greet
    case prepareDesktop
    case warn, collect, quitApps, cleanShared, cleanDownloads, logout, sleep, shutdown

    public var title: String {
        switch self {
        case .wake: return "Obudź komputery"
        case .materials: return "Wyślij materiały"
        case .openApps: return "Uruchom aplikacje"
        case .prepareDesktop: return "Przygotuj Biurko"
        case .greet: return "Wyślij powitanie"
        case .warn: return "Uprzedź uczniów"
        case .collect: return "Zbierz prace"
        case .quitApps: return "Zamknij aplikacje"
        case .cleanShared: return "Wyczyść folder ucznia"
        case .cleanDownloads: return "Wyczyść Pobrane rzeczy"
        case .logout: return "Wyloguj"
        case .sleep: return "Uśpij"
        case .shutdown: return "Wyłącz"
        }
    }

    /// The symbol of the same action elsewhere in the app – Aplikacje › „Uruchom”, Zasilanie › „Wyślij wiadomość”,
    /// Pliki › „Wyczyść folder…”… (AUDIT UI-08, UI-33).
    public var icon: String {
        switch self {
        case .wake: return "sunrise"
        case .materials: return "paperplane"
        case .openApps: return "play.fill"
        case .prepareDesktop: return "menubar.dock.rectangle"
        case .greet: return "text.bubble"
        case .warn: return "exclamationmark.bubble"
        case .collect: return "tray.and.arrow.down"
        case .quitApps: return "xmark.circle"
        case .cleanShared: return "trash"
        case .cleanDownloads: return "trash"
        case .logout: return "rectangle.portrait.and.arrow.right"
        case .sleep: return "powersleep"
        case .shutdown: return "power"
        }
    }
}

public enum StepState: Equatable, Sendable {
    case pending, running
    case done(String)
    case skipped(String)
    case failed(String)

    public var isFinished: Bool {
        switch self {
        case .pending, .running: return false
        default: return true
        }
    }

    public var detail: String {
        switch self {
        case .pending: return "oczekuje"
        case .running: return "w toku…"
        case .done(let s), .skipped(let s), .failed(let s): return s
        }
    }
}

/// Everything a routine needs, prepared once for all Macs.
public struct LessonPlan: Sendable {
    public enum Kind: String, Sendable {
        case prepare, start, end
        public var title: String {
            switch self {
            case .prepare: return "Przygotowanie do zajęć"
            case .start: return "Rozpoczęcie zajęć"
            case .end: return "Zakończenie zajęć"
            }
        }
    }

    public var kind: Kind
    public var steps: [LessonStepKind]
    public var start: LessonStartConfig
    public var end: LessonEndConfig
    public var settings: AppSettings
    /// Base folder of this collection run, e.g. `~/Public/cmcr/zebrane/2026-10-05_14-30 3A`.
    public var collectFolder: URL?
    /// How the students' folders travel: compression (set from the Files preferences by the caller) and the
    /// lesson's „Zbieraj tylko pliki projektów”.
    public var collectOptions = CollectOptions()
    /// When the lesson was started (or ended, for `end`): the date in the names of materials put beside a student's
    /// file. Kept in the plan, so „Powtórz na nieudanych” uses the same names.
    public var startedAt = Date()
    /// What `.prepareDesktop` puts on the Desktops.
    public var template: LessonTemplate?

    public static func start(_ c: LessonStartConfig, settings: AppSettings, date: Date = Date()) -> LessonPlan {
        var steps: [LessonStepKind] = []
        if c.wake { steps.append(.wake) }
        if c.sendMaterials { steps.append(.materials) }
        if c.openApps && !c.appList.isEmpty { steps.append(.openApps) }
        if c.greet && !c.greetingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { steps.append(.greet) }
        return LessonPlan(kind: .start, steps: steps, start: c, end: LessonEndConfig(), settings: settings, collectFolder: nil,
                          startedAt: date)
    }

    /// `collectBase`: the folder for collected work chosen in Pliki (`FilesPreferences.collectBase`); nil means
    /// `<local folder>/zebrane`, which is also what an unchanged setting gives.
    public static func end(_ c: LessonEndConfig, settings: AppSettings, collectBase: String? = nil,
                           date: Date = Date()) -> LessonPlan {
        var steps: [LessonStepKind] = []
        if c.warn { steps.append(.warn) }
        // Apps are closed before collecting, so a graceful quit (autosave) lands in the collected copy.
        if c.quitApps && (c.quitAllApps || !c.appList.isEmpty) { steps.append(.quitApps) }
        if c.collect { steps.append(.collect) }
        // The student's cmcr folder is only ever emptied after its contents were collected.
        if c.cleanShared && c.collect { steps.append(.cleanShared) }
        if c.cleanDownloads { steps.append(.cleanDownloads) }
        if c.logout { steps.append(.logout) }
        switch c.power {
        case .sleep: steps.append(.sleep)
        case .shutdown: steps.append(.shutdown)
        case .none: break
        }
        let base = collectBase ?? FilesPreferences().collectBase(settings)
        let folder = c.collect ? collectFolder(in: base, label: c.collectLabel, date: date) : nil
        return LessonPlan(kind: .end, steps: steps, start: LessonStartConfig(), end: c, settings: settings, collectFolder: folder,
                          collectOptions: CollectOptions(projectFilesOnly: c.collectProjectFilesOnly), startedAt: date)
    }

    /// `<folder for collected work>/<yyyy-MM-dd_HH-mm>[ <label>]` – a new folder per lesson, so earlier work is
    /// never merged or overwritten and nothing lands in the cmcr-push source folders.
    public static func collectFolder(in base: String, label: String, date: Date) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm"
        var name = f.string(from: date)
        let clean = label.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { name += " " + clean }
        return URL(fileURLWithPath: expandTilde(base), isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    /// What the materials do with files the student already has.
    public var materialsExisting: ExistingFiles { start.replaceMaterials ? .replace : .keeping(startedAt) }

    /// Whether the materials overwrite the students' files, so the start of the lesson has to be confirmed.
    public var replacesStudentFiles: Bool { steps.contains(.materials) && start.replaceMaterials }

    /// Remote folder that receives the lesson materials.
    public var materialsDestination: String {
        switch start.destination {
        case .sharedFolder: return settings.studentFolder
        case .studentDesktop: return desktop
        }
    }
}

/// Executes a lesson routine on one Mac, step by step.
public enum LessonRunner {
    public typealias StepUpdate = @Sendable (Int, StepState) -> Void
    /// Progress of a long step (collecting, cleaning): the step's index and its progress, nil once it is over.
    public typealias ProgressUpdate = @Sendable (Int, CollectProgress?) -> Void

    public struct Host: Sendable {
        public var machine: Machine
        public var password: String?
        /// Wake-on-LAN candidates (Ethernet MAC first).
        public var macs: [String]
        public var extraBroadcasts: [String]

        public init(machine: Machine, password: String?, macs: [String], extraBroadcasts: [String] = []) {
            self.machine = machine
            self.password = password
            self.macs = macs
            self.extraBroadcasts = extraBroadcasts
        }
    }

    /// Runs `plan.steps[range]` (all by default). `materials` is the payload archive made from the materials
    /// folder (see `Payload.make`); `nil` skips the materials step (an empty folder), unless `materialsProblem`
    /// says why there is no archive (missing or unreadable folder, packing failed) – then the step fails, so the
    /// lesson does not end as „Gotowe” while the students got nothing (AUDIT ZAJ-03). With a `limiter`, every step
    /// except waking runs inside one of its slots, so Macs that are still waking up do not hold back the others.
    /// `onTransfer` follows the upload of the materials (bytes, speed, time left). `memory` keeps what was not
    /// collected and which materials were sent; `onCollected` hears what was collected, `onSource` each
    /// collected folder – also when the other one failed or was interrupted.
    public static func run(_ plan: LessonPlan, on host: Host, ssh: SSHSettings, materials: URL?,
                           materialsProblem: String? = nil, memory: LessonMemory? = nil,
                           range: Range<Int>? = nil, limiter: ConcurrencyLimiter? = nil, handle: ProcessHandle? = nil,
                           onOutput: Operations.Output? = nil, onProgress: ProgressUpdate? = nil,
                           onStep: StepUpdate? = nil, onTransfer: TransferHandler? = nil,
                           onCollected: (@Sendable (CollectedWork) -> Void)? = nil,
                           onSource: (@Sendable (LessonSource) -> Void)? = nil) async -> CommandResult {
        let indices = range ?? 0..<plan.steps.count
        let context = StepContext()
        context.memory = memory
        var failures: [String] = []
        var collected = false
        var collectFailed = false
        var unreachable = false
        var holdsSlot = false
        func say(_ s: String) { onOutput?(.stdout, Data((s + "\n").utf8)) }

        for i in indices {
            let step = plan.steps[i]
            if step != .wake, let limiter, !holdsSlot, !unreachable, handle?.isCancelled != true {
                if await !limiter.tryAcquire() {
                    say("Czekam na swoją kolej (najwyżej \(Polish.computers(limiter.limit)) naraz)…")
                    await limiter.acquire()
                }
                holdsSlot = true
            }
            if handle?.isCancelled == true {
                onStep?(i, .skipped("anulowano"))
                continue
            }
            if unreachable {
                onStep?(i, .skipped("komputer niedostępny"))
                continue
            }
            if step == .cleanShared && !collected {
                let why = collectFailed ? "zbieranie prac się nie udało" : "prace nie były zbierane"
                onStep?(i, .skipped("nie zebrano prac – folder pozostawiono"))
                say("▸ \(step.title): pominięto, bo \(why) (pliki uczniów pozostają na miejscu).")
                continue
            }
            if step == .cleanDownloads && collectFailed {
                onStep?(i, .skipped("nie zebrano prac – folder pozostawiono"))
                say("▸ \(step.title): pominięto, bo zbieranie prac się nie udało (pliki uczniów pozostają na miejscu).")
                continue
            }
            // The work is only on this Mac: it stays on and logged in, so that it can be collected again.
            if collectFailed && [.logout, .sleep, .shutdown].contains(step) {
                onStep?(i, .skipped("nie zebrano prac – komputer zostawiono włączony"))
                say("▸ \(step.title): pominięto, bo zbieranie prac się nie udało (komputer zostaje włączony).")
                continue
            }
            onStep?(i, .running)
            say("▸ [\(i + 1)/\(plan.steps.count)] \(step.title)")
            let progress: CollectProgressHandler? = onProgress.map { report in { @Sendable (p: CollectProgress) in report(i, p) } }
            let state = await perform(step, plan: plan, host: host, ssh: ssh, materials: materials,
                                      materialsProblem: materialsProblem, context: context,
                                      handle: handle, onOutput: onOutput, onProgress: progress, onTransfer: onTransfer)
            if step == .collect || step == .cleanShared { onProgress?(i, nil) }
            onStep?(i, state)
            if step == .collect {
                for source in context.sources {
                    onSource?(source)
                    // Work from before the last preparation is not on the Desktop any more.
                    let since = source.isDesktop ? memory?.prepared.load().last { $0.machineID == host.machine.id }?.date : nil
                    let earlier = memory?.outstanding.collected(host.machine.id, source: source.path, since: since ?? .distantPast) ?? []
                    if source.isDesktop, let problem = memory?.prepared.collected(host.machine.id) { say("⚠︎ \(problem)") }
                    let others = earlier.filter { $0.folder != plan.collectFolder?.path }
                    if !others.isEmpty {
                        say("Z listy niezebranych prac zdjęto: \(OutstandingWork.list(others)) – ten sam folder ucznia właśnie zebrano.")
                    }
                }
            }
            switch state {
            case .failed(let why):
                failures.append("\(step.title): \(why)")
                say("✘ \(why)")
                if step == .wake { unreachable = true }
                if step == .collect {
                    collectFailed = true
                    if handle?.isCancelled != true,
                       let problem = memory?.outstanding.add([host.machine], plan: plan, reason: why,
                                                             sources: context.missed) { say("⚠︎ \(problem)") }
                }
            case .skipped(let why):
                say("– \(why)")
            case .done(let what):
                say("✔ \(what)")
                if step == .collect {
                    collected = true
                    if let work = context.work { onCollected?(work) }
                }
                if step == .materials, plan.start.destination == .sharedFolder {
                    memory?.materials.sent(to: host.machine.id, folder: expandTilde(plan.start.materialsFolder), date: plan.startedAt)
                }
            default:
                break
            }
        }
        if plan.kind == .start, !unreachable { memory?.prepared.lessonStarted(on: host.machine.id) }
        if holdsSlot { await limiter?.release() }
        if handle?.isCancelled == true { return CommandResult(exitCode: 130, cancelled: true) }
        if failures.isEmpty { return CommandResult(exitCode: 0, stdout: Data("Wszystkie kroki wykonane.\n".utf8)) }
        return CommandResult(exitCode: 1, stderr: Data((failures.joined(separator: "\n") + "\n").utf8))
    }

    /// Set from a transfer callback, read after it.
    final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// The output of a step's commands, to look for a remark in it.
    final class OutputLog: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }

    /// What one Mac's steps hand on to the later ones.
    final class StepContext: @unchecked Sendable {
        /// The local copy made by "Zbierz prace" (nil: nothing was collected).
        var collected: URL?
        /// What that copy holds, read once when it was made (the cleanup needs no second walk of the copy).
        var manifest: CollectManifest?
        /// The folders that were collected and the ones that were not.
        var sources: [LessonSource] = []
        var missed: [LessonSource] = []
        /// How much that is and whether any of it is the student's.
        var work: CollectedWork?
        var memory: LessonMemory?
    }

    static func perform(_ step: LessonStepKind, plan: LessonPlan, host: Host, ssh: SSHSettings, materials: URL?,
                        materialsProblem: String? = nil, context: StepContext = StepContext(),
                        handle: ProcessHandle?, onOutput: Operations.Output?,
                        onProgress: CollectProgressHandler? = nil, onTransfer: TransferHandler? = nil) async -> StepState {
        let m = host.machine
        let pw = host.password
        func remote(_ script: RemoteScript, timeout: TimeInterval? = nil) async -> CommandResult {
            await SSH.run(script, on: m, password: pw, settings: ssh, timeout: timeout, handle: handle, onOutput: onOutput)
        }
        func outcome(_ r: CommandResult, ok: String, noUser: String = "nikt nie jest zalogowany") -> StepState {
            if r.succeeded { return .done(ok) }
            if r.exitCode == ScriptCode.noConsoleUser { return .skipped(noUser) }
            return .failed(SSH.diagnose(r).1)
        }

        switch step {
        case .wake:
            return await wake(host, ssh: ssh, minutes: plan.start.wakeWaitMinutes, handle: handle, onOutput: onOutput)

        case .materials:
            if let materialsProblem { return .failed(materialsProblem) }
            guard let materials else { return .skipped("folder z materiałami jest pusty") }
            let dest = plan.materialsDestination
            let owner = plan.settings.studentUser
            let mode = plan.start.destination == .sharedFolder ? "777" : ""
            let r = await Operations.push(payload: materials, to: m, destination: dest, owner: owner, mode: mode,
                                          asRoot: true, existing: plan.materialsExisting, password: pw, settings: ssh,
                                          handle: handle, onOutput: onOutput, onProgress: onTransfer)
            guard r.succeeded else { return .failed(SSH.diagnose(r).1) }
            return .done("materiały w \(dest)" + (KeptMaterials(output: r.stdoutText).map { ": \($0.summary)" } ?? ""))

        case .prepareDesktop:
            if let materialsProblem { return .failed(materialsProblem) }
            guard let template = plan.template, let materials else { return .failed("brak plików szablonu") }
            let name = template.folderOnDesktop
            let uploaded = LockedFlag()
            let r = await Operations.push(payload: materials, to: m, destination: plan.desktop, owner: plan.settings.studentUser,
                                          mode: "", asRoot: true, existing: .setAside(folder: name, stamp: plan.setAsideStamp),
                                          password: pw, settings: ssh, handle: handle, onOutput: onOutput) { p in
                if p.isDone { uploaded.set() }
                onTransfer?(p)
            }
            let old = SetAsideResult(output: r.stdoutText)
            if let folder = old?.folder,
               let problem = context.memory?.outstanding.movedAside(m.id, desktop: plan.desktop, to: plan.desktop + "/" + folder) {
                onOutput?(.stderr, Data("⚠︎ \(problem)\n".utf8))
            }
            // Cut off while the script ran: nobody knows how much it moved, so work not collected may be in both places.
            if old == nil, uploaded.isSet, r.exitCode != 2 {
                context.memory?.outstanding.movedAside(
                    m.id, desktop: plan.desktop, to: "\(plan.desktop)/\(LessonTemplate.oldFolder)/\(plan.setAsideStamp)", perhaps: true)
            }
            // Also when it failed after the upload: the connection may have dropped with the folder already in place, and
            // the students work on that Desktop. One noted needlessly is only collected too.
            if r.succeeded || uploaded.isSet, let problem = context.memory?.prepared.prepared(PreparedDesktop(
                machineID: m.id, desktop: plan.desktop, name: name, folder: expandTilde(template.folder), date: plan.startedAt)) {
                onOutput?(.stderr, Data("⚠︎ \(problem)\n".utf8))
            }
            guard r.succeeded else { return .failed(SSH.diagnose(r).1) }
            var text = "na Biurku jest „\(name)”"
            if let old {
                if old.moved > 0 { text += ", do „\(LessonTemplate.oldFolder)” przeniesiono: \(old.moved)" }
                if old.left > 0 { text += ", nie dało się przenieść: \(old.left)" }
            }
            return .done(text)

        case .openApps:
            var opened: [String] = [], failed: [String] = []
            for app in plan.start.appList {
                let r = await remote(Scripts.launchApp(app), timeout: 60)
                if r.exitCode == ScriptCode.noConsoleUser { return .skipped("nikt nie jest zalogowany") }
                if r.succeeded { opened.append(app) } else { failed.append(app) }
            }
            if failed.isEmpty { return .done("uruchomiono: \(opened.joined(separator: ", "))") }
            return .failed("nie uruchomiono: \(failed.joined(separator: ", "))")

        case .greet:
            let r = await remote(Scripts.message(title: plan.start.greetingTitle, text: plan.start.greetingText,
                                                 asDialog: plan.start.greetingAsDialog), timeout: 60)
            return outcome(r, ok: "powitanie wyświetlone")

        case .warn:
            let r = await remote(Scripts.message(title: "Koniec zajęć", text: plan.end.warnText, asDialog: true), timeout: 60)
            return outcome(r, ok: "ostrzeżenie wyświetlone")

        case .collect:
            guard let base = plan.collectFolder else { return .skipped("brak folderu docelowego") }
            var problems: [String] = [], parts: [CollectedWork] = [], anything = false
            let sources = plan.collectSources(on: m.id, prepared: context.memory?.prepared.load() ?? [])
            let log = OutputLog()
            for source in sources {
                // As „Zbierz prace” in Pliki: a new folder per Mac (never merged into an earlier copy), and the list of
                // collected files for the cleanup below.
                let c = await Operations.collectDetailed(source: source.path, from: m, into: base,
                                                         name: source.copyName(m.name), asRoot: true, cleanAfter: false,
                                                         options: source.options(plan.collectOptions), retry: .lesson,
                                                         password: pw, settings: ssh, handle: handle,
                                                         onOutput: { log.add($1); onOutput?($0, $1) },
                                                         onProgress: onProgress)
                guard c.result.succeeded else {
                    context.missed.append(source)
                    problems.append((source.isDesktop ? "Biurko: " : "") + c.problem)
                    if handle?.isCancelled == true { break }
                    continue
                }
                context.sources.append(source)
                anything = anything || c.folder != nil
                if source.isDesktop {
                    parts.append(CollectedWork.examine(c.folder, manifest: c.manifest, materials: source.materials?.folder,
                                                       under: source.materials?.name))
                } else {
                    context.collected = c.folder
                    context.manifest = c.manifest
                    parts.append(CollectedWork.examine(c.folder, manifest: c.manifest,
                                                       materials: context.memory?.materials.folder(for: m.id)))
                }
            }
            guard problems.isEmpty else { return .failed(problems.joined(separator: "; ")) }
            let work = CollectedWork.together(parts)
            context.work = work
            let aside = log.text.contains(Scripts.changedAsidePrefix)
                ? " – uwaga: uczeń zapisywał też w „\(LessonTemplate.oldFolder)” na Biurku, tych plików nie zebrano (nazwy w wyjściu zadania)" : ""
            guard anything else { return .done("folder ucznia był pusty" + aside) }
            var text = "zebrano \(Polish.files(work.files)) (\(CollectProgress.size(work.bytes)))"
            if work.verdict == .empty { text += " – folder ucznia jest pusty" }
            if work.verdict == .onlyMaterials { text += " – tylko niezmienione materiały nauczyciela, bez pracy ucznia" }
            return .done(text + aside)

        case .quitApps:
            if plan.end.quitAllApps {
                let r = await remote(Scripts.quitAllApps(), timeout: 60)
                let open = r.stdoutText.contains(Scripts.stillRunningMarker)
                return outcome(r, ok: open ? "zamykanie wysłane, ale część aplikacji nadal działa" : "aplikacje zamknięte")
            }
            var failed: [String] = []
            var nobody = 0
            for app in plan.end.appList {
                let r = await remote(Scripts.quitApp(app, force: false, wait: Scripts.quitWait), timeout: 60)
                // Nobody at the screen: nothing to quit – a skipped step, not „zamknięto” (AUDIT DOD-08).
                if r.stdoutText.contains("CMCR:NOUSER") { nobody += 1; continue }
                if !r.succeeded { failed.append(app) }
            }
            if !plan.end.appList.isEmpty && nobody == plan.end.appList.count { return .skipped("nikt nie jest zalogowany") }
            return failed.isEmpty ? .done("zamknięto: \(plan.end.appList.joined(separator: ", "))")
                : .failed("nie zamknięto: \(failed.joined(separator: ", "))")

        case .cleanShared:
            // Only the collected files that are unchanged since: work saved after the folder was packed (a quit app's
            // "Save", the student still at the Mac) is not deleted without a copy.
            let path = plan.settings.studentFolder
            guard let folder = context.collected else { return .done("nic do usunięcia – folder ucznia był pusty") }
            let manifest = context.manifest ?? Operations.collectManifest(folder)
            let r = await Operations.removeCollected(from: path, manifest: manifest, on: m, password: pw, settings: ssh,
                                                     handle: handle, onOutput: onOutput, onProgress: onProgress)
            return r.succeeded ? .done("usunięto zebrane pliki z \(path)") : .failed(SSH.diagnose(r).1)

        case .cleanDownloads:
            let path = plan.settings.resolve("/Users/{student}/Downloads")
            return outcome(await remote(Scripts.cleanFolder(path), timeout: 120), ok: "wyczyszczono \(path)")

        case .logout:
            let r = await remote(Scripts.logoutUser(), timeout: 60)
            if r.succeeded, r.stdoutText.contains("CMCR:NOUSER") { return .skipped("nikt nie był zalogowany") }
            return outcome(r, ok: "użytkownik wylogowany")

        case .sleep:
            return outcome(await remote(Scripts.power(.sleep), timeout: 60), ok: "usypianie")

        case .shutdown:
            let r = await remote(Scripts.power(.shutdown), timeout: 60)
            if let refusal = Scripts.installRefusal(r) { return .failed(refusal) }
            return outcome(r, ok: "wyłączanie")
        }
    }

    /// Waits until the Mac answers over SSH, sending Wake-on-LAN packets while it does not.
    public static func wake(_ host: Host, ssh: SSHSettings, minutes: Int, handle: ProcessHandle?,
                            onOutput: Operations.Output?) async -> StepState {
        let m = host.machine
        let probeTimeout = TimeInterval(ssh.connectTimeout + 15)
        func online() async -> Bool {
            let r = await SSH.run(Scripts.ping(), on: m, password: host.password, settings: ssh, timeout: probeTimeout,
                                  handle: handle)
            // A refused host key still means the Mac answered, so it is awake; the next steps explain the key.
            return r.succeeded || (!r.started && HostTrust.refusal(r) != nil)
        }
        if await online() { return .done("komputer jest włączony") }
        let macs = host.macs.filter { WakeOnLAN.parseMAC($0) != nil }
        guard !macs.isEmpty else {
            return .failed("nie odpowiada, a brak adresu MAC do Wake-on-LAN")
        }
        let started = Date()
        let deadline = started.addingTimeInterval(TimeInterval(max(1, minutes) * 60))
        var lastSent = Date.distantPast
        while Date() < deadline {
            if handle?.isCancelled == true { return .skipped("anulowano") }
            if Date().timeIntervalSince(lastSent) >= 30 {
                for mac in macs { _ = try? WakeOnLAN.wake(mac: mac, extraBroadcasts: host.extraBroadcasts) }
                onOutput?(.stdout, Data("Wysłano Wake-on-LAN (\(macs.joined(separator: ", "))), czekam na odpowiedź…\n".utf8))
                lastSent = Date()
            }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if await online() {
                return .done("obudzony po \(Int(Date().timeIntervalSince(started))) s")
            }
        }
        return .failed("nie obudził się w ciągu \(max(1, minutes)) min (wyłączony? Wake-on-LAN działa tylko z uśpienia)")
    }
}

/// Counting semaphore for async code: at most `limit` holders at a time, the others wait in FIFO order.
public actor ConcurrencyLimiter {
    public nonisolated let limit: Int
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(limit: Int) { self.limit = max(1, limit) }

    /// Takes a free slot without waiting; false when all slots are taken.
    public func tryAcquire() -> Bool {
        guard active < limit else { return false }
        active += 1
        return true
    }

    public func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Hands the slot to the next waiter (which then counts as active) or frees it.
    public func release() {
        if waiting.isEmpty {
            active = max(0, active - 1)
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// Polish plural forms (1 plik, 2 pliki, 5 plików).
public enum Plural {
    public static func form(_ n: Int, one: String, few: String, many: String) -> String {
        if n == 1 { return one }
        let r10 = n % 10, r100 = n % 100
        if (2...4).contains(r10) && !(12...14).contains(r100) { return few }
        return many
    }

    public static func files(_ n: Int) -> String { form(n, one: "plik", few: "pliki", many: "plików") }
    public static func computers(_ n: Int) -> String { form(n, one: "komputer", few: "komputery", many: "komputerów") }
    /// Locative: "na 1 komputerze", "na 5 komputerach".
    public static func computersLocative(_ n: Int) -> String { n == 1 ? "komputerze" : "komputerach" }
}


/// The lesson materials: the files and folders inside the chosen folder (the folder itself is not sent).
public enum LessonMaterials {
    public struct Problem: Error, Equatable, Sendable {
        public let message: String
    }

    /// The items to send, sorted like the Finder, without `.DS_Store`. Never the current directory: an empty or
    /// relative setting is an error, as is a missing or unreadable folder (e.g. Documents without the privacy
    /// permission) – the teacher has to know that the students got nothing.
    public static func items(in folder: String) -> Result<[URL], Problem> {
        let setting = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !setting.isEmpty else {
            return .failure(Problem(message: "Nie wybrano folderu z materiałami (Zajęcia › Początek lekcji)."))
        }
        let path = expandTilde(setting)
        guard path.hasPrefix("/") else {
            return .failure(Problem(message: "Folder z materiałami musi być podany pełną ścieżką: \(setting)"))
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return .failure(Problem(message: "Folder z materiałami nie istnieje: \(path)"))
        }
        guard isDirectory.boolValue else {
            return .failure(Problem(message: "Materiały muszą być w folderze, a to jest plik: \(path)"))
        }
        do {
            let items = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path, isDirectory: true),
                                                                     includingPropertiesForKeys: nil)
            return .success(items.filter { $0.lastPathComponent != ".DS_Store" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
        } catch {
            return .failure(Problem(message: "Nie można odczytać folderu z materiałami \(path): \(error.localizedDescription)"))
        }
    }
}
