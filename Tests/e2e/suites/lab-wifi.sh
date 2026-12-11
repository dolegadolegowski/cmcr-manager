# shellcheck shell=bash
# Wi‑Fi of the iMacs (README › Sieć Wi‑Fi): the wifi_* keys of the status, `cmcrctl wifi` against the lab's network
# and „Zapomnij inne sieci Wi‑Fi” (`cmcrctl wifi forget-others`). Sourced by Tests/e2e/run.sh. The Wi‑Fi port, its
# networks and the System keychain are the synthetic fakes of fakes.sh (files in $WORK/wifi); this Mac's own Wi‑Fi is
# hidden from the scripts. Own config folder, so later suites see the original configuration.

WF="$WORK/cfg-wifi"
WIFI="$WORK/wifi"
mkdir -p "$WF"
cp "$WORK/config/settings.json" "$WORK/config/hosts.json" "$WF/"
wf() { CMCR_CONFIG_DIR="$WF" "$CTL" "$@" 2>&1; }
wfpw() { CMCR_CONFIG_DIR="$WF" CMCR_PASSWORD="$PASSWORD" "$CTL" "$@" 2>&1; }
# At a terminal, answering $WF_ANSWER after the question (see p2-cli.sh).
wf_tty() {
  (sleep 1; printf '%s\n' "${WF_ANSWER:-n}"; sleep 2) | CMCR_CONFIG_DIR="$WF" CMCR_PASSWORD="$PASSWORD" \
    script -q /dev/null "$CTL" "$@" 2>&1
}
hex() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }
wifi_reset() { # wifi_reset SSID MGMT – a fresh Wi‑Fi port en1 connected to SSID (empty: not connected)
  rm -rf "$WIFI"; mkdir -p "$WIFI"
  echo en1 > "$WIFI/device"
  [ -n "$1" ] && printf '%s\n' "$1" > "$WIFI/ssid"
  echo "$2" > "$WIFI/mgmt"
  printf 'Szkoła\nHotspot Ani\nDom, 2\n' > "$WIFI/preferred"
  printf 'Dom, 2\nHotspot Ani\n' > "$WIFI/keychain"
}

section "Wi‑Fi – atrapy"
w_guard="$(ctlpw exec 'type networksetup ipconfig ifconfig route wdutil security 2>&1 | grep -c "is a function"' 1 | tail -1)"
w_guard_root="$(ctlpw exec 'type networksetup ipconfig ifconfig route wdutil security 2>&1 | grep -c "is a function"' 1 --root | tail -1)"
if [ "$w_guard" != 6 ] || [ "$w_guard_root" != 6 ]; then
  fail "atrapy Wi‑Fi nieaktywne – pomijam zestaw (wynik: $w_guard / $w_guard_root)"
else
pass "atrapy Wi‑Fi aktywne (także w trybie root)"
# The route back to the app comes from the Wi‑Fi fake even with later fakes of route (speed test) defined after it.
wifi_reset "Szkoła" wifi
out="$(ctlpw exec 'route -n get 10.0.0.5' 1 | tail -1)"
expect "atrapa route: trasa do aplikacji przez Wi‑Fi (en1)" "$out" "interface: en1"

section "Wi‑Fi – stan"
rm -rf "$WIFI"
out="$(wf status 1 --json)"
expect "status --json: bez karty Wi‑Fi (Wi‑Fi tego Maca ukryte przed testami)" "$out" '"wifi_dev" : ""'
expect_not "status --json: bez innych kluczy Wi‑Fi" "$out" '"wifi_pref_hex"'
out="$(wf wifi 1 --lab Szkoła)"; code=$?
expect "wifi: brak karty Wi‑Fi" "$out" "imac01: Wi‑Fi: brak karty Wi‑Fi"
expect_code "wifi: bez karty – kod 0" "$code" 0 "$out"

wifi_reset "Szkoła" other
out="$(wf status 1 --json)"
expect "status --json: karta en1, sieć i zapamiętane sieci (hex)" "$out" '"wifi_dev" : "en1"' \
  "\"wifi_ssid_hex\" : \"$(hex Szkoła)\"" '"wifi_ssid_src" : "ipconfig"' \
  "\"wifi_pref_hex\" : \"$(hex Szkoła),$(hex 'Hotspot Ani'),$(hex 'Dom, 2')\"" '"wifi_mgmt" : "other"'
