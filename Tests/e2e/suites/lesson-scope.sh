# The end of a lesson says which Macs of today's lesson it leaves out (lesson-started.json, shared with the app).

section "Zajęcia: zakończenie tylko na części komputerów (lesson-scope)"
LC="$WORK/scope-config"; mkdir -p "$LC"
cp "$WORK/config/settings.json" "$LC/"
# Two list entries for the one test account.
python3 - "$WORK/config/hosts.json" "$LC/hosts.json" <<'PY'
import json, sys
first = json.load(open(sys.argv[1]))[0]
second = dict(first, id="22222222-2222-2222-2222-222222222222", name="imac02")
json.dump([first, second], open(sys.argv[2], "w"))
PY
printf '{"collectFolder":"%s"}' "$WORK/scope-zebrane" > "$LC/files.json"
cat > "$LC/classroom.json" <<'JSON'
{"start": {"wake": false, "sendMaterials": false, "openApps": false, "greet": true, "greetingText": "Witajcie"},
 "end": {"warn": false, "collect": true, "collectLabel": "3A", "quitApps": false, "cleanShared": false,
         "cleanDownloads": false, "logout": false, "power": "none"}}
JSON
lc() { CMCR_CONFIG_DIR="$LC" CMCR_PASSWORD="$PASSWORD" "$CTL" "$@" 2>&1 </dev/null; }

out="$(lc lesson start 1,2)"; code=$?
expect_code "start na dwóch komputerach: kod 0" "$code" 0 "$out"
[ "$(stat -f %Lp "$LC/lesson-started.json")" = 600 ] && pass "lesson-started.json: tylko dla właściciela (0600)" || fail "uprawnienia" "$(ls -l "$LC")"
out="$(lc lesson end 1)"; code=$?
expect_code "koniec na jednym: kod 0, bez pytania" "$code" 0 "$out"
expect "koniec na jednym: drugi jest nazwany" "$out" "rozpoczęto też na innych komputerach (1), na których się teraz nie zakończą: imac02."
out="$(lc lesson end 2)"
expect_not "zajęcia zakończone na pierwszym: bez ostrzeżenia" "$out" "rozpoczęto też"
expect_not "wszystkie zakończone: lista pusta" "$(cat "$LC/lesson-started.json")" "imac0"

lc lesson start 1,2 >/dev/null
python3 - "$LC/lesson-started.json" <<'PY'
import json, sys
l = json.load(open(sys.argv[1]))
for e in l: e["date"] -= 86400
json.dump(l, open(sys.argv[1], "w"))
PY
out="$(lc lesson end 1)"
expect_not "zajęcia z poprzedniego dnia: bez ostrzeżenia" "$out" "rozpoczęto też"
rm -rf "$LC" "$WORK/scope-zebrane"
