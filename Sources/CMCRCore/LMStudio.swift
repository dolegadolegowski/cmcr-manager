import Foundation

// LM Studio (lokalne modele językowe) on the iMacs: what the teacher typed (a model key or a Hugging Face address),
// what one iMac has (the app, the `lms` CLI, the models, the loaded model, the local server, memory and disk), whether
// a model fits that iMac, and the short editable list of suggested models („Proponowane”).
//
// LM Studio keeps everything per macOS account (~/.lmstudio: the models, the CLI, the settings). CMCR uses the
// student account from the settings (`AppSettings.studentUser`) and LM Studio's default models folder of that account.
// The remote scripts are in LMStudioScripts.swift.

/// A model as `lms get` / `lms load` take it: an LM Studio key (`qwen/qwen3-4b`, `gemma-3-1b`), optionally with a
/// quantization (`qwen/qwen3-4b@q4_k_m`), or a Hugging Face repository (`https://huggingface.co/ORG/REPO`).
/// Checked before anything connects: the key goes into a remote command line.
public struct LMStudioModelRef: Equatable, Hashable, Sendable, Codable {
    /// What the remote `lms` receives.
    public let key: String

    /// `raw`: a key, `key@quant` or a Hugging Face address; `quantization` (optional) is appended as `@quant`.
    public init(_ raw: String, quantization: String = "") throws {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let quant = quantization.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LMStudioError.invalidModel(raw) }
        var key: String
        if let repo = Self.huggingFaceRepo(text) {
            key = "https://huggingface.co/" + repo
        } else {
            guard text.count <= 200, !text.hasPrefix("-"), Self.matches(text, Self.keyPattern),
                  !text.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                  !text.contains("..") else {
                throw LMStudioError.invalidModel(raw)
            }
            key = text
        }
        if !quant.isEmpty {
            guard Self.matches(quant, Self.quantPattern) else { throw LMStudioError.invalidQuantization(quant) }
            guard !key.contains("@") else { throw LMStudioError.invalidQuantization(quant) }
            key += "@" + quant
        }
        self.key = key
    }

    /// The key without the quantization.
    public var baseKey: String { key.split(separator: "@", maxSplits: 1).first.map(String.init) ?? key }
    public var quantization: String? { key.contains("@") ? String(key.split(separator: "@", maxSplits: 1)[1]) : nil }
    /// `ORG/REPO` of a Hugging Face address.
    public var huggingFaceRepo: String? { Self.huggingFaceRepo(baseKey) }

    static let keyPattern = #"^[A-Za-z0-9][A-Za-z0-9._-]*(/[A-Za-z0-9][A-Za-z0-9._-]*)*(@[A-Za-z0-9][A-Za-z0-9._-]{0,39})?$"#
    static let quantPattern = #"^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$"#
    static let part = #"[A-Za-z0-9][A-Za-z0-9._-]{0,95}"#

    /// `ORG/REPO` from https://huggingface.co/ORG/REPO[/…] (also hf.co, www.), nil for anything else.
    static func huggingFaceRepo(_ text: String) -> String? {
        let pattern = #"^https://(?:www\.)?(?:huggingface\.co|hf\.co)/("# + part + ")/(" + part + #")(?:[/?#].*)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let org = Range(m.range(at: 1), in: text), let repo = Range(m.range(at: 2), in: text) else { return nil }
        let o = String(text[org]), r = String(text[repo])
        guard !o.contains(".."), !r.contains("..") else { return nil }
        return o + "/" + r
    }

    static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
}

public enum LMStudioError: LocalizedError, Equatable {
    case invalidModel(String)
    case invalidQuantization(String)
    case invalidFolder(String)
    case invalidContext(String)
    case invalidGPU(String)
    case invalidPort(String)
    case invalidList(String)

