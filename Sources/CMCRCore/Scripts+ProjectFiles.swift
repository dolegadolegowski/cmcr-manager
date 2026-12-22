import Foundation

extension Scripts {
    /// Starts the line about work saved into „old” during the lesson.
    static let changedAsidePrefix = "⚠︎ Nie zebrano plików z „"

    /// Finds what `CollectOptions` leaves out of a collected folder. Runs in the pinned folder (its current folder) and
    /// only reads names. Arguments: `list` or `size`, whether only the projects' own files are wanted (1/0), then the
    /// folders at the top whose `<date>` subfolders („Przygotuj komputery”) are left out.
    ///
    /// - `list`: stdout gets one pattern a line for `tar -X`, stderr what was left out and where.
    /// - `size`: stdout gets `CMCR-SIZE <KB>`, the files that stay.
    ///
    /// A folder is left out only when the files beside it (or inside it) say which program makes it again: „Library” is
    /// Unity's beside Assets and ProjectSettings, elsewhere it is the student's. What was left out is not entered, so a
    /// Unity cache with a hundred thousand files costs nothing.
    static let projectFilesProgram = #"""
    use strict;
    no warnings "recursion";
    use Fcntl ":mode";
    use POSIX ();
    my ($what, $rules, @top) = @ARGV;
    my %top = map { lc($_) => 1 } @top;
    my $bytes = 0;

    # The names of this folder's items that a program makes again.
    sub rebuilt {
      my ($dir, $names) = @_;
      my %has = map { lc($_) => $_ } @$names;
      my $any = sub { my $re = shift; return scalar grep { $_ =~ $re } @$names };
      my $folder = sub { my $n = $has{$_[0]}; return defined $n && -d "$dir/$n" };
      my %out;
      # Only folders: a file with such a name is the student's.
      my $drop = sub { for (@_) { $out{$has{$_}} = 1 if $folder->($_) && !-l "$dir/$has{$_}" } };
      my $unity = $folder->("assets") && !-l "$dir/$has{assets}" && $folder->("projectsettings");
      if ($unity) {
        $drop->(qw(library temp logs obj build builds memorycaptures .vs .gradle));
        for (@$names) {
          $out{$_} = 1 if /(?:_DoNotShip|_ButDontShipItWithBuild)\z/i || /\.(?:apk|aab)\z/i
            || (/\.app\z/i && -d "$dir/$_/Contents/Resources/Data");
        }
      } elsif (defined $has{library}) {
        # The cache of a project that was collected and cleaned earlier.
        my $l = "$dir/$has{library}";
        $drop->("library") if -e "$l/ArtifactDB" || -e "$l/SourceAssetDB" || -d "$l/PackageCache";
      }
      $drop->("node_modules") if defined $has{"package.json"};
      $drop->(qw(__pycache__ .pytest_cache .mypy_cache .gradle .dart_tool));
      $drop->(qw(build .cxx)) if $any->(qr/\A(?:build|settings)\.gradle(?:\.kts)?\z/i);
      $drop->("build") if defined $has{"pubspec.yaml"};
      $drop->("target") if defined $has{"pom.xml"} || defined $has{"cargo.toml"};
      $drop->(qw(bin obj)) if !$unity && $any->(qr/\.csproj\z/i);
      # "out" of IntelliJ holds only these; in PyCharm it is the student's folder.
      $drop->("out") if $any->(qr/\A\.idea\z|\.iml\z/i) && only("$dir/out", qr/\A(?:production|test|artifacts)\z/);
      # A Python environment. Its folder may be the project itself (python3 -m venv .), so only what venv puts there.
      if (defined $has{"pyvenv.cfg"}) {
        $drop->("bin") if only("$dir/bin", qr/\Aactivate|\A(?:python|pip)[\d.]*\z|\A\xf0\x9d\x9c\x8bthon\z/i);
        $drop->($_) for grep { only("$dir/$_", qr/\Apython\d/) } qw(lib lib64);
        $drop->("include") if !names_in("$dir/include") || only("$dir/include", qr/\Apython\d/);
      }
      if (-e "$dir/../pyvenv.cfg" && $dir =~ m{/(?:lib|lib64|include)\z}) {
        $drop->(grep { /\Apython\d/ } keys %has);
      }
      $drop->(qw(deriveddata build)) if $any->(qr/\.xcodeproj\z/i);
      $drop->("pods") if defined $has{podfile};
      $drop->(".build") if defined $has{"package.swift"};
      $drop->(qw(.godot .import)) if defined $has{"project.godot"};
      $drop->(qw(binaries intermediate deriveddatacache saved)) if $any->(qr/\.uproject\z/i);
      return \%out;
    }

    sub entries {
      opendir(my $h, $_[0]) or return ();
      return sort grep { $_ ne "." && $_ ne ".." } readdir $h;
    }

