# cmcrctl lms …: LM Studio on the student account (the account from the settings – here the test user, so the scripts run
# lms directly, without sudo). Sourced by Tests/e2e/run.sh. No network and no real LM Studio: lms is the fake from
# fakes.sh (_e2e_lms) in $WORK/lmhome/.lmstudio/bin – lmhome stands in for the student's home folder in the harness –
# and "LM Studio.app" is an empty bundle with a version in $WORK/Applications (CMCR_APPS_DIR of the test sshd).

LMH="$WORK/lmhome"
LMAPP="$WORK/Applications/LM Studio.app"
lms_cli() { ctlpw lms "$@" </dev/null; }
# lms_flag NAME… – control files of the fake lms (see fakes.sh); lms_flags_off removes them all.
lms_flag() { local f; for f in "$@"; do : > "$WORK/lms.$f"; done; }
lms_flags_off() { rm -f "$WORK"/lms.*; }
lms_install() {
  mkdir -p "$LMH/.lmstudio/bin"
  printf '#!/bin/bash\n_e2e_lms "$@"\n' > "$LMH/.lmstudio/bin/lms"
  chmod 755 "$LMH/.lmstudio/bin/lms"
}
lms_app() {
  mkdir -p "$LMAPP/Contents/Resources/app/.webpack"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>0.3.31</string></dict></plist>\n' \
    > "$LMAPP/Contents/Info.plist"
  # The CLI bundled with the app: lms bootstrap copies it into the account.
  printf '#!/bin/bash\n_e2e_lms "$@"\n' > "$LMAPP/Contents/Resources/app/.webpack/lms"
  chmod 755 "$LMAPP/Contents/Resources/app/.webpack/lms"
}
lms_calls() { grep -c "^lms $1" "$WORK/fake.log" 2>/dev/null || true; }

rm -rf "$LMH" "$LMAPP" "$WORK/lms"
lms_flags_off
mkdir -p "$LMH"

section "LM Studio – cmcrctl lms (konto ucznia)"
clear_fakelog
out="$(lms_cli --help)"; code=$?
expect "lms --help: pomoc wszystkich form" "$out" "cmcrctl lms status [KOMP]" "cmcrctl lms get MODEL KOMP" \
  "cmcrctl lms server start|stop KOMP" "cmcrctl lms rm MODEL|WYDAWCA/MODEL KOMP" "-j N"
expect_code "lms --help: kod 0" "$code" 0 "$out"
out="$(lms_cli get '$(id)' 1)"; code=$?
expect "lms get: zły klucz odrzucony przed połączeniem" "$out" "to nie model LM Studio"
expect_code "lms get: zły klucz – kod 2" "$code" 2 "$out"
out="$(lms_cli get qwen/qwen3-4b)"; code=$?
expect_code "lms get bez listy komputerów w skrypcie: kod 2" "$code" 2 "$out"
out="$(lms_cli server start 1 --port 80)"; code=$?
expect_code "lms server: port spoza 1024–65535 – kod 2" "$code" 2 "$out"
out="$(lms_cli load qwen/qwen3-4b 1 --gpu 2)"; code=$?
expect "lms load: zła wartość --gpu" "$out" "Akceleracja GPU"
expect_code "lms load: zła wartość --gpu – kod 2" "$code" 2 "$out"
out="$(lms_cli rm ../x 1 --yes)"; code=$?
expect_code "lms rm: zły folder – kod 2" "$code" 2 "$out"
out="$(lms_cli status 1 --gpu max)"; code=$?
expect "lms status: opcja innego polecenia odrzucona" "$out" "nie dotyczy polecenia lms status"
expect_code "lms status: obca opcja – kod 2" "$code" 2 "$out"
out="$(lms_cli fit qwen/qwen3-4b 1 --context 10)"; code=$?
expect_code "lms fit: zły kontekst – kod 2" "$code" 2 "$out"
expect_not "lms: błędy użycia niczego nie uruchomiły na iMacu" "$(fakelog)" "lms "

