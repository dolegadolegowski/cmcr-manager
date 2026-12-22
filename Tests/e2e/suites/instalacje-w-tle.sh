# shellcheck shell=bash
# Long installations that run on the iMac on their own (Scripts+LongInstall.swift, Operations+LongInstall.swift): Unity,
# Homebrew and an installer from an address survive a lost connection, are joined instead of started twice, notice a
# stall, are stopped by „Przerwij” unless they are installing, and end honestly when their processes vanish.
# Sourced by Tests/e2e/run.sh (helpers and $WORK $CTL $PASSWORD $ME come from there).

LI="$WORK/install-state"
LIO="$WORK/long-out"
LI_ED="$WORK/Applications/Unity/Hub/Editor"
mkdir -p "$LIO"
li_reset() {
  rm -f "$WORK"/unity-hub.* "$WORK/curl.slow" "$WORK/curl.stall" "$WORK/boottime" "$WORK/bootsession"
  rm -rf "$WORK/brew" "$WORK/brew-cache" "$LI"
  clear_fakelog
}
li_wait() { local i limit=$(($1 * 10)); shift; for i in $(seq 1 "$limit"); do "$@" && return 0; sleep 0.1; done; return 1; }
li_state() { sed -n "s/^$2=//p" "$LI/$1/state" 2>/dev/null | head -n 1; }
li_has() { grep -q -- "$2" "$LIO/$1" 2>/dev/null; }
li_logged() { grep -q -- "$1" "$WORK/fake.log" 2>/dev/null; }
li_gone() { ! kill -0 "$1" 2>/dev/null; }
li_start() { # li_start NAME ARGS… – cmcrctl in the background, output in $LIO/NAME, pid in LI_PID
  local n="$1"; shift
  CMCR_PASSWORD="$PASSWORD" "$CTL" "$@" >"$LIO/$n" 2>&1 </dev/null &
  LI_PID=$!
}
li_drop() { local s; s="$(find "$WORK/mux" -type s 2>/dev/null | head -n 1)"; [ -n "$s" ] && ssh -S "$s" -O exit cmcr-e2e >/dev/null 2>&1; }
li_end() { li_wait "$1" li_gone "$LI_PID" || kill "$LI_PID" 2>/dev/null; wait "$LI_PID"; }
li_count() { grep -c -- "$1" "$WORK/fake.log"; }

rm -rf "$WORK/Applications/Unity Hub.app" "$WORK/Applications/Unity"
mkdir -p "$WORK/Applications/Unity Hub.app/Contents/MacOS"
printf '#!/bin/bash\n_e2e_unity_hub "$@"\n' > "$WORK/Applications/Unity Hub.app/Contents/MacOS/Unity Hub"
chmod +x "$WORK/Applications/Unity Hub.app/Contents/MacOS/Unity Hub"

section "Instalacje w tle – Unity: zerwane połączenie, dołączenie, zajęte"
li_reset
echo 14 > "$WORK/unity-hub.slow"
li_start unity _builder long 1 unity 6000.6.8f1 ios; first=$LI_PID
if li_wait 30 li_has unity "Pobieranie i rozpakowywanie"; then
  # The clock is corrected meanwhile: kern.boottime moves, the same start of the system goes on.
  echo 1234567890 > "$WORK/boottime"
  li_drop
  li_start second _builder long 1 unity 6000.6.8f1 ios; second=$LI_PID
  li_start other _builder long 1 unity 6000.6.9f1; other=$LI_PID
  wait "$other"; code=$?
  expect_code "Unity: inna instalacja w trakcie – kod 14" "$code" 14 "$(cat "$LIO/other")"
  expect "Unity: inna instalacja w trakcie – komunikat" "$(cat "$LIO/other")" "trwa już inna instalacja: Unity 6000.6.8f1 (ios)" "niczego nie zmieniono"
  wait "$second"; code=$?
  expect_code "Unity: to samo drugi raz – kod 0" "$code" 0 "$(cat "$LIO/second")"
  expect "Unity: to samo drugi raz dołącza do trwającej" "$(cat "$LIO/second")" "Ta instalacja już trwa" "✔ Unity 6000.6.8f1"
