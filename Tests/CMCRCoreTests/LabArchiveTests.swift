import Foundation
import Testing
@testable import CMCRCore

// Lab updates, „archive”: the cleanup after „Zbierz prace” works per folder instead of per file (a Unity project of
// 20 000 files took tens of minutes per iMac), one walk of the local copy.

/// A folder under /private/tmp (the cleanup only deletes inside account folders, /tmp and external volumes).
private func labDir() throws -> URL {
    let url = URL(fileURLWithPath: "/private/tmp/cmcr-lab-archive-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

/// Runs a remote script's body here, without root, with the shared library – as the wrapper does on the iMac.
/// With `countStatIn`, every `stat` the script runs (also in `$(…)`) adds a line to that file.
private func runLocally(_ script: RemoteScript, in dir: URL, countStatIn counter: URL? = nil,
                        stdoutFile: URL? = nil) async -> CommandResult {
    let lib = dir.appendingPathComponent(".lib.sh"), body = dir.appendingPathComponent(".body.sh")
    var prefix = RemoteScript.library + "\n"
    if let counter {
        prefix += "stat() { echo >> \(shQuote(counter.path)); command stat \"$@\"; }\n"
    }
    try? Data(prefix.utf8).write(to: lib)
    try? Data(script.body.utf8).write(to: body)
    defer { try? FileManager.default.removeItem(at: lib); try? FileManager.default.removeItem(at: body) }
    return await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", "source \"$1\"; source \"$2\"", "cmcr",
                                                 lib.path, body.path],
                                   environment: ["CMCR_TMP": dir.path], stdoutFile: stdoutFile)
}

private func lineCount(_ url: URL) -> Int {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).count - 1
}

/// Serialized: the cleanup and archive tests start hundreds of bash, stat and tar processes; all at once they starved
/// the time-sensitive tests of the parallel run on a 4-core CI runner.
@Suite(.serialized) struct LabArchiveTests {
    // MARK: - collectManifest

