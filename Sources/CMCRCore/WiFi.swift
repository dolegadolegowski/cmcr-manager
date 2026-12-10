import Foundation

/// Wi‑Fi of one iMac as the status script (`Scripts.status`) and `Scripts.wifiCheck` report it, in the `wifi_*` keys:
///
/// - `wifi_dev` – the Wi‑Fi device found by its hardware port name (en1 on an iMac with Ethernet); empty: no Wi‑Fi.
/// - `wifi_power` – `on`/`off`; `wifi_link` – `up`/`down` (associated with a network or not).
/// - `wifi_ssid_hex` + `wifi_ssid_src` – the current network (hex of its bytes) and where it was read
///   (`ipconfig`, `networksetup`, `wdutil` – the last one only as root), or `wifi_ssid=hidden` when macOS hides the
///   name from the SSH session (macOS 15 and later) and `wifi_ssid=none` when Wi‑Fi is not connected.
/// - `wifi_pref_hex` – the remembered (preferred) networks, hex, comma separated.
/// - `wifi_mgmt` – how the app reaches the iMac: `wifi` (the SSH connection runs over Wi‑Fi), `other` (Ethernet or
///   another port) or `unknown`.
///
/// Network names are arbitrary bytes (spaces at the ends, commas, `=`, newlines), so they travel hex-encoded and are
/// compared exactly: case and spaces count.
public struct WiFiState: Equatable, Sendable {
    public enum Management: String, Sendable {
        case wifi, other, unknown
    }

    /// false: no `wifi_*` keys – the Mac was never checked or its status comes from an older CMCR Manager.
    public var reported = false
    /// nil: the Mac has no Wi‑Fi port.
    public var device: String?
    public var powerOn: Bool?
    public var connected = false
    /// The current network; nil when not connected or when macOS hides the name (`ssidHidden`).
    public var ssid: String?
    public var ssidSource: String?
    public var ssidHidden = false
    /// Remembered networks, in macOS's order, without repeats.
    public var remembered: [String] = []
    public var management: Management = .unknown

    public init() {}

    public init(info: [String: String]) {
        guard let dev = info["wifi_dev"] else { return }
        reported = true
        device = dev.isEmpty ? nil : dev
        guard device != nil else { return }
        switch info["wifi_power"] {
        case "on": powerOn = true
        case "off": powerOn = false
        default: powerOn = nil
        }
        connected = info["wifi_link"] == "up"
        if let hex = info["wifi_ssid_hex"], let name = Self.unhex(hex), !name.isEmpty {
            ssid = name
            ssidSource = info["wifi_ssid_src"].flatMap { $0.isEmpty ? nil : $0 }
            connected = true
        } else {
            ssidHidden = connected && info["wifi_ssid"] != "none"
        }
        var seen = Set<String>()
        remembered = (info["wifi_pref_hex"] ?? "").split(separator: ",")
            .compactMap { Self.unhex(String($0)) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        management = Management(rawValue: info["wifi_mgmt"] ?? "") ?? .unknown
    }

    /// Hex of the UTF-8 bytes, as the scripts write it (`od -An -v -tx1`).
    public static func hex(_ text: String) -> String {
        text.utf8.map { String(format: "%02x", $0) }.joined()
    }

    /// The text of a hex string from the scripts; nil when it is not hex. Bytes that are not UTF-8 become U+FFFD –
    /// such a name never matches a network on the Mac, so nothing is removed by mistake.
    public static func unhex(_ hex: String) -> String? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = Self.nibble(chars[i]), let lo = Self.nibble(chars[i + 1]) else { return nil }
            bytes.append(hi << 4 | lo)
            i += 2
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return c - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    /// The current network compared with the lab's one (`AppSettings.labWiFi`, empty = no check).
    public func verdict(lab: String) -> WiFiVerdict {
        guard reported else { return .notReported }
        guard device != nil else { return .noWiFi }
        if powerOn == false { return .off }
        guard connected else { return .notConnected }
        guard let ssid else { return .hidden }
        if lab.isEmpty { return .connected(ssid) }
        return ssid == lab ? .lab(ssid) : .other(ssid)
    }

    /// Connected to a known network other than the lab's one (unknown names never count).
    public func isMismatch(lab: String) -> Bool {
        if case .other = verdict(lab: lab) { return true }
        return false
    }

    /// Remembered networks other than the lab's one.
    public func otherNetworks(lab: String) -> [String] { remembered.filter { $0 != lab } }

    /// „Wi‑Fi”, „Ethernet lub inne łącze”, „nieznane”: how the app reaches the iMac.
    public var managementText: String {
        switch management {
        case .wifi: return "Wi‑Fi"
        case .other: return "przewodowe (np. Ethernet)"
        case .unknown: return "nieznane"
        }
    }
}

public enum WiFiVerdict: Equatable, Sendable {
    /// No `wifi_*` keys in the status.
    case notReported
    case noWiFi
    case off
    case notConnected
    /// Connected, but macOS hides the network's name from the SSH session.
    case hidden
    /// Connected and no lab network is set.
    case connected(String)
    case lab(String)
    case other(String)

