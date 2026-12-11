import Foundation
import Testing
@testable import CMCRCore

/// Wi‑Fi of the iMacs (README › Sieć Wi‑Fi): the lab's network in Settings, the `wifi_*` keys of the status, the
/// comparison and the rules of „Zapomnij inne sieci Wi‑Fi…”. Serialized: each wrapper run starts some 60 processes,
/// and all at once they starved the time-sensitive tests of the parallel run on a 4-core CI runner.
@Suite(.serialized) struct LabWifiTests {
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

    /// Hidden name, wired to the app: the others go, but the current network may be one of them – the confirmation
    /// must say so instead of promising it stays (przegląd LAB-06).
    @Test func forgetPlanWarnsWhenTheCurrentNameIsHidden() {
        let lab = "Szkoła"
        let hiddenWired = WiFiForgetPlan(state: WiFiState(info: Self.info(hidden: true, preferred: ["Szkoła", "Dom"])), lab: lab)
        #expect(hiddenWired.currentUnknown && hiddenWired.keptCurrent == nil && hiddenWired.remove == ["Dom"])
        #expect(hiddenWired.summary(lab: lab) == "zapomni: „Dom”; " + WiFiForgetPlan.currentUnknownWarning)
        #expect(WiFiForgetPlan.currentUnknownWarning.contains("rozłączy"))
        // Nothing to remove: nothing to warn about.
        let onlyLab = WiFiForgetPlan(state: WiFiState(info: Self.info(hidden: true, preferred: ["Szkoła"])), lab: lab)
        #expect(onlyLab.currentUnknown && onlyLab.summary(lab: lab) == "nic do usunięcia")
        // A known name, or not connected at all: no warning.
        let known = WiFiForgetPlan(state: WiFiState(info: Self.info(preferred: ["Szkoła", "Dom"])), lab: lab)
        #expect(!known.currentUnknown && !known.summary(lab: lab).contains("rozłączy"))
        let down = WiFiForgetPlan(state: WiFiState(info: Self.info(link: "down", ssid: nil, preferred: ["Szkoła", "Dom"])), lab: lab)
        #expect(!down.currentUnknown && down.remove == ["Dom"])
        // Refused: no flag either.
        let overWiFi = WiFiForgetPlan(state: WiFiState(info: Self.info(hidden: true, preferred: ["Szkoła", "Dom"], mgmt: "wifi")),
                                      lab: lab)
        #expect(overWiFi.refusal != nil && !overWiFi.currentUnknown)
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

    // MARK: - Scripts: text

    @Test func statusReportsWifiWithoutChangingAnything() {
        let status = Scripts.status()
        #expect(status.body.contains("cmcr_wifi_probe 0"))
        #expect(!status.asRoot && !Scripts.wifiCheck().asRoot)
        // The periodic status never asks for root, not even for a hidden name.
        #expect(!Scripts.wifiStatusLines.contains("cmcr_wifi_probe 1"))
        let readOnly = status.body + Scripts.wifiCheck().body
        for forbidden in ["removepreferred", "setairport", "addpreferred", "setverbose", "RequireAdminNetworkChange",
                          "airportd", "security "] {
            #expect(!readOnly.contains(forbidden), "\(forbidden)")
        }
        let forget = Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Dom"]).body
        for forbidden in ["setairport", "addpreferred", "setverbose", "RequireAdminNetworkChange", "airportd"] {
            #expect(!forget.contains(forbidden), "\(forbidden)")
        }
    }

    @Test func forgetQuotesHostileNames() {
        let hostile = "'; touch /tmp/cmcr-pwned $(id) `id`\nx"
        let body = Scripts.wifiForgetOthers(lab: hostile, networks: [hostile]).body
        #expect(body.contains("LAB=" + shQuote(hostile)))
        #expect(body.contains("NETS=(" + shQuote(hostile) + ")"))
        // The SSH session's own account: SSH_CLIENT (the route back to the app) does not survive sudo.
        #expect(!Scripts.wifiForgetOthers(lab: "a", networks: []).asRoot)
    }

    // MARK: - Scripts: run locally against fakes

    /// Runs the scripts as sshd would (`/bin/sh -c remoteCommand()`) with fakes for every tool that touches Wi‑Fi,
    /// driven by files in a temporary folder: device, up, ssid (ipconfig), ssid.ns (networksetup), ssid.root (wdutil),
    /// pref (remembered networks), route (interface towards the client), keychain (networks with a saved password),
    /// remove.fail. Nothing here reaches the real network settings or the keychain.
    struct Box {
        let dir: URL
        init() throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-wifi-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fakes = #"""
            _w_log() { printf '%s\n' "$*" >> "$W/log"; }
            # sudo -n works only with a NOPASSWD rule (file nopasswd), as on a Mac prepared with --sudo-nopasswd.
            sudo() {
              local n=0
              while [ $# -gt 0 ]; do
                case "$1" in -n) n=1; shift ;; -A|-k|-H) shift ;; -u|-g|-p|-C|-h) shift 2 ;; --) shift; break ;; -*) shift ;; *) break ;; esac
              done
              if [ $n = 1 ] && [ ! -e "$W/nopasswd" ]; then echo "sudo: a password is required" >&2; return 1; fi
              [ $# -eq 0 ] && return 0
              _w_log "sudo $*"
              "$@"
            }
            networksetup() {
              local d l; d="$(cat "$W/device" 2>/dev/null)"
              case "$1" in
                -listallhardwareports)
                  printf 'Hardware Port: Ethernet\nDevice: en0\nEthernet Address: 02:00:00:00:00:00\n\n'
                  [ -n "$d" ] && printf 'Hardware Port: Wi-Fi\nDevice: %s\nEthernet Address: 02:00:00:00:00:01\n\n' "$d"
                  printf 'VLAN Configurations\n===================\n' ;;
                -getairportpower) echo "Wi-Fi Power ($2): On" ;;
                -getairportnetwork)
                  if [ -f "$W/ssid.ns" ]; then echo "Current Wi-Fi Network: $(cat "$W/ssid.ns")"
                  else echo "You are not associated with an AirPort network."; fi ;;
                -listpreferredwirelessnetworks)
                  echo "Preferred networks on $2:"
                  [ -f "$W/pref" ] && while IFS= read -r l; do printf '\t%s\n' "$l"; done < "$W/pref" ;;
                -removepreferredwirelessnetwork)
                  _w_log "remove $2 $3"
                  [ -e "$W/remove.fail" ] && { echo "Error: could not remove"; return 0; }
                  grep -vxF -- "$3" "$W/pref" > "$W/pref.new"; mv "$W/pref.new" "$W/pref"; echo "Removed $3" ;;
                *) _w_log "networksetup $*" ;;
              esac
            }
            ipconfig() {
              [ "$1" = getsummary ] || { _w_log "ipconfig $*"; return 1; }
              printf '<dictionary> {\n  BSSID : <redacted>\n  InterfaceType : WiFi\n'
              [ -f "$W/ssid" ] && printf '  SSID : %s\n' "$(cat "$W/ssid")"
              echo '}'
            }
            ifconfig() {
              if [ -f "$W/up" ]; then printf '%s: flags=8863\n\tstatus: active\n' "$1"
              else printf '%s: flags=8863\n\tstatus: inactive\n' "$1"; fi
            }
            # As macOS route: an IPv6 address only with -inet6 („bad address” otherwise), IPv4 only without it.
            route() {
              local six=0
              [ "$1" = -n ] && shift; [ "$1" = get ] && shift; [ "$1" = -inet6 ] && { six=1; shift; }
              case "$1" in
                *:*) [ $six = 1 ] || { echo "route: bad address: $1" >&2; return 68; } ;;
                *) [ $six = 0 ] || { echo "$1: nodename nor servname provided, or not known" >&2; return 1; } ;;
              esac
              echo "   route to: $1"; echo "interface: $(cat "$W/route" 2>/dev/null || echo en0)"
            }
            wdutil() { _w_log "wdutil $*"; echo "    SSID                 : $(cat "$W/ssid.root" 2>/dev/null || echo '<redacted>')"; }
            security() {
              local a="" prev="" x
              for x in "$@"; do [ "$prev" = -a ] && a="$x"; prev="$x"; done
              _w_log "security $1 $a"
              grep -qxF -- "$a" "$W/keychain" 2>/dev/null || return 44
              grep -vxF -- "$a" "$W/keychain" > "$W/keychain.new"; mv "$W/keychain.new" "$W/keychain"
            }
            export -f _w_log sudo networksetup ipconfig ifconfig route wdutil security
            """#
            try fakes.write(to: dir.appendingPathComponent("fakes.sh"), atomically: true, encoding: .utf8)
            try write("device", "en1")
        }

        func write(_ name: String, _ text: String) throws {
            try (text + "\n").write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        func read(_ name: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        func touch(_ name: String) throws { try write(name, "") }

        func run(_ script: RemoteScript, password: String = "haslo", client: String = "10.0.0.5") async -> CommandResult {
            await ProcessRunner.run("/bin/sh", ["-c", script.remoteCommand()],
                                    environment: ["BASH_ENV": dir.appendingPathComponent("fakes.sh").path, "W": dir.path,
                                                  "SSH_CLIENT": "\(client) 50000 22"],
                                    stdin: Data((password + "\n").utf8), timeout: 60)
        }

        func guardFakes() async -> Bool {
            let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c",
                                                          "type -t sudo networksetup ipconfig ifconfig route wdutil security"],
                                            environment: ["BASH_ENV": dir.appendingPathComponent("fakes.sh").path])
            return r.stdoutText == String(repeating: "function\n", count: 7)
        }
        func remove() { try? FileManager.default.removeItem(at: dir) }
    }

    static func keys(_ r: CommandResult) -> [String: String] { Parsers.keyValues(r.stdoutText) }

    @Test func probeFindsWifiOnEn1AndHonestlyReportsAHiddenName() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        try box.touch("up")
        try box.write("ssid", "<redacted>")
        try box.write("pref", "Szkoła, sala 12\nHotspot Ani")
        try box.write("route", "en1")
        let r = await box.run(RemoteScript(Scripts.wifiStatusLines), password: "")
        let w = WiFiState(info: Self.keys(r))
        #expect(w.device == "en1" && w.powerOn == true && w.connected && w.ssidHidden, "\(r.stdoutText)")
        #expect(w.remembered == ["Szkoła, sala 12", "Hotspot Ani"])
        #expect(w.management == .wifi)
        #expect(!box.read("log").contains("sudo") && !box.read("log").contains("wdutil"), "\(box.read("log"))")

        // macOS 14 (or setverbose): ipconfig shows the name; older: networksetup.
        try box.write("ssid", "Szkoła, sala 12")
        try box.write("route", "en0")
        let shown = WiFiState(info: Self.keys(await box.run(RemoteScript(Scripts.wifiStatusLines), password: "")))
        #expect(shown.ssid == "Szkoła, sala 12" && shown.ssidSource == "ipconfig" && shown.management == .other)
        try box.write("ssid", "<redacted>")
        try box.write("ssid.ns", "Dom")
        let older = WiFiState(info: Self.keys(await box.run(RemoteScript(Scripts.wifiStatusLines), password: "")))
        #expect(older.ssid == "Dom" && older.ssidSource == "networksetup")
    }

    @Test func probeWithoutWifiOrConnection() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        let down = WiFiState(info: Self.keys(await box.run(RemoteScript(Scripts.wifiStatusLines), password: "")))
        #expect(down.device == "en1" && !down.connected && !down.ssidHidden && down.remembered.isEmpty)
        try box.write("device", "")
        let none = await box.run(RemoteScript(Scripts.wifiStatusLines), password: "")
        #expect(none.stdoutText == "wifi_dev=\n", "\(none.stdoutText)")
    }

    @Test func checkReadsAHiddenNameAsRootOnlyWithThePassword() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        try box.touch("up")
        try box.write("ssid", "<redacted>")
        try box.write("ssid.root", "Szkoła")
        let withPassword = WiFiState(info: Self.keys(await box.run(Scripts.wifiCheck())))
        #expect(withPassword.ssid == "Szkoła" && withPassword.ssidSource == "wdutil")
        #expect(box.read("log").contains("sudo wdutil info"))
        try box.write("log", "")
        let without = WiFiState(info: Self.keys(await box.run(Scripts.wifiCheck(), password: "")))
        #expect(without.ssidHidden)
        #expect(!box.read("log").contains("sudo"))
    }

    /// A Mac prepared with --sudo-nopasswd and no password stored in the app: the root read works too, as every
    /// other use of sudo does (przegląd LAB-08).
    @Test func hiddenNameIsReadAsRootWithPasswordlessSudo() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        try box.touch("up")
        try box.touch("nopasswd")
        try box.write("ssid", "<redacted>")
        try box.write("ssid.root", "Hotspot")
        try box.write("route", "en1")
        try box.write("pref", "Szkoła\nHotspot\nDom")
        let check = WiFiState(info: Self.keys(await box.run(Scripts.wifiCheck(), password: "")))
        #expect(check.ssid == "Hotspot" && check.ssidSource == "wdutil")
        #expect(box.read("log").contains("sudo wdutil info"), "\(box.read("log"))")
        // The removal reads the name the same way: the current network stays, the confirmed other one goes.
        let r = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Dom"]), password: "")
        #expect(r.exitCode == 0 && box.read("pref") == "Szkoła\nHotspot\n", "\(r.stdoutText)\(r.stderrText)")
        // Still never sudo in the periodic status.
        try box.write("log", "")
        let status = WiFiState(info: Self.keys(await box.run(RemoteScript(Scripts.wifiStatusLines), password: "")))
        #expect(status.ssidHidden && !box.read("log").contains("sudo"), "\(box.read("log"))")
    }

    @Test func forgetRemovesOnlyConfirmedOtherNetworks() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        let hostile = "'; touch $W/pwned #"
        try box.touch("up")
        try box.write("ssid", "Hotspot")
        try box.write("route", "en1")
        try box.write("pref", "Szkoła\nHotspot\nDom\n\(hostile)\nKawiarnia")
        try box.write("keychain", "Dom\nHotspot")
        let r = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Szkoła", "Hotspot", "Dom", hostile, "Znikła"]))
        #expect(r.exitCode == 0, "\(r.stdoutText)\(r.stderrText)")
        // Kawiarnia was not confirmed: it stays, like the lab's network and the current one.
        #expect(box.read("pref") == "Szkoła\nHotspot\nKawiarnia\n", "\(box.read("pref"))")
        #expect(r.stdoutText.contains("• „Szkoła” – sieć pracowni, zostaje"))
        #expect(r.stdoutText.contains("• „Hotspot” – zostaje: iMac jest z nią teraz połączony"))
        #expect(r.stdoutText.contains("✔ „Dom” – zapomniana razem z zapisanym hasłem"))
        #expect(r.stdoutText.contains("✔ „\(hostile)” – zapomniana\n"))
        #expect(r.stdoutText.contains("• „Znikła” – nie jest już zapamiętana"))
        #expect(!FileManager.default.fileExists(atPath: box.dir.appendingPathComponent("pwned").path))
        let log = box.read("log")
        #expect(log.contains("sudo networksetup -removepreferredwirelessnetwork en1 Dom"), "\(log)")
        #expect(!log.contains("remove en1 Szkoła") && !log.contains("remove en1 Hotspot"))
        #expect(box.read("keychain") == "Hotspot\n")
    }

    @Test func forgetRefusesWhenItCouldStrandTheMac() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        try box.touch("up")
        try box.write("ssid", "Dom")
        try box.write("pref", "Dom\nHotspot")
        // The lab's network is not remembered.
        var r = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Hotspot"]))
        #expect(r.exitCode == ScriptCode.wifiRefused && r.stderrText.contains("nie jest zapamiętana"), "\(r.stderrText)")
        // The name is hidden and the app reaches the iMac over Wi‑Fi.
        try box.write("pref", "Szkoła\nHotspot")
        try box.write("ssid", "<redacted>")
        try box.write("route", "en1")
        r = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Hotspot"]))
        #expect(r.exitCode == ScriptCode.wifiRefused && r.stderrText.contains("ukrywa"), "\(r.stderrText)")
        #expect(!box.read("log").contains("remove "), "\(box.read("log"))")
        // Hidden, but over a wire: the others go.
        try box.write("route", "en0")
        r = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Hotspot"]))
        #expect(r.exitCode == 0 && box.read("pref") == "Szkoła\n", "\(r.stdoutText)\(r.stderrText)")
    }

    /// An imacNN.local name often resolves to IPv6 link-local, so SSH_CLIENT is then e.g. fe80::…%en0: macOS route
    /// needs -inet6 for it (przegląd LAB-07).
    @Test func managementOverIPv6() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        try box.touch("up")
        try box.write("ssid", "<redacted>")
        try box.write("pref", "Szkoła\nHotspot")
        try box.write("route", "en0")
        for client in ["fe80::1c2b:3a4d:5e6f:7081%en0", "2001:db8::5", "::ffff:10.0.0.5", "10.0.0.5"] {
            let r = await box.run(RemoteScript(Scripts.wifiStatusLines), password: "", client: client)
            #expect(WiFiState(info: Self.keys(r)).management == .other, "\(client): \(r.stdoutText)")
        }
        try box.write("route", "en1")
        let overWiFi = await box.run(RemoteScript(Scripts.wifiStatusLines), password: "", client: "fe80::1%en1")
        #expect(WiFiState(info: Self.keys(overWiFi)).management == .wifi, "\(overWiFi.stdoutText)")
        // Hidden name, wired over IPv6: the others go (as over IPv4).
        try box.write("route", "en0")
        let r = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Hotspot"]), client: "fe80::1%en0")
        #expect(r.exitCode == 0 && box.read("pref") == "Szkoła\n", "\(r.stdoutText)\(r.stderrText)")
    }

    /// The same with the real route of this Mac (read-only lookups of loopback addresses).
    @Test func managementWithTheRealRouteCommand() async {
        for client in ["127.0.0.1", "::1", "fe80::1%lo0", "::ffff:127.0.0.1"] {
            let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c",
                                                          Scripts.wifiFunctions + "\ncmcr_wifi_mgmt lo0"],
                                            environment: ["SSH_CLIENT": "\(client) 50000 22", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
            #expect(r.stdoutText == "wifi\n", "\(client): \(r.stdoutText)\(r.stderrText)")
        }
    }

    @Test func forgetSaysWhenTheCurrentNameIsHidden() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        try box.touch("up")
        try box.write("ssid", "<redacted>")
        try box.write("pref", "Szkoła\nDom")
        let r = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Dom"]), password: "haslo")
        #expect(r.exitCode == 0 && r.stdoutText.contains("macOS ukrywa nazwę sieci, z którą iMac jest teraz połączony"),
                "\(r.stdoutText)\(r.stderrText)")
        try box.write("ssid", "Szkoła")
        try box.write("pref", "Szkoła\nDom")
        let known = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Dom"]))
        #expect(known.exitCode == 0 && !known.stdoutText.contains("ukrywa"), "\(known.stdoutText)")
    }

    @Test func forgetReportsAFailedRemoval() async throws {
        let box = try Box()
        defer { box.remove() }
        try #require(await box.guardFakes(), "atrapy nieaktywne – test przerwany")
        try box.write("pref", "Szkoła\nDom")
        try box.touch("remove.fail")
        let r = await box.run(Scripts.wifiForgetOthers(lab: "Szkoła", networks: ["Dom"]))
        #expect(r.exitCode == 1 && r.stdoutText.contains("✘ „Dom” – nie udało się"), "\(r.stdoutText)")
        #expect(!box.read("log").contains("security"))
    }
}
