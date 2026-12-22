# Lesson materials do not overwrite students' work: cmcrctl lesson start keeps a changed file and puts the teacher's
# version beside it; --replace-materials (confirmed) replaces it as cmcr-push does.

section "Zajęcia: materiały obok pracy ucznia (keep-materials)"
KM="$WORK/keep-config"; KMAT="$WORK/keep-materials"; KST="$WORK/remote/Public/cmcr"
mkdir -p "$KM" "$KMAT/Lekcja 1" "$KST/Lekcja 1"
cp "$WORK/config/hosts.json" "$WORK/config/settings.json" "$KM/"
km_config() { # km_config REPLACE SEND
  python3 - "$KM/classroom.json" "$KMAT" "$1" "$2" <<'PY'
import json, sys
json.dump({"start": {"wake": False, "sendMaterials": sys.argv[4] == "1", "materialsFolder": sys.argv[2], "openApps": False,
                     "greet": sys.argv[4] != "1", "replaceMaterials": sys.argv[3] == "1"}}, open(sys.argv[1], "w"))
PY
}
km() { CMCR_CONFIG_DIR="$KM" CMCR_PASSWORD="$PASSWORD" "$CTL" "$@" 2>&1 </dev/null; }
km_config 0 1
echo "materiał" > "$KMAT/projekt.txt"
echo "nowe" > "$KMAT/Lekcja 1/zadanie ą.txt"
echo "to samo" > "$KMAT/Lekcja 1/dane.csv"
echo "praca ucznia" > "$KST/projekt.txt"
echo "to samo" > "$KST/Lekcja 1/dane.csv"
km_before="$(date +%F)"
out="$(km lesson start 1)"; code=$?
km_day="$(date +%F)"; [ -e "$KST/projekt (materiały $km_day).txt" ] || km_day="$km_before"
expect_code "materiały: kod 0" "$code" 0 "$out"
expect "materiały: wynik kroku z liczbami" "$out" "materiały w $KST: 1 nowy, 1 zostawiono, bo uczeń go zmienił"
expect "materiały: lista zostawionych plików" "$out" "zostawiono u ucznia: projekt.txt (materiały obok: „projekt (materiały $km_day).txt”)"
[ "$(cat "$KST/projekt.txt")" = "praca ucznia" ] && pass "materiały: praca ucznia nietknięta" \
  || fail "materiały: praca ucznia nadpisana" "$(cat "$KST/projekt.txt")"
[ "$(cat "$KST/projekt (materiały $km_day).txt" 2>/dev/null)" = "materiał" ] && [ -f "$KST/Lekcja 1/zadanie ą.txt" ] \
  && pass "materiały: wersja nauczyciela obok, brakujący plik dodany" || fail "materiały: brak plików" "$(ls -laR "$KST")"
perm="$(stat -f %Lp "$KST/projekt (materiały $km_day).txt") $(stat -f %Lp "$KST/Lekcja 1/zadanie ą.txt")"
[ "$perm" = "666 666" ] && pass "materiały: uprawnienia jak przy wysyłaniu" || fail "materiały: uprawnienia $perm"
km_count="$(find "$KST" | wc -l)"
out="$(km lesson start 1)"
expect "materiały ponownie: nic nowego" "$out" "materiały w $KST: 1 zostawiono, bo uczeń go zmienił"
[ "$(find "$KST" | wc -l)" = "$km_count" ] && pass "materiały ponownie: bez kolejnych kopii" || fail "materiały ponownie: przybyło plików" "$(ls -laR "$KST")"

out="$(km lesson start 1 --replace-materials)"; code=$?
expect_code "--replace-materials: bez potwierdzenia nic się nie dzieje (kod 2)" "$code" 2 "$out"
expect "--replace-materials: pytanie" "$out" "zastąpić pliki uczniów materiałami?" "dodaj --yes"
[ "$(cat "$KST/projekt.txt")" = "praca ucznia" ] && pass "--replace-materials bez zgody: praca nietknięta" || fail "--replace-materials bez zgody: nadpisano"
km_config 1 1
out="$(km lesson start 1)"; code=$?
expect_code "przełącznik zapisany w aplikacji też wymaga potwierdzenia" "$code" 2 "$out"
km_config 0 1
out="$(km lesson start 1 --replace-materials --yes)"; code=$?
expect_code "--replace-materials --yes: kod 0" "$code" 0 "$out"
[ "$(cat "$KST/projekt.txt")" = "materiał" ] && pass "--replace-materials: plik zastąpiony" || fail "--replace-materials: plik nie zastąpiony" "$out"
out="$(km lesson end 1 --replace-materials --yes)"; code=$?
expect_code "lesson end --replace-materials odrzucone" "$code" 2 "$out"
expect "lesson end --replace-materials: wyjaśnienie" "$out" "działa tylko z „lesson start”"
km_config 0 0
out="$(km lesson start 1 --replace-materials --yes)"; code=$?
expect_code "--replace-materials bez kroku materiałów odrzucone" "$code" 2 "$out"
expect "--replace-materials bez kroku materiałów: wyjaśnienie" "$out" "nie wysyła materiałów"
rm -rf "$KM" "$KMAT" "$KST/projekt.txt" "$KST/projekt (materiały $km_day).txt" "$KST/Lekcja 1"