out="$(wf wifi 1 --lab Szkoła)"; code=$?
expect "wifi: sieć pracowni" "$out" "● imac01: Wi‑Fi „Szkoła” ✔ sieć pracowni (połączenie z aplikacją: przewodowe (np. Ethernet))" \
  "zapamiętane: „Szkoła”, „Hotspot Ani”*, „Dom, 2”*"
expect_code "wifi: sieć pracowni – kod 0" "$code" 0 "$out"
out="$(wf wifi show 1 --lab szkoła)"; code=$?
expect "wifi: wielkość liter ma znaczenie" "$out" "⚠ imac01: Wi‑Fi „Szkoła” – inna sieć niż sieć pracowni „szkoła”" \
  "sieć pracowni „szkoła” nie jest zapamiętana"
expect_code "wifi: inna sieć – kod 1" "$code" 1 "$out"
out="$(wf wifi 1)"; code=$?
expect "wifi: bez ustawionej sieci pracowni – tylko stan" "$out" "nie jest ustawiona" "● imac01: Wi‑Fi „Szkoła”"
expect_code "wifi: bez sieci pracowni – kod 0" "$code" 0 "$out"
# The setting from the app (settings.json) is the default for --lab.
python3 - "$WF/settings.json" <<'PY'
import json, sys
p = sys.argv[1]; s = json.load(open(p)); s["labWiFi"] = "Szkoła"; json.dump(s, open(p, "w"), ensure_ascii=False)
PY
echo "Hotspot Ani" > "$WIFI/ssid"; echo wifi > "$WIFI/mgmt"
out="$(wf wifi 1)"; code=$?
expect "wifi: sieć pracowni z Ustawień, iMac w innej sieci" "$out" \
  "⚠ imac01: Wi‑Fi „Hotspot Ani” – inna sieć niż sieć pracowni „Szkoła” (połączenie z aplikacją: Wi‑Fi)"
expect_code "wifi: inna sieć – kod 1" "$code" 1 "$out"

section "Wi‑Fi – nazwa ukryta przez macOS"
wifi_reset "<redacted>" wifi
clear_fakelog
out="$(wf wifi 1)"; code=$?
expect "wifi: bez hasła – nazwa nieznana" "$out" "imac01: Wi‑Fi: nieznana (macOS ukrywa nazwę sieci)"
expect_code "wifi: nieznana nazwa to nie błąd" "$code" 0 "$out"
expect_not "wifi: bez hasła – bez sudo" "$(fakelog)" "wdutil"
echo "Szkoła" > "$WIFI/ssid.root"
out="$(wfpw wifi 1)"
expect "wifi: z hasłem – nazwa odczytana jako root" "$out" "● imac01: Wi‑Fi „Szkoła” ✔ sieć pracowni"
expect "wifi: wdutil przez sudo" "$(fakelog)" "sudo wdutil info"
clear_fakelog
out="$(wfpw status 1 --json)"
expect "status: okresowy stan nigdy nie używa sudo" "$out" '"wifi_ssid" : "hidden"'
expect_not "status: bez wdutil" "$(fakelog)" "wdutil"

# sudo without a password (setup --sudo-nopasswd) and no password stored: the name is read as root too (przegląd LAB-08).
wifi_reset "<redacted>" wifi
echo "Hotspot Ani" > "$WIFI/ssid.root"
: > "$WIFI/sudo.nopasswd"
clear_fakelog
out="$(wf wifi 1)"
expect "wifi: sudo bez hasła – nazwa odczytana jako root" "$out" \
  "⚠ imac01: Wi‑Fi „Hotspot Ani” – inna sieć niż sieć pracowni „Szkoła” (połączenie z aplikacją: Wi‑Fi)"
expect "wifi: sudo bez hasła – wdutil przez sudo" "$(fakelog)" "sudo(nopasswd) wdutil info"
out="$(wf wifi forget-others 1 --yes)"; code=$?
expect_code "forget-others: sudo bez hasła, nazwa odczytana jako root – kod 0" "$code" 0 "$out"
expect "forget-others: sudo bez hasła – bieżąca sieć zostaje" "$out" "zostaje „Hotspot Ani” – iMac jest z nią teraz połączony"
[ "$(cat "$WIFI/preferred")" = "$(printf 'Szkoła\nHotspot Ani')" ] && pass "forget-others: sudo bez hasła – zapomniano tylko inną sieć" \
  || fail "forget-others: sudo bez hasła – zapamiętane sieci" "$(cat "$WIFI/preferred")"
