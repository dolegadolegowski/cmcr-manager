# shellcheck shell=bash
# Android Studio updated through Homebrew by CMCR's own action (Scripts+CaskUpdates.swift, `cmcrctl cask-update`):
# metadata refreshed first, progress lines while downloading, stall and time limits, a brew already running, the app
# open in a student's session (skipped, or closed with „Zakończ” + SIGTERM – never SIGKILL), an app installed without
# Homebrew, free space, the read-only check and Ctrl-C. The fake brew of fakes.sh (brew/… control files) stands for
# Homebrew. Sourced by Tests/e2e/run.sh (helpers and $WORK $CTL $PASSWORD $ME come from there).

LA_B="$WORK/brew"
LA_APP="$WORK/Applications/Android Studio.app"
LA_OUT="$WORK/lab-android"
mkdir -p "$LA_OUT"
LA_PIDS=""
# la_reset INSTALLED LATEST [APP-VERSION] – Homebrew offers LATEST; INSTALLED „-” = not installed by Homebrew; the app on
# disk at APP-VERSION (default INSTALLED; „-” = no app).
la_reset() {
  local p
  for p in $LA_PIDS; do kill -KILL "$p" 2>/dev/null; done
  LA_PIDS=""
  rm -rf "$LA_B" "$WORK/brew-cache" "$WORK/cask-state" "$LA_APP" "$WORK/spctl.override"
  mkdir -p "$LA_B/latest" "$LA_B/installed"
  echo "$2" > "$LA_B/latest/android-studio"
  [ "$1" = - ] || echo "$1" > "$LA_B/installed/android-studio"
  local v="${3:-$1}"
  if [ "$v" != - ]; then
    mkdir -p "$LA_APP/Contents/MacOS"
    cp /bin/sleep "$LA_APP/Contents/MacOS/studio"
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleExecutable</key><string>studio</string><key>CFBundleIdentifier</key><string>com.google.android.studio</string><key>CFBundleShortVersionString</key><string>%s</string></dict></plist>\n' "$v" \
      > "$LA_APP/Contents/Info.plist"
    codesign --force --sign - "$LA_APP" >/dev/null 2>&1
  fi
  clear_fakelog
}
la_version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$LA_APP/Contents/Info.plist" 2>/dev/null; }
la_wait() { # la_wait SECONDS COMMAND… – polls until the command succeeds
  local i limit=$(($1 * 10)); shift
  for i in $(seq 1 "$limit"); do "$@" && return 0; sleep 0.1; done; return 1
}
la_upgrades() { grep -c "brew upgrade --cask android-studio" "$WORK/fake.log" 2>/dev/null || true; }
# la_open – the IDE running in the test user's session (a process from the app's bundle).
# Started outside the shell's job table (a subshell), so the end of a killed process prints no job message.
la_open() { LA_PIDS="$LA_PIDS $( ( "$LA_APP/Contents/MacOS/studio" 300 </dev/null >/dev/null 2>&1 & echo $! ) )"; sleep 0.3; }
la_build() { ctlpw _builder cask-upgrade 1 "$@"; }

section "Android Studio – aktualne"
la_reset 2.0 2.0
out="$(la_build)"; code=$?
expect_code "aktualne: kod 0" "$code" 0 "$out"
expect "aktualne: komunikat" "$out" "✔ Android Studio jest aktualne (2.0) – pominięto." "Homebrew 7.0.15"
expect "aktualne: najpierw brew update" "$(fakelog)" "brew update --quiet"
expect_not "aktualne: bez brew upgrade" "$(fakelog)" "brew upgrade"

section "Android Studio – aktualizacja z postępem"
la_reset 1.0 2.0
echo 4 > "$LA_B/download.steps"
out="$(la_build --heartbeat 1)"; code=$?
expect_code "aktualizacja: kod 0" "$code" 0 "$out"
expect "aktualizacja: postęp pobierania (MB, %, MB/s)" "$out" "… Pobieranie: " " z 3 MB (" "%)" "MB/s"
expect "aktualizacja: wynik" "$out" "→ Android Studio: zainstalowana wersja 1.0, dostępna 2.0" \
  "✔ Android Studio 2.0 zainstalowane (było 1.0)." "was successfully upgraded"