    public var errorDescription: String? {
        switch self {
        case .invalidModel(let s):
            return "„\(s.trimmingCharacters(in: .whitespacesAndNewlines))” to nie model LM Studio. Podaj klucz (np. qwen/qwen3-4b, "
                + "z kwantyzacją: qwen/qwen3-4b@q4_k_m) albo adres repozytorium Hugging Face (https://huggingface.co/ORG/REPO)."
        case .invalidQuantization(let s):
            return "„\(s)” to nie nazwa kwantyzacji (np. q4_k_m, q8_0, 4bit)."
        case .invalidFolder(let s):
            return "„\(s)” to nie folder modelu LM Studio (WYDAWCA/MODEL, np. lmstudio-community/Qwen3-4B-GGUF)."
        case .invalidContext(let s):
            return "Długość kontekstu: oczekiwano liczby \(LMStudio.contextRange.lowerBound)–\(LMStudio.contextRange.upperBound), podano „\(s)”."
        case .invalidGPU(let s):
            return "Akceleracja GPU: max, off albo liczba 0–1 (np. 0.5), podano „\(s)”."
        case .invalidPort(let s):
            return "Port serwera: liczba \(LMStudio.portRange.lowerBound)–\(LMStudio.portRange.upperBound), podano „\(s)”."
        case .invalidList(let s):
            return s
        }
    }
}

/// How much of the model goes to the GPU (`lms load --gpu`).
public enum LMStudioGPU: Equatable, Sendable {
    case max, off
    case ratio(Double)

    public init(_ raw: String) throws {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch s {
        case "max": self = .max
        case "off": self = .off
        default:
            guard let v = Double(s.replacingOccurrences(of: ",", with: ".")), v >= 0, v <= 1 else {
                throw LMStudioError.invalidGPU(raw)
            }
            self = .ratio(v)
        }
    }

    public var argument: String {
        switch self {
        case .max: return "max"
        case .off: return "off"
        case .ratio(let v): return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), v)
        }
    }
}

public enum LMStudio {
    public static let contextRange = 512...262_144
    public static let portRange = 1024...65_535
    public static let defaultContext = 4096
    public static let defaultPort = 1234
    /// Downloads at the same time from the lab (each iMac downloads from the internet itself).
    public static let downloadParallel = 3

    public static func context(_ raw: String) throws -> Int {
        guard let n = Int(raw.trimmingCharacters(in: .whitespaces)), contextRange.contains(n) else {
            throw LMStudioError.invalidContext(raw)
        }
        return n
    }

    public static func port(_ raw: String) throws -> Int {
        guard let n = Int(raw.trimmingCharacters(in: .whitespaces)), portRange.contains(n) else {
            throw LMStudioError.invalidPort(raw)
        }
        return n
    }

    /// A model folder as `lms` stores it, relative to the models folder: `WYDAWCA/MODEL`.
    public static func folder(_ raw: String) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let parts = s.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts.allSatisfy({ LMStudioModelRef.matches($0, "^" + LMStudioModelRef.part + "$") && $0 != ".." }) else {
            throw LMStudioError.invalidFolder(raw)
        }
        return s
    }

    /// „4,9 GB” (decimal gigabytes, as LM Studio shows sizes).
    public static func gb(_ bytes: Int64) -> String {
        let v = Double(bytes) / 1_000_000_000
        return (v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v)).replacingOccurrences(of: ".", with: ",") + " GB"
    }

    /// „16 GB” – memory of a Mac (binary gigabytes, as macOS names it).
    public static func ram(_ bytes: Int64) -> String { "\(Int((Double(bytes) / 1_073_741_824).rounded())) GB" }
}

// MARK: - State of one iMac

/// A downloaded model (`lms ls --json`, or only its folder when `lms` could not be asked).
public struct LMStudioModel: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var key: String
    public var displayName: String
    /// Relative to the models folder (`lmstudio-community/Qwen3-4B-GGUF/Qwen3-4B-Q4_K_M.gguf`).
    public var path: String
    public var sizeBytes: Int64
    public var format: String
    public var params: String
    public var architecture: String
    public var type: String

    public var id: String { key }
    /// `WYDAWCA/MODEL`: the folder `Usuń model` removes.
    public var folder: String {
        let parts = path.split(separator: "/").prefix(2)
        return parts.count == 2 ? parts.joined(separator: "/") : key
    }

    public init(key: String, displayName: String = "", path: String = "", sizeBytes: Int64 = 0, format: String = "",
                params: String = "", architecture: String = "", type: String = "llm") {
        self.key = key
        self.displayName = displayName
        self.path = path
        self.sizeBytes = sizeBytes
        self.format = format
        self.params = params
        self.architecture = architecture
        self.type = type
    }
}

