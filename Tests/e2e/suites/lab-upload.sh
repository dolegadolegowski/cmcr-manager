# shellcheck shell=bash
# Uploads (lab request „upload”): the archive goes over ssh on stdin into a private folder /tmp/cmcr-up-XXXXXXXX
# (0700, archive 0600) with an exact byte counter; the Mac keeps it only when every byte arrived. cmcrctl prints
# „✔ Wysłano … w … (… MB/s)” per Mac, and on a terminal a live status line (off with --no-progress, never in pipes).
# Sourced by Tests/e2e/run.sh (helpers and $WORK $CTL $PASSWORD $ME $PORT come from there). Own config folder, so
# later suites see the original configuration.

UP="$WORK/cfg-upload"
mkdir -p "$UP/local/all" "$WORK/remote/upload"
cp "$WORK/config/settings.json" "$WORK/config/hosts.json" "$UP/"
python3 - "$UP/settings.json" "$UP/local" "$WORK/remote/upload" <<'PY'
import json, sys
p = sys.argv[1]; s = json.load(open(p)); s["localFolder"] = sys.argv[2]; s["sharedFolder"] = sys.argv[3]
json.dump(s, open(p, "w"))
PY
up() { CMCR_CONFIG_DIR="$UP" "$CTL" "$@" 2>&1; }
uppw() { CMCR_CONFIG_DIR="$UP" CMCR_PASSWORD="$PASSWORD" "$CTL" "$@" 2>&1; }
# The upload folder of the last unpacked archive (the fake tar logs it).
up_dir() { sed -n 's|^tar-mode [0-7]* \(/tmp/cmcr-up-[0-9a-f]*\)/payload.tar$|\1|p' "$WORK/tar.mode" 2>/dev/null | tail -1; }
up_folders() { ls -d /tmp/cmcr-up-* 2>/dev/null | sort; }

section "Wysyłanie: ssh z licznikiem bajtów, prywatny folder w /tmp (lab upload)"
head -c 8388608 /dev/urandom > "$UP/local/all/duzy.bin"
: > "$WORK/tar.mode"
out="$(uppw push 1 --root)"; code=$?
expect_code "push: kod 0" "$code" 0 "$out"
expect "push: podsumowanie wysyłania z prędkością" "$out" "→ Wysyłanie 8,4 MB…" "✔ Wysłano 8,4 MB w " " MB/s)" \
  "→ Rozpakowywanie na komputerze…"
expect_not "push: bez powrotu karetki w potoku" "$out" $'\r'
expect_not "push: bez sekwencji sterujących w potoku" "$out" $'\033'
cmp -s "$UP/local/all/duzy.bin" "$WORK/remote/upload/duzy.bin" && pass "push: plik dotarł bajt w bajt" \
  || fail "push: plik różni się lub go brak" "$(ls -la "$WORK/remote/upload" 2>&1)"
expect "push: archiwum 0600 w folderze /tmp/cmcr-up-…/" "$(cat "$WORK/tar.mode")" "tar-mode 600 /tmp/cmcr-up-" "/payload.tar"
expect "push: folder wysyłania 0700" "$(cat "$WORK/tar.mode")" "tar-dir-mode 700 /tmp/cmcr-up-"
dir="$(up_dir)"
[ -n "$dir" ] && [ ! -e "$dir" ] && pass "push: folder wysyłania usunięty po rozpakowaniu" \
  || fail "push: folder wysyłania został (${dir:-?})" "$(ls -la "$dir" 2>&1)"

section "Instalacja: wysyłanie z podsumowaniem, potem instalator (lab upload)"
: > "$WORK/tar.mode"
cp "$UP/local/all/duzy.bin" "$WORK/lab-upload.pkg"
clear_fakelog
out="$(uppw install "$WORK/lab-upload.pkg" 1 --allow-unsigned)"
expect "install: podsumowanie, potem instalowanie" "$out" "→ Wysyłanie instalatorów 8,4 MB…" "✔ Wysłano 8,4 MB w " \
  "→ Instalowanie…"
expect "install: instalator dostał przesłany pakiet" "$(fakelog)" "installer " "lab-upload.pkg"
dir="$(up_dir)"
[ -n "$dir" ] && [ ! -e "$dir" ] && pass "install: folder wysyłania usunięty" || fail "install: został ${dir:-?}" "$out"
rm -f "$WORK/lab-upload.pkg"

section "Przerwane wysyłanie nie zostawia niepełnego archiwum (lab upload)"
head -c 16777216 /dev/urandom > "$UP/local/all/duzy.bin"
rm -f "$WORK/remote/upload/duzy.bin"
: > "$WORK/tar.mode"
before="$(up_folders)"
CMCR_CONFIG_DIR="$UP" CMCR_PASSWORD="$PASSWORD" CMCR_TEST_UPLOAD_BPS=2000000 "$CTL" push 1 --root >"$WORK/up-int.out" 2>&1 &
pid=$!
new=""
for _ in $(seq 1 100); do
  new="$(comm -13 <(printf '%s\n' "$before") <(up_folders) | head -1)"
  [ -n "$new" ] && break
  sleep 0.1
