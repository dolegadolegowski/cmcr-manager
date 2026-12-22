# cmcrctl lms send: a model one Mac has, sent to another over the school network. Sourced by Tests/e2e/run.sh. Two test
# Macs: imac01 (the harness's sshd, student home $WORK/lmhome) receives; imac02 is a second sshd of this suite with its own
# $CMCR_E2E_WORK ($WORK/src), so its student has another home folder. „ten-mac” is a third one ($WORK/tu).

SRC="$WORK/src"; TU="$WORK/tu"
SND_PORT=$((PORT + 3001))
SND_TMP="$WORK/snd-tmp"
SRCM="$SRC/lmhome/.lmstudio/models"
DSTM="$WORK/lmhome/.lmstudio/models"
rm -rf "$WORK/lmhome" "$WORK/lms" "$WORK"/lms.*
mkdir -p "$SRC/Applications" "$SRCM" "$TU/lmhome/.lmstudio/models" "$WORK/lmhome" "$SND_TMP"
cp "$WORK/config/hosts.json" "$WORK/hosts.zapas"
sed -e "s/^Port .*/Port $SND_PORT/" -e "s|^PidFile .*|PidFile $SRC/sshd.pid|" \
    -e "s|CMCR_E2E_WORK=$WORK |CMCR_E2E_WORK=$SRC |" -e "s|CMCR_E2E_LOG=$WORK/fake.log|CMCR_E2E_LOG=$SRC/fake.log|" \
    "$WORK/sshd_config" > "$SRC/sshd_config"
/usr/sbin/sshd -D -e -f "$SRC/sshd_config" 2>"$SRC/sshd.log" &
SND_PID=$!
for _ in $(seq 1 100); do nc -z 127.0.0.1 "$SND_PORT" 2>/dev/null && break; sleep 0.1; done
sed -i '' "s|^ {\"id\":\"9999|&|; s|^\[|[\n {\"id\":\"22222222-2222-2222-2222-222222222222\",\"name\":\"imac02\",\"address\":\"127.0.0.1\",\"user\":\"$ME\",\"port\":$SND_PORT},|" \
  "$WORK/config/hosts.json"
"$CTL" trust imac02 --yes >/dev/null 2>&1

snd() { TMPDIR="$SND_TMP" CMCR_E2E_WORK="$TU" ctlpw lms send "$@" </dev/null; }
snd_model() { # snd_model MODELS PUB/REPO – a model of three files, one in a subfolder
  mkdir -p "$1/$2/vision"
  head -c 3000000 /dev/urandom > "$1/$2/model-00001.safetensors"
  printf '{"model_type":"qwen3"}' > "$1/$2/config.json"
  head -c 70000 /dev/urandom > "$1/$2/vision/mm proj.gguf"
}
snd_tidy() { # snd_tidy NAME – no temporary folder on this Mac, no staging folder on the iMac
  local left; left="$(ls -A "$SND_TMP" | grep '^cmcr-share-'; ls -A "$DSTM" 2>/dev/null | grep '^\.cmcr-send-')"
  [ -z "$left" ] && pass "$1: nic nie zostało na tym Macu ani na iMacu" || fail "$1: zostały resztki" "$left"
}

section "LM Studio – rozsyłanie modelu (lms send)"
snd_model "$SRCM" pub/Model-4B
touch "$SRCM/pub/Model-4B/.DS_Store"

out="$(snd pub/Model-4B 1)"; code=$?
expect_code "lms send bez --from: kod 2" "$code" 2 "$out"
out="$(snd pub/Model-4B --from imac02 imac02)"; code=$?
expect_code "lms send: źródło to jedyny cel – kod 2" "$code" 2 "$out"
out="$(snd pub/brak --from imac02 imac01)"; code=$?
expect "lms send: modelu nie ma na źródle" "$out" "nie ma na źródle (imac02)"
expect_code "lms send: modelu nie ma na źródle – kod 1" "$code" 1 "$out"

clear_fakelog
out="$(snd pub/model-4b --from imac02 imac01,imac02)"; code=$?
expect "lms send: model z imac02 na imac01" "$out" "Z internetu: nic" "imac01:" "→ Wysyłanie modelu pub/Model-4B" "→ Sprawdzanie sum SHA-256" \
  "✔ Model pub/Model-4B jest na koncie $ME" "SHA-256"
expect_code "lms send: kod 0" "$code" 0 "$out"
expect_not "lms send: źródło nie dostaje własnego modelu" "$out" "imac02:"
diff -r -x .DS_Store "$SRCM/pub/Model-4B" "$DSTM/pub/Model-4B" >/dev/null 2>&1 && [ ! -e "$DSTM/pub/Model-4B/.DS_Store" ] \
  && pass "lms send: te same pliki na iMacu" || fail "lms send: inne pliki" "$(ls -laR "$DSTM")"
