import Foundation

/// „Szablon zajęć”: the files of one lesson, put on the students' Desktops in a folder of their own by „Przygotuj
/// komputery”, while everything else on the Desktop moves into its „old” folder.
public struct LessonTemplate: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// The folder on this Mac whose contents every student gets.
    public var folder: String
    /// The folder's name on the student's Desktop; empty: the name of `folder`.
    public var desktopName: String
    /// Wakes the Macs first and waits for them.
    public var wake: Bool

    public init(id: UUID = UUID(), name: String, folder: String = "", desktopName: String = "", wake: Bool = true) {
        self.id = id
        self.name = name
        self.folder = folder
        self.desktopName = desktopName
        self.wake = wake
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
        desktopName = try c.decodeIfPresent(String.self, forKey: .desktopName) ?? ""
        wake = try c.decodeIfPresent(Bool.self, forKey: .wake) ?? true
    }

    /// The Desktop's folder for everything that was there before.
    public static let oldFolder = "old"

    /// The name the students see on the Desktop.
    public var folderOnDesktop: String {
        let typed = desktopName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        let source = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return source.isEmpty ? "" : (expandTilde(source) as NSString).lastPathComponent
    }

    /// Why the template cannot be used, or nil. The folder on this Mac is checked by `LessonMaterials.items`.
    public var nameProblem: String? {
        let n = folderOnDesktop
        if n.isEmpty { return "Podaj nazwę folderu na Biurku ucznia." }
        if n.contains("/") || n.contains(":") || n.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return "Nazwa folderu na Biurku nie może zawierać znaków / ani :."
        }
        if n.hasPrefix(".") { return "Nazwa folderu na Biurku nie może zaczynać się od kropki (taki folder jest ukryty)." }
        if n.lowercased() == Self.oldFolder {
            return "Folder „\(Self.oldFolder)” na Biurku jest zajęty: trafiają do niego wcześniejsze pliki."
        }
        if n.utf8.count > 200 { return "Nazwa folderu na Biurku jest za długa." }
        return nil
    }

    /// The files to send, or what is wrong with the template.
    public func items() -> Result<[URL], LessonMaterials.Problem> {
        if folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure(.init(message: "Szablon „\(name)” nie ma wybranego folderu z plikami."))
        }
        if let nameProblem { return .failure(.init(message: nameProblem)) }
        let found = LessonMaterials.items(in: folder)
        if case .success(let list) = found, list.isEmpty {
            return .failure(.init(message: "Folder szablonu „\(name)” jest pusty: \(expandTilde(folder))"))
        }
        return found
    }
}

/// The Desktop of a Mac was prepared from a template: what is on it now (without „old”) belongs to the lessons
/// until the next preparation.
public struct PreparedDesktop: Codable, Equatable, Sendable {
    public var machineID: UUID
    /// The student's Desktop on the iMac.
    public var desktop: String
    /// The lesson's folder on it and where its files came from on this Mac.
    public var name: String
    public var folder: String
    public var date: Date
    /// When the Desktop was collected; nil: not since the preparation or the last start of a lesson. Only for the
    /// question before the next preparation.
    public var collectedAt: Date?

    public init(machineID: UUID, desktop: String, name: String, folder: String, date: Date) {
        self.machineID = machineID
        self.desktop = desktop
        self.name = name
        self.folder = folder
        self.date = date
    }
}

public extension PreparedDesktop {
    /// Before another preparation: these Desktops were prepared and no lesson was ended on them since.
    static func uncollectedNote(_ machines: [Machine]) -> String {
        "Od poprzedniego przygotowania nie zebrano prac z Biurek: \(machines.map(\.name).joined(separator: ", ")). "
            + "Jeśli odbyły się tam zajęcia, najpierw je zakończ (ze zbieraniem prac) – to, co trafi do "
            + "„\(LessonTemplate.oldFolder)”, nie jest potem zbierane."
    }
}

public typealias PreparedDesktopStore = SharedListStore<PreparedDesktop>

public extension SharedListStore where Element == PreparedDesktop {
    static var shared: PreparedDesktopStore { at(ConfigStore.directory) }

    static func at(_ directory: URL) -> PreparedDesktopStore {
        PreparedDesktopStore(url: directory.appendingPathComponent("lesson-desktops.json"), title: "Biurka przygotowane do zajęć")
    }

    @discardableResult
    func prepared(_ desktop: PreparedDesktop) -> String? {
        update { list in
            list.removeAll { $0.machineID == desktop.machineID }
            list.append(desktop)
        }
    }

    /// The Desktop of Mac `id` was collected.
    @discardableResult
    func collected(_ id: UUID, at date: Date = Date()) -> String? {
        update { list in
            for i in list.indices where list[i].machineID == id { list[i].collectedAt = date }
        }
    }