log="$(fakelog)"
expect "aktualizacja: brew upgrade przez askpass, z curlrc ograniczającym wolne pobieranie" "$log" \
  "brew upgrade --cask android-studio" "brew: askpass ok" "speed-limit = 10240" "speed-time = 120" "brew cleanup android-studio"
case "$log" in
  *"brew update"*"brew upgrade --cask android-studio"*) pass "aktualizacja: brew update przed brew upgrade" ;;
  *) fail "aktualizacja: kolejność brew update / upgrade" "$log" ;;
esac
[ "$(la_version)" = 2.0 ] && pass "aktualizacja: nowa wersja na dysku" || fail "aktualizacja: wersja na dysku" "$(la_version)"
# Real Gatekeeper refuses the ad-hoc signed test app: the quarantine flag stays.
expect "aktualizacja: Gatekeeper odrzucił – kwarantanna zostaje" "$out" "Gatekeeper nie potwierdził podpisu"
xattr -p com.apple.quarantine "$LA_APP" >/dev/null 2>&1 && pass "aktualizacja: flaga kwarantanny nie zdjęta bez spctl" \
  || fail "aktualizacja: flaga kwarantanny zdjęta mimo odrzucenia" "$(xattr -l "$LA_APP")"
[ "$(cat "$WORK/cask-state/android-studio.rc" 2>/dev/null)" = 0 ] && [ ! -e "$WORK/cask-state/android-studio.pid" ] \
  && pass "aktualizacja: wynik zapisany na komputerze, plik pid usunięty" || fail "aktualizacja: stan" "$(ls -la "$WORK/cask-state")"
expect_not "aktualizacja: pobrany obraz usunięty (brew cleanup)" "$(ls "$WORK/brew-cache/downloads" 2>&1)" ".dmg"

section "Android Studio – kwarantanna zdjęta po zaakceptowaniu przez Gatekeeper"
la_reset 1.0 2.0
: > "$WORK/spctl.override"
out="$(la_build)"; code=$?
expect_code "kwarantanna: kod 0" "$code" 0 "$out"
expect "kwarantanna: komunikat" "$out" "Podpis potwierdzony – zdjęto flagę kwarantanny"
xattr -p com.apple.quarantine "$LA_APP" >/dev/null 2>&1 && fail "kwarantanna: flaga została" "$(xattr -l "$LA_APP")" \
  || pass "kwarantanna: flaga zdjęta"
case "$(fakelog)" in
  *"spctl --assess --type execute"*) pass "kwarantanna: najpierw spctl --assess" ;;
  *) fail "kwarantanna: brak spctl --assess" "$(fakelog)" ;;
esac
rm -f "$WORK/spctl.override"

section "Android Studio – pobieranie stoi"
la_reset 1.0 2.0
: > "$LA_B/stall"
out="$(la_build --stall 3 --heartbeat 1)"; code=$?
expect_code "stoi: kod 12" "$code" 12 "$out"
expect "stoi: komunikat" "$out" "✘ Pobieranie stoi od 3 s (1 MB z 3 MB) – przerwano" "pobrana część zostanie wykorzystana"
sleep 0.5
left="$(pgrep -f 'sleep 3600' 2>/dev/null)"
[ -z "$left" ] && pass "stoi: brew zatrzymany (żaden proces nie został)" || fail "stoi: zostały procesy" "$(ps -o pid=,command= -p "$(echo $left | tr ' ' ',')")"
ls "$WORK/brew-cache/downloads/"*.incomplete >/dev/null 2>&1 && pass "stoi: pobrana część zachowana" \
  || fail "stoi: brak pliku .incomplete" "$(ls -la "$WORK/brew-cache/downloads" 2>&1)"
[ "$(la_version)" = 1.0 ] && pass "stoi: aplikacja nietknięta" || fail "stoi: wersja" "$(la_version)"

section "Android Studio – brew update za długo"
la_reset 1.0 2.0
echo 10 > "$LA_B/update.slow"
out="$(la_build --update-timeout 2)"; code=$?
expect_code "brew update: kod 13" "$code" 13 "$out"
expect "brew update: komunikat" "$out" "✘ brew update nie skończył się w 2 s – sprawdź internet"
expect_not "brew update: bez brew upgrade" "$(fakelog)" "brew upgrade"
rm -f "$LA_B/update.slow"

