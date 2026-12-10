# shellcheck shell=bash
# Review fixes for the upload progress (lab request „upload”, przegląd LAB-11, LAB-12): on a terminal, cmcrctl's
# status line drops a host whose upload failed or was interrupted – no frozen speed and time left while the partial
# archive is removed, and a Mac without a connection is neither „sending” nor counted in the bytes.
# Sourced by Tests/e2e/run.sh (helpers and $WORK $CTL $PASSWORD $ME $PORT come from there). Own config folder.

UPF="$WORK/cfg-upload-fix"
mkdir -p "$UPF/local/all" "$WORK/remote/upload-fix"
cp "$WORK/config/settings.json" "$WORK/config/hosts.json" "$UPF/"
python3 - "$UPF/settings.json" "$UPF/local" "$WORK/remote/upload-fix" <<'PY'
import json, sys
p = sys.argv[1]; s = json.load(open(p)); s["localFolder"] = sys.argv[2]; s["sharedFolder"] = sys.argv[3]
json.dump(s, open(p, "w"))
PY
upf_folders() { ls -d /tmp/cmcr-up-* 2>/dev/null | sort; }
# The status lines drawn in a typescript, one per line (each redraw starts with „\r\033[K”).
upf_lines() { printf '%s' "$1" | tr '\r' '\n' | grep -a '↑ '; }

section "cmcrctl: przerwane wysyłanie znika z wiersza postępu (przegląd LAB-11, LAB-12)"
head -c 16777216 /dev/urandom > "$UPF/local/all/duzy.bin"
# The cleanup of the partial archive takes 3 s (fake rm): before the fix the line kept being redrawn all that time.
echo 3 > "$WORK/slow.rm-upload"
clear_fakelog
before="$(upf_folders)"
CMCR_CONFIG_DIR="$UPF" CMCR_PASSWORD="$PASSWORD" CMCR_TEST_UPLOAD_BPS=2000000 \
  script -q "$WORK/upfix-int.out" "$CTL" push 1 --root --yes </dev/null >/dev/null 2>&1 &
spid=$!
new=""
for _ in $(seq 1 100); do
  new="$(comm -13 <(printf '%s\n' "$before") <(upf_folders) | head -1)"
  [ -n "$new" ] && break
  sleep 0.1
done
sleep 1.5
cpid="$(pgrep -P "$spid" | head -1)"
[ -n "$cpid" ] && kill -INT "$cpid" 2>/dev/null
wait "$spid"
rm -f "$WORK/slow.rm-upload"
out="$(cat "$WORK/upfix-int.out")"
[ -n "$new" ] && [ -n "$cpid" ] && pass "przerwane: wysyłanie trwało, Ctrl-C wysłane" \
  || fail "przerwane: nie widać wysyłania (${new:-brak folderu}, pid ${cpid:-?})" "$out"
expect "przerwane: przed Ctrl-C wiersz postępu" "${out%%Przerywanie*}" "↑ imac01  " " MB/s"
expect "przerwane: komunikat przerywania" "$out" "▸ Przerywanie"
expect "przerwane: sprzątanie trwało (atrapa rm)" "$(fakelog)" "rm-upload: pauza"
after="${out#*Przerywanie}"
redraws="$(upf_lines "$after" | grep -c 'imac01')"
[ "${redraws:-0}" -le 1 ] && pass "przerwane: po Ctrl-C bez zamrożonego wiersza ($redraws)" \
  || fail "przerwane: wiersz odświeżany po Ctrl-C ($redraws razy)" "$(upf_lines "$after" | tail -3)"
expect_not "przerwane: bez podsumowania wysyłania" "$out" "✔ Wysłano"

section "cmcrctl: komputer bez połączenia nie wisi w wierszu postępu (przegląd LAB-11)"
head -c 8388608 /dev/urandom > "$UPF/local/all/duzy.bin"
# imac99 cannot be reached (its name does not resolve); imac01 takes about 2 s.
CMCR_CONFIG_DIR="$UPF" CMCR_PASSWORD="$PASSWORD" CMCR_TEST_UPLOAD_BPS=4000000 \
  script -q "$WORK/upfix-two.out" "$CTL" push all --root --yes -j 2 </dev/null >/dev/null 2>&1
out="$(cat "$WORK/upfix-two.out")"
expect "dwa komputery: imac01 wysłał, imac99 niedostępny" "$out" "✔ Wysłano 8,4 MB w " "✘ imac99"
last="$(upf_lines "$out" | tail -1)"
expect "dwa komputery: na końcu wysyła 1 z 2, bajty tylko imac01" "$last" "↑ 1 z 2 komputerów · " " z 8,4 MB ("
expect_not "dwa komputery: imac99 nie liczony w bajtach" "$last" "16,8 MB"
rm -f "$UPF/local/all/duzy.bin" "$WORK/remote/upload-fix/duzy.bin"