rm -f "$WIFI/sudo.nopasswd"

# An imacNN.local name over IPv6 link-local: the route back to the app is still found (przegląd LAB-07).
wifi_reset "<redacted>" other
echo "fe80::1c2b:3a4d:5e6f:7081%en0" > "$WIFI/ssh-client"
out="$(wf wifi 1)"
expect "wifi: SSH przez IPv6 – połączenie przewodowe rozpoznane" "$out" "(połączenie z aplikacją: przewodowe (np. Ethernet))"
echo wifi > "$WIFI/mgmt"
out="$(wf wifi 1)"
expect "wifi: SSH przez IPv6 – połączenie przez Wi‑Fi rozpoznane" "$out" "(połączenie z aplikacją: Wi‑Fi)"
echo other > "$WIFI/mgmt"
out="$(wfpw wifi forget-others 1 --yes)"; code=$?
expect_code "forget-others: SSH przez IPv6, nazwa ukryta, połączenie przewodowe – kod 0" "$code" 0 "$out"
[ "$(cat "$WIFI/preferred")" = "Szkoła" ] && pass "forget-others: SSH przez IPv6 – została tylko sieć pracowni" \
  || fail "forget-others: SSH przez IPv6 – zapamiętane sieci" "$(cat "$WIFI/preferred")"
rm -f "$WIFI/ssh-client"

section "Wi‑Fi – zapomnij inne sieci"
wifi_reset "Szkoła" other
clear_fakelog
out="$(wfpw wifi forget-others 1 --dry-run)"; code=$?
expect "forget-others --dry-run: lista" "$out" "imac01: zapomni: „Hotspot Ani”, „Dom, 2”"
expect_code "forget-others --dry-run: kod 0" "$code" 0 "$out"
[ "$(cat "$WIFI/preferred")" = "$(printf 'Szkoła\nHotspot Ani\nDom, 2')" ] && pass "forget-others --dry-run: nic nie usunięto" \
  || fail "forget-others --dry-run: zmieniono sieci" "$(cat "$WIFI/preferred")"
out="$(wfpw wifi forget-others 1 </dev/null)"; code=$?
expect "forget-others: bez terminala wymaga --yes" "$out" "dodaj --yes"
expect_code "forget-others: bez --yes – kod 2" "$code" 2 "$out"
out="$(wfpw wifi forget-others --yes </dev/null)"; code=$?
expect_code "forget-others: bez KOMP w skrypcie – kod 2" "$code" 2 "$out"
out="$(CMCR_CONFIG_DIR="$WORK/config" CMCR_PASSWORD="$PASSWORD" "$CTL" wifi forget-others 1 --yes 2>&1)"; code=$?
expect "forget-others: bez sieci pracowni – odmowa" "$out" "Nie ustawiono sieci Wi‑Fi pracowni"
expect_code "forget-others: bez sieci pracowni – kod 2" "$code" 2 "$out"
WF_ANSWER=n out="$(wf_tty wifi forget-others 1)"
expect "forget-others: pytanie w terminalu z listą" "$out" "zapomni: „Hotspot Ani”, „Dom, 2”" "Zapomnieć te sieci Wi‑Fi" "Przerwano"
expect_not "forget-others: odpowiedź „n” – nic nie usunięto" "$(fakelog)" "removepreferredwirelessnetwork"

# Connected to the student's hotspot over Wi‑Fi: the hotspot stays (the iMac's way to the app), the rest goes.
echo "Hotspot Ani" > "$WIFI/ssid"; echo wifi > "$WIFI/mgmt"
clear_fakelog
out="$(wfpw wifi forget-others 1 --yes)"; code=$?
expect_code "forget-others --yes: kod 0" "$code" 0 "$out"
expect "forget-others: bieżąca sieć zostaje, inne zapomniane z hasłem" "$out" \
  "zostaje „Hotspot Ani” – iMac jest z nią teraz połączony" "✔ „Dom, 2” – zapomniana razem z zapisanym hasłem"