out="$(lms_cli status 1)"; code=$?
expect "lms status: bez LM Studio i bez lms" "$out" "brak LM Studio" "lms: nieprzygotowane" "Pobrane modele: brak"
expect_code "lms status: brak LM Studio to nie błąd – kod 0" "$code" 0 "$out"

lms_app
out="$(lms_cli prepare 1)"; code=$?
expect "lms prepare: bootstrap z aplikacji i usługa w tle" "$out" "lms bootstrap (konto $ME)" "✔ LM Studio gotowe na koncie $ME"
expect_code "lms prepare: kod 0" "$code" 0 "$out"
[ -x "$LMH/.lmstudio/bin/lms" ] && pass "lms prepare: lms w ~/.lmstudio/bin konta ucznia" || fail "lms prepare: brak lms" "$(ls -laR "$LMH")"
expect "lms prepare: lms daemon up jako uczeń" "$(fakelog)" "lms daemon up (user $ME"
out="$(lms_cli status 1)"; code=$?
expect "lms status: aplikacja, lms i usługa" "$out" "LM Studio 0.3.31" "lms: gotowe" "usługa: działa" "Serwer: wyłączony"

section "LM Studio – pobieranie modeli"
clear_fakelog
out="$(lms_cli get qwen/qwen3-4b 1)"; code=$?
expect "lms get: pobrano z rozmiarem z listy Proponowane" "$out" "qwen/qwen3-4b: ok. 2,5 GB na komputer" "✔ Pobrano qwen/qwen3-4b (konto $ME)"
expect_code "lms get: kod 0" "$code" 0 "$out"
expect "lms get: lms get --yes na koncie ucznia" "$(fakelog)" "lms get qwen/qwen3-4b --yes (user $ME"
[ -f "$LMH/.lmstudio/models/qwen/qwen3-4b/model.gguf" ] && pass "lms get: model w folderze modeli ucznia" \
  || fail "lms get: brak modelu" "$(ls -laR "$LMH/.lmstudio")"
clear_fakelog
out="$(lms_cli get qwen/qwen3-4b 1)"; code=$?
expect "lms get: drugi raz – już pobrany, pominięto" "$out" "już pobrany – pominięto"
expect_code "lms get: już pobrany – kod 0" "$code" 0 "$out"
expect_not "lms get: drugi raz bez lms get" "$(fakelog)" "lms get"

out="$(lms_cli status 1)"
expect "lms status: pobrany model na liście" "$out" "Pobrane modele (1" "qwen/qwen3-4b – 0,0 GB (4B, GGUF)"
out="$(lms_cli status 1 --json)"; code=$?
expect "lms status --json: stan jako JSON" "$out" '{"host":"imac01","state":{' '"key":"qwen/qwen3-4b"' '"appVersion":"0.3.31"'
expect_code "lms status --json: kod 0" "$code" 0 "$out"
lms_flag badjson
out="$(lms_cli status 1)"
expect "lms status: zepsuty JSON z lms – ostrzeżenie i model z folderu" "$out" "Uwaga: Nie udało się odczytać listy modeli" \
  "z folderu" "qwen/qwen3-4b"
lms_flags_off

