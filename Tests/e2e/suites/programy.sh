# shellcheck shell=bash
# Every program from Homebrew updated as safely as Android Studio (CaskPrograms.swift, Scripts.caskInventory, `cmcrctl
# cask-update … --all / --cask`), and installers from a file or an address that leave an open application alone
# (Scripts.openAppsLibrary). The fake brew of fakes.sh stands for Homebrew. Sourced by Tests/e2e/run.sh.

PR_B="${WORK:?}/brew"
PR_APPS="${WORK:?}/Applications"
PR_PIDS=""
# pr_app NAME VERSION – an application the test user can run (its program is a signed copy of sleep).
pr_app() {
  local d="${PR_APPS:?}/${1:?}.app"
  rm -rf "${PR_APPS:?}/${1:?}.app"; mkdir -p "$d/Contents/MacOS"
  cp /bin/sleep "$d/Contents/MacOS/studio"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleExecutable</key><string>studio</string><key>CFBundleIdentifier</key><string>pl.cmcr.e2e.p%s</string><key>CFBundleShortVersionString</key><string>%s</string></dict></plist>\n' \
    "${#1}" "$2" > "$d/Contents/Info.plist"
  codesign --force --sign - "$d" >/dev/null 2>&1
}
# pr_cask TOKEN NAME INSTALLED LATEST [APP-VERSION, „-” = no app]
pr_cask() {
  echo "$4" > "$PR_B/latest/$1"; echo "$3" > "$PR_B/installed/$1"; echo "$2.app" > "$PR_B/app/$1"; echo "$2" > "$PR_B/title/$1"
  [ "${5:-$3}" = - ] || pr_app "$2" "${5:-$3}"
}
pr_clean() {
  local p
  for p in $PR_PIDS; do kill -KILL "$p" 2>/dev/null; done
  PR_PIDS=""
  rm -rf "${WORK:?}/brew" "${WORK:?}/brew-cache" "${WORK:?}/cask-state" "${WORK:?}/Applications"
  mkdir -p "$PR_APPS"
}
pr_reset() {
  pr_clean
  mkdir -p "$PR_B/latest" "$PR_B/installed" "$PR_B/app" "$PR_B/title" "$PR_B/artifacts"
  printf '1\n' > "$PR_B/download.steps"; printf '0\n' > "$PR_B/download.delay"
  clear_fakelog
}
pr_open() { PR_PIDS="$PR_PIDS $( ( "$PR_APPS/$1.app/Contents/MacOS/studio" 300 </dev/null >/dev/null 2>&1 & echo $! ) )"; sleep 0.3; }
pr_version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PR_APPS/$1.app/Contents/Info.plist" 2>/dev/null; }
pr_lab() {
  pr_reset
  pr_cask lisek "Lisek Ognisty" 1.0 2.0
  pr_cask kafle "Kafle" 1.0 2.0
  pr_cask aktualny "Aktualny" 3.0 3.0
  pr_cask samoaktualny "Samoaktualny" 1.0 2.0 2.1
  pr_cask pakiet "Pakiet" 1.0 2.0
  echo '[{"uninstall":[{"pkgutil":"pl.x"}]},{"pkg":["x.pkg"]}]' > "$PR_B/artifacts/pakiet"
  pr_cask narzedzie "Narzędzie" 1.0 2.0 -
  echo '[{"binary":["x"],"target":"/opt/homebrew/bin/x"}]' > "$PR_B/artifacts/narzedzie"
  pr_cask android-studio "Android Studio" 1.0 2.0
}

section "Programy z Homebrew – sprawdzenie (cask-update check --all)"
pr_lab
pr_open Kafle
out="$(ctlpw cask-update check 1 --all)"; code=$?
expect_code "check --all: kod 0" "$code" 0 "$out"
expect "check --all: programy z wersjami, komputerami i kontem" "$out" \
  "lisek – Lisek Ognisty: 1.0 → 2.0, na 1 komputerze: imac01" \
  "kafle – Kafle: 1.0 → 2.0, na 1 komputerze: imac01; otwarty u: imac01 ($ME)"
