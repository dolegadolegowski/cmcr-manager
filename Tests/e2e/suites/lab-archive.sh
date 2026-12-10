# Lab updates, „archive”: „Zbierz prace” with cleaning – per folder instead of per file (sourced by Tests/e2e/run.sh).
# Every deletion targets $WORK, so a broken safety guard cannot touch this Mac.

section "Zbierz prace – czyszczenie dużego folderu (folder po folderze)"
LA="$WORK/remote/lab-archive"
S="$LA/prace"
# 3000 files with long names in 60 folders, four levels deep (like a Unity project): the file list needs more than
# one ssh session.
for p in 1 2 3; do
  for d in $(seq 1 20); do
    dir="$S/Projekt $p/Assets/Katalog $d/Podkatalog"
    mkdir -p "$dir"
    ( cd "$dir" && seq 1 50 | sed 's/^/plik-o-dosc-dlugiej-nazwie-zasobu-numer-/; s/$/.asset/' | xargs touch )
  done
done
echo "praca" > "$S/Projekt 1/notatka ą.txt"
total="$(find "$S" -type f | wc -l | tr -d ' ')"
[ "$total" = 3001 ] && pass "lab-archive: przygotowano $total plików" || fail "lab-archive: przygotowano $total plików"
: > "$WORK/stat.count"
t0=$(date +%s)
out="$(ctlpw collect 1 --from "$S" --to "$LA/zebrane" --no-date --clean --yes)"; code=$?
t1=$(date +%s)
stats="$(wc -l < "$WORK/stat.count" | tr -d ' ')"
rm -f "$WORK/stat.count"
expect_code "lab-archive: collect --clean – kod 0" "$code" 0 "$out"
copied="$(find "$LA/zebrane/imac01" -type f | wc -l | tr -d ' ')"
[ "$copied" = 3001 ] && pass "lab-archive: kopia kompletna ($copied plików)" || fail "lab-archive: w kopii $copied plików" "$out"
[ -d "$S" ] && [ -z "$(ls -A "$S")" ] && pass "lab-archive: folder ucznia opróżniony (sam folder został)" \
  || fail "lab-archive: w folderze ucznia zostało" "$(find "$S" | head -20)"
n="$(printf '%s\n' "$out" | grep -c 'Usunięto z ')"
[ "$n" -ge 2 ] && pass "lab-archive: lista w $n częściach (sesjach ssh)" || fail "lab-archive: $n części" "$out"
expect "lab-archive: czas czyszczenia w wyniku" "$out" "Czyszczenie trwało"
# Per file it was a stat for every file and two for every folder level of its path (over 30 000 here).
[ "$stats" -lt 2500 ] && pass "lab-archive: $stats wywołań stat na 3001 plików" \
  || fail "lab-archive: $stats wywołań stat na 3001 plików (sprawdzanie plik po pliku?)"
[ $((t1 - t0)) -le 90 ] && pass "lab-archive: zebranie i czyszczenie w $((t1 - t0)) s" \
  || fail "lab-archive: zebranie i czyszczenie trwało $((t1 - t0)) s"

section "Zbierz prace – czyszczenie: zmienione pliki zostają, podmienione foldery są pomijane"
S2="$LA/zmiany"
mkdir -p "$S2/a/b/c" "$S2/inny"
echo "praca" > "$S2/a/b/c/praca.txt"
echo "zmienię" > "$S2/a/b/zmieniony.txt"
echo "x" > "$S2/inny/x.txt"
printf 'n' > "$S2/inny/nowa
linia.txt"
spec_c="$(stat -f '%m:%z' "$S2/a/b/c/praca.txt"):a/b/c/praca.txt"
spec_z="$(stat -f '%m:%z' "$S2/a/b/zmieniony.txt"):a/b/zmieniony.txt"
spec_x="$(stat -f '%m:%z' "$S2/inny/x.txt"):inny/x.txt"
spec_n="$(stat -f '%m:%z' "$S2/inny/nowa
linia.txt"):inny/nowa
linia.txt"
echo "zmieniona praca ucznia" > "$S2/a/b/zmieniony.txt"
out="$(ctlpw _builder remove-collected 1 "$S2" "$spec_z" "$spec_x" "$spec_n" --root)"; code=$?
expect_code "lab-archive: zmieniony plik – kod 0" "$code" 0 "$out"
[ -f "$S2/a/b/zmieniony.txt" ] && pass "lab-archive: plik zmieniony po zebraniu został" || fail "lab-archive: usunięto zmieniony plik" "$out"
expect "lab-archive: informacja o zachowanym pliku" "$out" "Zachowano (zmieniony po zebraniu): a/b/zmieniony.txt"
[ ! -e "$S2/inny/x.txt" ] && [ ! -e "$S2/inny/nowa
linia.txt" ] && pass "lab-archive: niezmienione pliki usunięte (także z nową linią w nazwie)" \
  || fail "lab-archive: zostały niezmienione pliki" "$(ls -la "$S2/inny")"
# A folder two levels down swapped for a link to another account's folder with the same names, size and time.
V="$LA/ofiara"
mkdir -p "$V/c"
cp -p "$S2/a/b/c/praca.txt" "$V/c/praca.txt"
mv "$S2/a/b" "$LA/odlozone-b"
ln -s "$V" "$S2/a/b"
out="$(ctlpw _builder remove-collected 1 "$S2" "$spec_c" --root)"; code=$?
expect_code "lab-archive: podmieniony folder głębiej – kod 65" "$code" 65 "$out"
expect "lab-archive: odmowa z nazwą dowiązania" "$out" "Odmowa" "$S2/a/b"
[ -f "$V/c/praca.txt" ] && pass "lab-archive: plik za podmienionym folderem nietknięty" \
  || fail "lab-archive: usunięto plik przez podmieniony folder" "$out"
rm -f "$S2/a/b"