section "Android Studio – limit czasu całej aktualizacji"
la_reset 1.0 2.0
printf '20\n' > "$LA_B/download.steps"
out="$(la_build --max 3 --heartbeat 1)"; code=$?
expect_code "limit w trakcie pobierania: kod 13" "$code" 13 "$out"
expect "limit w trakcie pobierania: komunikat" "$out" "✘ Aktualizacja trwa dłużej niż 3 s (pobrano " "– przerwano"
[ "$(la_version)" = 1.0 ] && pass "limit w trakcie pobierania: aplikacja nietknięta" || fail "limit: wersja" "$(la_version)"
# In the install phase brew is never stopped half-way through moving the app: it finishes by itself.
la_reset 1.0 2.0
printf '1\n' > "$LA_B/download.steps"; printf '1\n' > "$LA_B/download.delay"; printf '6\n' > "$LA_B/install.delay"
out="$(la_build --max 4 --grace 2 --heartbeat 1)"; code=$?
expect_code "limit w trakcie instalowania: kod 13" "$code" 13 "$out"
expect "limit w trakcie instalowania: komunikat" "$out" "… Instalowanie: montowanie obrazu i kopiowanie Android Studio.app" \
  "nie przerywam go w trakcie kopiowania"
la_installed() { [ "$(la_version)" = 2.0 ]; }
la_wait 15 la_installed && pass "limit w trakcie instalowania: brew dokończył instalację" \
  || fail "limit w trakcie instalowania: brew przerwany" "$(la_version)"

section "Android Studio – otwarte u ucznia"
la_reset 1.0 2.0
la_open
out="$(la_build)"; code=$?
expect_code "otwarte: kod 10" "$code" 10 "$out"
expect "otwarte: komunikat z kontem" "$out" "↷ Android Studio jest otwarte u: $ME – pominięto" "--quit-running"
expect_not "otwarte: bez brew upgrade" "$(fakelog)" "brew upgrade"

section "Android Studio – zamknięcie u ucznia: „Zakończ”, potem SIGTERM"
la_reset 1.0 2.0
la_open; ide="${LA_PIDS##* }"
out="$(la_build --quit-running --quit-users "$ME" --quit-wait 1 --term-wait 3)"; code=$?
expect_code "zamknięcie: kod 0" "$code" 0 "$out"
expect "zamknięcie: kolejne kroki" "$out" "→ Zamykanie Android Studio u: $ME" "wysyłam SIGTERM" "✔ Zamknięto Android Studio." \
  "✔ Android Studio 2.0 zainstalowane"
expect "zamknięcie: polecenie „Zakończ” w sesji ucznia (Apple Event po identyfikatorze)" "$(fakelog)" \
  "gui-sudo: -H -u $ME" "gui-exec: /usr/bin/osascript" "com.google.android.studio" "sudo kill -TERM $ide"
ps -p "$ide" >/dev/null 2>&1 && fail "zamknięcie: proces nadal działa" || pass "zamknięcie: proces zakończony"

section "Android Studio – nie daje się zamknąć (ignoruje SIGTERM)"
la_reset 1.0 2.0
mkdir -p "$LA_APP/Contents/jbr/Contents/Home/bin"
cp /bin/bash "$LA_APP/Contents/jbr/Contents/Home/bin/java"
codesign --force --sign - "$LA_APP/Contents/jbr/Contents/Home/bin/java" >/dev/null 2>&1
stubborn="$( ( env -u BASH_ENV "$LA_APP/Contents/jbr/Contents/Home/bin/java" --noprofile --norc -c "trap '' TERM; while :; do sleep 1; done" </dev/null >/dev/null 2>&1 & echo $! ) )"
LA_PIDS="$LA_PIDS $stubborn"; sleep 0.3
out="$(la_build --quit-running --quit-users "$ME" --quit-wait 1 --term-wait 2)"; code=$?
expect_code "nie zamknięte: kod 10" "$code" 10 "$out"
expect "nie zamknięte: komunikat" "$out" "✘ Android Studio nie zamknęło się u: $ME" "pominięto, nic nie zmieniono"
expect_not "nie zamknięte: bez brew upgrade" "$(fakelog)" "brew upgrade"
expect_not "nie zamknięte: nigdy SIGKILL" "$(fakelog)" "kill -KILL"
ps -p "$stubborn" >/dev/null 2>&1 && pass "nie zamknięte: proces nie został zabity (bez SIGKILL)" || fail "nie zamknięte: proces zniknął"