# An 8 GB Apple silicon Mac and an Intel Mac (sysctl of the fakes).
echo 8589934592 > "$WORK/lms.memsize"
out="$(lms_cli fit google/gemma-3-1b 1)"
expect "lms fit: 8 GB – mały model się zmieści" "$out" "imac01: Zmieści się"
out="$(lms_cli fit pub/model-8b 1 --size 5.5)"
expect "lms fit: 8 GB – 5,5 GB na granicy" "$out" "imac01: Na granicy"
out="$(lms_cli fit pub/model-14b 1 --size 7.5)"
expect "lms fit: 8 GB – 7,5 GB za mało pamięci" "$out" "imac01: Za mało pamięci" "8 GB RAM"
clear_fakelog
out="$(lms_cli get pub/model-8b 1 --size 5.5)"; code=$?
expect "lms get: na granicy pominięty bez przełącznika" "$out" "Pominięto: Na granicy" "--allow-tight"
expect_code "lms get: pominięty – kod 1" "$code" 1 "$out"
expect_not "lms get: pominięty bez lms get" "$(fakelog)" "lms get"
out="$(lms_cli get pub/model-8b 1 --size 5.5 --allow-tight)"; code=$?
expect "lms get --allow-tight: pobrany mimo to" "$out" "✔ Pobrano pub/model-8b"
expect_code "lms get --allow-tight: kod 0" "$code" 0 "$out"
echo 0 > "$WORK/lms.arm64"
out="$(lms_cli fit google/gemma-3-1b 1)"
expect "lms fit: Intel – wymaga Apple silicon" "$out" "imac01: Wymaga Apple silicon"
clear_fakelog
out="$(lms_cli get google/gemma-3-1b 1)"; code=$?
expect_code "lms get: Intel – kod 1" "$code" 1 "$out"
expect_not "lms get: Intel bez lms get" "$(fakelog)" "lms get"
rm -f "$WORK/lms.memsize" "$WORK/lms.arm64"

# Free space: the model must leave 10% of the volume (at least 10 GB) free.
lms_free_kb="$(df -Pk "$LMH" | awk 'NR == 2 {print $4}')"
lms_total_kb="$(df -Pk "$LMH" | awk 'NR == 2 {print $2}')"
lms_reserve_kb=$((lms_total_kb / 10)); [ "$lms_reserve_kb" -ge 10485760 ] || lms_reserve_kb=10485760
lms_need_gb=$(( (lms_free_kb - lms_reserve_kb + 1048576) * 1024 / 1000000000 + 1 ))
if [ "$lms_need_gb" -gt 0 ] && [ "$lms_need_gb" -le 400 ]; then
  echo 1099511627776 > "$WORK/lms.memsize"   # 1 TB RAM: only the disk decides
  clear_fakelog
  out="$(lms_cli get pub/huge 1 --size "$lms_need_gb" --allow-tight)"; code=$?
  expect "lms get: za mało miejsca – nic nie pobrano" "$out" "Za mało miejsca"
  expect_code "lms get: za mało miejsca – kod 1" "$code" 1 "$out"
  expect_not "lms get: za mało miejsca bez lms get" "$(fakelog)" "lms get"
  rm -f "$WORK/lms.memsize"
else
  echo "  (pominięto test miejsca na dysku: potrzebny model $lms_need_gb GB)"
fi

lms_flag fail-get
out="$(lms_cli get pub/broken 1)"; code=$?
expect "lms get: błąd pobierania" "$out" "Failed to download model" "lms get zakończył się błędem"
expect_code "lms get: błąd pobierania – kod 1" "$code" 1 "$out"
lms_flags_off
lms_flag cr-progress
out="$(lms_cli get pub/progress 1)"; code=$?
expect "lms get: postęp w osobnych wierszach" "$out" "Downloading" "% | 25.0 MB/s" "✔ Pobrano pub/progress"
case "$out" in *$'\r'*|*$'\033'*) fail "lms get: w wyjściu zostały \\r lub kody ANSI" "$out" ;; *) pass "lms get: bez \\r i kodów ANSI" ;; esac
lms_flags_off
lms_flag hang
echo 4 > "$WORK/lms.stall"
started=$SECONDS
clear_fakelog
out="$(lms_cli get pub/slow 1)"; code=$?
expect "lms get: pobieranie bez postępu przerwane" "$out" "Pobieranie stoi od 4 s – przerwano" \
  "LM Studio anulowało pobieranie"
expect_code "lms get: brak postępu – kod 1" "$code" 1 "$out"
[ $((SECONDS - started)) -lt 60 ] && pass "lms get: strażnik zadziałał po kilku sekundach" \
  || fail "lms get: strażnik działał $((SECONDS - started)) s"