    /// A lesson starts on Mac `id`: whatever was collected from its Desktop before, new work may appear there.
    func lessonStarted(on id: UUID) {
        guard load().contains(where: { $0.machineID == id && $0.collectedAt != nil }) else { return }
        update { list in
            for i in list.indices where list[i].machineID == id { list[i].collectedAt = nil }
        }
    }

    /// The Desktops of `machines` prepared earlier and not collected since, without the ones `outstanding` still points at.
    func uncollected(on machines: [Machine], besides outstanding: [OutstandingWork] = []) -> [Machine] {
        let waiting = Set(load().filter { p in
            p.collectedAt == nil && !outstanding.contains { $0.machineID == p.machineID && $0.source == p.desktop && $0.date >= p.date }
        }.map(\.machineID))
        return machines.filter { waiting.contains($0.id) }
    }
}

/// One folder of a student that the end of a lesson collects.
public struct LessonSource: Equatable, Sendable {
    public var path: String
    public var isDesktop = false
    /// The template's files the Desktop started with, to tell them from the student's work.
    public var materials: (folder: URL, name: String)?

    public init(path: String, isDesktop: Bool = false, materials: (folder: URL, name: String)? = nil) {
        self.path = path
        self.isDesktop = isDesktop
        self.materials = materials
    }

    public static func == (a: LessonSource, b: LessonSource) -> Bool { a.path == b.path && a.isDesktop == b.isDesktop }

    /// The copy of the Desktop is a folder beside the one of the cmcr folder: „imac05 – Biurko”.
    func copyName(_ machine: String) -> String { isDesktop ? machine + " – Biurko" : machine }

    public func options(_ o: CollectOptions) -> CollectOptions {
        var o = o
        if isDesktop { o.leaveOut = [LessonTemplate.oldFolder] }
        return o
    }
}

public extension LessonPlan {
    /// „Przygotuj komputery”: wakes the Macs (when the template says so) and prepares the Desktops.
    static func prepare(_ t: LessonTemplate, start: LessonStartConfig = LessonStartConfig(), settings: AppSettings,
                        date: Date = Date()) -> LessonPlan {
        var plan = LessonPlan(kind: .prepare, steps: t.wake ? [.wake, .prepareDesktop] : [.prepareDesktop], start: start,
                              end: LessonEndConfig(), settings: settings, collectFolder: nil, startedAt: date)
        plan.template = t
        return plan
    }

    /// The student's Desktop on the iMacs.
    var desktop: String {
        #if DEBUG
        // e2e tests: their „iMac” has no student account.
        if let test = ProcessInfo.processInfo.environment["CMCR_TEST_STUDENT_DESKTOP"], !test.isEmpty { return test }
        #endif
        return settings.resolve("/Users/{student}/Desktop")
    }

    /// `old/<yyyy-MM-dd_HH-mm>`: where the earlier files of the Desktop go.
    var setAsideStamp: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm"
        return f.string(from: startedAt)
    }

    /// What this lesson collects from Mac `id`: the cmcr folder and, when it was prepared from a template, the
    /// Desktop – the whole of it, so that a renamed lesson folder or a file saved beside it is not lost.
    /// Every lesson until the next preparation: the students may go on with the same folder for weeks, and a second copy
    /// costs less than work that nobody collected.
    func collectSources(on id: UUID, prepared: [PreparedDesktop]) -> [LessonSource] {
        guard steps.contains(.collect) else { return [] }
        var sources = [LessonSource(path: settings.studentFolder)]
        if end.collectDesktop, let p = prepared.last(where: { $0.machineID == id }),
           p.date <= startedAt {
            sources.append(LessonSource(path: p.desktop, isDesktop: true,
                                        materials: (URL(fileURLWithPath: p.folder, isDirectory: true), p.name)))
        }
        return sources
    }
}

/// How the Desktop looked when it was prepared: the count of items moved into „old” and of those that would not move.
public struct SetAsideResult: Equatable, Sendable {
    public var moved: Int
    public var left: Int
    /// The subfolder of the Desktop they went to: „old/2026-12-22_10-15”.
    public var folder: String?
    static let linePrefix = "Na Biurku: przeniesiono "

    public init?(output: String) {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix(Self.linePrefix) }) else { return nil }
        let n = line.split(whereSeparator: { !("0"..."9").contains($0) }).prefix(2).compactMap { Int($0) }
        guard n.count == 2 else { return nil }
        (moved, left) = (n[0], n[1])
        if let open = line.range(of: "(folder „"), let close = line.range(of: "”)", range: open.upperBound..<line.endIndex) {
            folder = String(line[open.upperBound..<close.lowerBound])
        }
    }
}