# Przegląd LAB-01: the check that counts runs after the download, right before Homebrew replaces the app – a student
# who opens Android Studio while it downloads is not cut off (skipped, or closed only with --quit-running).
la_fetched() { ls "$WORK/brew-cache/downloads/"*--android-studio-2.0.dmg >/dev/null 2>&1; }
la_fetching() { ls "$WORK/brew-cache/downloads/"*.incomplete >/dev/null 2>&1; }
section "Android Studio – otwarte w trakcie pobierania (przegląd LAB-01)"
la_reset 1.0 2.0
printf '4\n' > "$LA_B/download.steps"; printf '1\n' > "$LA_B/download.delay"
la_build --heartbeat 1 > "$LA_OUT/late.out" 2>&1 &
late=$!
if la_wait 20 la_fetching; then
  la_open
  wait "$late"; code=$?
  out="$(cat "$LA_OUT/late.out")"
  expect_code "otwarte w trakcie pobierania: kod 10" "$code" 10 "$out"
  expect "otwarte w trakcie pobierania: pominięto z kontem ucznia" "$out" "↷ Android Studio jest otwarte u: $ME – pominięto" \
    "nowa wersja jest już pobrana"
  expect_not "otwarte w trakcie pobierania: bez brew upgrade" "$(fakelog)" "brew upgrade"
  [ "$(la_version)" = 1.0 ] && pass "otwarte w trakcie pobierania: aplikacja nietknięta" \
    || fail "otwarte w trakcie pobierania: wersja" "$(la_version)"
  la_fetched && pass "otwarte w trakcie pobierania: pobrana wersja zostaje w pamięci podręcznej" \
    || fail "otwarte w trakcie pobierania: brak pobranego obrazu" "$(ls -la "$WORK/brew-cache/downloads" 2>&1)"
  # Closed later: the next run installs from the cache, without downloading again.
  for p in $LA_PIDS; do kill -KILL "$p" 2>/dev/null; done; LA_PIDS=""; sleep 0.3
  clear_fakelog
  out="$(la_build)"; code=$?
  expect_code "następna próba: kod 0" "$code" 0 "$out"
  expect "następna próba: z pamięci podręcznej" "$(fakelog)" "brew: android-studio 2.0 z pamięci podręcznej"
  expect_not "następna próba: bez ponownego pobierania" "$out" "… Pobieranie:"
else
  kill "$late" 2>/dev/null; wait "$late" 2>/dev/null
  fail "otwarte w trakcie pobierania: pobieranie nie ruszyło" "$(cat "$LA_OUT/late.out")"
fi
la_reset 1.0 2.0
printf '4\n' > "$LA_B/download.steps"; printf '1\n' > "$LA_B/download.delay"
la_build --quit-running --quit-users "$ME" --quit-wait 1 --term-wait 3 > "$LA_OUT/lateq.out" 2>&1 &
late=$!
if la_wait 20 la_fetching; then
  la_open; ide="${LA_PIDS##* }"
  wait "$late"; code=$?
  out="$(cat "$LA_OUT/lateq.out")"
  expect_code "zamknięcie po pobraniu: kod 0" "$code" 0 "$out"
  expect "zamknięcie po pobraniu: zamknięte, potem zainstalowane" "$out" "→ Zamykanie Android Studio u: $ME" \
    "✔ Zamknięto Android Studio." "✔ Android Studio 2.0 zainstalowane (było 1.0)."
  case "$(fakelog)" in
    *"brew fetch --cask android-studio"*"gui-exec: /usr/bin/osascript"*"brew upgrade --cask android-studio"*)
      pass "zamknięcie po pobraniu: kolejność brew fetch → „Zakończ” → brew upgrade" ;;
    *) fail "zamknięcie po pobraniu: kolejność" "$(fakelog)" ;;
  esac
  ps -p "$ide" >/dev/null 2>&1 && fail "zamknięcie po pobraniu: proces nadal działa" || pass "zamknięcie po pobraniu: proces zakończony"
