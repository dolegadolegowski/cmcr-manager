import Foundation

/// Remote scripts of the app updates through Homebrew casks (`CaskApp`, Aktualizacje › Aktualizacje aplikacji,
/// `cmcrctl cask-update`). They run as the admin, like `Scripts.brew` (Homebrew refuses root); root is used only to
/// close the app in a student's session (`asroot`), and only with `CaskRunningPolicy.quit(users:)`.
///
/// The update of one Mac (`caskUpgrade`), one line per step:
/// 1. another Homebrew command running → exit `ScriptCode.brewBusy`; an update of the same app started by CMCR earlier
///    (the connection dropped, it kept running) → its log is followed to the end and its result returned;
/// 2. `brew update` (metadata only), at most `updateSeconds`;
/// 3. versions from `brew info --json=v2`: up to date → done; installed without Homebrew → only with `adoptManual`
///    (`brew install --cask --force`);
/// 4. free space; 5. the app open in a session (skip, or quit: „Zakończ”, SIGTERM after 30 s, never SIGKILL – only for
///    the accounts the confirmation named; anybody else → skip) – checked before the download and again after it, right
///    before the install, where the app is closed;
/// 6. `brew fetch --cask TOKEN` (the download only), step 5 again, then `brew upgrade --cask TOKEN` from Homebrew's
///    cache, in the background, with a curlrc that aborts a download slower than 10 kB/s for 2 min;
/// 7. a progress line every `heartbeatSeconds` (bytes, %, MB/s, time left – from the growing `*.incomplete` file in
///    Homebrew's cache), a stall watchdog and an overall limit that never stops brew in the middle of installing;
/// 8. the installed version, the bundle's signature, then the quarantine flag removed only after `spctl --assess`
///    passes (as CMCR's own installer does), and `brew cleanup TOKEN`.
///
/// `$CMCR_CASK_STATE_DIR` exists for the tests (the default is the admin's ~/Library/Logs/CMCR/cask).
public extension Scripts {

