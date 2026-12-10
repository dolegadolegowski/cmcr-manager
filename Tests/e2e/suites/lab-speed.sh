# shellcheck shell=bash
# Speed test of the connection with the iMacs (lab update „Prędkość”): `cmcrctl speedtest` through the test sshd – the
# password line and the open input together, with and without a shared connection, a slow and a broken transfer, the
# Wi-Fi link, two measurements at once, Ctrl-C, an untrusted key, and the speed columns of `cmcrctl report`.
# Sourced by Tests/e2e/run.sh (helpers and $WORK $CTL $ME $PORT $PASSWORD come from there). The fakes are switched on
# by files in $WORK (fakes.sh, „Speed test”) and removed again here.

speed_reset() { rm -rf "$WORK/speed.slow-down" "$WORK/speed.short" "$WORK/speed.slow-up" "$WORK/speed-bin"; }
# speed_json FIELD JSON – the first host's field from `speedtest --json`.
speed_json() { printf '%s' "$2" | python3 -c 'import json,sys; v=json.load(sys.stdin)[0].get(sys.argv[1]); print("" if v is None else v)' "$1"; }
speed_reset

section "Prędkość – cmcrctl speedtest (lab-speed)"
out="$(ctl speedtest 1 --size 4)"; code=$?
expect_code "speedtest: kod 0" "$code" 0 "$out"
expect "speedtest: wynik w obie strony i opóźnienie" "$out" "● imac01: z iMaca " " Mb/s, do iMaca " "opóźnienie "
json="$(ctl speedtest 1 --size 4 --json)"; code=$?
expect_code "speedtest --json: kod 0" "$code" 0 "$json"
[ "$(speed_json bytes "$json")" = 4194304 ] && pass "speedtest --json: próbka 4 MB w każdą stronę" \
  || fail "speedtest --json: bytes" "$json"
python3 - "$json" <<'PY' && pass "speedtest --json: prędkości > 0, opóźnienie ≥ 0, online" || fail "speedtest --json: wartości" "$json"
import json, sys
r = json.loads(sys.argv[1])[0]
sys.exit(0 if r["down_mbps"] > 0 and r["up_mbps"] > 0 and r["rtt_ms"] >= 0 and r["online"] and r["message"] == "" else 1)
PY

# The password goes as the first line, the measurement's input after it, through the same stdin.
out="$(ctlpw speedtest 1 --size 1)"; code=$?
expect_code "speedtest z hasłem na stdin: kod 0" "$code" 0 "$out"
expect "speedtest z hasłem na stdin: wynik" "$out" "● imac01: z iMaca "

# Without a shared connection (ControlMaster off).
SPD="$WORK/cfg-lab-speed"
mkdir -p "$SPD"
cp "$WORK/config/hosts.json" "$SPD/"
python3 - "$WORK/config/settings.json" "$SPD/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["reuseConnections"] = False; json.dump(s, open(sys.argv[2], "w"))
PY
out="$(CMCR_CONFIG_DIR="$SPD" "$CTL" speedtest 1 --size 2 2>&1)"; code=$?
expect_code "speedtest bez współdzielonego połączenia: kod 0" "$code" 0 "$out"
expect "speedtest bez współdzielonego połączenia: wynik" "$out" "● imac01: z iMaca "

out="$("$CTL" speedtest 1 --size 1 -j 4 2>&1 >/dev/null)"
expect "speedtest -j 4: uwaga, że zawsze po jednym" "$out" "zawsze po jednym komputerze"
out="$(ctl speedtest 1 --size 0)"; code=$?
expect_code "speedtest --size 0: błędne użycie (kod 2)" "$code" 2 "$out"

section "Prędkość – wolne i przerwane połączenie"
echo 3 > "$WORK/speed.slow-down"
out="$(ctl speedtest 1 --size 4)"; code=$?
expect_code "wolne z iMaca: kod 0" "$code" 0 "$out"
expect "wolne z iMaca: oznaczone jako wolne połączenie" "$out" "– wolne połączenie"
down="$(printf '%s\n' "$out" | sed -n 's/.*z iMaca \([0-9,]*\) Mb\/s.*/\1/p' | tr , .)"
awk -v d="${down:-999}" 'BEGIN { exit !(d < 20) }' && pass "wolne z iMaca: poniżej 20 Mb/s ($down)" \
  || fail "wolne z iMaca: $down Mb/s" "$out"
speed_reset
echo 3 > "$WORK/speed.slow-up"
out="$(ctl speedtest 1 --size 4)"
up="$(printf '%s\n' "$out" | sed -n 's/.*do iMaca \([0-9,]*\) Mb\/s.*/\1/p' | tr , .)"
awk -v d="${up:-999}" 'BEGIN { exit !(d < 20) }' && pass "wolne do iMaca: poniżej 20 Mb/s ($up)" \
  || fail "wolne do iMaca: $up Mb/s" "$out"