/// A model loaded into memory (`lms ps --json`).
public struct LMStudioLoaded: Codable, Equatable, Sendable {
    public var identifier: String
    public var key: String
    public var path: String
    public var contextLength: Int?
    public var sizeBytes: Int64

    public init(identifier: String, key: String, path: String = "", contextLength: Int? = nil, sizeBytes: Int64 = 0) {
        self.identifier = identifier
        self.key = key
        self.path = path
        self.contextLength = contextLength
        self.sizeBytes = sizeBytes
    }
}

/// LM Studio on one iMac, for the student account (Scripts.lmStudioStatus).
public struct LMStudioHostState: Codable, Equatable, Sendable {
    public var account = ""
    public var appInstalled = false
    public var appVersion = ""
    /// `~/.lmstudio/bin/lms` of the account exists (LM Studio was started there once, or „Przygotuj”).
    public var cli = false
    /// LM Studio's service (the app or the headless daemon) runs; nil when `lms` could not say.
    public var service: Bool?
    public var serverRunning: Bool?
    public var serverPort: Int?
    public var models: [LMStudioModel] = []
    public var loaded: [LMStudioLoaded] = []
    /// The models were read from the folder only (lms not asked): no keys, only folders and sizes.
    public var modelsFromFolder = false
    public var modelsDir = ""
    public var memBytes: Int64?
    public var appleSilicon: Bool?
    public var chip = ""
    public var wiredLimitMB: Int?
    public var diskTotalKB: Int64?
    public var diskFreeKB: Int64?
    public var warnings: [String] = []
    /// The account could not be used (no such account, no password for sudo…): the rest is incomplete.
    public var error: String?

    public init() {}

    public var modelsBytes: Int64 { models.reduce(0) { $0 + $1.sizeBytes } }

    /// The model is on this Mac: by its key, its folder or its Hugging Face repository. A request for one quantization
    /// is left to `lms get` (another quantization of the same model may be there).
    public func has(_ ref: LMStudioModelRef) -> Bool { model(for: ref) != nil }

    public func model(for ref: LMStudioModelRef) -> LMStudioModel? {
        guard ref.quantization == nil else { return nil }
        let wanted = (ref.huggingFaceRepo ?? ref.baseKey).lowercased()
        return models.first { $0.key.lowercased() == wanted || $0.folder.lowercased() == wanted }
    }

    /// One line for the table: „Apple M1 · 8 GB”.
    public var hardwareText: String {
        var parts: [String] = []
        if !chip.isEmpty { parts.append(chip) }
        if let memBytes { parts.append(LMStudio.ram(memBytes)) }
        if appleSilicon == false && chip.isEmpty { parts.append("Intel") }
        return parts.joined(separator: " · ")
    }

    public var serverText: String {
        switch serverRunning {
        case true?: return "działa" + (serverPort.map { " :\($0)" } ?? "")
        case false?: return "wyłączony"
        case nil: return "—"
        }
    }

    public var loadedText: String {
        guard !loaded.isEmpty else { return service == nil && !cli ? "—" : "żaden" }
        return loaded.map { l in l.identifier + (l.contextLength.map { " (kontekst \($0))" } ?? "") }.joined(separator: ", ")
    }
}

/// Reads the output of Scripts.lmStudioStatus: `key=value` lines and the JSON of `lms ls/ps/server status --json`
/// between marker lines. The JSON is read here, on the manager (stock macOS has no jq); what does not parse becomes a
/// warning, never a failure. Unknown fields are ignored – the JSON follows LM Studio's SDK and changes between versions.
public enum LMStudioParser {
    public static let begin = "--- cmcr lms "
    public static let end = "--- cmcr end ---"