extension Scripts {
    /// `ExistingFiles.setAside`: runs in the pinned Desktop once the lesson's files are unpacked, so a failed upload
    /// changes nothing. The unpacked items get the lesson's folder around them, then everything else on the Desktop
    /// moves into `old/<stamp>`; the new folder is put in place by `keepItems`, which never replaces anything.
    static func setAside(folder: String, stamp: String) -> String {
        #"""
        [ -x /usr/bin/perl ] || { echo "✘ Na tym komputerze brakuje /usr/bin/perl – niczego nie zmieniono." >&2; exit 2; }
        NAME=\#(shQuote(folder))
        { mkdir "$STAGE/lesson" && /bin/mv "$STAGE/new" "$STAGE/lesson/$NAME" && /bin/mv "$STAGE/lesson" "$STAGE/new" \
          && chmod 755 "$STAGE/new/$NAME"; } || { echo "✘ Nie można przygotować folderu „${NAME}” – niczego nie zmieniono." >&2; exit 2; }
        ( unset PERL5LIB PERL5OPT PERL5DB PERL_UNICODE PERL_USE_UNSAFE_INC
          exec /usr/bin/perl -e \#(shQuote(setAsideProgram)) -- "$DEST" \#(shQuote(LessonTemplate.oldFolder)) \#(shQuote(stamp)) "$NAME" ) \
          || exit 2
        """#
    }

    /// Arguments: the Desktop's name for messages, the folder for earlier files, this preparation's subfolder, the
    /// lesson's folder.
    ///
    /// - As root it first becomes the Desktop's owner: the student can swap „old” for a link at any moment, and must not
    ///   get root to move files anywhere the student could not.
    /// - Items are moved with rename(2) – links as links, open files stay open – and never deleted or replaced.
    /// - Hidden items stay (`.DS_Store`, `.localized`). One that cannot be moved (locked in the Finder) stays and is named;
    ///   only an earlier folder with the lesson's own name stops the preparation, before anything moved.
    static let setAsideProgram = #"""
    use strict;
    use Fcntl ":mode";
    use POSIX ();
    use Errno qw(EEXIST);
    my ($desk, $old, $stamp, $lesson) = @ARGV;
    $| = 1;
    $SIG{PIPE} = "IGNORE";      # a dropped connection must not stop it with half of the items moved
    sub shown { my $s = shift; $s =~ s/[\x00-\x1f\x7f]/?/g; return $s }
    sub stop { print STDERR "✘ $desk: $_[0]\n"; exit 2 }
    my @d = stat "." or stop("nie można otworzyć folderu ($!)");
    if ($> == 0 && $d[4] != 0) {
      $) = "$d[5] $d[5]";
      POSIX::setgid($d[5]);
      POSIX::setuid($d[4]);
      stop("nie można działać jako właściciel Biurka") if $> != $d[4] || $< != $d[4];
    }
    my @o = lstat $old;
    stop("„$old” nie jest folderem – zmień jego nazwę. Niczego nie przeniesiono.") if @o && !S_ISDIR($o[2]);
    opendir(my $h, ".") or stop("nie można odczytać folderu ($!)");
    my @items;
    for my $n (sort readdir $h) {
      next if $n =~ /\A\./ || $n eq "Icon\r";
      my @s = lstat "./$n" or next;
      next if @o && $s[0] == $o[0] && $s[1] == $o[1];     # „old” itself, however it is spelled
      push @items, $n;
    }
    # The earlier folder with the lesson's name first: when it cannot move, nothing else has.
    my @l = lstat "./$lesson";
    my $first = "";
    if (@l) {
      for my $n (@items) { my @s = lstat "./$n" or next; if ($s[0] == $l[0] && $s[1] == $l[1]) { $first = $n; last } }
      @items = ($first, grep { $_ ne $first } @items) if $first ne "";
    }
    closedir $h;
    my ($moved, $left, $to) = (0, 0, "");
    if (@items) {
      @o || mkdir($old, 0755) || stop("nie można utworzyć folderu „$old” ($!). Niczego nie przeniesiono.");
      for my $i (1 .. 999) {
        my $try = "$old/$stamp" . ($i > 1 ? " $i" : "");
        if (mkdir $try, 0755) { $to = $try; last }
        stop("nie można utworzyć folderu „$try” ($!). Niczego nie przeniesiono.") unless $!{EEXIST};
      }
      $to ne "" or stop("za dużo folderów w „$old”. Niczego nie przeniesiono.");
      for my $n (@items) {
        if (rename "./$n", "$to/$n") { $moved++; print "→ $to/", shown($n), "\n"; next }
        if ($n eq $first) {
          my $why = "$!";
          rmdir $to;
          rmdir $old unless @o;
          stop("„$lesson” z wcześniejszych zajęć nie dało się przenieść ($why). Niczego nie przeniesiono.");
        }
        $left++;
        print STDERR "⚠︎ zostało na Biurku: ", shown($n), " ($!)\n";
      }
      rmdir $to unless $moved;
    }
    print "\#(SetAsideResult.linePrefix)$moved, zostało $left", ($moved ? " (folder „$to”)" : ""), "\n";
    stop("„$lesson” z wcześniejszych zajęć nie dało się przenieść – nowego folderu nie zapisano.") if lstat "./$lesson";
    exit 0;
    """#
}
