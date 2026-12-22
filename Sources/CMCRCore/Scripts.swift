import Foundation

/// Exit codes used by scripts to report well-known conditions back to the app.
public enum ScriptCode {
    public static let noConsoleUser: Int32 = 3
    public static let observeDenied: Int32 = 4
    public static let captureFailed: Int32 = 5
    /// CMCR Screen Agent is missing, does not answer or is not the installed one (docs/screen-agent.md).
    public static let agentUnavailable: Int32 = 9
}

/// Builders for every remote operation. All user-provided values are embedded with `shQuote`.
public enum Scripts {

    // MARK: - Status / inventory

    /// Status and inventory as `key=value` lines (see `HostStatus` for the accessors). Every probe is
    /// read-only, needs no sudo and triggers no privacy (TCC) prompt.
    /// `checkSudo` adds `sudo_nopass=` – off by default, because `sudo -n` writes a sudo log entry on every
    /// periodic refresh.
    public static func status(checkSudo: Bool = false) -> RemoteScript {
        RemoteScript(#"""
        IF="$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')"
        echo "name=$(scutil --get ComputerName 2>/dev/null)"
        echo "lhn=$(scutil --get LocalHostName 2>/dev/null)"
        sw_vers 2>/dev/null | awk -F':[ \t]*' '$1=="ProductVersion"{print "os="$2} $1=="BuildVersion"{print "build="$2}'
        sysctl hw.model machdep.cpu.brand_string hw.memsize kern.boottime vm.loadavg 2>/dev/null | awk '
          /^hw\.model:/ {sub(/^[^:]*: /, ""); print "model=" $0}
          /^machdep\.cpu\.brand_string:/ {sub(/^[^:]*: /, ""); print "chip=" $0}
          /^hw\.memsize:/ {printf "mem=%d\n", $2 / 1073741824}
          /^kern\.boottime:/ {if (match($0, /sec = [0-9]+/)) print "boot=" substr($0, RSTART + 6, RLENGTH - 6)}
          /^vm\.loadavg:/ {print "load=" $3 " " $4 " " $5}'
        echo "arch=$(uname -m)"
        echo "serial=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformSerialNumber/{print $4; exit}')"
        echo "console=$CONSOLE_USER"
        echo "sessions=$(cmcr_gui_sessions | awk '{print $2}' | paste -sd, -)"
        echo "disk=$(df -k / 2>/dev/null | awk 'NR==2{print $2" "$4}')"
        echo "ip=$(ipconfig getifaddr "${IF:-en0}" 2>/dev/null)"
        echo "mac=$(ifconfig "${IF:-en0}" 2>/dev/null | awk '/ether/{print $2; exit}')"
        # All hardware ports (device:MAC) and the MAC of the wired port, which Wake-on-LAN needs.
        networksetup -listallhardwareports 2>/dev/null | awk '
          /^Hardware Port:/ {p = substr($0, 16)}
          /^Device:/ {d = $2}
          /^Ethernet Address:/ {
            m = $3
            if (m == "" || m == "N/A" || d ~ /^bridge/) next
            all = all (all == "" ? "" : ",") d ":" m
            if (p == "Ethernet") { if (e1 == "") e1 = m }
            else if (p ~ /Ethernet|LAN/ && p !~ /Bridge|^Ethernet Adapter \(/ && e2 == "") e2 = m
          }
          END {print "macs=" all; print "mac_ethernet=" (e1 != "" ? e1 : e2)}'
        case "$(fdesetup isactive 2>/dev/null)" in true) echo "filevault=on" ;; false) echo "filevault=off" ;; esac
        case "$(csrutil status 2>/dev/null)" in *enabled*) echo "sip=on" ;; *disabled*) echo "sip=off" ;; esac
        case "$(/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate 2>/dev/null)" in
          *"State = 0"*) echo "firewall=off" ;; *"State = 1"*) echo "firewall=on" ;; *"State = 2"*) echo "firewall=blockall" ;;
        esac
        pmset -g 2>/dev/null | awk '$1=="womp"||$1=="autorestart"||$1=="sleep"||$1=="displaysleep"{print $1 "=" $2}'
        echo "power_schedule=$(pmset -g sched 2>/dev/null | awk '/^Repeating power events/{r=1; next} /^[^ \t]/{r=0} r{sub(/^[ \t]+/, ""); printf "%s%s", (n++ ? "; " : ""), $0}')"
        last -1 -y -t console 2>/dev/null | awk '$2 == "console" && NF >= 7 {
          split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", mo, " ")
          for (i = 1; i <= 12; i++) if (mo[i] == $4) m = i
          print "last_user=" $1; printf "last_login=%s-%02d-%02d %s\n", $6, m, $5, $7; exit}'
        UE=""; for d in /Applications/Unity/Hub/Editor/*/; do [ -d "$d" ] && UE="$UE${UE:+,}$(basename "$d")"; done
        echo "unity=$UE"
        if command -v brew >/dev/null 2>&1; then echo "brew=yes"; else echo "brew=no"; fi
        SJ="/Library/Application Support/CMCR/setup.json"
        if [ -r "$SJ" ]; then
          echo "setup_version=$(cmcr_plist "$SJ" version)"
          echo "setup_result=$(cmcr_plist "$SJ" result)"
          echo "setup_time=$(cmcr_plist "$SJ" timestamp)"
          echo "setup_todo=$(cmcr_plist "$SJ" todo_count)"
        fi
        # Listing this folder needs Full Disk Access („Daj użytkownikom zdalnym pełny dostęp do dysku”);
        # a denial is silent, macOS never asks.
        if ls "/Library/Application Support/com.apple.TCC/" >/dev/null 2>&1; then echo "fda=yes"; else echo "fda=no"; fi
        echo "sshuser=$(id -un)"
        if is_admin_user "$(id -un)"; then echo "admin=yes"; else echo "admin=no"; fi
        \#(wifiStatusLines)
        if [ \#(checkSudo ? 1 : 0) = 1 ]; then
          if sudo -n true 2>/dev/null; then echo "sudo_nopass=yes"; else echo "sudo_nopass=no"; fi
        fi
        exit 0
        """#)
    }

    /// Verifies that sudo works with the stored password.
    public static func sudoTest() -> RemoteScript {
        RemoteScript(#"echo "sudo OK – działam jako: $(id -un) (uid $(id -u)), administrator: $CMCR_ADMIN_USER""#, asRoot: true)
    }

    // MARK: - SSH keys (README: "Distribute your SSH key")

    /// Appends the public key to the admin's `authorized_keys` (`authorizedKeys` is for tests).
    public static func distributeKey(_ publicKey: String,
                                     authorizedKeys: String = "~/.ssh/authorized_keys") -> RemoteScript {
        let key = publicKey.split(whereSeparator: \.isNewline).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return RemoteScript(#"""
        KEY=\#(shQuote(key)); AK=\#(shQuote(authorizedKeys))
        AK="${AK/#\~/$HOME}"; DIR="$(dirname "$AK")"
        case "$KEY" in ssh-*|ecdsa-*|sk-*) ;; *) echo "✘ To nie wygląda na klucz publiczny SSH." >&2; exit 2 ;; esac
        [ -d "$DIR" ] || mkdir -p "$DIR" || exit 2
        chmod 700 "$DIR"
        touch "$AK" || exit 2
        # A last line without a newline would glue the new key onto it and break both keys.
        if [ -s "$AK" ] && [ -n "$(tail -c 1 "$AK")" ]; then echo >> "$AK"; fi
        BLOB="$(printf '%s\n' "$KEY" | awk '{print $2}')"
        if awk -v b="$BLOB" '$2 == b || $3 == b {f = 1} END {exit !f}' "$AK"; then
          echo "Klucz był już zainstalowany."
        else
          printf '%s\n' "$KEY" >> "$AK" || exit 2
          echo "Klucz dodany do $AK."
        fi
        chmod 600 "$AK"
        """#)
    }

    // Screen preview (view only): see ScreenCapture.swift.

    // MARK: - Applications

    public static func runningApps() -> RemoteScript {
        RemoteScript(#"""
        echo "USER:$CONSOLE_USER"
        [ -z "$CONSOLE_USER" ] && exit 0
        cmcr_ps -axww -o pid=,user=,comm= | awk -v u="$CONSOLE_USER" '$2 == u'
        """#)
    }

    // Installed applications (inventory, uninstalling): Scripts+Apps.swift.

    /// Starts an application (name like `Safari`, or a full `/Applications/X.app` path) in the user's session.
    /// `arguments` is split like a shell command line (quotes and backslashes group words) and every word is
    /// passed literally. `open --args` is ignored by an app that is already running, so with arguments a new
    /// instance is started (`open -n`) unless `newInstance` says otherwise.
    public static func launchApp(_ app: String, arguments: String = "", newInstance: Bool? = nil) -> RemoteScript {
        launchApp(app, argumentList: splitArguments(arguments), newInstance: newInstance)
    }

    public static func launchApp(_ app: String, argumentList: [String], newInstance: Bool? = nil) -> RemoteScript {
        var openArgs = (newInstance ?? !argumentList.isEmpty) ? "-n -a \"$APP\"" : "-a \"$APP\""
        if !argumentList.isEmpty {
            openArgs += " --args " + argumentList.map(shQuote).joined(separator: " ")
        }
        return RemoteScript(#"""
        APP=\#(shQuote(app))
        if [ -z "$CONSOLE_USER" ]; then echo "Brak zalogowanego użytkownika – nie ma gdzie uruchomić aplikacji." >&2; exit \#(ScriptCode.noConsoleUser); fi
        if as_console_user /usr/bin/open \#(openArgs); then
          echo "Uruchomiono „${APP}” dla użytkownika $CONSOLE_USER."
        else
          echo "Nie udało się uruchomić „${APP}”." >&2; exit 1
        fi
        """#)
    }

    /// Splits a command line into words like a POSIX shell, without any expansion: whitespace separates,
    /// '…' is literal, "…" and \ escape. `a "b c" 'd e'\ f` → ["a", "b c", "d e f"].
    public static func splitArguments(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for ch in line {
            if escaped {
                // Inside "…" a backslash only escapes " \ $ and `, as in the shell.
                if quote == "\"" && !"\"\\$`".contains(ch) { current.append("\\") }
                current.append(ch); escaped = false; inWord = true
                continue
            }
            switch (quote, ch) {
            case (nil, "\\"), ("\"", "\\"):
                escaped = true; inWord = true
            case (nil, "'"), (nil, "\""):
                quote = ch; inWord = true
            case ("'", "'"), ("\"", "\""):
                quote = nil
            case (nil, _) where ch.isWhitespace:
                if inWord { words.append(current); current = ""; inWord = false }
            default:
                current.append(ch); inWord = true
            }
        }
        if escaped { current.append("\\") }
        if inWord { words.append(current) }
        return words
    }

    /// Opens a URL or a file in the user's session (default application).
    public static func openURL(_ url: String) -> RemoteScript {
        RemoteScript(#"""
        TARGET=\#(shQuote(url))
        as_console_user /usr/bin/open "$TARGET" && echo "Otwarto: $TARGET"
        """#)
    }

    /// Quits an application by name (`Safari`) or bundle path in the console user's session.
    ///
    /// Without `force` the app gets the standard `quit` Apple Event, exactly like ⌘Q: it may ask the student
    /// to save documents. `quit` (like `activate`/`open`) is documented as exempt from the Automation (TCC)
    /// consent (not yet verified on the lab iMacs); should macOS refuse the event anyway, the error code is
    /// reported. The event is sent from the user's own session with `as_console_user` and without waiting
    /// for a reply. If the app is still running after `wait` seconds it is left alone, or
    /// gets SIGTERM when `terminateIfRunning` is set. Processes without a bundle identifier (no Info.plist)
    /// cannot receive Apple Events and get SIGTERM. `force` sends SIGKILL immediately.
    public static func quitApp(_ app: String, force: Bool, terminateIfRunning: Bool = false,
                               wait: Int = 10) -> RemoteScript {
        let app = app.precomposedStringWithCanonicalMapping       // cmcr_ps lists precomposed names (NFC)
        let needle = app.hasSuffix(".app") && app.hasPrefix("/")
            ? app + "/Contents/MacOS/"
            : "/" + (app.hasSuffix(".app") ? String(app.dropLast(4)) : app) + ".app/Contents/MacOS/"
        let name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
        return RemoteScript(#"""
        NEEDLE=\#(shQuote(needle)); NAME=\#(shQuote(name))
        FORCE=\#(force ? 1 : 0); FALLBACK=\#(terminateIfRunning ? 1 : 0); WAIT=\#(max(1, wait))
        if [ -z "$CONSOLE_USER" ]; then
          \#(backgroundSessionCheck(what: "aplikacji w tej sesji nie zamknięto"))
          echo "CMCR:NOUSER"; echo "Brak zalogowanego użytkownika."; exit 0
        fi
        app_pids() { cmcr_ps -axww -o pid=,user=,comm= | awk -v u="$CONSOLE_USER" -v n="$NEEDLE" '$2 == u && index($0, n) > 0 {print $1}'; }
        PIDS="$(app_pids)"
        if [ -z "$PIDS" ]; then echo "Aplikacja nie jest uruchomiona."; exit 0; fi
        if [ $FORCE = 1 ]; then
          asroot kill -KILL $PIDS && echo "Wymuszono zamknięcie $NAME (SIGKILL, procesy: $(echo $PIDS))."
          exit
        fi
        EXE="$(cmcr_ps -o comm= -p "$(echo "$PIDS" | head -1)" 2>/dev/null)"
        BID=""; PL="${EXE%%.app/Contents/MacOS/*}.app/Contents/Info.plist"
        case "$EXE" in
          *.app/Contents/MacOS/*) [ -f "$PL" ] && BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PL" 2>/dev/null)" ;;
        esac
        case "$BID" in *[!A-Za-z0-9._-]*) BID="" ;; esac
        if [ -n "$BID" ]; then
          # Apple Event errors (e.g. -1743: Automation not allowed) are caught and printed as CMCR_AE_ERR,
          # so a refusal is not mistaken for an app that is waiting for the student.
          as_console_user /usr/bin/osascript -e 'on run argv' -e 'set b to item 1 of argv' -e 'try' \
            -e 'if application id b is running then' -e 'ignoring application responses' \
            -e 'tell application id b to quit' -e 'end ignoring' -e 'end if' \
            -e 'on error m number n' -e 'log "CMCR_AE_ERR " & n & " " & m' -e 'end try' -e 'end run' \
            "$BID" </dev/null >/dev/null 2>"$CMCR_TMP/quit.err"
          RC=$?
          if [ $RC = 91 ] || [ $RC = 3 ] || grep -qiE 'password|Sorry, try again' "$CMCR_TMP/quit.err"; then
            cat "$CMCR_TMP/quit.err" >&2; exit $RC
          fi
          AE="$(sed -n 's/^.*CMCR_AE_ERR //p' "$CMCR_TMP/quit.err" | head -1)"
          case "$AE" in
            ""|-600|-600\ *)
              echo "→ Wysłano polecenie „Zakończ” do $NAME ($BID)."
              i=0
              while [ $i -lt $((WAIT * 2)) ]; do
                sleep 0.5; i=$((i + 1))
                PIDS="$(app_pids)"; [ -z "$PIDS" ] && break
              done
              if [ -z "$PIDS" ]; then echo "✔ Zamknięto $NAME."; exit 0; fi ;;
            *)
              case "$AE" in
                -1743*) echo "✘ macOS nie pozwolił wysłać polecenia „Zakończ” do $NAME (Automatyzacja, kod -1743)." >&2 ;;
                *) echo "✘ Nie udało się wysłać polecenia „Zakończ” do $NAME (kod $AE)." >&2 ;;
              esac
              if [ $FALLBACK = 0 ]; then echo "  Aplikacja nadal działa – użyj „Wymuś zamknięcie”." >&2; exit 1; fi ;;
          esac
        elif [ $FALLBACK = 0 ]; then
          echo "→ $NAME nie przyjmuje polecenia „Zakończ” (brak identyfikatora aplikacji) – wysyłam SIGTERM."
          FALLBACK=1
        fi
        if [ $FALLBACK = 1 ]; then
          asroot kill -TERM $PIDS && echo "Wysłano SIGTERM do procesów: $(echo $PIDS)"
          sleep 1
          if [ -z "$(app_pids)" ]; then echo "✔ Zamknięto $NAME."; exit 0; fi
          echo "⚠︎ $NAME nadal działa – użyj „Wymuś zamknięcie”." >&2; exit 1
        fi
        echo "⚠︎ $NAME nadal działa (np. pyta ucznia o zapisanie dokumentu) – poczekaj albo użyj „Wymuś zamknięcie”." >&2
        exit 1
        """#)
    }

    /// Ends one process of the logged-in user („Wymuś zamknięcie” in the list of running apps, `cmcrctl kill`).
    /// The PID comes from a list that may be stale (the app quit, the student logged out) and is signalled as root,
    /// so the process is checked first: it must belong to the console user and, with `bundlePath` (the app from
    /// the list), still run that application. Otherwise nothing is signalled.
    public static func killProcess(_ pid: Int, force: Bool, bundlePath: String? = nil) -> RemoteScript {
        let want = (bundlePath ?? "").precomposedStringWithCanonicalMapping   // cmcr_ps lists precomposed names (NFC)
        return RemoteScript(#"""
        PID=\#(pid); SIG=\#(force ? "KILL" : "TERM"); WANT=\#(shQuote(want))
        if [ -z "$CONSOLE_USER" ]; then echo "Brak zalogowanego użytkownika – nie zamykam procesu $PID." >&2; exit \#(ScriptCode.noConsoleUser); fi
        LINE="$(cmcr_ps -o user=,comm= -p "$PID" 2>/dev/null | head -n 1)"
        if [ -z "$LINE" ]; then echo "Proces $PID już nie działa."; exit 0; fi
        OWNER="$(printf '%s\n' "$LINE" | awk '{print $1}')"
        EXE="$(printf '%s\n' "$LINE" | sed 's/^ *[^ ]* *//')"
        if [ "$OWNER" != "$CONSOLE_USER" ]; then
          echo "✘ Odmowa: proces $PID ($EXE) należy do konta „${OWNER}”, nie do zalogowanego użytkownika $CONSOLE_USER – lista mogła być nieaktualna. Nic nie zamknięto." >&2
          exit 1
        fi
        if [ -n "$WANT" ]; then
          case "$EXE" in
            "$WANT"/Contents/MacOS/*) ;;
            *) echo "✘ Odmowa: proces $PID to już nie $(basename "$WANT") ($EXE) – lista była nieaktualna. Nic nie zamknięto, odśwież listę." >&2
               exit 1 ;;
          esac
        fi
        asroot kill -$SIG "$PID" && echo "Wysłano SIG$SIG do PID $PID ($EXE)."
        """#)
    }

    // MARK: - Installing software

    /// Shell functions that install .pkg/.mpkg/.dmg/.zip/.app items (run as root). Applications go to
    /// `$CMCR_APPS_DIR` (default /Applications; real sudo resets the environment, so only the tests use it).
    ///
    /// Every package and application is checked by Gatekeeper first (`spctl --assess`: a valid signature of an
    /// identified developer and Apple's notarization, or Apple / App Store software) and refused otherwise,
    /// unless the script sets `CMCR_ALLOW_UNSIGNED=1` (the teacher's explicit choice for in-house installers;
    /// see `installPrelude`). `installer` itself still refuses broken or untrusted signatures (no `-allowUntrusted`).
    ///
    /// An application somebody has open is never replaced and never closed: the item is skipped with the account named
    /// and the script ends with `ScriptCode.caskAppRunning` (unless something else failed: 1). For a package the
    /// applications in its payload are checked (`pkgutil --payload-files`), and those its components are installed as
    /// (`install-location="/Applications/X.app"`); what its own scripts do is not known.
    static let installLibrary = openAppsLibrary + "\n" + #"""
    CMCR_APPS="${CMCR_APPS_DIR:-/Applications}"
    # cmcr_worse CODE – the code of a failed item into the caller's `rc`: 10 (skipped, open at a student's) only while
    # nothing really failed.
    cmcr_worse() { if [ "$1" = 10 ] && [ "$rc" != 1 ]; then rc=10; else rc=1; fi; }
    # cmcr_skip_open NAME.app – somebody has the application open: says who and succeeds (the caller skips it).
    cmcr_skip_open() {
      local users; users="$(cmcr_open_procs "$CMCR_APPS" "$1" | cmcr_users_of)"
      [ -n "$users" ] || return 1
      echo "↷ Program ${1%.app} jest otwarty u: $users – pominięto, nic nie zmieniono (uczeń mógłby stracić niezapisaną pracę). Zainstaluj ponownie, gdy program będzie zamknięty."
    }
    # cmcr_pkg_locations PKG – where each component of the package is installed. Only the PackageInfo files are unpacked,
    # into a private folder.
    cmcr_pkg_locations() {
      local d info re
      d="$(mktemp -d "$CMCR_TMP/pkg-info.XXXXXX")" || return
      xar -tf "$1" 2>/dev/null | grep -E '(^|/)PackageInfo$' | while IFS= read -r info; do
        case "/$info/" in //*|*/../*) continue ;; esac
        # xar takes a regular expression, and a name that begins with „-” for an option.
        re="$(printf '%s\n' "$info" | sed -e 's/[][\\.*^$]/\\&/g' -e 's/^-/[-]/')"
        ( cd "$d" && xar -xf "$1" "$re" ) </dev/null >/dev/null 2>&1
        [ -f "$d/$info" ] && [ ! -L "$d/$info" ] || continue
        sed -n 's/.*install-location="\([^"]*\)".*/\1/p' "$d/$info" \
          | sed -e "s/&apos;/'/g" -e 's/&quot;/"/g' -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g'
      done
      rm -rf "$d"
    }
    # cmcr_pkg_skip_open PKG – the package would replace an application somebody has open: says which and who.
    cmcr_pkg_skip_open() {
      local open name rc=1
      open="$(cmcr_open_bundles "$CMCR_APPS" | cut -f 2 | sort -u)"
      [ -n "$open" ] || return 1
      { pkgutil --payload-files "$1" 2>/dev/null; cmcr_pkg_locations "$1"; } | iconv -c -f UTF-8-MAC -t UTF-8 | O="$open" awk '
        BEGIN { n = split(ENVIRON["O"], o, "\n") }
        {
          p = tolower($0) "/"; sub(/^\.\//, "", p)
          if ((e = index(p, ".app/")) == 0) next
          p = substr(p, 1, e + 3); if (p in seen) next; seen[p] = 1
          for (i = 1; i <= n; i++) {
            w = tolower(o[i]); d = length(p) - length(w)
            if (d >= 0 && substr(p, d + 1) == w && (d == 0 || substr(p, d, 1) == "/")) print o[i]
          }
        }' | sort -u > "$CMCR_TMP/pkg-open"
      while IFS= read -r name; do cmcr_skip_open "$name" && rc=0; done < "$CMCR_TMP/pkg-open"
      return $rc
    }
    cmcr_fda_hint() {
      echo "  Wskazówka: jeśli aplikacja nie jest uruchomiona, włącz „Daj użytkownikom zdalnym pełny dostęp do dysku” (Ustawienia systemowe › Ogólne › Udostępnianie › ⓘ przy „Zdalne logowanie”) – bez tego macOS nie pozwala podmieniać aplikacji." >&2
    }
    # Apple's own software, Mac App Store apps or a Developer ID certificate issued by Apple (chain checked).
    CMCR_APPLE_REQ='anchor apple or (anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate leaf[field.1.2.840.113635.100.6.1.13]))'
    # cmcr_verify_signature ITEM install|execute – Gatekeeper's verdict on a package (install) or an application
    # (execute) before root installs it. When Gatekeeper is switched off on the Mac (spctl answers "override"),
    # the signature itself is checked: Developer ID or Apple, without the notarization.
    cmcr_verify_signature() {
      local item="$1" type="$2" name out rc src origin why=""
      cmcr_phase work
      name="$(basename "$item")"
      echo "→ Sprawdzanie podpisu: $name"
      # A line break in the name would forge a line of spctl's or pkgutil's answer.
      case "$item" in
        *$'\n'*|*$'\r'*) echo "✘ $name: nazwa zawiera znak nowej linii – nie instaluję." >&2; return 1 ;;
      esac
      out="$(spctl --assess --type "$type" -vv "$item" 2>&1)"; rc=$?
      src="$(printf '%s\n' "$out" | sed -n 's/^source=//p' | head -n 1)"
      origin="$(printf '%s\n' "$out" | sed -n 's/^origin=//p' | head -n 1)"
      # spctl prints the item's path first, so only a line of its own counts: a file named „…override=…” must not
      # pass for a Mac with Gatekeeper switched off (that path checks the Developer ID, not the notarization).
      if printf '%s\n' "$out" | grep -q '^override='; then
          rc=1; src=""
          if [ "$type" = install ]; then
            out="$(pkgutil --check-signature "$item" 2>&1)"
            origin="$(printf '%s\n' "$out" | sed -n 's/^ *1\. //p' | head -n 1)"
            case "$(printf '%s\n' "$out" | sed -n 's/^ *Status: //p' | head -n 1)" in
              "signed by a developer certificate issued by Apple"*|"signed Apple Software"*) rc=0; src="Developer ID (Gatekeeper wyłączony – bez sprawdzenia notaryzacji)" ;;
              "no signature"*) why="brak podpisu" ;;
            esac
          elif codesign --verify --deep --strict -R "=$CMCR_APPLE_REQ" "$item" >/dev/null 2>&1; then
            # The requirement checks the certificate chain up to Apple's root; a certificate merely named
            # "Developer ID Application: …" (self-signed) does not satisfy it. Authority is only for the log.
            origin="$(codesign -dvv "$item" 2>&1 | sed -n 's/^Authority=//p' | head -n 1)"
            rc=0; src="Developer ID (Gatekeeper wyłączony – bez sprawdzenia notaryzacji)"
          else
            why="brak ważnego podpisu Apple lub Developer ID"
          fi
      fi
      if [ $rc -eq 0 ]; then
        echo "✔ Podpis sprawdzony: $name – ${origin:-$src}${origin:+${src:+ ($src)}}"
        return 0
      fi
      if [ -z "$why" ]; then
        case "$src$out" in
          *"no usable signature"*|*"not signed at all"*) why="brak podpisu" ;;
          *Unnotarized*) why="podpisany${origin:+ ($origin)}, ale bez notaryzacji Apple" ;;
          *) why="podpis nieuznawany przez macOS${src:+ ($src)}" ;;
        esac
      fi
      if [ "${CMCR_ALLOW_UNSIGNED:-0}" = 1 ]; then
        echo "⚠︎ $name: $why – instaluję mimo to (zezwolono na instalatory bez podpisu)." >&2
        return 0
      fi
      echo "✘ $name: $why – nie instaluję. Programy bez ważnego podpisu i notaryzacji Apple mogą być podrobione albo zmienione po drodze. Jeśli to zaufany instalator (np. przygotowany w szkole), zaznacz „Zezwalaj na instalatory bez podpisu Apple” w dziale Instalacja › Bezpieczeństwo (cmcrctl: --allow-unsigned)." >&2
      return 1
    }
    cmcr_skip_uninstaller() {
      case "$(basename "$1")" in *[Uu]ninstall*) echo "↷ Pomijam $(basename "$1")"; return 0 ;; esac
      return 1
    }
    # Copies the new bundle next to the old one and swaps them, so no stale files of the old version survive
    # (a merged bundle has a broken code signature) and the app is never half-copied.
    cmcr_install_app_bundle() {
      local src="$1" name; name="$(basename "$src")"
      local dst="$CMCR_APPS/$name" new="$CMCR_APPS/.$name.cmcr-new" old="$CMCR_APPS/.$name.cmcr-old"
      cmcr_verify_signature "$src" execute || return 1
      if [ -e "$dst" ] && cmcr_skip_open "$name"; then return 10; fi
      echo "→ Kopiowanie $name do $CMCR_APPS"
      rm -rf "$new" "$old" 2>/dev/null
      if ! ditto "$src" "$new"; then rm -rf "$new"; echo "✘ Nie udało się skopiować $name" >&2; return 1; fi
      xattr -dr com.apple.quarantine "$new" 2>/dev/null
      chown -R root:admin "$new" 2>/dev/null
      # Copying takes a while: asked again right before the swap.
      if [ -e "$dst" ] && cmcr_skip_open "$name"; then rm -rf "$new"; return 10; fi
      # Between the two moves there is no application: not to be interrupted.
      cmcr_phase install
      if [ -e "$dst" ] || [ -L "$dst" ]; then
        if ! mv "$dst" "$old" 2>/dev/null; then
          rm -rf "$new"; echo "✘ Nie można zastąpić $dst" >&2; cmcr_fda_hint; return 1
        fi
      fi
      if ! mv "$new" "$dst"; then
        [ -e "$old" ] && mv "$old" "$dst"
        rm -rf "$new"; echo "✘ Nie udało się zainstalować $name" >&2; return 1
      fi
      cmcr_phase work
      if [ -e "$old" ] && ! rm -rf "$old" 2>/dev/null; then
        echo "⚠︎ Nie usunięto poprzedniej wersji ($old)" >&2; cmcr_fda_hint
      fi
      echo "✔ Zainstalowano $name"
    }
    cmcr_install_pkg() {
      cmcr_verify_signature "$1" install || return 1
      if cmcr_pkg_skip_open "$1"; then return 10; fi
      echo "→ installer -pkg $(basename "$1")"
      cmcr_phase install
      installer -pkg "$1" -target / || { cmcr_phase work; return 1; }
      cmcr_phase work
      echo "✔ Zainstalowano pakiet $(basename "$1")"
    }
    # Disk images still mounted when the job ends early (cancelled: SIGTERM to the job) are detached by the EXIT trap,
    # so a hidden (-nobrowse) volume does not stay until the next restart.
    CMCR_DMG_BASES=""; CMCR_DMG_TRAP=0
    cmcr_dmg_cleanup() {
      local b m
      for b in $CMCR_DMG_BASES; do
        for m in "$b"/*; do
          [ -d "$m" ] || continue
          hdiutil detach "$m" -force -quiet 2>/dev/null
          rmdir "$m" 2>/dev/null
        done
        rmdir "$b" 2>/dev/null
      done
    }
    cmcr_install_dmg() {
      local base err mnt rc=0 found=0 p
      base="$(mktemp -d /tmp/cmcr-mnt.XXXXXX)" || return 1
      # In the private $CMCR_TMP: a name derived from $base in world-writable /tmp could be pre-created
      # as a symlink by another user and root would overwrite its target.
      err="$(mktemp "$CMCR_TMP/hdiutil.XXXXXX")" || { rmdir "$base"; return 1; }
      [ $CMCR_DMG_TRAP = 1 ] || { cmcr_on_exit cmcr_dmg_cleanup; CMCR_DMG_TRAP=1; }
      CMCR_DMG_BASES="$CMCR_DMG_BASES $base"
      echo "→ Montowanie $(basename "$1")"
      # PAGER=cat + yes: images with a licence agreement would otherwise wait for "Agree Y/N?".
      # -mountrandom also copes with images that contain several volumes.
      if ! yes | PAGER=cat hdiutil attach "$1" -readonly -nobrowse -noverify -noautoopen -mountrandom "$base" >/dev/null 2>"$err"; then
        echo "✘ Nie można zamontować obrazu dysku: $(grep -v deprecated "$err" | head -3)" >&2
        rm -f "$err"; rmdir "$base" 2>/dev/null; CMCR_DMG_BASES="${CMCR_DMG_BASES// $base/}"; return 1
      fi
      rm -f "$err"
      for mnt in "$base"/*; do
        for p in "$mnt"/*.pkg "$mnt"/*.mpkg; do
          [ -e "$p" ] || continue
          cmcr_skip_uninstaller "$p" && continue
          found=1; cmcr_install_pkg "$p" || cmcr_worse $?
        done
      done
      if [ $found = 0 ]; then
        for mnt in "$base"/*; do
          for p in "$mnt"/*.app; do
            [ -e "$p" ] || continue
            cmcr_skip_uninstaller "$p" && continue
            found=1; cmcr_install_app_bundle "$p" || cmcr_worse $?
          done
        done
      fi
      for mnt in "$base"/*; do
        [ -d "$mnt" ] || continue
        hdiutil detach "$mnt" -quiet 2>/dev/null || hdiutil detach "$mnt" -force -quiet 2>/dev/null
        rmdir "$mnt" 2>/dev/null
      done
      rmdir "$base" 2>/dev/null
      # Detached: the trap must not touch the name later (another job may get the same one from mktemp).
      CMCR_DMG_BASES="${CMCR_DMG_BASES// $base/}"
      if [ $found = 0 ]; then echo "✘ W obrazie nie ma pliku .pkg ani .app" >&2; return 1; fi
      return $rc
    }
    cmcr_install_dir() {
      local found=0 rc=0 item
      while IFS= read -r -d '' item; do
        cmcr_skip_uninstaller "$item" && continue
        found=1; cmcr_install_item "$item" || cmcr_worse $?
      done < <(find "$1" -mindepth 1 -maxdepth 2 -name '__MACOSX' -prune -o \( -name '*.app' -o -name '*.pkg' -o -name '*.mpkg' -o -name '*.dmg' \) -prune -print0)
      if [ $found = 0 ]; then echo "✘ Nie znaleziono instalatora (.pkg/.dmg/.app) w $(basename "$1")" >&2; return 1; fi
      return $rc
    }
    cmcr_install_item() {
      local f="$1"
      case "$f" in
        *.pkg|*.mpkg) cmcr_install_pkg "$f" ;;
        *.dmg) cmcr_install_dmg "$f" ;;
        *.app) cmcr_install_app_bundle "$f" ;;
        *.zip)
          local d; d="$(mktemp -d "$CMCR_TMP/zip.XXXXXX")"
          echo "→ Rozpakowywanie $(basename "$f")"
          ditto -x -k "$f" "$d" && cmcr_install_dir "$d" ;;
        *)
          if [ -d "$f" ]; then cmcr_install_dir "$f"
          elif xar -tf "$f" >/dev/null 2>&1; then mv "$f" "$f.pkg"; cmcr_install_pkg "$f.pkg"
          elif hdiutil imageinfo "$f" >/dev/null 2>&1; then mv "$f" "$f.dmg"; cmcr_install_dmg "$f.dmg"
          elif unzip -tq "$f" >/dev/null 2>&1; then mv "$f" "$f.zip"; cmcr_install_item "$f.zip"
          else echo "✘ Nieobsługiwany typ pliku: $(basename "$f")" >&2; return 1
          fi ;;
      esac
    }
    """#

    /// First lines of every install script: whether installers without a valid Apple signature may be installed.
    /// Always set explicitly, so nothing in the remote environment can switch the check off.
    static func installPrelude(allowUnsigned: Bool) -> String {
        "CMCR_ALLOW_UNSIGNED=\(allowUnsigned ? 1 : 0)\n" + installLibrary + "\n"
    }

    /// `https://` (or a local `file://`) address: the only ones `installFromURL` downloads, since a plain
    /// `http://` download could be swapped on the school network before root installs it.
    public static func isSecureDownloadURL(_ text: String) -> Bool {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "file" { return true }
        return scheme == "https" && !(url.host ?? "").isEmpty
    }

    /// A SHA-256 checksum as 64 lowercase hex digits (spaces and letter case ignored), or nil when malformed.
    public static func normalizedSHA256(_ text: String) -> String? {
        let hex = text.filter { !$0.isWhitespace }.lowercased()
        guard hex.count == 64, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
        return hex
    }

    /// Installs everything contained in an uploaded payload archive. Items without a valid Apple signature and
    /// notarization are refused unless `allowUnsigned` (see `installLibrary`).
    public static func installPayload(remoteTar: String, allowUnsigned: Bool = false) -> RemoteScript {
        RemoteScript(installPrelude(allowUnsigned: allowUnsigned) + #"""
        TAR=\#(shQuote(remoteTar))
        STAGE="$CMCR_TMP/payload"; mkdir -p "$STAGE"
        tar -xf "$TAR" --no-same-owner -C "$STAGE"; X=$?
        \#(dropUpload)
        [ $X = 0 ] || { echo "✘ Nie udało się rozpakować przesłanych plików" >&2; exit 2; }
        rc=0
        for item in "$STAGE"/*; do
          [ -e "$item" ] || continue
          cmcr_install_item "$item" || cmcr_worse $?
        done
        exit $rc
        """#, asRoot: true)
    }

    /// Downloads an installer on the target Mac and installs it.
    ///
    /// Only over https (also after redirects; `file://` for a file already on the Mac): the download goes
    /// straight into a root installer on every selected Mac. With `sha256` the file must have exactly that
    /// checksum. Then the same signature check as for uploaded installers (`allowUnsigned`). The output, which stays in
    /// a log on the Mac, shows the address without its query: that may be a token.
    public static func installFromURL(_ url: String, sha256: String? = nil, allowUnsigned: Bool = false) -> RemoteScript {
        RemoteScript(installPrelude(allowUnsigned: allowUnsigned) + #"""
        URL=\#(shQuote(url)); SHOWN=\#(shQuote(CommandLineLog.publicURL(url))); SHA=\#(shQuote((sha256 ?? "").lowercased()))
        case "$(printf '%s' "$URL" | tr '[:upper:]' '[:lower:]')" in
          https://?*|file://*) ;;
          *) echo "✘ Instalator można pobrać tylko przez https:// (połączenie szyfrowane) – przez http:// ktoś w sieci mógłby podmienić plik. Podano: $SHOWN" >&2; exit 2 ;;
        esac
        case "$SHA" in
          "") ;;
          *[!0-9a-f]*) echo "✘ Niepoprawna suma SHA-256: $SHA" >&2; exit 2 ;;
          *) [ ${#SHA} = 64 ] || { echo "✘ Suma SHA-256 musi mieć 64 znaki (podano ${#SHA})" >&2; exit 2; } ;;
        esac
        NAME="$(basename "${URL%%[?#]*}")"
        case "$NAME" in ""|/|.|..|*:*) NAME="download" ;; esac
        mkdir -p "$CMCR_TMP/dl"; F="$CMCR_TMP/dl/$NAME"
        echo "→ Pobieranie $SHOWN"
        TOTAL="$(curl -sIL --proto '=https,file' --proto-redir '=https' --max-time 15 "$URL" 2>/dev/null | tr -d '\r' \
          | awk 'tolower($1) == "content-length:" && $2 + 0 > 0 {n = $2} END {printf "%.0f", n}')"
        cmcr_phase download "$TOTAL" "$F"
        curl -fsSL --proto '=https,file' --proto-redir '=https' --retry 2 --connect-timeout 20 -o "$F" "$URL" \
          || { echo "✘ Pobieranie nie powiodło się" >&2; exit 2; }
        cmcr_phase work
        if [ -n "$SHA" ]; then
          GOT="$(shasum -a 256 "$F" | awk '{print $1}')"
          if [ "$GOT" != "$SHA" ]; then
            echo "✘ Suma kontrolna SHA-256 pobranego pliku się nie zgadza – plik mógł zostać podmieniony, nie instaluję. Oczekiwano $SHA, jest $GOT." >&2
            rm -f "$F"; exit 2
          fi
          echo "✔ Suma SHA-256 zgodna"
        fi
        cmcr_install_item "$F"
        """#, asRoot: true)
    }

    /// Runs Homebrew as the admin. `arguments` is shell text (e.g. `install oracle-jdk`). `brew install` of a program that
    /// is there already leaves it alone, also when it is outdated: replacing it is an update, which skips what a
    /// student has open (`caskUpgrade`).
    ///
    /// Phases of a long installation (Scripts+LongInstall.swift): with `install --cask` the programs that are not there yet
    /// are downloaded first (`brew fetch`, always safe to stop); Homebrew then replaces applications, which nothing
    /// interrupts. Command-line formulae may be interrupted, as before.
    public static func brew(_ arguments: String) -> RemoteScript {
        let words = arguments.split(whereSeparator: \.isWhitespace).map(String.init)
        let has = { (flag: String) in words.contains(flag) }
        let names = words.dropFirst().filter { $0 != "--cask" }
        let simple = !names.isEmpty && names.allSatisfy {
            $0.range(of: #"^'?[A-Za-z0-9@+._][A-Za-z0-9@+._/-]*'?$"#, options: .regularExpression) != nil
        }
        let fetch = words.first == "install" && has("--cask") && simple ? #"""
        NEW=()
        for N in \#(names.joined(separator: " ")); do brew list --cask "$N" >/dev/null 2>&1 </dev/null || NEW[${#NEW[@]}]="$N"; done
        if [ ${#NEW[@]} -gt 0 ]; then
          cmcr_phase download 0 "$DL"
          echo "→ brew fetch --cask ${NEW[*]}"
          brew fetch --cask "${NEW[@]}" </dev/null || { RC=$?; echo "✘ Homebrew nie pobrał programu (kod $RC) – nic nie zainstalowano." >&2; exit 1; }
        fi

        """# : ""
        let safeToCut = has("--formula") || (words.first == "install" && !has("--cask"))
        let long = !["install", "reinstall", "upgrade"].contains(words.first) ? "" : progressLibrary + "\n" + #"""
        if B="$(cask_brew_busy)"; then
          echo "✘ Na komputerze działa inne polecenie Homebrew (od $(cask_since "$B")) – poczekaj, aż się skończy, i spróbuj ponownie." >&2
          exit \#(ScriptCode.brewBusy)
        fi
        DL="$(brew --cache 2>/dev/null)/downloads"
        \#(fetch)cmcr_phase \#(safeToCut ? "unpack" : "install") 0 "$DL"
        """#
        return RemoteScript(#"""
        if ! command -v brew >/dev/null 2>&1; then
          echo "Homebrew nie jest zainstalowany (użyj „Zainstaluj Homebrew”)." >&2; exit 2
        fi
        export HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 NONINTERACTIVE=1
        \#(long)
        with_askpass brew \#(arguments)
        """#)
    }

    /// The official installer is downloaded to a file first: `bash -c "$(curl …)"` ran an empty script – and
    /// reported success – when the download failed. Success means `brew` is there afterwards.
    public static func installHomebrew() -> RemoteScript {
        RemoteScript(#"""
        if command -v brew >/dev/null 2>&1; then echo "Homebrew już jest: $(brew --version | head -1)"; exit 0; fi
        F="$CMCR_TMP/brew-install.sh"
        echo "→ Pobieranie instalatora Homebrew"
        if ! curl -fsSL --retry 2 --connect-timeout 20 -o "$F" https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh || [ ! -s "$F" ]; then
          echo "✘ Nie udało się pobrać instalatora Homebrew (brak internetu albo zablokowany GitHub) – nic nie zainstalowano." >&2
          exit 1
        fi
        with_askpass env NONINTERACTIVE=1 /bin/bash "$F"; RC=$?
        if [ $RC -ne 0 ]; then echo "✘ Instalator Homebrew zakończył się błędem (kod $RC)." >&2; exit $RC; fi
        if ! command -v brew >/dev/null 2>&1; then
          echo "✘ Instalator Homebrew zakończył pracę, ale nie znaleziono polecenia brew." >&2; exit 1
        fi
        echo "✔ Zainstalowano $(brew --version | head -1)"
        """#)
    }

    // MARK: - Unity Hub / Android SDK (notes.md)

    /// Unity Hub of the account the script runs as (`$CMCR_APPS_DIR` stands in for /Applications in the tests).
    static let unityHubFind = #"""
    APPS="${CMCR_APPS_DIR:-/Applications}"
    HUB="$APPS/Unity Hub.app/Contents/MacOS/Unity Hub"
    if [ ! -x "$HUB" ]; then echo "Brak Unity Hub w $APPS – zainstaluj go najpierw (Instalacja › Homebrew: unity-hub, jako cask)." >&2; exit 2; fi
    """#

    /// `IP`: the folder this account's Unity Hub installs editors into (Unity Hub › Settings › Installs); the default
    /// one when Hub gives none or is not there. Needs `APPS` and `HUB`.
    static let unityEditorsFolder = #"""
    IP=""; [ -x "$HUB" ] && IP="$("$HUB" -- --headless install-path --get 2>/dev/null </dev/null | tail -n 1)"
    case "$IP" in /*) IP="${IP%/}" ;; *) IP="$APPS/Unity/Hub/Editor" ;; esac
    """#

    /// Sets `V` to an exact version. A line (6000.6) is the newest editor of that line installed on this Mac: actions on an
    /// editor that is already there (modules, Android SDK) must not follow a newer release on Unity's servers.
    static func unityInstalledVersion(_ versionOrLine: String) -> String {
        guard UnityReleases.isLine(versionOrLine) else { return "V=\(shQuote(versionOrLine))" }
        return #"""
        L=\#(shQuote(versionOrLine)); V=""; VK=""
        for D in "$IP/$L".*/; do
          [ -x "$D/Unity.app/Contents/MacOS/Unity" ] || continue
          N="$(basename "$D")"
          # 6000.6.10f1 → 006000000006000010000003000001: numbers in order, finals (f) above betas (b) and alphas (a).
          K="$(printf '%s\n' "$N" | sed 's/a/.0./;s/b/.1./;s/c/.2./;s/f/.3./;s/p/.4./' | awk -F. '{for (i = 1; i <= NF; i++) printf "%06d", $i}')"
          if [ -z "$V" ] || [[ "$K" > "$VK" ]]; then V="$N"; VK="$K"; fi
        done
        if [ -z "$V" ]; then
          echo "✘ Na tym komputerze nie ma edytora Unity z linii $L (w $IP) – najpierw „Zainstaluj edytor”." >&2; exit 2
        fi
        echo "→ Unity $V (najnowsza zainstalowana z linii $L)"
        """#
    }

    /// Shell functions that tell whether the editor in `ED` and its modules are complete (see `unityInstallEditor`).
    /// Need `ED`, `MARK`, `MODLIST`, `V` and `CS`, and `cmcr_plist` from `RemoteScript.library`.
    static let unityCompleteness = #"""
    # Hub's modules.json → "id<TAB>parent<TAB>selected" per module, in $MODLIST.
    cmcr_unity_read() {
      local i=0 id
      : > "$MODLIST"
      while id="$(plutil -extract "$i.id" raw -o - "$ED/modules.json" 2>/dev/null)"; do
        printf '%s\t%s\t%s\n' "$id" "$(cmcr_plist "$ED/modules.json" "$i.parent")" \
          "$(cmcr_plist "$ED/modules.json" "$i.selected")" >> "$MODLIST"
        i=$((i + 1))
      done
    }
    # What to ask Hub for so that module $1 is complete, one id per line (nothing: complete): the module itself when it is
    # not installed; otherwise, for every module under it (what --childModules installs) that is not, the child of $1 it
    # belongs to.
    cmcr_unity_missing() {
      awk -F'\t' -v top="$1" '
        { id[NR] = $1; par[NR] = $2; sel[NR] = $3 }
        END {
          for (i = 1; i <= NR; i++) if (id[i] == top) found = (sel[i] == "true") ? 2 : 1
          if (found != 2) { print top; exit }
          branch[top] = top
          do {
            changed = 0
            for (i = 1; i <= NR; i++) if (!(id[i] in branch) && (par[i] in branch)) {
              branch[id[i]] = (par[i] == top) ? id[i] : branch[par[i]]; changed = 1
            }
          } while (changed)
          for (i = 1; i <= NR; i++) if (id[i] != top && (id[i] in branch) && sel[i] != "true" && !(branch[id[i]] in shown)) {
            shown[branch[id[i]]] = 1; print branch[id[i]]
          }
        }' "$MODLIST"
    }
    # The files the Android SDK action needs; for each one missing, the module of Hub that brings it.
    cmcr_unity_files() {
      [ "$1" = android ] || return 0
      local b="$ED/PlaybackEngines/AndroidPlayer" j
      if ! ls "$b"/SDK/cmdline-tools/*/bin/sdkmanager >/dev/null 2>&1 || [ ! -d "$b/NDK" ]; then echo android-sdk-ndk-tools; fi
      if [ ! -x "$b/OpenJDK/bin/java" ] && [ ! -x "$b/OpenJDK/Contents/Home/bin/java" ]; then
        j="$(awk -F'\t' '$2 == "android" && $1 ~ /^android-open-jdk/ {print $1; exit}' "$MODLIST")"
        echo "${j:-android-open-jdk}"
      fi
    }
    cmcr_unity_need() {
      local m; m="$(cmcr_unity_missing "$1")"
      if [ "$m" = "$1" ]; then printf '%s\n' "$1"; return; fi
      { [ -z "$m" ] || printf '%s\n' "$m"; cmcr_unity_files "$1"; } | awk 'NF && !seen[$0]++'
    }
    # The editor is complete: CMCR's marker (written after a checked install), or – installed some other way – Hub's
    # modules.json and a valid signature of Unity.app. A binary alone may be what an interrupted install left.
    cmcr_unity_editor_ok() {
      [ -x "$ED/Unity.app/Contents/MacOS/Unity" ] || return 1
      [ -f "$MARK" ] && return 0
      [ -f "$ED/modules.json" ] && codesign --verify --strict "$ED/Unity.app" 2>/dev/null
    }
    cmcr_unity_mark() { { printf 'version=%s\nchangeset=%s\ninstalled=%s\n' "$V" "$CS" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$MARK"; } 2>/dev/null; }
    """#

    /// Room on the disk and the check of the result, shared by `unityInstallEditor` and `unityInstallModules`. Need what
    /// `unityCompleteness` needs, plus `MODS`, `MODKB`, `IP` and `HUB`.
    static let unityInstallSteps = #"""
    cmcr_unity_gb() { awk -v k="$1" 'BEGIN {printf "%.1f", k / 1048576}'; }
    # Stops unless the volume of the install folder keeps a reserve: $1 KB (download and unpacked files; 0 = size
    # unknown, no check) plus 10% of the volume, at least 10 GB, must be free.
    cmcr_unity_room() {
      [ "$1" -gt 0 ] 2>/dev/null || return 0
      local d="$IP" total free reserve
      while [ ! -d "$d" ]; do d="$(dirname "$d")"; done
      set -- "$1" $(df -Pk "$d" 2>/dev/null | awk 'NR == 2 {print $2, $4}')
      total="${2:-0}"; free="${3:-}"
      [ -n "$free" ] || return 0
      reserve=$((total / 10)); [ "$reserve" -ge 10485760 ] || reserve=10485760
      [ "$free" -lt $(($1 + reserve)) ] || return 0
      echo "✘ Za mało miejsca na dysku: wolne $(cmcr_unity_gb "$free") GB, potrzeba ok. $(cmcr_unity_gb "$1") GB (pobranie i rozpakowanie) i $(cmcr_unity_gb "$reserve") GB zapasu (10% dysku, co najmniej 10 GB). Nic nie zainstalowano." >&2
      exit 1
    }
    # What is missing of the modules in MODS → TODO (ids for Hub) and NEED (KB of those modules).
    cmcr_unity_todo() {
      local i P X
      TODO=(); NEED=0
      for ((i = 0; i < ${#MODS[@]}; i++)); do
        P="$(cmcr_unity_need "${MODS[$i]}")"
        [ -n "$P" ] || continue
        while IFS= read -r X; do [ -z "$X" ] || TODO[${#TODO[@]}]="$X"; done <<< "$P"
        NEED=$((NEED + MODKB[$i]))
      done
    }
    cmcr_unity_writable() {
      [ -w "$1" ] && return 0
      echo "✘ Konto $(id -un) nie może zapisywać w $1 (właściciel: $(stat -f %Su "$1" 2>/dev/null)) – Unity Hub nie zainstaluje tam edytora. Zmień właściciela, np. w Poleceniach jako root: chown -R $(id -un):admin \"$1\"" >&2
      exit 1
    }
    # Runs Hub with the arguments, then looks on the disk for what it was to install.
    cmcr_unity_run_hub() {
      cmcr_phase download 0 "$ED"
      "$HUB" -- --headless "$@" --errors </dev/null
      RC=$?
      cmcr_phase work
      if [ ! -x "$ED/Unity.app/Contents/MacOS/Unity" ]; then
        echo "✘ Unity Hub zakończył pracę (kod $RC), ale w $ED nie ma edytora Unity $V." >&2
        exit 1
      fi
      if [ $RC -ne 0 ] && ! codesign --verify --strict "$ED/Unity.app" 2>/dev/null; then
        echo "✘ Unity Hub zakończył się kodem $RC, a edytor w $ED jest niepełny (podpis Unity.app się nie zgadza). Usuń ten folder i spróbuj ponownie." >&2
        exit 1
      fi
      cmcr_unity_read
      MISS=""
      for M in ${MODS[@]+"${MODS[@]}"}; do
        P="$(cmcr_unity_need "$M")"
        [ -z "$P" ] || MISS="$MISS $(printf '%s' "$P" | tr '\n' ' ')"
      done
      MISS="$(printf '%s' "$MISS" | sed 's/  */ /g; s/ $//')"
      if [ -n "$MISS" ]; then
        echo "✘ Unity $V jest, ale brakuje:$MISS (kod Unity Hub $RC) – ponowna instalacja doinstaluje brakujące części." >&2
        exit 1
      fi
    }
    """#

    public static func unityHub(_ arguments: [String]) -> RemoteScript {
        RemoteScript(#"""
        \#(unityHubFind)
        "$HUB" -- --headless \#(arguments.map(shQuote).joined(separator: " ")) </dev/null
        """#)
    }

    /// Installs an editor through Unity Hub (headless, as the administrator account – Hub unpacks the packages
    /// itself, no root needed) for the Mac's own architecture (Hub defaults to Intel, which runs under Rosetta on
    /// Apple Silicon), together with the child modules of the selected modules – for `android` that is the
    /// Android SDK & NDK Tools and OpenJDK, without which `sdkmanager` does not exist.
    ///
    /// A Mac whose editor and modules are complete is skipped; one that lacks modules, or parts of them, gets only those.
    /// Complete: the editor carries CMCR's marker (written after a checked install) or – installed some other way – has
    /// Hub's modules.json and a valid signature; each module and every module under it is selected in modules.json; for
    /// android also the files the Android SDK action needs (sdkmanager, NDK, OpenJDK). An editor that is there but not
    /// complete (an interrupted install) is installed again. With `diskNeed` (from the Unity Release API) a Mac that would
    /// keep less than 10% of its volume (at least 10 GB) free stops before downloading. Success is checked on disk
    /// afterwards: Hub's exit code is not reliable (it reports 1 after some successful installs, HUBX-520), so with a code
    /// other than 0 the editor must also pass the signature check.
    public static func unityInstallEditor(version: String, modules: [String], changeset: String = "",
                                          diskNeed: UnityDiskNeed? = nil) -> RemoteScript {
        RemoteScript(#"""
        \#(unityHubFind)
        \#(unityEditorsFolder)
        V=\#(shQuote(version)); CS=\#(shQuote(changeset)); EDKB=\#(diskNeed?.editorKB ?? 0)
        MODS=(\#(modules.map(shQuote).joined(separator: " ")))
        MODKB=(\#(modules.map { String(diskNeed?.modulesKB[$0] ?? 0) }.joined(separator: " ")))
        ARCH=x86_64; [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] && ARCH=arm64
        ED="$IP/$V"; MARK="$ED/.cmcr-installed"; MODLIST="$CMCR_TMP/unity-modules.tsv"
        \#(unityCompleteness)
        \#(unityInstallSteps)
        if cmcr_unity_editor_ok; then
          cmcr_unity_read
          cmcr_unity_todo
          if [ ${#TODO[@]} -eq 0 ]; then
            [ -f "$MARK" ] || cmcr_unity_mark
            echo "✔ Unity $V jest już zainstalowany${MODS[0]+ (moduły: ${MODS[*]})} – pominięto."
            exit 0
          fi
          echo "→ Unity $V już jest, brakuje: ${TODO[*]}"
          cmcr_unity_room "$NEED"
          set -- install-modules --version "$V"
        else
          NEED=$EDKB; for K in ${MODKB[@]+"${MODKB[@]}"}; do NEED=$((NEED + K)); done
          cmcr_unity_room "$NEED"
          D="$IP"; while [ ! -d "$D" ]; do D="$(dirname "$D")"; done
          cmcr_unity_writable "$D"
          if [ -d "$ED" ]; then
            echo "Uwaga: w $ED jest niepełna instalacja Unity $V (przerwana?) – Unity Hub zainstaluje edytor ponownie. Gdyby się nie udało, usuń ten folder i spróbuj jeszcze raz."
          fi
          TODO=(${MODS[@]+"${MODS[@]}"})
          set -- install --version "$V"
          [ -n "$CS" ] && set -- "$@" --changeset "$CS"
          set -- "$@" --architecture "$ARCH"
        fi
        for M in ${TODO[@]+"${TODO[@]}"}; do set -- "$@" -m "$M"; done
        [ ${#TODO[@]} -gt 0 ] && set -- "$@" --childModules
        echo "→ Unity Hub ($ARCH): $*"
        cmcr_unity_run_hub "$@"
        cmcr_unity_mark
        [ $RC -eq 0 ] || echo "Uwaga: Unity Hub zakończył się kodem $RC, ale edytor i moduły są na miejscu."
        echo "✔ Unity $V ($ARCH) w $ED${MODS[0]+, moduły: ${MODS[*]}}"
        """#)
    }

    /// Adds modules to an editor that is already installed; a line (6000.6) means its newest version on the Mac. With the
    /// same care as `unityInstallEditor`: what is there already is skipped, a module the editor does not know is refused,
    /// the disk must have room (`diskNeed`: only the modules' sizes count) and the result is looked up on the disk.
    public static func unityInstallModules(version: String, modules: [String], diskNeed: UnityDiskNeed? = nil) -> RemoteScript {
        RemoteScript(#"""
        \#(unityHubFind)
        \#(unityEditorsFolder)
        \#(unityInstalledVersion(version))
        CS=""
        MODS=(\#(modules.map(shQuote).joined(separator: " ")))
        MODKB=(\#(modules.map { String(diskNeed?.modulesKB[$0] ?? 0) }.joined(separator: " ")))
        ED="$IP/$V"; MARK="$ED/.cmcr-installed"; MODLIST="$CMCR_TMP/unity-modules.tsv"
        \#(unityCompleteness)
        \#(unityInstallSteps)
        if [ ! -x "$ED/Unity.app/Contents/MacOS/Unity" ]; then
          echo "✘ Na tym komputerze nie ma edytora Unity $V (w $IP) – najpierw „Zainstaluj edytor”." >&2; exit 2
        fi
        if ! cmcr_unity_editor_ok; then
          echo "✘ Edytor Unity $V w $ED jest niepełny (przerwana instalacja?) – użyj „Zainstaluj edytor”: zainstaluje go ponownie razem z modułami." >&2; exit 1
        fi
        [ ${#MODS[@]} -gt 0 ] || { echo "✘ Nie wybrano modułów." >&2; exit 2; }
        cmcr_unity_read
        # Hub's list of the editor's modules, when there is one, is the last word on what exists for it.
        if [ -s "$MODLIST" ]; then
          for M in "${MODS[@]}"; do
            cut -f 1 "$MODLIST" | grep -qxF -- "$M" && continue
            echo "✘ Unity $V nie ma modułu $M. Dostępne: $(awk -F'\t' '$2 == "" { l = l (l == "" ? "" : ", ") $1 } END { print l }' "$MODLIST"). Nic nie zainstalowano." >&2; exit 2
          done
        fi
        cmcr_unity_todo
        if [ ${#TODO[@]} -eq 0 ]; then
          echo "✔ Unity $V ma już te moduły: ${MODS[*]} – pominięto."; exit 0
        fi
        echo "→ Unity $V, do zainstalowania: ${TODO[*]}"
        cmcr_unity_room "$NEED"
        cmcr_unity_writable "$ED"
        set -- install-modules --version "$V"
        for M in "${TODO[@]}"; do set -- "$@" -m "$M"; done
        set -- "$@" --childModules
        echo "→ Unity Hub: $*"
        cmcr_unity_run_hub "$@"
        [ $RC -eq 0 ] || echo "Uwaga: Unity Hub zakończył się kodem $RC, ale moduły są na miejscu."
        echo "✔ Unity $V w $ED, moduły: ${MODS[*]}"
        """#)
    }

    public static func androidSDK(unityVersion: String, apiLevels: [String]) -> RemoteScript {
        let packages = ["platform-tools"] + apiLevels.map { "platforms;android-\($0)" }
        return RemoteScript(#"""
        APPS="${CMCR_APPS_DIR:-/Applications}"; HUB="$APPS/Unity Hub.app/Contents/MacOS/Unity Hub"
        \#(unityEditorsFolder)
        \#(unityInstalledVersion(unityVersion))
        BASE="$IP/$V/PlaybackEngines/AndroidPlayer"
        SDKM="$BASE/SDK/cmdline-tools/latest/bin/sdkmanager"
        if [ ! -x "$SDKM" ]; then
          L="$(ls -d "$BASE"/SDK/cmdline-tools/*/bin/sdkmanager 2>/dev/null)"
          SDKM="$(printf '%s\n' "$L" | sort -V 2>/dev/null | tail -1)"
          [ -n "$SDKM" ] || SDKM="$(printf '%s\n' "$L" | tail -1)"
        fi
        if [ ! -x "$SDKM" ]; then
          echo "Nie znaleziono sdkmanager w $BASE/SDK/cmdline-tools – zainstaluj moduł Android razem z modułami podrzędnymi (przyciski „Zainstaluj edytor” / „Dodaj moduły” robią to automatycznie)." >&2; exit 2
        fi
        for J in "$BASE/OpenJDK" "$BASE/OpenJDK/Contents/Home"; do
          if [ -x "$J/bin/java" ]; then export JAVA_HOME="$J"; break; fi
        done
        echo "→ $SDKM ${JAVA_HOME:+(JAVA_HOME=$JAVA_HOME)}"
        cmcr_phase download 0 "$BASE/SDK"
        yes | "$SDKM" --sdk_root="$BASE/SDK" \#(packages.map(shQuote).joined(separator: " "))
        """#)
    }

    // Software updates (`softwareupdate`): see Scripts+Updates.swift.

    // MARK: - Files (cmcr-push / cmcr-pull)

    /// Numeric chmod modes as used by the presets (cmcr-push: 777) applied with `chmod -R` would make folders
    /// unopenable (644, 700) or every plain file executable (755, 777). They are translated to symbolic
    /// modes with `X`: folders keep execute (search) wherever read is allowed, files only when they were
    /// already executable. 644 → files 644 / folders 755, 700 → 600 / 700, 777 → 666 / 777.
    /// Other values are returned unchanged.
    public static func dirSafeMode(_ mode: String) -> String {
        var digits = mode.trimmingCharacters(in: .whitespaces)
        if digits.count == 4, digits.hasPrefix("0") { digits.removeFirst() }
        guard digits.count == 3, digits.allSatisfy({ ("0"..."7").contains($0) }) else { return mode }
        return zip(["u", "g", "o"], digits).map { who, ch -> String in
            let d = Int(String(ch))!
            var p = ""
            if d & 4 != 0 { p += "r" }
            if d & 2 != 0 { p += "w" }
            if d & 5 != 0 { p += "X" }
            return "\(who)=\(p)"
        }.joined(separator: ",")
    }

    /// Receives an upload (`SSH.upload`): the rest of stdin after the password line goes into `<dir>/payload.tar`.
    /// `mkdir` is atomic and refuses a name that exists (a planted link too); umask 077 makes the folder 0700 and the
    /// archive 0600. A file shorter or longer than `expectedBytes` (connection lost, upload cancelled) is deleted with
    /// its folder before anything else is printed, so no partial archive stays in /tmp (exit 4).
    public static func receiveUpload(dir: String, expectedBytes: Int64) -> RemoteScript {
        RemoteScript(#"""
        D=\#(shQuote(dir)); N=\#(max(0, expectedBytes))
        trap '' PIPE
        umask 077
        mkdir -- "$D" 2>/dev/null || { echo "✘ Nie można przygotować folderu tymczasowego $D na tym komputerze." >&2; exit 2; }
        cat > "$D/payload.tar"
        GOT="$(/usr/bin/stat -f %z "$D/payload.tar" 2>/dev/null)"
        if [ "${GOT:-0}" != "$N" ]; then
          rm -rf -- "$D"
          echo "✘ Przesłano ${GOT:-0} z $N bajtów – połączenie przerwane, niepełny plik usunięty." >&2
          exit 4
        fi
        """#)
    }

    /// Removes the uploaded archive and its private folder (`UploadTarget`) once it was unpacked, also on exit.
    static let dropUpload = #"rm -f "$TAR"; case "$TAR" in /tmp/cmcr-up-*/payload.tar) rmdir "${TAR%/*}" 2>/dev/null ;; esac"#

    /// Moves an uploaded archive into its destination and fixes owner and permissions (cmcr-push).
    ///
    /// - The archive is unpacked into the private temporary folder (`$CMCR_TMP`, out of the students' reach),
    ///   owner and mode are set there, then each item is renamed into place: a file or `.app` bundle replaces the
    ///   old one as a whole (a merged bundle has stale files and a broken signature). Existing folders are merged,
    ///   like `scp -r`; their old contents keep their owner and mode (a student could have planted hard links to
    ///   other accounts' or system files there, and root's `chown -R`/`chmod -R` would hand those over).
    /// - The destination usually belongs to the student, who could swap it (or a folder on the way) for a link to
    ///   another account: a link not owned by root is refused, and everything after the check runs inside the
    ///   checked folder with relative paths (`cmcr_pin_dir`), so a later swap cannot redirect root.
    /// - An empty `owner` as root means "like the destination folder", so pushed files never stay root-owned. An
    ///   account that does not exist is refused before anything is written; a bare uid without an account only
    ///   counts for a folder of that uid (a deleted account's folder, as the remote browser passes its owner).
    /// - `{console}` with nobody logged in stops with code 3; a missing home folder is never created.
    /// - `existing: .keep` (lesson materials) leaves every file the student has; see `keepItems`.
    public static func pushFinalize(remoteTar: String, destination: String, owner: String, mode: String,
                                    asRoot: Bool, existing: ExistingFiles = .replace) -> RemoteScript {
        RemoteScript(#"""
        TAR=\#(shQuote(remoteTar)); DEST=\#(shQuote(destination)); OWNER=\#(shQuote(owner)); MODE=\#(shQuote(dirSafeMode(mode)))
        cmcr_on_exit '\#(dropUpload)'
        cmcr_require_console "$DEST" "$OWNER"
        DEST="${DEST//\{console\}/$CONSOLE_USER}"; OWNER="${OWNER//\{console\}/$CONSOLE_USER}"
        # Before anything is written: an account that does not exist (a typo in „Inny…”) would leave the files root's,
        # or hand them to a uid nobody has.
        OWNER_USER="${OWNER%%:*}"; OWNER_UID=""
        cmcr_no_owner() { echo "✘ Konto „${OWNER_USER}” nie istnieje na tym komputerze – nic nie wysłano (właściciel: ${OWNER})." >&2; exit 2; }
        case "$OWNER_USER" in
          "") ;;
          *[!0-9]*) id -u "$OWNER_USER" >/dev/null 2>&1 || cmcr_no_owner ;;
          *)
            # A bare number: a folder of a deleted account shows its uid as the owner (`stat %Su`), and `id` knows no
            # uid without an account. Such a uid is accepted only for the folder it owns (checked below, once that
            # folder is known); chown takes nothing above 2147483647.
            OWNER_NUM="${OWNER_USER#"${OWNER_USER%%[!0]*}"}"; OWNER_NUM="${OWNER_NUM:-0}"
            if [ "${#OWNER_NUM}" -gt 10 ] || [ "$OWNER_NUM" -gt 2147483647 ]; then cmcr_no_owner; fi
            id -u "$OWNER_NUM" >/dev/null 2>&1 || OWNER_UID="$OWNER_NUM" ;;
        esac
        DEST="${DEST/#\~/$HOME}"
        while [ "${DEST%/}" != "$DEST" ]; do DEST="${DEST%/}"; done
        case "$DEST" in /?*) ;; *) echo "✘ Folder docelowy musi być pełną ścieżką (np. /Users/student/Desktop): „${DEST}”" >&2; exit 2 ;; esac
        case "$DEST/" in */../*|*/./*|*//*) echo "✘ Niepoprawna ścieżka docelowa: $DEST" >&2; exit 2 ;; esac
        case "$MODE" in *[!0-7ugoarwxXst=+,-]*) echo "✘ Niepoprawne uprawnienia: $MODE" >&2; exit 2 ;; esac
        if L="$(cmcr_user_link "$DEST")"; then cmcr_link_refusal "$L"; exit 2; fi
        P="$DEST"
        while [ ! -e "$P" ] && [ ! -L "$P" ]; do P="$(dirname "$P")"; done
        [ -d "$P" ] || { echo "✘ $P nie jest folderem" >&2; exit 2; }
        if [ "$P" != "$DEST" ]; then
          # On-disk spelling: /users, /USERS or /Volumes/Macintosh HD/Users are /Users too.
          case "$(cmcr_realdir "$P")" in
            ""|/|/Users|/Volumes|/private|/private/var|/System|/System/Volumes|/System/Volumes/Data)
              echo "✘ Folder $(dirname "$DEST") nie istnieje na tym iMacu (np. konto bez katalogu domowego) – nie tworzę go." >&2; exit 2 ;;
          esac
        fi
        # From here on: relative paths inside the checked folder only.
        cmcr_pin_dir "$P"; X=$?
        case $X in
          0) ;;
          2) exit 2 ;;
          *) echo "✘ Nie można otworzyć folderu $P – brak uprawnień." >&2; exit 2 ;;
        esac
        # A uid without an account only for a folder of that uid: the destination or, when it does not exist yet, the
        # deepest folder on the way to it.
        if [ -n "$OWNER_UID" ] && [ "$(stat -f %u .)" != "$OWNER_UID" ]; then cmcr_no_owner; fi
        if [ -z "$OWNER" ] && [ "$EUID" -eq 0 ]; then
          OWNER="$(stat -f '%Su:%Sg' .)"
          echo "→ Właściciel jak w folderze docelowym: $OWNER"
        fi
        # Missing folders are created one at a time from inside their parent (cmcr_walk): a name taken meanwhile
        # by a link is refused, not followed.
        if [ "$P" != "$DEST" ]; then
          REST="${DEST#"$P"}"; REST="${REST#/}"
          cmcr_walk "$REST" create "$OWNER"
          case $? in
            0) ;;
            2) cmcr_walk_refusal "$DEST"; exit 2 ;;
            *) echo "✘ Nie można utworzyć $DEST" >&2; exit 2 ;;
          esac
        fi
        HERE="$(stat -f %d:%i .)"
        PROBE="$(mktemp -d ./.cmcr-push.XXXXXX 2>/dev/null)" || {
          echo "✘ Nie można zapisać w $DEST – brak uprawnień. Biurko, Dokumenty i Pobrane rzeczy ucznia wymagają opcji „Daj użytkownikom zdalnym pełny dostęp do dysku” (Ustawienia systemowe › Ogólne › Udostępnianie › ⓘ przy „Zdalne logowanie”)." >&2
          exit 2
        }
        rmdir "$PROBE"
        STAGE="$(mktemp -d "$CMCR_TMP/push.XXXXXX")" || { echo "✘ Nie można przygotować folderu tymczasowego" >&2; exit 2; }
        cmcr_on_exit 'rm -rf "$STAGE"'
        mkdir "$STAGE/new" "$STAGE/old"
        tar -xf "$TAR" --no-same-owner -C "$STAGE/new"; X=$?
        \#(dropUpload)
        [ $X = 0 ] || { echo "✘ Nie udało się rozpakować przesłanych plików" >&2; exit 2; }
        \#(placeItems(existing))
        """#, asRoot: asRoot)
    }

    /// Streams a remote folder as tar to stdout (cmcr-pull transport). A folder reached through a link a user
    /// planted is refused: as root that would copy another account's files to the teacher (lesson "Zbierz prace").
    /// With `options.compress` the stream is gzip -1 (the exit code stays tar's when tar fails).
    public static func pullArchive(source: String, asRoot: Bool, options: CollectOptions = CollectOptions()) -> RemoteScript {
        RemoteScript(#"""
        SRC=\#(shQuote(source))
        cmcr_require_console "$SRC"
        SRC="${SRC//\{console\}/$CONSOLE_USER}"; SRC="${SRC/#\~/$HOME}"
        [ -d "$SRC" ] || { echo "Brak folderu: $SRC" >&2; exit 2; }
        cmcr_pin_dir "$SRC"; X=$?
        case $X in
          0) ;;
          2) exit 2 ;;
          *) echo "Brak dostępu do folderu: $SRC" >&2; exit 2 ;;
        esac
        echo "remote: ls -l $SRC" >&2
        ls -l . >&2
        # Unity projects (Assets + ProjectSettings side by side): their rebuildable folders are left out. Patterns
        # for tar --exclude with the wildcard characters of the names escaped and a leading "^": without it bsdtar
        # matches a pattern at the start of any path component, so "./Library" of a project in the collected folder
        # itself would also leave out Assets/Library or Kopie/Library (review LAB-09).
        CMCR_EXCL=()
        if [ \#(options.skipUnityCaches ? 1 : 0) = 1 ]; then
          cmcr_glob_escape() {
            local s="$1" o="" c i=0
            while [ "$i" -lt ${#s} ]; do
              c="${s:$i:1}"; i=$((i + 1))
              case "$c" in '*'|'?'|'['|']'|'\') o="$o\\$c" ;; *) o="$o$c" ;; esac
            done
            printf '%s' "$o"
          }
          while IFS= read -r -d '' ps; do
            p="${ps%/ProjectSettings}"
            [ -d "$p/Assets" ] && [ ! -L "$p/Assets" ] || continue
            skipped=""
            for c in \#(CollectOptions.unityCacheFolders.joined(separator: " ")); do
              if [ -e "$p/$c" ] || [ -L "$p/$c" ]; then
                CMCR_EXCL[${#CMCR_EXCL[@]}]="--exclude"
                CMCR_EXCL[${#CMCR_EXCL[@]}]="^$(cmcr_glob_escape "$p/$c")"
                skipped="$skipped${skipped:+, }$c"
              fi
            done
            [ -z "$skipped" ] || echo "Pominięto foldery podręczne Unity ($skipped) w: ${p#./}" >&2
          done < <(find . -type d -name ProjectSettings -print0 2>/dev/null)
        fi
        if [ \#(options.compress ? 1 : 0) = 1 ]; then
          COPYFILE_DISABLE=1 tar -cf - ${CMCR_EXCL[@]+"${CMCR_EXCL[@]}"} . | gzip -1
          CMCR_RCS=("${PIPESTATUS[@]}")
          [ "${CMCR_RCS[0]}" = 0 ] || exit "${CMCR_RCS[0]}"
          exit "${CMCR_RCS[1]}"
        fi
        COPYFILE_DISABLE=1 tar -cf - ${CMCR_EXCL[@]+"${CMCR_EXCL[@]}"} .
        """#, asRoot: asRoot)
    }

    /// How much `pullArchive` with the same options would copy: `CMCR-SIZE <KB>` (the files' own sizes, not what they
    /// take on the iMac's disk, where it can tell). Only reads; the same refusal of planted links.
    public static func folderSize(source: String, asRoot: Bool, skipUnityCaches: Bool) -> RemoteScript {
        RemoteScript(#"""
        SRC=\#(shQuote(source))
        cmcr_require_console "$SRC"
        SRC="${SRC//\{console\}/$CONSOLE_USER}"; SRC="${SRC/#\~/$HOME}"
        [ -d "$SRC" ] || { echo "Brak folderu: $SRC" >&2; exit 2; }
        cmcr_pin_dir "$SRC" || { echo "Brak dostępu do folderu: $SRC" >&2; exit 2; }
        A=A; du -skA /dev/null >/dev/null 2>&1 || A=""
        kb() { du -sk$A "$1" 2>/dev/null | awk 'END {print $1 + 0}'; }
        TOTAL="$(kb .)"
        if [ \#(skipUnityCaches ? 1 : 0) = 1 ]; then
          while IFS= read -r -d '' ps; do
            p="${ps%/ProjectSettings}"
            [ -d "$p/Assets" ] && [ ! -L "$p/Assets" ] || continue
            for c in \#(CollectOptions.unityCacheFolders.joined(separator: " ")); do
              [ -e "$p/$c" ] && [ ! -L "$p/$c" ] && TOTAL=$((TOTAL - $(kb "$p/$c")))
            done
          done < <(find . -type d -name ProjectSettings -print0 2>/dev/null)
        fi
        [ "$TOTAL" -gt 0 ] || TOTAL=0
        echo "CMCR-SIZE $TOTAL"
        """#, asRoot: asRoot)
    }

    /// Empties a folder inside a user account, /tmp or an external volume. The path is resolved first
    /// (`/Volumes/Macintosh HD` is a link to `/`), and Library, hidden folders (e.g. `.ssh`) and the
    /// administrator's home are refused. `dryRun` only lists what would be removed.
    ///
    /// Runs as root on a folder the student owns (lesson end), so a link the student planted anywhere on the way
    /// (e.g. `~/Public/cmcr` → another account's Documents) is refused, and the deletion runs inside the folder
    /// it checked (`cmcr_pin_dir`), never by path.
    public static func cleanFolder(_ path: String, dryRun: Bool = false) -> RemoteScript {
        RemoteScript(#"""
        DIR=\#(shQuote(path)); DRY=\#(dryRun ? 1 : 0)
        cmcr_require_console "$DIR"
        DIR="${DIR//\{console\}/$CONSOLE_USER}"
        while [ "${DIR%/}" != "$DIR" ]; do DIR="${DIR%/}"; done
        case "$DIR/" in */../*|*/./*|*//*) echo "Odmowa: ścieżka nie może zawierać . , .. ani //" >&2; exit 2 ;; esac
        # „~/…” is how the folder picker writes the administrator's home: protected, whatever follows.
        case "$DIR" in "~"|"~/"*) echo "Odmowa: ~ to folder domowy administratora ($HOME) – jest chroniony (podano: $DIR)." >&2; exit 2 ;; esac
        case "$DIR" in /?*) ;; *) echo "Odmowa: podaj pełną ścieżkę (podano: $DIR)" >&2; exit 2 ;; esac
        # Early check on the given path; the resolved path is checked again below.
        shopt -s nocasematch
        case "$DIR" in
          /Users/?*/?*|/tmp/?*|/private/tmp/?*|/Volumes/?*/?*) ;;
          *) echo "Odmowa: czyszczenie dozwolone tylko w podfolderach /Users/<konto>/…, /tmp lub /Volumes/<dysk>/… (podano: $DIR)" >&2; exit 2 ;;
        esac
        shopt -u nocasematch
        [ -d "$DIR" ] || { echo "Brak folderu: $DIR"; exit 0; }
        cmcr_pin_dir "$DIR"; X=$?
        case $X in
          0) ;;
          2) exit 2 ;;
          *) echo "Odmowa: nie można otworzyć $DIR" >&2; exit 2 ;;
        esac
        REAL="$CMCR_PINNED"
        [ -n "$REAL" ] || { echo "Odmowa: nie można otworzyć $DIR" >&2; exit 2; }
        # cmcr_realdir already returns the on-disk case; nocasematch also covers case-insensitive volumes.
        shopt -s nocasematch
        case "$REAL" in
          /Users/?*/?*|/private/tmp/?*|/Volumes/?*/?*) ;;
          *) echo "Odmowa: czyszczenie dozwolone tylko w podfolderach /Users/<konto>/…, /tmp lub /Volumes/<dysk>/… (podano: $DIR → $REAL)" >&2; exit 2 ;;
        esac
        AH="$(dscl . -read "/Users/$CMCR_ADMIN_USER" NFSHomeDirectory 2>/dev/null | awk 'NR == 1 {print $2}')"
        [ -n "$AH" ] && [ -d "$AH" ] && AH="$(cmcr_realdir "$AH")"
        case "$REAL/" in
          "${AH:-/nonexistent}"/*) echo "Odmowa: folder domowy administratora ($REAL) jest chroniony." >&2; exit 2 ;;
        esac
        case "$REAL" in
          /Users/*)
            REL="${REAL#/Users/}"; ACCT="${REL%%/*}"; SUB="${REL#*/}"
            case "$ACCT" in
              "$CMCR_ADMIN_USER") echo "Odmowa: folder domowy administratora ($REAL) jest chroniony." >&2; exit 2 ;;
            esac
            case "$SUB" in
              Library|Library/*|.*) echo "Odmowa: $REAL to folder systemowy konta (Library lub ukryty)." >&2; exit 2 ;;
            esac ;;
        esac
        shopt -u nocasematch
        # From here on only paths relative to the checked folder (the current directory).
        if [ $DRY = 1 ]; then
          echo "Do usunięcia z $REAL:"
          find . -mindepth 1 -maxdepth 1 -print | while IFS= read -r f; do printf '%s/%s\n' "$REAL" "${f#./}"; done
          exit 0
        fi
        if find . -mindepth 1 -maxdepth 1 -exec rm -rf {} +; then
          echo "Wyczyszczono $REAL"
        else
          echo "⚠︎ Nie wszystko udało się usunąć. Foldery Biurko/Dokumenty wymagają opcji „Daj użytkownikom zdalnym pełny dostęp do dysku” (Ustawienia systemowe › Ogólne › Udostępnianie › ⓘ przy „Zdalne logowanie”)." >&2
          RC=1
        fi
        ls -la .
        exit ${RC:-0}
        """#, asRoot: true)
    }

    /// `ls -la` of a folder; `{console}` is the logged-in user and a leading `~` the administrator's home (the
    /// folder picker writes folders there as „~/…”), as in `pullArchive`.
    public static func listFolder(_ path: String, asRoot: Bool) -> RemoteScript {
        RemoteScript(#"""
        DIR=\#(shQuote(path))
        cmcr_require_console "$DIR"
        DIR="${DIR//\{console\}/$CONSOLE_USER}"; DIR="${DIR/#\~/$HOME}"
        ls -la "$DIR"
        """#, asRoot: asRoot)
    }

    /// README "Prepare files moving" on the remote side: shared folder writable by everyone. A missing home
    /// folder of the account is not created (macOS builds it from the template at the first login). A folder
    /// the student swapped for a link is refused (root would chown and open up the link's target).
    public static func prepareSharedFolder(_ path: String, owner: String) -> RemoteScript {
        RemoteScript(#"""
        DIR=\#(shQuote(path)); OWNER=\#(shQuote(owner))
        U="${OWNER%%:*}"
        while [ "${DIR%/}" != "$DIR" ]; do DIR="${DIR%/}"; done
        case "$DIR" in /?*) ;; *) echo "✘ Podaj pełną ścieżkę folderu (podano: $DIR)" >&2; exit 2 ;; esac
        case "$DIR/" in */../*|*/./*|*//*) echo "✘ Niepoprawna ścieżka: $DIR" >&2; exit 2 ;; esac
        id "$U" >/dev/null 2>&1 || { echo "✘ Konto $U nie istnieje na tym iMacu." >&2; exit 2; }
        H="$(dscl . -read "/Users/$U" NFSHomeDirectory 2>/dev/null | awk 'NR == 1 {print $2}')"
        CDIR="$(cmcr_canonpath "$DIR")" || { echo "✘ Niepoprawna ścieżka: $DIR" >&2; exit 2; }
        if [ -n "$H" ] && [ ! -d "$H" ]; then
          shopt -s nocasematch
          case "$CDIR/" in
            "$H"/*) echo "✘ Konto $U nie ma jeszcze katalogu domowego ($H). Zaloguj się raz na to konto przy komputerze (albo wykonaj: sudo createhomedir -c -u $U) i powtórz." >&2; exit 2 ;;
          esac
          shopt -u nocasematch
        fi
        P="$DIR"; while [ ! -e "$P" ] && [ ! -L "$P" ]; do P="$(dirname "$P")"; done
        if [ "$P" != "$DIR" ]; then
          case "$(cmcr_realdir "$P")" in
            ""|/|/Users|/Volumes|/private|/private/var|/System|/System/Volumes|/System/Volumes/Data)
              echo "✘ Folder $(dirname "$DIR") nie istnieje – nie tworzę go." >&2; exit 2 ;;
          esac
        fi
        # chown/chmod 777 as root: never through a link the student planted, and on the folder itself (.).
        # Missing folders are created one at a time from inside their parent (cmcr_pin_create).
        cmcr_pin_create "$DIR"; X=$?
        case $X in
          0) ;;
          2) exit 2 ;;
          *) echo "✘ Nie można utworzyć ani otworzyć $DIR" >&2; exit 2 ;;
        esac
        chown "$OWNER" . && chmod 777 . && ls -ld "$CMCR_PINNED"
        """#, asRoot: true)
    }

    // MARK: - Session & power

    public static func message(title: String, text: String, asDialog: Bool) -> RemoteScript {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        // `activate` (osascript itself – no Apple Event to another app, so no Automation prompt) brings the
        // dialog to the front instead of behind a full-screen app.
        let apple = asDialog
            ? "activate\ndisplay dialog \"\(esc(text))\" with title \"\(esc(title))\" buttons {\"OK\"} default button \"OK\" with icon note giving up after 900"
            : "display notification \"\(esc(text))\" with title \"\(esc(title))\""
        let b64 = Data(apple.utf8).base64EncodedString()
        return RemoteScript(#"""
        if [ -z "$CONSOLE_USER" ]; then echo "Brak zalogowanego użytkownika." >&2; exit \#(ScriptCode.noConsoleUser); fi
        # The AppleScript travels on stdin; osascript is detached so the dialog does not block the job.
        echo \#(b64) | base64 -D | as_console_user /bin/sh -c 'S="$(cat)"; /usr/bin/osascript -e "$S" </dev/null >/dev/null 2>&1 &' \
          && echo "Wiadomość wysłana do $CONSOLE_USER."
        """#)
    }

    /// `force` ends the session at once (`launchctl bootout`, unsaved work is lost). Otherwise loginwindow is
    /// asked to log out (like Apple menu › Log Out without the confirmation): apps may ask to save and can cancel;
    /// the script waits up to `wait` seconds for the session to end.
    public static func logoutUser(force: Bool = true, wait: Int = 30) -> RemoteScript {
        if force {
            // Every GUI session, also the ones in the background after "Switch User" (the next class would otherwise
            // pick the student account at the login window and land in the previous student's session). The
            // administrator's own background session (the account the app uses) is left alone.
            return RemoteScript(#"""
            SESS="$(cmcr_gui_sessions)"
            [ -n "$SESS" ] || { echo "CMCR:NOUSER"; echo "Nikt nie jest zalogowany."; exit 0; }
            RC=0; DONE=0
            while read -r uid user; do
              [ -n "$uid" ] || continue
              where=""
              if [ "$user" != "$CONSOLE_USER" ]; then
                where=" (sesja w tle)"
                if [ "$user" = "$CMCR_ADMIN_USER" ]; then echo "Pominięto sesję w tle konta administratora $user."; continue; fi
              fi
              if launchctl bootout "gui/$uid"; then echo "Wylogowano $user$where."; DONE=1
              else echo "✘ Nie udało się wylogować $user$where." >&2; RC=1; fi
            done <<EOF
            $SESS
            EOF
            if [ $DONE = 0 ] && [ $RC = 0 ]; then echo "CMCR:NOUSER"; echo "Nikt poza administratorem nie był zalogowany."; fi
            exit $RC
            """#, asRoot: true)
        }
        // Sessions in the background other than the administrator's own, which is not the students' and which
        // „Wyloguj natychmiast” leaves alone as well (AUDIT REV-07).
        return RemoteScript(#"""
        BG="$(cmcr_gui_sessions | awk -v c="$CONSOLE_USER" -v a="$CMCR_ADMIN_USER" 'NF && $2 != c && $2 != a {print $2}' | paste -sd, -)"
        if [ -z "$CONSOLE_USER" ]; then
          if [ -n "$BG" ]; then
            echo "✘ Na ekranie jest okno logowania, a w tle działa sesja: $BG. Prośba o wylogowanie działa tylko dla osoby przy ekranie – użyj „Wyloguj natychmiast”." >&2
            exit 1
          fi
          echo "CMCR:NOUSER"; echo "Nikt nie jest zalogowany."; exit 0
        fi
        WHO="$CONSOLE_USER"; WHO_UID="$CONSOLE_UID"; WAIT=\#(max(1, wait))
        # Runs in the background: if macOS showed an Automation prompt, the send would wait for it.
        as_console_user /usr/bin/osascript -e 'try' -e 'ignoring application responses' \
          -e 'tell application "loginwindow" to «event aevtrlgo»' -e 'end ignoring' \
          -e 'on error m number n' -e 'log "CMCR_AE_ERR " & n & " " & m' -e 'end try' \
          </dev/null >/dev/null 2>"$CMCR_TMP/logout.err" &
        P=$!
        echo "→ Poproszono o wylogowanie $WHO (aplikacje mogą zapytać o zapisanie zmian)."
        i=0
        while [ $i -lt $((WAIT * 2)) ]; do
          sleep 0.5; i=$((i + 1))
          # Logged out once the session itself is gone (its loginwindow): "Switch User" also changes the console.
          if ! cmcr_gui_sessions | awk -v u="$WHO_UID" '$1 == u {f=1} END {exit !f}'; then
            echo "✔ Wylogowano $WHO."
            if [ -n "$BG" ]; then
              echo "⚠︎ W tle działa jeszcze sesja: $BG – użyj „Wyloguj natychmiast”." >&2; exit 1
            fi
            exit 0
          fi
          AE="$(sed -n 's/^.*CMCR_AE_ERR //p' "$CMCR_TMP/logout.err" 2>/dev/null | head -1)"
          if [ -n "$AE" ]; then
            case "$AE" in
              -1743*) echo "✘ macOS nie pozwolił poprosić o wylogowanie (Automatyzacja, kod -1743) – użyj „Wyloguj natychmiast”." >&2 ;;
              *) echo "✘ Prośba o wylogowanie nie powiodła się (kod $AE) – użyj „Wyloguj natychmiast”." >&2 ;;
            esac
            exit 1
          fi
          if grep -qiE 'password|Sorry, try again|Brak hasła' "$CMCR_TMP/logout.err" 2>/dev/null; then
            cat "$CMCR_TMP/logout.err" >&2; exit 1
          fi
        done
        kill $P 2>/dev/null
        echo "⚠︎ $WHO jest nadal zalogowany (np. aplikacja czeka na zapisanie dokumentu) – użyj „Wyloguj natychmiast”." >&2
        exit 1
        """#)
    }

    /// Shell function `cmcr_arm_authrestart [kiedy]` for root scripts that restart a Mac (now, later or after
    /// updates). A FileVault Mac restarted with `shutdown` or `softwareupdate --restart` stops at the unlock
    /// screen – unreachable over SSH until someone types a password – so when the stored password belongs to a
    /// FileVault-enabled admin, `fdesetup authrestart -delayminutes -1` arms a one-time unlock that the NEXT
    /// restart uses, however it is started. It must run while the script still has the password (before any
    /// detaching), so a refusal (e.g. a FileVault password that differs from the login password) is reported
    /// to the teacher instead of disappearing. fdesetup has no way to disarm it: callers arm only when a
    /// restart really follows. Returns 0 when armed or FileVault is off, 1 when the Mac will stop at the
    /// unlock screen.
    static let fileVaultArmFunction = #"""
    cmcr_arm_authrestart() {
      local when="${1:-przy tym restarcie}"
      [ "$(fdesetup isactive 2>/dev/null)" = "true" ] || return 0
      if [ -n "$CMCR_PW" ] && [ "$(fdesetup supportsauthrestart 2>/dev/null)" = "true" ] \
        && fdesetup list 2>/dev/null | grep -q "^$CMCR_ADMIN_USER,"; then
        cmcr_xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
        if printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Username</key><string>%s</string><key>Password</key><string>%s</string></dict></plist>\n' \
             "$(cmcr_xml "$CMCR_ADMIN_USER")" "$(cmcr_xml "$CMCR_PW")" \
             | fdesetup authrestart -delayminutes -1 -inputplist >"$CMCR_TMP/fde.out" 2>&1; then
          echo "FileVault: dysk zostanie jednorazowo odblokowany $when (fdesetup authrestart)."
          return 0
        fi
        echo "✘ fdesetup authrestart odmówił: $(grep -v '^ *$' "$CMCR_TMP/fde.out" | head -2 | tr '\n' ' ')" >&2
      fi
      echo "⚠︎ FileVault jest włączony: po restarcie iMac zatrzyma się na ekranie odblokowania – ktoś musi wpisać hasło przy komputerze (do tego czasu SSH i Wake-on-LAN nie działają)." >&2
      if [ -z "$CMCR_PW" ]; then
        echo "  Zapisz hasło administratora w Konfiguracji, aby restartować z odblokowaniem (fdesetup authrestart)." >&2
      elif ! fdesetup list 2>/dev/null | grep -q "^$CMCR_ADMIN_USER,"; then
        echo "  Konto $CMCR_ADMIN_USER nie może odblokować FileVault (brak na liście fdesetup list)." >&2
      elif [ "$(fdesetup supportsauthrestart 2>/dev/null)" != "true" ]; then
        echo "  Ten iMac nie obsługuje restartu z odblokowaniem (fdesetup supportsauthrestart)." >&2
      fi
      return 1
    }
    """#

    /// Power actions run detached (the SSH session ends first). A restart first arms the FileVault unlock
    /// (`cmcr_arm_authrestart`, see `fileVaultArmFunction`). A restart or shutdown is refused while a long installation is
    /// going on (`installGuard`), unless the teacher chose `evenDuringInstall`.
    public static func power(_ action: PowerAction, evenDuringInstall: Bool = false) -> RemoteScript {
        let installGuard = evenDuringInstall ? "" : installGuard(action)
        switch action {
        case .restart:
            return RemoteScript(#"""
            \#(installGuard)
            \#(fileVaultArmFunction)
            cmcr_arm_authrestart "przy tym restarcie"
            echo 'Ponowne uruchamianie za 2 s…'
            ( trap '' HUP; sleep 2; shutdown -r now ) </dev/null >/dev/null 2>&1 &
            """#, asRoot: true)
        case .shutdown:
            return RemoteScript(#"""
            \#(installGuard)
            if [ "$(fdesetup isactive 2>/dev/null)" = "true" ]; then
              echo "⚠︎ FileVault jest włączony: po włączeniu iMac poczeka na odblokowanie hasłem przy komputerze." >&2
            fi
            echo 'Wyłączanie za 2 s…'
            ( trap '' HUP; sleep 2; shutdown -h now ) </dev/null >/dev/null 2>&1 &
            """#, asRoot: true)
        case .sleep:
            return RemoteScript(#"""
            echo 'Usypianie…'
            ( trap '' HUP; sleep 1; pmset sleepnow ) </dev/null >/dev/null 2>&1 &
            """#, asRoot: true)
        case .displaySleep:
            return RemoteScript("pmset displaysleepnow && echo 'Ekran uśpiony.'")
        }
    }

    // MARK: - Remote setup

    /// Turning the service on from the command line usually gives observe-only VNC; full control has to be
    /// enabled once at the Mac (or by MDM), so the message says so instead of promising remote control.
    /// Before the service starts, access is limited to administrators (the access list with the nested admin
    /// group, as `--enable-vnc` of the setup script does): without the list every local account – also the
    /// students' shared one – could log in to Screen Sharing.
    public static func enableScreenSharing() -> RemoteScript {
        RemoteScript(#"""
        G=com.apple.access_screensharing
        if dscl . -read "/Groups/$G" RecordName >/dev/null 2>&1; then :
        elif dscl . -read "/Groups/$G-disabled" RecordName >/dev/null 2>&1; then
          dscl . -change "/Groups/$G-disabled" RecordName "$G-disabled" "$G" \
            || { echo "✘ Nie udało się przywrócić listy dostępu Udostępniania ekranu – usługi nie włączono." >&2; exit 1; }
        elif [ -z "$(dscl . -search /Groups PrimaryGroupID 398 2>/dev/null)" ]; then
          dseditgroup -o create -r "Screen Sharing ACL" -i 398 "$G" \
            || { echo "✘ Nie udało się utworzyć listy dostępu Udostępniania ekranu – usługi nie włączono." >&2; exit 1; }
        else
          dseditgroup -o create -r "Screen Sharing ACL" "$G" \
            || { echo "✘ Nie udało się utworzyć listy dostępu Udostępniania ekranu – usługi nie włączono." >&2; exit 1; }
        fi
        ADMIN_GUID="$(dsmemberutil getuuid -G admin 2>/dev/null)"
        if ! dscl . -read "/Groups/$G" NestedGroups 2>/dev/null | grep -q "${ADMIN_GUID:-ABCDEFAB-CDEF-ABCD-EFAB-CDEF00000050}"; then
          dseditgroup -o edit -a admin -t group "$G" \
            || { echo "✘ Nie udało się dodać grupy Administratorzy do listy dostępu – usługi nie włączono." >&2; exit 1; }
        fi
        # Accounts on the list itself (an earlier „Tylko ci użytkownicy”, a restored …-disabled list) keep their
        # access: they are named, as the setup script does, instead of promising administrators only (AUDIT REV-06).
        OTHERS=""
        for m in $(dscl . -read "/Groups/$G" GroupMembership 2>/dev/null | sed 's/^GroupMembership://'); do
          is_admin_user "$m" || OTHERS="$OTHERS $m"
        done
        if [ -z "$OTHERS" ]; then
          echo "Dostęp do Udostępniania ekranu: tylko administratorzy."
        else
          echo "⚠︎ Dostęp do Udostępniania ekranu mają nie tylko administratorzy – na liście dostępu są też konta bez uprawnień administratora:$OTHERS. Usuń je, jeśli nie powinny się łączyć: Ustawienia systemowe › Ogólne › Udostępnianie › ⓘ przy „Udostępnianie ekranu”." >&2
        fi
        launchctl enable system/com.apple.screensharing 2>/dev/null
        launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.screensharing.plist 2>/dev/null
        if launchctl print system/com.apple.screensharing >/dev/null 2>&1; then
          echo "Usługa Udostępniania ekranu działa."
          echo "Uwaga: włączona zdalnie zwykle pozwala tylko na podgląd. Pełne sterowanie włącz raz przy komputerze: Ustawienia systemowe › Ogólne › Udostępnianie › Udostępnianie ekranu."
        else
          echo "Nie udało się włączyć usługi – włącz ją ręcznie: Ustawienia systemowe › Ogólne › Udostępnianie › Udostępnianie ekranu." >&2; exit 1
        fi
        """#, asRoot: true)
    }

    public static func enableWakeOnLAN() -> RemoteScript {
        RemoteScript("pmset -a womp 1 && pmset -g | grep -i womp", asRoot: true)
    }
}

public enum PowerAction: String, CaseIterable, Sendable {
    case restart, shutdown, sleep, displaySleep

    public var label: String {
        switch self {
        case .restart: return "Uruchom ponownie"
        case .shutdown: return "Wyłącz"
        case .sleep: return "Uśpij komputer"
        case .displaySleep: return "Uśpij ekran"
        }
    }
}