    /// Variables and helpers shared by `caskStatus` and `caskUpgrade`.
    static let caskLibrary = #"""
    CMCR_APPS="${CMCR_APPS_DIR:-/Applications}"
    CASK_DIR="${CMCR_CASK_STATE_DIR:-$HOME/Library/Logs/CMCR/cask}"
    CASK_LOG=""
    # One line for the job and, while this Mac runs the update, for its log (a later session follows that log).
    cask_say() { printf '%s\n' "$*"; [ -z "$CASK_LOG" ] || printf '%s\n' "$*" >> "$CASK_LOG"; }
    cask_err() { printf '%s\n' "$*" >&2; [ -z "$CASK_LOG" ] || printf '%s\n' "$*" >> "$CASK_LOG"; }
    # cask_size BYTES → „412 MB”, „1,4 GB”.
    cask_size() {
      awk -v b="${1:-0}" 'BEGIN { if (b >= 1e9) s = sprintf("%.1f GB", b / 1e9); else s = sprintf("%d MB", int(b / 1e6 + 0.5)); sub(/\./, ",", s); print s }'
    }
    # cask_dur SECONDS → „45 s”, „3 min 10 s”, „1 h 5 min”.
    cask_dur() {
      local s="${1:-0}"
      if [ "$s" -ge 3600 ]; then echo "$((s / 3600)) h $(((s % 3600) / 60)) min"
      elif [ "$s" -ge 60 ]; then echo "$((s / 60)) min $((s % 60)) s"
      else echo "$s s"; fi
    }
    # cask_progress DONE TOTAL BYTES_PER_SECOND → „412 MB z 1,4 GB (29%), 6,8 MB/s, zostało ok. 2 min” (TOTAL 0: unknown).
    cask_progress() {
      awk -v d="${1:-0}" -v t="${2:-0}" -v v="${3:-0}" '
        function sz(b,  s) { if (b >= 1e9) s = sprintf("%.1f GB", b / 1e9); else s = sprintf("%d MB", int(b / 1e6 + 0.5)); sub(/\./, ",", s); return s }
        BEGIN {
          line = sz(d)
          if (t > 0) { p = int(d * 100 / t); if (p > 100) p = 100; line = line " z " sz(t) " (" p "%)" }
          sp = sprintf("%.1f MB/s", v / 1e6); sub(/\./, ",", sp); line = line ", " sp
          if (t > 0 && v > 0 && d < t) {
            r = (t - d) / v
            line = line ", zostało " (r < 60 ? "mniej niż minuta" : "ok. " int(r / 60 + 0.5) " min")
          }
          print line
        }'
    }
    # cask_tree PID – the process and all its descendants, children first.
    cask_tree() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do cask_tree "$c"; done; echo "$1"; }
    # cask_kill_tree PID [SECONDS] – stops Homebrew and its curl (never an app of a student): SIGTERM, SIGKILL after
    # SECONDS (default 10).
    cask_kill_tree() {
      local pids p i alive
      pids="$(cask_tree "$1")"
      kill -TERM $pids 2>/dev/null
      for i in $(seq 1 "${2:-10}"); do
        alive=""
        for p in $pids; do ps -p "$p" >/dev/null 2>&1 && alive="$alive $p"; done
        [ -z "$alive" ] && return 0
        sleep 1
      done
      kill -KILL $alive 2>/dev/null
      return 0
    }
    # cask_since PID → „10:42”, when the process started.
    cask_since() {
      local e s
      e="$(ps -p "$1" -o etime= 2>/dev/null | tr -d ' ')"
      [ -n "$e" ] || return 1
      s="$(printf '%s\n' "$e" | awk -F'[-:]' '{ n = NF; s = $n + 60 * $(n - 1); if (n >= 3) s += 3600 * $(n - 2); if (n >= 4) s += 86400 * $(n - 3); print s }')"
      date -r "$(( $(date +%s) - s ))" +%H:%M
    }
    # The run's pid file, log and result live in the admin's own private folder; a link or a folder of another account
    # is refused (it could redirect what the update writes).
    cask_state_dir() {
      local p; p="$(dirname "$CASK_DIR")"
      mkdir -p "$p" 2>/dev/null
      if [ -L "$p" ] || [ ! -O "$p" ] || [ -L "$CASK_DIR" ] || { [ -e "$CASK_DIR" ] && { [ ! -d "$CASK_DIR" ] || [ ! -O "$CASK_DIR" ]; }; }; then
        cask_err "✘ $CASK_DIR nie jest zwykłym folderem konta $(id -un) – usuń go i spróbuj ponownie."; return 1
      fi
      mkdir -p "$CASK_DIR" 2>/dev/null && chmod 700 "$CASK_DIR" 2>/dev/null
      if [ ! -d "$CASK_DIR" ] || [ -L "$CASK_DIR" ]; then cask_err "✘ Nie udało się utworzyć folderu $CASK_DIR."; return 1; fi
    }
    # cask_runner TOKEN – pid of the update of that app started by CMCR earlier and still running (its job shell).
    cask_runner() {
      local p c
      p="$(cat "$CASK_DIR/$1.pid" 2>/dev/null)"
      case "$p" in ''|*[!0-9]*) return 1 ;; esac
      [ "$p" != "${CASK_SELF:-}" ] || return 1
      c="$(ps -p "$p" -o command= 2>/dev/null)"
      case "$c" in *CMCR:SESSION-STARTED*) printf '%s\n' "$p" ;; *) return 1 ;; esac
    }
    # cask_brew_busy – pid of a Homebrew command that changes something, running now (any account: one Homebrew
    # prefix, one lock).
    cask_brew_busy() {
      local p
      p="$(pgrep -f 'Library/Homebrew/brew\.(rb|sh) +(upgrade|install|reinstall|uninstall|update|cleanup|fetch|autoremove|tap|untap)( |$)' 2>/dev/null | head -n 1)"
      [ -n "$p" ] && printf '%s\n' "$p"
    }
    # cask_app_procs – „pid uid user” of every process run from the app's bundle by a person (uid ≥ 501): the IDE and
    # the Gradle/Kotlin daemons on its bundled Java, in the session at the screen and in background sessions.
    cask_app_procs() {
      cmcr_ps -axww -o pid=,uid=,user=,comm= 2>/dev/null | awk -v p="$APP/" '
        $2 >= 501 { c = $0; sub(/^ *[0-9]+ +[0-9]+ +[^ ]+ +/, "", c); if (index(c, p) == 1) print $1, $2, $3 }'
    }
    # cask_app_users – „jan, ola” (account names that are not letters, digits and ._- are shown as „?”).
    cask_app_users() {
      cask_app_procs | awk '{ u = $3; if (u !~ /^[A-Za-z0-9._-]+$/) u = "?"; if (!(u in s)) { s[u] = 1; l = l (l == "" ? "" : ", ") u } } END { print l }'
    }
    # cask_unconfirmed – the accounts in $USERS (from cask_app_users) the confirmation of the close did not name
    # ($QUITUSERS, space-separated): „ola, ?” (an account shown as „?” is never confirmed).
    cask_unconfirmed() {
      printf '%s\n' "$USERS" | awk -v ok=" ${QUITUSERS:-} " '{
        n = split($0, a, /, */)
        for (i = 1; i <= n; i++) if (a[i] != "" && index(ok, " " a[i] " ") == 0) l = l (l == "" ? "" : ", ") a[i]
      } END { print l }'
    }
    # cask_confirmed_procs – the lines of cask_app_procs of the accounts named in $QUITUSERS.
    cask_confirmed_procs() { cask_app_procs | awk -v ok=" ${QUITUSERS:-} " 'index(ok, " " $3 " ") > 0'; }
    # cask_brew_update SECONDS – `brew update` (Homebrew's own metadata only) with a time limit. 0 ok, 13 too slow,
    # other: brew's error (its last lines in $CMCR_TMP/update.out).
    cask_brew_update() {
      local t=0 pid rc
      rm -f "$CMCR_TMP/update.rc"
      ( brew update --quiet </dev/null >"$CMCR_TMP/update.out" 2>&1; echo $? > "$CMCR_TMP/update.rc" ) &
      pid=$!
      while [ ! -s "$CMCR_TMP/update.rc" ]; do
        if [ $t -ge "$1" ]; then cask_kill_tree "$pid"; return 13; fi
        sleep 1; t=$((t + 1))
      done
      wait "$pid" 2>/dev/null
      rc="$(cat "$CMCR_TMP/update.rc")"
      return "${rc:-1}"
    }
    # cask_versions TOKEN – LATEST, INST, URL from `brew info --json=v2` (INST empty: not installed by Homebrew).
    cask_versions() {
      LATEST=""; INST=""; URL=""
      brew info --json=v2 --cask "$1" </dev/null >"$CMCR_TMP/info.json" 2>"$CMCR_TMP/info.err" || return 1
      LATEST="$(cmcr_plist "$CMCR_TMP/info.json" casks.0.version)"
      INST="$(cmcr_plist "$CMCR_TMP/info.json" casks.0.installed)"
      URL="$(cmcr_plist "$CMCR_TMP/info.json" casks.0.url)"
      [ -n "$LATEST" ]
    }
    cask_app_version() { cmcr_plist "$APP/Contents/Info.plist" CFBundleShortVersionString; }
    """#

    /// Read-only state of the apps for „Sprawdź wersję” and `cmcrctl cask-update check`: one `CMCR:CASK` record per app
    /// (`CaskStatus.parse`). Homebrew's metadata is refreshed first (`brew update`, bounded), unless a Homebrew command
    /// is running (then the versions Homebrew knew are shown) or `updateSeconds` is 0 (the quick check before a confirmation).
    static func caskStatus(_ apps: [CaskApp], updateSeconds: Int = 90) -> RemoteScript {
        let calls = apps.filter(\.isValid).map {
            "cask_status_one \(shQuote($0.token)) \(shQuote($0.appName))"
        }.joined(separator: "\n")
        return RemoteScript(caskLibrary + "\n" + #"""
        if ! command -v brew >/dev/null 2>&1; then
          echo "Homebrew nie jest zainstalowany (użyj „Zainstaluj Homebrew” w dziale Instalacja)." >&2; exit 2
        fi
        export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 NONINTERACTIVE=1 HOMEBREW_NO_COLOR=1 HOMEBREW_NO_EMOJI=1
        BUSY=""; NOTE=""
        B="$(cask_brew_busy)" && BUSY="od $(cask_since "$B")"
        if [ -z "$BUSY" ] && [ \#(max(0, updateSeconds)) -gt 0 ]; then
          cask_brew_update \#(max(0, updateSeconds)) || NOTE="nie udało się odświeżyć listy wersji (brew update)"
        fi
        cask_status_one() {
          local token="$1" src users busy="$BUSY" r note="$NOTE"
          APP="$CMCR_APPS/$2"
          r="$(cask_runner "$token")" && busy="aktualizacja z CMCR od $(cask_since "$r")"
          cask_versions "$token" || note="brew info: $(head -n 1 "$CMCR_TMP/info.err" | tr '\t' ' ')"
          if [ -n "$INST" ]; then src=brew; elif [ -d "$APP" ]; then src=manual; else src=missing; fi
          users="$(cask_app_users | tr -d ' ')"
          printf 'CMCR:CASK\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$token" "$INST" "$LATEST" "$src" "$users" "$busy" \
            "$(cask_app_version | tr '\t\n' '  ')" "$note"
        }
        \#(calls)
        exit 0
        """#)
    }

    /// Updates one app on the Mac (see the type's documentation for the steps). Exit codes: 0 updated or up to date,
    /// 2 not installed / installed without Homebrew / Homebrew missing, `ScriptCode.caskAppRunning`,
    /// `ScriptCode.brewBusy`, `ScriptCode.downloadStalled`, `ScriptCode.caskTimedOut`, 1 anything else.
    static func caskUpgrade(_ app: CaskApp, running: CaskRunningPolicy = .skip, adoptManual: Bool = false,
                            limits: CaskUpgradeLimits = CaskUpgradeLimits()) -> RemoteScript {
        guard app.isValid else {
            return RemoteScript("echo \(shQuote("✘ Niepoprawny program Homebrew: \(app.token)")) >&2; exit 2")
        }
        return RemoteScript(caskLibrary + "\n" + #"""
        TOKEN=\#(shQuote(app.token)); APPNAME=\#(shQuote(app.appName)); BID=\#(shQuote(app.bundleID)); TITLE=\#(shQuote(app.title))
        QUIT=\#(running.quits ? 1 : 0); ADOPT=\#(adoptManual ? 1 : 0)
        QUITUSERS=\#(shQuote(running.confirmedUsers.joined(separator: " ")))
        STALL=\#(max(1, limits.stallSeconds)); MAXSEC=\#(max(1, limits.maxSeconds)); GRACE=\#(max(0, limits.installGraceSeconds))
        HB=\#(max(1, limits.heartbeatSeconds)); UPD=\#(max(1, limits.updateSeconds)); MINFREE=\#(max(0, limits.minFreeGB))
        QWAIT=\#(max(1, limits.quitWaitSeconds)); TWAIT=\#(max(1, limits.termWaitSeconds))
        APP="$CMCR_APPS/$APPNAME"
        trap 'exit 143' TERM INT
        if [ "$(id -u)" = 0 ]; then echo "✘ Homebrew nie działa jako root – aktualizacja musi działać na koncie administratora." >&2; exit 2; fi
        if ! command -v brew >/dev/null 2>&1; then
          echo "✘ Homebrew nie jest zainstalowany (użyj „Zainstaluj Homebrew” w dziale Instalacja)." >&2; exit 2
        fi
        export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 NONINTERACTIVE=1 \
          HOMEBREW_NO_COLOR=1 HOMEBREW_NO_EMOJI=1
        echo "→ $(brew --version 2>/dev/null | head -n 1)"
        cask_state_dir || exit 1
        CASK_SELF="$(exec /bin/sh -c 'echo $PPID')"

        # 1. Another run. An update of this app started from CMCR earlier is still going (the connection dropped and it
        # went on): its log is shown until it ends, and its result is this run's.
        if R="$(cask_runner "$TOKEN")"; then
          echo "… Na tym komputerze trwa już aktualizacja $TITLE (od $(cask_since "$R")) – pokazuję jej postęp."
          OFF=0
          while :; do
            SIZE="$(stat -f %z "$CASK_DIR/$TOKEN.log" 2>/dev/null || echo 0)"
            if [ "$SIZE" -gt "$OFF" ]; then tail -c +$((OFF + 1)) "$CASK_DIR/$TOKEN.log" | head -c $((SIZE - OFF)); OFF=$SIZE; fi
            ps -p "$R" >/dev/null 2>&1 || break
            sleep 1
          done
          SIZE="$(stat -f %z "$CASK_DIR/$TOKEN.log" 2>/dev/null || echo 0)"
          [ "$SIZE" -gt "$OFF" ] && tail -c +$((OFF + 1)) "$CASK_DIR/$TOKEN.log"
          RC="$(cat "$CASK_DIR/$TOKEN.rc" 2>/dev/null)"
          case "$RC" in
            ''|*[!0-9]*) echo "✘ Nie wiadomo, jak zakończyła się tamta aktualizacja – sprawdź wersję i spróbuj ponownie." >&2; exit 1 ;;
          esac
          exit "$RC"
        fi
        if B="$(cask_brew_busy)"; then
          echo "✘ Na komputerze działa inne polecenie Homebrew (od $(cask_since "$B")) – poczekaj, aż się skończy, albo przerwij je w Zadaniach, i spróbuj ponownie." >&2
          exit \#(ScriptCode.brewBusy)
        fi
        # This run from now on: its pid, its log (for a later session) and, at the end, its result.
        rm -f "$CASK_DIR/$TOKEN.rc"
        ( umask 077; : > "$CASK_DIR/$TOKEN.log" ) || exit 1
        echo "$CASK_SELF" > "$CASK_DIR/$TOKEN.pid"
        CASK_LOG="$CASK_DIR/$TOKEN.log"
        BREW_PID=""; BREW_KIND=""; PHASE=""
        # On every exit – also Zatrzymaj in Zadania, Ctrl-C in cmcrctl and the ssh safety net, which signal the job's
        # process group (brew has its own, step 7): brew is stopped only while it downloads. Once Homebrew installs, it
        # moves the old app out of /Applications before the new one is in; stopped there, no app would be left.
        cask_finish() {
          local rc=$? note=""
          if [ -n "$BREW_PID" ]; then
            if [ "$BREW_KIND" = fetch ] || [ "$PHASE" = download ]; then
              cask_kill_tree "$BREW_PID" 2
            else
              note="… Homebrew instaluje już $TITLE – nie przerywam go w trakcie kopiowania, dokończy sam. Sprawdź później wersję (Sprawdź wersję)."
            fi
          fi
          echo "$rc" > "$CASK_DIR/$TOKEN.rc"
          [ "$(cat "$CASK_DIR/$TOKEN.pid" 2>/dev/null)" = "$CASK_SELF" ] && rm -f "$CASK_DIR/$TOKEN.pid"
          # The log first: after a cancel nobody may read the job's output any more.
          [ -z "$note" ] || { printf '%s\n' "$note" >> "$CASK_LOG"; printf '%s\n' "$note" >&2; }
          return $rc
        }
        trap cask_finish EXIT

        # 2. Homebrew's metadata: without it a cask with its own updater may look up to date, or an old version installs.
        cask_say "→ Odświeżanie listy wersji Homebrew (brew update)"
        cask_brew_update "$UPD"; RC=$?
        if [ $RC = 13 ]; then
          cask_err "✘ brew update nie skończył się w $(cask_dur "$UPD") – sprawdź internet na komputerze i spróbuj ponownie."
          exit \#(ScriptCode.caskTimedOut)
        elif [ $RC != 0 ]; then
          cask_err "✘ brew update nie powiódł się (kod $RC): $(tail -n 3 "$CMCR_TMP/update.out" | tr '\n' ' ')"
          exit 1
        fi

        # 3. Versions.
        if ! cask_versions "$TOKEN"; then
          cask_err "✘ Homebrew nie podał wersji $TOKEN: $(head -n 3 "$CMCR_TMP/info.err" | tr '\n' ' ')"; exit 1
        fi
        APPV="$(cask_app_version)"
        MODE=upgrade
        if [ -n "$INST" ]; then
          if [ "$INST" = "$LATEST" ]; then cask_say "✔ $TITLE jest aktualne ($INST) – pominięto."; exit 0; fi
          cask_say "→ $TITLE: zainstalowana wersja $INST, dostępna $LATEST"
        elif [ -d "$APP" ]; then
          if [ $ADOPT != 1 ]; then
            cask_err "✘ $TITLE ${APPV:+$APPV }zainstalowano bez Homebrew – Homebrew go nie zaktualizuje. Użyj „Przejmij (zainstaluj przez Homebrew)” (cmcrctl: --adopt): obecna aplikacja zostanie zastąpiona wersją $LATEST z Homebrew."
            exit 2
          fi
          MODE=adopt
          cask_say "→ $TITLE ${APPV:+$APPV }zainstalowano bez Homebrew – przejmuję: instalacja wersji $LATEST przez Homebrew (brew install --cask --force)"
        else
          cask_err "✘ $TITLE nie jest zainstalowane – zainstaluj je w dziale Instalacja › Homebrew (pakiet $TOKEN)."
          exit 2
        fi

        # 4. Free space: the download, the new app and the old one during the swap.
        FREE="$(df -k "$CMCR_APPS" 2>/dev/null | awk 'NR == 2 {print $4}')"
        if [ -n "$FREE" ] && [ "$FREE" -lt $((MINFREE * 1000000)) ]; then
          cask_err "✘ Za mało miejsca na dysku: wolne $(cask_size $((FREE * 1024))), potrzeba ok. $MINFREE GB (pobranie, nowa i stara wersja aplikacji)."
          exit 1
        fi

        # 5. The app open in a student's session (the IDE, its Gradle daemons on the bundled Java). The check that counts
        # runs right before Homebrew replaces the app, after the download (step 6), which can take many minutes: a student
        # who opened the app meanwhile is not cut off. It runs before the download too, so a Mac that would be skipped does
        # not download for nothing (closing happens only in the check after the download). With the quit policy only the
        # accounts the confirmation named ($QUITUSERS) are closed; anybody else with the app open – e.g. a student of the
        # next lesson who logged in during the download – means the Mac is skipped and nothing is closed (przegląd LAB-22).
        # cask_open_check [NOTE] [early] – skip (exit) or quit.
        cask_open_check() {
          USERS="$(cask_app_users)"
          [ -n "$USERS" ] || return 0
          if [ $QUIT != 1 ]; then
            cask_say "↷ $TITLE jest otwarte u: $USERS – pominięto (uczeń mógłby stracić niezapisaną pracę)${1:+; $1}. Zamknij je albo użyj „Zamknij i aktualizuj…” (cmcrctl: --quit-running)."
            exit \#(ScriptCode.caskAppRunning)
          fi
          cask_open_unconfirmed "$1"
          [ "${2:-}" != early ] || return 0
          cask_say "→ Zamykanie $TITLE u: $USERS – polecenie „Zakończ”, po $(cask_dur "$QWAIT") SIGTERM"
          for U in $(cask_confirmed_procs | awk '{print $2 ":" $3}' | sort -u); do
            UN="${U#*:}"
            case "$UN" in ''|*[!A-Za-z0-9._-]*) continue ;; esac
            asroot launchctl asuser "${U%%:*}" sudo -H -u "$UN" -- /usr/bin/osascript -e 'on run argv' \
              -e 'try' -e 'ignoring application responses' -e 'tell application id (item 1 of argv) to quit' \
              -e 'end ignoring' -e 'end try' -e 'end run' "$BID" </dev/null >/dev/null 2>&1
          done
          i=0
          while [ $i -lt "$QWAIT" ] && [ -n "$(cask_confirmed_procs)" ]; do sleep 1; i=$((i + 1)); done
          PIDS="$(cask_confirmed_procs | awk '{print $1}')"
          if [ -n "$PIDS" ]; then
            cask_say "→ $TITLE nadal działa po $(cask_dur "$QWAIT") – wysyłam SIGTERM"
            asroot kill -TERM $PIDS 2>/dev/null
            i=0
            while [ $i -lt "$TWAIT" ] && [ -n "$(cask_confirmed_procs)" ]; do sleep 1; i=$((i + 1)); done
          fi
          USERS="$(cask_app_users)"
          if [ -n "$USERS" ]; then
            cask_open_unconfirmed "$1"
            cask_err "✘ $TITLE nie zamknęło się u: $USERS (np. czeka okno „Czy zakończyć?”) – pominięto, nic nie zmieniono."
            exit \#(ScriptCode.caskAppRunning)
          fi
          cask_say "✔ Zamknięto $TITLE."
        }
        # cask_open_unconfirmed [NOTE] – somebody the confirmation did not name has the app open: skip (exit), name them.
        cask_open_unconfirmed() {
          NEW="$(cask_unconfirmed)"
          [ -n "$NEW" ] || return 0
          cask_say "↷ $TITLE jest otwarte u: $USERS – pominięto: zamknięcia nie potwierdzono dla: $NEW (uczeń mógłby stracić niezapisaną pracę)${1:+; $1}. Aby zamknąć je i zaktualizować, potwierdź ponownie „Zamknij i aktualizuj…” (cmcrctl: --quit-running)."
          exit \#(ScriptCode.caskAppRunning)
        }
        cask_open_check "" early

        # 6. The update, in two runs of brew in the background (step 7). `brew fetch` only downloads – nothing in
        # /Applications changes, so stopping it is always safe; then step 5 on fresh data; then `brew upgrade` (adopt:
        # `brew install --cask --force`) installs from Homebrew's cache. A download slower than 10 kB/s for 2 minutes is
        # aborted by curl itself (and retried by Homebrew); brew's output is buffered and comes at the end.
        ( umask 077; printf 'speed-limit = 10240\nspeed-time = 120\nconnect-timeout = 30\n' > "$CMCR_TMP/curlrc" )
        export HOMEBREW_CURLRC="$CMCR_TMP/curlrc" HOMEBREW_CURL_RETRIES=5
        CACHE="$(brew --cache 2>/dev/null)"; DL="$CACHE/downloads"
        TOTAL=0
        if [ -n "$URL" ]; then
          TOTAL="$(curl -sIL --proto '=https,file' --max-time 15 "$URL" 2>/dev/null | tr -d '\r' \
            | awk 'tolower($1) == "content-length:" && $2 + 0 > 0 {n = $2} END {print n + 0}')"
        fi
        OFTOTAL=""
        [ "$TOTAL" -gt 0 ] && OFTOTAL=" z $(cask_size "$TOTAL")"
        START=$(date +%s); SIZE=0

        # 7. cask_brew KIND ARGS… – one run of brew with progress, the stall watchdog and the overall limit (counted from
        # START, for both runs). KIND fetch: only downloads; install: replaces the app and is never stopped in the middle
        # of installing (only while it downloads by itself, when the cache missed). brew runs in a process group of its
        # own (set -m), so stopping the job signals only this script and cask_finish decides about brew.
        cask_brew() {
          BREW_KIND=$1; shift
          rm -f "$CMCR_TMP/brew.rc"; : > "$CMCR_TMP/brew.start"
          if [ $BREW_KIND = fetch ]; then PHASE=prep; else PHASE=install; fi
          set -m
          if [ $BREW_KIND = fetch ]; then
            ( brew "$@" </dev/null >"$CMCR_TMP/brew.out" 2>&1; echo $? > "$CMCR_TMP/brew.rc" ) &
          else
            ( with_askpass brew "$@" </dev/null >"$CMCR_TMP/brew.out" 2>&1; echo $? > "$CMCR_TMP/brew.rc" ) &
          fi
          BREW_PID=$!
          set +m
          LAST_SIZE=-1; LAST_CHANGE=$(date +%s); LAST_HB=$LAST_CHANGE; HB_SIZE=0
          while [ ! -s "$CMCR_TMP/brew.rc" ]; do
            sleep 1
            NOW=$(date +%s); EL=$((NOW - START))
            F="$(find "$DL" -maxdepth 1 -name '*.incomplete' -newer "$CMCR_TMP/brew.start" 2>/dev/null | head -n 1)"
            if [ -n "$F" ]; then
              [ $PHASE = download ] || { PHASE=download; HB_SIZE="$(stat -f %z "$F" 2>/dev/null || echo 0)"; }
              SIZE="$(stat -f %z "$F" 2>/dev/null || echo "$SIZE")"
            elif [ $PHASE = download ]; then
              if [ $BREW_KIND = fetch ]; then PHASE=verify; else PHASE=install; fi
            fi
            [ -s "$CMCR_TMP/brew.rc" ] && break
            if [ $PHASE = download ]; then
              if [ "$SIZE" != "$LAST_SIZE" ]; then LAST_SIZE=$SIZE; LAST_CHANGE=$NOW
              elif [ $((NOW - LAST_CHANGE)) -ge "$STALL" ]; then
                cask_kill_tree "$BREW_PID"; BREW_PID=""
                cask_err "✘ Pobieranie stoi od $(cask_dur "$STALL") ($(cask_size "$SIZE")$OFTOTAL) – przerwano. Sprawdź internet na komputerze i spróbuj ponownie; pobrana część zostanie wykorzystana."
                exit \#(ScriptCode.downloadStalled)
              fi
            fi
            if [ $EL -ge $MAXSEC ]; then
              if [ $PHASE != install ]; then
                cask_kill_tree "$BREW_PID"; BREW_PID=""
                cask_err "✘ Aktualizacja trwa dłużej niż $(cask_dur "$MAXSEC") (pobrano $(cask_size "$SIZE")) – przerwano. Sprawdź internet na komputerze i spróbuj ponownie."
                exit \#(ScriptCode.caskTimedOut)
              elif [ $EL -ge $((MAXSEC + GRACE)) ]; then
                # Never stopped in the middle of moving the app: it may still finish by itself.
                BREW_PID=""
                cask_err "✘ Instalowanie $TITLE trwa już $(cask_dur "$EL") – nie przerywam go w trakcie kopiowania. Sprawdź później wersję (Sprawdź wersję) i „$APP” na komputerze."
                exit \#(ScriptCode.caskTimedOut)
              fi
            fi
            if [ $((NOW - LAST_HB)) -ge "$HB" ]; then
              case $PHASE in
                download) cask_say "… Pobieranie: $(cask_progress "$SIZE" "$TOTAL" $(( (SIZE - HB_SIZE) / (NOW - LAST_HB) ))) ($(cask_dur "$EL"))" ;;
                verify) cask_say "… Sprawdzanie pobranego pliku ($(cask_dur "$EL"))" ;;
                install) cask_say "… Instalowanie: montowanie obrazu i kopiowanie $APPNAME ($(cask_dur "$EL"))" ;;
                *) cask_say "… Trwa aktualizacja $TITLE ($(cask_dur "$EL"))" ;;
              esac
              LAST_HB=$NOW; HB_SIZE=$SIZE
            fi
          done
          wait "$BREW_PID" 2>/dev/null
          BREW_PID=""
          RC="$(cat "$CMCR_TMP/brew.rc")"
          [ -s "$CMCR_TMP/brew.out" ] && { cat "$CMCR_TMP/brew.out"; cat "$CMCR_TMP/brew.out" >> "$CASK_LOG"; }
          if [ "$RC" != 0 ]; then
            if grep -q 'has already locked' "$CMCR_TMP/brew.out"; then
              cask_err "✘ Na komputerze działa inne polecenie Homebrew – poczekaj, aż się skończy, i spróbuj ponownie."
              exit \#(ScriptCode.brewBusy)
            fi
            cask_err "✘ brew $1 zakończył się błędem (kod $RC) – szczegóły powyżej."
            exit 1
          fi
        }
        cask_say "→ brew fetch --cask $TOKEN${OFTOTAL:+ – do pobrania${OFTOTAL# z}}"
        cask_brew fetch fetch --cask "$TOKEN"
        cask_open_check "nowa wersja jest już pobrana – następna próba jej nie pobiera"
        if [ $MODE = adopt ]; then set -- install --cask --force "$TOKEN"; else set -- upgrade --cask "$TOKEN"; fi
        cask_say "→ brew $*"
        cask_brew install "$@"

        # 8. Check what is installed now.
        NEWV="$(brew list --cask --versions "$TOKEN" 2>/dev/null </dev/null | awk '{print $NF}' | tail -n 1)"
        if [ "$NEWV" != "$LATEST" ]; then
          cask_err "✘ Homebrew zakończył bez błędu, ale zainstalowana wersja to ${NEWV:-?} (oczekiwano $LATEST)."; exit 1
        fi
        if [ ! -f "$APP/Contents/Info.plist" ]; then cask_err "✘ Po aktualizacji nie ma $APP."; exit 1; fi
        if ! codesign --verify --strict "$APP" >/dev/null 2>&1; then
          cask_err "✘ Podpis $APPNAME po aktualizacji jest nieprawidłowy – aplikacja może się nie uruchomić. Spróbuj ponownie (cmcrctl: --adopt zainstaluje ją od nowa)."
          exit 1
        fi
        # Gatekeeper's verdict on a ~3 GB bundle takes minutes; only after it passed is the quarantine flag removed, so no
        # student waits for the same check at the first start.
        cask_say "→ Sprawdzanie podpisu i notaryzacji (Gatekeeper)"
        ( spctl --assess --type execute "$APP" >/dev/null 2>&1; echo $? > "$CMCR_TMP/spctl.rc" ) &
        SP=$!; T0=$(date +%s); LAST_HB=$T0
        while [ ! -s "$CMCR_TMP/spctl.rc" ]; do
          sleep 1; NOW=$(date +%s)
          if [ $((NOW - LAST_HB)) -ge "$HB" ]; then cask_say "… Sprawdzanie podpisu trwa ($(cask_dur $((NOW - T0))))"; LAST_HB=$NOW; fi
        done
        wait "$SP" 2>/dev/null
        if [ "$(cat "$CMCR_TMP/spctl.rc")" = 0 ]; then
          if xattr -dr com.apple.quarantine "$APP" 2>/dev/null; then cask_say "✔ Podpis potwierdzony – zdjęto flagę kwarantanny."
          else cask_say "⚠︎ Podpis potwierdzony, ale nie udało się zdjąć flagi kwarantanny – pierwsze uruchomienie może potrwać dłużej."; fi
        else
          cask_say "⚠︎ Gatekeeper nie potwierdził podpisu $APPNAME – flaga kwarantanny zostaje (macOS sprawdzi aplikację przy pierwszym uruchomieniu)."
        fi
        if brew cleanup "$TOKEN" </dev/null >"$CMCR_TMP/cleanup.out" 2>&1; then
          cask_say "✔ Usunięto pobrany obraz z pamięci podręcznej Homebrew (brew cleanup)."
        else
          cask_say "⚠︎ brew cleanup $TOKEN nie powiódł się: $(tail -n 1 "$CMCR_TMP/cleanup.out")"
        fi
        cask_say "✔ $TITLE $NEWV zainstalowane (było ${INST:-${APPV:-?}})."
        exit 0
        """#)
    }
}