else
  kill "$late" 2>/dev/null; wait "$late" 2>/dev/null
  fail "zamknięcie po pobraniu: pobieranie nie ruszyło" "$(cat "$LA_OUT/lateq.out")"
fi

# Przegląd LAB-22: the close is confirmed for named accounts. Here the confirmation named another account
# (cmcr-e2e-jan) and the test user opens Android Studio while it downloads – like a student of the next lesson: the Mac
# is skipped and that student named; nothing is closed, nothing installed.
la_reset 1.0 2.0
printf '4\n' > "$LA_B/download.steps"; printf '1\n' > "$LA_B/download.delay"
la_build --quit-running --quit-users cmcr-e2e-jan --quit-wait 1 --term-wait 3 > "$LA_OUT/late22.out" 2>&1 &
late=$!
if la_wait 20 la_fetching; then
  la_open; ide="${LA_PIDS##* }"
  wait "$late"; code=$?
  out="$(cat "$LA_OUT/late22.out")"
  expect_code "inne konto po potwierdzeniu (LAB-22): kod 10" "$code" 10 "$out"
  expect "inne konto po potwierdzeniu (LAB-22): pominięto, konto wymienione" "$out" \
    "↷ Android Studio jest otwarte u: $ME – pominięto: zamknięcia nie potwierdzono dla: $ME" \
    "nowa wersja jest już pobrana" "potwierdź ponownie „Zamknij i aktualizuj…”"
  expect_not "inne konto po potwierdzeniu (LAB-22): bez zamykania" "$out" "→ Zamykanie"
  log="$(fakelog)"
  expect_not "inne konto po potwierdzeniu (LAB-22): bez „Zakończ”" "$log" "gui-exec: /usr/bin/osascript"
  expect_not "inne konto po potwierdzeniu (LAB-22): bez SIGTERM" "$log" "kill -TERM"
  expect_not "inne konto po potwierdzeniu (LAB-22): bez brew upgrade" "$log" "brew upgrade"
  ps -p "$ide" >/dev/null 2>&1 && pass "inne konto po potwierdzeniu (LAB-22): Android Studio ucznia działa dalej" \
    || fail "inne konto po potwierdzeniu (LAB-22): proces ucznia zakończony"
  [ "$(la_version)" = 1.0 ] && pass "inne konto po potwierdzeniu (LAB-22): aplikacja nietknięta" \
    || fail "inne konto po potwierdzeniu (LAB-22): wersja" "$(la_version)"
else
  kill "$late" 2>/dev/null; wait "$late" 2>/dev/null
  fail "inne konto po potwierdzeniu (LAB-22): pobieranie nie ruszyło" "$(cat "$LA_OUT/late22.out")"
fi
# Somebody the confirmation did not name has it open already when the update starts: skipped before the download.
la_reset 1.0 2.0
la_open; ide="${LA_PIDS##* }"
out="$(la_build --quit-running --quit-users cmcr-e2e-jan --quit-wait 1 --term-wait 3)"; code=$?
expect_code "inne konto przed pobraniem (LAB-22): kod 10" "$code" 10 "$out"
expect "inne konto przed pobraniem (LAB-22): komunikat" "$out" "zamknięcia nie potwierdzono dla: $ME"
expect_not "inne konto przed pobraniem (LAB-22): bez pobierania" "$(fakelog)" "brew fetch"
expect_not "inne konto przed pobraniem (LAB-22): bez „Zakończ”" "$(fakelog)" "gui-exec: /usr/bin/osascript"
ps -p "$ide" >/dev/null 2>&1 && pass "inne konto przed pobraniem (LAB-22): proces działa dalej" \
  || fail "inne konto przed pobraniem (LAB-22): proces zakończony"