    public static func parse(_ stdout: String) -> LMStudioHostState {
        var s = LMStudioHostState()
        var blocks: [String: String] = [:]
        var current: String?
        var buffer: [String] = []
        var folderModels: [LMStudioModel] = []
        for raw in stdout.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.hasPrefix(begin), line.hasSuffix(" ---"), line != end {
                if let current { blocks[current] = buffer.joined(separator: "\n") }
                current = String(line.dropFirst(begin.count).dropLast(4))
                buffer = []
                continue
            }
            if line == end {
                if let current { blocks[current] = buffer.joined(separator: "\n") }
                current = nil
                buffer = []
                continue
            }
            if current != nil { buffer.append(line); continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]), value = String(line[line.index(after: eq)...])
            switch key {
            case "account": s.account = value
            case "app": s.appInstalled = value == "yes"
            case "app_version": s.appVersion = value
            case "cli": s.cli = value == "yes"
            case "service": s.service = value == "running" ? true : value == "stopped" ? false : nil
            case "models_dir": s.modelsDir = value
            case "memb": s.memBytes = Int64(value)
            case "arm64": s.appleSilicon = value == "1" ? true : value == "0" ? false : nil
            case "chip": s.chip = value
            case "wired_mb": s.wiredLimitMB = Int(value).flatMap { $0 > 0 ? $0 : nil }
            case "disk":
                let p = value.split(separator: " ").compactMap { Int64($0) }
                if p.count == 2 { s.diskTotalKB = p[0]; s.diskFreeKB = p[1] }
            case "fsmodel":
                // "KB folder"
                let p = value.split(separator: " ", maxSplits: 1).map(String.init)
                if p.count == 2, let kb = Int64(p[0]) {
                    folderModels.append(LMStudioModel(key: p[1], displayName: p[1].components(separatedBy: "/").last ?? p[1],
                                                      path: p[1], sizeBytes: kb * 1024))
                }
            case "warn": s.warnings.append(value)
            case "error": s.error = value
            default: break
            }
        }
        if let current { blocks[current] = buffer.joined(separator: "\n") }

        if let text = blocks["ls"] {
            if let list = jsonArray(text) {
                s.models = list.map(model)
            } else {
                s.warnings.append("Nie udało się odczytać listy modeli z lms (lms ls --json) – pokazano foldery modeli.")
            }
        }
        if blocks["ls"] == nil || (s.models.isEmpty && jsonArray(blocks["ls"] ?? "") == nil) {
            s.models = folderModels
            s.modelsFromFolder = !folderModels.isEmpty
        }
        if let text = blocks["ps"] {
            if let list = jsonArray(text) {
                s.loaded = list.map(loaded)
            } else {
                s.warnings.append("Nie udało się odczytać załadowanych modeli (lms ps --json).")
            }
        }
        if let text = blocks["server"] {
            if let o = jsonObject(text) {
                s.serverRunning = o["running"] as? Bool
                s.serverPort = (o["port"] as? NSNumber)?.intValue
            } else {
                s.warnings.append("Nie udało się odczytać stanu serwera (lms server status --json).")
            }
        } else if s.service == false {
            s.serverRunning = false
        }
        return s
    }

    /// The reason a script gave for stopping (its last „✘ …” line on stderr), without the mark.
    public static func failure(_ stderr: String) -> String? {
        stderr.components(separatedBy: "\n").last { $0.hasPrefix("✘ ") }.map { String($0.dropFirst(2)) }
    }

    static func jsonValue(_ text: String) -> Any? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let data = t.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    static func jsonArray(_ text: String) -> [[String: Any]]? {
        guard let a = jsonValue(text) as? [Any] else { return nil }
        return a.compactMap { $0 as? [String: Any] }
    }

    static func jsonObject(_ text: String) -> [String: Any]? { jsonValue(text) as? [String: Any] }

    static func string(_ o: [String: Any], _ k: String) -> String { (o[k] as? String) ?? "" }
    static func int64(_ o: [String: Any], _ k: String) -> Int64 { (o[k] as? NSNumber)?.int64Value ?? 0 }

    static func model(_ o: [String: Any]) -> LMStudioModel {
        let path = string(o, "path")
        let key = string(o, "modelKey")
        return LMStudioModel(key: key.isEmpty ? path : key, displayName: string(o, "displayName"), path: path,
                             sizeBytes: int64(o, "sizeBytes"), format: string(o, "format"), params: string(o, "paramsString"),
                             architecture: string(o, "architecture"), type: (o["type"] as? String) ?? "llm")
    }

    static func loaded(_ o: [String: Any]) -> LMStudioLoaded {
        let key = string(o, "modelKey")
        let identifier = string(o, "identifier")
        return LMStudioLoaded(identifier: identifier.isEmpty ? key : identifier, key: key, path: string(o, "path"),
                              contextLength: (o["contextLength"] as? NSNumber)?.intValue, sizeBytes: int64(o, "sizeBytes"))
    }
}

