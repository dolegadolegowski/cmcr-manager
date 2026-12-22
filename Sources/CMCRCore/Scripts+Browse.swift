import Foundation

/// Exit codes of the remote file browser scripts (stderr also carries a `CMCR:<CODE>` marker line).
public enum BrowseCode {
    public static let notFound: Int32 = 61
    public static let notDirectory: Int32 = 62
    public static let accessDenied: Int32 = 63
    /// macOS privacy protection (TCC) blocked the folder: remote users need "Full Disk Access".
    public static let privacyDenied: Int32 = 64
    public static let refused: Int32 = 65
    public static let exists: Int32 = 66
}

/// A file of a "Zbierz prace" copy, used to delete exactly what was collected.
public struct CollectedFile: Equatable, Sendable {
    /// Relative to the collected folder.
    public var path: String
    /// Whole seconds since 1970, as `stat -f %m` prints it.
    public var modified: Int
    public var size: Int64
    public var isLink: Bool

    public init(path: String, modified: Int, size: Int64, isLink: Bool = false) {
        self.path = path
        self.modified = modified
        self.size = size
        self.isLink = isLink
    }
}

/// What a collection copied, read from the local copy in one walk: the files (with the size and time they were
/// collected with) for the cleanup, the folders (deepest first) and the totals for the summary.
public struct CollectManifest: Equatable, Sendable {
    /// Grouped by folder (the files of one folder next to each other), so the cleanup visits each folder once.
    public var files: [CollectedFile]
    public var folders: [String]
    /// Regular files without `.DS_Store` (what the teacher counts as work).
    public var fileCount: Int
    public var bytes: Int64

    public init(files: [CollectedFile] = [], folders: [String] = [], fileCount: Int = 0, bytes: Int64 = 0) {
        self.files = files
        self.folders = folders
        self.fileCount = fileCount
        self.bytes = bytes
    }
}

/// What `Operations.collectDetailed` did: the result, the local copy and what it holds (nil when nothing was
/// collected).
public struct CollectOutcome: Sendable {
    public var result: CommandResult
    public var folder: URL?
    public var manifest: CollectManifest?

    public init(result: CommandResult, folder: URL? = nil, manifest: CollectManifest? = nil) {
        self.result = result
        self.folder = folder
        self.manifest = manifest
    }

    /// Why nothing was collected: the connection problem, or the last line the script or this Mac reported („Brak
    /// folderu: …”, no space left) instead of a bare exit code.
    public var problem: String {
        let text = SSH.diagnose(result).1
        guard text.hasPrefix("Polecenie zakończone") else { return text }
        let last = result.stderrText.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }
        return last.map { $0.trimmingCharacters(in: .whitespaces) } ?? text
    }
}

/// The lists `Scripts.removeCollected` hands to the iMac: the folders it enters (`dirs`, "" = the collected folder
/// itself), each file as the index of its folder, its name, its time ("L" for a link) and size – a folder's files
/// next to each other, so each folder is entered once – and the folders to remove as parent index and name (in
/// the given order, deepest first).
struct CleanupTables: Equatable {
    var dirs: [String] = []
    var fileDirs: [String] = [], fileNames: [String] = [], fileTimes: [String] = [], fileSizes: [String] = []
    var folderDirs: [String] = [], folderNames: [String] = []

    init(files: [CollectedFile], folders: [String]) {
        var dirIndex: [String: Int] = [:]
        func index(_ dir: String) -> String {
            if let i = dirIndex[dir] { return String(i) }
            dirIndex[dir] = dirs.count
            dirs.append(dir)
            return String(dirs.count - 1)
        }
        var order: [String] = []
        var byDir: [String: [CollectedFile]] = [:]
        for f in files {
            let d = Self.split(f.path).dir
            if byDir[d] == nil { order.append(d) }
            byDir[d, default: []].append(f)
        }
        for d in order {
            let i = index(d)
            for f in byDir[d] ?? [] {
                fileDirs.append(i)
                fileNames.append(Self.split(f.path).base)
                fileTimes.append(f.isLink ? "L" : String(f.modified))
                fileSizes.append(String(f.size))
            }
        }
        for folder in folders {
            let (d, b) = Self.split(folder)
            folderDirs.append(index(d))
            folderNames.append(b)
        }
    }

    static func split(_ path: String) -> (dir: String, base: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }
}

/// Remote side of the file browser: listing, new folder, rename, delete and download.
public extension Scripts {

