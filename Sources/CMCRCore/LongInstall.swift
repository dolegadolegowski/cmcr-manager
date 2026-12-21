import CryptoKit
import Foundation

/// A long installation on an iMac – Unity, Homebrew, an installer from an address – that runs there on its own and is
/// followed over as many sessions as it takes (Scripts+LongInstall.swift, `Operations.longInstall`).
public struct LongInstall: Sendable {
    /// One of a kind runs on an iMac at a time: the same work asked for again is joined, a different one is busy.
    public enum Kind: String, Sendable, CaseIterable { case unity, brew, url }

    public var kind: Kind
    /// What it installs, for the messages („Unity 6000.6.8f1”).
    public var title: String
    /// What makes two requests the same work. Only its checksum goes to the iMac: an address may carry a token.
    var identity: [String]
    /// The work itself, as the builder of `Scripts` makes it; it says what it is doing through `cmcr_phase`.
    public var work: RemoteScript
    public var limits: LongInstallLimits

    var key: String {
        SHA256.hash(data: Data(([kind.rawValue] + identity).joined(separator: "\0").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public static func unityEditor(version: String, modules: [String], changeset: String = "",
                                   diskNeed: UnityDiskNeed? = nil) -> LongInstall {
        LongInstall(kind: .unity, title: unityTitle(version, modules), identity: ["editor", version] + modules.sorted(),
                    work: Scripts.unityInstallEditor(version: version, modules: modules, changeset: changeset, diskNeed: diskNeed),
                    limits: .unity)
    }

    public static func unityModules(version: String, modules: [String], diskNeed: UnityDiskNeed? = nil) -> LongInstall {
        LongInstall(kind: .unity, title: "moduły do " + unityTitle(version, modules), identity: ["modules", version] + modules.sorted(),
                    work: Scripts.unityInstallModules(version: version, modules: modules, diskNeed: diskNeed), limits: .unity)
    }

    /// In the same kind as Unity: it writes into the editor's folder.
    public static func androidSDK(unityVersion: String, apiLevels: [String]) -> LongInstall {
        LongInstall(kind: .unity, title: "Android SDK \(apiLevels.joined(separator: ", ")) (Unity \(unityVersion))",
                    identity: ["sdk", unityVersion] + apiLevels.sorted(),
                    work: Scripts.androidSDK(unityVersion: unityVersion, apiLevels: apiLevels), limits: .unity)
    }

    /// nil when `arguments` (shell text after `brew`) do not install anything: such a command runs in its session.
    public static func brew(_ arguments: String) -> LongInstall? {
        let words = arguments.split(whereSeparator: \.isWhitespace)
        guard let verb = words.first, ["install", "reinstall", "upgrade"].contains(verb) else { return nil }
        let text = words.joined(separator: " ")
        return LongInstall(kind: .brew, title: "brew " + text.replacingOccurrences(of: "'", with: ""), identity: [text],
                           work: Scripts.brew(arguments), limits: .brew)
    }

    public static func brewFormulaUpgrade() -> LongInstall {
        LongInstall(kind: .brew, title: "brew upgrade --formula", identity: ["formulae"], work: Scripts.brewFormulaUpgrade(),
                    limits: .brew)
    }

    public static func url(_ url: String, sha256: String? = nil, allowUnsigned: Bool = false) -> LongInstall {
        // Without the query, which may hold a token.
        let name = url.split(whereSeparator: { "?#".contains($0) }).first.map { ($0 as NSString).lastPathComponent } ?? ""
        return LongInstall(kind: .url, title: name.isEmpty ? "instalator z internetu" : name,
                           identity: [url, sha256 ?? "", allowUnsigned ? "unsigned" : ""],
                           work: Scripts.installFromURL(url, sha256: sha256, allowUnsigned: allowUnsigned), limits: .url)
    }

    private static func unityTitle(_ version: String, _ modules: [String]) -> String {
        "Unity \(version)" + (modules.isEmpty ? "" : " (\(modules.joined(separator: ", ")))")
    }
}

/// The limits of a long installation; the runner on the iMac enforces them. Time the iMac slept does not count.
public struct LongInstallLimits: Sendable, Equatable {
    /// Neither output nor growth of what is downloaded for this long while downloading: stopped.
    public var stallSeconds: Int
    /// The whole installation. Unpacking and installing are never cut: they get `graceSeconds` more, then the job ends
    /// with a message and the work goes on.
    public var maxSeconds: Int
    public var graceSeconds = 3600
    /// One progress line, and one look for signs of life, this often.
    public var heartbeatSeconds: Int
    /// The log on the iMac is started anew past this size.
    public var maxLogBytes = 4 << 20

    public init(stallSeconds: Int, maxSeconds: Int, heartbeatSeconds: Int) {
        self.stallSeconds = stallSeconds
        self.maxSeconds = maxSeconds
        self.heartbeatSeconds = heartbeatSeconds
    }

    /// Unity Hub can be silent for long, and measuring the editor's folder (over 100 000 files) takes seconds.
    public static let unity = LongInstallLimits(stallSeconds: 20 * 60, maxSeconds: 5 * 3600, heartbeatSeconds: 60)
    public static let brew = LongInstallLimits(stallSeconds: 10 * 60, maxSeconds: 2 * 3600, heartbeatSeconds: 20)
    public static let url = LongInstallLimits(stallSeconds: 5 * 60, maxSeconds: 3 * 3600, heartbeatSeconds: 20)
}

extension ScriptCode {
    /// A different long installation of the same kind is running on the Mac.
    public static let installBusy: Int32 = 14
    /// A long installation ended without a result (the Mac restarted, its processes were killed): nobody knows how.
    public static let installLost: Int32 = 15
}

/// At most three iMacs download at once in the whole app (Unity, Homebrew programs, addresses), also when they belong to
/// different batches.
public enum DownloadSlots {
    static let gate = HostGate(limit: CaskUpdateParallel.maximum)

    /// Runs `body` in one of the slots; while it waits, `waiting` is told so once. A cancelled `handle` stops the waiting.
    public static func run(handle: ProcessHandle?, waiting: (@Sendable () -> Void)? = nil,
                           _ body: () async -> CommandResult) async -> CommandResult {
        await run(gate, handle: handle, waiting: waiting, body)
    }

    static func run(_ gate: HostGate, handle: ProcessHandle?, waiting: (@Sendable () -> Void)?,
                    _ body: () async -> CommandResult) async -> CommandResult {
        if gate.sessions("download") >= gate.limit { waiting?() }
        guard await gate.acquire("download", handle: handle) else { return .cancelledResult }
        defer { gate.release("download") }
        return await body()
    }

    public static let waitingNote = "… Czekam na swoją kolej – naraz pobierają najwyżej \(Polish.computers(CaskUpdateParallel.maximum)).\n"
}