    sub names_in { my @n = entries($_[0]); return scalar @n }

    # Whether the folder has items and all their names match.
    sub only {
      my ($dir, $re) = @_;
      my @n = grep { $_ ne ".DS_Store" } entries($dir);
      return @n && !(grep { $_ !~ $re } @n);
    }

    # The folders "Przygotuj komputery" made in "old" and named after the date.
    my $stamp = qr/\A(\d{4})-(\d\d)-(\d\d)_(\d\d)-(\d\d)(?: \d+)?\z/;
    sub set_aside { my $dir = shift; return grep { $_ =~ $stamp && -d "$dir/$_" && !-l "$dir/$_" } entries($dir) }

    # Work a program kept saving into "old" because the document was open when the Desktop was prepared: named, so that
    # the teacher can fetch it. Only the last preparation; five minutes are for programs that save when they quit.
    sub tell_changed {
      my $dir = shift;
      my @all = set_aside($dir) or return;
      my $last = $all[-1];
      my ($y, $mo, $d, $h, $mi) = $last =~ $stamp;
      my $since = POSIX::mktime(0, $mi, $h, $d, $mo - 1, $y - 1900, 0, 0, -1);
      return unless defined $since;
      my @found;
      my @todo = ("$dir/$last");
      while (@todo && @found < 4) {
        my $at = shift @todo;
        my @names = entries($at);
        my $out = rebuilt($at, \@names);
        for my $n (@names) {
          next if $out->{$n} || $n =~ /\A\./;
          my @s = lstat "$at/$n" or next;
          if (S_ISDIR($s[2])) { push @todo, "$at/$n" }
          elsif (S_ISREG($s[2]) && $s[9] > $since + 300) { push @found, shown(substr("$at/$n", length("$dir/$last/"))) }
        }
      }
      return unless @found;
      my $more = @found > 3 ? " i inne" : "";
      print STDERR "\#(changedAsidePrefix)", shown(substr("$dir/$last", 2)), "” (zmienione po przygotowaniu komputera): ",
        join(", ", @found[0 .. ($#found > 2 ? 2 : $#found)]), "$more\n";
      return;
    }

    sub shown { my $s = shift; $s =~ s/[\x00-\x1f\x7f]/?/g; return $s }

    sub leave_out {
      my $path = shift;
      return 0 if $path =~ /[\r\n]/;      # does not fit in the list: collected
      if ($what eq "list") {
        # Without the leading "^" bsdtar matches a pattern at the start of any path component, so "./Library" would
        # also leave out Assets/Library (review LAB-09).
        (my $p = $path) =~ s/([*?\[\]\\\$])/\\$1/g;
        print "^$p\n";
      }
      return 1;
    }

    sub walk {
      my $dir = shift;
      my @names = entries($dir);
      my $aside = $dir =~ m{\A\./([^/]+)\z} && $top{lc $1};
      my $out = $rules ? rebuilt($dir, \@names) : {};
      my @told;
      for my $n (@names) {
        my $path = "$dir/$n";
        my @s = lstat $path or next;
        my $folder = S_ISDIR($s[2]);
        if ($out->{$n}) {
          if (leave_out($path)) { push @told, shown($n); next }
        }
        if ($folder && $dir eq "." && $top{lc $n}) {
          # Only what the preparation put there; anything else in it is work.
          my %made = map { $_ => 1 } set_aside($path);
          tell_changed($path) if $what eq "list";
          next if !(grep { !$made{$_} && $_ !~ /\A\.(?:DS_Store|localized)\z/ } entries($path)) && leave_out($path);
        }
        next if $aside && $folder && $n =~ $stamp && leave_out($path);
        $bytes += $s[7] if S_ISREG($s[2]);
        walk($path) if $folder;
      }
      if (@told && $what eq "list") {
        my $where = $dir eq "." ? "zbieranym folderze" : shown(substr($dir, 2));
        print STDERR "Pominięto pliki, które program odtworzy sam (", join(", ", @told), ") w: $where\n";
      }
      return;
    }
    walk(".");
    print "CMCR-SIZE ", int(($bytes + 1023) / 1024), "\n" if $what eq "size";
    """#

    /// The command that runs `projectFilesProgram`; `what` is `list` or `size`.
    static func projectFilesCommand(_ what: String, _ options: CollectOptions) -> String {
        let args = [what, options.projectFilesOnly ? "1" : "0"] + options.leaveOut
        return "( unset PERL5LIB PERL5OPT PERL5DB PERL_UNICODE PERL_USE_UNSAFE_INC; exec /usr/bin/perl -e "
            + "\(shQuote(projectFilesProgram)) -- \(args.map(shQuote).joined(separator: " ")) )"
    }
}