expect "check --all: Android Studio osobno" "$out" "Osobno (cmcrctl cask-update install KOMP):" "Android Studio: 1.0 → 2.0"
expect "check --all: czego nie da się bezpiecznie zaktualizować" "$out" \
  "Pakiet: 1.0 → 2.0, na 1 komputerze: imac01 – instaluje się z pakietu .pkg" "Narzędzie: 1.0 → 2.0, na 1 komputerze: imac01 – nie jest aplikacją (.app)"
expect "check --all: aktualne, także zaktualizowany samodzielnie" "$out" "Aktualne: Aktualny, Samoaktualny"
expect "check --all: lista wersji odświeżona" "$(fakelog)" "brew update --quiet"
expect_not "check --all: niczego nie instaluje" "$(fakelog)" "brew upgrade"
echo 60 > "$PR_B/update.slow"
out="$(ctlpw _builder cask-inventory 1 --update-timeout 1)"; code=$?
expect_code "zbyt wolne brew update: lista mimo to (kod 0)" "$code" 0 "$out"
expect "zbyt wolne brew update: uwaga" "$out" "nie udało się odświeżyć listy wersji (brew update)" "CMCR:CASKS	json	"
rm -f "$PR_B/update.slow"

section "Programy z Homebrew – aktualizacja wszystkich (cask-update install --all)"
clear_fakelog
out="$(ctlpw cask-update install 1 --all </dev/null)"; code=$?
expect_code "install --all bez --yes poza terminalem: kod 2" "$code" 2 "$out"
expect "install --all: pytanie wymienia co i gdzie" "$out" "Lisek Ognisty: 1.0 → 2.0, na 1 komputerze: imac01" "Kafle: 1.0 → 2.0" \
  "2 programy zostaną zaktualizowane na 1 komputerze" "nikomu nic nie zostanie zamknięte" "dodaj --yes"
expect_not "install --all bez potwierdzenia: nic nie pobrano" "$(fakelog)" "brew fetch"
clear_fakelog
out="$(ctlpw cask-update install 1 --all --yes)"; code=$?
expect_code "install --all: kod 1 (jeden program pominięty)" "$code" 1 "$out"
expect "install --all: otwarty program pominięty z kontem" "$out" "↷ Program Kafle jest otwarty u: $ME – pominięto"
expect "install --all: pozostałe zaktualizowane, podsumowanie" "$out" "✔ Program Lisek Ognisty 2.0 zainstalowany (był 1.0)." \
  "Zaktualizowane: Lisek Ognisty; pominięte, bo otwarte: Kafle ($ME)"
[ "$(pr_version "Lisek Ognisty")" = 2.0 ] && [ "$(pr_version Kafle)" = 1.0 ] && pass "install --all: na dysku zmieniony tylko zamknięty program" \
  || fail "install --all: wersje na dysku" "$(pr_version "Lisek Ognisty") $(pr_version Kafle)"
log="$(fakelog)"
expect_not "install --all: Android Studio nietknięte" "$log" "--cask android-studio"
expect_not "install --all: pakiet .pkg nietknięty" "$log" "--cask pakiet"
expect_not "install --all: bez --greedy" "$log" "greedy"
expect_not "install --all: nikomu nic nie zamknięto (bez „Zakończ”)" "$log" "osascript"
expect_not "install --all: nikomu nic nie zamknięto (bez SIGTERM)" "$log" "sudo kill"
ps -p "${PR_PIDS##* }" >/dev/null 2>&1 && pass "install --all: program ucznia działa dalej" || fail "install --all: program ucznia zniknął"