done
sleep 1.5
kill -INT "$pid" 2>/dev/null
wait "$pid"; code=$?
out="$(cat "$WORK/up-int.out")"
expect_code "przerwane: kod 130" "$code" 130 "$out"
expect_not "przerwane: bez podsumowania wysyłania" "$out" "✔ Wysłano"
[ -n "$new" ] && pass "przerwane: wysyłanie trwało (folder ${new##*/})" || fail "przerwane: nie widać folderu wysyłania" "$out"
for _ in $(seq 1 30); do [ -n "$new" ] && [ -e "$new" ] || break; sleep 0.1; done
[ -n "$new" ] && [ ! -e "$new" ] && pass "przerwane: niepełne archiwum usunięte z /tmp" \
  || fail "przerwane: zostało ${new:-?}" "$(ls -la "$new" 2>&1)"
[ ! -s "$WORK/tar.mode" ] && [ ! -e "$WORK/remote/upload/duzy.bin" ] && pass "przerwane: nic nie rozpakowano" \
  || fail "przerwane: coś rozpakowano" "$(cat "$WORK/tar.mode")"

section "Niezaufany klucz: nic nie zostaje wysłane (lab upload)"
mkdir -p "$UP/untrusted" "$WORK/mux-upload"
cp "$UP/hosts.json" "$UP/untrusted/"
: > "$UP/untrusted/known_hosts"
python3 - "$UP/settings.json" "$UP/untrusted/settings.json" "$UP/untrusted/known_hosts" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); s["extraSSHOptions"] = "UserKnownHostsFile=" + sys.argv[3]
json.dump(s, open(sys.argv[2], "w"))
PY
before="$(up_folders)"
out="$(CMCR_CONFIG_DIR="$UP/untrusted" CMCR_SSH_CONTROL_DIR="$WORK/mux-upload" CMCR_PASSWORD="$PASSWORD" "$CTL" push 1 --root 2>&1)"
expect "niezaufany: odmowa przed logowaniem" "$out" "nie jest jeszcze zaufany"
expect_not "niezaufany: nic nie wysłano" "$out" "✔ Wysłano"
[ "$before" = "$(up_folders)" ] && pass "niezaufany: brak folderu wysyłania" || fail "niezaufany: powstał folder" "$(up_folders)"

section "cmcrctl: wiersz postępu w terminalu, --no-progress (lab upload)"
head -c 8388608 /dev/urandom > "$UP/local/all/duzy.bin"
# script(1) gives cmcrctl a terminal; the debug-only rate limit makes the 8 MB last about 2 s (several redraws).
CMCR_CONFIG_DIR="$UP" CMCR_PASSWORD="$PASSWORD" CMCR_TEST_UPLOAD_BPS=4000000 \
  script -q "$WORK/up-tty.out" "$CTL" push 1 --root --yes </dev/null >/dev/null 2>&1
out="$(cat "$WORK/up-tty.out")"
expect "terminal: wiersz postępu z bajtami, prędkością i czasem" "$out" "↑ imac01  " " z 8,4 MB (" "%)" " MB/s" "ok. "
expect "terminal: wiersz czyszczony przed innym wyjściem" "$out" $'\r\033[K'
expect "terminal: podsumowanie zostaje" "$out" "✔ Wysłano 8,4 MB w "
CMCR_CONFIG_DIR="$UP" CMCR_PASSWORD="$PASSWORD" CMCR_TEST_UPLOAD_BPS=4000000 \
  script -q "$WORK/up-tty2.out" "$CTL" push 1 --root --yes --no-progress </dev/null >/dev/null 2>&1
out="$(cat "$WORK/up-tty2.out")"
expect_not "--no-progress: bez wiersza postępu" "$out" "↑ imac01"
expect_not "--no-progress: bez sekwencji czyszczenia" "$out" $'\033[K'
expect "--no-progress: podsumowanie zostaje" "$out" "✔ Wysłano 8,4 MB w "
out="$(CMCR_CONFIG_DIR="$UP" CMCR_PASSWORD="$PASSWORD" CMCR_TEST_UPLOAD_BPS=4000000 "$CTL" push 1 --root 2>&1 | cat)"
expect_not "potok: bez wiersza postępu" "$out" "↑ imac01"
expect "potok: tylko podsumowanie" "$out" "✔ Wysłano 8,4 MB w "
out="$(up install "$WORK/nie-ma.pkg" 1 --no-progress)"; code=$?
expect_code "install: --no-progress przyjęte (dalej błąd braku pliku)" "$code" 2 "$out"
expect "install: --no-progress nie jest nieznaną opcją" "$out" "Brak pliku"
out="$(up screen-agent status 1 --no-progress --bogus)"; code=$?
expect_code "screen-agent: nieznana opcja nadal odrzucana" "$code" 2 "$out"
rm -f "$UP/local/all/duzy.bin" "$WORK/remote/upload/duzy.bin"