[ "$(stat -f %Lp "$DSTM/pub/Model-4B")" = 755 ] && pass "lms send: uprawnienia jak po pobraniu" || fail "lms send: uprawnienia" "$(ls -la "$DSTM/pub")"
expect_not "lms send: bez lms get" "$(fakelog)" "lms get"
snd_tidy "lms send"
out="$(ctlpw lms status 1 </dev/null)"
expect "lms send: LM Studio widzi model" "$out" "pub/Model-4B"

out="$(snd pub/Model-4B --from imac02 1)"; code=$?
expect "lms send: ten sam model pominięty" "$out" "już tu jest (te same pliki) – pominięto"
expect_not "lms send: ten sam model – nic nie wysłano" "$out" "Wysyłanie modelu"
expect_code "lms send: ten sam model – kod 0" "$code" 0 "$out"

printf x >> "$DSTM/pub/Model-4B/config.json"
out="$(snd pub/Model-4B --from imac02 1)"; code=$?
expect "lms send: inny folder o tej nazwie nie jest nadpisywany" "$out" "z innymi plikami" "niczego nie nadpisano"
expect_code "lms send: inny folder – kod 1" "$code" 1 "$out"
[ "$(cat "$DSTM/pub/Model-4B/config.json")" = '{"model_type":"qwen3"}x' ] && pass "lms send: pliki ucznia bez zmian" || fail "lms send: zmieniono pliki ucznia"

section "LM Studio – rozsyłanie modelu: ten Mac jako źródło i odmowy"
rm -rf "$DSTM"
snd_model "$TU/lmhome/.lmstudio/models" org/Lokalny
out="$(snd org/Lokalny --from ten-mac 1)"; code=$?
expect "lms send: model z tego Maca" "$out" "źródło: ten Mac" "✔ Model org/Lokalny jest na koncie $ME"
expect_code "lms send --from ten-mac: kod 0" "$code" 0 "$out"
diff -r "$TU/lmhome/.lmstudio/models/org/Lokalny" "$DSTM/org/Lokalny" >/dev/null 2>&1 && pass "lms send --from ten-mac: te same pliki" \
  || fail "lms send --from ten-mac: inne pliki" "$(ls -laR "$DSTM")"

snd_model "$SRCM" pub/ZLinkiem
ln -s /etc/hosts "$SRCM/pub/ZLinkiem/hosts.gguf"
out="$(snd pub/ZLinkiem --from imac02 1)"; code=$?
expect "lms send: dowiązanie w folderze modelu – odmowa" "$out" "dowiązanie symboliczne"
expect_code "lms send: dowiązanie w folderze modelu – kod 1" "$code" 1 "$out"
[ ! -e "$DSTM/pub/ZLinkiem" ] && pass "lms send: model z dowiązaniem nie trafił na iMaca" || fail "lms send: model z dowiązaniem na iMacu"
rm "$SRCM/pub/ZLinkiem/hosts.gguf"; : > "$SRCM/pub/ZLinkiem/downloading_x.gguf.part"
out="$(snd pub/ZLinkiem --from imac02 1)"
expect "lms send: niedokończone pobieranie na źródle – odmowa" "$out" "nie jest jeszcze pobrany do końca"

# The student's folder of the publisher is a link to somewhere else.
mkdir -p "$WORK/obcy"; rm -rf "$DSTM/pub"; ln -s "$WORK/obcy" "$DSTM/pub"
out="$(snd pub/Model-4B --from imac02 1)"; code=$?
expect "lms send: folder wydawcy jako dowiązanie – odmowa" "$out" "to dowiązanie symboliczne"
expect_code "lms send: folder wydawcy jako dowiązanie – kod 1" "$code" 1 "$out"
[ -z "$(ls -A "$WORK/obcy")" ] && pass "lms send: nic nie zapisano przez dowiązanie" || fail "lms send: zapis przez dowiązanie" "$(ls -A "$WORK/obcy")"
rm -f "$DSTM/pub"
snd_tidy "lms send po odmowach"

echo 0 > "$WORK/lms.arm64"
out="$(snd pub/Model-4B --from imac02 1)"; code=$?
expect "lms send: Mac z Intelem pominięty" "$out" "Pominięto: LM Studio na Macu działa tylko z Apple silicon"
expect_code "lms send: Mac z Intelem – kod 1" "$code" 1 "$out"
rm -f "$WORK/lms.arm64"

