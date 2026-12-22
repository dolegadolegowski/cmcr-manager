# The end of a lesson must not lose anybody's work: a broken collection is repeated, a failed one leaves the Mac on.

section "Zajęcia: bezpieczne zbieranie prac (safe-lesson-end)"
SL="$WORK/safe-config"; SLST="$WORK/remote/Public/cmcr"; SLOUT="$WORK/safe-zebrane"
mkdir -p "$SL" "$SLST" "$WORK/safe-odlozone"
for f in "$SLST"/* "$SLST"/.[!.]*; do [ -e "$f" ] && mv "$f" "$WORK/safe-odlozone/"; done
cp "$WORK/config/hosts.json" "$WORK/config/settings.json" "$SL/"
printf '{"collectFolder":"%s"}' "$SLOUT" > "$SL/files.json"
sl_config() { # sl_config KEY=JSON… – the end-of-lesson scenario: collecting only, plus the given values
  python3 - "$SL/classroom.json" "$@" <<'PY'
import json, sys
end = {"warn": False, "collect": True, "collectLabel": "3A", "quitApps": False, "cleanShared": False,
       "cleanDownloads": False, "logout": False, "power": "none", "collectSkipUnityCaches": False}
for pair in sys.argv[2:]:
    k, v = pair.split("=", 1); end[k] = json.loads(v)
json.dump({"end": end}, open(sys.argv[1], "w"), ensure_ascii=False)
PY
}
sl() { CMCR_CONFIG_DIR="$SL" CMCR_PASSWORD="$PASSWORD" "$CTL" "$@" 2>&1 </dev/null; }

echo "praca" > "$SLST/praca.txt"
sl_config 'cleanShared=true' 'logout=true' 'power="shutdown"'
clear_fakelog
echo 1 > "$WORK/tar.drop"; rm -f "$WORK/tar.packed"
out="$(sl lesson end 1 --no-wait --yes)"; code=$?
expect_code "zerwane raz połączenie: kod 0" "$code" 0 "$out"
expect "zerwane raz połączenie: zbieranie od początku" "$out" "zbieram prace jeszcze raz od początku (próba 2 z 3)" "zebrano 1 plik"
[ "$(wc -l < "$WORK/tar.packed" | tr -d ' ')" = 2 ] && pass "zerwane raz połączenie: dwie próby" || fail "liczba prób" "$(cat "$WORK/tar.packed")"
[ "$(find "$SLOUT" -type f | wc -l | tr -d ' ')" = 1 ] && [ -n "$(find "$SLOUT" -path '*3A/imac01/praca.txt')" ] \
  && pass "prace w folderze wybranym w Pliki, jedna pełna kopia" || fail "kopia prac" "$(find "$SLOUT" 2>&1)"
# The power action runs detached a moment later: its entry must not end up in the next check.
for _ in $(seq 60); do fakelog | grep -q '^shutdown' && break; sleep 0.5; done
expect "po udanym zebraniu: wylogowanie i wyłączenie" "$(fakelog)" "launchctl bootout gui/" "shutdown"

rm -rf "$SLOUT"; echo "praca" > "$SLST/praca.txt"
clear_fakelog
echo 9 > "$WORK/tar.drop"; rm -f "$WORK/tar.packed"
out="$(sl lesson end 1 --no-wait --yes)"; code=$?
rm -f "$WORK/tar.drop"
expect_code "połączenie stale zrywane: kod 1" "$code" 1 "$out"
[ "$(wc -l < "$WORK/tar.packed" | tr -d ' ')" = 3 ] && pass "połączenie stale zrywane: trzy próby" || fail "liczba prób" "$(cat "$WORK/tar.packed")"
expect "bez zebranych prac: komputer zostaje włączony" "$out" "Wyloguj: pominięto, bo zbieranie prac się nie udało (komputer zostaje włączony)" \
  "Wyłącz: pominięto, bo zbieranie prac się nie udało (komputer zostaje włączony)"
[ -z "$(fakelog | grep -E 'bootout gui|^shutdown')" ] && pass "bez zebranych prac: ani wylogowania, ani wyłączenia" || fail "wykonano kroki po nieudanym zbieraniu" "$(fakelog)"
[ -f "$SLST/praca.txt" ] && [ -z "$(find "$SLOUT" -type f 2>/dev/null)" ] && pass "praca u ucznia, brak niepełnej kopii" \
  || fail "niepełna kopia albo brak pracy" "$(find "$SLOUT" "$SLST" 2>&1)"

section "Zajęcia: niezebrane prace"
SLW="$SL/outstanding-work.json"
expect "lista: komputer, zajęcia i powód" "$(sl outstanding show)" "imac01: 3A, " "$SLST → $SLOUT/"
[ "$(stat -f %Lp "$SLW")" = 600 ] && pass "lista niezebranych prac: tylko dla właściciela (0600)" || fail "uprawnienia listy" "$(ls -l "$SLW")"
sl_config 'collect=true'
out="$(sl lesson start 1)"
expect "lesson start: ostrzeżenie o niezebranych pracach" "$out" "są niezebrane prace: imac01 (3A, "
out="$(sl outstanding remove)"; code=$?
expect_code "outstanding remove bez zgody: kod 2" "$code" 2 "$out"
clear_fakelog
out="$(sl outstanding collect)"; code=$?
expect_code "outstanding collect: kod 0" "$code" 0 "$out"
expect "outstanding collect: uwaga o wspólnym koncie" "$out" "wspólnego konta ucznia" "Zebrano 1 plik"
[ -n "$(find "$SLOUT" -path '*3A/imac01/praca.txt')" ] && [ -f "$SLST/praca.txt" ] \
  && pass "outstanding collect: praca w folderze tamtych zajęć, u ucznia bez zmian" || fail "outstanding collect: kopia" "$(find "$SLOUT" "$SLST")"
[ -z "$(fakelog | grep -E 'bootout gui|^shutdown')" ] && pass "outstanding collect: tylko zbiera" || fail "outstanding collect: inne kroki" "$(fakelog)"
expect "po zebraniu lista jest pusta" "$(sl outstanding show)" "Nie ma niezebranych prac."
out="$(sl outstanding usun)"; code=$?
expect_code "outstanding: nieznana czynność, kod 2" "$code" 2 "$out"

sl_config 'collect=false' 'cleanDownloads=true'
clear_fakelog
for opt in "--to $WORK/inny" --skip-unity-cache --ignore-space; do
  out="$(sl lesson end 1 $opt --no-wait --yes)"; code=$?
  expect_code "lesson end ${opt%% *} bez zbierania prac w scenariuszu: kod 2" "$code" 2 "$out"
  expect "lesson end ${opt%% *} bez zbierania prac w scenariuszu: komunikat" "$out" "Opcja ${opt%% *}: scenariusz końca zajęć nie zbiera prac"
done
[ -z "$(fakelog)" ] && pass "lesson end z opcją bez skutku: nic nie wykonano" || fail "lesson end z opcją bez skutku: wykonano kroki" "$(fakelog)"

sl_config 'collectLabel="off"'
out="$(sl lesson end 1,99 --no-wait --yes)"; code=$?
expect_code "jeden komputer nie odpowiada: kod 1" "$code" 1 "$out"
expect "komputer, który nie odpowiada, jest nazwany" "$out" "Nie odpowiadają: imac99" "Zebrano z 1 komputera; nie zebrano: imac99."
expect "i trafia na listę" "$(sl outstanding show)" "imac99: off, " "komputer nie odpowiadał na koniec zajęć"
out="$(sl outstanding remove 99 --yes)"; code=$?
expect_code "outstanding remove --yes: kod 0" "$code" 0 "$out"

section "Zajęcia: uszkodzone listy"
sl_config 'collect=true'
for cmd in "lesson end 1 --no-wait" "outstanding show" "collect 1"; do
  for f in outstanding-work lesson-started lesson-materials; do printf '[{"machineName":"imac05"' > "$SL/$f.json"; done
  out="$(sl $cmd)"
  expect "uszkodzone listy: ostrzeżenia ($cmd)" "$out" "⚠ Lista niezebranych prac: plik outstanding-work.json jest uszkodzony" \
    "⚠ Komputery rozpoczętych zajęć: plik lesson-started.json jest uszkodzony" \
    "⚠ Materiały ostatnich zajęć: plik lesson-materials.json jest uszkodzony"
done
[ -n "$(ls "$SL"/outstanding-work.json.*bak 2>/dev/null)" ] && pass "uszkodzona lista: oryginał zachowany jako .bak" || fail "brak kopii .bak" "$(ls "$SL")"
rm -f "$SL"/outstanding-work.json* "$SL"/lesson-started.json* "$SL"/lesson-materials.json*
expect_not "listy w porządku: bez ostrzeżeń" "$(sl outstanding show)" "⚠"

section "Zajęcia: komputer, na którym nie pokazano ostrzeżenia"
sl_config 'warn=true' 'quitApps=true' 'apps="Kalkulator Test"' 'logout=true' 'power="shutdown"' 'collectLabel="bez ostrzeżenia"'
sl lesson start 1 >/dev/null; echo "praca" > "$SLST/praca.txt"
rm -rf "$SLOUT"; clear_fakelog; touch "$WORK/fake-no-dialog"
out="$(sl lesson end 1 --no-wait --yes)"; code=$?
rm -f "$WORK/fake-no-dialog"
expect_code "ktoś zalogowany bez ostrzeżenia: kod 1" "$code" 1 "$out"
expect "ktoś zalogowany bez ostrzeżenia: komputer nazwany z powodem" "$out" \
  "imac01: na komputerze nie pokazano ostrzeżenia, a ktoś jest na nim zalogowany – pominięto, niczego nie zamknięto." \
  "Nie zebrano: imac01."
expect_not "ktoś zalogowany bez ostrzeżenia: aplikacje nie są zamykane" "$out" "▸ [2/5]"
[ -z "$(fakelog | grep -E 'bootout gui|^shutdown')" ] && [ -z "$(find "$SLOUT" -type f 2>/dev/null)" ] \
  && pass "ktoś zalogowany bez ostrzeżenia: nic nie zamknięto ani nie wylogowano" || fail "wykonano kroki bez ostrzeżenia" "$(fakelog)"
expect "praca czeka na liście z powodem" "$(sl outstanding show)" "imac01: bez ostrzeżenia, " "nie pokazano ostrzeżenia, a ktoś jest"
expect "zajęcia na tym komputerze trwają" "$(cat "$SL/lesson-started.json")" "imac01"
out="$(sl outstanding collect 1)"; code=$?
expect_code "potem można ją zebrać: kod 0" "$code" 0 "$out"
clear_fakelog
out="$(sl lesson end 1 --no-wait --yes)"; code=$?
expect_code "z ostrzeżeniem: kod 0" "$code" 0 "$out"
for _ in $(seq 60); do fakelog | grep -q '^shutdown' && break; sleep 0.5; done
expect "z ostrzeżeniem: wylogowanie i wyłączenie" "$(fakelog)" "launchctl bootout gui/" "shutdown"

section "Zajęcia: kto nie oddał pracy"
SLMAT="$WORK/safe-materials"; mkdir -p "$SLMAT/Lekcja"
echo "materiał" > "$SLMAT/projekt.txt"; echo "karta" > "$SLMAT/Lekcja/karta ą.txt"
rm -f "$SLST/praca.txt"; echo "stara wersja" > "$SLST/projekt.txt"
python3 - "$SL/classroom.json" "$SLMAT" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
c["start"] = {"wake": False, "sendMaterials": True, "materialsFolder": sys.argv[2], "openApps": False, "greet": False}
json.dump(c, open(sys.argv[1], "w"), ensure_ascii=False)
PY
out="$(sl lesson start 1)"
expect "materiały obok pliku ucznia" "$out" "materiały obok"
out="$(sl lesson end 1 --no-wait --yes)"
expect "zmieniony plik ucznia to praca" "$out" "Zebrano z 1 komputera."
rm -f "$SLST/projekt.txt"
out="$(sl lesson end 1 --no-wait --yes)"; code=$?
expect_code "same materiały: kod 0" "$code" 0 "$out"
expect "same materiały (także obok): bez pracy ucznia" "$out" "tylko niezmienione materiały nauczyciela" "Bez pracy ucznia: imac01."
rm -rf "$SLST"; mkdir -p "$SLST"
out="$(sl lesson end 1 --no-wait --yes)"
expect "pusty folder: bez pracy ucznia" "$out" "folder ucznia był pusty" "Bez pracy ucznia: imac01."

section "Zajęcia: miejsce na dysku nauczyciela"
mkdir -p "$SLST/Gra/Assets" "$SLST/Gra/ProjectSettings" "$SLST/Gra/Library"
head -c 3000000 /dev/zero > "$SLST/Gra/Library/cache.bin"; echo "kod" > "$SLST/Gra/Assets/Gracz.cs"
sl_config 'warn=true' 'logout=true' 'collectLabel="dysk"'
rm -rf "$SLOUT"; clear_fakelog
out="$(CMCR_TEST_FREE_BYTES="$WORK=1000000000" sl lesson end 1 --yes)"; code=$?
expect_code "za mało miejsca: kod 1" "$code" 1 "$out"
expect "za mało miejsca: liczby i wyjścia" "$out" "Za mało miejsca na zebrane prace" "zajmują około 3," "wolne tylko 1,0 GB" "--skip-unity-cache" "--ignore-space"
[ -z "$(fakelog | grep -E 'bootout gui|osascript')" ] && [ -z "$(find "$SLOUT" -type f 2>/dev/null)" ] \
  && pass "za mało miejsca: bez ostrzeżenia uczniów i bez zbierania" || fail "za mało miejsca: coś wykonano" "$(fakelog)"
out="$(CMCR_TEST_FREE_BYTES="$WORK=2001000000" sl lesson end 1 --yes --no-wait --skip-unity-cache)"; code=$?
expect_code "bez folderów Unity miejsca wystarcza: kod 0" "$code" 0 "$out"
out="$(CMCR_TEST_FREE_BYTES="$WORK=1000000000" sl lesson end 1 --yes --no-wait --ignore-space --to "$WORK/safe-inny")"; code=$?
expect_code "--ignore-space: kod 0" "$code" 0 "$out"
[ -n "$(find "$WORK/safe-inny" -path '*dysk/imac01/Gra/Library/cache.bin')" ] && pass "--to: inny folder" || fail "--to" "$(find "$WORK/safe-inny" 2>&1)"
out="$(CMCR_TEST_FREE_BYTES="$WORK=1000000000" sl collect 1)"; code=$?
expect_code "collect: za mało miejsca, kod 1" "$code" 1 "$out"
out="$(sl lesson start 1 --ignore-space)"; code=$?
expect_code "lesson start --ignore-space odrzucone" "$code" 2 "$out"

rm -rf "$WORK/tar.packed" "$SL" "$SLOUT" "$SLMAT" "$WORK/safe-inny" "$SLST/Gra"
for f in "$WORK/safe-odlozone"/* "$WORK/safe-odlozone"/.[!.]*; do [ -e "$f" ] && mv "$f" "$SLST/"; done