# lms get is only the client: stopped with TERM, LM Studio's service would go on downloading. The script takes lms's
# own way – SIGINT and „N” to „Continue to download in the background?” – so the service cancels the download.
expect "lms get: strażnik anulował pobieranie w LM Studio (SIGINT i „N”)" "$(fakelog)" "lms get: download canceled"
[ ! -e "$WORK/lms/downloading" ] && pass "lms get: LM Studio nie pobiera dalej w tle" \
  || fail "lms get: LM Studio pobiera dalej w tle po przerwaniu"
# An lms that does not cancel: the message says the download may go on, never just „przerwano”.
rm -f "$WORK/lms/downloading"
lms_flag nocancel
out="$(lms_cli get pub/slow 1)"; code=$?
expect "lms get: bez potwierdzenia anulowania – uczciwy komunikat" "$out" "może dalej pobierać w tle"
expect_not "lms get: bez potwierdzenia anulowania – nie „anulowało”" "$out" "anulowało pobieranie"
expect_code "lms get: bez potwierdzenia anulowania – kod 1" "$code" 1 "$out"
rm -f "$WORK/lms/downloading" "$WORK/lms.stall" "$WORK/lms.nocancel"
# Przerwij (Ctrl-C of cmcrctl, „Przerwij” in Zadania): the job's TERM/KILL reach the script, whose trap cancels the
# download in LM Studio too.
clear_fakelog
set -m
CMCR_PASSWORD="$PASSWORD" "$CTL" lms get pub/slow 1 > "$WORK/lms-int.out" 2>&1 &
lms_pid=$!
set +m
i=0; while [ ! -e "$WORK/lms/downloading" ] && [ $i -lt 100 ]; do sleep 0.2; i=$((i + 1)); done
if [ -e "$WORK/lms/downloading" ]; then
  sleep 1
  kill -INT "$lms_pid"; wait "$lms_pid"; code=$?
  expect_code "lms get Ctrl-C: kod 130" "$code" 130 "$(cat "$WORK/lms-int.out")"
  i=0; while [ -e "$WORK/lms/downloading" ] && [ $i -lt 50 ]; do sleep 0.2; i=$((i + 1)); done
  [ ! -e "$WORK/lms/downloading" ] && pass "lms get Ctrl-C: LM Studio anulowało pobieranie" \
    || fail "lms get Ctrl-C: LM Studio pobiera dalej w tle" "$(cat "$WORK/lms-int.out")"
  expect "lms get Ctrl-C: anulowane przez lms (SIGINT i „N”)" "$(fakelog)" "lms get: download canceled"
  sleep 1
  pgrep -f "lmhome/.lmstudio/bin/lms get" >/dev/null && fail "lms get Ctrl-C: lms get nadal działa" \
    || pass "lms get Ctrl-C: lms get zakończony"
else
  kill "$lms_pid" 2>/dev/null; wait "$lms_pid" 2>/dev/null
  fail "lms get Ctrl-C: pobieranie nie ruszyło" "$(cat "$WORK/lms-int.out")"
fi
pkill -f "lmhome/.lmstudio/bin/lms get" 2>/dev/null
rm -f "$WORK/lms/downloading"
lms_flags_off

