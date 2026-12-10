import Foundation
import Testing
@testable import CMCRCore

/// Wi‑Fi of the iMacs (README › Sieć Wi‑Fi): the lab's network in Settings, the `wifi_*` keys of the status, the
/// comparison and the rules of „Zapomnij inne sieci Wi‑Fi…”.
@Suite struct LabWifiTests {
    static func info(dev: String = "en1", power: String = "on", link: String = "up", ssid: String? = "Szkoła",
                     src: String = "ipconfig", hidden: Bool = false, preferred: [String] = ["Szkoła"],
                     mgmt: String = "other") -> [String: String] {
        var i = ["wifi_dev": dev, "wifi_power": power, "wifi_link": link, "wifi_mgmt": mgmt,
                 "wifi_pref_hex": preferred.map(WiFiState.hex).joined(separator: ",")]
        if let ssid, !hidden {
            i["wifi_ssid_hex"] = WiFiState.hex(ssid)
            i["wifi_ssid_src"] = src
        } else {
            i["wifi_ssid"] = link == "up" ? "hidden" : "none"
        }
        return i
    }

    // MARK: - Names travel as hex

    @Test func hexRoundTripKeepsEveryByte() {
        for name in ["Szkoła Główna", "a,b=c", " spacja na końcu ", "zażółć\ngęślą", "'; rm -rf / $(x)", "🍎"] {
            #expect(WiFiState.unhex(WiFiState.hex(name)) == name)
        }
        #expect(WiFiState.hex("Aż") == "41c5bc")
        #expect(WiFiState.unhex("41C5BC") == "Aż")
        #expect(WiFiState.unhex("") == "")
    }

    @Test func invalidHexIsNil() {
        #expect(WiFiState.unhex("abc") == nil)
        #expect(WiFiState.unhex("zz") == nil)
        #expect(WiFiState.unhex("41 42") == nil)
    }

    // MARK: - Status keys

    @Test func decodesTheStatusKeys() {
        let w = WiFiState(info: Self.info(ssid: "Szkoła, sala 12", preferred: ["Szkoła, sala 12", "Dom=1", "Dom=1", " x "],
                                          mgmt: "wifi"))
        #expect(w.reported && w.device == "en1" && w.powerOn == true && w.connected)
        #expect(w.ssid == "Szkoła, sala 12" && w.ssidSource == "ipconfig" && !w.ssidHidden)
        #expect(w.remembered == ["Szkoła, sala 12", "Dom=1", " x "])
        #expect(w.management == .wifi)
    }

    @Test func statusWithoutWifiKeysIsNotReported() {
        let w = WiFiState(info: ["os": "15.1"])
        #expect(!w.reported)
        #expect(w.verdict(lab: "Szkoła") == .notReported)
        var st = HostStatus()
        st.info = Self.info()
        #expect(st.wifi.ssid == "Szkoła")
    }

    @Test func hiddenAndDisconnected() {
        let hidden = WiFiState(info: Self.info(hidden: true))
        #expect(hidden.ssidHidden && hidden.connected && hidden.ssid == nil)
        let down = WiFiState(info: Self.info(link: "down", ssid: nil))
        #expect(!down.connected && !down.ssidHidden)
        // A garbage name is not a name: hidden, never a false mismatch.
        var garbage = Self.info()
        garbage["wifi_ssid_hex"] = "zz"
        #expect(WiFiState(info: garbage).verdict(lab: "Szkoła") == .hidden)
    }

    // MARK: - Comparison

    @Test func verdictTable() {
        let lab = "Szkoła"
        #expect(WiFiState(info: Self.info(dev: "")).verdict(lab: lab) == .noWiFi)
        #expect(WiFiState(info: Self.info(power: "off", link: "down", ssid: nil)).verdict(lab: lab) == .off)
        #expect(WiFiState(info: Self.info(link: "down", ssid: nil)).verdict(lab: lab) == .notConnected)
        #expect(WiFiState(info: Self.info(hidden: true)).verdict(lab: lab) == .hidden)
        #expect(WiFiState(info: Self.info()).verdict(lab: lab) == .lab("Szkoła"))
        #expect(WiFiState(info: Self.info()).verdict(lab: "") == .connected("Szkoła"))
        #expect(WiFiState(info: Self.info(ssid: "Hotspot")).verdict(lab: lab) == .other("Hotspot"))
        // Exact: case and spaces count.
        #expect(WiFiState(info: Self.info(ssid: "szkoła")).isMismatch(lab: lab))
        #expect(WiFiState(info: Self.info(ssid: "Szkoła ")).isMismatch(lab: lab))
        #expect(!WiFiState(info: Self.info(hidden: true)).isMismatch(lab: lab))
        #expect(!WiFiState(info: Self.info(ssid: "Hotspot")).isMismatch(lab: ""))
        #expect(WiFiVerdict.hidden.text.contains("nieznana"))
        #expect(WiFiVerdict.other("Hotspot").text == "„Hotspot” – inna niż sieć pracowni")
    }