section "LM Studio – rozsyłanie modelu: uszkodzone i przerwane"
# The receiving script itself: a tar with a changed byte, an extra file, a link instead of a file, a truncated tar.
snd_recv() { # snd_recv TAR BYTES – lmStudioModelReceive for pub/Test with the manifest of $WORK/m
  "$CTL" _builder lms-receive 1 pub/Test "$WORK/m.txt" "$2" "$1" 2>&1
}
rm -rf "$WORK/m"; mkdir -p "$WORK/m"
head -c 200000 /dev/urandom > "$WORK/m/a.gguf"; echo '{}' > "$WORK/m/b.json"
( cd "$WORK/m" && for f in a.gguf b.json; do printf '%s %s %s\n' "$(shasum -a 256 < $f | cut -c1-64)" "$(stat -f %z $f)" "$f"; done ) > "$WORK/m.txt"
snd_case() { # snd_case NAME TAR NEEDLE [BYTES]
  local out code
  out="$(snd_recv "$2" "${4:-$(stat -f %z "$2")}")"; code=$?
  expect "lms send, $1: odmowa" "$out" "$3"
  expect_code "lms send, $1: kod 1" "$code" 1 "$out"
  [ ! -e "$DSTM/pub/Test" ] && pass "lms send, $1: modelu nie ma pod docelową nazwą" || fail "lms send, $1: model pod docelową nazwą"
  snd_tidy "lms send, $1"
}
rm -rf "$WORK/x"; cp -R "$WORK/m" "$WORK/x"; printf Z | dd of="$WORK/x/a.gguf" bs=1 seek=100000 conv=notrunc 2>/dev/null
COPYFILE_DISABLE=1 tar -cf "$WORK/x.tar" -C "$WORK/x" .; snd_case "zmieniony bajt" "$WORK/x.tar" "różnią się od źródła"
rm -rf "$WORK/x"; cp -R "$WORK/m" "$WORK/x"; echo x > "$WORK/x/dodatek"
COPYFILE_DISABLE=1 tar -cf "$WORK/x.tar" -C "$WORK/x" .; snd_case "dodatkowy plik" "$WORK/x.tar" "różnią się od źródła"
rm -rf "$WORK/x"; cp -R "$WORK/m" "$WORK/x"; mv "$WORK/x/b.json" "$WORK/b.json"; ln -s "$WORK/b.json" "$WORK/x/b.json"
COPYFILE_DISABLE=1 tar -cf "$WORK/x.tar" -C "$WORK/x" .; snd_case "dowiązanie zamiast pliku" "$WORK/x.tar" "różnią się od źródła"
COPYFILE_DISABLE=1 tar -cf "$WORK/x.tar" -C "$WORK/m" .
snd_case "ucięte archiwum" "$WORK/x.tar" "nie dotarł w całości" 100000
out="$(snd_recv "$WORK/x.tar" "$(stat -f %z "$WORK/x.tar")")"; code=$?
expect_code "lms send: to samo archiwum w całości – kod 0" "$code" 0 "$out"
rm -rf "$DSTM/pub"

# Ctrl-C in the middle of the upload (slowed down): the iMac notices the closed connection and removes the staging.
TMPDIR="$SND_TMP" CMCR_TEST_UPLOAD_BPS=300000 CMCR_PASSWORD="$PASSWORD" python3 - "$CTL" "$DSTM" > "$WORK/snd-ctrlc" 2>&1 <<'PY'
import glob, os, signal, subprocess, sys, time
p = subprocess.Popen([sys.argv[1], "lms", "send", "pub/Model-4B", "--from", "imac02", "1"], stdin=subprocess.DEVNULL,
                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
seen = False
for _ in range(1200):
    if any(os.path.isfile(f) for f in glob.glob(sys.argv[2] + "/.cmcr-send-*/*")): seen = True; break
    if p.poll() is not None: break
    time.sleep(0.05)
p.send_signal(signal.SIGINT)
out = p.communicate()[0].decode()
print(out); print("WIDZIANO", seen); print("KOD", p.returncode)
PY
out="$(cat "$WORK/snd-ctrlc")"
expect "lms send, Ctrl-C w czasie wysyłania: przerwano" "$out" "WIDZIANO True" "KOD 130"
for _ in $(seq 1 100); do ls -A "$DSTM" | grep -q '^\.cmcr-send-' || break; sleep 0.1; done
[ ! -e "$DSTM/pub/Model-4B" ] && pass "lms send, Ctrl-C: niepełnego modelu nie ma" || fail "lms send, Ctrl-C: niepełny model na iMacu"
snd_tidy "lms send, Ctrl-C"

for mux in "$CMCR_SSH_CONTROL_DIR"/*; do [ -S "$mux" ] && ssh -o ControlPath="$mux" -O exit cmcr-e2e >/dev/null 2>&1; done
kill "$SND_PID" 2>/dev/null; wait "$SND_PID" 2>/dev/null
mv "$WORK/hosts.zapas" "$WORK/config/hosts.json"
rm -rf "$SRC" "$TU" "$SND_TMP" "$WORK/lmhome" "$WORK/lms" "$WORK/obcy" "$WORK/m" "$WORK/m.txt" "$WORK/x" "$WORK/x.tar" "$WORK/b.json"