[ "$(cat "$WIFI/preferred")" = "$(printf 'Szkoła\nHotspot Ani')" ] && pass "forget-others: zostały sieć pracowni i bieżąca" \
  || fail "forget-others: zapamiętane sieci" "$(cat "$WIFI/preferred")"
[ "$(cat "$WIFI/keychain")" = "Hotspot Ani" ] && pass "forget-others: usunięto tylko hasło zapomnianej sieci" \
  || fail "forget-others: pęk kluczy" "$(cat "$WIFI/keychain")"
expect "forget-others: usuwanie przez sudo" "$(fakelog)" "sudo networksetup -removepreferredwirelessnetwork en1 Dom, 2"
expect_not "forget-others: sieć pracowni nietknięta" "$(fakelog)" "removepreferredwirelessnetwork en1 Szkoła"
expect "forget-others: zapisane w dzienniku działań" "$(cat "$WF/actions.log" 2>/dev/null)" "cmcrctl wifi forget-others"

# Hidden name and Wi‑Fi to the app: nothing at all.
wifi_reset "<redacted>" wifi
clear_fakelog
out="$(wfpw wifi forget-others 1 --yes)"; code=$?
expect "forget-others: nazwa ukryta, połączenie przez Wi‑Fi – odmowa" "$out" "pominięty – macOS ukrywa nazwę sieci" \
  "Nie ma czego zapominać."
expect_code "forget-others: odmowa – kod 1" "$code" 1 "$out"
expect_not "forget-others: odmowa – nic nie usunięto" "$(fakelog)" "removepreferredwirelessnetwork"
# Hidden, but wired to the app: the others go – and the current network may be one of them, which is said before the
# question and on the iMac (przegląd LAB-06).
echo other > "$WIFI/mgmt"
out="$(wfpw wifi forget-others 1 --yes)"; code=$?
expect_code "forget-others: nazwa ukryta, połączenie przewodowe – kod 0" "$code" 0 "$out"
expect "forget-others: nazwa ukryta – uwaga, że bieżąca sieć może zostać zapomniana" "$out" \
  "zapomni: „Hotspot Ani”, „Dom, 2”; uwaga: macOS ukrywa nazwę sieci, z którą iMac jest teraz połączony – jeśli to jedna z wymienionych, iMac się od niej rozłączy" \
  "• macOS ukrywa nazwę sieci, z którą iMac jest teraz połączony – jeśli to jedna z usuwanych"
[ "$(cat "$WIFI/preferred")" = "Szkoła" ] && pass "forget-others: została tylko sieć pracowni" \
  || fail "forget-others: zapamiętane sieci" "$(cat "$WIFI/preferred")"
# The lab's network not remembered: nothing.
wifi_reset "Dom, 2" other
printf 'Dom, 2\nHotspot Ani\n' > "$WIFI/preferred"
out="$(wfpw wifi forget-others 1 --yes)"; code=$?
expect "forget-others: sieć pracowni niezapamiętana – odmowa" "$out" "sieć pracowni „Szkoła” nie jest zapamiętana"
expect_code "forget-others: sieć pracowni niezapamiętana – kod 1" "$code" 1 "$out"
# A removal macOS did not do is reported.
wifi_reset "Szkoła" other
: > "$WIFI/remove.fail"
out="$(wfpw wifi forget-others 1 --yes)"; code=$?
expect "forget-others: nieudane usunięcie zgłoszone" "$out" "✘ „Hotspot Ani” – nie udało się zapomnieć tej sieci"
expect_code "forget-others: nieudane usunięcie – kod 1" "$code" 1 "$out"
expect_not "forget-others: bez przełączania sieci" "$(fakelog)" "setairport"
expect_not "forget-others: bez ipconfig setverbose" "$(fakelog)" "setverbose"
out="$(wf wifi --help)"
expect "wifi --help" "$out" "cmcrctl wifi [show] [KOMP]" "cmcrctl wifi forget-others KOMP" \
  "gdy znana jest jej nazwa (inaczej uwaga na liście)"
expect_not "wifi --help: bez obietnicy, że bieżąca sieć zawsze zostaje" "$out" "ani tej, z którą iMac jest teraz połączony"
fi
rm -rf "$WIFI"