section "LM Studio – ładowanie, serwer, usuwanie"
# Only qwen/qwen3-14b is on the Mac. lms load --yes matches a key fuzzily (qwen/qwen3-1b is a subsequence of
# qwen/qwen3-14b) and would load that model under the name asked for: a Mac without the exact model is skipped.
mkdir -p "$LMH/.lmstudio/models/qwen/qwen3-14b" && mkfile -n 1048576 "$LMH/.lmstudio/models/qwen/qwen3-14b/model.gguf"
clear_fakelog
out="$(lms_cli load qwen/qwen3-1b 1)"; code=$?
expect "lms load: model nie pobrany – pominięty" "$out" "Pominięto: Nie pobrany"
expect_code "lms load: model nie pobrany – kod 1" "$code" 1 "$out"
expect_not "lms load: model nie pobrany – bez lms load" "$(fakelog)" "lms load"
expect_not "lms load: nie załadowano innego modelu" "$(lms_cli status 1)" "qwen/qwen3-14b (kontekst"
# With a quantization the Mac's list cannot tell: the script itself looks for the exact model and refuses.
clear_fakelog
out="$(lms_cli load qwen/qwen3-1b@q4_k_m 1)"; code=$?
expect "lms load: skrypt – brak dokładnego modelu, odmowa" "$out" "nie ma na liście pobranych modeli"
expect_code "lms load: skrypt – brak modelu – kod 1" "$code" 1 "$out"
expect_not "lms load: skrypt – brak modelu, bez lms load" "$(fakelog)" "lms load"
rm -rf "$LMH/.lmstudio/models/qwen/qwen3-14b"
# An lms without --exact cannot promise which model it loads: refused.
lms_flag noexact
out="$(lms_cli load qwen/qwen3-4b 1)"; code=$?
expect "lms load: lms bez --exact – odmowa" "$out" "zaktualizuj LM Studio"
expect_code "lms load: lms bez --exact – kod 1" "$code" 1 "$out"
lms_flags_off
expect_not "lms load: bez --exact nic nie załadowano" "$(lms_cli status 1)" "Załadowany: qwen/qwen3-4b"
clear_fakelog
out="$(lms_cli load qwen/qwen3-4b 1 --context 8192 --gpu max)"; code=$?
expect "lms load: załadowano" "$out" "→ lms load qwen/qwen3-4b (kontekst 8192, GPU max" "✔ Załadowano qwen/qwen3-4b."
expect_code "lms load: kod 0" "$code" 0 "$out"
expect "lms load: lms load dokładnej ścieżki z kontekstem i --yes" "$(fakelog)" \
  "lms load --exact qwen/qwen3-4b/model.gguf --context-length 8192 --gpu max --yes (user $ME"
out="$(lms_cli status 1)"
expect "lms status: załadowany model z kontekstem" "$out" "Załadowany: qwen/qwen3-4b (kontekst 8192)"
lms_flag oom
out="$(lms_cli load pub/model-8b 1)"; code=$?
expect "lms load: za mało pamięci – czytelny błąd" "$out" "Za mało pamięci na ten model"
expect_code "lms load: za mało pamięci – kod 1" "$code" 1 "$out"
lms_flags_off

clear_fakelog
out="$(lms_cli server start 1 --port 4321)"; code=$?
expect "lms server start: tylko ten komputer" "$out" "✔ Serwer LM Studio działa na http://127.0.0.1:4321"
expect_code "lms server start: kod 0" "$code" 0 "$out"
expect "lms server start: --bind 127.0.0.1" "$(fakelog)" "lms server start --port 4321 --bind 127.0.0.1"
expect "lms status: serwer działa" "$(lms_cli status 1)" "Serwer: działa :4321"
out="$(lms_cli server stop 1)"; code=$?
expect "lms server stop: zatrzymany" "$out" "✔ Serwer LM Studio zatrzymany."
out="$(lms_cli server stop 1)"; code=$?
expect "lms server stop: drugi raz – nie działał" "$out" "✔ Serwer nie działał."
expect_code "lms server stop: drugi raz – kod 0" "$code" 0 "$out"
lms_flag nobind
out="$(lms_cli server start 1)"; code=$?
expect "lms server start: lms bez --bind – odmowa" "$out" "nie pozwala ograniczyć serwera"
expect_code "lms server start: bez --bind – kod 1" "$code" 1 "$out"
[ -f "$WORK/lms/server" ] && fail "lms server start: serwer uruchomiony mimo braku --bind" || pass "lms server start: bez --bind serwer nie działa"
lms_flags_off

