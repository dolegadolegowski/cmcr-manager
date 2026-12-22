# Lesson templates: cmcrctl lesson prepare puts the template's folder on the student's Desktop and moves the rest into
# „old”; the end of the lesson collects the Desktop too, without „old” and without what Unity makes again.

section "Zajęcia: szablon, Biurko i folder old (szablony-zajec)"
SZ="$WORK/sz-config"; SZF="$WORK/sz-szablon"; SZD="$WORK/remote/Desktop"; SZS="$WORK/sz-cmcr"; SZO="$WORK/sz-zebrane"
mkdir -p "$SZ" "$SZF/Gra/Assets" "$SZD/Projekt" "$SZS"
cp "$WORK/config/hosts.json" "$SZ/"
# A cmcr folder of its own: other suites leave files in the shared one.
python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); s["sharedFolder"]=sys.argv[3]; json.dump(s,open(sys.argv[2],"w"))' \
  "$WORK/config/settings.json" "$SZ/settings.json" "$SZS"
python3 - "$SZ/classroom.json" "$SZF" <<'PY'
import json, sys
json.dump({"templates": [{"name": "3A – gra", "folder": sys.argv[2], "desktopName": "Pierwsza gra", "wake": False},
                         {"name": "Pusty", "folder": sys.argv[2] + "/nie-ma"}],
           "end": {"warn": False, "collect": True, "quitApps": False, "logout": False, "power": "none"}}, open(sys.argv[1], "w"))
PY
sz() { CMCR_TEST_STUDENT_DESKTOP="$SZD" CMCR_CONFIG_DIR="$SZ" CMCR_PASSWORD="$PASSWORD" "$CTL" "$@" 2>&1 </dev/null; }
echo "zadanie" > "$SZF/zadanie.txt"; echo "kod" > "$SZF/Gra/Assets/a.cs"
echo "stara praca" > "$SZD/stara.txt"; echo "x" > "$SZD/Projekt/x.txt"

out="$(sz lesson templates)"; code=$?
expect_code "lesson templates: kod 0" "$code" 0 "$out"
expect "lesson templates: lista z problemem" "$out" "3A – gra: $SZF → Biurko/Pierwsza gra" "Pusty:" "nie istnieje"
out="$(sz lesson prepare 1 --template "3A – gra")"; code=$?
expect_code "lesson prepare: bez potwierdzenia nic się nie dzieje (kod 2)" "$code" 2 "$out"
[ -f "$SZD/stara.txt" ] && [ ! -e "$SZD/old" ] && pass "lesson prepare bez zgody: Biurko bez zmian" || fail "lesson prepare bez zgody: zmieniono Biurko" "$(ls -R "$SZD")"
out="$(sz lesson prepare 1 --template Nieznany --yes)"; code=$?
expect_code "lesson prepare: nieznany szablon (kod 2)" "$code" 2 "$out"
expect "lesson prepare: nieznany szablon – podpowiedź" "$out" "Zapisane: 3A – gra, Pusty"
out="$(sz lesson prepare 1 --template Pusty --yes)"; code=$?
[ "$code" != 0 ] && [ -f "$SZD/stara.txt" ] && pass "lesson prepare: brak folderu szablonu niczego nie rusza" || fail "lesson prepare: brak folderu szablonu" "$out"
out="$(sz lesson end 1 --template x --yes)"; code=$?
expect_code "lesson end --template odrzucone" "$code" 2 "$out"

out="$(sz lesson prepare 1 --template "3a – GRA" --yes)"; code=$?
expect_code "lesson prepare: kod 0" "$code" 0 "$out"
expect "lesson prepare: wynik" "$out" "na Biurku jest „Pierwsza gra”, do „old” przeniesiono: 2"
[ "$(cat "$SZD/Pierwsza gra/zadanie.txt" 2>/dev/null)" = "zadanie" ] && [ ! -e "$SZD/stara.txt" ] \
  && pass "lesson prepare: folder szablonu na Biurku" || fail "lesson prepare: folder szablonu na Biurku" "$(ls -R "$SZD")"
[ "$(cat "$SZD"/old/*/stara.txt 2>/dev/null)" = "stara praca" ] && [ -f "$(echo "$SZD"/old/*/Projekt/x.txt)" ] \
  && pass "lesson prepare: reszta w old/<data>" || fail "lesson prepare: reszta w old/<data>" "$(ls -R "$SZD")"