fi
wait "$first"; code=$?
out="$(cat "$LIO/unity")"
expect_code "Unity: zerwane połączenie – kod 0" "$code" 0 "$out"
expect "Unity: zerwane połączenie – śledzenie wznowione" "$out" "instalacja trwa na nim dalej" "✔ Unity 6000.6.8f1"
expect_not "Unity: znacznik nie trafia do wyniku" "$out$(cat "$LIO/second")" "CMCR:SU-RUN"
[ "$(li_count "unity-hub install --version 6000.6.8f1")" = 1 ] && pass "Unity: jedna instalacja" || fail "Unity: liczba instalacji" "$(fakelog)"
# Followed from the exact byte: no line twice, none missing.
[ "$(grep -c '^→ Unity Hub' "$LIO/unity")" = 1 ] && [ "$(sort "$LIO/unity" | grep '^… Pobieranie' | uniq -d | wc -l | tr -d ' ')" = 0 ] \
  && pass "Unity: po wznowieniu bez powtórzonych wierszy" || fail "Unity: powtórzone wiersze" "$out"
expect "instalacja nie pozwala iMacowi zasnąć" "$(fakelog)" "caffeinate -ims -w"
[ "$(stat -f %Lp "$LI/unity")" = 700 ] && pass "stan instalacji: folder 0700" || fail "stan instalacji: prawa" "$(ls -ld "$LI/unity")"
grep -rqF -- "$PASSWORD" "$LI" && fail "hasło zapisane w stanie lub dzienniku instalacji" || pass "stan i dziennik instalacji bez hasła"
[ -z "$(find /tmp -maxdepth 1 -name 'cmcr-run.*' -path "$(li_state unity tmp)" 2>/dev/null)" ] && pass "folder tymczasowy instalacji usunięty" || fail "został folder tymczasowy instalacji"

section "Instalacje w tle – Unity: zastój, cichy instalator, przerwanie, utrata procesu"
li_reset; : > "$WORK/unity-hub.stall"
out="$(ctlpw _builder long 1 unity 6000.6.7f1 --stall 4)"; code=$?
expect_code "Unity: zastój pobierania – kod 12" "$code" 12 "$out"
expect "Unity: zastój pobierania – komunikat" "$out" "pobieranie stoi od" "przerwano"
expect_not "Unity: zastój to nie sukces" "$out" "✔"
li_reset; echo 9 > "$WORK/unity-hub.silent"
out="$(ctlpw _builder long 1 unity 6000.6.7f1 --stall 3 --max 5)"; code=$?
expect_code "Unity: cicha instalacja nie jest zastojem ani nie jest przerywana limitem – kod 0" "$code" 0 "$out"
expect "Unity: cicha instalacja – postęp" "$out" "… Instalowanie"
li_reset; echo 14 > "$WORK/unity-hub.silent"
out="$(ctlpw _builder long 1 unity 6000.6.2f1 --max 2 --grace 3)"; code=$?
expect_code "Unity: instalowanie dłuższe niż wszystkie limity – kod 13" "$code" 13 "$out"
expect "Unity: instalowanie dłuższe niż wszystkie limity – działa dalej" "$out" "nie przerywam go w połowie, działa dalej"
li_unity_ended() { [ "$(li_state unity phase)" = done ]; }
li_wait 30 li_unity_ended
[ "$(li_state unity rc)" = 0 ] && pass "Unity: instalowanie po limicie dokończone" || fail "Unity: instalowanie po limicie" "$(cat "$LI/unity/state")"
li_reset; echo 60 > "$WORK/unity-hub.slow"
li_start int _builder long 1 unity 6000.6.6f1
if li_wait 30 li_has int "Pobieranie i rozpakowywanie"; then
  worker="$(li_state unity worker)"
  kill -INT "$LI_PID"; li_end 60; code=$?
  expect_code "Unity: przerwanie – kod 130" "$code" 130 "$(cat "$LIO/int")"
  expect "Unity: przerwanie – potwierdzenie z iMaca" "$(cat "$LIO/int")" "▸ Zatrzymano instalację na komputerze."
  li_wait 10 li_gone "$worker" && pass "Unity: przerwana instalacja nie działa" || fail "Unity: po przerwaniu działa dalej" "$(ps -p "$worker")"
else fail "Unity: przerwanie – instalacja nie ruszyła" "$(cat "$LIO/int")"; kill "$LI_PID"; fi
li_reset; echo 12 > "$WORK/unity-hub.silent"
li_start int2 _builder long 1 unity 6000.6.6f1
if li_wait 30 li_has int2 "… Instalowanie"; then
  kill -INT "$LI_PID"; li_end 60
  expect "przerwanie w trakcie instalowania – odmowa z wyjaśnieniem" "$(cat "$LIO/int2")" "nie przerywam go w połowie"
  out="$(ctlpw _builder long 1 unity 6000.6.6f1)"; code=$?
  expect_code "nieprzerwana instalacja dokończona – kod 0" "$code" 0 "$out"
  expect "nieprzerwana instalacja dokończona" "$out" "Unity 6000.6.6f1"