    /// Short text for a table cell, the inspector and cmcrctl (names in Polish quotes, as given).
    public var text: String {
        switch self {
        case .notReported: return "nie sprawdzono"
        case .noWiFi: return "brak karty Wi‑Fi"
        case .off: return "Wi‑Fi wyłączone"
        case .notConnected: return "niepołączone"
        case .hidden: return "nieznana (macOS ukrywa nazwę sieci)"
        case .connected(let s), .lab(let s): return "„\(s)”"
        case .other(let s): return "„\(s)” – inna niż sieć pracowni"
        }
    }
}

/// Which remembered networks „Zapomnij inne sieci Wi‑Fi…” removes on one iMac, decided from its last report. The
/// script (`Scripts.wifiForgetOthers`) applies the same rules again on the iMac before it removes anything.
///
/// Never removed: the lab's network, and the network the iMac is connected to right now (forgetting it would switch
/// its Wi‑Fi). Refused when the lab's network is not remembered (the iMac would be left without Wi‑Fi) and when
/// macOS hides the current network's name while the app reaches the iMac over Wi‑Fi (or it is not known how): any
/// removal could then cut the iMac off. With the name hidden and a wired connection to the app, the other networks
/// are removed – the iMac stays reachable, but the current network may be one of them: `currentUnknown`, and the
/// summary says so.
public struct WiFiForgetPlan: Equatable, Sendable {
    public var remove: [String] = []
    /// The current network when it is not the lab's one: kept and reported.
    public var keptCurrent: String?
    /// macOS hides the current network's name (the app reaches the iMac by wire): it cannot be kept on purpose.
    public var currentUnknown = false
    /// Why nothing is removed on this iMac.
    public var refusal: String?

    public init(state: WiFiState, lab: String) {
        guard !lab.isEmpty else {
            refusal = "nie ustawiono sieci Wi‑Fi pracowni (Konfiguracja › Ustawienia › Połączenie z iMacami)"
            return
        }
        guard state.reported else {
            refusal = "brak danych o Wi‑Fi – odśwież stan komputera"
            return
        }
        guard state.device != nil else {
            refusal = "ten iMac nie ma karty Wi‑Fi"
            return
        }
        guard state.remembered.contains(lab) else {
            refusal = "sieć pracowni „\(lab)” nie jest zapamiętana na tym iMacu – iMac zostałby bez sieci Wi‑Fi; "
                + "połącz go z nią raz przy komputerze"
            return
        }
        let hidden = state.connected && state.ssid == nil
        if hidden && state.management != .other {
            refusal = "macOS ukrywa nazwę sieci, z którą iMac jest teraz połączony, a z aplikacją łączy się on "
                + (state.management == .wifi ? "przez Wi‑Fi" : "w nieznany sposób")
                + " – usunięcie mogłoby go odciąć; zrób to przy komputerze"
            return
        }
        currentUnknown = hidden
        let current = state.connected ? state.ssid : nil
        if let current, current != lab, state.remembered.contains(current) { keptCurrent = current }
        remove = state.remembered.filter { $0 != lab && $0 != current }
    }

    /// One line for the confirmation and cmcrctl: what goes and what stays.
    public func summary(lab: String) -> String {
        if let refusal { return "pominięty – \(refusal)" }
        var parts: [String] = []
        parts.append(remove.isEmpty ? "nic do usunięcia" : "zapomni: " + remove.map { "„\($0)”" }.joined(separator: ", "))
        if let keptCurrent {
            parts.append("zostaje „\(keptCurrent)” – iMac jest z nią teraz połączony (zapomnij ją przy komputerze)")
        }
        if currentUnknown, !remove.isEmpty { parts.append(Self.currentUnknownWarning) }
        return parts.joined(separator: "; ")
    }

    /// When `currentUnknown`: the current network is not protected.
    public static let currentUnknownWarning = "uwaga: macOS ukrywa nazwę sieci, z którą iMac jest teraz połączony – "
        + "jeśli to jedna z wymienionych, iMac się od niej rozłączy (z aplikacją łączy się przewodowo, więc zostanie dostępny)"
}

extension HostStatus {
    /// Wi‑Fi from the `wifi_*` keys of the last status.
    public var wifi: WiFiState { WiFiState(info: info) }
}