section "Android Studio – Homebrew już działa"
la_reset 1.0 2.0
printf '4\n' > "$LA_B/download.steps"; printf '2\n' > "$LA_B/download.delay"
la_build --heartbeat 1 > "$LA_OUT/first.out" 2>&1 &
first=$!
la_first_downloading() { grep -q "… Pobieranie:" "$LA_OUT/first.out" 2>/dev/null; }
if la_wait 20 la_first_downloading; then
  out="$(la_build --heartbeat 1)"; code=$?
  expect_code "druga aktualizacja: kod 0 (wynik pierwszej)" "$code" 0 "$out"
  expect "druga aktualizacja: pokazuje trwającą" "$out" "… Na tym komputerze trwa już aktualizacja Android Studio" \
    "… Pobieranie:" "✔ Android Studio 2.0 zainstalowane (było 1.0)."
  wait "$first"; code=$?
  expect_code "pierwsza aktualizacja: kod 0" "$code" 0 "$(cat "$LA_OUT/first.out")"
  [ "$(la_upgrades)" = 1 ] && pass "druga aktualizacja: brew upgrade uruchomiony raz" || fail "druga aktualizacja: liczba brew upgrade" "$(fakelog)"
else
  kill "$first" 2>/dev/null; wait "$first" 2>/dev/null
  fail "druga aktualizacja: pierwsza nie ruszyła" "$(cat "$LA_OUT/first.out")"
fi
la_reset 1.0 2.0
bash -c 'exec -a "/opt/homebrew/Library/Homebrew/brew.rb upgrade --cask cmcr-e2e-obcy" sleep 30' &
foreign=$!; sleep 0.3
out="$(la_build)"; code=$?
kill "$foreign" 2>/dev/null; wait "$foreign" 2>/dev/null
expect_code "obcy brew: kod 11" "$code" 11 "$out"
expect "obcy brew: komunikat" "$out" "✘ Na komputerze działa inne polecenie Homebrew (od "
expect_not "obcy brew: bez brew update/upgrade" "$(fakelog)" "brew u"
la_reset 1.0 2.0
: > "$LA_B/locked"
out="$(la_build)"; code=$?
expect_code "blokada Homebrew: kod 11" "$code" 11 "$out"
expect "blokada Homebrew: komunikat" "$out" "has already locked" "✘ Na komputerze działa inne polecenie Homebrew – poczekaj"

section "Android Studio – zainstalowane bez Homebrew"
la_reset - 2.0 1.5
out="$(la_build)"; code=$?
expect_code "ręczna instalacja: kod 2" "$code" 2 "$out"
expect "ręczna instalacja: komunikat" "$out" "✘ Android Studio 1.5 zainstalowano bez Homebrew" "Przejmij (zainstaluj przez Homebrew)"
expect_not "ręczna instalacja: bez instalacji" "$(fakelog)" "brew install"
out="$(la_build --adopt)"; code=$?
expect_code "przejęcie: kod 0" "$code" 0 "$out"
expect "przejęcie: brew install --cask --force" "$(fakelog)" "brew install --cask --force android-studio"
expect "przejęcie: wynik" "$out" "✔ Android Studio 2.0 zainstalowane (było 1.5)."
la_reset - 2.0 -
out="$(la_build)"; code=$?
expect_code "brak aplikacji: kod 2" "$code" 2 "$out"
expect "brak aplikacji: komunikat" "$out" "✘ Android Studio nie jest zainstalowane – zainstaluj je w dziale Instalacja › Homebrew"

section "Android Studio – miejsce na dysku"
la_reset 1.0 2.0
out="$(la_build --min-free 999999)"; code=$?
expect_code "miejsce: kod 1" "$code" 1 "$out"
expect "miejsce: komunikat" "$out" "✘ Za mało miejsca na dysku: wolne" "potrzeba ok. 999999 GB"
expect_not "miejsce: bez brew upgrade" "$(fakelog)" "brew upgrade"