else fail "przerwanie w trakcie instalowania – instalacja nie ruszyła" "$(cat "$LIO/int2")"; kill "$LI_PID"; fi
li_reset; echo 60 > "$WORK/unity-hub.slow"
li_start lost _builder long 1 unity 6000.6.5f1
if li_wait 30 li_has lost "Pobieranie i rozpakowywanie"; then
  pid="$(li_state unity pid)"; worker="$(li_state unity worker)"
  kill -KILL "$pid"; li_end 60; code=$?
  expect_code "utracona instalacja – kod 15, nie sukces" "$code" 15 "$(cat "$LIO/lost")"
  expect "utracona instalacja – komunikat" "$(cat "$LIO/lost")" "bez wyniku – nie wiadomo, czy się udała"
  out="$(ctlpw _builder long 1 unity 6000.6.5f1)"; code=$?
  expect_code "procesy bez nadzoru – druga instalacja nie rusza (kod 14)" "$code" 14 "$out"
  pkill -KILL -g "$worker"; sleep 1
  rm -f "$WORK"/unity-hub.*
  out="$(ctlpw _builder long 1 unity 6000.6.5f1)"; code=$?
  expect_code "po utracie – ponowna instalacja, kod 0" "$code" 0 "$out"
else fail "utracona instalacja – nie ruszyła" "$(cat "$LIO/lost")"; kill "$LI_PID"; fi
li_reset; echo 20 > "$WORK/unity-hub.slow"
li_start reboot _builder long 1 unity 6000.6.10f1
if li_wait 30 li_has reboot "Pobieranie i rozpakowywanie"; then
  worker="$(li_state unity worker)"
  echo INNY-START > "$WORK/bootsession"; li_end 60; code=$?
  expect_code "komputer uruchomiony ponownie – kod 15" "$code" 15 "$(cat "$LIO/reboot")"
  expect "komputer uruchomiony ponownie – komunikat" "$(cat "$LIO/reboot")" "komputer uruchomił się ponownie przed końcem instalacji"
  rm -f "$WORK/bootsession"; kill -KILL "$(li_state unity pid)"; pkill -KILL -g "$worker"; sleep 1
else fail "ponowne uruchomienie – instalacja nie ruszyła" "$(cat "$LIO/reboot")"; kill "$LI_PID"; fi
li_reset; : > "$WORK/unity-hub.fail"
out="$(ctlpw _builder long 1 unity 6000.6.4f1)"; code=$?
expect_code "nieudana instalacja – prawdziwy kod" "$code" 1 "$out"
li_reset; mkdir -p "$WORK/obcy"; ln -s "$WORK/obcy" "$LI"
out="$(ctlpw _builder long 1 unity 6000.6.4f1)"; code=$?
expect_code "folder stanu jako dowiązanie – odmowa" "$code" 70 "$out"
[ -z "$(ls -A "$WORK/obcy")" ] && pass "folder stanu jako dowiązanie: nic nie zapisano" || fail "zapisano przez dowiązanie" "$(ls "$WORK/obcy")"
rm -f "$LI"

