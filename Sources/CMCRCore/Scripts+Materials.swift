import Foundation

/// What a push does with files that already exist in the destination folder.
public enum ExistingFiles: Equatable, Sendable {
    /// Files and `.app` bundles are replaced, folders merged (cmcr-push, Pliki › Wyślij).
    case replace
    /// The student's files are never touched: a different version goes beside them as
    /// „projekt (materiały 2026-12-21).txt” (`date`: yyyy-MM-dd on the teacher's Mac). Lesson materials.
    case keep(date: String)
    /// „Przygotuj komputery”: the sent items become `folder` on the student's Desktop, everything that was there moves
    /// into `old/<stamp>` (`Scripts.setAside`).
    case setAside(folder: String, stamp: String)

    /// `.keep` with `date` as the teacher's calendar shows it.
    public static func keeping(_ date: Date) -> ExistingFiles {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return .keep(date: f.string(from: date))
    }
}

/// The counts at the end of a push that keeps the students' files (`ExistingFiles.keep`).
public struct KeptMaterials: Equatable, Sendable {
    /// Files that were missing and were added.
    public var new: Int
    /// Files the student already had with the same content.
    public var same: Int
    /// Items left as the student has them, with the teacher's version beside them.
    public var kept: Int

    public init(new: Int, same: Int, kept: Int) {
        self.new = new
        self.same = same
        self.kept = kept
    }

    /// Start of the line with the counts; the script (`Scripts.keepItems`) prints it last.
    static let linePrefix = "Razem: nowe "

    /// Reads „Razem: nowe 12, bez zmian 5, zostawione u ucznia 3” from the script's output.
    public init?(output: String) {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix(Self.linePrefix) }) else { return nil }
        let n = line.split(whereSeparator: { !("0"..."9").contains($0) }).compactMap { Int($0) }
        guard n.count == 3 else { return nil }
        self.init(new: n[0], same: n[1], kept: n[2])
    }

    /// „12 nowych, 3 zostawiono, bo uczeń je zmienił” – the result of the lesson's materials step.
    public var summary: String {
        var parts: [String] = []
        if new > 0 { parts.append("\(new) \(Plural.form(new, one: "nowy", few: "nowe", many: "nowych"))") }
        if kept > 0 { parts.append("\(kept) zostawiono, bo uczeń \(kept == 1 ? "go" : "je") zmienił") }
        return parts.isEmpty ? "bez zmian" : parts.joined(separator: ", ")
    }
}

extension Scripts {
    /// The last part of `pushFinalize`: puts the unpacked items of `$STAGE/new` into the pinned destination (the
    /// current folder).
    static func placeItems(_ existing: ExistingFiles) -> String {
        switch existing {
        case .replace: return replaceItems
        case .keep(let date): return keepItems(date: date)
        case .setAside(let folder, let stamp): return setAside(folder: folder, stamp: stamp) + "\n" + keepItems(date: stamp)
        }
    }

