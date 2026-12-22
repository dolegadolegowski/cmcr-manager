# install-url --once: one download to this Mac over https (a real local https server with a certificate made for this
# run), its SHA-256, then the ordinary upload and install with the signature check of the iMac. Sourced by run.sh.

RAZ="$WORK/raz"
RAZ_TMP="$RAZ/tmp"           # TMPDIR of cmcrctl: what it leaves behind is seen here
mkdir -p "$RAZ/www" "$RAZ_TMP"
RAZ_PORT=$((PORT + 3000))
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=127.0.0.1 -keyout "$RAZ/key.pem" -out "$RAZ/cert.pem" \
  -config <(printf '[req]\ndistinguished_name=d\nx509_extensions=e\n[d]\n[e]\nsubjectAltName=IP:127.0.0.1\nbasicConstraints=CA:TRUE\n') \
  >/dev/null 2>&1
cat > "$RAZ/server.py" <<'PY'
import http.server, ssl, sys, time
root, port = sys.argv[1], int(sys.argv[2])
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a): super().__init__(*a, directory=root + "/www")
    def log_message(self, *a):
        with open(root + "/requests", "a") as f: f.write(self.command + " " + self.path + "\n")
    def do_GET(self):
        if self.path == "/na-http.pkg":
            self.send_response(302); self.send_header("Location", "http://127.0.0.1:1/x.pkg"); self.end_headers(); return
        if self.path == "/na-https.pkg":
            self.send_response(302); self.send_header("Location", "/Dobry.pkg"); self.end_headers(); return
        if self.path == "/wolny.pkg":
            self.send_response(200); self.send_header("Content-Length", "1000000"); self.end_headers()
            if self.command == "GET":
                self.wfile.write(b"x" * 1000); self.wfile.flush(); time.sleep(120)
            return
        super().do_GET() if self.command == "GET" else super().do_HEAD()
    do_HEAD = do_GET
s = http.server.ThreadingHTTPServer(("127.0.0.1", port), H)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(root + "/cert.pem", root + "/key.pem")
s.socket = c.wrap_socket(s.socket, server_side=True)
s.serve_forever()
PY
python3 "$RAZ/server.py" "$RAZ" "$RAZ_PORT" >/dev/null 2>"$RAZ/server.err" &
RAZ_PID=$!
for _ in $(seq 1 100); do nc -z 127.0.0.1 "$RAZ_PORT" 2>/dev/null && break; sleep 0.1; done
RAZ_URL="https://127.0.0.1:$RAZ_PORT"
raz() { TMPDIR="$RAZ_TMP" CURL_CA_BUNDLE="$RAZ/cert.pem" ctlpw install-url "$@" </dev/null; }
raz_clean() { # raz_clean NAME – nothing left on this Mac
  local left; left="$(ls -A "$RAZ_TMP" | grep '^cmcr-share-')"
  [ -z "$left" ] && pass "$1: folder tymczasowy na tym Macu usunięty" || fail "$1: został folder tymczasowy" "$left"
}

section "Pobierz raz na ten Mac i roześlij (install-url --once)"
echo "pakiet e2e pobrany raz" > "$RAZ/www/Dobry.pkg"
RAZ_SHA="$(shasum -a 256 "$RAZ/www/Dobry.pkg" | awk '{print $1}')"

clear_fakelog; : > "$RAZ/requests"
out="$(raz "$RAZ_URL/Dobry.pkg" 1 --once)"; code=$?
expect "install-url --once: bez podpisu – iMac sam sprawdził i odmówił" "$out" "✔ Pobrano raz na ten Mac: Dobry.pkg" "brak podpisu – nie instaluję"
expect_code "install-url --once: bez podpisu – kod 1" "$code" 1 "$out"
expect "install-url --once: sprawdzenie podpisu na iMacu" "$(fakelog)" "spctl --assess --type install"
expect_not "install-url --once: bez podpisu – instalator nieuruchomiony" "$(fakelog)" "installer "
raz_clean "install-url --once, odmowa iMaca"

clear_fakelog; : > "$RAZ/requests"
out="$(raz "$RAZ_URL/Dobry.pkg" 1 --once --allow-unsigned)"; code=$?
expect "install-url --once: suma SHA-256 i instalacja" "$out" "raz na ten Mac" "✔ Pobrano raz na ten Mac: Dobry.pkg" \
  "SHA-256: $RAZ_SHA" "→ Wysyłanie instalatorów" "→ Instalowanie"