out="$(lms_cli rm qwen/qwen3-4b 1 --yes)"; code=$?
expect "lms rm: załadowany model nie jest usuwany" "$out" "jest załadowany"
expect_code "lms rm: załadowany – kod 1" "$code" 1 "$out"
# MLX/safetensors models: lms gives the folder itself as their path (no file part) – still loaded, still refused.
lms_flag mlx
out="$(lms_cli rm qwen/qwen3-4b 1 --yes)"; code=$?
expect "lms rm: załadowany model MLX (ścieżka = folder) nie jest usuwany" "$out" "jest załadowany"
expect_code "lms rm: załadowany model MLX – kod 1" "$code" 1 "$out"
[ -d "$LMH/.lmstudio/models/qwen/qwen3-4b" ] && pass "lms rm: folder załadowanego modelu MLX został" \
  || fail "lms rm: usunięto załadowany model MLX"
lms_flags_off
out="$(lms_cli unload 1)"; code=$?
expect "lms unload: wyładowano" "$out" "✔ Wyładowano modele"
out="$(lms_cli rm qwen/qwen3-4b 1)"; code=$?
expect_code "lms rm bez --yes w skrypcie: kod 2" "$code" 2 "$out"
out="$(lms_cli rm qwen/qwen3-4b 1 --dry-run)"; code=$?
expect "lms rm --dry-run: co i ile" "$out" "Do usunięcia: $LMH/.lmstudio/models/qwen/qwen3-4b (ok. "
[ -d "$LMH/.lmstudio/models/qwen/qwen3-4b" ] && pass "lms rm: bez --yes i z --dry-run nic nie usunięto" || fail "lms rm: model zniknął"
out="$(lms_cli rm qwen/qwen3-4b 1 --yes)"; code=$?
expect "lms rm --yes: usunięto" "$out" "✔ Usunięto qwen/qwen3-4b"
expect_code "lms rm --yes: kod 0" "$code" 0 "$out"
[ -e "$LMH/.lmstudio/models/qwen/qwen3-4b" ] && fail "lms rm: model został" || pass "lms rm: folder modelu usunięty"
# A link planted in the models folder: refused, its target untouched.
mkdir -p "$WORK/lms-victim/repo" && echo cenne > "$WORK/lms-victim/repo/praca.txt"
ln -s "$WORK/lms-victim" "$LMH/.lmstudio/models/evil"
out="$(lms_cli rm evil/repo 1 --yes)"; code=$?
expect "lms rm: dowiązanie w folderze modeli – odmowa" "$out" "Odmowa" "dowiązanie symboliczne"
expect_code "lms rm: dowiązanie – kod 1" "$code" 1 "$out"
[ -f "$WORK/lms-victim/repo/praca.txt" ] && pass "lms rm: cel dowiązania nietknięty" || fail "lms rm: usunięto przez dowiązanie"
rm -f "$LMH/.lmstudio/models/evil"

lms_lines="$(grep '^lms ' "$WORK/fake.log" 2>/dev/null)"
expect_not "lms: nigdy jako root" "$lms_lines" "euid 0)"

# The account from the settings must exist on the Mac.
python3 - "$WORK/config/settings.json" <<'PY'
import json,sys; p=sys.argv[1]; s=json.load(open(p)); s["studentUser"]="cmcr-brak-konta"; json.dump(s,open(p,"w"))
PY
out="$(lms_cli status 1)"; code=$?
expect "lms status: brak konta ucznia – czytelny błąd" "$out" "nie ma konta „cmcr-brak-konta”"
expect_code "lms status: brak konta – kod 1" "$code" 1 "$out"
python3 - "$WORK/config/settings.json" "$ME" <<'PY'
import json,sys; p=sys.argv[1]; s=json.load(open(p)); s["studentUser"]=sys.argv[2]; json.dump(s,open(p,"w"))
PY

lms_flags_off
rm -rf "$LMH" "$LMAPP" "$WORK/lms" "$WORK/lms-victim"