    /// Shell helpers shared by the browser scripts.
    ///
    /// - `cmcr_resolve PATH` – resolves `{console}` and a leading `~` (administrator's home) into `$CMCR_PATH`;
    ///   fails with exit code 3 when `{console}` is used while nobody is logged in.
    /// - `cmcr_guard_item PATH` – changes into the parent folder (symlinks resolved), sets `$CMCR_REAL` (canonical
    ///   path) and `$CMCR_BASE` (name), and refuses anything outside account folders, /tmp and external volumes,
    ///   as well as Library, dot-files directly in a home folder and the standard folders (Desktop, Documents…)
    ///   themselves. The parent is entered one folder at a time (`cmcr_walk`): never through a link a user planted
    ///   (only root's own links in root's folders, such as /tmp, are followed) and never into a folder swapped
    ///   meanwhile. With `$CMCR_JAIL` set (removeCollected), PATH is relative to that pinned folder, which is
    ///   re-entered by its device:inode (`$CMCR_JAIL_ID`) first, and the parent must lie inside it. Callers act
    ///   on `./$CMCR_BASE`, so a folder swapped for a symlink after the check cannot redirect them.
    internal static let browseLibrary = #"""
    CMCR_JAIL=""; CMCR_JAIL_ID=""
    cmcr_admin_home() {
      if [ "$EUID" -eq 0 ] && [ -n "$SUDO_USER" ]; then
        local h
        h="$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p')"
        if [ -n "$h" ]; then printf '%s' "$h"; return; fi
      fi
      printf '%s' "$HOME"
    }
    cmcr_resolve() {
      CMCR_PATH="$1"
      case "$CMCR_PATH" in *'{console}'*)
        if [ -z "$CONSOLE_USER" ]; then
          echo "CMCR:NO_CONSOLE" >&2
          echo "Nikt nie jest zalogowany – folder zalogowanego użytkownika jest niedostępny." >&2
          return 3
        fi
        CMCR_PATH="${CMCR_PATH//\{console\}/$CONSOLE_USER}" ;;
      esac
      case "$CMCR_PATH" in "~"|"~/"*) CMCR_PATH="$(cmcr_admin_home)${CMCR_PATH#\~}" ;; esac
      while [ "${CMCR_PATH%/}" != "$CMCR_PATH" ]; do CMCR_PATH="${CMCR_PATH%/}"; done
      [ -n "$CMCR_PATH" ] || CMCR_PATH="/"
      case "$CMCR_PATH" in
        /*) ;;
        *) echo "CMCR:REFUSED" >&2; echo "Odmowa: ścieżka musi zaczynać się od / (podano: $CMCR_PATH)" >&2; return 65 ;;
      esac
    }
    cmcr_refuse() { echo "CMCR:REFUSED" >&2; echo "Odmowa: $1" >&2; return 65; }
    cmcr_privacy() {
      echo "CMCR:PRIVACY" >&2
      echo "macOS blokuje dostęp do $1 (ochrona prywatności) – włącz „Daj użytkownikom zdalnym pełny dostęp do dysku” (Ustawienia systemowe › Ogólne › Udostępnianie › ⓘ przy „Zdalne logowanie”)." >&2
      exit 64
    }
    cmcr_guard_item() {
      local p="$1" base parent real
      base="${p##*/}"; parent="${p%/*}"
      [ "$parent" = "$p" ] && parent="."
      [ -n "$parent" ] || parent="/"
      case "$base" in ""|.|..) cmcr_refuse "niepoprawna ścieżka: $p"; return ;; esac
      if [ -n "$CMCR_JAIL" ]; then
        # removeCollected: back into exactly the folder that was checked, whatever its path leads to now.
        if ! cd -P -- "$CMCR_JAIL" 2>/dev/null || [ "$(stat -f %d:%i .)" != "$CMCR_JAIL_ID" ]; then
          cd /; cmcr_refuse "folder $CMCR_JAIL został podmieniony w trakcie usuwania (dowiązanie symboliczne)"; return
        fi
      fi
      # The item itself may be a link (deleting it removes only the link); the folders leading to it may not,
      # unless root owns the link and its folder (/tmp, /Volumes/Macintosh HD).
      cmcr_walk "$parent"
      case $? in
        0) ;;
        2) echo "CMCR:REFUSED" >&2; cmcr_walk_refusal "$parent"; return 65 ;;
        *)
          if [ -z "$CMCR_JAIL" ] && [ -d "$parent" ]; then
            echo "CMCR:DENIED" >&2; echo "Brak dostępu do folderu: $parent" >&2; return 63
          fi
          echo "CMCR:NOT_FOUND" >&2; echo "Folder nie istnieje: $parent" >&2; return 61 ;;
      esac
      real="$(/bin/pwd -P)"
      if [ -n "$CMCR_JAIL" ]; then
        case "$real/" in
          "$CMCR_JAIL"/*) ;;
          *) cmcr_refuse "$p prowadzi poza folder $CMCR_JAIL (podmienione dowiązanie?)"; return ;;
        esac
      fi
      [ "$real" = "/" ] && real=""
      CMCR_REAL="$real/$base"
      CMCR_BASE="$base"
      cmcr_item_verdict "$CMCR_REAL"
    }
    # cmcr_item_verdict REAL – whether the item at canonical path REAL may be deleted or renamed: only inside account
    # folders, /tmp and external volumes, never Library, a dot-file directly in a home folder or a standard folder
    # itself. Builtins only (no process), so removeCollected can check every file of a folder cheaply.
    cmcr_item_verdict() {
      local verdict="" sub
      # The disk ignores letter case (/Users/x/LIBRARY is ~/Library), and so must the checks.
      shopt -s nocasematch
      case "$1" in
        /Users/*/?*|/private/tmp/?*|/Volumes/*/?*) ;;
        *) verdict=outside ;;
      esac
      case "$verdict$1" in /Users/*)
        sub="${1#/*/*/}"
        case "$sub" in
          Library|Library/*|.*) verdict=library ;;
          Desktop|Documents|Downloads|Movies|Music|Pictures|Public|Applications|Sites) verdict=standard ;;
        esac ;;
      esac
      shopt -u nocasematch
      case "$verdict" in
        outside) cmcr_refuse "usuwać i zmieniać nazwy można tylko w folderach kont (/Users/…), w /tmp i na dyskach zewnętrznych – $1"; return ;;
        library) cmcr_refuse "folder chroniony (Library lub plik ukryty w katalogu domowym) – $1"; return ;;
        standard) cmcr_refuse "nie można usunąć ani przemianować standardowego folderu konta – $1"; return ;;
      esac
      return 0
    }
    """#

    private static func browseScript(_ body: String, asRoot: Bool) -> RemoteScript {
        RemoteScript(browseLibrary + "\n" + body, asRoot: asRoot)
    }

    private static func shArray(_ values: [String]) -> String {
        "(" + values.map(shQuote).joined(separator: " ") + ")"
    }

    /// `shArray` for numbers (and the "L" of a link): they need no quotes, which keeps large file lists short.
    /// Anything else is quoted after all.
    static func plainArray(_ values: [String]) -> String {
        "(" + values.map { v in
            !v.isEmpty && v.utf8.allSatisfy { (0x30...0x39).contains($0) || $0 == 0x4C } ? v : shQuote(v)
        }.joined(separator: " ") + ")"
    }

    /// Lists one remote folder as a NUL-separated record stream (see `Parsers.remoteListing`).
    ///
    /// Names travel verbatim (spaces, newlines, any Unicode), the metadata of all entries comes from a single
    /// `stat` call, so even large folders cost only a few processes.
    static func listDirectory(_ path: String, asRoot: Bool, limit: Int = 5000) -> RemoteScript {
        browseScript(#"""
        cmcr_resolve \#(shQuote(path)) || exit $?
        DIR="$CMCR_PATH"
        if [ ! -e "$DIR" ]; then echo "CMCR:NOT_FOUND" >&2; echo "Folder nie istnieje: $DIR" >&2; exit 61; fi
        if [ ! -d "$DIR" ]; then echo "CMCR:NOT_DIR" >&2; echo "To nie jest folder: $DIR" >&2; exit 62; fi
        if ! cd "$DIR" 2>"$CMCR_TMP/cd.err"; then
          grep -q "Operation not permitted" "$CMCR_TMP/cd.err" && cmcr_privacy "$DIR"
          echo "CMCR:DENIED" >&2; echo "Brak dostępu do folderu: $DIR" >&2; exit 63
        fi
        N=0
        while IFS= read -r -d '' f; do P[N]="$f"; N=$((N + 1)); done < <(find . -mindepth 1 -maxdepth 1 -print0 2>"$CMCR_TMP/find.err")
        if [ "$N" -eq 0 ] && [ -s "$CMCR_TMP/find.err" ]; then
          grep -q "Operation not permitted" "$CMCR_TMP/find.err" && cmcr_privacy "$DIR"
          echo "CMCR:DENIED" >&2; echo "Brak dostępu do folderu: $DIR" >&2; exit 63
        fi
        TOTAL=$N
        LIMIT=\#(max(1, limit))
        if [ "$N" -gt "$LIMIT" ]; then P=("${P[@]:0:$LIMIT}"); N=$LIMIT; fi
        A=(. "${P[@]}")
        FMT=$'%HT\t%z\t%m\t%Su\t%Sg\t%Lp\t%Sf'
        K=0
        while IFS=$'\t' read -r a b c d e g h; do
          T[K]="$a"; S[K]="$b"; MT[K]="$c"; O[K]="$d"; G[K]="$e"; MO[K]="$g"; FL[K]="$h"; K=$((K + 1))
        done < <(stat -f "$FMT" "${A[@]}" 2>/dev/null)
        if [ "$K" -ne "${#A[@]}" ]; then
          # An entry vanished between find and stat: one stat per entry keeps names and metadata paired.
          B=(); K=0
          for f in "${A[@]}"; do
            line="$(stat -f "$FMT" "$f" 2>/dev/null)" || continue
            IFS=$'\t' read -r a b c d e g h <<< "$line"
            B[K]="$f"; T[K]="$a"; S[K]="$b"; MT[K]="$c"; O[K]="$d"; G[K]="$e"; MO[K]="$g"; FL[K]="$h"; K=$((K + 1))
          done
          A=("${B[@]}")
        fi
        W=0; [ -w . ] && W=1
        printf 'CMCR-LISTING\0%s\0' 1
        printf 'PATH\0%s\0' "$DIR"
        printf 'REAL\0%s\0' "$(pwd -P)"
        printf 'WRITABLE\0%s\0' "$W"
        printf 'USER\0%s\0' "$CMCR_ADMIN_USER"
        printf 'EUID\0%s\0' "$EUID"
        printf 'CONSOLE\0%s\0' "$CONSOLE_USER"
        printf 'HOME\0%s\0' "$(cmcr_admin_home)"
        printf 'TOTAL\0%s\0' "$TOTAL"
        i=0
        while [ "$i" -lt "${#A[@]}" ]; do
          f="${A[$i]}"
          if [ "$f" = . ]; then
            printf 'SELF\0%s\0%s\0%s\0' "${O[$i]}" "${G[$i]}" "${MO[$i]}"
          else
            target=""; isdir=0
            [ -d "$f" ] && isdir=1
            [ "${T[$i]}" = "Symbolic Link" ] && target="$(readlink "$f")"
            printf 'ENTRY\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0' "${T[$i]}" "${S[$i]}" "${MT[$i]}" \
              "${O[$i]}" "${G[$i]}" "${MO[$i]}" "${FL[$i]}" "$isdir" "${f#./}" "$target"
          fi
          i=$((i + 1))
        done
        printf 'END\0'
        """#, asRoot: asRoot)
    }

    /// Creates a folder. As root the new folder gets the owner of the folder it is created in, so a folder made
    /// in a student's Desktop belongs to the student. `intermediate` behaves like `mkdir -p`.
    static func makeDirectory(_ path: String, asRoot: Bool, intermediate: Bool = false) -> RemoteScript {
        browseScript(#"""
        cmcr_resolve \#(shQuote(path)) || exit $?
        NEW="$CMCR_PATH"
        NAME="${NEW##*/}"
        case "$NAME" in ""|.|..) cmcr_refuse "niepoprawna nazwa folderu: $NEW"; exit $? ;; esac
        if [ -e "$NEW" ] || [ -L "$NEW" ]; then
          if [ \#(intermediate ? 1 : 0) = 1 ] && [ -d "$NEW" ]; then echo "Folder już istnieje: $NEW"; exit 0; fi
          echo "CMCR:EXISTS" >&2; echo "Element o tej nazwie już istnieje: $NEW" >&2; exit 66
        fi
        TOP="$NEW"; PARENT="${TOP%/*}"; [ -n "$PARENT" ] || PARENT="/"
        if [ \#(intermediate ? 1 : 0) = 1 ]; then
          while [ ! -e "$PARENT" ] && [ ! -L "$PARENT" ]; do TOP="$PARENT"; PARENT="${TOP%/*}"; [ -n "$PARENT" ] || PARENT="/"; done
        elif [ ! -d "$PARENT" ]; then
          echo "CMCR:NOT_FOUND" >&2; echo "Folder nie istnieje: $PARENT" >&2; exit 61
        fi
        if [ \#(asRoot ? 1 : 0) = 1 ]; then
          # As root: into the deepest existing folder one folder at a time, never through a link a user planted
          # (cmcr_walk), then the new folders one at a time from inside their parent, owned like that folder. A
          # name the user takes meanwhile with a link is refused, not followed (chown would hand over its target).
          cmcr_walk "$PARENT"
          case $? in
            0) ;;
            2) echo "CMCR:REFUSED" >&2; cmcr_walk_refusal "$PARENT"; exit 65 ;;
            *) echo "CMCR:DENIED" >&2; echo "Brak dostępu do folderu: $PARENT" >&2; exit 63 ;;
          esac
          OWN="$(stat -f '%Su:%Sg' . 2>/dev/null)"
          REST="${NEW#"$PARENT"}"; REST="${REST#/}"
          if [ \#(intermediate ? 1 : 0) = 0 ] && { [ -e "./$REST" ] || [ -L "./$REST" ]; }; then
            echo "CMCR:EXISTS" >&2; echo "Element o tej nazwie już istnieje: $NEW" >&2; exit 66
          fi
          cmcr_walk "$REST" create "$OWN"
          case $? in
            0) ;;
            2) echo "CMCR:REFUSED" >&2; cmcr_walk_refusal "$NEW"; exit 65 ;;
            *) echo "✘ Nie można utworzyć folderu $NEW" >&2; exit 1 ;;
          esac
        elif [ \#(intermediate ? 1 : 0) = 1 ]; then
          mkdir -p "$NEW" || { echo "✘ Nie można utworzyć folderu $NEW" >&2; exit 1; }
        else
          mkdir "$NEW" || { echo "✘ Nie można utworzyć folderu $NEW" >&2; exit 1; }
        fi
        echo "✔ Utworzono folder $NEW"
        """#, asRoot: asRoot)
    }

    /// Renames an item inside its folder (no overwriting, same safety rules as deleting).
    static func renameItem(_ path: String, to newName: String, asRoot: Bool) -> RemoteScript {
        browseScript(#"""
        NEWNAME=\#(shQuote(newName))
        case "$NEWNAME" in ""|.|..|*/*) cmcr_refuse "niepoprawna nowa nazwa: $NEWNAME"; exit $? ;; esac
        cmcr_resolve \#(shQuote(path)) || exit $?
        cmcr_guard_item "$CMCR_PATH" || exit $?
        OLDNAME="$CMCR_BASE"; OLDREAL="$CMCR_REAL"
        cmcr_guard_item "${CMCR_REAL%/*}/$NEWNAME" || exit $?
        SRC="./$OLDNAME"; DST="./$NEWNAME"
        if [ ! -e "$SRC" ] && [ ! -L "$SRC" ]; then echo "CMCR:NOT_FOUND" >&2; echo "Nie znaleziono: $OLDREAL" >&2; exit 61; fi
        if [ "$(stat -f '%d:%i' "$SRC")" = "$(stat -f '%d:%i' "$DST" 2>/dev/null)" ]; then
          # The same directory entry: only the letter case changes (mv -n would silently do nothing). -h: a link
          # planted at the new name meanwhile is replaced, never followed into another folder.
          mv -h "$SRC" "$DST" || { echo "✘ Nie udało się zmienić nazwy $OLDREAL" >&2; exit 1; }
        else
          if [ -e "$DST" ] || [ -L "$DST" ]; then
            echo "CMCR:EXISTS" >&2; echo "Element o nazwie „${NEWNAME}” już istnieje." >&2; exit 66
          fi
          # -h: the student owns this folder and may plant a link at the new name after the check above; mv must
          # not follow it and move the item, as root, into the linked folder (-n then refuses to replace the link).
          mv -hn "$SRC" "$DST" || { echo "✘ Nie udało się zmienić nazwy $OLDREAL" >&2; exit 1; }
          if [ -e "$SRC" ] || [ -L "$SRC" ]; then
            echo "CMCR:EXISTS" >&2; echo "Element o nazwie „${NEWNAME}” już istnieje." >&2; exit 66
          fi
        fi
        echo "✔ Zmieniono nazwę: $OLDNAME → $NEWNAME"
        """#, asRoot: asRoot)
    }

    /// Permanently deletes items (files, folders, links – never the target of a link).
    /// `dryRun` only reports what the safety rules would allow.
    static func deleteItems(_ paths: [String], asRoot: Bool, dryRun: Bool = false) -> RemoteScript {
        browseScript(#"""
        ITEMS=\#(shArray(paths))
        RC=0
        for it in "${ITEMS[@]}"; do
          cmcr_resolve "$it" || { RC=$?; continue; }
          cmcr_guard_item "$CMCR_PATH" || { RC=$?; continue; }
          if [ ! -e "./$CMCR_BASE" ] && [ ! -L "./$CMCR_BASE" ]; then echo "Brak (już usunięto?): $CMCR_REAL"; continue; fi
          if [ \#(dryRun ? 1 : 0) = 1 ]; then echo "Zostałoby usunięte: $CMCR_REAL"; continue; fi
          if rm -rf "./$CMCR_BASE"; then echo "✔ Usunięto $CMCR_REAL"; else echo "✘ Nie udało się usunąć $CMCR_REAL" >&2; RC=1; fi
        done
        exit $RC
        """#, asRoot: asRoot)
    }

    /// Streams the selected items of one folder as a tar archive to stdout (download transport).
    static func archiveItems(in folder: String, names: [String], asRoot: Bool) -> RemoteScript {
        browseScript(#"""
        cmcr_resolve \#(shQuote(folder)) || exit $?
        DIR="$CMCR_PATH"
        [ -d "$DIR" ] || { echo "CMCR:NOT_FOUND" >&2; echo "Folder nie istnieje: $DIR" >&2; exit 61; }
        cd "$DIR" 2>/dev/null || { echo "CMCR:DENIED" >&2; echo "Brak dostępu do folderu: $DIR" >&2; exit 63; }
        NAMES=\#(shArray(names))
        ARGS=()
        for n in "${NAMES[@]}"; do
          case "$n" in ""|.|..|*/*) echo "Pominięto niepoprawną nazwę: $n" >&2; continue ;; esac
          if [ -e "./$n" ] || [ -L "./$n" ]; then ARGS[${#ARGS[@]}]="./$n"; else echo "Nie znaleziono: $n" >&2; fi
        done
        [ "${#ARGS[@]}" -gt 0 ] || { echo "CMCR:NOT_FOUND" >&2; echo "Nie znaleziono wybranych elementów." >&2; exit 61; }
        COPYFILE_DISABLE=1 tar -cf - "${ARGS[@]}"
        """#, asRoot: asRoot)
    }

    /// After "Zbierz prace": deletes the collected files from `source` that are still exactly as collected (same
    /// size and modification time as the copy), then removes the listed folders if they became empty. Work saved
    /// or changed after the collection stays on the Mac. Paths are relative to `source`. Nothing is deleted
    /// through a link a user planted, or outside `source`.
    ///
    /// The work is done one folder at a time, not one file at a time: each folder is entered once from the pinned
    /// `source` (by device:inode, then `cmcr_walk`, then `/bin/pwd -P` must lie inside it), its files are checked
    /// with builtins and one `stat` per batch of at most 200, and the unchanged ones go in one `rm`. Every name is
    /// used as `./name` inside the folder the shell is in, so a folder swapped for a link meanwhile cannot redirect
    /// anything. A name with a newline (which the batched `stat` output cannot carry) is checked on its own.
    /// With `progress` (files already done in earlier parts, all files), `CMCR-PROGRESS <done> <total>` lines
    /// on stdout report the progress (`ProgressLineFilter` takes them out of the log).
    static func removeCollected(in source: String, files: [CollectedFile], folders: [String], asRoot: Bool,
                                progress: (done: Int, total: Int)? = nil) -> RemoteScript {
        let t = CleanupTables(files: files, folders: folders)
        let p0 = progress?.done ?? 0, pt = progress?.total ?? 0
        return browseScript(#"""
        cmcr_resolve \#(shQuote(source)) || exit $?
        SRC="$CMCR_PATH"
        [ -d "$SRC" ] || { echo "CMCR:NOT_FOUND" >&2; echo "Folder nie istnieje: $SRC" >&2; exit 61; }
        # Runs as root on the student's folder: the folder itself must not be a planted link, and every file is
        # deleted only from inside it (a collected subfolder swapped for a link afterwards is skipped).
        cmcr_pin_dir "$SRC"; X=$?
        case $X in
          0) ;;
          2) echo "CMCR:REFUSED" >&2; exit 65 ;;
          *) echo "CMCR:DENIED" >&2; echo "Brak dostępu do folderu: $SRC" >&2; exit 63 ;;
        esac
        # From here on the paths are relative to the pinned folder, which is re-entered by device:inode each time.
        CMCR_JAIL="$CMCR_PINNED"; CMCR_JAIL_ID="$CMCR_PINNED_ID"
        # cmcr_enter_collected REL – into folder REL of the collected folder ("" = the folder itself), as
        # cmcr_guard_item enters an item's parent: never through a user's link or a swapped folder, never outside.
        cmcr_enter_collected() {
          local real
          if ! cd -P -- "$CMCR_JAIL" 2>/dev/null || [ "$(stat -f %d:%i .)" != "$CMCR_JAIL_ID" ]; then
            cd /; cmcr_refuse "folder $CMCR_JAIL został podmieniony w trakcie usuwania (dowiązanie symboliczne)"; return
          fi
          if [ -n "$1" ]; then
            case "/$1/" in */../*|*/./*|*//*) cd /; cmcr_refuse "niepoprawna ścieżka: $1"; return ;; esac
            cmcr_walk "$1"
            case $? in
              0) ;;
              2) echo "CMCR:REFUSED" >&2; cmcr_walk_refusal "$1"; return 65 ;;
              *) echo "CMCR:NOT_FOUND" >&2; echo "Folder nie istnieje: $1" >&2; return 61 ;;
            esac
          fi
          real="$(/bin/pwd -P)"
          case "$real/" in
            "$CMCR_JAIL"/*) ;;
            *) cd /; cmcr_refuse "$1 prowadzi poza folder $CMCR_JAIL (podmienione dowiązanie?)"; return ;;
          esac
          [ "$real" = "/" ] && real=""
          CMCR_DIR_REAL="$real"
        }
        D=\#(shArray(t.dirs))
        FD=\#(plainArray(t.fileDirs))
        FN=\#(shArray(t.fileNames))
        M=\#(plainArray(t.fileTimes))
        Z=\#(plainArray(t.fileSizes))
        RD=\#(plainArray(t.folderDirs))
        RN=\#(shArray(t.folderNames))
        P0=\#(p0); PT=\#(pt)
        NL=$'\n'
        DEL=0; KEPT=0; RC=0; DONE=0; NEXT=500
        C=(); CM=(); CZ=(); RMS=()
        # Checks the batched candidates (C, expected times CM and sizes CZ) with one stat, then deletes the unchanged
        # ones and the collected links (RMS) with one rm. stat prints one line per file that still exists, in order;
        # a file that is no longer a regular file (first letter of the mode not "-") is left alone.
        cmcr_flush() {
          local out line st t z name j=0
          if [ ${#C[@]} -gt 0 ]; then
            out="$(stat -f '%Sp %m %z %N' -- "${C[@]}" 2>/dev/null)"
            while [ -n "$out" ]; do
              line="${out%%"$NL"*}"
              if [ "$line" = "$out" ]; then out=""; else out="${out#*"$NL"}"; fi
              st="${line%% *}"; line="${line#* }"; t="${line%% *}"; line="${line#* }"; z="${line%% *}"; name="${line#* }"
              while [ "$j" -lt ${#C[@]} ] && [ "${C[$j]}" != "$name" ]; do j=$((j + 1)); done
              [ "$j" -lt ${#C[@]} ] || break
              case "$st" in
                -*) if [ "$t" = "${CM[$j]}" ] && [ "$z" = "${CZ[$j]}" ]; then RMS[${#RMS[@]}]="$name"
                    else echo "Zachowano (zmieniony po zebraniu): ${REL:+$REL/}${name#./}"; KEPT=$((KEPT + 1)); fi ;;
              esac
              j=$((j + 1))
            done
          fi
          if [ ${#RMS[@]} -gt 0 ]; then
            if rm -f -- "${RMS[@]}" 2>/dev/null; then
              DEL=$((DEL + ${#RMS[@]}))
            else
              for name in "${RMS[@]}"; do
                if [ -e "$name" ] || [ -L "$name" ]; then echo "✘ Nie udało się usunąć $CMCR_DIR_REAL/${name#./}" >&2; RC=1
                else DEL=$((DEL + 1)); fi
              done
            fi
          fi
          C=(); CM=(); CZ=(); RMS=()
        }
        i=0; N=${#FD[@]}; d=0
        while [ "$i" -lt "$N" ]; do
          d="${FD[$i]}"; REL="${D[$d]}"; first=$i
          while [ "$i" -lt "$N" ] && [ "${FD[$i]}" = "$d" ]; do i=$((i + 1)); done
          cmcr_enter_collected "$REL" || { RC=$?; DONE=$((DONE + i - first)); continue; }
          k=$first
          while [ "$k" -lt "$i" ]; do
            b="${FN[$k]}"; t="${M[$k]}"; z="${Z[$k]}"; k=$((k + 1)); DONE=$((DONE + 1))
            case "$b" in ""|.|..|*/*) echo "Pominięto niepoprawną ścieżkę: ${REL:+$REL/}$b" >&2; continue ;; esac
            cmcr_item_verdict "$CMCR_DIR_REAL/$b" || { RC=$?; continue; }
            f="./$b"
            if [ "$t" = L ]; then
              [ -L "$f" ] && RMS[${#RMS[@]}]="$f"
            elif [ -f "$f" ] && [ ! -L "$f" ]; then
              case "$b" in
                *"$NL"*)
                  # A newline would split the batched stat output: this file is checked on its own.
                  set -- $(stat -f '%Sp %m %z' -- "$f" 2>/dev/null)
                  case "${1:-}" in
                    -*) if [ "${2:-}" = "$t" ] && [ "${3:-}" = "$z" ]; then RMS[${#RMS[@]}]="$f"
                        else echo "Zachowano (zmieniony po zebraniu): ${REL:+$REL/}$b"; KEPT=$((KEPT + 1)); fi ;;
                  esac ;;
                *) C[${#C[@]}]="$f"; CM[${#CM[@]}]="$t"; CZ[${#CZ[@]}]="$z" ;;
              esac
            fi
            [ ${#C[@]} -lt 200 ] || cmcr_flush
            if [ "$DONE" -ge "$NEXT" ]; then
              cmcr_flush
              [ "$PT" -eq 0 ] || echo "CMCR-PROGRESS $((P0 + DONE)) $PT"
              NEXT=$((DONE + 500))
            fi
          done
          cmcr_flush
        done
        # Emptied folders, deepest first, from inside their parent (a folder that still holds anything stays).
        j=0
        while [ "$j" -lt ${#RN[@]} ]; do
          pd="${RD[$j]}"; first=$j
          while [ "$j" -lt ${#RN[@]} ] && [ "${RD[$j]}" = "$pd" ]; do j=$((j + 1)); done
          cmcr_enter_collected "${D[$pd]}" 2>/dev/null || continue
          RMS=()
          k=$first
          while [ "$k" -lt "$j" ]; do
            b="${RN[$k]}"; k=$((k + 1))
            case "$b" in ""|.|..|*/*) continue ;; esac
            cmcr_item_verdict "$CMCR_DIR_REAL/$b" 2>/dev/null || continue
            [ -d "./$b" ] && [ ! -L "./$b" ] && RMS[${#RMS[@]}]="./$b"
          done
          [ ${#RMS[@]} -eq 0 ] || rmdir -- "${RMS[@]}" 2>/dev/null
          RMS=()
        done
        cd /
        [ "$PT" -eq 0 ] || echo "CMCR-PROGRESS $((P0 + DONE)) $PT"
        echo "✔ Usunięto z $SRC plików: $DEL"
        [ "$KEPT" -eq 0 ] || echo "Pozostawiono plików zmienionych w międzyczasie: $KEPT"
        exit $RC
        """#, asRoot: asRoot)
    }

    /// Reports whether a folder exists: prints `CMCR-FOLDER yes|no|file|unknown` (unknown: no permission to look).
    static func folderPresence(_ path: String, asRoot: Bool) -> RemoteScript {
        browseScript(#"""
        cmcr_resolve \#(shQuote(path)) || exit $?
        P="$CMCR_PATH"
        if [ -d "$P" ]; then echo "CMCR-FOLDER yes"
        elif [ -e "$P" ]; then echo "CMCR-FOLDER file"
        else
          case "$(ls -d "$P" 2>&1 >/dev/null)" in
            *"No such file"*) echo "CMCR-FOLDER no" ;;
            *) echo "CMCR-FOLDER unknown" ;;
          esac
        fi
        """#, asRoot: asRoot)
    }
}