section "Programy z Homebrew – wybrane (--cask)"
pr_lab
out="$(ctlpw cask-update install 1 --cask kafle --yes)"; code=$?
expect_code "install --cask: kod 0" "$code" 0 "$out"
[ "$(pr_version Kafle)" = 2.0 ] && [ "$(pr_version "Lisek Ognisty")" = 1.0 ] && pass "install --cask: tylko wybrany program" || fail "install --cask: wersje" "$out"
out="$(ctlpw cask-update install 1 --cask pakiet,nieznany --yes)"; code=$?
expect_code "install --cask: pakiet .pkg i nieznany – kod 1" "$code" 1 "$out"
expect "install --cask: pakiet .pkg nazwany i nieruszony" "$out" "Pakiet: 1.0 → 2.0" "instaluje się z pakietu .pkg" "programu: nieznany" "Nie ma programów do zaktualizowania."
out="$(ctlpw cask-update install 1 --cask pakiet --yes)"; code=$?
expect_code "install --cask: tylko pakiet .pkg z nowszą wersją – kod 1" "$code" 1 "$out"
expect "install --cask: tylko pakiet .pkg – komunikat" "$out" "instaluje się z pakietu .pkg" "Nie ma programów do zaktualizowania."
for opt in "--quit-running" "--adopt"; do
  out="$(ctl cask-update install 1 --all $opt --yes)"; code=$?
  expect_code "install --all $opt: kod 2" "$code" 2 "$out"
  expect "install --all $opt: tylko Android Studio" "$out" "dotyczy tylko Android Studio"
done
out="$(ctl cask-update install 1 --cask kafle,android-studio --yes)"; code=$?
expect_code "install --cask z Android Studio na liście: kod 2" "$code" 2 "$out"
out="$(ctl cask-update check 1 --all --cask kafle)"; code=$?
expect_code "--all razem z --cask: kod 2" "$code" 2 "$out"

section "Programy z Homebrew – skrypt aktualizacji (Scripts.caskUpgrade)"
# The quit policy never applies to other programs, even when the script is asked for it.
pr_lab; pr_open Kafle
out="$(ctlpw _builder cask-upgrade 1 --program kafle Kafle.app --quit-running --quit-users "$ME")"; code=$?
expect_code "zamykanie innego programu: kod 10 (pominięty)" "$code" 10 "$out"
expect_not "zamykanie innego programu: nie zamyka" "$(fakelog)" "osascript"
ps -p "${PR_PIDS##* }" >/dev/null 2>&1 && pass "zamykanie innego programu: działa dalej" || fail "zamykanie innego programu: proces zniknął"
# Opened during the download: skipped right before the install.
pr_lab; printf '4\n' > "$PR_B/download.steps"; printf '1\n' > "$PR_B/download.delay"
ctlpw _builder cask-upgrade 1 --program kafle Kafle.app > "$WORK/pr-late.out" 2>&1 &
late=$!
for _ in $(seq 1 300); do ls "$WORK/brew-cache/downloads/"*.incomplete >/dev/null 2>&1 && break; sleep 0.1; done
pr_open Kafle
wait "$late"; code=$?
expect_code "otwarty w trakcie pobierania: kod 10" "$code" 10 "$(cat "$WORK/pr-late.out")"
expect "otwarty w trakcie pobierania: komunikat" "$(cat "$WORK/pr-late.out")" "otwarty u: $ME" "nowa wersja jest już pobrana"
expect_not "otwarty w trakcie pobierania: bez brew upgrade" "$(fakelog)" "brew upgrade"
# The cask changed since the check (now a package; another bundle): refused, nothing downloaded.
pr_lab; cp "$PR_B/artifacts/pakiet" "$PR_B/artifacts/kafle"
out="$(ctlpw _builder cask-upgrade 1 --program kafle Kafle.app)"; code=$?
expect_code "program stał się pakietem .pkg: kod 2" "$code" 2 "$out"
expect "program stał się pakietem .pkg: komunikat" "$out" "nowa wersja instaluje się z pakietu" "nic nie zmieniono"
echo '[{"app":["Kafle Nowe.app"],"target":"/Applications/Kafle Nowe.app"}]' > "$PR_B/artifacts/kafle"
out="$(ctlpw _builder cask-upgrade 1 --program kafle Kafle.app)"; code=$?
expect_code "program ma inną aplikację: kod 2" "$code" 2 "$out"
expect_not "zmieniony program: nic nie pobrano" "$(fakelog)" "brew fetch"
# The program updated itself.
pr_lab
out="$(ctlpw _builder cask-upgrade 1 --program samoaktualny Samoaktualny.app)"; code=$?
expect_code "zaktualizowany samodzielnie: kod 0" "$code" 0 "$out"
expect "zaktualizowany samodzielnie: komunikat" "$out" "Program Samoaktualny jest aktualny (2.1 – zaktualizował się sam) – pominięto."
expect_not "zaktualizowany samodzielnie: nic nie pobrano" "$(fakelog)" "brew fetch"
pr_lab; : > "$PR_B/self-updated"
out="$(ctlpw _builder cask-upgrade 1 --program kafle Kafle.app)"; code=$?
expect_code "Homebrew nie widzi nowszej wersji: kod 0" "$code" 0 "$out"