speed_reset
: > "$WORK/speed.short"
out="$(ctl speedtest 1 --size 4)"; code=$?
expect_code "przerwany pomiar: kod 1" "$code" 1 "$out"
expect "przerwany pomiar: komunikat" "$out" "○ imac01: Pomiar przerwany – z iMaca dotarło 1000 z 4194304 bajtów."
speed_reset
out="$(ctl speedtest 99 --size 1)"; code=$?
expect_code "nieistniejący komputer: kod 1" "$code" 1 "$out"
expect "nieistniejący komputer: komunikat" "$out" "○ imac99: "

section "Prędkość – łącze Wi-Fi iMaca"
mkdir -p "$WORK/speed-bin"
cat > "$WORK/speed-bin/route" <<'SH'
#!/bin/sh
printf '   route to: default\ndestination: default\n  interface: en9\n'
SH
cat > "$WORK/speed-bin/networksetup" <<'SH'
#!/bin/sh
[ "$1" = -listallhardwareports ] || exit 1
printf '\nHardware Port: Ethernet\nDevice: en0\nEthernet Address: aa:bb:cc:00:00:01\n\nHardware Port: Wi-Fi\nDevice: en9\nEthernet Address: aa:bb:cc:00:00:09\n'
SH
cat > "$WORK/speed-bin/system_profiler" <<'SH'
#!/bin/sh
cat <<'OUT'
Wi-Fi:

      Interfaces:
        en9:
          Supported Channels: 1 (2GHz), 36 (5GHz)
          Current Network Information:
            <redacted>:
              PHY Mode: 802.11ac
              Channel: 36 (5GHz, 80MHz)
              Transmit Rate: 866
OUT
SH
chmod +x "$WORK/speed-bin/"*
out="$(ctl speedtest 1 --size 1)"
expect "Wi-Fi: pasmo i szybkość łącza iMaca" "$out" "(Wi-Fi 5 GHz, 866 Mb/s)"
speed_reset

section "Prędkość – jeden pomiar naraz, Ctrl-C"
echo 3 > "$WORK/speed.slow-down"
ctl speedtest 1 --size 4 > "$WORK/speed-first.out" &
first=$!
sleep 1
out="$(ctl speedtest 1 --size 1)"; code=$?
wait "$first"; first_code=$?
expect "drugi pomiar czeka na pierwszy" "$out" "Czekam na zakończenie innego pomiaru prędkości"
expect_code "drugi pomiar: kod 0" "$code" 0 "$out"
expect_code "pierwszy pomiar: kod 0" "$first_code" 0 "$(cat "$WORK/speed-first.out")"
# Ctrl-C in a terminal: SIGINT for the whole process group (ssh gets it too). Read-only, so cmcrctl ends at once.
set -m
"$CTL" speedtest 1 --size 3 > "$WORK/speed-int.out" 2>&1 </dev/null &
pid=$!
set +m
sleep 1.5
kill -INT -- "-$pid"
wait "$pid"; code=$?
expect_code "Ctrl-C: kod 130" "$code" 130 "$(cat "$WORK/speed-int.out")"
sleep 4
# 3 MB, or its quarters from the slow fake (still on here).
left="$(pgrep -f 'head -c (3145728|786432)' 2>/dev/null)"
[ -z "$left" ] && pass "Ctrl-C: na iMacu nie zostały procesy pomiaru" || fail "Ctrl-C: zostały procesy" "$(ps -o pid,command -p "$left")"
speed_reset

section "Prędkość – klucz niezaufany, raport CSV"
python3 - "$WORK/config/settings.json" "$SPD/settings.json" "$WORK/speed-empty-known-hosts" <<'PY'
import json, sys
# Without a shared connection: one opened earlier with the trusted key would be reused without a new check.
s = json.load(open(sys.argv[1])); s["extraSSHOptions"] = "UserKnownHostsFile=" + sys.argv[3]; s["reuseConnections"] = False
json.dump(s, open(sys.argv[2], "w"))
PY
: > "$WORK/speed-empty-known-hosts"
out="$(CMCR_CONFIG_DIR="$SPD" CMCR_PASSWORD="$PASSWORD" "$CTL" speedtest 1 --size 1 2>&1)"; code=$?
expect_code "klucz niezaufany: kod 1" "$code" 1 "$out"
expect "klucz niezaufany: odmowa przed logowaniem i rada" "$out" "nie jest jeszcze zaufany" "cmcrctl trust imac01"
out="$(ctl report)"
expect "report: kolumny prędkości" "$out" "Połączenie" "Prędkość z iMaca (Mb/s)" "Prędkość do iMaca (Mb/s)" "Opóźnienie (ms)" "Pomiar prędkości"
out="$(ctl speedtest --help)"
expect "speedtest --help: opis" "$out" "cmcrctl speedtest [KOMP] [--size MB] [--json]"