expect_code "install-url --once: kod 0" "$code" 0 "$out"
expect "install-url --once: instalator uruchomiony na iMacu" "$(fakelog)" "installer " "Dobry.pkg"
n="$(grep -c '^GET /Dobry.pkg' "$RAZ/requests")"
[ "$n" = 1 ] && pass "install-url --once: jedno pobranie z internetu" || fail "install-url --once: pobrań: $n" "$(cat "$RAZ/requests")"
raz_clean "install-url --once"

out="$(raz "$RAZ_URL/na-https.pkg" 1 --once --allow-unsigned --sha256 "$RAZ_SHA")"; code=$?
expect "install-url --once: przekierowanie na https i zgodna suma" "$out" "(zgodna z podaną)"
expect_code "install-url --once: zgodna suma – kod 0" "$code" 0 "$out"

clear_fakelog
out="$(raz "$RAZ_URL/Dobry.pkg" 1 --once --allow-unsigned --sha256 "$(printf '0%.0s' $(seq 64))")"; code=$?
expect "install-url --once: inna suma – nic nie wysłano" "$out" "Suma kontrolna SHA-256" "nic nie wysłano"
expect_code "install-url --once: inna suma – kod 1" "$code" 1 "$out"
expect_not "install-url --once: inna suma – bez instalatora" "$(fakelog)" "installer "
raz_clean "install-url --once z inną sumą"

out="$(raz "$RAZ_URL/na-http.pkg" 1 --once)"; code=$?
expect "install-url --once: przekierowanie na http odrzucone" "$out" "Pobieranie na ten Mac nie powiodło się"
expect_code "install-url --once: przekierowanie na http – kod 1" "$code" 1 "$out"
out="$(raz "$RAZ_URL/brak.pkg" 1 --once)"; code=$?
expect "install-url --once: brak pliku na serwerze" "$out" "404"
expect_code "install-url --once: brak pliku – kod 1" "$code" 1 "$out"
out="$(TMPDIR="$RAZ_TMP" ctlpw install-url "$RAZ_URL/Dobry.pkg" 1 --once </dev/null)"; code=$?
expect "install-url --once: nieznany certyfikat odrzucony" "$out" "Pobieranie na ten Mac nie powiodło się"
expect_code "install-url --once: nieznany certyfikat – kod 1" "$code" 1 "$out"
expect_not "install-url --once: po błędach pobierania bez instalatora" "$(fakelog)" "installer "
raz_clean "install-url --once po błędach pobierania"

for bad in "http://127.0.0.1/x.pkg" "file:///tmp/x.pkg"; do
  out="$(raz "$bad" 1 --once)"; code=$?
  expect_code "install-url --once: $bad – kod 2" "$code" 2 "$out"
done

out="$(ctlpw _builder upload-space 1 900000000000000 2>&1)"; code=$?
expect "install-url --once: brak miejsca na iMacu" "$out" "Za mało miejsca na tym komputerze" "Nic nie wysłano"
expect_code "install-url --once: brak miejsca – kod 1" "$code" 1 "$out"
out="$(ctlpw _builder upload-space 1 1000 2>&1)"; code=$?
expect_code "install-url --once: mały plik się mieści" "$code" 0 "$out"

# Ctrl-C while the file is being fetched: curl stops, the folder goes, nothing reaches the iMac.
clear_fakelog
TMPDIR="$RAZ_TMP" CURL_CA_BUNDLE="$RAZ/cert.pem" CMCR_PASSWORD="$PASSWORD" python3 - "$CTL" "$RAZ_URL/wolny.pkg" "$RAZ_TMP" > "$RAZ/ctrlc" 2>&1 <<'PY'
import glob, os, signal, subprocess, sys, time
p = subprocess.Popen([sys.argv[1], "install-url", sys.argv[2], "1", "--once"], stdin=subprocess.DEVNULL,
                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
for _ in range(1200):
    if any(os.path.getsize(f) for f in glob.glob(sys.argv[3] + "/cmcr-share-*/wolny.pkg")): break
    time.sleep(0.05)
p.send_signal(signal.SIGINT)
out = p.communicate()[0].decode()
print(out); print("KOD", p.returncode)
PY
out="$(cat "$RAZ/ctrlc")"
expect "install-url --once, Ctrl-C: przerwano pobieranie" "$out" "Przerywanie" "KOD 130"
expect_not "install-url --once, Ctrl-C: nic nie wysłano" "$out" "Wysyłanie instalatorów"
raz_clean "install-url --once, Ctrl-C"
pgrep -f "$RAZ_TMP/cmcr-share-" >/dev/null && fail "install-url --once, Ctrl-C: curl działa dalej" || pass "install-url --once, Ctrl-C: curl zatrzymany"

kill "$RAZ_PID" 2>/dev/null; wait "$RAZ_PID" 2>/dev/null
rm -rf "$RAZ"
