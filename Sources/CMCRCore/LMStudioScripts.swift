import Foundation

// Remote scripts of LM Studio (LMStudio.swift). Each one runs as the SSH administrator only to find the student
// account, its home folder and the hardware; everything that touches the account's LM Studio – its `lms`
// (~/.lmstudio/bin/lms, which the student can replace), its settings and its models – runs AS THAT ACCOUNT
// (`sudo -H -u STUDENT` through asroot, with a clean environment), never as root or the administrator: whatever the
// student planted there can then reach only the student's own files. Every `lms` call has stdin closed and a time
// limit, a download also a no-progress watchdog, so nothing waits for a question over ssh.

extension Scripts {
    /// The account, its home folder and `cmcr_lms_as BODY`, which runs bash code as that account.
    /// `$CMCR_E2E_WORK/lmhome` stands in for the home folder in the e2e harness (like CMCR_APPS_DIR for /Applications).
    static func lmStudioPrelude(_ studentUser: String) -> String {
        #"""
        U=\#(shQuote(studentUser))
        case "$U" in
          ""|-*|*[!A-Za-z0-9._-]*) echo "✘ Nieprawidłowa nazwa konta ucznia w Ustawieniach: „$U”." >&2; exit 2 ;;
        esac
        UID_T="$(id -u "$U" 2>/dev/null)"
        if [ -z "$UID_T" ]; then echo "✘ Na tym komputerze nie ma konta „$U” (konto ucznia z Ustawień)." >&2; exit 2; fi
        if [ "$UID_T" -lt 501 ]; then echo "✘ „$U” to konto systemowe – LM Studio działa na koncie ucznia." >&2; exit 2; fi
        H="$(dscl . -read "/Users/$U" NFSHomeDirectory 2>/dev/null | awk '
          /^NFSHomeDirectory:/ {sub(/^NFSHomeDirectory: */, ""); if ($0 == "") {getline; sub(/^ +/, "")} print; exit}')"
        if [ -n "${CMCR_E2E_WORK:-}" ]; then H="$CMCR_E2E_WORK/lmhome"; fi
        if [ -z "$H" ] || [ ! -d "$H" ] || [ -L "$H" ]; then
          echo "✘ Konto „$U” nie ma folderu domowego${H:+ ($H)} – zaloguj się na nie raz." >&2; exit 2
        fi
        if [ "$(stat -f %Su "$H" 2>/dev/null)" != "$U" ]; then
          echo "✘ Folder domowy $H nie należy do konta „$U” – LM Studio nie zostanie tam uruchomione." >&2; exit 2
        fi
        APPS="${CMCR_APPS_DIR:-/Applications}"
        # cmcr_lms_as BODY – BODY (bash) as the student account: HOME is its home folder, the environment is clean (no
        # password, no LMS_SERVER_HOST), stdin closed – or, with CMCR_LMS_STDIN=/dev/stdin, what the session still sends
        # (lmStudioModelReceive). The library's link guards go along (declare -f).
        cmcr_lms_as() {
          local code e
          code="$(declare -f cmcr_walk cmcr_link_refusal cmcr_walk_refusal cmcr_pin_dir cmcr_pin_create)"$'\n'"$1"
          e=(PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$H" USER="$U" LOGNAME="$U" LC_ALL=C TMPDIR=/tmp
             CMCR_LMS_APPS="$APPS" CMCR_LMS_BUNDLED="${CMCR_LMS_BUNDLED:-}" CMCR_LMS_STALL="${CMCR_LMS_STALL:-}")
          if [ -n "${CMCR_E2E_WORK:-}" ]; then
            e=("${e[@]}" BASH_ENV="${BASH_ENV:-}" CMCR_E2E_WORK="$CMCR_E2E_WORK" CMCR_E2E_LOG="${CMCR_E2E_LOG:-}")
          fi
          if [ "$(id -un)" = "$U" ]; then
            ( cd "$H" 2>/dev/null || cd /; /usr/bin/env -i "${e[@]}" /bin/bash --noprofile --norc -c "$code" ) <"${CMCR_LMS_STDIN:-/dev/null}"
          else
            ( cd /; asroot sudo -H -u "$U" -- /usr/bin/env -i "${e[@]}" /bin/bash --noprofile --norc -c "$code" ) <"${CMCR_LMS_STDIN:-/dev/null}"
          fi
        }
        """#
    }

    /// Start of every body that runs as the student: `LMS`, `MODELS` (LM Studio's models folder of the account: its
    /// setting, otherwise the default ~/.lmstudio/models), a private temp folder and `cmcr_t SECONDS CMD…`.
    static let lmStudioAccountPrelude = #"""
    cd "$HOME" 2>/dev/null || cd /
    LMS="$HOME/.lmstudio/bin/lms"
    CMCR_LMS_T="$(mktemp -d /tmp/cmcr-lms.XXXXXX)" || { echo "✘ mktemp nie powiódł się" >&2; exit 90; }
    trap 'rm -rf "$CMCR_LMS_T"' EXIT
    ESC="$(printf '\033')"
    MODELS=""
    if [ -f "$HOME/.lmstudio/settings.json" ]; then
      MODELS="$(plutil -extract downloadsFolder raw -o - "$HOME/.lmstudio/settings.json" 2>/dev/null)" || MODELS=""
    fi
    case "$MODELS" in /*) MODELS="${MODELS%/}" ;; *) MODELS="$HOME/.lmstudio/models" ;; esac
    # cmcr_t SECONDS CMD… – CMD with stdin closed, stopped (SIGTERM) after SECONDS; then 124.
    cmcr_t() {
      local s=$1 p w rc; shift
      "$@" </dev/null &
      p=$!
      ( i=0
        while [ $i -lt "$s" ]; do sleep 1; kill -0 "$p" 2>/dev/null || exit 0; i=$((i + 1)); done
        : > "$CMCR_LMS_T/timeout.$p"; kill -TERM "$p" 2>/dev/null ) >/dev/null 2>&1 &
      w=$!
      wait "$p"; rc=$?
      kill "$w" 2>/dev/null; wait "$w" 2>/dev/null
      if [ -e "$CMCR_LMS_T/timeout.$p" ]; then rm -f "$CMCR_LMS_T/timeout.$p"; return 124; fi
      return $rc
    }
    # Output of lms without the redraws of its progress bars: \r → lines, ANSI sequences removed, empty lines dropped.
    cmcr_lms_clean() { tr '\r' '\n' | sed "s/${ESC}\[[0-9;?]*[A-Za-z]//g" | awk 'NF'; }
    cmcr_lms_gb() { awk -v k="$1" 'BEGIN {printf "%.1f", k * 1024 / 1000000000}' | tr . ,; }
    cmcr_lms_need_cli() {
      [ -x "$LMS" ] && return 0
      echo "✘ Na koncie $USER nie ma lms (~/.lmstudio/bin/lms) – użyj „Przygotuj LM Studio” albo uruchom raz LM Studio na tym koncie." >&2
      exit 2
    }
    """#

    /// Runs `body` (bash) as the student account after the prelude; `before` runs first as the administrator, `after`
    /// follows the call on the same line (a redirection) and on the lines below.
    private static func lmStudioScript(_ studentUser: String, before: String = "", body: String, after: String = "") -> RemoteScript {
        RemoteScript(#"""
        \#(lmStudioPrelude(studentUser))
        \#(before)
        cmcr_lms_as \#(shQuote(lmStudioAccountPrelude + "\n" + body))\#(after)
        """#)
    }

    /// The state of LM Studio for the student account as `key=value` lines and the JSON of `lms ls/ps/server status`
    /// (LMStudioParser). Read-only: `lms` is asked only when its service already runs (`lms daemon status`), so a status
    /// check never starts LM Studio; otherwise the models come from their folder. A problem with the account becomes
    /// `error=` (exit 0), so the hardware is still known.
    public static func lmStudioStatus(studentUser: String) -> RemoteScript {
        let before = #"""
        echo "account=$U"
        if [ -d "$APPS/LM Studio.app" ]; then
          echo "app=yes"; echo "app_version=$(cmcr_plist "$APPS/LM Studio.app/Contents/Info.plist" CFBundleShortVersionString)"
        else
          echo "app=no"
        fi
        echo "memb=$(sysctl -n hw.memsize 2>/dev/null)"
        echo "arm64=$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)"
        echo "chip=$(sysctl -n machdep.cpu.brand_string 2>/dev/null)"
        echo "wired_mb=$(sysctl -n iogpu.wired_limit_mb 2>/dev/null)"
        """#
        let body = #"""
        if [ -x "$LMS" ]; then echo "cli=yes"; else echo "cli=no"; fi
        echo "models_dir=$MODELS"
        D="$MODELS"; while [ ! -d "$D" ]; do D="$(dirname "$D")"; done
        echo "disk=$(df -Pk "$D" 2>/dev/null | awk 'NR == 2 {print $2 " " $4}')"
        if [ -d "$MODELS" ] && [ ! -L "$MODELS" ]; then
          for M in "$MODELS"/*/*; do
            [ -d "$M" ] && [ ! -L "$M" ] && [ ! -L "${M%/*}" ] || continue
            echo "fsmodel=$(du -sk "$M" 2>/dev/null | awk '{print $1}') ${M#"$MODELS"/}"
          done
        fi
        [ -x "$LMS" ] || exit 0
        DS="$(cmcr_t 20 "$LMS" daemon status --json 2>&1)"; RC=$?
        RUN=1
        case "$DS" in
          *'"not-running"'*) echo "service=stopped"; RUN=0 ;;
          *'"running"'*) echo "service=running" ;;
          *) if [ $RC = 124 ]; then echo "warn=lms nie odpowiedział w 20 s (lms daemon status)."; RUN=0; fi ;;
        esac
        [ $RUN = 1 ] || exit 0
        for C in ls ps server; do
          if [ $C = server ]; then set -- server status --json; else set -- $C --json; fi
          OUT="$(cmcr_t 30 "$LMS" "$@" 2>"$CMCR_LMS_T/err")"; RC=$?
          if [ $RC = 124 ]; then echo "warn=lms $* nie odpowiedział w 30 s – przerwano."; continue; fi
          if [ $RC != 0 ] && [ $C != server ]; then
            echo "warn=lms $*: $(cmcr_lms_clean < "$CMCR_LMS_T/err" | tail -n 2 | tr '\n' ' ' | cut -c1-200)"; continue
          fi
          echo "--- cmcr lms $C ---"; printf '%s\n' "$OUT"; echo "--- cmcr end ---"
        done
        exit 0
        """#
        // The account's part may fail (no admin password for sudo): the hardware above is still reported.
        return lmStudioScript(studentUser, before: before + "\nCMCR_LMS_ERR=\"$CMCR_TMP/lms-status.err\"", body: body, after: #"""
         2>"$CMCR_LMS_ERR"
        RC=$?
        if [ $RC != 0 ]; then echo "error=$(tail -n 1 "$CMCR_LMS_ERR" | cut -c1-300)"; fi
        exit 0
        """#)
    }

    /// `lms get KEY --yes` for the student account. Skipped when the model is already there; stops before downloading
    /// when the models folder's volume would keep less than 10% (at least 10 GB) free after `sizeBytes`. Progress is
    /// shown about every 5 s; no progress for `stallMinutes` or a download longer than `maxHours` stops it.
    public static func lmStudioGet(_ ref: LMStudioModelRef, sizeBytes: Int64?, studentUser: String,
                                   stallMinutes: Int = 10, maxHours: Int = 6) -> RemoteScript {
        let match = ref.quantization == nil ? (ref.huggingFaceRepo ?? ref.baseKey).lowercased() : ""
        let needKB = max(0, (sizeBytes ?? 0) + 1023) / 1024
        let body = #"""
        KEY=\#(shQuote(ref.key)); MATCH=\#(shQuote(match)); NEEDKB=\#(needKB)
        STALL=\#(max(1, stallMinutes) * 60); MAXT=\#(max(1, maxHours) * 3600)
        case "${CMCR_LMS_STALL:-}" in [1-9]|[1-9][0-9]) STALL=$CMCR_LMS_STALL ;; esac
        cmcr_lms_need_cli
        if [ -n "$MATCH" ]; then
          L="$(cmcr_t 30 "$LMS" ls --json 2>/dev/null | tr 'A-Z' 'a-z')"
          # The path names a file in the model's folder (GGUF) or the folder itself (MLX/safetensors).
          case "$L" in
            *"\"modelkey\":\"$MATCH\""*|*"\"path\":\"$MATCH/"*|*"\"path\":\"$MATCH\""*) echo "✔ $KEY jest już pobrany na koncie $USER – pominięto."; exit 0 ;;
          esac
        fi
        D="$MODELS"; while [ ! -d "$D" ]; do D="$(dirname "$D")"; done
        set -- $(df -Pk "$D" 2>/dev/null | awk 'NR == 2 {print $2, $4}')
        TOTAL="${1:-0}"; FREE="${2:-}"
        if [ -n "$FREE" ]; then
          RESERVE=$((TOTAL / 10)); [ "$RESERVE" -ge 10485760 ] || RESERVE=10485760
          if [ "$FREE" -lt $((NEEDKB + RESERVE)) ]; then
            echo "✘ Za mało miejsca na dysku: wolne $(cmcr_lms_gb "$FREE") GB, potrzeba ok. $(cmcr_lms_gb "$NEEDKB") GB (model) i $(cmcr_lms_gb "$RESERVE") GB zapasu (10% dysku, co najmniej 10 GB). Nic nie pobrano." >&2
            exit 1
          fi
        fi
        echo "→ lms get $KEY (konto $USER)"
        LOG="$CMCR_LMS_T/get.log"
        # lms get is only a client: LM Studio's service downloads, and a client ended by TERM/KILL leaves it downloading
        # in the background. It is stopped the way lms itself cancels: SIGINT, then „N” to its question „Continue to
        # download in the background?”. Its stdin is a FIFO this script holds open and writes to only then, so no
        # question can wait for an answer meanwhile. lms runs in a process group of its own (set -m: not ignoring
        # SIGINT, and a cancelled job's TERM/KILL reach this script – whose trap cancels – not lms).
        mkfifo -m 600 "$CMCR_LMS_T/get.in" && exec 8<>"$CMCR_LMS_T/get.in" \
          || { echo "✘ Nie udało się przygotować pobierania (mkfifo)." >&2; exit 1; }
        set -m
        "$LMS" get "$KEY" --yes <"$CMCR_LMS_T/get.in" 8>&- >"$LOG" 2>&1 &
        P=$!
        set +m
        # cmcr_get_cancel – asks lms to cancel the download in LM Studio (SIGINT and „N”).
        cmcr_get_cancel() {
          kill -0 "$P" 2>/dev/null || return 0
          kill -INT "$P" 2>/dev/null
          printf 'N\n' >&8 2>/dev/null
        }
        # cmcr_get_stop – cancels, waits up to 30 s for lms to end, then TERM/KILL; 0 when LM Studio cancelled the download.
        cmcr_get_stop() {
          local i=0
          cmcr_get_cancel
          while kill -0 "$P" 2>/dev/null && [ $i -lt 30 ]; do
            sleep 1; i=$((i + 1))
            case $i in 5|15|25) printf 'N\n' >&8 2>/dev/null ;; esac
          done
          if kill -0 "$P" 2>/dev/null; then kill -TERM "$P" 2>/dev/null; sleep 2; kill -KILL "$P" 2>/dev/null; fi
          wait "$P" 2>/dev/null
          grep -qiE 'download cancel+ed' "$LOG"
        }
        # A cancelled job (Przerwij, Ctrl-C of cmcrctl): TERM now, KILL in 3 s. lms gets SIGINT and „N” at once; a
        # watcher in a group of its own ends it if it has not ended by itself in 30 s.
        cmcr_get_trap() {
          trap '' TERM INT HUP PIPE
          cmcr_get_cancel
          set -m
          ( i=0; while kill -0 "$P" 2>/dev/null && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
            [ "$(ps -o pgid= -p "$P" 2>/dev/null | tr -d ' ')" = "$P" ] && kill -TERM "$P" 2>/dev/null ) </dev/null >/dev/null 2>&1 8>&- &
          set +m
          i=0; while kill -0 "$P" 2>/dev/null && [ $i -lt 10 ]; do sleep 0.2; i=$((i + 1)); done
          if grep -qiE 'download cancel+ed' "$LOG"; then
            echo "✘ Przerwano – LM Studio anulowało pobieranie $KEY." >&2
          else
            echo "✘ Przerwano lms get – LM Studio anuluje pobieranie $KEY, jeśli lms zdąży mu to przekazać; inaczej może pobierać dalej w tle." >&2
          fi
          exit 130
        }
        trap cmcr_get_trap TERM INT HUP
        LASTMARK=""; SHOWN=""; IDLE=0; T=0; PRINTED=0
        while kill -0 "$P" 2>/dev/null; do
          # A trap runs at once during `wait`, only after a foreground `sleep`.
          sleep 2 & wait $! 2>/dev/null
          T=$((T + 2))
          LINE="$(tail -c 4000 "$LOG" | cmcr_lms_clean | tail -n 1)"
          # Progress: the first percentage (or amount) on the last line; without one, any new output.
          MARK="$(printf '%s\n' "$LINE" | grep -oE '[0-9]+(\.[0-9]+)? ?%' | head -n 1)"
          [ -n "$MARK" ] || MARK="$(printf '%s\n' "$LINE" | grep -oE '[0-9]+(\.[0-9]+)? ?[KMGT]i?B' | head -n 1)"
          [ -n "$MARK" ] || MARK="$(wc -c < "$LOG" | tr -d ' ')"
          if [ "$MARK" != "$LASTMARK" ]; then LASTMARK="$MARK"; IDLE=0; else IDLE=$((IDLE + 2)); fi
          if [ -n "$LINE" ] && [ "$LINE" != "$SHOWN" ] && [ $((T - PRINTED)) -ge 5 ]; then
            printf '%s\n' "$LINE"; SHOWN="$LINE"; PRINTED=$T
          fi
          W=""
          if [ $IDLE -ge $STALL ]; then
            if [ $STALL -ge 120 ]; then W="Pobieranie stoi od $((STALL / 60)) min"; else W="Pobieranie stoi od $STALL s"; fi
          elif [ $T -ge $MAXT ]; then
            W="Pobieranie trwa ponad $((MAXT / 3600)) h"
          fi
          if [ -n "$W" ]; then
            if cmcr_get_stop; then
              echo "✘ $W – przerwano (LM Studio anulowało pobieranie). Sprawdź internet na tym komputerze i spróbuj ponownie." >&2
            else
              echo "✘ $W – zatrzymano lms, ale LM Studio nie potwierdziło anulowania i może dalej pobierać w tle (sprawdź w LM Studio na koncie $USER)." >&2
            fi
            exit 1
          fi
        done
        wait "$P"; RC=$?
        trap - TERM INT HUP
        cmcr_lms_clean < "$LOG" | tail -n 4
        if [ $RC != 0 ]; then echo "✘ lms get zakończył się błędem (kod $RC) – model nie został pobrany." >&2; exit 1; fi
        if grep -qi "already downloaded" "$LOG"; then echo "✔ $KEY jest już pobrany na koncie $USER – pominięto."; exit 0; fi
        echo "✔ Pobrano $KEY (konto $USER)."
        """#
        return lmStudioScript(studentUser, body: body)
    }

    /// `lms load --exact PATH --context-length N --gpu G --yes` (at most 10 min), then what is loaded. Without --exact
    /// lms matches the key fuzzily (a subsequence: qwen/qwen3-4b also matches qwen/qwen3-14b) and would load another
    /// model under this name: the model is looked up in `lms ls --json` – its exact key or folder (a Hugging Face
    /// repository), with a quantization also that in its path – and loaded by its path. Not there: nothing is loaded.
    public static func lmStudioLoad(_ ref: LMStudioModelRef, context: Int, gpu: LMStudioGPU, studentUser: String) -> RemoteScript {
        let match = (ref.huggingFaceRepo ?? ref.baseKey).lowercased()
        let body = #"""
        KEY=\#(shQuote(ref.key)); CTX=\#(min(max(context, LMStudio.contextRange.lowerBound), LMStudio.contextRange.upperBound)); GPU=\#(shQuote(gpu.argument))
        MATCH=\#(shQuote(match)); QUANT=\#(shQuote(ref.quantization?.lowercased() ?? ""))
        cmcr_lms_need_cli
        LS="$CMCR_LMS_T/ls.json"
        cmcr_t 60 "$LMS" ls --json >"$LS" 2>/dev/null; RC=$?
        if [ $RC != 0 ] || ! plutil -convert json -o /dev/null "$LS" >/dev/null 2>&1; then
          echo "✘ Nie udało się odczytać listy pobranych modeli (lms ls --json, kod $RC) – nic nie załadowano." >&2; exit 1
        fi
        MPATH=""; i=0
        while K="$(plutil -extract "$i.modelKey" raw -o - "$LS" 2>/dev/null)"; do
          MP="$(plutil -extract "$i.path" raw -o - "$LS" 2>/dev/null)"; i=$((i + 1))
          LK="$(printf '%s' "$K" | tr 'A-Z' 'a-z')"; LP="$(printf '%s' "$MP" | tr 'A-Z' 'a-z')"
          [ -n "$MP" ] || continue
          [ "$LK" = "$MATCH" ] || [ "$(printf '%s' "$LP" | cut -d/ -f1-2)" = "$MATCH" ] || continue
          case "$LP" in *"$QUANT"*) MPATH="$MP"; break ;; esac
        done
        if [ -z "$MPATH" ]; then
          echo "✘ Modelu $KEY nie ma na liście pobranych modeli konta $USER (lms ls) – nic nie załadowano. Najpierw „Pobierz model”." >&2
          exit 1
        fi
        echo "→ lms load $KEY (kontekst $CTX, GPU $GPU, konto $USER)"
        OUT="$(cmcr_t 600 "$LMS" load --exact "$MPATH" --context-length "$CTX" --gpu "$GPU" --yes 2>&1)"; RC=$?
        printf '%s\n' "$OUT" | cmcr_lms_clean | tail -n 8
        if [ $RC = 124 ]; then echo "✘ Ładowanie trwało ponad 10 min – przerwano." >&2; exit 1; fi
        if [ $RC != 0 ]; then
          case "$OUT" in
            *[Uu]nknown\ option*|*[Uu]nknown\ argument*)
              echo "✘ Ta wersja LM Studio nie pozwala wskazać dokładnie tego modelu (lms load --exact) – zaktualizuj LM Studio. Nic nie załadowano." >&2 ;;
            *[Ii]nsufficient*|*[Nn]ot\ enough*|*[Oo]ut\ of\ memory*|*guardrail*|*[Mm]emory*)
              echo "✘ Za mało pamięci na ten model z tym kontekstem – wybierz mniejszy model, krótszy kontekst albo mniejszą akcelerację GPU." >&2 ;;
            *) echo "✘ lms load zakończył się błędem (kod $RC)." >&2 ;;
          esac
          exit 1
        fi
        cmcr_t 30 "$LMS" ps 2>&1 | cmcr_lms_clean | tail -n 12
        echo "✔ Załadowano $KEY."
        """#
        return lmStudioScript(studentUser, body: body)
    }

    /// `lms unload --all`.
    public static func lmStudioUnload(studentUser: String) -> RemoteScript {
        lmStudioScript(studentUser, body: #"""
        cmcr_lms_need_cli
        OUT="$(cmcr_t 120 "$LMS" unload --all 2>&1)"; RC=$?
        printf '%s\n' "$OUT" | cmcr_lms_clean | tail -n 6
        if [ $RC != 0 ]; then
          case "$OUT" in *[Nn]o\ models*|*[Nn]othing*) echo "✔ Żaden model nie był załadowany."; exit 0 ;; esac
          echo "✘ lms unload zakończył się błędem (kod $RC)." >&2; exit 1
        fi
        echo "✔ Wyładowano modele (konto $USER)."
        """#)
    }

    /// The local server of LM Studio: started only on this Mac's loopback (`--bind 127.0.0.1`), never for the network; an
    /// `lms` that cannot promise that is refused. Stopping a server that does not run is no error.
    public static func lmStudioServer(start: Bool, port: Int, studentUser: String) -> RemoteScript {
        let p = min(max(port, LMStudio.portRange.lowerBound), LMStudio.portRange.upperBound)
        let body = start ? #"""
        PORT=\#(p)
        cmcr_lms_need_cli
        OUT="$(cmcr_t 60 "$LMS" server start --port "$PORT" --bind 127.0.0.1 2>&1)"; RC=$?
        printf '%s\n' "$OUT" | cmcr_lms_clean | tail -n 6
        if [ $RC != 0 ]; then
          case "$OUT" in
            *[Uu]nknown\ option*|*[Uu]nknown\ argument*)
              echo "✘ Ta wersja LM Studio nie pozwala ograniczyć serwera do tego komputera (--bind) – zaktualizuj LM Studio. Serwera nie uruchomiono." >&2 ;;
            *) echo "✘ Nie udało się uruchomić serwera (kod $RC) – może port $PORT jest zajęty." >&2 ;;
          esac
          exit 1
        fi
        echo "✔ Serwer LM Studio działa na http://127.0.0.1:$PORT (tylko ten komputer)."
        """# : #"""
        cmcr_lms_need_cli
        OUT="$(cmcr_t 60 "$LMS" server stop 2>&1)"; RC=$?
        printf '%s\n' "$OUT" | cmcr_lms_clean | tail -n 4
        if [ $RC != 0 ]; then
          case "$OUT" in *"not running"*) echo "✔ Serwer nie działał."; exit 0 ;; esac
          echo "✘ Nie udało się zatrzymać serwera (kod $RC)." >&2; exit 1
        fi
        echo "✔ Serwer LM Studio zatrzymany."
        """#
        return lmStudioScript(studentUser, body: body)
    }

    /// Removes one model folder (`WYDAWCA/MODEL` under the models folder) of the student account – as that account, with
    /// the link guards: a link on the way is refused, a loaded model is not removed. `dryRun` only says what and how much.
    public static func lmStudioDelete(folder: String, dryRun: Bool, studentUser: String) -> RemoteScript {
        let parts = folder.split(separator: "/", maxSplits: 1).map(String.init)
        let pub = parts.first ?? "", repo = parts.count > 1 ? parts[1] : ""
        let body = #"""
        PUB=\#(shQuote(pub)); REPO=\#(shQuote(repo)); DRY=\#(dryRun ? 1 : 0)
        F="$PUB/$REPO"; LF="$(printf '%s' "$F" | tr 'A-Z' 'a-z')"
        case "$PUB/$REPO" in ""/*|*/""|.*|*/.*|*..*) echo "✘ Nieprawidłowy folder modelu: $F" >&2; exit 2 ;; esac
        if [ ! -d "$MODELS" ]; then echo "✔ Na koncie $USER nie ma folderu modeli – nic do usunięcia."; exit 0; fi
        cmcr_pin_dir "$MODELS"; RC=$?
        if [ $RC != 0 ]; then [ $RC = 2 ] || echo "✘ Nie można otworzyć folderu modeli $MODELS." >&2; exit 1; fi
        if [ ! -e "./$PUB" ] && [ ! -L "./$PUB" ]; then echo "✔ Modelu $F nie ma na koncie $USER – nic do usunięcia."; exit 0; fi
        cmcr_walk "$PUB"; RC=$?
        if [ $RC = 2 ]; then cmcr_walk_refusal "$MODELS/$PUB"; exit 1; fi
        if [ $RC != 0 ]; then echo "✘ $MODELS/$PUB nie jest folderem." >&2; exit 1; fi
        if [ -L "./$REPO" ]; then cmcr_link_refusal "$MODELS/$F"; exit 1; fi
        if [ ! -e "./$REPO" ]; then echo "✔ Modelu $F nie ma na koncie $USER – nic do usunięcia."; exit 0; fi
        if [ ! -d "./$REPO" ]; then echo "✘ $MODELS/$F nie jest folderem modelu." >&2; exit 1; fi
        if [ -x "$LMS" ]; then
          PS="$(cmcr_t 30 "$LMS" ps --json 2>/dev/null | tr 'A-Z' 'a-z')"
          # Loaded from a file in the folder (GGUF) or from the folder itself (MLX/safetensors: no file part).
          case "$PS" in *"\"path\":\"$LF/"*|*"\"path\":\"$LF\""*)
            echo "✘ Model $F jest załadowany – najpierw „Wyładuj wszystkie”. Nic nie usunięto." >&2; exit 1 ;;
          esac
        fi
        KB="$(du -sk "./$REPO" 2>/dev/null | awk '{print $1}')"
        if [ $DRY = 1 ]; then echo "Do usunięcia: $MODELS/$F (ok. $(cmcr_lms_gb "${KB:-0}") GB, konto $USER)"; exit 0; fi
        rm -rf -- "./$REPO"
        if [ -e "./$REPO" ] || [ -L "./$REPO" ]; then echo "✘ Nie udało się usunąć $MODELS/$F." >&2; exit 1; fi
        cd .. && rmdir -- "./$PUB" 2>/dev/null
        echo "✔ Usunięto $F (ok. $(cmcr_lms_gb "${KB:-0}") GB, konto $USER)."
        """#
        return lmStudioScript(studentUser, body: body)
    }

    // MARK: Sending a model (LMStudioShare)

    /// Part of a student's body: `cmcr_model_enter` goes into the folder of the model (1: it is not there), refusing links;
    /// `cmcr_model_same` compares the current folder with MANIFEST (lines „SHA256 SIZE PATH”): sizes first, then checksums.
    private static func lmStudioModelFolder(_ folder: String) -> String {
        let parts = folder.split(separator: "/", maxSplits: 1).map(String.init)
        return #"""
        PUB=\#(shQuote(parts.first ?? "")); REPO=\#(shQuote(parts.count > 1 ? parts[1] : "")); F="$PUB/$REPO"
        case "$F" in ""/*|*/""|.*|*/.*|*..*|*/*/*) echo "✘ Nieprawidłowy folder modelu: $F" >&2; exit 2 ;; esac
        cmcr_model_enter() {
          local p rc
          [ -e "$MODELS" ] || [ -L "$MODELS" ] || return 1
          cmcr_pin_dir "$MODELS"; rc=$?
          [ $rc != 2 ] || exit 1
          if [ $rc != 0 ]; then echo "✘ Nie można otworzyć folderu modeli $MODELS." >&2; exit 1; fi
          for p in "$PUB" "$REPO"; do
            if [ -L "./$p" ]; then cmcr_link_refusal "$(/bin/pwd -P)/$p"; exit 1; fi
            [ -e "./$p" ] || return 1
            cmcr_walk "$p"; rc=$?
            if [ $rc = 2 ]; then cmcr_walk_refusal "$MODELS/$F"; exit 1; fi
            if [ $rc != 0 ]; then echo "✘ $MODELS/$F: „$p” nie jest dostępnym folderem." >&2; exit 1; fi
          done
        }
        cmcr_model_odd() { find . ! -type d ! -type f 2>/dev/null | head -n 1; }
        cmcr_model_same() {
          local l rest
          [ -z "$(cmcr_model_odd)" ] || return 1
          while IFS= read -r l; do
            rest="${l#* }"
            [ -f "./${rest#* }" ] && [ "$(stat -f %z "./${rest#* }" 2>/dev/null)" = "${rest%% *}" ] || return 1
          done <<< "$MANIFEST"
          while IFS= read -r l; do
            rest="${l#* }"
            [ "$(shasum -a 256 < "./${rest#* }" | cut -c1-64)" = "${l%% *}" ] || return 1
          done <<< "$MANIFEST"
        }
        """#
    }

    /// The files of a model folder on the source: with `archive` false a line „SHA256 SIZE PATH” per file on stdout
    /// (LMStudioManifest), otherwise the same files as a tar on stdout. Links, special files, unfinished downloads and
    /// names other than printable ASCII are refused. Read-only.
    public static func lmStudioModelFiles(folder: String, archive: Bool, studentUser: String) -> RemoteScript {
        lmStudioScript(studentUser, body: lmStudioModelFolder(folder) + "\n" + #"""
        if ! cmcr_model_enter; then echo "✘ Modelu $F nie ma na koncie $USER." >&2; exit 1; fi
        ODD="$(cmcr_model_odd)"
        if [ -n "$ODD" ]; then echo "✘ W folderze modelu $F jest dowiązanie symboliczne albo plik specjalny: $ODD – takiego modelu nie wysyłam." >&2; exit 1; fi
        L="$CMCR_LMS_T/files"
        find . -type f ! -name .DS_Store | sort > "$L"
        N="$(wc -l < "$L" | tr -d ' ')"
        if [ "$N" = 0 ] || [ "$N" -gt \#(LMStudioManifest.maxFiles) ]; then echo "✘ W folderze modelu $F jest $N plików – to nie wygląda na model." >&2; exit 1; fi
        while IFS= read -r P; do
          case "$P" in
            *[!\ -~]*|*\\*) echo "✘ Nietypowa nazwa pliku w folderze modelu $F – nie wysyłam." >&2; exit 1 ;;
            *.part|*/downloading_*) echo "✘ Model $F nie jest jeszcze pobrany do końca (${P#./}) – poczekaj na koniec pobierania w LM Studio." >&2; exit 1 ;;
          esac
          if [ ! -f "$P" ] || [ ! -r "$P" ]; then echo "✘ Nie można odczytać pliku modelu: ${P#./}" >&2; exit 1; fi
        done < "$L"
        if [ \#(archive ? 1 : 0) = 1 ]; then COPYFILE_DISABLE=1 tar -cf - -T "$L"; exit $?; fi
        while IFS= read -r P; do
          SUM="$(shasum -a 256 < "$P" | cut -c1-64)"
          printf '%s %s %s\n' "$SUM" "$(stat -f %z "$P")" "${P#./}"
        done < "$L"
        """#)
    }

    /// Whether the model is on this Mac: `model=already` (every file of the manifest with its size and checksum; other
    /// files may be there too), `model=different` (the folder holds something else) or `model=ready`. Read-only.
    public static func lmStudioModelCheck(folder: String, manifest: String, studentUser: String) -> RemoteScript {
        lmStudioScript(studentUser, body: lmStudioModelFolder(folder) + "\nMANIFEST=\(shQuote(manifest))\n" + #"""
        if ! cmcr_model_enter || [ -z "$(ls -A . | grep -vx .DS_Store)" ]; then echo "model=ready"; exit 0; fi
        if cmcr_model_same; then echo "model=already"; else echo "model=different"; fi
        """#)
    }

    /// Unpacks the tar of a model that follows the password on stdin (`bytes` long) for the student account: into a
    /// private folder in the models folder (same volume, hidden, so LM Studio does not list it), where the list of files,
    /// sizes and SHA-256 are compared with the manifest; only then it is renamed to WYDAWCA/MODEL. The archive comes
    /// from another student's Mac: it is unpacked as this Mac's student, and whatever is not in the manifest – a
    /// link, another file – refuses it. On any failure, and when the connection ends, the private folder is removed. An
    /// existing model is never overwritten (rename(2) onto a folder that is not empty fails).
    public static func lmStudioModelReceive(folder: String, manifest: String, bytes: Int64, studentUser: String) -> RemoteScript {
        lmStudioScript(studentUser, before: "CMCR_LMS_STDIN=/dev/stdin",
                       body: lmStudioModelFolder(folder) + "\nMANIFEST=\(shQuote(manifest)); BYTES=\(max(0, bytes))\n" + #"""
        umask 077
        trap '' PIPE    # the connection may be gone: messages then go nowhere, the clean-up still runs
        cmcr_pin_create "$MODELS"; RC=$?
        if [ $RC != 0 ]; then [ $RC = 2 ] || echo "✘ Nie można otworzyć ani utworzyć folderu modeli $MODELS." >&2; exit 1; fi
        # What a Mac switched off during an earlier transfer left behind.
        find . -maxdepth 1 -name '.cmcr-send-*' -type d -mmin +1440 -exec rm -rf {} + 2>/dev/null
        S="$(mktemp -d "$CMCR_PINNED/.cmcr-send-XXXXXX")" || { echo "✘ Nie można pisać w folderze modeli $MODELS." >&2; exit 1; }
        trap 'rm -rf "$CMCR_LMS_T" "$S"' EXIT
        trap 'exit 143' TERM INT
        head -c "$BYTES" 2>/dev/null | { COPYFILE_DISABLE=1 tar -xf - -C "$S" 2>"$CMCR_LMS_T/tar.err"; RC=$?; [ $RC = 0 ] && cat >/dev/null; exit $RC; }
        if [ ${PIPESTATUS[1]} != 0 ]; then
          echo "✘ Model nie dotarł w całości – niepełne pliki usunięto. $(tail -n 1 "$CMCR_LMS_T/tar.err" | cut -c1-200)" >&2; exit 1
        fi
        echo "→ Sprawdzanie sum SHA-256…"
        if ! ( cd "$S" && [ "$(find . -type f | sed 's|^\./||' | sort)" = "$(printf '%s\n' "$MANIFEST" | cut -d' ' -f3- | sort)" ] && cmcr_model_same ); then
          echo "✘ Pliki modelu różnią się od źródła (lista plików lub suma SHA-256) – usunięto je, model nie został dodany." >&2; exit 1
        fi
        find "$S" -type d -exec chmod 755 {} + && find "$S" -type f -exec chmod 644 {} +
        cmcr_walk "$PUB" create; RC=$?
        if [ $RC = 2 ]; then cmcr_walk_refusal "$MODELS/$PUB"; exit 1; fi
        if [ $RC != 0 ]; then echo "✘ Nie można utworzyć folderu $MODELS/$PUB." >&2; exit 1; fi
        chmod 755 . 2>/dev/null
        rm -f "./$REPO/.DS_Store" 2>/dev/null
        if ! perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$S" "./$REPO"; then
          echo "✘ W folderze $MODELS/$F pojawiło się w międzyczasie coś innego – niczego nie nadpisano." >&2
          cd .. && rmdir "./$PUB" 2>/dev/null
          exit 1
        fi
        echo "✔ Model $F jest na koncie $USER (sumy SHA-256 plików zgodne ze źródłem)."
        """#)
    }

    /// Makes `lms` usable for the student account: `lms bootstrap` from the app (when ~/.lmstudio/bin/lms is missing),
    /// then `lms daemon up` – LM Studio's service without a window.
    public static func lmStudioPrepare(studentUser: String) -> RemoteScript {
        let before = #"""
        if [ ! -d "$APPS/LM Studio.app" ]; then
          echo "✘ Brak LM Studio w $APPS – zainstaluj je najpierw (Instalacja › Homebrew: lm-studio, jako aplikacja)." >&2; exit 2
        fi
        CMCR_LMS_BUNDLED="$(find "$APPS/LM Studio.app/Contents/Resources" -maxdepth 4 -type f -name lms -perm -u+x 2>/dev/null | head -n 1)"
        """#
        let body = #"""
        if [ ! -x "$LMS" ]; then
          if [ -z "${CMCR_LMS_BUNDLED:-}" ]; then
            echo "✘ W LM Studio.app nie ma lms – uruchom raz LM Studio na koncie $USER." >&2; exit 1
          fi
          echo "→ lms bootstrap (konto $USER)"
          cmcr_t 120 "$CMCR_LMS_BUNDLED" bootstrap 2>&1 | cmcr_lms_clean | tail -n 4
          if [ ! -x "$LMS" ]; then echo "✘ lms bootstrap nie utworzył $LMS – uruchom raz LM Studio na koncie $USER." >&2; exit 1; fi
        fi
        echo "→ lms daemon up (konto $USER)"
        OUT="$(cmcr_t 120 "$LMS" daemon up 2>&1)"; RC=$?
        printf '%s\n' "$OUT" | cmcr_lms_clean | tail -n 4
        if [ $RC != 0 ]; then
          echo "✘ Nie udało się uruchomić usługi LM Studio (lms daemon up, kod $RC). Starsze wersje LM Studio trzeba raz uruchomić na koncie $USER albo zaktualizować." >&2
          exit 1
        fi
        echo "✔ LM Studio gotowe na koncie $USER."
        """#
        return lmStudioScript(studentUser, before: before, body: body)
    }
}

extension ScriptCatalog {
    /// LM Studio's scripts for `cmcrctl selftest` (ScriptCatalog.samples).
    static var lmStudioSamples: [Sample] {
        let a = awkward
        let ref = (try? LMStudioModelRef("qwen/qwen3-4b", quantization: "q4_k_m")) ?? (try! LMStudioModelRef("x"))
        let hf = (try? LMStudioModelRef("https://huggingface.co/lmstudio-community/Qwen3-4B-GGUF")) ?? ref
        return [
            Sample(name: "lmStudioStatus", script: Scripts.lmStudioStatus(studentUser: a)),
            Sample(name: "lmStudioGet", script: Scripts.lmStudioGet(ref, sizeBytes: 2_500_000_000, studentUser: a)),
            Sample(name: "lmStudioGet(hf)", script: Scripts.lmStudioGet(hf, sizeBytes: nil, studentUser: "student")),
            Sample(name: "lmStudioLoad", script: Scripts.lmStudioLoad(ref, context: 8192, gpu: .ratio(0.5), studentUser: a)),
            Sample(name: "lmStudioUnload", script: Scripts.lmStudioUnload(studentUser: a)),
            Sample(name: "lmStudioServer(start)", script: Scripts.lmStudioServer(start: true, port: 1234, studentUser: a)),
            Sample(name: "lmStudioServer(stop)", script: Scripts.lmStudioServer(start: false, port: 1234, studentUser: a)),
            Sample(name: "lmStudioDelete", script: Scripts.lmStudioDelete(folder: "lmstudio-community/Qwen3-4B-GGUF", dryRun: false,
                                                                          studentUser: a)),
            Sample(name: "lmStudioDelete(dryRun)", script: Scripts.lmStudioDelete(folder: a, dryRun: true, studentUser: "student")),
            Sample(name: "lmStudioModelFiles", script: Scripts.lmStudioModelFiles(folder: a, archive: false, studentUser: a)),
            Sample(name: "lmStudioModelFiles(archive)", script: Scripts.lmStudioModelFiles(folder: "pub/M", archive: true, studentUser: "student")),
            Sample(name: "lmStudioModelCheck", script: Scripts.lmStudioModelCheck(folder: a, manifest: a, studentUser: a)),
            Sample(name: "lmStudioModelReceive", script: Scripts.lmStudioModelReceive(folder: "pub/M", manifest: a, bytes: 10_240, studentUser: a)),
            Sample(name: "lmStudioPrepare", script: Scripts.lmStudioPrepare(studentUser: a)),
        ]
    }
}