    /// `ExistingFiles.replace`.
    private static let replaceItems = #"""
        RC=0; DONE=()
        for item in "$STAGE/new"/* "$STAGE/new"/.[!.]* "$STAGE/new"/..?*; do
          [ -e "$item" ] || [ -L "$item" ] || continue
          n="$(basename "$item")"; t="./$n"
          # An item whose owner or mode cannot be set is not put in place: it would stay root's in the student's
          # folder (with "Bez zmian" the student could not edit it).
          if [ -n "$OWNER" ] && ! chown -R "$OWNER" "$item"; then
            echo "✘ Nie udało się ustawić właściciela „${OWNER}” dla $n – nie zapisano go w $DEST." >&2; RC=1; continue
          fi
          if [ -n "$MODE" ] && ! chmod -R "$MODE" "$item"; then
            echo "✘ Nie udało się ustawić uprawnień $MODE dla $n – nie zapisano go w $DEST." >&2; RC=1; continue
          fi
          case "$n" in *.app) xattr -dr com.apple.quarantine "$item" 2>/dev/null ;; esac
          if [ -d "$item" ] && [ ! -L "$item" ] && [ -d "$t" ] && [ ! -L "$t" ] && [ "${n%.app}" = "$n" ]; then
            # Merged from inside the existing folder, so a folder swapped for a link meanwhile is not followed
            # (ditto never follows links in the destination and replaces files rather than writing into them).
            ( { cd -P -- "$t" 2>/dev/null && [ "$(stat -f %d:%i ..)" = "$HERE" ]; } || exit 1
              ditto "$item" . || exit 1
              if [ -n "$OWNER" ]; then chown "$OWNER" . || exit 4; fi
              if [ -n "$MODE" ]; then chmod "$MODE" . || exit 4; fi ); X=$?
            case $X in
              0) ;;
              4) echo "✘ $DEST/$n: zawartość skopiowana, ale nie udało się ustawić właściciela ($OWNER) lub uprawnień ($MODE) folderu." >&2
                 RC=1; continue ;;
              *) echo "✘ Kopiowanie $n do $DEST nie powiodło się" >&2; RC=1; continue ;;
            esac
          else
            if [ -e "$t" ] || [ -L "$t" ]; then
              if ! /bin/mv "$t" "$STAGE/old/$n" 2>/dev/null; then
                echo "✘ Nie można zastąpić $DEST/$n" >&2
                case "$n" in *.app) echo "  Jeśli aplikacja nie jest uruchomiona: włącz „Daj użytkownikom zdalnym pełny dostęp do dysku” (Ustawienia systemowe › Ogólne › Udostępnianie › ⓘ przy „Zdalne logowanie”)." >&2 ;; esac
                RC=1; continue
              fi
            fi
            # -h: a link put in place of the old item meanwhile is replaced, not entered.
            if ! /bin/mv -h "$item" "$t"; then
              if [ -e "$STAGE/old/$n" ] || [ -L "$STAGE/old/$n" ]; then /bin/mv -h "$STAGE/old/$n" "$t" 2>/dev/null; fi
              echo "✘ Nie można zapisać $DEST/$n" >&2; RC=1; continue
            fi
          fi
          DONE+=("$t")
          echo "✔ $DEST/$n"
        done
        rm -rf "$STAGE"
        if [ ${#DONE[@]} -gt 0 ]; then echo "---"; ls -ld "${DONE[@]}"; fi
        exit $RC
        """#

    /// `ExistingFiles.keep`. Owner and mode are set on the unpacked copy, then one perl process (`keepProgram`)
    /// compares and places everything, so a Unity project with thousands of files needs no process per file. perl is
    /// part of macOS (`shasum`, used by the installers, is a perl script); without it nothing is written.
    private static func keepItems(date: String) -> String {
        #"""
        RC=0
        [ -x /usr/bin/perl ] || { echo "✘ Na tym komputerze brakuje /usr/bin/perl – nic nie zapisano w $DEST." >&2; exit 2; }
        for item in "$STAGE/new"/* "$STAGE/new"/.[!.]* "$STAGE/new"/..?*; do
          [ -e "$item" ] || [ -L "$item" ] || continue
          n="$(basename "$item")"
          # As when replacing: an item whose owner or mode cannot be set is not put in place.
          if [ -n "$OWNER" ] && ! chown -R "$OWNER" "$item"; then
            echo "✘ Nie udało się ustawić właściciela „${OWNER}” dla $n – nie zapisano go w $DEST." >&2
            rm -rf "$item"; RC=1; continue
          fi
          if [ -n "$MODE" ] && ! chmod -R "$MODE" "$item"; then
            echo "✘ Nie udało się ustawić uprawnień $MODE dla $n – nie zapisano go w $DEST." >&2
            rm -rf "$item"; RC=1; continue
          fi
          case "$n" in *.app) xattr -dr com.apple.quarantine "$item" 2>/dev/null ;; esac
        done
        ( unset PERL5LIB PERL5OPT PERL5DB PERL_UNICODE PERL_USE_UNSAFE_INC
          exec /usr/bin/perl -e \#(shQuote(keepProgram)) -- "$STAGE/new" "$DEST" \#(shQuote(" (materiały " + date)) "$OWNER" "$MODE" ) || RC=1
        rm -rf "$STAGE"
        exit $RC
        """#
    }

    /// Runs in the pinned destination folder (its current folder). Arguments: the folder with the unpacked items
    /// (private to root or the administrator), the destination's name for messages, the start of the added part of a
    /// name, owner and mode.
    ///
    /// - Nothing of the student's is ever opened for writing, renamed or removed. A new file is put in place with
    ///   link(2) and a new folder with rename(2): both refuse a name that is taken, so a file saved meanwhile wins.
    /// - A folder is entered by its name in the current folder and must then be the one that was looked at
    ///   (device:inode), the way back is an open handle (fchdir); files are opened without following links. A
    ///   student's link or a swapped folder leads nowhere.
    /// - Packages (`.app`, `.rtfd`, `.key`…) are compared and placed as a whole. `.DS_Store` is the Finder's, not
    ///   material: it is left out,
    ///   and so are `._…` files, in which volumes without extended attributes (exFAT) keep them.
    /// - Names are bytes; the file system itself treats NFC and NFD (and, by default, upper and lower case) as one name.
    static let keepProgram = #"""
    use strict;
    use Fcntl qw(:mode O_RDONLY O_NOFOLLOW O_NONBLOCK);
    use Errno qw(EEXIST ENOTEMPTY ENOTDIR EISDIR ENOENT);
    my ($stage, $dest, $label, $owner, $mode) = @ARGV;
    my ($new, $same, $kept, $failed) = (0, 0, 0, 0);
    my $left = "";                  # the item left as the student has it last
    $| = 1;
    my $packages = qr/\.(?:app|appex|bundle|framework|xcframework|plugin|kext|pkg|mpkg|component|vst|vst3|prefPane|saver|qlgenerator|mdimporter|workflow|action|scptd|rtfd|pages|numbers|key|graffle|sketch|playground|playgroundbook|swiftpm|xcodeproj|xcworkspace|xcdatamodeld|xcarchive|dSYM|docset|band|logicx|imovielibrary|fcpbundle|photoslibrary|theater|tvlibrary|musiclibrary|sparsebundle|download)\z/i;

    sub shown { my $s = shift; $s =~ s/[\x00-\x1f\x7f]/?/g; return $s }
    sub failed { my ($rel, $why) = @_; $failed++; print STDERR "✘ $dest/", shown($rel), ": $why\n"; return }
    sub entries {
      opendir(my $h, $_[0]) or return;
      my @e = sort grep { $_ ne "." && $_ ne ".." && $_ ne ".DS_Store" && !/\A\._/ } readdir $h;
      return \@e;
    }
    sub package_dir { my $p = shift; return $p =~ $packages || -e "$p/Contents/Info.plist" }
    # Number of files in an unpacked item (a package is one); takes the .DS_Store files out of plain folders.
    sub count {
      my $p = shift;
      my @s = lstat $p or return 0;
      return 1 if !S_ISDIR($s[2]) || package_dir($p);
      unlink "$p/.DS_Store";
      my $n = 0;
      $n += count("$p/$_") for @{ entries($p) || [] };
      return $n;
    }
    # Runs a function inside folder NAME of the current folder; undef when it is not (or no longer) a folder there.
    sub inside {
      my ($name, $do) = @_;
      my @s = lstat "./$name" or return;
      return unless S_ISDIR($s[2]);
      opendir(my $back, ".") or return;
      my $r;
      if (chdir "./$name") {
        my @n = stat ".";
        $r = $do->() if @n && $n[0] == $s[0] && $n[1] == $s[1];
      }
      chdir $back or die "nie można wrócić do folderu nadrzędnego ($!)\n";
      return $r;
    }
    sub same_content {
      my ($src, $name) = @_;
      sysopen(my $a, $src, O_RDONLY | O_NOFOLLOW) or return 0;
      sysopen(my $b, "./$name", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or return 0;
      my @a = stat $a; my @b = stat $b;
      return 0 unless @a && @b && S_ISREG($b[2]) && $a[7] == $b[7];
      while (1) {
        my $n = sysread($a, my $x, 1048576);
        my $m = sysread($b, my $y, 1048576);
        return 0 unless defined $n && defined $m && $n == $m && $x eq $y;
        return 1 if $n == 0;
      }
    }
    # Whether NAME in the current folder has the content of the unpacked SRC (folders: the same names and contents).
    sub same {
      my ($src, $name) = @_;
      my @s = lstat $src or return 0;
      my @t = lstat "./$name" or return 0;
      return 0 if S_IFMT($s[2]) != S_IFMT($t[2]);
      if (S_ISLNK($s[2])) {
        my ($x, $y) = (readlink $src, readlink "./$name");
        return defined $x && defined $y && $x eq $y;
      }
      return $s[7] == $t[7] && same_content($src, $name) if S_ISREG($s[2]);
      return 0 unless S_ISDIR($s[2]);
      return inside($name, sub {
        my ($x, $y) = (entries($src), entries("."));
        return 0 unless $x && $y && @$x == @$y;
        for (@$x) { return 0 unless same("$src/$_", $_) }
        return 1;
      });
    }
    sub temporary {
      open(my $r, "<", "/dev/urandom") or die "brak /dev/urandom\n";
      sysread($r, my $b, 12) == 12 or die "brak /dev/urandom\n";
      return ".cmcr-push." . unpack("H*", $b);
    }
    # Puts the unpacked SRC under NAME in the current folder without ever replacing anything: 1 – done, 0 – the name is
    # taken, undef – failed (reported).
    sub put {
      my ($src, $name, $rel) = @_;
      my @s = lstat $src or return failed($rel, "brak rozpakowanego pliku ($!)");
      if (S_ISLNK($s[2])) {
        # ln -P links the link itself, so its owner stays as set; not every volume can do that.
        return 1 if system("/bin/sh", "-c", 'exec /bin/ln -Ph "$0" "$1" 2>/dev/null', $src, "./$name") == 0;
        return 1 if symlink readlink($src), "./$name";
        return 0 if $!{EEXIST};
        return failed($rel, "nie można zapisać dowiązania ($!)");
      }
      if (S_ISDIR($s[2])) {
        return 1 if rename $src, "./$name";
        return 0 if $!{EEXIST} || $!{ENOTEMPTY} || $!{ENOTDIR};
      } else {
        if (link $src, "./$name") { unlink $src; return 1 }
        return 0 if $!{EEXIST};
      }
      return failed($rel, "nie można zapisać ($!)") if $!{ENOENT};
      # Another volume: copied next to the target under a name nobody can guess, then put in place the same way.
      my $tmp = temporary();
      my $why = "kopiowanie nie powiodło się";
      my $r;
      if (system("/usr/bin/ditto", $src, "./$tmp") == 0) {
        if (S_ISDIR($s[2])) {
          $r = rename("./$tmp", "./$name") ? 1 : $!{EEXIST} || $!{ENOTEMPTY} || $!{ENOTDIR} ? 0 : undef;
        } elsif (link "./$tmp", "./$name") {
          $r = 1;
        } elsif ($!{EEXIST}) {
          $r = 0;
        } elsif (!lstat "./$name") {
          # A volume without hard links (exFAT).
          $r = rename("./$tmp", "./$name") ? 1 : undef;
        } else {
          $r = 0;
        }
        $why = "nie można zapisać ($!)" unless defined $r;
      }
      system("/bin/rm", "-rf", "./$tmp") if lstat "./$tmp";
      return defined $r ? $r : failed($rel, $why);
    }
    # „projekt (materiały 2026-12-21).txt”, then „projekt (materiały 2026-12-21 2).txt”… The label goes at the end of
    # names without an extension („Makefile”, „.env”, „Lekcja 1. Wstęp”) and of plain folders („v1.2”).
    sub beside_name {
      my ($name, $folder, $n) = @_;
      my ($base, $ext) = ($name, "");
      ($base, $ext) = ($1, $2) if !$folder && $name =~ /\A(.+?)((?:\.tar)?\.[^.\s]{1,16})\z/s && $1 !~ /\A\.*\z/;
      my $end = $label . ($n > 1 ? " $n" : "") . ")" . $ext;
      # At most 255 bytes, cut between characters.
      while (length($base) > 1 && length($base) + length($end) > 255) {
        $base =~ s/(?:[\xc0-\xff][\x80-\xbf]*|.)\z//s;
      }
      return $base . $end;
    }
    # The student's NAME stays; the teacher's version goes beside it unless it is there already.
    sub beside {
      my ($src, $name, $rel) = @_;
      my @s = lstat $src;
      my $folder = S_ISDIR($s[2]) && !package_dir($src);
      my $n = 1;
      while ($n < 1000) {
        my $b = beside_name($name, $folder, $n);
        my $what;
        if (lstat "./$b") {
          if (!same($src, $b)) { $n++; next }
          $what = "już są obok";
        } else {
          my $r = put($src, $b, $rel);
          return unless defined $r;
          next if !$r && $n++;
          $what = "obok";
        }
        $kept++;
        $left = $rel;
        print "– zostawiono u ucznia: ", shown($rel), " (materiały $what: „", shown($b), "”)\n";
        return;
      }
      failed($rel, "za dużo wersji obok pliku ucznia – nie zapisano kolejnej");
    }
    sub place {
      my ($src, $name, $rel) = @_;
      my $files = count($src);
      for (1 .. 5) {
        my @t = lstat "./$name";
        if (!@t) {
          return failed($rel, "nie można sprawdzić, czy uczeń ma ten plik ($!)") unless $!{ENOENT};
          my $r = put($src, $name, $rel);
          return unless defined $r;
          if ($r) { $new += $files; return }
          next;                     # taken meanwhile: looked at again
        }
        my @s = lstat $src;
        if (S_ISDIR($s[2]) && S_ISDIR($t[2]) && !package_dir($src)) {
          my $r = inside($name, sub {
            merge($src, "$rel/");
            # As when folders are merged by a replacing push: the sent folder's owner and mode, not its subfolders'.
            if ($rel !~ m{/}) {
              failed($rel, "nie udało się ustawić właściciela folderu ($!)")
                if $owner ne "" && !chown $s[4], ($owner =~ /:/ ? $s[5] : -1), ".";
              failed($rel, "nie udało się ustawić uprawnień folderu ($!)") if $mode ne "" && !chmod $s[2] & 07777, ".";
            }
            return 1;
          });
          failed($rel, "nie można otworzyć folderu ucznia (brak uprawnień albo został podmieniony)") unless $r;
          return;
        }
        if (same($src, $name)) { $same += $files; return }
        return beside($src, $name, $rel);
      }
      failed($rel, "plik zmienia się w trakcie zapisu");
    }
    sub merge {
      my ($src, $rel) = @_;
      my $e = entries($src) or return failed($rel, "nie można odczytać rozpakowanych plików ($!)");
      for (@$e) {
        my $before = $failed;
        place("$src/$_", $_, "$rel$_");
        print "✔ $dest/", shown($_), "\n" if $rel eq "" && $failed == $before && $left ne $_;
      }
    }
    eval { merge($stage, ""); 1 } or do { $failed++; print STDERR "✘ $dest: $@" };
    print "\#(KeptMaterials.linePrefix)$new, bez zmian $same, zostawione u ucznia $kept\n";
    exit($failed ? 1 : 0);
    """#
}
