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
    let started = Date()
    let r = await runLocally(Scripts.removeCollected(in: src.path, files: m.files, folders: m.folders, asRoot: false),
                             in: root, countStatIn: counter)
    let seconds = Date().timeIntervalSince(started)
    #expect(r.succeeded, "\(r.stdoutText)\n\(r.stderrText)")
    #expect(r.stdoutText.contains("Usunięto z \(src.path) plików: 2000"))
    #expect(FileManager.default.fileExists(atPath: src.path), "the folder itself stays")
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: src.path)) ?? ["?"]).isEmpty)
    // Per file this was 2 + 2 × depth stat calls (over 10 000 here); per folder it is a few per folder and level.
    let stats = lineCount(counter)
    #expect(stats < 20 * (2 * 4 + 4) + 40, "\(stats) stat calls for 2000 files in 20 folders")
    #expect(seconds < 30, "\(seconds) s")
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

@Test func pullArchiveSkipsUnityCachesOnlyInsideUnityProjects() async throws {
    let root = try labDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let src = root.appendingPathComponent("cmcr")
    // A project whose name has wildcard characters, a folder that only looks like one, and a Library of its own.
    for project in ["Gra [1] *test*", "Druga gra"] {
        try write("a", src.appendingPathComponent("\(project)/Assets/Scena.unity"))
        try write("p", src.appendingPathComponent("\(project)/ProjectSettings/ProjectVersion.txt"))
        for cache in CollectOptions.unityCacheFolders {
            try write("x", src.appendingPathComponent("\(project)/\(cache)/cache.bin"))
        }
        try write("l", src.appendingPathComponent("\(project)/Assets/Library/moj-skrypt.cs"))
    }
    try write("1", src.appendingPathComponent("Gra [1] *test*2/Library/zostaje.txt"))
    try write("2", src.appendingPathComponent("Notatki/Library/zostaje.txt"))
    try write("3", src.appendingPathComponent("Notatki/Assets/zostaje.txt"))
    let packed = root.appendingPathComponent("packed.bin")
    let r = await runLocally(Scripts.pullArchive(source: src.path, asRoot: false,
                                                 options: CollectOptions(compress: true, skipUnityCaches: true)),
                             in: root, stdoutFile: packed)
    #expect(r.succeeded, "\(r.stderrText)")
    let list = await ProcessRunner.run("/usr/bin/tar", ["-tf", packed.path])
    let names = Set(list.stdoutText.split(separator: "\n").map(String.init))
    for project in ["Gra [1] *test*", "Druga gra"] {
        for cache in CollectOptions.unityCacheFolders {
            #expect(!names.contains { $0.hasPrefix("./\(project)/\(cache)/") }, "\(project)/\(cache) was collected")
        }
        #expect(names.contains("./\(project)/Assets/Scena.unity"))
        #expect(names.contains("./\(project)/Assets/Library/moj-skrypt.cs"), "a Library inside Assets is work")
        #expect(names.contains("./\(project)/ProjectSettings/ProjectVersion.txt"))
    }
    #expect(names.contains("./Gra [1] *test*2/Library/zostaje.txt"), "only exactly that project's folders")
    #expect(names.contains("./Notatki/Library/zostaje.txt"), "no ProjectSettings: not a Unity project")
    #expect(r.stderrText.contains("Pominięto foldery podręczne Unity (Library, Temp, Logs, obj) w: Druga gra"))

    // The collected folder itself is a Unity project; and without the option nothing is skipped.
    let solo = root.appendingPathComponent("projekt")
    try write("a", solo.appendingPathComponent("Assets/a.cs"))
    try write("p", solo.appendingPathComponent("ProjectSettings/p.asset"))
    try write("x", solo.appendingPathComponent("Library/x.bin"))
    _ = await runLocally(Scripts.pullArchive(source: solo.path, asRoot: false,
                                             options: CollectOptions(compress: false, skipUnityCaches: true)),
                         in: root, stdoutFile: packed)
    let soloList = await ProcessRunner.run("/usr/bin/tar", ["-tf", packed.path])
    #expect(!soloList.stdoutText.contains("./Library/") && soloList.stdoutText.contains("./Assets/a.cs"))
    _ = await runLocally(Scripts.pullArchive(source: solo.path, asRoot: false, options: CollectOptions(compress: false)),
                         in: root, stdoutFile: packed)
    let all = await ProcessRunner.run("/usr/bin/tar", ["-tf", packed.path])
    #expect(all.stdoutText.contains("./Library/x.bin"))
}

@Test func skippingUnityCachesIsOffUnlessChosen() throws {
    #expect(!CollectOptions().skipUnityCaches)
    #expect(!LessonEndConfig().collectSkipUnityCaches)
    #expect(!FilesPreferences().collectSkipUnityCaches)
    let old = try JSONDecoder().decode(LessonEndConfig.self, from: Data(#"{"collect":true}"#.utf8))
    #expect(!old.collectSkipUnityCaches)
    var c = LessonEndConfig()
    #expect(!LessonPlan.end(c, settings: AppSettings()).collectOptions.skipUnityCaches)
    c.collectSkipUnityCaches = true
    let back = try JSONDecoder().decode(LessonEndConfig.self, from: JSONEncoder().encode(c))
    #expect(back.collectSkipUnityCaches)
    #expect(LessonPlan.end(back, settings: AppSettings()).collectOptions.skipUnityCaches)
}