    // MARK: - „Zapomnij inne sieci Wi‑Fi…”

    @Test func forgetPlanKeepsTheLabAndTheCurrentNetwork() {
        let lab = "Szkoła"
        let ok = WiFiForgetPlan(state: WiFiState(info: Self.info(preferred: ["Hotspot", "Szkoła", "Dom"])), lab: lab)
        #expect(ok.refusal == nil && ok.remove == ["Hotspot", "Dom"] && ok.keptCurrent == nil)
        #expect(ok.summary(lab: lab) == "zapomni: „Hotspot”, „Dom”")

        // Connected elsewhere over Wi‑Fi: that network stays (it is the iMac's way to the app).
        let other = WiFiForgetPlan(state: WiFiState(info: Self.info(ssid: "Hotspot", preferred: ["Hotspot", "Szkoła", "Dom"],
                                                                    mgmt: "wifi")), lab: lab)
        #expect(other.remove == ["Dom"] && other.keptCurrent == "Hotspot")
        // Also over Ethernet: forgetting the current network would switch the Wi‑Fi connection.
        let wired = WiFiForgetPlan(state: WiFiState(info: Self.info(ssid: "Hotspot", preferred: ["Hotspot", "Szkoła"])), lab: lab)
        #expect(wired.remove.isEmpty && wired.keptCurrent == "Hotspot")
        #expect(wired.summary(lab: lab).hasPrefix("nic do usunięcia; zostaje „Hotspot”"))
    }

    @Test func forgetPlanRefusals() {
        let lab = "Szkoła"
        let notSet = WiFiForgetPlan(state: WiFiState(info: Self.info(preferred: ["Dom"])), lab: "")
        #expect(notSet.refusal != nil && notSet.remove.isEmpty)
        let unknownLab = WiFiForgetPlan(state: WiFiState(info: Self.info(ssid: "Dom", preferred: ["Dom", "Hotspot"])), lab: lab)
        #expect(unknownLab.remove.isEmpty)
        #expect(unknownLab.refusal?.contains("nie jest zapamiętana") == true)
        let hiddenOverWiFi = WiFiForgetPlan(state: WiFiState(info: Self.info(hidden: true, preferred: ["Szkoła", "Dom"],
                                                                             mgmt: "wifi")), lab: lab)
        #expect(hiddenOverWiFi.remove.isEmpty && hiddenOverWiFi.refusal?.contains("przez Wi‑Fi") == true)
        let hiddenUnknown = WiFiForgetPlan(state: WiFiState(info: Self.info(hidden: true, preferred: ["Szkoła", "Dom"],
                                                                            mgmt: "unknown")), lab: lab)
        #expect(hiddenUnknown.refusal != nil)
        // Hidden, but the app reaches the iMac by wire: the iMac stays reachable whatever happens to its Wi‑Fi.
        let hiddenWired = WiFiForgetPlan(state: WiFiState(info: Self.info(hidden: true, preferred: ["Szkoła", "Dom"])), lab: lab)
        #expect(hiddenWired.refusal == nil && hiddenWired.remove == ["Dom"])
        #expect(WiFiForgetPlan(state: WiFiState(), lab: lab).refusal?.contains("odśwież") == true)
        #expect(WiFiForgetPlan(state: WiFiState(info: Self.info(dev: "")), lab: lab).refusal?.contains("karty") == true)
        #expect(unknownLab.summary(lab: lab).hasPrefix("pominięty – "))
    }

    // MARK: - Setting

    @Test func settingDefaultsToNoCheckAndRoundTrips() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"studentUser":"uczen"}"#.utf8))
        #expect(old.labWiFi == "")
        var s = AppSettings()
        s.labWiFi = " Szkoła 5G "
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(back.labWiFi == " Szkoła 5G ")
        let wrongType = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"labWiFi":5}"#.utf8))
        #expect(wrongType.labWiFi == "")
    }
}