// MARK: - Does a model fit?

/// Whether a model fits one iMac (unified memory of Apple silicon), always an estimate.
/// The model, with its context, must fit in the memory macOS lets the GPU use – about 2/3 of the RAM (3/4 above 36 GB,
/// or iogpu.wired_limit_mb when it is set). Up to 85% of the RAM it is „na granicy”: it loads, partly on the CPU and
/// slower, and the student's Mac has little memory left – only with an explicit switch. Intel Macs are not supported
/// by LM Studio. A download also needs free disk space: the model plus 10% of the volume, at least 10 GB.
public enum LMStudioVerdict: String, Codable, Equatable, Sendable {
    case fits, tight, tooBig, noDisk, unsupported, unknownSize, notChecked
    /// A load on a Mac whose list of downloaded models (lms ls) does not have the model.
    case notDownloaded

    public var label: String {
        switch self {
        case .fits: return "Zmieści się"
        case .tight: return "Na granicy"
        case .tooBig: return "Za mało pamięci"
        case .noDisk: return "Za mało miejsca"
        case .unsupported: return "Wymaga Apple silicon"
        case .unknownSize: return "Rozmiar nieznany"
        case .notChecked: return "Nie sprawdzono"
        case .notDownloaded: return "Nie pobrany"
        }
    }
}

public struct LMStudioFit: Equatable, Sendable {
    public var verdict: LMStudioVerdict
    public var reason: String

    /// KV cache per token of context, a typical value for 7–14B models with grouped-query attention (128 KB).
    public static let kvBytesPerToken: Int64 = 131_072
    public static let reserveMinKB: Int64 = 10_485_760

    /// Memory the GPU may use on a Mac with `mem` bytes of RAM.
    public static func usableGPU(mem: Int64, wiredLimitMB: Int?) -> Int64 {
        if let w = wiredLimitMB, w > 0 { return Int64(w) * 1_048_576 }
        return mem <= 36 * 1_073_741_824 ? mem * 2 / 3 : mem * 3 / 4
    }

    /// Free space a download needs besides the model: 10% of the volume, at least 10 GB.
    public static func reserveKB(totalKB: Int64) -> Int64 { max(totalKB / 10, reserveMinKB) }

    public static func assess(modelBytes: Int64?, context: Int = LMStudio.defaultContext, state: LMStudioHostState?,
                              download: Bool) -> LMStudioFit {
        guard let state, state.error == nil, state.memBytes != nil || state.appleSilicon != nil else {
            return LMStudioFit(verdict: .notChecked, reason: "Najpierw sprawdź stan LM Studio na tym komputerze.")
        }
        if state.appleSilicon == false {
            return LMStudioFit(verdict: .unsupported, reason: "LM Studio na Macu działa tylko z Apple silicon (M1 lub nowszy).")
        }
        guard let modelBytes, modelBytes > 0, let mem = state.memBytes, mem > 0 else {
            return LMStudioFit(verdict: .unknownSize, reason: "Rozmiar modelu nieznany – nie można ocenić, czy się zmieści.")
        }
        let need = modelBytes + Int64(max(0, context)) * kvBytesPerToken
        let usable = usableGPU(mem: mem, wiredLimitMB: state.wiredLimitMB)
        if need > mem * 85 / 100 {
            return LMStudioFit(verdict: .tooBig, reason: "Za mało pamięci: model z kontekstem to ok. \(LMStudio.gb(need)), "
                               + "komputer ma \(LMStudio.ram(mem)) RAM.")
        }
        if download, let free = state.diskFreeKB, let total = state.diskTotalKB {
            let needKB = (modelBytes + 1023) / 1024
            let reserve = reserveKB(totalKB: total)
            if free < needKB + reserve {
                return LMStudioFit(verdict: .noDisk, reason: "Za mało miejsca na dysku: wolne \(LMStudio.gb(free * 1024)), potrzeba "
                                   + "ok. \(LMStudio.gb(needKB * 1024)) i \(LMStudio.gb(reserve * 1024)) zapasu.")
            }
        }
        if need > usable {
            return LMStudioFit(verdict: .tight, reason: "Na granicy: ok. \(LMStudio.gb(need)) przy ok. \(LMStudio.gb(usable)) "
                               + "dostępnych dla GPU (\(LMStudio.ram(mem)) RAM) – część warstw na CPU, wolniej, uczeń będzie miał mało pamięci.")
        }
        return LMStudioFit(verdict: .fits, reason: "Zmieści się: ok. \(LMStudio.gb(need)) z ok. \(LMStudio.gb(usable)) dostępnych dla GPU.")
    }
}