section "Instalacje w tle – wyłączenie i restart w trakcie instalacji"
li_bg="$(ctlpw exec '/bin/bash --noprofile --norc -c "type shutdown pmset" 2>&1 | grep -c "is a function"' 1 --root | tail -1)"
li_reset; echo 60 > "$WORK/unity-hub.slow"
li_start power _builder long 1 unity 6000.6.3f1
if [ "$li_bg" != 2 ]; then fail "atrapy niewidoczne w procesie w tle – testy zasilania pominięte" "$li_bg"
elif li_wait 30 li_has power "Pobieranie i rozpakowywanie"; then
  for cmd in "power shutdown 1" "power restart 1" "power-later shutdown 5 1" "power-later restart 0 1"; do
    out="$(ctlpw $cmd --yes)"; code=$?
    expect_code "$cmd w trakcie instalacji – odmowa, kod 1" "$code" 1 "$out"
    expect "$cmd w trakcie instalacji – komunikat" "$out" "✘ Trwa instalacja: Unity 6000.6.3f1 (od " "Poczekaj, aż się skończy" "--force"
  done
  LI_CFG="$WORK/long-config"; mkdir -p "$LI_CFG"; cp "$WORK/config/hosts.json" "$WORK/config/settings.json" "$LI_CFG/"
  echo '{"end":{"warn":false,"collect":false,"quitApps":false,"cleanShared":false,"cleanDownloads":false,"logout":false,"power":"shutdown"}}' > "$LI_CFG/classroom.json"
  out="$(CMCR_CONFIG_DIR="$LI_CFG" ctlpw lesson end 1 --no-wait --yes </dev/null)"; code=$?
  expect_code "koniec zajęć w trakcie instalacji – kod 1" "$code" 1 "$out"
  expect "koniec zajęć w trakcie instalacji – krok nieudany z nazwą instalacji" "$out" "Wyłącz" "Trwa instalacja: Unity 6000.6.3f1 (od "
  sleep 3
  expect_not "w trakcie instalacji nic nie wyłączono" "$(fakelog)" "shutdown -"
  out="$(ctlpw power sleep 1 --force --yes)"; code=$?
  expect_code "power sleep --force – kod 2" "$code" 2 "$out"
  out="$(ctlpw power-later sleep 5 1 --force --yes)"; code=$?
  expect_code "power-later sleep --force – kod 2" "$code" 2 "$out"
  out="$(ctlpw power shutdown 1 --force --yes)"; code=$?
  expect_code "power shutdown --force – kod 0" "$code" 0 "$out"
  li_wait 10 li_logged "shutdown -h now" && pass "power shutdown --force: wyłączono" || fail "power shutdown --force" "$(fakelog)"
  # Nothing is left of the installation but its state: it must not keep the Mac on.
  worker="$(li_state unity worker)"; kill -KILL "$(li_state unity pid)"; pkill -KILL -g "$worker"; li_end 60
  clear_fakelog
  out="$(ctlpw power restart 1 --yes)"; code=$?
  expect_code "stan po przerwanej instalacji nie blokuje restartu – kod 0" "$code" 0 "$out"
  li_wait 10 li_logged "shutdown -r now" && pass "stan po przerwanej instalacji: uruchomiono ponownie" || fail "restart po przerwanej instalacji" "$(fakelog)"
else fail "zasilanie w trakcie instalacji – instalacja nie ruszyła" "$(cat "$LIO/power")"; kill "$LI_PID"; fi

section "Unity – dodawanie modułów (cmcrctl unity modules)"
li_reset
out="$(ctlpw unity modules 6000.6 1 </dev/null)"; code=$?
expect_code "unity modules bez --modules – kod 2" "$code" 2 "$out"
echo '{"offset": 0, "limit": 10, "total": 0, "results": []}' > "$WORK/unity-puste.json"
export CMCR_E2E_UNITY_RELEASES="$WORK/unity-puste.json"
out="$(ctlpw unity modules 6000.6.8f1 1 --modules ios </dev/null)"; code=$?
expect_code "unity modules: moduł już jest – kod 0" "$code" 0 "$out"
expect "unity modules: moduł już jest – pominięto" "$out" "ma już te moduły: ios – pominięto"
out="$(ctlpw unity modules 6000.6.8f1 1 --modules android </dev/null)"; code=$?
expect_code "unity modules: nowy moduł – kod 0" "$code" 0 "$out"
expect "unity modules: wynik sprawdzony na dysku" "$out" "✔ Unity 6000.6.8f1" "moduły: android"
out="$(ctlpw unity modules 6000.6.1f1 1 --modules ios </dev/null)"; code=$?
expect_code "unity modules: brak edytora – kod 1" "$code" 1 "$out"
expect "unity modules: brak edytora – komunikat" "$out" "nie ma edytora Unity 6000.6.1f1"
: > "$WORK/unity-hub.nomodules"
out="$(ctlpw unity modules 6000.6.5f1 1 --modules ios </dev/null)"; code=$?
expect_code "unity modules: Hub nic nie dodał mimo kodu 0 – błąd" "$code" 1 "$out"
expect "unity modules: Hub nic nie dodał – komunikat" "$out" "brakuje: ios"
unset CMCR_E2E_UNITY_RELEASES

