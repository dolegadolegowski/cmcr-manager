import Foundation

/// The runner of long installations on an iMac (`LongInstall`): Unity, Homebrew, an installer from an address. The way
/// it works comes from the macOS updates (Scripts+Updates.swift) and the cask updates (Scripts+CaskUpdates.swift).
///
/// - `startInstall` starts the work detached: a supervisor (`cmcr_run_supervise`) in a process group of its own, and the
///   work itself in another one. Its output goes only to a log; the session merely follows that log, so neither a lost
///   connection nor a killed session touches the work. While the same work is running, it is followed instead of
///   started again; a different one of the same kind → `ScriptCode.installBusy`.
/// - `followInstall` follows a run from a given byte of its log on, from a new session.
/// - `stopInstall` asks the supervisor to stop the work („Przerwij”), which it refuses while something is being
///   installed that would be left half done.
///
/// The state is private (0700): `~/Library/Logs/CMCR/install/<kind>` of the admin, or
/// `/Library/Application Support/CMCR/install/<kind>` when the work runs as root. It never holds the password: that
/// stays an unexported variable of the shells forked from the session (as in softwareupdate's runner), and Homebrew
/// gets it through `with_askpass`, inside the run's own private folder in /tmp.
///
/// The work tells its phase with `cmcr_phase PHASE [TOTAL_BYTES PATH…]` (PATHs: what grows meanwhile):
/// `download` – stopped when it stalls; `work` – silent steps such as checking a signature, only the overall limit
/// counts; `unpack` – no limit cuts it, „Przerwij” does; `install` – nothing cuts it.
///
/// `$CMCR_INSTALL_STATE_DIR` exists for the tests (real sudo resets the environment).
public extension Scripts {
    /// Sizes, times, progress as shown in Zadania and „is Homebrew busy”, shared with the cask updates (hence the names).
    static let progressLibrary = #"""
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
    # cask_since PID → „10:42”, when the process started.
    cask_since() {
      local e s
      e="$(ps -p "$1" -o etime= 2>/dev/null | tr -d ' ')"
      [ -n "$e" ] || return 1
      s="$(printf '%s\n' "$e" | awk -F'[-:]' '{ n = NF; s = $n + 60 * $(n - 1); if (n >= 3) s += 3600 * $(n - 2); if (n >= 4) s += 86400 * $(n - 3); print s }')"
      date -r "$(( $(date +%s) - s ))" +%H:%M
    }
    # cask_brew_busy – pid of a Homebrew command that changes something, running now (any account: one Homebrew
    # prefix, one lock).
    cask_brew_busy() {
      local p
      p="$(pgrep -f 'Library/Homebrew/brew\.(rb|sh) +(upgrade|install|reinstall|uninstall|update|cleanup|fetch|autoremove|tap|untap)( |$)' 2>/dev/null | head -n 1)"
      [ -n "$p" ] && printf '%s\n' "$p"
    }
    """#

    /// What names one run of the runner: the start of the system and the supervisor's process.
    private static let runIdentity = #"""
    # Which start of the system this is. Not kern.boottime: it moves whenever the clock is corrected.
    cmcr_run_boot() { sysctl -n kern.bootsessionuuid 2>/dev/null; }
    # When a process started: together with its pid it names one process, also after the pid was used again.
    cmcr_run_born() { LC_ALL=C ps -p "$1" -o lstart= 2>/dev/null | sed 's/ *$//'; }
    """#

    /// `cmcr_installing` for the root scripts that switch the Mac off: „Unity 6000.6.8f1 (od 10:42)” for every long
    /// installation that is really going on (its supervisor lives, in this start of the system), so that a state left by a
    /// broken run never keeps a Mac on. The admin's state lies in a folder the admin can change: it is entered without
    /// following anybody's link (`cmcr_walk`), must belong to the admin or to root, and is only read as text.
    static let installingLibrary = runIdentity + "\n" + #"""
    cmcr_installing() {
      local base kind home admin
      admin="$(id -u "$CMCR_ADMIN_USER" 2>/dev/null)"
      if [ -n "${CMCR_INSTALL_STATE_DIR:-}" ]; then set -- "$CMCR_INSTALL_STATE_DIR"
      else
        set -- "/Library/Application Support/CMCR/install"
        case "$CMCR_ADMIN_USER" in
          ''|*[!A-Za-z0-9._-]*) ;;
          *) eval "home=~$CMCR_ADMIN_USER"; set -- "$@" "$home/Library/Logs/CMCR/install" ;;
        esac
      fi
      for base in "$@"; do
        for kind in \#(LongInstall.Kind.allCases.map(\.rawValue).joined(separator: " ")); do
          (
            cmcr_walk "$base/$kind" >/dev/null 2>&1 || exit
            [ -f ./state ] && [ ! -L ./state ] || exit
            case "$(stat -f %u .) $(stat -f %u ./state)" in "0 0"|"$admin $admin") ;; *) exit ;; esac
            state="$(head -c 65536 ./state | tr -d '\000-\011\013-\037\177')"
            get() { printf '%s\n' "$state" | sed -n "s/^$1=//p" | head -n 1; }
            case "$(get phase)" in ''|done) exit ;; esac
            pid="$(get pid)"; born="$(get born)"; since="$(get started)"
            case "$pid" in ''|*[!0-9]*) exit ;; esac
            [ -n "$born" ] && [ "$(get boot)" = "$(cmcr_run_boot)" ] && [ "$(cmcr_run_born "$pid")" = "$born" ] || exit
            case "$since" in ''|*[!0-9]*) since="" ;; *) since="$(date -r "$since" +%H:%M 2>/dev/null)" ;; esac
            printf '%s\n' "$(get title)${since:+ (od $since)}"
          )
        done
      done
    }
    """#

    /// Refuses (`ScriptCode.installBusy`, nothing changed) to switch the Mac off or restart it in the middle of a long
    /// installation. Needs `installingLibrary`; empty for the actions that do not end processes.
    static func installGuard(_ action: PowerAction) -> String {
        let what: (refusal: String, wish: String, button: String)
        switch action {
        case .restart: what = ("nie uruchamiam komputera ponownie", "uruchomić ponownie", "Uruchom ponownie…")
        case .shutdown: what = ("nie wyłączam komputera", "wyłączyć", "Wyłącz…")
        case .sleep, .displaySleep: return ""
        }
        return #"""
        \#(installingLibrary)
        BUSY="$(cmcr_installing)"
        if [ -n "$BUSY" ]; then
          echo "\#(installRefusalMarker)${BUSY//$'\n'/, } – \#(what.refusal), bo przerwałoby ją to w połowie. Poczekaj, aż się skończy, i spróbuj ponownie." >&2
          echo "  Aby \#(what.wish) mimo to: Sesja i zasilanie › „\#(what.button)” › „Także tam, gdzie trwa instalacja” (w terminalu: --force)." >&2
          exit \#(ScriptCode.installBusy)
        fi
        """#
    }

    static let installRefusalMarker = "✘ Trwa instalacja: "

    /// Why a power action was refused, when `installGuard` refused it (for the step of a lesson).
    static func installRefusal(_ r: CommandResult) -> String? {
        guard r.exitCode == ScriptCode.installBusy else { return nil }
        return r.stderrText.split(whereSeparator: \.isNewline).first { $0.hasPrefix(installRefusalMarker) }
            .map { String($0.dropFirst(2)) }
    }

    /// Shell functions of the runner. They need `KIND` (LongInstall.Kind); starting a run also needs `RUN`, `KEY`,
    /// `TITLE`, the limits and the work as the function `cmcr_run_work`.
    static let runLibrary = progressLibrary + "\n" + runIdentity + "\n" + #"""
    if [ -n "${CMCR_INSTALL_STATE_DIR:-}" ]; then RUN_BASE="$CMCR_INSTALL_STATE_DIR"
    elif [ "$(id -u)" = 0 ]; then RUN_BASE="/Library/Application Support/CMCR/install"
    else RUN_BASE="$HOME/Library/Logs/CMCR/install"; fi
    RUN_DIR="$RUN_BASE/$KIND"; RUN_STATE="$RUN_DIR/state"; RUN_LOG="$RUN_DIR/log"; RUN_OFF=0
    # The state and the log are trusted, so every folder CMCR made on the way must be this account's own real folder: a
    # link or somebody else's folder could redirect what the installation writes.
    cmcr_run_dir() {
      local d
      mkdir -p "$(dirname "$(dirname "$RUN_BASE")")" 2>/dev/null
      for d in "$(dirname "$RUN_BASE")" "$RUN_BASE" "$RUN_DIR"; do
        [ -e "$d" ] || [ -L "$d" ] || mkdir "$d" 2>/dev/null
        if [ -L "$d" ] || [ ! -d "$d" ] || [ ! -O "$d" ]; then
          echo "✘ $d nie jest zwykłym folderem konta $(id -un) – usuń go i spróbuj ponownie." >&2; return 1
        fi
      done
      chmod 700 "$RUN_BASE" "$RUN_DIR" 2>/dev/null || { echo "✘ Nie udało się przygotować folderu $RUN_DIR." >&2; return 1; }
    }
    cmcr_run_get() { sed -n "s/^$1=//p" "$RUN_STATE" 2>/dev/null | head -n 1; }
    # cmcr_run_put KEY=VALUE… – sets those keys (the file is renamed into place). Only the supervisor writes the state.
    cmcr_run_put() {
      local kv keys=""
      for kv in "$@"; do keys="$keys${keys:+|}${kv%%=*}"; done
      { grep -Ev "^($keys)=" "$RUN_STATE" 2>/dev/null; printf '%s\n' "$@"; } > "$RUN_STATE.new" && mv -f "$RUN_STATE.new" "$RUN_STATE"
    }
    cmcr_run_when() { date -r "${1:-0}" '+%d.%m %H:%M' 2>/dev/null; }
    # The run in the state is going on (its supervisor lives).
    cmcr_run_alive() {
      local p; p="$(cmcr_run_get pid)"
      case "$p" in ''|*[!0-9]*) return 1 ;; esac
      case "$(cmcr_run_get phase)" in ''|done) return 1 ;; esac
      [ "$(cmcr_run_get boot)" = "$(cmcr_run_boot)" ] && [ "$(cmcr_run_born "$p")" = "$(cmcr_run_get born)" ]
    }
    # Removes the private folder of a run whose supervisor is gone (it may hold what `with_askpass` left).
    cmcr_run_sweep() {
      local old; old="$(cmcr_run_get tmp)"
      case "$old" in /tmp/cmcr-run.??????) [ -L "$old" ] || [ ! -O "$old" ] || rm -rf "$old" ;; esac
    }
    # „pid name” of the work's processes: its process group ($1) and every descendant of the group's leader.
    cmcr_run_procs() {
      case "$1" in ''|0|1|*[!0-9]*) return 0 ;; esac
      ps -A -o pid=,ppid=,pgid=,comm= 2>/dev/null | awk -v w="$1" '
        { p[NR] = $1; up[$1] = $2; g[$1] = $3; c = $0; sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +/, "", c); sub(/.*\//, "", c); n[$1] = c }
        END {
          for (i = 1; i <= NR; i++) {
            ok = (g[p[i]] == w); x = p[i]
            for (k = 0; !ok && k < 64 && x > 1; k++) { if (x == w) ok = 1; x = up[x] }
            if (ok) print p[i], n[p[i]]
          }
        }'
    }
    # Two sessions starting at the same moment: one at a time. A lock left by a killed session expires after a minute.
    cmcr_run_lock() {
      local i=0
      while ! mkdir "$RUN_DIR/lock" 2>/dev/null; do
        [ -z "$(find "$RUN_DIR/lock" -maxdepth 0 -mmin +1 2>/dev/null)" ] || rmdir "$RUN_DIR/lock" 2>/dev/null
        i=$((i + 1)); [ $i -le 90 ] || { echo "✘ Inna instalacja właśnie się rozpoczyna – spróbuj ponownie za chwilę." >&2; return 1; }
        sleep 1
      done
    }

    # --- the supervisor

    # The phase as it is now: what the work said, corrected by what is seen – Homebrew downloads and installs in one
    # command, and so does Unity Hub.
    cmcr_run_phase() {
      local names
      PHASE="$(sed -n 1p "$CMCR_PHASE_FILE" 2>/dev/null)"; [ -n "$PHASE" ] || PHASE=work
      PART=""
      names="$(cmcr_run_procs "$WORKER" | sed 's/^[0-9]* //')"
      if printf '%s\n' "$names" | grep -qxE 'installer'; then PHASE=install
      elif [ "$KIND" = brew ] && [ "$PHASE" != work ]; then
        # Bytes of the files being downloaded now (Homebrew may fetch several at once).
        PART="$(sed -n '3,$p' "$CMCR_PHASE_FILE" | while IFS= read -r p; do
          find "$p" -maxdepth 1 -name '*.incomplete' -newer "$CMCR_TMP/start" -exec stat -f %z {} + 2>/dev/null
        done | awk '{ s += $1 } END { if (NR) printf "%.0f", s }')"
        # Declared `install`, it is a download only while Homebrew's curl runs: a file left by a failed download must not
        # let anything cut Homebrew while it replaces an application.
        if [ "$PHASE" = install ] && ! printf '%s\n' "$names" | grep -qx curl; then PART=""; fi
        [ -z "$PART" ] || PHASE=download
      elif [ "$KIND" = unity ] && [ "$PHASE" = download ] \
           && printf '%s\n' "$names" | grep -qxE 'ditto|cpio|pax|xar|pkgutil|hdiutil|unzip|tar|bsdtar|gzip|gunzip|xz|7z|7za|7zz'; then PHASE=unpack
      fi
    }
    # How much there is of what the work downloads (BYTES): the files it named and, for Unity, also Hub's temporary
    # files and whatever file its processes hold open – where Hub downloads to is its own business.
    cmcr_run_measure() {
      local p k
      TOTAL="$(sed -n 2p "$CMCR_PHASE_FILE" 2>/dev/null)"; case "$TOTAL" in ''|*[!0-9]*) TOTAL=0 ;; esac
      if [ -n "$PART" ]; then BYTES=$PART; LIFE=$BYTES; return; fi
      k="$(sed -n '3,$p' "$CMCR_PHASE_FILE" 2>/dev/null | while IFS= read -r p; do
        [ ! -e "$p" ] || nice du -sk "$p" 2>/dev/null; done | awk '{ k += $1 } END { print k + 0 }')"
      BYTES=$((k * 1024)); LIFE=$BYTES
      # Homebrew's whole cache: a sign of life, but not the size of this download.
      [ "$KIND" != brew ] || BYTES=0
      if [ "$KIND" = unity ]; then
        k="$(nice du -sk "${TMPDIR:-/tmp}"/[Uu]nity* "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"/[Uu]nity* 2>/dev/null | awk '{ k += $1 } END { print k + 0 }')"
        p="$(cmcr_run_procs "$WORKER" | awk '{ print $1 }' | paste -sd, -)"
        [ -z "$p" ] || LIFE="$(lsof -nPw -a -p "$p" -F sn 2>/dev/null | L="$RUN_LOG" awk -v b="$LIFE" '
          /^f/ { s = 0 } /^s/ { s = substr($0, 2) + 0 }
          /^n/ { f = substr($0, 2); if (f != ENVIRON["L"] && f !~ /\/[Ll]ogs\// && f !~ /\.log$/ && !(f in seen)) { seen[f] = 1; b += s } }
          END { printf "%.0f", b }')"
        LIFE=$((LIFE + k * 1024))
      fi
    }
    # cmcr_run_cut – stops the work; fails (and leaves it alone) in the phase that must not be cut. The work's shell is
    # held still while its phase is read, so it cannot begin to install in between. SIGTERM, SIGKILL after 10 s; what runs
    # as root is stopped through sudo.
    cmcr_run_cut() {
      local pids left i=0
      kill -STOP "$WORKER" 2>/dev/null
      cmcr_run_phase
      if [ "$PHASE" = install ] || { [ "${1:-}" = limit ] && [ "$PHASE" = unpack ]; }; then kill -CONT "$WORKER" 2>/dev/null; return 1; fi
      pids="$(cmcr_run_procs "$WORKER" | awk '{ print $1 }')"
      kill -TERM $pids 2>/dev/null; kill -CONT "$WORKER" 2>/dev/null
      while left="$(cmcr_run_procs "$WORKER" | awk '{ print $1 }')"; [ -n "$left" ] && [ $i -lt 50 ]; do
        [ $i != 15 ] || asroot /bin/kill -TERM $left 2>/dev/null
        sleep 0.2; i=$((i + 1))
      done
      [ -z "$left" ] || { kill -KILL $left; asroot /bin/kill -KILL $left; } 2>/dev/null
      wait "$WORKER" 2>/dev/null
      return 0
    }
    cmcr_run_supervise() {
      local rc="" now prev d el=0 still=0 beat=0 last=0 seen=-1 log=0 size said=0 spared=0 how=""
      trap '' HUP; trap - INT TERM
      # A private folder of its own: the session's is removed when the session ends.
      cp "$CMCR_TMP/askpass" "$RUN_TMP/askpass" 2>/dev/null
      CMCR_TMP="$RUN_TMP"; export CMCR_TMP
      CMCR_PHASE_FILE="$CMCR_TMP/phase"
      trap 'rm -rf "$CMCR_TMP"' EXIT
      SELF="$(exec /bin/sh -c 'echo $PPID')"
      { echo "run=$RUN"; echo "key=$KEY"; echo "title=$TITLE"; echo "boot=$(cmcr_run_boot)"; echo "started=$(date +%s)"
        echo "pid=$SELF"; echo "born=$(cmcr_run_born "$SELF")"; echo "tmp=$CMCR_TMP"; echo "cut=0"; echo "phase=run"; } > "$RUN_STATE.new"
      mv -f "$RUN_STATE.new" "$RUN_STATE" || exit 0
      # „Przerwij” came while the run was starting.
      if [ -e "$RUN_DIR/stop.$RUN" ]; then rm -f "$RUN_DIR/stop.$RUN"; cmcr_run_put phase=done how=cancelled rc=130; exit 0; fi
      # No sleep while the installation runs; it ends with the supervisor.
      caffeinate -ims -w "$SELF" >/dev/null 2>&1 &
      : > "$CMCR_TMP/start"
      cmcr_phase work
      set -m
      ( trap - PIPE; trap ':' EXIT; trap 'exit 143' TERM INT; cd / ; cmcr_run_work ) 2>&1 &
      WORKER=$!
      set +m
      cmcr_run_put "worker=$WORKER"
      PHASE=work; PART=""; BYTES=0; LIFE=0; TOTAL=0
      prev="$(date +%s)"
      while kill -0 "$WORKER" 2>/dev/null; do
        sleep 1
        # Time the Mac slept is not time without progress: one round counts for 30 s at most.
        now="$(date +%s)"; d=$((now - prev)); prev=$now
        [ $d -ge 0 ] || d=0; [ $d -le 30 ] || d=30
        el=$((el + d)); beat=$((beat + d)); still=$((still + d))
        if [ -e "$RUN_DIR/stop.$RUN" ]; then
          if cmcr_run_cut; then how=cancelled; rc=130; break; fi
          cmcr_run_put "refused=$now"; rm -f "$RUN_DIR/stop.$RUN"
        fi
        [ $beat -ge "$HB" ] || continue
        cmcr_run_phase; cmcr_run_measure
        size="$(stat -f %z "$RUN_LOG" 2>/dev/null || echo 0)"
        d=$((LIFE - seen)); [ $d -ge 0 ] || d=$((-d))
        if [ "$size" != "$log" ] || [ $d -ge 65536 ] || [ "$PHASE" != download ]; then still=0; seen=$LIFE; fi
        if [ $still -ge "$STALL" ] && cmcr_run_cut limit; then
          echo "✘ $TITLE: pobieranie stoi od $(cask_dur $still)$([ "$BYTES" -lt 1000000 ] || echo " (jest $(cask_size "$BYTES"))") – przerwano. Sprawdź internet na komputerze i spróbuj ponownie."
          how=stalled; rc=\#(ScriptCode.downloadStalled); break
        fi
        # Installing goes on past the limit; the steps after it (checking the result) then get the grace time too.
        # Once the sessions were told that it goes on (`overdue`), it is left alone.
        if [ $el -ge "$MAXSEC" ] && [ $said = 0 ] && { [ $spared = 0 ] || [ $el -ge $((MAXSEC + GRACE)) ]; }; then
          if cmcr_run_cut limit; then
            echo "✘ $TITLE: instalacja trwa dłużej niż $(cask_dur "$MAXSEC") – przerwano. Sprawdź internet na komputerze i spróbuj ponownie."
            how=limit; rc=\#(ScriptCode.caskTimedOut); break
          elif [ $el -ge $((MAXSEC + GRACE)) ]; then
            said=1; cmcr_run_put overdue=1
          else spared=1
          fi
        fi
        case $PHASE in
          download)
            if [ "$KIND" = unity ]; then echo "… Pobieranie i rozpakowywanie: w folderze docelowym $(cask_size "$BYTES") ($(cask_dur $el))"
            elif [ "$BYTES" = 0 ]; then echo "… Przygotowanie i sprawdzanie pobierania ($(cask_dur $el))"
            else [ "$BYTES" -ge "$last" ] || last=$BYTES
              echo "… Pobieranie: $(cask_progress "$BYTES" "$TOTAL" $(((BYTES - last) / beat))) ($(cask_dur $el))"; fi ;;
          unpack) echo "… Rozpakowywanie i instalowanie: w folderze docelowym $(cask_size "$BYTES") ($(cask_dur $el))" ;;
          install) echo "… Instalowanie ($(cask_dur $el))" ;;
          *) echo "… Trwa ($(cask_dur $el))" ;;
        esac
        last=$BYTES; beat=0
        size="$(stat -f %z "$RUN_LOG" 2>/dev/null || echo 0)"
        if [ "$size" -gt "$LOGMAX" ]; then
          : > "$RUN_LOG"; cmcr_run_put "cut=$(($(cmcr_run_get cut) + size))"
          echo "… (wcześniejszą część dziennika pominięto)"
        fi
        log="$(stat -f %z "$RUN_LOG" 2>/dev/null || echo 0)"
      done
      if [ -z "$rc" ]; then
        wait "$WORKER" 2>/dev/null; rc=$?
        [ $rc -le 128 ] || echo "✘ $TITLE: instalację zatrzymano na komputerze (kod $rc)."
      fi
      rm -f "$RUN_DIR/stop.$RUN"
      cmcr_run_put phase=done "how=$how" "rc=$rc" "finished=$(date +%s)"
      exit 0
    }

    # --- the sessions that follow a run

    # Waits until the state is run $1's: its supervisor writes it before anything else.
    cmcr_run_wait() {
      local i=0
      while [ "$(cmcr_run_get run)" != "$1" ]; do
        i=$((i + 1))
        if [ $i -gt 300 ]; then
          echo "✘ Nie ma na komputerze śladu tej instalacji – nie wystartowała albo zastąpiła ją późniejsza. Sprawdź, co jest zainstalowane, i spróbuj ponownie." >&2; return 1
        fi
        sleep 0.1
      done
    }
    # What the log got since byte $RUN_OFF, counted from the beginning of the run; a log started anew (`cut`) is announced
    # with a new marker, so that whoever counts the bytes stays right.
    cmcr_run_print() {
      local size cut n
      size="$(stat -f %z "$RUN_LOG" 2>/dev/null || echo 0)"; cut="$(cmcr_run_get cut)"; cut="${cut:-0}"
      if [ "$RUN_OFF" -lt "$cut" ]; then RUN_OFF=$cut; printf '\n%s%s %s\n' "\#(updateRunMarker)" "$1" "$RUN_OFF"; fi
      n=$((cut + size - RUN_OFF))
      [ $n -gt 0 ] || return 0
      tail -c +"$((RUN_OFF - cut + 1))" "$RUN_LOG" 2>/dev/null | head -c "$n"
      RUN_OFF=$((RUN_OFF + n))
    }
    # cmcr_run_follow RUN – shows run RUN's log from byte $RUN_OFF on until it ends, and returns its result.
    cmcr_run_follow() {
      local rc
      echo "\#(updateRunMarker)$1 $RUN_OFF"
      while :; do
        if [ "$(cmcr_run_get run)" != "$1" ]; then cmcr_run_wait "$1"; return \#(ScriptCode.installLost); fi
        if [ "$(cmcr_run_get phase)" != done ] && ! cmcr_run_alive; then
          # Its last word may have come in between.
          sleep 1; cmcr_run_print "$1"
          [ "$(cmcr_run_get phase)" = done ] || break
        fi
        cmcr_run_print "$1"
        [ "$(cmcr_run_get phase)" != done ] || { cmcr_run_print "$1"; break; }
        if [ -n "$(cmcr_run_get overdue)" ]; then
          echo "✘ $(cmcr_run_get title): instalowanie trwa już bardzo długo – nie przerywam go w połowie, działa dalej na komputerze. Sprawdź później, co jest zainstalowane." >&2
          return \#(ScriptCode.caskTimedOut)
        fi
        sleep 1
      done
      if [ "$(cmcr_run_get phase)" != done ]; then
        [ -n "$(cmcr_run_procs "$(cmcr_run_get worker)")" ] || cmcr_run_sweep
        if [ "$(cmcr_run_get boot)" != "$(cmcr_run_boot)" ]; then
          echo "✘ $(cmcr_run_get title): komputer uruchomił się ponownie przed końcem instalacji – nie jest ukończona. Uruchom ją jeszcze raz." >&2
        else
          echo "✘ $(cmcr_run_get title): instalacja skończyła się na komputerze bez wyniku – nie wiadomo, czy się udała. Sprawdź, co jest zainstalowane, i uruchom ją jeszcze raz." >&2
        fi
        return \#(ScriptCode.installLost)
      fi
      [ "$(cmcr_run_get how)" != cancelled ] || echo "✘ Instalację przerwano." >&2
      rc="$(cmcr_run_get rc)"; case "$rc" in ''|*[!0-9]*) rc=\#(ScriptCode.installLost) ;; esac
      # sudo's refusal is in the log, on stdout; the app looks for it among the errors.
      if [ "$rc" != 0 ] && tail -n 40 "$RUN_LOG" 2>/dev/null | grep -q 'incorrect password attempt'; then echo "sudo: incorrect password attempt" >&2; fi
      return "$rc"
    }
    """#

    /// Starts `install` detached on the Mac – or joins the same work already going there – and follows it to its end. The
    /// exit code is that of the work, or `ScriptCode.installBusy`, `installLost`, `downloadStalled`, `caskTimedOut`.
    static func startInstall(_ install: LongInstall, runID: String = RemoteJobs.newID(),
                             limits: LongInstallLimits? = nil) -> RemoteScript {
        let l = limits ?? install.limits
        let title = install.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        return RemoteScript(#"""
        KIND=\#(install.kind.rawValue)
        \#(runLibrary)
        RUN='\#(RemoteJobs.isValidID(runID) ? runID : RemoteJobs.newID())'; KEY=\#(install.key); TITLE=\#(shQuote(title))
        STALL=\#(max(1, l.stallSeconds)); MAXSEC=\#(max(1, l.maxSeconds)); GRACE=\#(max(0, l.graceSeconds)); HB=\#(max(1, l.heartbeatSeconds)); LOGMAX=\#(max(1000, l.maxLogBytes))
        cmcr_run_work() {
        \#(install.work.body)
        }
        cmcr_run_dir || exit 70
        cmcr_run_lock || exit 70
        if cmcr_run_alive; then
          rmdir "$RUN_DIR/lock"
          WHAT="$(cmcr_run_get title) (od $(cmcr_run_when "$(cmcr_run_get started)"))"
          if [ "$(cmcr_run_get key)" != "$KEY" ]; then
            echo "✘ Na tym komputerze trwa już inna instalacja: $WHAT – poczekaj, aż się skończy, i spróbuj ponownie. Teraz niczego nie zmieniono." >&2
            exit \#(ScriptCode.installBusy)
          fi
          echo "↻ Ta instalacja już trwa na tym komputerze: $WHAT – pokazuję jej postęp zamiast uruchamiać drugą."
          RUN="$(cmcr_run_get run)"
          # From its last lines on.
          RUN_OFF=$(($(cmcr_run_get cut) + $(stat -f %z "$RUN_LOG") - $(tail -n 5 "$RUN_LOG" | wc -c)))
          [ $RUN_OFF -ge 0 ] || RUN_OFF=0
          cmcr_run_follow "$RUN"; exit $?
        fi
        if [ "$(cmcr_run_get phase)" = run ] && [ "$(cmcr_run_get boot)" = "$(cmcr_run_boot)" ] \
           && [ -n "$(cmcr_run_procs "$(cmcr_run_get worker)")" ]; then
          rmdir "$RUN_DIR/lock"
          echo "✘ Na tym komputerze działają jeszcze procesy instalacji, która straciła nadzór: $(cmcr_run_get title). Poczekaj, aż się skończą, albo uruchom komputer ponownie. Teraz niczego nie zmieniono." >&2
          exit \#(ScriptCode.installBusy)
        fi
        # What earlier runs left behind.
        cmcr_run_sweep
        find "$RUN_BASE" -type f -mtime +30 -delete 2>/dev/null
        find "$RUN_DIR" -name 'stop.*' -mmin +60 -delete 2>/dev/null
        if ! RUN_TMP="$(mktemp -d /tmp/cmcr-run.XXXXXX)" || ! ( umask 077; rm -f "$RUN_LOG"; : > "$RUN_LOG" ); then
          rmdir "$RUN_DIR/lock"; echo "✘ Nie udało się przygotować instalacji w $RUN_DIR." >&2; exit 70
        fi
        # Its own process group: neither a lost connection nor a stopped session reaches the installation.
        set -m
        ( umask 022; cmcr_run_supervise ) </dev/null >>"$RUN_LOG" 2>/dev/null &
        set +m
        cmcr_run_wait "$RUN"; RC=$?
        rmdir "$RUN_DIR/lock" 2>/dev/null
        [ $RC = 0 ] || exit \#(ScriptCode.installLost)
        cmcr_run_follow "$RUN"
        """#, asRoot: install.work.asRoot)
    }

    /// Follows run `runID` of `install` from byte `offset` of its log on, over a new session.
    static func followInstall(_ install: LongInstall, runID: String, offset: Int64 = 0) -> RemoteScript {
        RemoteScript(#"""
        KIND=\#(install.kind.rawValue)
        \#(runLibrary)
        RUN='\#(RemoteJobs.isValidID(runID) ? runID : "-")'; RUN_OFF=\#(max(0, offset))
        cmcr_run_dir || exit 70
        cmcr_run_wait "$RUN" || exit \#(ScriptCode.installLost)
        cmcr_run_follow "$RUN"
        """#, asRoot: install.work.asRoot)
    }

    /// „Przerwij”: asks the supervisor of run `runID` to stop the work and reports what it did. A run that has not
    /// started yet finds the request and does not begin.
    static func stopInstall(_ install: LongInstall, runID: String) -> RemoteScript {
        RemoteScript(#"""
        KIND=\#(install.kind.rawValue)
        \#(runLibrary)
        RUN='\#(RemoteJobs.isValidID(runID) ? runID : "-")'
        cmcr_run_dir || exit 70
        : > "$RUN_DIR/stop.$RUN"
        i=0
        while [ $i -lt 100 ]; do
          if [ "$(cmcr_run_get run)" = "$RUN" ]; then
            if [ "$(cmcr_run_get phase)" = done ]; then
              rm -f "$RUN_DIR/stop.$RUN"
              if [ "$(cmcr_run_get how)" = cancelled ]; then echo "▸ Zatrzymano instalację na komputerze."
              else echo "▸ Instalacja skończyła się na komputerze, zanim dało się ją zatrzymać (kod $(cmcr_run_get rc))."; fi
              exit 0
            fi
            # Asked twice: the run may have ended between the two questions.
            if ! cmcr_run_alive && [ "$(cmcr_run_get phase)" != done ]; then rm -f "$RUN_DIR/stop.$RUN"; echo "▸ Instalacja nie działała już na komputerze."; exit 0; fi
            if [ ! -e "$RUN_DIR/stop.$RUN" ] && [ -n "$(cmcr_run_get refused)" ]; then
              echo "▸ Trwa instalowanie: $(cmcr_run_get title) – nie przerywam go w połowie, \#(RemoteCancelOutcome.finishesByItself). Uruchom to samo działanie ponownie, aby zobaczyć wynik."
              exit 0
            fi
          elif [ $i -ge 15 ]; then echo "▸ Instalacja nie została rozpoczęta na komputerze."; exit 0
          fi
          sleep 0.2; i=$((i + 1))
        done
        echo "▸ \#(RemoteCancelOutcome.stillRunning.message)" >&2; exit 1
        """#, asRoot: install.work.asRoot)
    }
}
