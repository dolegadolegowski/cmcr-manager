import Foundation
import Testing
@testable import CMCRCore

/// „Zbieraj tylko pliki projektów”: `Scripts.projectFilesProgram` with the real tar, and the size check that agrees with it.
@Suite struct ProjectFilesTests {
    private func collect(_ l: KeepMaterialsTests.Lesson, _ options: CollectOptions) throws -> (names: Set<String>, err: String, kb: Int) {
        let (rc, _, err) = try FileSafetyTests.bash(
            "exec > \(shQuote(l.dir.path))/out.tar\n" + Scripts.pullArchive(source: l.student.path, asRoot: false, options: options).body, tmp: l.dir)
        #expect(rc == 0, "\(err)")
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-xf", l.dir.path + "/out.tar", "-C", l.dir.path + "/copy"]
        try? l.fm.removeItem(atPath: l.dir.path + "/copy")
        try l.fm.createDirectory(atPath: l.dir.path + "/copy", withIntermediateDirectories: true)
        p.standardError = pipe
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let names = Set((l.fm.enumerator(atPath: l.dir.path + "/copy")?.allObjects as? [String] ?? []).map(\.precomposedStringWithCanonicalMapping))
        let size = try FileSafetyTests.bash(Scripts.folderSize(source: l.student.path, asRoot: false, options: options).body, tmp: l.dir)
        let kb = size.1.split(separator: "\n").last { $0.hasPrefix("CMCR-SIZE ") }.flatMap { Int($0.dropFirst(10)) }
        return (names, err, try #require(kb))
    }

    @Test func aUnityProjectComesWithoutWhatUnityMakesAgain() throws {
        let l = try KeepMaterialsTests.Lesson()
        let big = String(repeating: "x", count: 300_000)
        let p = "Gra Żółw [1] $"
        let work = ["Assets/Scena.unity", "Assets/Library/moje.cs", "Assets/Build/plan.txt", "Packages/manifest.json",
                    "ProjectSettings/ProjectVersion.txt", "opis gry.docx", "Recordings/film.mov"]
        let rebuilt = ["Library/ArtifactDB", "Temp/a", "Logs/a", "obj/a", "builds/gra.exe", "MemoryCaptures/a.snap", "gra.apk",
                       "Gra_BurstDebugInformation_DoNotShip/a", "Gra.app/Contents/Resources/Data/level0"]
        for f in work { try l.write(l.student, "\(p)/\(f)", "praca") }
        for f in rebuilt { try l.write(l.student, "\(p)/\(f)", big) }
        // Not projects: the same names are a student's folders.
        let other = ["Notatki/Library/zostaje.txt", "Build/zostaje.txt", "Notatki/build/plan.txt", "Moja.app/Contents/Info.plist"]
        for f in other { try l.write(l.student, f, "praca") }
        // A cache that stayed after its project was collected and cleaned.
        try l.write(l.student, "Stara gra/Library/PackageCache/a", big)

        let r = try collect(l, CollectOptions(projectFilesOnly: true))
        for f in work { #expect(r.names.contains("\(p)/\(f)"), "\(f)") }
        for f in other { #expect(r.names.contains(f), "\(f)") }
        for f in rebuilt { #expect(!r.names.contains("\(p)/\(f)"), "\(f)") }
        #expect(!r.names.contains("Stara gra/Library"))
        #expect(r.err.contains("Library") && r.err.contains("builds") && r.err.contains("w: \(p)"), "\(r.err)")
        #expect(r.kb < 10, "the size check counts what is collected: \(r.kb) KB")

        let all = try collect(l, CollectOptions())
        for f in work + rebuilt { #expect(all.names.contains("\(p)/\(f)"), "\(f)") }
        #expect(all.kb > 2_500)
    }

    @Test func dependenciesOfOtherProjectsStayBehind() throws {
        let l = try KeepMaterialsTests.Lesson()
        let rebuilt = ["www/node_modules/react/index.js", "Apka/build/out.bin", "Apka/app/build/x.apk", "Apka/.gradle/a", "py/env/lib/python3.13/a.py", "py/env/bin/python3", "py/env/include/python3.13/a.h",
                       "Gra/bin/activate", "Gra/bin/python3.13", "Gra/lib/python3.13/a.py", "Czysty/bin/pip3", "Czysty/lib/python3.9/a.py",
                       "py/__pycache__/a.pyc", "Java/out/production/A.class", "Mvn/target/a.jar", "Net/bin/a.dll", "Net/obj/a.dll", "iOS/Pods/a",
                       "Godot/.godot/a", "Ue/Intermediate/a", "Ue/Saved/a"]
        let work = ["www/package.json", "www/index.html", "Apka/settings.gradle.kts", "Apka/app/build.gradle", "Apka/app/src/Main.kt", "py/env/moje.py", "Gra/main.py", "Gra/lib/moje.py", "Czysty/a.py", "Czysty/bin2/a", "Java2/.idea/a", "Java2/out/production/A.class", "Java2/out/wynik.txt", "Gra/lib2/a.py", "Gra/share/a.txt",
                    "PyCharm/.idea/misc.xml", "PyCharm/out/wykres.png", "Strona/node_modules/moj.js",
                    "Unity/Assets/a", "Unity/ProjectSettings/a", "Unity/Logs",
                    "py/main.py", "Java/A.java", "Java/A.iml", "Mvn/pom.xml", "Net/a.csproj", "iOS/Podfile", "Godot/project.godot", "Ue/Gra.uproject",
                    "luźne/target/cel.txt", "luźne/out/a.txt", "luźne/bin/a.txt", "luźne/env/a.txt"]
        for f in rebuilt + work + ["py/env/pyvenv.cfg", "Gra/pyvenv.cfg", "Czysty/pyvenv.cfg"] { try l.write(l.student, f, "x") }
        let r = try collect(l, CollectOptions(projectFilesOnly: true))
        for f in rebuilt { #expect(!r.names.contains(f), "\(f)") }
        for f in work { #expect(r.names.contains(f), "\(f)") }
    }

    @Test func onlyWhatThePreparationMovedIsLeftOut() throws {
        let l = try KeepMaterialsTests.Lesson()
        let options = CollectOptions(compress: false, leaveOut: ["old"])
        let past = Date(timeIntervalSinceNow: -400 * 86_400)
        for f in ["Old/2026-12-22_10-15/a.txt", "Old/2026-12-22_10-15 2/b.txt", "Zajęcia/old/2026-12-22_10-15/b.txt", "c.txt"] {
            try l.write(l.student, f, "x")
            try l.fm.setAttributes([.modificationDate: past], ofItemAtPath: l.student.path + "/" + f)
        }
        var r = try collect(l, options)
        #expect(r.names == ["Zajęcia", "Zajęcia/old", "Zajęcia/old/2026-12-22_10-15", "Zajęcia/old/2026-12-22_10-15/b.txt", "c.txt"])
        #expect(!r.err.contains(Scripts.changedAsidePrefix), "\(r.err)")
        // The student's own things in „old”, and a document that was open during the preparation.
        try l.write(l.student, "Old/moja praca.txt", "x")
        try l.write(l.student, "Old/2020-01-01_08-00/x.txt", "x")
        try l.fm.removeItem(atPath: l.student.path + "/Old/2026-12-22_10-15")
        try l.fm.removeItem(atPath: l.student.path + "/Old/2026-12-22_10-15 2")
        r = try collect(l, options)
        #expect(r.names.contains("Old/moja praca.txt") && !r.names.contains("Old/2020-01-01_08-00"))
        #expect(r.err.contains(Scripts.changedAsidePrefix + "Old/2020-01-01_08-00”") && r.err.contains(": x.txt"), "\(r.err)")
    }

    @Test func aStudentsFileNamedOldIsCollected() throws {
        let l = try KeepMaterialsTests.Lesson()
        try l.write(l.student, "old", "x")
        #expect(try collect(l, CollectOptions(compress: false, leaveOut: ["old"])).names == ["old"])
    }
}

/// „Przygotuj komputery”: `ExistingFiles.setAside` run for real in a private folder that plays the student's Desktop.
@Suite struct PrepareDesktopTests {
    static let aside = ExistingFiles.setAside(folder: "Pierwsza gra", stamp: "2026-12-22_10-15")

    @Test func theLessonFolderReplacesEverythingElse() throws {
        let l = try KeepMaterialsTests.Lesson()
        try l.write(l.materials, "zadanie ą.txt", "zadanie")
        try l.write(l.materials, "Gra/Assets/a.cs", "kod")
        try l.write(l.student, "stara praca.txt", "praca")
        try l.write(l.student, "Projekt/Assets/b.cs", "praca 2")
        try l.write(l.student, "-rf", "dziwna nazwa")
        try l.write(l.student, ".ukryty", "zostaje")
        try l.write(l.student, "old/dawno/x.txt", "dawne")
        try l.fm.createSymbolicLink(atPath: l.student.path + "/skrót", withDestinationPath: "/Applications")
        let r = try l.send(existing: Self.aside)
        #expect(r.rc == 0, "\(r.err)")
        #expect(try l.names() == [".ukryty", "Pierwsza gra", "old"])
        #expect(l.read("Pierwsza gra/zadanie ą.txt") == "zadanie" && l.read("Pierwsza gra/Gra/Assets/a.cs") == "kod")
        #expect(try l.names("old/2026-12-22_10-15") == ["-rf", "Projekt", "skrót", "stara praca.txt"])
        #expect(l.read("old/2026-12-22_10-15/Projekt/Assets/b.cs") == "praca 2" && l.read("old/dawno/x.txt") == "dawne")
        let result = try #require(SetAsideResult(output: r.out))
        #expect(result.moved == 4 && result.left == 0 && result.folder == "old/2026-12-22_10-15")

        // Again, for the next class: the first class's folder is set aside whole, nothing is mixed or replaced.
        try l.write(l.student, "Pierwsza gra/zadanie ą.txt", "praca ucznia")
        #expect(try l.send(existing: Self.aside).rc == 0)
        #expect(l.read("Pierwsza gra/zadanie ą.txt") == "zadanie")
        #expect(l.read("old/2026-12-22_10-15 2/Pierwsza gra/zadanie ą.txt") == "praca ucznia")
    }

    @Test func anEmptyDesktopGetsNoOldFolder() throws {
        let l = try KeepMaterialsTests.Lesson()
        try l.write(l.materials, "a.txt", "a")
        #expect(try l.send(existing: Self.aside).rc == 0)
        #expect(try l.names() == ["Pierwsza gra"])
    }

    @Test func aPlantedOldChangesNothing() throws {
        let l = try KeepMaterialsTests.Lesson()
        try l.write(l.materials, "a.txt", "a")
        try l.write(l.student, "praca.txt", "praca")
        let elsewhere = l.dir.appendingPathComponent("gdzie indziej")
        try l.fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try l.fm.createSymbolicLink(atPath: l.student.path + "/old", withDestinationPath: elsewhere.path)
        let r = try l.send(existing: Self.aside)
        #expect(r.rc == 2 && r.err.contains("nie jest folderem"), "\(r.err)")
        #expect(try l.names() == ["old", "praca.txt"] && l.fm.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    @Test func aLockedFileStaysAndIsNamed() throws {
        let l = try KeepMaterialsTests.Lesson()
        try l.write(l.materials, "a.txt", "a")
        try l.write(l.student, "zablokowany.txt", "praca")
        try l.write(l.student, "inny.txt", "praca")
        let locked = l.student.path + "/zablokowany.txt"
        #expect(chflags(locked, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(locked, 0) }
        let r = try l.send(existing: Self.aside)
        #expect(r.rc == 0 && r.err.contains("zostało na Biurku: zablokowany.txt"), "\(r.err)")
        let result = try #require(SetAsideResult(output: r.out))
        #expect(result.moved == 1 && result.left == 1)
        #expect(try l.names() == ["Pierwsza gra", "old", "zablokowany.txt"])
    }

    @Test func anEarlierLessonFolderThatStaysStopsIt() throws {
        let l = try KeepMaterialsTests.Lesson()
        try l.write(l.materials, "a.txt", "nowe")
        try l.write(l.student, "Pierwsza gra/a.txt", "praca")
        try l.write(l.student, "A wcześniejszy.txt", "praca")
        let locked = l.student.path + "/Pierwsza gra"
        #expect(chflags(locked, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(locked, 0) }
        #expect(try l.send(existing: Self.aside).rc == 2)
        #expect(l.read("Pierwsza gra/a.txt") == "praca")
        #expect(try l.names() == ["A wcześniejszy.txt", "Pierwsza gra"], "nothing moved, no empty „old”")
    }

    @Test func templateNames() {
        var t = LessonTemplate(name: "3A", folder: "~/Zajęcia/Pierwsza gra/")
        #expect(t.folderOnDesktop == "Pierwsza gra" && t.nameProblem == nil)
        for bad in ["a/b", "a:b", ".x", "..", "OLD", "a\nb", String(repeating: "ż", count: 150)] {
            t.desktopName = bad
            #expect(t.nameProblem != nil, "\(bad)")
        }
        #expect(LessonTemplate(name: "x").nameProblem != nil)
        if case .success = LessonTemplate(name: "x").items() { Issue.record("a template without a folder") }
    }

    @Test func planAndConfigRoundTrip() throws {
        var c = ClassroomConfig()
        c.templates = [LessonTemplate(name: "3A", folder: "/tmp/x", desktopName: "Gra", wake: false)]
        c.chosenTemplate = c.templates[0].id
        #expect(try JSONDecoder().decode(ClassroomConfig.self, from: JSONEncoder().encode(c)) == c)
        #expect(LessonPlan.prepare(c.templates[0], settings: AppSettings()).steps == [.prepareDesktop])
        #expect(LessonPlan.prepare(LessonTemplate(name: "x"), settings: AppSettings()).steps == [.wake, .prepareDesktop])
    }

    @Test func aPreparedDesktopIsCollectedUntilTheNextPreparation() throws {
        let id = UUID(), now = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        func prepared(_ date: Date) -> [PreparedDesktop] {
            [PreparedDesktop(machineID: id, desktop: "/Users/student/Desktop", name: "Gra", folder: "/tmp/x", date: date)]
        }
        var c = LessonEndConfig()
        let plan = LessonPlan.end(c, settings: AppSettings(), date: now)
        let both = plan.collectSources(on: id, prepared: prepared(now.addingTimeInterval(-3600)))
        #expect(both.map(\.isDesktop) == [false, true])
        #expect(both[1].options(plan.collectOptions).leaveOut == ["old"] && both[1].copyName("imac05") == "imac05 – Biurko")
        #expect(plan.collectSources(on: id, prepared: prepared(now.addingTimeInterval(-86_400))).count == 2, "prepared the day before")
        var done = prepared(now.addingTimeInterval(-90_000))
        done[0].collectedAt = now.addingTimeInterval(-600)
        #expect(plan.collectSources(on: id, prepared: done).count == 2, "the next lesson with the same folder")
        #expect(plan.collectSources(on: id, prepared: prepared(now.addingTimeInterval(60))).count == 1, "prepared for a later one")
        #expect(plan.collectSources(on: UUID(), prepared: prepared(now)).count == 1)
        c.collectDesktop = false
        #expect(LessonPlan.end(c, settings: AppSettings(), date: now).collectSources(on: id, prepared: prepared(now)).count == 1)

        // A Mac that did not answer: both folders wait on the list.
        let dir = try FileSafetyTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let memory = LessonMemory(directory: dir)
        memory.prepared.prepared(prepared(now)[0])
        memory.outstanding.add([Machine(id: id, name: "imac05", address: "x.invalid", user: "u")], plan: plan, reason: "x")
        #expect(memory.outstanding.load().map(\.isDesktop) == [false, true])
        memory.outstanding.collected(id, source: "/Users/student/Desktop")
        #expect(memory.outstanding.load().map(\.isDesktop) == [false])
        #expect(OutstandingWork.list(memory.outstanding.load()).hasPrefix("imac05 ("))
    }

    @Test func workNotCollectedFollowsTheDesktopIntoOld() throws {
        let dir = try FileSafetyTests.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let memory = LessonMemory(directory: dir), desk = "/Users/student/Desktop", now = Date()
        let m = Machine(name: "imac05", address: "x.invalid", user: "u")
        memory.prepared.prepared(PreparedDesktop(machineID: m.id, desktop: desk, name: "A", folder: "/tmp/a", date: now.addingTimeInterval(-7200)))
        #expect(memory.prepared.uncollected(on: [m]) == [m])
        let plan = LessonPlan.end(LessonEndConfig(), settings: AppSettings(), date: now.addingTimeInterval(-3600))
        memory.outstanding.add([m], plan: plan, reason: "x", sources: [LessonSource(path: desk, isDesktop: true)])
        #expect(OutstandingWork.list(memory.outstanding.load()).hasPrefix("imac05 – Biurko ("))

        // Prepared for the next class. Where the answer was lost, the entry stays as it was, but is not struck off.
        #expect(memory.outstanding.collected(m.id, source: desk, since: now).isEmpty)
        memory.outstanding.movedAside(m.id, desktop: desk, to: desk + "/old/2026-12-22_10-15 2")
        #expect(memory.outstanding.collected(m.id, source: desk).isEmpty)
        let e = try #require(memory.outstanding.load().first)
        #expect(e.source == desk + "/old/2026-12-22_10-15 2" && e.place == "imac05 – Biurko")

        // The entry of class A in „old” does not hide that class B's Desktop was not collected either.
        #expect(memory.prepared.uncollected(on: [m], besides: memory.outstanding.load()) == [m])
        memory.prepared.collected(m.id)
        #expect(memory.prepared.uncollected(on: [m]).isEmpty)
        memory.prepared.lessonStarted(on: m.id)
        #expect(memory.prepared.uncollected(on: [m]) == [m])
        memory.outstanding.add([m], plan: plan, reason: "x", sources: [LessonSource(path: desk, isDesktop: true)])
        #expect(memory.prepared.uncollected(on: [m], besides: memory.outstanding.load()).isEmpty)

        // Cut off during the preparation: both places are listed, once; the repeat redirects only the Desktop's entry.
        for _ in 0..<2 { memory.outstanding.movedAside(m.id, desktop: desk, to: desk + "/old/S", perhaps: true) }
        memory.outstanding.movedAside(m.id, desktop: desk, to: desk + "/old/S 2")
        #expect(Set(memory.outstanding.load().map(\.source)) == [desk + "/old/S", desk + "/old/S 2", desk + "/old/2026-12-22_10-15 2"])
    }

    @Test func unchangedTemplateFilesAreNotWork() throws {
        let l = try KeepMaterialsTests.Lesson()
        try l.write(l.materials, "a.txt", "zadanie")
        try l.write(l.student, "Gra/a.txt", "zadanie")
        func verdict() -> CollectedWork.Verdict {
            CollectedWork.examine(l.student, manifest: Operations.collectManifest(l.student), materials: l.materials, under: "Gra").verdict
        }
        #expect(verdict() == .onlyMaterials)
        try l.write(l.student, "Gra/a.txt", "rozwiąza")
        #expect(verdict() == .work)
        let empty = CollectedWork(files: 0, bytes: 0, verdict: .empty), work = CollectedWork(files: 2, bytes: 5, verdict: .work)
        #expect(CollectedWork.together([empty, work]) == work && CollectedWork.together([empty, empty]).verdict == .empty)
    }
}