section "Instalacje w tle – Homebrew"
li_brew() { li_reset; mkdir -p "$WORK/brew/latest" "$WORK/brew/installed" "$WORK/brew/app"; echo 2.0 > "$WORK/brew/latest/firefox"; echo "Firefox.app" > "$WORK/brew/app/firefox"; }
li_brew; echo 8 > "$WORK/brew/download.steps"
li_start brew brew "install --cask firefox" 1
if li_wait 30 li_logged "brew fetch"; then sleep 2; li_drop; fi
li_end 90; code=$?; out="$(cat "$LIO/brew")"
expect_code "brew install: zerwane połączenie – kod 0" "$code" 0 "$out"
expect "brew install: zerwane połączenie – wznowione do końca" "$out" "instalacja trwa na nim dalej" "successfully upgraded"
expect "brew install: hasło tylko przez askpass" "$(fakelog)" "brew: askpass ok"
grep -rqF -- "$PASSWORD" "$LI" && fail "brew: hasło w stanie instalacji" || pass "brew: stan instalacji bez hasła"
li_brew; : > "$WORK/brew/stall"
out="$(ctlpw _builder long 1 brew "install --cask firefox" --stall 4)"; code=$?
expect_code "brew install: zastój – kod 12" "$code" 12 "$out"
[ ! -e "$WORK/brew/installed/firefox" ] && pass "brew install: zastój – nic nie zainstalowano" || fail "brew install: zastój, a program jest"
li_brew; echo 10 > "$WORK/brew/install.delay"
li_start brewint brew "install --cask firefox" 1
if li_wait 40 li_logged "brew install --cask"; then
  sleep 1; kill -INT "$LI_PID"; li_end 60
  expect "brew install: podmiana programu nie jest przerywana" "$(cat "$LIO/brewint")" "nie przerywam go w połowie"
  li_done() { [ -e "$WORK/brew/installed/firefox" ]; }
  li_wait 30 li_done && pass "brew install: dokończony po „Przerwij”" || fail "brew install: niedokończony"
else fail "brew install: instalowanie nie ruszyło" "$(cat "$LIO/brewint")"; kill "$LI_PID"; fi
li_ended() { [ "$(li_state brew phase)" = done ]; }
li_wait 30 li_ended

section "Instalacje w tle – instalator z adresu (root)"
if [ -e "$WORK/in/Test Pakiet.pkg" ] || { mkdir -p "$WORK/pkgroot/cmcr"; echo x > "$WORK/pkgroot/cmcr/p.txt"; pkgbuild --quiet --root "$WORK/pkgroot" \
     --identifier pl.cmcr.e2e --version 1.0 --install-location /tmp/cmcr-e2e-never "$WORK/in/Test Pakiet.pkg" >/dev/null 2>&1; }; then
  URL="file://$WORK/in/Test%20Pakiet.pkg"
  li_reset; echo 8 > "$WORK/curl.slow"
  li_start url install-url "$URL?token=TAJNY" 1 --allow-unsigned
  if li_wait 30 li_logged "caffeinate"; then sleep 3; li_drop; fi
  li_end 90; code=$?; out="$(cat "$LIO/url")"
  expect_code "install-url: zerwane połączenie – kod 0" "$code" 0 "$out"
  expect "install-url: zerwane połączenie – zainstalowano" "$out" "instalacja trwa na nim dalej" "Zainstalowano pakiet"
  [ "$(li_count "installer -pkg")" = 1 ] && pass "install-url: zainstalowano raz" || fail "install-url: liczba instalacji" "$(fakelog)"
  grep -rq "TAJNY" "$LI/url" "$LIO/url" && fail "install-url: token z adresu w stanie, dzienniku albo wyniku" || pass "install-url: stan, dziennik i wynik bez tokenu z adresu"
  grep -q "TAJNY" "$WORK/config/actions.log" && fail "install-url: token z adresu w dzienniku działań" || pass "install-url: dziennik działań bez tokenu z adresu"
  li_reset; : > "$WORK/curl.stall"
  out="$(ctlpw _builder long 1 url "$URL" --allow-unsigned --stall 4)"; code=$?
  expect_code "install-url: zastój – kod 12" "$code" 12 "$out"
  expect_not "install-url: zastój – instalator nie uruchomiony" "$(fakelog)" "installer -pkg"
  li_reset; echo 30 > "$WORK/curl.slow"
  out="$(ctlpw _builder long 1 url "$URL" --allow-unsigned --max 4)"; code=$?
  expect_code "install-url: limit czasu – kod 13" "$code" 13 "$out"
  li_reset; echo 6 > "$WORK/curl.slow"
  out="$(ctlpw _builder long 1 url "$URL" --allow-unsigned --log 1000)"; code=$?
  expect_code "dziennik skracany w trakcie – kod 0" "$code" 0 "$out"
  expect "dziennik skracany w trakcie – wynik widoczny" "$out" "Zainstalowano pakiet"
else fail "pkgbuild niedostępny – pominięto testy instalatora z adresu"; fi
li_reset