/// What a download or a load does on one iMac.
public enum LMStudioDecision: Equatable, Sendable {
    case run(LMStudioFit)
    case already
    case skip(LMStudioFit)

    public var runs: Bool { if case .run = self { return true } else { return false } }

    /// `download`: the model is skipped where it is already; a load needs it there. Without it `lms load --yes` would
    /// load another downloaded model whose key fuzzily matches (qwen/qwen3-4b also matches qwen/qwen3-14b): a load
    /// skips a Mac whose list of downloaded models (lms ls) does not have it. When the list cannot tell – models read
    /// only from their folders, a quantization asked for – the script looks for the exact model on the Mac.
    public static func decide(_ ref: LMStudioModelRef, sizeBytes: Int64?, context: Int, state: LMStudioHostState?,
                              download: Bool, allowTight: Bool) -> LMStudioDecision {
        let local = state?.model(for: ref)
        if download, local != nil { return .already }
        let size = local.map(\.sizeBytes).flatMap { $0 > 0 ? $0 : nil } ?? sizeBytes
        let fit = LMStudioFit.assess(modelBytes: size, context: context, state: state, download: download)
        if !download, local == nil, let state, !state.modelsFromFolder, ref.quantization == nil,
           fit.verdict != .unsupported, fit.verdict != .notChecked {
            return .skip(LMStudioFit(verdict: .notDownloaded,
                                     reason: "Tego modelu nie ma na liście pobranych modeli tego komputera – najpierw „Pobierz model”."))
        }
        switch fit.verdict {
        case .fits, .unknownSize: return .run(fit)
        case .tight: return allowTight ? .run(fit) : .skip(fit)
        case .tooBig, .noDisk, .unsupported, .notChecked, .notDownloaded: return .skip(fit)
        }
    }

    /// „Pobieranie: 1 z 4 komputerów; już pobrany: imac04; na granicy (pominięte bez przełącznika): imac02; za mało pamięci: imac03.”
    public static func summary(_ decisions: [(name: String, decision: LMStudioDecision)], download: Bool) -> String {
        let run = decisions.filter { $0.decision.runs }.count
        let verb = download ? "Pobieranie" : "Ładowanie"
        var parts = [run == decisions.count ? "\(verb) \(Polish.onComputers(run))"
                                             : "\(verb): \(run) z \(Polish.ofComputers(decisions.count))"]
        let already = decisions.filter { $0.decision == .already }.map(\.name)
        if !already.isEmpty { parts.append("już pobrany: " + already.joined(separator: ", ")) }
        var skipped: [LMStudioVerdict: [String]] = [:]
        for d in decisions {
            if case .skip(let fit) = d.decision { skipped[fit.verdict, default: []].append(d.name) }
        }
        for verdict in [LMStudioVerdict.notDownloaded, .tight, .tooBig, .noDisk, .unsupported, .notChecked] {
            guard let names = skipped[verdict] else { continue }
            let label = verdict == .tight ? "na granicy (pominięte bez przełącznika)" : verdict.label.prefix(1).lowercased() + verdict.label.dropFirst()
            parts.append("\(label): \(names.joined(separator: ", "))")
        }
        return parts.joined(separator: "; ") + "."
    }
}

