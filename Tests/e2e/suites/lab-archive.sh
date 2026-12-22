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
expect "lab-archive: podsumowanie przesyłu" "$out" "Przesłano "
expect_not "lab-archive: znaczniki postępu nie trafiają do wyniku" "$out" "CMCR-PROGRESS"
expect_not "lab-archive: bez terminala bez linii postępu" "$out" "Czyszczenie u ucznia:"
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

section "Zbierz prace – kompresja przesyłania (gzip -1, domyślnie włączona)"
S3="$LA/kompresja"
mkdir -p "$S3/projekt/Assets"
seq 1 40000 | sed 's/^/linia tekstu ucznia numer /' > "$S3/projekt/Assets/skrypt.cs"
echo "ą" > "$S3/zażółć.txt"
out="$(ctlpw collect 1 --from "$S3" --to "$LA/gz" --no-date)"; code=$?
expect_code "lab-archive: collect (kompresja) – kod 0" "$code" 0 "$out"
expect "lab-archive: przesłano skompresowane" "$out" "(skompresowane)"
out2="$(ctlpw collect 1 --from "$S3" --to "$LA/bez-gz" --no-date --no-compress)"; code=$?
expect_code "lab-archive: collect --no-compress – kod 0" "$code" 0 "$out2"
expect_not "lab-archive: --no-compress bez kompresji" "$out2" "(skompresowane)"
diff -r "$LA/gz/imac01" "$LA/bez-gz/imac01" >/dev/null 2>&1 && [ -f "$LA/gz/imac01/projekt/Assets/skrypt.cs" ] \
  && pass "lab-archive: kopia z kompresją i bez niej identyczna" || fail "lab-archive: kopie się różnią" "$(diff -r "$LA/gz/imac01" "$LA/bez-gz/imac01" 2>&1)"
gz="$(printf '%s\n' "$out" | sed -n 's/^.*Przesłano \([^ ]*\) \([^ ]*\) .*$/\1 \2/p' | head -1)"
raw="$(printf '%s\n' "$out2" | sed -n 's/^.*Przesłano \([^ ]*\) \([^ ]*\) .*$/\1 \2/p' | head -1)"
# About 1.3 MB of text: megabytes without compression, kilobytes with it.
case "$gz|$raw" in *[kK]B\|*MB) pass "lab-archive: przez sieć poszło $gz zamiast $raw" ;;
  *) fail "lab-archive: kompresja nie zmniejszyła przesyłu ($gz, bez kompresji $raw)" "$out" ;; esac
xattr -p com.apple.quarantine "$LA/gz/imac01/zażółć.txt" >/dev/null 2>&1 \
  && pass "lab-archive: pliki ze skompresowanego archiwum mają kwarantannę" || fail "lab-archive: brak kwarantanny po gzip"

section "Zbierz prace – tylko pliki projektów (domyślnie włączone)"
S4="$LA/unity"
mkdir -p "$S4/Gra [1]/Assets/Sceny" "$S4/Gra [1]/ProjectSettings" "$S4/Gra [1]/Library/PackageCache" "$S4/Gra [1]/Temp" \
  "$S4/Gra [1]/obj" "$S4/Gra [1]/Logs" "$S4/Notatki/Library"
echo "scena" > "$S4/Gra [1]/Assets/Sceny/Main.unity"
echo "6000.0" > "$S4/Gra [1]/ProjectSettings/ProjectVersion.txt"
echo "cache" > "$S4/Gra [1]/Library/PackageCache/pakiet.bin"
echo "t" > "$S4/Gra [1]/Temp/t.tmp"; echo "o" > "$S4/Gra [1]/obj/o.dll"; echo "l" > "$S4/Gra [1]/Logs/l.log"
echo "moje" > "$S4/Notatki/Library/notatka.txt"
out="$(ctlpw collect 1 --from "$S4" --to "$LA/unity-wszystko" --no-date --all-files)"
[ -f "$LA/unity-wszystko/imac01/Gra [1]/Library/PackageCache/pakiet.bin" ] \
  && pass "lab-archive: --all-files zbiera też foldery Unity" || fail "lab-archive: --all-files pominęło Library" "$out"
out="$(ctlpw collect 1 --from "$S4" --to "$LA/unity-bez" --no-date --clean --yes)"; code=$?
expect_code "lab-archive: domyślnie tylko pliki projektów, --clean – kod 0" "$code" 0 "$out"
C4="$LA/unity-bez/imac01"
[ -f "$C4/Gra [1]/Assets/Sceny/Main.unity" ] && [ -f "$C4/Gra [1]/ProjectSettings/ProjectVersion.txt" ] \
  && [ -f "$C4/Notatki/Library/notatka.txt" ] && pass "lab-archive: projekt i inne foldery zebrane" \
  || fail "lab-archive: brak części pracy" "$(find "$C4" 2>&1)"
[ ! -e "$C4/Gra [1]/Library" ] && [ ! -e "$C4/Gra [1]/Temp" ] && [ ! -e "$C4/Gra [1]/obj" ] && [ ! -e "$C4/Gra [1]/Logs" ] \
  && pass "lab-archive: Library, Temp, obj, Logs pominięte" || fail "lab-archive: zebrano foldery podręczne" "$(find "$C4" 2>&1)"