    @Test func manifestGroupsFilesByFolderAndCountsOnce() throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        // The walk lists a.txt, then the subfolder's files, then z.txt: a's files must still end up together.
        try write("1", root.appendingPathComponent("a/a.txt"))
        try write("22", root.appendingPathComponent("a/b/b.txt"))
        try write("333", root.appendingPathComponent("a/z.txt"))
        try write("4444", root.appendingPathComponent("top.txt"))
        try write("x", root.appendingPathComponent("a/.DS_Store"))
        let m = Operations.collectManifest(root)
        var seen: [String] = []
        for f in m.files {
            let dir = CleanupTables.split(f.path).dir
            if seen.last != dir {
                #expect(!seen.contains(dir), "files of \(dir) are not next to each other: \(m.files.map(\.path))")
                seen.append(dir)
            }
        }
        #expect(m.files.count == 5)
        #expect(m.fileCount == 4, ".DS_Store is not counted as work")
        #expect(m.bytes == 11)
        #expect(m.folders == ["a/b", "a"])
    }

    // MARK: - cleanup parts

    @Test func cleanupOfTwentyThousandFilesNeedsAFewSessionsOfSafeSize() async throws {
        var files: [CollectedFile] = []
        for d in 0..<400 {
            for f in 0..<50 {
                files.append(CollectedFile(path: "Projekt Unity/Library/Artifacts/\(d)/plik-o-dlugiej-nazwie-\(f).asset",
                                           modified: 1_759_650_000 + f, size: Int64(1000 + f)))
            }
        }
        let folders = (0..<400).map { "Projekt Unity/Library/Artifacts/\($0)" } + ["Projekt Unity/Library/Artifacts",
                                                                                     "Projekt Unity/Library", "Projekt Unity"]
        let m = CollectManifest(files: files, folders: folders, fileCount: files.count, bytes: 0)
        let parts = Operations.cleanupParts(m)
        #expect(parts.count <= 10, "\(parts.count) parts")
        #expect(parts.flatMap(\.files) == files, "every file exactly once, in order")
        #expect(parts.flatMap(\.folders) == folders, "folders deepest first, after their files")
        for part in parts {
            let command = Scripts.removeCollected(in: "/Users/{student}/Public/cmcr", files: part.files,
                                                  folders: part.folders, asRoot: true).remoteCommand()
            // One ssh packet carries at most 256 KiB; the command must stay well below.
            #expect(command.utf8.count < 215_000, "\(command.utf8.count) bytes")
        }
        let r = await ProcessRunner.run("/bin/bash", ["-n", "-c", Scripts.removeCollected(
            in: "/tmp/x", files: parts[0].files, folders: parts[0].folders, asRoot: true).render()])
        #expect(r.succeeded, "bash -n: \(r.stderrText)")
    }

    // MARK: - the cleanup script

    @Test func cleanupChecksEachFolderOnceNotEachFile() async throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("cmcr")
        // 2000 files in 20 folders, three levels deep.
        for d in 0..<20 {
            for f in 0..<100 {
                try write("praca \(f)", src.appendingPathComponent("Projekt \(d % 4)/Assets/Dir \(d)/plik \(f).txt"))
            }
        }
        let m = Operations.collectManifest(src)
        #expect(m.files.count == 2000)
        let counter = root.appendingPathComponent("stat.count")
        let r = await runLocally(Scripts.removeCollected(in: src.path, files: m.files, folders: m.folders, asRoot: false),
                                 in: root, countStatIn: counter)
        #expect(r.succeeded, "\(r.stdoutText)\n\(r.stderrText)")
        #expect(r.stdoutText.contains("Usunięto z \(src.path) plików: 2000"))
        #expect(FileManager.default.fileExists(atPath: src.path), "the folder itself stays")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: src.path)) ?? ["?"]).isEmpty)
        // Per file this was 2 + 2 × depth stat calls (over 10 000 here); per folder it is a few per folder and level.
        let stats = lineCount(counter)
        // The count of stat calls is the measure, not the wall time: on a busy CI runner the run took 46 s.
        #expect(stats < 20 * (2 * 4 + 4) + 40, "\(stats) stat calls for 2000 files in 20 folders")
    }

    @Test func cleanupKeepsChangedFilesAndRemovesLinksOnly() async throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("cmcr")
        let outside = root.appendingPathComponent("poza/sekret.txt")
        try write("sekret", outside)
        try write("a", src.appendingPathComponent("gotowe/zażółć gęślą jaźń.txt"))
        try write("b", src.appendingPathComponent("gotowe/ze spacją i 'cudzysłowem'.txt"))
        try write("c", src.appendingPathComponent("gotowe/nowa\nlinia.txt"))
        try write("d", src.appendingPathComponent("gotowe/-minus.txt"))
        try write("e", src.appendingPathComponent("zmieniony.txt"))
        try write("f", src.appendingPathComponent("nowa\nlinia zmieniona.txt"))
        try FileManager.default.createSymbolicLink(atPath: src.appendingPathComponent("link").path,
                                                   withDestinationPath: outside.path)
        let m = Operations.collectManifest(src)
        // Saved again after the collection: other content, so another size.
        try write("zmieniona praca", src.appendingPathComponent("zmieniony.txt"))
        try write("ff", src.appendingPathComponent("nowa\nlinia zmieniona.txt"))
        let r = await runLocally(Scripts.removeCollected(in: src.path, files: m.files, folders: m.folders, asRoot: false),
                                 in: root)
        #expect(r.succeeded, "\(r.stdoutText)\n\(r.stderrText)")
        let left = Set((try? FileManager.default.contentsOfDirectory(atPath: src.path)) ?? [])
        #expect(left == ["zmieniony.txt", "nowa\nlinia zmieniona.txt"], "\(left)")
        #expect(r.stdoutText.contains("Zachowano (zmieniony po zebraniu): zmieniony.txt"))
        #expect(r.stdoutText.contains("Pozostawiono plików zmienionych w międzyczasie: 2"))
        #expect(FileManager.default.fileExists(atPath: outside.path), "only the link was removed, not its target")
    }

    @Test func cleanupRefusesAFolderSwappedForALink() async throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("cmcr")
        try write("a", src.appendingPathComponent("projekt/glebiej/praca.txt"))
        try write("b", src.appendingPathComponent("inny/praca.txt"))
        let m = Operations.collectManifest(src)
        // After the collection the student swaps a folder two levels down for a link to another account's files with
        // the same names.
        let victim = root.appendingPathComponent("ofiara")
        try write("a", victim.appendingPathComponent("praca.txt"))
        let attrs = try FileManager.default.attributesOfItem(atPath: src.appendingPathComponent("projekt/glebiej/praca.txt").path)
        try FileManager.default.setAttributes([.modificationDate: attrs[.modificationDate] as Any],
                                              ofItemAtPath: victim.appendingPathComponent("praca.txt").path)
        try FileManager.default.moveItem(at: src.appendingPathComponent("projekt/glebiej"),
                                         to: root.appendingPathComponent("odlozone"))
        try FileManager.default.createSymbolicLink(atPath: src.appendingPathComponent("projekt/glebiej").path,
                                                   withDestinationPath: victim.path)
        let r = await runLocally(Scripts.removeCollected(in: src.path, files: m.files, folders: m.folders, asRoot: false),
                                 in: root)
        #expect(r.exitCode == 65, "\(r.stdoutText)\n\(r.stderrText)")
        #expect(r.stderrText.contains("Odmowa"))
        #expect(FileManager.default.fileExists(atPath: victim.appendingPathComponent("praca.txt").path))
        #expect(!FileManager.default.fileExists(atPath: src.appendingPathComponent("inny/praca.txt").path),
                "the other folders are still cleaned")
    }

    @Test func cleanupScriptsTablesKeepFoldersTogether() {
        let t = CleanupTables(files: [CollectedFile(path: "a/1", modified: 1, size: 1),
                                      CollectedFile(path: "b/2", modified: 2, size: 2),
                                      CollectedFile(path: "a/3", modified: 3, size: 3, isLink: true),
                                      CollectedFile(path: "4", modified: 4, size: 4)],
                              folders: ["a/c", "a", "b"])
        #expect(t.dirs == ["a", "b", ""])
        #expect(t.fileDirs == ["0", "0", "1", "2"])
        #expect(t.fileNames == ["1", "3", "2", "4"])
        #expect(t.fileTimes == ["1", "L", "2", "4"])
        #expect(t.folderDirs == ["0", "2", "2"])
        #expect(t.folderNames == ["c", "a", "b"])
    }

    // MARK: - compression of the transfer

    @Test func pullArchiveCompressesWithGzipAndKeepsTarsExitCode() async throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("cmcr")
        try write(String(repeating: "praca ucznia ", count: 20_000), src.appendingPathComponent("projekt/notatki.txt"))
        let packed = root.appendingPathComponent("packed.bin")
        let r = await runLocally(Scripts.pullArchive(source: src.path, asRoot: false, options: CollectOptions(compress: true)),
                                 in: root, stdoutFile: packed)
        #expect(r.succeeded, "\(r.stderrText)")
        let data = try Data(contentsOf: packed)
        #expect(data.prefix(2) == Data([0x1F, 0x8B]), "gzip stream")
        #expect(data.count < 20_000, "\(data.count) bytes for 260 KB of text")
        let list = await ProcessRunner.run("/usr/bin/tar", ["-tf", packed.path])
        #expect(list.stdoutText.contains("./projekt/notatki.txt"), "the Mac's tar reads it as it is")

        let plain = root.appendingPathComponent("plain.tar")
        let p = await runLocally(Scripts.pullArchive(source: src.path, asRoot: false, options: CollectOptions(compress: false)),
                                 in: root, stdoutFile: plain)
        #expect(p.succeeded)
        #expect(try Data(contentsOf: plain).count > 260_000, "without compression the folder travels as it is")

        // An unreadable file: tar's error code, not gzip's 0.
        let locked = src.appendingPathComponent("projekt/zablokowany.txt")
        try write("x", locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        let f = await runLocally(Scripts.pullArchive(source: src.path, asRoot: false, options: CollectOptions(compress: true)),
                                 in: root, stdoutFile: packed)
        #expect(f.exitCode != 0, "\(f.stderrText)")
    }

    @Test func compressionIsOnByDefaultAndKeptInFilesPreferences() throws {
        #expect(CollectOptions().compress)
        #expect(FilesPreferences().compressTransfers)
        let old = try JSONDecoder().decode(FilesPreferences.self, from: Data(#"{"downloadFolder":"/tmp"}"#.utf8))
        #expect(old.compressTransfers, "older files.json: compression on")
        var p = FilesPreferences()
        p.compressTransfers = false
        let back = try JSONDecoder().decode(FilesPreferences.self, from: JSONEncoder().encode(p))
        #expect(!back.compressTransfers)
        #expect(LessonPlan.end(LessonEndConfig(), settings: AppSettings()).collectOptions.compress)
    }

    // MARK: - Unity caches

    static let unityCacheFolders = ["Library", "Temp", "Logs", "obj"]

    @Test func pullArchiveSkipsUnityCachesOnlyInsideUnityProjects() async throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("cmcr")
        // A project whose name has wildcard characters, a folder that only looks like one, and a Library of its own.
        for project in ["Gra [1] *test*", "Druga gra"] {
            try write("a", src.appendingPathComponent("\(project)/Assets/Scena.unity"))
            try write("p", src.appendingPathComponent("\(project)/ProjectSettings/ProjectVersion.txt"))
            for cache in Self.unityCacheFolders {
                try write("x", src.appendingPathComponent("\(project)/\(cache)/cache.bin"))
            }
            try write("l", src.appendingPathComponent("\(project)/Assets/Library/moj-skrypt.cs"))
        }
        try write("1", src.appendingPathComponent("Gra [1] *test*2/Library/zostaje.txt"))
        try write("2", src.appendingPathComponent("Notatki/Library/zostaje.txt"))
        try write("3", src.appendingPathComponent("Notatki/Assets/zostaje.txt"))
        let packed = root.appendingPathComponent("packed.bin")
        let r = await runLocally(Scripts.pullArchive(source: src.path, asRoot: false,
                                                     options: CollectOptions(compress: true, projectFilesOnly: true)),
                                 in: root, stdoutFile: packed)
        #expect(r.succeeded, "\(r.stderrText)")
        let list = await ProcessRunner.run("/usr/bin/tar", ["-tf", packed.path])
        let names = Set(list.stdoutText.split(separator: "\n").map(String.init))
        for project in ["Gra [1] *test*", "Druga gra"] {
            for cache in Self.unityCacheFolders {
                #expect(!names.contains { $0.hasPrefix("./\(project)/\(cache)/") }, "\(project)/\(cache) was collected")
            }
            #expect(names.contains("./\(project)/Assets/Scena.unity"))
            #expect(names.contains("./\(project)/Assets/Library/moj-skrypt.cs"), "a Library inside Assets is work")
            #expect(names.contains("./\(project)/ProjectSettings/ProjectVersion.txt"))
        }
        #expect(names.contains("./Gra [1] *test*2/Library/zostaje.txt"), "only exactly that project's folders")
        #expect(names.contains("./Notatki/Library/zostaje.txt"), "no ProjectSettings: not a Unity project")
        #expect(r.stderrText.contains("Pominięto pliki, które program odtworzy sam (Library, Logs, Temp, obj) w: Druga gra"))

        // The collected folder itself is a Unity project; and without the option nothing is skipped.
        let solo = root.appendingPathComponent("projekt")
        try write("a", solo.appendingPathComponent("Assets/a.cs"))
        try write("p", solo.appendingPathComponent("ProjectSettings/p.asset"))
        try write("x", solo.appendingPathComponent("Library/x.bin"))
        _ = await runLocally(Scripts.pullArchive(source: solo.path, asRoot: false,
                                                 options: CollectOptions(compress: false, projectFilesOnly: true)),
                             in: root, stdoutFile: packed)
        let soloList = await ProcessRunner.run("/usr/bin/tar", ["-tf", packed.path])
        #expect(!soloList.stdoutText.contains("./Library/") && soloList.stdoutText.contains("./Assets/a.cs"))
        _ = await runLocally(Scripts.pullArchive(source: solo.path, asRoot: false, options: CollectOptions(compress: false)),
                             in: root, stdoutFile: packed)
        let all = await ProcessRunner.run("/usr/bin/tar", ["-tf", packed.path])
        #expect(all.stdoutText.contains("./Library/x.bin"))
    }

    /// Review LAB-09: bsdtar matches an --exclude pattern at the start of any path component unless it begins with „^”, so
    /// „./Library” of a project in the collected folder itself also dropped Assets/Library, a file called Assets/Temp and
    /// Other/<projekt>/Library – student work missing from the teacher's copy without a word in the log.
    @Test func unityCacheExclusionsAreAnchoredAtTheCollectedFolder() async throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let solo = root.appendingPathComponent("MojaGra")
        try write("p", solo.appendingPathComponent("ProjectSettings/ProjectVersion.txt"))
        try write("a", solo.appendingPathComponent("Assets/Gracz.cs"))
        for cache in Self.unityCacheFolders {
            try write("x", solo.appendingPathComponent("\(cache)/cache.bin"))
        }
        let work = ["Assets/Library/Narzedzia.cs", "Assets/Temp", "Assets/Skrypty/Logs/Dziennik.cs", "Assets/obj/model.obj",
                    "Kopie/Library/stara.txt", "Gra/Kopie/Gra/Library/zostaje.txt", "Gra/Assets/Library/moj.cs"]
        for file in work { try write("w", solo.appendingPathComponent(file)) }
        // A nested project whose relative path repeats deeper in the tree.
        try write("p", solo.appendingPathComponent("Gra/ProjectSettings/p.asset"))
        try write("x", solo.appendingPathComponent("Gra/Library/cache.bin"))
        let packed = root.appendingPathComponent("packed.bin")
        for compress in [false, true] {
            let r = await runLocally(Scripts.pullArchive(source: solo.path, asRoot: false,
                                                         options: CollectOptions(compress: compress, projectFilesOnly: true)),
                                     in: root, stdoutFile: packed)
            #expect(r.succeeded, "\(r.stderrText)")
            let list = await ProcessRunner.run("/usr/bin/tar", ["-tf", packed.path])
            let names = Set(list.stdoutText.split(separator: "\n").map(String.init))
            for file in work + ["Assets/Gracz.cs", "ProjectSettings/ProjectVersion.txt"] {
                #expect(names.contains("./\(file)"), "\(file) is student work (compress: \(compress))")
            }
            for cache in Self.unityCacheFolders {
                #expect(!names.contains { $0.hasPrefix("./\(cache)/") }, "\(cache) was collected")
            }
            #expect(!names.contains { $0.hasPrefix("./Gra/Library/") }, "the nested project's Library was collected")
        }
    }

    @Test func onlyProjectFilesAreCollectedUnlessSwitchedOff() throws {
        #expect(!CollectOptions().projectFilesOnly, "cmcr-pull and the file browser copy everything")
        #expect(LessonEndConfig().collectProjectFilesOnly && FilesPreferences().collectProjectFilesOnly)
        // A file of an older version, where the Unity caches were a choice that was off by default.
        let old = try JSONDecoder().decode(LessonEndConfig.self, from: Data(#"{"collect":true,"collectSkipUnityCaches":false}"#.utf8))
        #expect(old.collectProjectFilesOnly && old.collectDesktop)
        var c = LessonEndConfig()
        #expect(LessonPlan.end(c, settings: AppSettings()).collectOptions.projectFilesOnly)
        c.collectProjectFilesOnly = false
        let back = try JSONDecoder().decode(LessonEndConfig.self, from: JSONEncoder().encode(c))
        #expect(!LessonPlan.end(back, settings: AppSettings()).collectOptions.projectFilesOnly)
    }

    // MARK: - progress

    @Test func collectProgressLabelsInPolish() {
        #expect(CollectProgress.size(800) == "800 B")
        #expect(CollectProgress.size(3_400_000) == "3,4 MB")
        #expect(CollectProgress.size(9_960_000) == "10 MB")
        #expect(CollectProgress.size(340_000_000) == "340 MB")
        #expect(CollectProgress.size(1_200_000_000) == "1,2 GB")
        #expect(CollectProgress.speed(11_300_000) == "11 MB/s")
        #expect(CollectProgress.speed(2_700_000) == "2,7 MB/s")
        #expect(CollectProgress.duration(4) == "4 s")
        #expect(CollectProgress.duration(112) == "1 min 52 s")
        #expect(CollectProgress.duration(3780) == "1 h 3 min")
        #expect(CollectProgress.number(20_412) == "20 412")
        #expect(CollectProgress.number(1_200_000) == "1 200 000")
        let down = CollectProgress(phase: .downloading, bytes: 340_000_000, bytesPerSecond: 11_300_000, compressed: true)
        #expect(down.label == "Pobieranie: 340 MB (skompresowane) · 11 MB/s")
        #expect(down.fraction == nil, "the size of a packed folder is not known in advance")
        #expect(CollectProgress(phase: .downloading, bytes: 5_000).label == "Pobieranie: 5,0 KB")
        #expect(CollectProgress(phase: .packing).label == "Pakowanie na komputerze ucznia…")
        #expect(CollectProgress(phase: .unpacking).label == "Rozpakowywanie…")
        let clean = CollectProgress(phase: .cleaning, done: 1_200, total: 20_412)
        #expect(clean.label == "Czyszczenie u ucznia: 1 200 z 20 412 plików")
        #expect(clean.fraction == Double(1_200) / 20_412)
        #expect(CollectProgress(phase: .cleaning, done: 0, total: 1).label == "Czyszczenie u ucznia: 0 z 1 pliku")
        #expect(CollectProgress(phase: .cleaning, done: 9, total: 3).fraction == 1)
    }

    @Test func transferSpeedIsAMovingAverage() {
        var m = TransferRateMeter(window: 5)
        #expect(m.bytesPerSecond == nil)
        m.add(0, at: 0)
        m.add(1_000_000, at: 1)
        #expect(m.bytesPerSecond == 1_000_000)
        for t in 2...10 { m.add(Int64(t) * 1_000_000 + (t > 7 ? 4_000_000 : 0), at: TimeInterval(t)) }
        // Only the last five seconds count: 3 MB/s from 5 s to 10 s plus the jump.
        #expect(m.bytesPerSecond == Double(14_000_000 - 5_000_000) / 5)
        m.add(10, at: 11)  // ssh started over
        #expect(m.bytesPerSecond == nil)
    }

    @Test func progressThrottleLetsPhaseChangesThrough() {
        final class Box: @unchecked Sendable { var seen: [CollectProgress.Phase] = [] }
        let box = Box()
        let t = ProgressThrottle(interval: 60) { box.seen.append($0.phase) }
        t(CollectProgress(phase: .packing))
        t(CollectProgress(phase: .downloading, bytes: 1))
        t(CollectProgress(phase: .downloading, bytes: 2))
        t(CollectProgress(phase: .downloading, bytes: 3))
        t(CollectProgress(phase: .cleaning, done: 1, total: 2))
        #expect(box.seen == [.packing, .downloading, .cleaning])
    }

    @Test func progressLinesStayOutOfTheLog() {
        final class Box: @unchecked Sendable { var out = Data(); var err = Data(); var progress: [[Int]] = [] }
        let box = Box()
        let filter = ProgressLineFilter(next: { channel, data in
            if channel == .stdout { box.out.append(data) } else { box.err.append(data) }
        }) { done, total in box.progress.append([done, total]) }
        let out = filter.output
        out(.stdout, Data("→ Czyszczenie\nCMCR-PRO".utf8))
        out(.stdout, Data("GRESS 500 2000\nZachowano: a.txt\nCMCR-PROGRESS 1000 2000\n".utf8))
        out(.stderr, Data("CMCR-PROGRESS 1 2\n".utf8))
        out(.stdout, Data("bez końca linii".utf8))
        out(.stdout, Data("CMCR-PROGRESS 2000 2000".utf8))
        filter.flush()
        #expect(String(decoding: box.out, as: UTF8.self) == "→ Czyszczenie\nZachowano: a.txt\nbez końca linii")
        #expect(box.progress == [[500, 2000], [1000, 2000], [2000, 2000]])
        #expect(String(decoding: box.err, as: UTF8.self) == "CMCR-PROGRESS 1 2\n", "only stdout carries the markers")
        #expect(ProgressLineFilter.strip(Data("a\nCMCR-PROGRESS 1 2\nb\n".utf8)) == Data("a\nb\n".utf8))
    }

    @Test func cleanupReportsItsProgress() async throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("cmcr")
        for d in 0..<3 {
            for f in 0..<400 { try write("x", src.appendingPathComponent("d\(d)/f\(f).txt")) }
        }
        let m = Operations.collectManifest(src)
        let r = await runLocally(Scripts.removeCollected(in: src.path, files: m.files, folders: m.folders, asRoot: false,
                                                         progress: (done: 100, total: 1300)), in: root)
        #expect(r.succeeded, "\(r.stderrText)")
        let lines = r.stdoutText.split(separator: "\n").filter { $0.hasPrefix("CMCR-PROGRESS ") }
        #expect(lines.first == "CMCR-PROGRESS 600 1300", "\(lines)")
        #expect(lines.last == "CMCR-PROGRESS 1300 1300", "\(lines)")
        let quiet = await runLocally(Scripts.removeCollected(in: src.path, files: [], folders: [], asRoot: false), in: root)
        #expect(!quiet.stdoutText.contains("CMCR-PROGRESS"), "no progress without a total")
    }

    @Test func downloadReportsBytesWhileTheFileGrows() async throws {
        let root = try labDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("archive.tar")
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var seen: [CollectProgress] = []
            func add(_ p: CollectProgress) { lock.lock(); seen.append(p); lock.unlock() }
        }
        let box = Box()
        let r = await Operations.downloadWatched(file, compressed: true, onProgress: { box.add($0) }, interval: 0.05) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let h = try? FileHandle(forWritingTo: file)
            for _ in 0..<10 {
                h?.write(Data(count: 100_000))
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            try? h?.close()
            return CommandResult(exitCode: 0)
        }
        #expect(r.succeeded)
        let count = box.seen.count
        #expect(box.seen.first?.phase == .packing)
        let downloads = box.seen.filter { $0.phase == .downloading }
        #expect(!downloads.isEmpty)
        #expect(downloads.allSatisfy { $0.compressed && $0.bytes > 0 && $0.bytes <= 1_000_000 })
        #expect(zip(downloads, downloads.dropFirst()).allSatisfy { $0.bytes <= $1.bytes })
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(box.seen.count == count, "nothing is reported after the download ended")
    }
}
