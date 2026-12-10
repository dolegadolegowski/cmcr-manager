import Foundation

extension ScriptCode {
    /// `Scripts.wifiForgetOthers` removed nothing because it would not be safe (see `WiFiForgetPlan`).
    public static let wifiRefused: Int32 = 10
}

/// Wi‑Fi of the iMacs (README › Sieć Wi‑Fi). Nothing here switches the current connection, joins a network, changes
/// who may change networks or turns on extra logging (`ipconfig setverbose`): the only change is forgetting remembered
/// networks the teacher confirmed.
extension Scripts {
    /// Shell functions shared by the status probe, the check and the removal. Read-only, no sudo except
    /// `cmcr_wifi_ssid_root`, which is used only when the administrator's password came with the script or sudo needs
    /// none (NOPASSWD rule).
    static let wifiFunctions = #"""
    cmcr_hex() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }
    # The Wi-Fi device by its hardware port name: an iMac with Ethernet has it on en1, not en0.
    cmcr_wifi_dev() {
      networksetup -listallhardwareports 2>/dev/null | awk '
        /^Hardware Port: (Wi-Fi|AirPort)$/ {f = 1; next}
        /^Hardware Port:/ {f = 0}
        f && /^Device:/ {print $2; exit}'
    }
    # Remembered networks, one per line (macOS lists them tab-indented under a header).
    cmcr_wifi_pref() { networksetup -listpreferredwirelessnetworks "$1" 2>/dev/null | awk 'sub(/^\t/, "")'; }
    cmcr_wifi_up() { ifconfig "$1" 2>/dev/null | grep -q 'status: active'; }
    # The current network without root into WIFI_SSID/WIFI_SRC. macOS 15 and later hide it from an SSH session
    # (ipconfig prints <redacted>, networksetup says it is not associated): then nothing, status 1.
    cmcr_wifi_ssid() {
      local s
      s="$(ipconfig getsummary "$1" 2>/dev/null | sed -n 's/^ *SSID : //p' | head -n 1)"
      if [ -n "$s" ] && [ "$s" != "<redacted>" ]; then WIFI_SSID="$s"; WIFI_SRC=ipconfig; return 0; fi
      s="$(networksetup -getairportnetwork "$1" 2>/dev/null | sed -n 's/^Current Wi-Fi Network: //p' | head -n 1)"
      if [ -n "$s" ]; then WIFI_SSID="$s"; WIFI_SRC=networksetup; return 0; fi
      return 1
    }
    # The same as root (wdutil), only when the administrator's password came with the script or sudo needs none
    # (a NOPASSWD rule, setup --sudo-nopasswd) – as asroot itself. Never in the periodic status (cmcr_wifi_probe 0).
    cmcr_wifi_ssid_root() {
      local s
      [ "$(id -u)" -eq 0 ] || [ -n "$CMCR_PW" ] || sudo -n true 2>/dev/null || return 1
      s="$(asroot wdutil info 2>/dev/null | sed -n 's/^ *SSID *: //p' | head -n 1)"
      if [ -n "$s" ] && [ "$s" != "<redacted>" ]; then WIFI_SSID="$s"; WIFI_SRC=wdutil; return 0; fi
      return 1
    }
    # How the app reaches this iMac: the interface of the route back to the SSH client. An imacNN.local name often
    # resolves to IPv6 link-local (SSH_CLIENT fe80::…%en0): route takes an IPv6 address only with -inet6
    # (scope included); an IPv4-mapped one (::ffff:10.0.0.5) is looked up as IPv4.
    cmcr_wifi_mgmt() {
      local c="${SSH_CLIENT%% *}" f="" i
      if [ -z "$c" ] || [ -z "$1" ]; then echo unknown; return; fi
      case "$c" in
        ::ffff:*.*|::FFFF:*.*) c="${c##*:}" ;;
        *:*) f=-inet6 ;;
      esac
      i="$(route -n get ${f:+"$f"} "$c" 2>/dev/null | awk '/interface:/ {print $2; exit}')"
      if [ -z "$i" ]; then echo unknown; elif [ "$i" = "$1" ]; then echo wifi; else echo other; fi
    }
    # wifi_* lines (WiFiState). $1 = 1: try root for a hidden name.
    cmcr_wifi_probe() {
      local D P L p out=""
      D="$(cmcr_wifi_dev)"
      echo "wifi_dev=$D"
      [ -n "$D" ] || return 0
      case "$(networksetup -getairportpower "$D" 2>/dev/null)" in *": On"*) P=on ;; *": Off"*) P=off ;; *) P="" ;; esac
      echo "wifi_power=$P"
      if cmcr_wifi_up "$D"; then L=up; else L=down; fi
      echo "wifi_link=$L"
      WIFI_SSID=""; WIFI_SRC=""
      if [ "$L" != up ]; then
        echo "wifi_ssid=none"
      elif cmcr_wifi_ssid "$D" || { [ "${1:-0}" = 1 ] && cmcr_wifi_ssid_root; }; then
        echo "wifi_ssid_hex=$(cmcr_hex "$WIFI_SSID")"
        echo "wifi_ssid_src=$WIFI_SRC"
      else
        echo "wifi_ssid=hidden"
      fi
      while IFS= read -r p; do
        [ -n "$p" ] && out="$out${out:+,}$(cmcr_hex "$p")"
      done < <(cmcr_wifi_pref "$D")
      echo "wifi_pref_hex=$out"
      echo "wifi_mgmt=$(cmcr_wifi_mgmt "$D")"
    }
    """#

    /// The part of `Scripts.status()` that reports Wi‑Fi: no sudo, no privacy prompt, well under a second.
    static var wifiStatusLines: String { wifiFunctions + "\ncmcr_wifi_probe 0" }

    /// Wi‑Fi of one iMac on demand (`cmcrctl wifi`, „Sprawdź Wi‑Fi” in the app): the status keys, and when macOS hides
    /// the network's name and the administrator's password is stored (or sudo needs none), the name read as root
    /// (wdutil). Changes nothing.
    public static func wifiCheck() -> RemoteScript {
        RemoteScript(wifiFunctions + "\ncmcr_wifi_probe 1\nexit 0\n")
    }

    /// „Zapomnij inne sieci Wi‑Fi…”: removes `networks` (those the teacher confirmed) from the remembered networks,
    /// with their passwords in the System keychain. Runs as the administrator – the route back to the app is known only
    /// in the SSH session – and uses sudo for the removal itself. On the iMac, before anything is removed, the rules of
    /// `WiFiForgetPlan` are checked again on fresh data: exit `ScriptCode.wifiRefused` when the lab's network is not
    /// remembered or when the current network's name is hidden while the app reaches the iMac over Wi‑Fi (or it is not
    /// known how); the lab's network is never removed, nor the network the iMac is connected to when its name is known
    /// (hidden with a wired connection to the app: said in the output, it may be among the removed ones).
    public static func wifiForgetOthers(lab: String, networks: [String]) -> RemoteScript {
        RemoteScript(#"""
        LAB=\#(shQuote(lab))
        NETS=(\#(networks.map(shQuote).joined(separator: " ")))
        \#(wifiFunctions)
        if [ "$(id -u)" -ne 0 ] && [ -z "$CMCR_PW" ] && ! sudo -n true 2>/dev/null; then
          echo "Brak hasła administratora – zapisz je w Konfiguracji (wymagane do sudo)." >&2; exit 91
        fi
        D="$(cmcr_wifi_dev)"
        [ -n "$D" ] || { echo "✘ Ten iMac nie ma karty Wi-Fi – nic nie usunięto." >&2; exit \#(ScriptCode.wifiRefused); }
        PREF=()
        cmcr_load_pref() { local p; PREF=(); while IFS= read -r p; do PREF+=("$p"); done < <(cmcr_wifi_pref "$D"); }
        cmcr_in_pref() { local x; for x in "${PREF[@]}"; do [ "$x" = "$1" ] && return 0; done; return 1; }
        cmcr_load_pref
        if [ -z "$LAB" ] || ! cmcr_in_pref "$LAB"; then
          echo "✘ Sieć pracowni „$LAB” nie jest zapamiętana na tym iMacu – nic nie usunięto (iMac zostałby bez sieci Wi-Fi). Połącz go z nią raz przy komputerze." >&2
          exit \#(ScriptCode.wifiRefused)
        fi
        MGMT="$(cmcr_wifi_mgmt "$D")"
        CUR=""
        if cmcr_wifi_up "$D"; then
          WIFI_SSID=""
          if cmcr_wifi_ssid "$D" || cmcr_wifi_ssid_root; then
            CUR="$WIFI_SSID"
          elif [ "$MGMT" != other ]; then
            echo "✘ macOS ukrywa nazwę sieci, z którą iMac jest teraz połączony, a z aplikacją łączy się on przez Wi-Fi (albo nie wiadomo jak) – nic nie usunięto, bo zapomnienie tej sieci mogłoby odciąć iMaca. Zrób to przy komputerze." >&2
            exit \#(ScriptCode.wifiRefused)
          else
            echo "• macOS ukrywa nazwę sieci, z którą iMac jest teraz połączony – jeśli to jedna z usuwanych, iMac się od niej rozłączy (z aplikacją łączy się przewodowo)"
          fi
        fi
        removed=0; failed=0
        for S in "${NETS[@]}"; do
          if [ "$S" = "$LAB" ]; then echo "• „$S” – sieć pracowni, zostaje"; continue; fi
          if ! cmcr_in_pref "$S"; then echo "• „$S” – nie jest już zapamiętana"; continue; fi
          if [ -n "$CUR" ] && [ "$S" = "$CUR" ]; then
            echo "• „$S” – zostaje: iMac jest z nią teraz połączony (zapomnij ją przy komputerze)"; continue
          fi
          asroot networksetup -removepreferredwirelessnetwork "$D" "$S" >/dev/null 2>&1
          cmcr_load_pref
          if cmcr_in_pref "$S"; then
            echo "✘ „$S” – nie udało się zapomnieć tej sieci"; failed=$((failed + 1)); continue
          fi
          # Its password in the System keychain („AirPort network password”, account = the network's name).
          k=0
          while [ $k -lt 5 ] && asroot security delete-generic-password -D "AirPort network password" -a "$S" \
                /Library/Keychains/System.keychain >/dev/null 2>&1; do k=$((k + 1)); done
          if [ $k -gt 0 ]; then echo "✔ „$S” – zapomniana razem z zapisanym hasłem"; else echo "✔ „$S” – zapomniana"; fi
          removed=$((removed + 1))
        done
        [ $failed -eq 0 ]
        """#)
    }
}