section "Narzędzia Terminala z Homebrew (Scripts.brewFormulaUpgrade)"
pr_lab
out="$(ctlpw _builder brew-formula 1)"; code=$?
expect_code "formuły: kod 0" "$code" 0 "$out"
expect "formuły: brew update, potem tylko formuły" "$(fakelog)" "brew update --quiet" "brew upgrade --formula" "brew: askpass ok"
[ "$(pr_version Kafle)" = 1.0 ] && pass "formuły: programy nietknięte" || fail "formuły: zmieniono program" "$out"

section "Instalacja z pliku i adresu – program otwarty u ucznia"
pr_reset
mkdir -p "$WORK/in/nowa"; pr_app Gra 2.0; mv "$PR_APPS/Gra.app" "$WORK/in/nowa/Gra.app"
ditto -c -k --keepParent "$WORK/in/nowa/Gra.app" "$WORK/in/Gra.zip"
pr_app Gra 1.0; pr_open Gra
out="$(ctlpw install "$WORK/in/nowa/Gra.app" 1 --allow-unsigned)"; code=$?
expect_code "install: otwarty program – kod 1" "$code" 1 "$out"
expect "install: otwarty program – komunikat z kontem" "$out" "↷ Program Gra jest otwarty u: $ME – pominięto, nic nie zmieniono"
out="$(ctlpw install-url "file://$WORK/in/Gra.zip" 1 --allow-unsigned)"; code=$?
expect_code "install-url: otwarty program – kod 1" "$code" 1 "$out"
expect "install-url: otwarty program – komunikat" "$out" "jest otwarty u: $ME"
[ "$(pr_version Gra)" = 1.0 ] && pass "install: otwarty program nietknięty" || fail "install: podmieniono otwarty program" "$(pr_version Gra)"
if pkgbuild --quiet --component "$WORK/in/nowa/Gra.app" --install-location /Applications "$WORK/in/Gra.pkg" >/dev/null 2>&1; then
  clear_fakelog
  out="$(ctlpw install "$WORK/in/Gra.pkg" 1 --allow-unsigned)"; code=$?
  expect_code "install .pkg: otwarty program – kod 1" "$code" 1 "$out"
  expect "install .pkg: otwarty program – komunikat" "$out" "↷ Program Gra jest otwarty u: $ME"
  expect_not "install .pkg: installer nie uruchomiony" "$(fakelog)" "installer -pkg"
else
  fail "pkgbuild niedostępny – pominięto test .pkg"
fi
for p in $PR_PIDS; do kill -KILL "$p" 2>/dev/null; done; PR_PIDS=""; sleep 0.3
out="$(ctlpw install "$WORK/in/nowa/Gra.app" 1)"; code=$?
expect_code "install: zamknięty, ale bez podpisu – nadal odrzucony" "$code" 1 "$out"
[ "$(pr_version Gra)" = 1.0 ] && pass "install: bez podpisu nic nie podmieniono" || fail "install: podmieniono mimo braku podpisu" "$out"
out="$(ctlpw install "$WORK/in/nowa/Gra.app" 1 --allow-unsigned)"; code=$?
expect_code "install: zamknięty program – kod 0" "$code" 0 "$out"
[ "$(pr_version Gra)" = 2.0 ] && pass "install: zamknięty program podmieniony" || fail "install: wersja" "$(pr_version Gra)"

# Later suites get the plain fake brew and an empty Applications folder again.
pr_clean
