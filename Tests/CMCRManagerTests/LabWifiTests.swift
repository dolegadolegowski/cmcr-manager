import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// Wi‑Fi in the app (README › Sieć Wi‑Fi): what the panel szczegółów and the tile show, and when „Zapomnij inne sieci
/// Wi‑Fi…” refuses before contacting any Mac.
@Suite(.serialized, .enabled(if: AppTestEnvironment.isIsolated, "uruchamiaj przez scripts/test.sh (izolowana konfiguracja)"))
@MainActor
struct LabWifiAppTests {
    static func info(ssidHex: String?, preferred: [String] = ["Szkoła", "Dom"]) -> [String: String] {
        var i = ["wifi_dev": "en1", "wifi_power": "on", "wifi_link": "up", "wifi_mgmt": "wifi",
                 "wifi_pref_hex": preferred.map(WiFiState.hex).joined(separator: ",")]
        if let ssidHex { i["wifi_ssid_hex"] = ssidHex; i["wifi_ssid_src"] = "wdutil" } else { i["wifi_ssid"] = "hidden" }
        return i
    }

    func reset() {
        let wifi = WiFiModel.shared
        wifi.checked = [:]
        wifi.confirm = nil
        wifi.notice = nil
    }

    @Test func aNameReadAsRootFillsAHiddenStatusForAWhile() {
        reset()
        let m = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([m])
        var st = HostStatus()
        st.reachability = .online
        st.info = Self.info(ssidHex: nil)
        model.statuses[m.id] = st
        let wifi = WiFiModel.shared
        #expect(wifi.state(model, m).verdict(lab: "Szkoła") == .hidden)

        wifi.checked[m.id] = .init(state: WiFiState(info: Self.info(ssidHex: WiFiState.hex("Hotspot"))), at: Date())
        let merged = wifi.state(model, m)
        #expect(merged.verdict(lab: "Szkoła") == .other("Hotspot") && merged.ssidSource == "wdutil")
        #expect(merged.remembered == ["Szkoła", "Dom"])

        // Too old: the name may have changed since.
        wifi.checked[m.id] = .init(state: WiFiState(info: Self.info(ssidHex: WiFiState.hex("Hotspot"))),
                                   at: Date().addingTimeInterval(-WiFiModel.checkedValidity - 1))
        #expect(wifi.state(model, m).verdict(lab: "Szkoła") == .hidden)
        reset()
    }

    @Test func forgetRefusesWithoutTheLabNetworkOrReachableMacs() {
        reset()
        let m = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([m])
        model.settings.labWiFi = ""
        WiFiModel.shared.forgetOthers(model, [m])
        #expect(WiFiModel.shared.notice?.contains("ustaw sieć Wi‑Fi pracowni") == true)
        #expect(WiFiModel.shared.confirm == nil)

        reset()
        model.settings.labWiFi = "Szkoła"
        WiFiModel.shared.forgetOthers(model, [m])
        #expect(WiFiModel.shared.notice?.contains("niedostępne") == true)
        #expect(WiFiModel.shared.confirm == nil && model.batches.isEmpty)
        model.settings.labWiFi = ""
        reset()
    }

    @Test func longListsAreShortened() {
        let lines = (1...15).map { "imac\($0): zapomni: „Dom”" }
        let text = WiFiModel.shortList(lines)
        #expect(text.components(separatedBy: "\n").count == 12)
        #expect(text.hasSuffix("… i 4 komputery więcej"))
        #expect(WiFiModel.shortList(["a", "b"]) == "a\nb")
    }
}