section "Android Studio – stan bez zmian (Scripts.caskStatus)"
la_reset 1.0 2.0
la_open
out="$(ctlpw _builder cask-status 1)"; code=$?
expect_code "stan: kod 0" "$code" 0 "$out"
expect "stan: rekord z wersjami i kontem" "$out" "$(printf 'CMCR:CASK\tandroid-studio\t1.0\t2.0\tbrew\t%s\t\t1.0\t' "$ME")"
expect "stan: lista wersji odświeżona" "$(fakelog)" "brew update --quiet"
expect_not "stan: niczego nie instaluje" "$(fakelog)" "brew upgrade"
la_reset - 2.0 1.5
out="$(ctlpw _builder cask-status 1 --update-timeout 0)"
expect "stan: bez Homebrew" "$out" "$(printf 'CMCR:CASK\tandroid-studio\t\t2.0\tmanual\t\t\t1.5\t')"
expect_not "stan: bez odświeżania, gdy limit 0" "$(fakelog)" "brew update"

# ---- cmcrctl cask-update
section "Android Studio – cmcrctl cask-update: otwarte u ucznia, przejęcie"
la_reset 1.0 2.0
la_open
out="$(ctlpw cask-update install 1)"; code=$?
expect_code "otwarte (cmcrctl): kod 1" "$code" 1 "$out"
expect "otwarte (cmcrctl): lista pominiętych z poleceniem zamknięcia" "$out" \
  "↷ Pominięto – Android Studio otwarte u uczniów: imac01 ($ME)" "cmcrctl cask-update install 1 --quit-running"
out="$(ctlpw cask-update install 1 --quit-running </dev/null)"; code=$?
expect_code "zamknięcie (cmcrctl) bez --yes poza terminalem: kod 2" "$code" 2 "$out"
expect "zamknięcie (cmcrctl): pytanie wymienia komputer i ucznia" "$out" "imac01 ($ME)" "niezapisane zmiany" "dodaj --yes"
expect_not "zamknięcie (cmcrctl) bez potwierdzenia: nic nie zrobiono" "$(fakelog)" "brew upgrade"
# Przegląd LAB-22: with --yes the accounts named in the question reach the Mac – the test user is closed there.
out="$(ctlpw cask-update install 1 --quit-running --yes)"; code=$?
expect_code "zamknięcie (cmcrctl) z --yes: kod 0" "$code" 0 "$out"
expect "zamknięcie (cmcrctl) z --yes: zamknięte u konta, które wymieniło pytanie" "$out" \
  "→ Zamykanie Android Studio u: $ME" "✔ Zamknięto Android Studio." "✔ Android Studio 2.0 zainstalowane (było 1.0)."
expect_not "zamknięcie (cmcrctl) z --yes: nie pominięto" "$out" "zamknięcia nie potwierdzono"
la_reset - 2.0 1.5
out="$(ctlpw cask-update install 1 --adopt </dev/null)"; code=$?
expect_code "przejęcie (cmcrctl) bez --yes poza terminalem: kod 2" "$code" 2 "$out"
expect "przejęcie (cmcrctl): pytanie" "$out" "zostanie zastąpione wersją z Homebrew na 1 komputerze"
out="$(ctlpw cask-update install 1 --adopt --yes)"; code=$?
expect_code "przejęcie (cmcrctl) z --yes: kod 0" "$code" 0 "$out"
expect "przejęcie (cmcrctl): wynik" "$out" "✔ Android Studio 2.0 zainstalowane (było 1.5)."

section "Android Studio – sprawdzenie wersji (cmcrctl cask-update check)"
la_reset 1.0 2.0
la_open
out="$(ctlpw cask-update check 1)"; code=$?
expect_code "check: kod 0" "$code" 0 "$out"
expect "check: wersje i kto ma otwarte" "$out" "imac01: 1.0 → dostępna 2.0; otwarte u: $ME"
expect_not "check: niczego nie instaluje" "$(fakelog)" "brew upgrade"
la_reset - 2.0 -
out="$(ctlpw cask-update check 1)"
expect "check: brak aplikacji" "$out" "imac01: Android Studio nie jest zainstalowane"
# Other programs are handled since they are discovered on the iMacs (suites/programy.sh): not installed is no usage error.
out="$(ctlpw cask-update check 1 --cask firefox)"; code=$?
expect_code "check: programu nie ma na komputerze – kod 1" "$code" 1 "$out"
expect "check: programu nie ma na komputerze – komunikat" "$out" "Homebrew nie ma na tych komputerach programu: firefox"
out="$(ctl cask-update install 1 --cask '--force')"; code=$?
expect_code "install: token zaczynający się od - – kod 2" "$code" 2 "$out"

