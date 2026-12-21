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

rm -f "$WORK/tar.packed"
