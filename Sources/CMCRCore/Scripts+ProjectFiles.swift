import Foundation

extension Scripts {
    /// Finds what `CollectOptions` leaves out of a collected folder. Runs in the pinned folder (its current folder) and
    /// only reads names. Arguments: `list` or `size`, whether only the projects' own files are wanted (1/0), then names
    /// to leave out at the top of the folder.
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
      my $drop = sub { for (@_) { $out{$has{$_}} = 1 if defined $has{$_} } };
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
      $drop->(qw(node_modules __pycache__ .pytest_cache .mypy_cache .gradle .dart_tool));
      $drop->(qw(build .cxx)) if $any->(qr/\A(?:build|settings)\.gradle(?:\.kts)?\z/i);
      $drop->("build") if defined $has{"pubspec.yaml"};
      $drop->("target") if defined $has{"pom.xml"} || defined $has{"cargo.toml"};
      $drop->(qw(bin obj)) if !$unity && $any->(qr/\.csproj\z/i);
      $drop->("out") if $any->(qr/\A\.idea\z|\.iml\z/i);
      $drop->(qw(deriveddata build)) if $any->(qr/\.xcodeproj\z/i);
      $drop->("pods") if defined $has{podfile};
      $drop->(".build") if defined $has{"package.swift"};
      $drop->(qw(.godot .import)) if defined $has{"project.godot"};
      $drop->(qw(binaries intermediate deriveddatacache saved)) if $any->(qr/\.uproject\z/i);
      return \%out;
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
      opendir(my $h, $dir) or return;
      my @names = sort grep { $_ ne "." && $_ ne ".." } readdir $h;
      closedir $h;
      my $out = $rules ? rebuilt($dir, \@names) : {};
      my @told;
      for my $n (@names) {
        my $path = "$dir/$n";
        next if $dir eq "." && $top{lc $n} && leave_out($path);
        my @s = lstat $path or next;
        my $folder = S_ISDIR($s[2]);
        # A Python environment is known by the file inside it.
        if ($out->{$n} || ($rules && $folder && -e "$path/pyvenv.cfg")) {
          if (leave_out($path)) { push @told, shown($n); next }
        }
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