section "Android Studio – cmcrctl cask-update install i Ctrl-C"
la_reset 1.0 2.0
out="$(ctlpw cask-update install 1)"; code=$?
expect_code "cask-update install: kod 0" "$code" 0 "$out"
expect "cask-update install: zapowiedź i wynik" "$out" "naraz pobiera najwyżej 1 komputer" "✔ Android Studio 2.0 zainstalowane (było 1.0)."
la_reset 1.0 2.0
printf '20\n' > "$LA_B/download.steps"
CMCR_PASSWORD="$PASSWORD" "$CTL" cask-update install 1 > "$LA_OUT/int.out" 2>&1 &
cpid=$!
la_downloading() { ls "$WORK/brew-cache/downloads/"*.incomplete >/dev/null 2>&1; }
if la_wait 20 la_downloading; then
  kill -INT "$cpid"; wait "$cpid"; code=$?
  expect_code "Ctrl-C: kod 130" "$code" 130 "$(cat "$LA_OUT/int.out")"
  sleep 2
  s1="$(stat -f %z "$WORK/brew-cache/downloads/"*.incomplete 2>/dev/null)"; sleep 2
  s2="$(stat -f %z "$WORK/brew-cache/downloads/"*.incomplete 2>/dev/null)"
  [ "$s1" = "$s2" ] && pass "Ctrl-C: pobieranie zatrzymane na komputerze" || fail "Ctrl-C: pobieranie trwa dalej" "$s1 → $s2"
  [ "$(la_version)" = 1.0 ] && [ "$(cat "$LA_B/installed/android-studio")" = 1.0 ] && pass "Ctrl-C: nic nie zainstalowano" \
    || fail "Ctrl-C: wersja" "$(la_version)"
else
  kill "$cpid" 2>/dev/null; wait "$cpid" 2>/dev/null
  fail "Ctrl-C: pobieranie nie ruszyło" "$(cat "$LA_OUT/int.out")"
fi
# Przegląd LAB-02: Ctrl-C (like Zatrzymaj in Zadania) while Homebrew installs does not stop it half-way – brew runs in
# its own process group, so the job's group kill reaches only the script, and the script leaves brew alone then.
la_reset 1.0 2.0
printf '1\n' > "$LA_B/download.steps"; printf '4\n' > "$LA_B/install.delay"
CMCR_PASSWORD="$PASSWORD" "$CTL" cask-update install 1 > "$LA_OUT/int2.out" 2>&1 &
cpid=$!
la_installing() { grep -q "brew upgrade --cask android-studio" "$WORK/fake.log" 2>/dev/null && la_fetched; }
if la_wait 20 la_installing; then
  sleep 0.5
  kill -INT "$cpid"; wait "$cpid"; code=$?
  expect_code "Ctrl-C w trakcie instalowania: kod 130" "$code" 130 "$(cat "$LA_OUT/int2.out")"
  la_both_installed() { [ "$(la_version)" = 2.0 ] && [ "$(cat "$LA_B/installed/android-studio" 2>/dev/null)" = 2.0 ]; }
  la_wait 15 la_both_installed && pass "Ctrl-C w trakcie instalowania: brew dokończył instalację" \
    || fail "Ctrl-C w trakcie instalowania: aplikacja" "$(la_version) $(ls -la "$WORK/Applications" 2>&1)"
  expect "Ctrl-C w trakcie instalowania: komunikat w dzienniku aktualizacji" "$(cat "$WORK/cask-state/android-studio.log" 2>&1)" \
    "Homebrew instaluje już Android Studio – nie przerywam go w trakcie kopiowania"
else
  kill "$cpid" 2>/dev/null; wait "$cpid" 2>/dev/null
  fail "Ctrl-C w trakcie instalowania: instalowanie nie ruszyło" "$(cat "$LA_OUT/int2.out")"
fi

# Later suites get the plain fake brew again.
for p in $LA_PIDS; do kill -KILL "$p" 2>/dev/null; done
rm -rf "$LA_B" "$WORK/brew-cache" "$WORK/cask-state" "$LA_APP"