expect "lab-archive: informacja o pominięciu" "$out" "Pominięto pliki, które program odtworzy sam (Library, Logs, Temp, obj) w: Gra [1]"
[ -f "$S4/Gra [1]/Library/PackageCache/pakiet.bin" ] && [ -f "$S4/Gra [1]/Temp/t.tmp" ] \
  && pass "lab-archive: foldery podręczne zostały u ucznia (nie zebrane = nie usunięte)" || fail "lab-archive: usunięto niezebrane" "$out"
[ ! -e "$S4/Gra [1]/Assets/Sceny/Main.unity" ] && [ ! -e "$S4/Notatki" ] \
  && pass "lab-archive: zebrane pliki usunięte" || fail "lab-archive: zebrane pliki zostały" "$(find "$S4" 2>&1)"

section "Zakończ zajęcia – pomijanie folderów Unity i czyszczenie folderu ucznia"
LS="$WORK/remote/Public/cmcr"
mkdir -p "$LS" "$LA/odlozone-cmcr"
# Whatever other suites keep in the student's folder waits aside meanwhile.
for f in "$LS"/* "$LS"/.[!.]*; do [ -e "$f" ] && mv "$f" "$LA/odlozone-cmcr/"; done
mkdir -p "$LS/Projekt/Assets" "$LS/Projekt/ProjectSettings" "$LS/Projekt/Library"
echo "kod" > "$LS/Projekt/Assets/Gracz.cs"; echo "v" > "$LS/Projekt/ProjectSettings/ProjectVersion.txt"
echo "cache" > "$LS/Projekt/Library/ArtifactDB"
la_backup="$(cat "$WORK/config/classroom.json" 2>/dev/null)"
python3 - "$WORK/config/classroom.json" <<'PY'
import json, sys, os
p = sys.argv[1]
cfg = json.load(open(p)) if os.path.exists(p) else {}
cfg.setdefault("end", {})
cfg["end"].update({"warn": False, "collect": True, "collectLabel": "lab-archive", "collectProjectFilesOnly": True,
                   "quitApps": False, "cleanShared": True, "cleanDownloads": False, "logout": False, "power": "none"})
json.dump(cfg, open(p, "w"), ensure_ascii=False)
PY
out="$(ctlpw lesson end 1 --no-wait --yes)"; code=$?
expect_code "lab-archive: lesson end – kod 0" "$code" 0 "$out"
copy="$(find "$WORK/local/zebrane" -type d -path '*lab-archive/imac01' 2>/dev/null | head -1)"
[ -n "$copy" ] && [ -f "$copy/Projekt/Assets/Gracz.cs" ] && [ ! -e "$copy/Projekt/Library" ] \
  && pass "lab-archive: lesson end – praca zebrana bez Library" || fail "lab-archive: lesson end – kopia" "$out"
[ -f "$LS/Projekt/Library/ArtifactDB" ] && [ ! -e "$LS/Projekt/Assets/Gracz.cs" ] \
  && pass "lab-archive: lesson end – zebrane usunięte, Library u ucznia" || fail "lab-archive: lesson end – folder ucznia" "$(find "$LS" 2>&1)"
expect "lab-archive: lesson end – liczba zebranych plików" "$out" "zebrano 2 pliki"
if [ -n "$la_backup" ]; then printf '%s' "$la_backup" > "$WORK/config/classroom.json"; else rm -f "$WORK/config/classroom.json"; fi
rm -rf "$LS/Projekt"
for f in "$LA/odlozone-cmcr"/* "$LA/odlozone-cmcr"/.[!.]*; do [ -e "$f" ] && mv "$f" "$LS/"; done

section "Zbierz prace – postęp w terminalu (cmcrctl)"
S5="$LA/postep"
mkdir -p "$S5/a"
( cd "$S5/a" && seq 1 300 | sed 's/^/plik-/' | xargs touch )
# script(1) gives cmcrctl a terminal: the progress lines go to it (stderr), every 5 s and at each new phase.
out="$(CMCR_PASSWORD="$PASSWORD" script -q /dev/null "$CTL" collect 1 --from "$S5" --to "$LA/postep-zebrane" --no-date --clean --yes </dev/null 2>&1 | tr -d '\r')"
expect "lab-archive: postęp czyszczenia w terminalu" "$out" "imac01: Czyszczenie u ucznia: 0 z 300 plików"
expect_not "lab-archive: znaczniki postępu nie trafiają do terminala" "$out" "CMCR-PROGRESS"
[ -z "$(ls -A "$S5")" ] && pass "lab-archive: folder opróżniony (z terminalem)" || fail "lab-archive: folder z terminalem" "$out"

section "Zbierz prace – pominięcie Unity tylko w samym projekcie (przegląd LAB-09)"
# The collected folder is itself a Unity project: only its own Library/Temp/Logs/obj stay out, not folders or files
# with those names deeper in the tree (bsdtar --exclude matches at any path component without a leading „^”).
S6="$LA/MojaGra"
mkdir -p "$S6/Assets/Library" "$S6/Assets/Skrypty/Logs" "$S6/ProjectSettings" "$S6/Library" "$S6/Temp" "$S6/Kopie/Library"
echo "kod" > "$S6/Assets/Library/Narzedzia.cs"; echo "log" > "$S6/Assets/Skrypty/Logs/Dziennik.cs"
echo "plik" > "$S6/Assets/Temp"; echo "stara" > "$S6/Kopie/Library/stara.txt"
echo "v" > "$S6/ProjectSettings/ProjectVersion.txt"; echo "cache" > "$S6/Library/ArtifactDB"; echo "t" > "$S6/Temp/t"
out="$(ctlpw collect 1 --from "$S6" --to "$LA/mojagra-zebrane" --no-date --skip-unity-cache)"; code=$?
expect_code "lab-archive: projekt w zbieranym folderze – kod 0" "$code" 0 "$out"
C6="$LA/mojagra-zebrane/imac01"
[ -f "$C6/Assets/Library/Narzedzia.cs" ] && [ -f "$C6/Assets/Skrypty/Logs/Dziennik.cs" ] && [ -f "$C6/Assets/Temp" ] \
  && [ -f "$C6/Kopie/Library/stara.txt" ] && pass "lab-archive: Library/Logs/Temp głębiej w drzewie zebrane" \
  || fail "lab-archive: pominięto pracę ucznia poza folderami podręcznymi" "$(find "$C6" 2>&1)"
[ ! -e "$C6/Library" ] && [ ! -e "$C6/Temp" ] && [ -f "$C6/ProjectSettings/ProjectVersion.txt" ] \
  && pass "lab-archive: Library i Temp samego projektu pominięte" || fail "lab-archive: zebrano foldery podręczne projektu" "$(find "$C6" 2>&1)"

section "cmcrctl: --no-progress wyłącza też postęp zbierania i czyszczenia (przegląd LAB-21)"
for cmd in lesson collect pull; do
  out="$(ctl "$cmd" --help 2>&1)"
  expect "lab-archive: $cmd --help opisuje --no-progress" "$out" "--no-progress"
done
S7="$LA/bez-postepu"
mkdir -p "$S7/a"
( cd "$S7/a" && seq 1 300 | sed 's/^/plik-/' | xargs touch )
out="$(CMCR_PASSWORD="$PASSWORD" script -q /dev/null "$CTL" collect 1 --from "$S7" --to "$LA/bez-postepu-zebrane" --no-date \
  --clean --yes --no-progress </dev/null 2>&1 | tr -d '\r')"
expect "lab-archive: collect --no-progress przyjęte" "$out" "Czyszczenie trwało"
expect_not "lab-archive: collect --no-progress – bez linii postępu w terminalu" "$out" "imac01: Czyszczenie u ucznia:"
# lesson end in a terminal: the progress lines by default, none with --no-progress (as the materials upload line).
mkdir -p "$LA/odlozone-cmcr2"
for f in "$LS"/* "$LS"/.[!.]*; do [ -e "$f" ] && mv "$f" "$LA/odlozone-cmcr2/"; done
la_backup="$(cat "$WORK/config/classroom.json" 2>/dev/null)"
python3 - "$WORK/config/classroom.json" <<'PY'
import json, sys, os
p = sys.argv[1]
cfg = json.load(open(p)) if os.path.exists(p) else {}
cfg.setdefault("end", {})
cfg["end"].update({"warn": False, "collect": True, "collectLabel": "lab-archive-postep", "collectProjectFilesOnly": False,
                   "quitApps": False, "cleanShared": True, "cleanDownloads": False, "logout": False, "power": "none"})
json.dump(cfg, open(p, "w"), ensure_ascii=False)
PY
for run in z-postepem bez-postepu; do
  mkdir -p "$LS/praca"
  ( cd "$LS/praca" && seq 1 300 | sed 's/^/plik-/' | xargs touch )
  flag=(); [ "$run" = bez-postepu ] && flag=(--no-progress)
  out="$(CMCR_PASSWORD="$PASSWORD" script -q /dev/null "$CTL" lesson end 1 --no-wait --yes ${flag[@]+"${flag[@]}"} \
    </dev/null 2>&1 | tr -d '\r')"
  expect "lab-archive: lesson end ($run) – kroki wykonane" "$out" "usunięto zebrane pliki z"
  if [ "$run" = z-postepem ]; then
    expect "lab-archive: lesson end w terminalu – linia postępu czyszczenia" "$out" "imac01: Czyszczenie u ucznia:"
  else
    expect_not "lab-archive: lesson end --no-progress – bez linii postępu" "$out" "imac01: Czyszczenie u ucznia:"
  fi
  rm -rf "$LS/praca"
done
if [ -n "$la_backup" ]; then printf '%s' "$la_backup" > "$WORK/config/classroom.json"; else rm -f "$WORK/config/classroom.json"; fi
for f in "$LA/odlozone-cmcr2"/* "$LA/odlozone-cmcr2"/.[!.]*; do [ -e "$f" ] && mv "$f" "$LS/"; done