// MARK: - Suggested models („Proponowane”)

/// One entry of the editable list of suggested models: a key for `lms get` and its approximate download size.
public struct LMStudioSuggestion: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var key: String
    public var sizeGB: Double
    public var note: String

    public var id: String { key }
    public var sizeBytes: Int64 { Int64(sizeGB * 1_000_000_000) }
    public var title: String {
        "\(key) – ok. \(LMStudio.gb(sizeBytes))" + (note.isEmpty ? "" : " (\(note))")
    }

    public init(key: String, sizeGB: Double, note: String = "") {
        self.key = key
        self.sizeGB = sizeGB
        self.note = note
    }
}

public enum LMStudioCatalog {
    /// A short starting list, smallest first. Sizes are approximate (the 4-bit GGUF LM Studio picks by default); the
    /// teacher edits the list in the app (models, licences and school suitability are the school's choice).
    public static let builtIn: [LMStudioSuggestion] = [
        LMStudioSuggestion(key: "google/gemma-3-1b", sizeGB: 0.8, note: "od 8 GB RAM"),
        LMStudioSuggestion(key: "qwen/qwen3-4b", sizeGB: 2.5, note: "od 8 GB RAM"),
        LMStudioSuggestion(key: "google/gemma-3-4b", sizeGB: 3.3, note: "od 8 GB RAM, rozumie obrazy"),
        LMStudioSuggestion(key: "qwen/qwen3-8b", sizeGB: 5.0, note: "od 16 GB RAM"),
        LMStudioSuggestion(key: "google/gemma-3-12b", sizeGB: 8.1, note: "od 16 GB RAM"),
        LMStudioSuggestion(key: "openai/gpt-oss-20b", sizeGB: 12.1, note: "od 24 GB RAM"),
    ]

    static var url: URL { ConfigStore.directory.appendingPathComponent("lmstudio-models.json") }

    /// The teacher's list (lmstudio-models.json in the configuration folder), or the built-in one.
    public static func load() -> [LMStudioSuggestion] {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([LMStudioSuggestion].self, from: data), !list.isEmpty else { return builtIn }
        return list.filter { (try? LMStudioModelRef($0.key)) != nil }
    }

    /// Saves the list; an empty one brings the built-in list back. The reason when the file could not be written.
    @discardableResult
    public static func save(_ list: [LMStudioSuggestion]) -> String? {
        if list.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return ConfigStore.save(list, to: url)
    }

    public static func find(_ key: String, in list: [LMStudioSuggestion]) -> LMStudioSuggestion? {
        let k = key.trimmingCharacters(in: .whitespaces).lowercased()
        return list.first { $0.key.lowercased() == k }
    }

    /// The list as text, one model per line: „klucz rozmiar-GB opis”.
    public static func text(_ list: [LMStudioSuggestion]) -> String {
        list.map { s in
            let size = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), s.sizeGB)
            return ([s.key, size] + (s.note.isEmpty ? [] : [s.note])).joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// Reads that text back; every line is checked (key, size 0.1–500 GB). Empty lines and lines starting with # are skipped.
    public static func parse(_ text: String) throws -> [LMStudioSuggestion] {
        var out: [LMStudioSuggestion] = []
        for (i, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2, let ref = try? LMStudioModelRef(parts[0]),
                  let size = Double(parts[1].replacingOccurrences(of: ",", with: ".")), size >= 0.1, size <= 500 else {
                throw LMStudioError.invalidList("Wiersz \(i + 1): „\(line)” – oczekiwano „klucz rozmiar-w-GB [opis]”, np. "
                                                + "„qwen/qwen3-4b 2.5 od 8 GB RAM”.")
            }
            guard !out.contains(where: { $0.key.lowercased() == ref.key.lowercased() }) else { continue }
            out.append(LMStudioSuggestion(key: ref.key, sizeGB: size, note: parts.count > 2 ? parts[2] : ""))
        }
        return out
    }
}