out="$(sz lesson end 1 --to "$SZO" --yes --no-wait)"; code=$?
expect_code "lesson end po przygotowaniu: kod 0" "$code" 0 "$out"
expect "lesson end: sam szablon to nie praca ucznia" "$out" "bez pracy ucznia"

# The student works, renames the folder and saves beside it; Unity fills Library.
mv "$SZD/Pierwsza gra" "$SZD/Jan K"
echo "praca" > "$SZD/Jan K/Gra/Assets/b.cs"; echo "obok" > "$SZD/obok.txt"
mkdir -p "$SZD/Jan K/Gra/ProjectSettings" "$SZD/Jan K/Gra/Library"
echo p > "$SZD/Jan K/Gra/ProjectSettings/p"; echo c > "$SZD/Jan K/Gra/Library/cache"
rm -rf "$SZO"
out="$(sz lesson end 1 --to "$SZO" --yes --no-wait)"; code=$?
expect_code "lesson end z Biurkiem: kod 0" "$code" 0 "$out"
expect "lesson end: pominięte pliki w dzienniku" "$out" "Pominięto pliki, które program odtworzy sam (Library) w: Jan K/Gra"
sz_copy="$(echo "$SZO"/*/*" – Biurko")"
[ "$(cat "$sz_copy/Jan K/Gra/Assets/b.cs" 2>/dev/null)" = "praca" ] && [ -f "$sz_copy/obok.txt" ] \
  && pass "lesson end: praca z Biurka zebrana, także ze zmienionej nazwy" || fail "lesson end: praca z Biurka" "$(ls -R "$SZO")"
[ ! -e "$sz_copy/old" ] && [ ! -e "$sz_copy/Jan K/Gra/Library" ] && pass "lesson end: bez old i Library" \
  || fail "lesson end: bez old i Library" "$(ls -R "$SZO")"
rm -rf "$SZO"
out="$(sz lesson end 1 --to "$SZO" --all-files --yes --no-wait)"
[ -f "$(echo "$SZO"/*/*" – Biurko/Jan K/Gra/Library/cache")" ] && pass "lesson end --all-files: z Library" || fail "lesson end --all-files" "$out"
out="$(sz lesson end 1 --all-files --project-files --yes --no-wait)"; code=$?
expect_code "--all-files z --project-files odrzucone" "$code" 2 "$out"

# Class A's Desktop could not be collected (its lesson folder cannot be written), the Mac is prepared for class B: the
# entry follows the work into „old”, B's end leaves it on the list, and „outstanding collect” brings A's work.
rm -rf "$SZO"; mkdir -p "$SZO"; chmod 555 "$SZO"
echo "praca A" > "$SZD/klasa A.txt"
out="$(sz lesson end 1 --to "$SZO" --yes --no-wait --ignore-space)"; code=$?
chmod 755 "$SZO"
expect_code "lesson end: brak zapisu na tym Macu to błąd" "$code" 1 "$out"
expect "outstanding: folder cmcr i Biurko osobno" "$(sz outstanding show)" "$SZD" "$SZS"
out="$(sz lesson prepare 1 --template "3A – gra" --yes)"; code=$?
expect_code "lesson prepare dla klasy B: kod 0" "$code" 0 "$out"
expect "lesson prepare: ostrzeżenie o niezebranych pracach" "$out" "niezebrane prace" "imac01 – Biurko"
expect "outstanding: wpis wskazuje old" "$(sz outstanding show)" "$SZD/old/"
out="$(sz lesson end 1 --to "$SZO/B" --yes --no-wait)"; code=$?
expect_code "lesson end klasy B: kod 0" "$code" 0 "$out"
expect "outstanding: praca klasy A nadal na liście" "$(sz outstanding show)" "$SZD/old/"
out="$(sz outstanding collect --yes)"; code=$?
expect_code "outstanding collect: kod 0" "$code" 0 "$out"
[ -n "$(find "$SZO" -path "$SZO/B" -prune -o -name 'klasa A.txt' -print)" ] \
  && pass "outstanding collect: praca klasy A z old zebrana" || fail "outstanding collect: praca klasy A" "$(find "$SZO")"
rm -rf "$SZ" "$SZF" "$SZD" "$SZO" "$SZS"
