import Foundation
import Testing
@testable import CMCRCore

/// Lesson materials never overwrite the students' work: `Scripts.pushFinalize(existing: .keep)` run for real in
/// /bin/bash, inside a private folder in /private/tmp.
@Suite struct KeepMaterialsTests {
    static let label = "(materiały 2026-12-21)"

    /// A scratch folder with `materials` (what the teacher sends) and `student` (the destination).
    final class Lesson {
        let dir: URL
        let fm = FileManager.default
        var materials: URL { dir.appendingPathComponent("materials") }
        var student: URL { dir.appendingPathComponent("student") }

        init() throws {
            dir = try FileSafetyTests.scratch()
            try fm.createDirectory(at: materials, withIntermediateDirectories: true)
            try fm.createDirectory(at: student, withIntermediateDirectories: true)
        }
        deinit { try? fm.removeItem(at: dir) }

        func write(_ base: URL, _ path: String, _ text: String) throws {
            let url = base.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func read(_ path: String) -> String? {
            (try? Data(contentsOf: student.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
        }
        func names(_ path: String = "") throws -> [String] {
            try fm.contentsOfDirectory(atPath: student.appendingPathComponent(path).path)
                .map(\.precomposedStringWithCanonicalMapping).sorted()
        }

        /// Packs `materials` as the app does (tar of the items) and unpacks it over `student`.
        func send(mode: String = "", existing: ExistingFiles = .keep(date: "2026-12-21"), prelude: String = "",
                  destination: String? = nil) throws -> (rc: Int32, out: String, err: String, counts: KeptMaterials?) {
            let tar = dir.appendingPathComponent("payload.tar")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            p.arguments = ["-cf", tar.path, "-C", materials.path] + (try fm.contentsOfDirectory(atPath: materials.path)).map { "./" + $0 }
            try p.run()
            p.waitUntilExit()
            try #require(p.terminationStatus == 0)
            let body = Scripts.pushFinalize(remoteTar: tar.path, destination: destination ?? student.path, owner: "", mode: mode,
                                            asRoot: false, existing: existing).body
            let (rc, out, err) = try FileSafetyTests.bash(prelude + body, tmp: dir)
            return (rc, out, err, KeptMaterials(output: out))
        }
    }

    @Test func missingIsAddedIdenticalSkippedDifferentKept() throws {
        let l = try Lesson()
        try l.write(l.materials, "projekt.txt", "wersja nauczyciela")
        try l.write(l.materials, "karta pracy ą.txt", "karta")
        try l.write(l.materials, "nowy.txt", "nowy")
        try l.write(l.materials, "Lekcja 1/zadanie.txt", "zadanie")
        try l.write(l.materials, "Lekcja 1/dane.csv", "1;2")
        try l.write(l.student, "projekt.txt", "praca ucznia")
        try l.write(l.student, "karta pracy ą.txt", "karta")
        try l.write(l.student, "Lekcja 1/zadanie.txt", "rozwiązanie ucznia")
        try l.write(l.student, "Lekcja 1/moje.txt", "moje")
        let r = try l.send()
        #expect(r.rc == 0, "\(r.out)\(r.err)")
        #expect(r.counts == KeptMaterials(new: 2, same: 1, kept: 2))
        #expect(l.read("projekt.txt") == "praca ucznia")
        #expect(l.read("projekt \(Self.label).txt") == "wersja nauczyciela")
        #expect(l.read("Lekcja 1/zadanie.txt") == "rozwiązanie ucznia")
        #expect(l.read("Lekcja 1/zadanie \(Self.label).txt") == "zadanie")
        #expect(l.read("Lekcja 1/dane.csv") == "1;2" && l.read("Lekcja 1/moje.txt") == "moje" && l.read("nowy.txt") == "nowy")
        #expect(try l.names().count == 5)
        #expect(r.out.contains("– zostawiono u ucznia: projekt.txt (materiały obok: „projekt \(Self.label).txt”)"))
        #expect(!r.out.contains("✔ \(l.student.path)/projekt.txt") && r.out.contains("✔ \(l.student.path)/nowy.txt"))
        #expect(r.out.contains("– zostawiono u ucznia: Lekcja 1/zadanie.txt (materiały obok: „zadanie \(Self.label).txt”)"))

        // The same lesson again ("Powtórz na nieudanych"): nothing changes, nothing is added a second time.
        let again = try l.send()
        #expect(again.rc == 0 && again.counts == KeptMaterials(new: 0, same: 3, kept: 2), "\(again.out)\(again.err)")
        #expect(try l.names().count == 5 && l.names("Lekcja 1").count == 4)
        #expect(again.out.contains("materiały już są obok"))
    }

    @Test func aTakenNameBesideIsNotOverwritten() throws {
        let l = try Lesson()
        try l.write(l.materials, "projekt.txt", "wersja 3")
        try l.write(l.student, "projekt.txt", "praca")
        try l.write(l.student, "projekt \(Self.label).txt", "wersja 1 z notatkami ucznia")
        try l.write(l.student, "projekt (materiały 2026-12-21 2).txt", "wersja 2")
        let r = try l.send()
        #expect(r.rc == 0 && r.counts?.kept == 1, "\(r.out)\(r.err)")
        #expect(l.read("projekt.txt") == "praca")
        #expect(l.read("projekt \(Self.label).txt") == "wersja 1 z notatkami ucznia")
        #expect(l.read("projekt (materiały 2026-12-21 2).txt") == "wersja 2")
        #expect(l.read("projekt (materiały 2026-12-21 3).txt") == "wersja 3")
    }

    @Test func namesWithoutAnExtensionGetTheLabelAtTheEnd() throws {
        let l = try Lesson()
        let long = String(repeating: "ż", count: 120) + ".txt"          // 244 bytes: no room for the label
        let expected = ["Makefile": "Makefile \(Self.label)", ".env": ".env \(Self.label)",
                        ".ustawienia.json": ".ustawienia \(Self.label).json", "kopia.tar.gz": "kopia \(Self.label).tar.gz",
                        "Lekcja 1. Wstęp": "Lekcja 1. Wstęp \(Self.label)", "-n.txt": "-n \(Self.label).txt",
                        "a.b.c": "a.b \(Self.label).c"]
        for name in Array(expected.keys) + [long] {
            try l.write(l.materials, name, "nauczyciel")
            try l.write(l.student, name, "uczeń")
        }
        let r = try l.send()
        #expect(r.rc == 0 && r.counts == KeptMaterials(new: 0, same: 0, kept: 8), "\(r.out)\(r.err)")
        for (name, beside) in expected {
            #expect(l.read(name) == "uczeń" && l.read(beside) == "nauczyciel", "\(name)")
        }
        let cut = try #require(try l.names().first { $0.hasPrefix("żżż") && $0.hasSuffix("\(Self.label).txt") })
        #expect(cut.utf8.count <= 255 && l.read(cut) == "nauczyciel" && l.read(long) == "uczeń")
    }

    /// A file, a folder and a link of the same name are different things: the student's stays whatever it is.
    @Test func typeClashesKeepTheStudentsItem() throws {
        let l = try Lesson()
        let outside = l.dir.appendingPathComponent("cudze")
        try l.write(outside, "tajne.txt", "tajne")
        try l.write(l.materials, "A", "plik nauczyciela")
        try l.write(l.student, "A/praca.txt", "praca")
        try l.write(l.materials, "B/zadanie.txt", "zadanie")
        try l.write(l.student, "B", "plik ucznia")
        // The student's links: to a folder (never entered) and to a file with the same content (never followed).
        try l.write(l.materials, "C/tajne.txt", "nadpisane")
        try l.fm.createSymbolicLink(at: l.student.appendingPathComponent("C"), withDestinationURL: outside)
        try l.write(l.materials, "D.txt", "tajne")
        try l.fm.createSymbolicLink(at: l.student.appendingPathComponent("D.txt"),
                                    withDestinationURL: outside.appendingPathComponent("tajne.txt"))
        // The teacher's links: missing, the same and another target.
        for (name, target) in [("nowy", "D.txt"), ("ten sam", "D.txt"), ("inny", "D.txt")] {
            try l.fm.createSymbolicLink(atPath: l.materials.appendingPathComponent(name).path, withDestinationPath: target)
        }
        try l.fm.createSymbolicLink(atPath: l.student.appendingPathComponent("ten sam").path, withDestinationPath: "D.txt")
        try l.fm.createSymbolicLink(atPath: l.student.appendingPathComponent("inny").path, withDestinationPath: "A")
        let r = try l.send()
        #expect(r.rc == 0 && r.counts == KeptMaterials(new: 1, same: 1, kept: 5), "\(r.out)\(r.err)")
        #expect(l.read("A/praca.txt") == "praca" && l.read("A \(Self.label)") == "plik nauczyciela")
        #expect(l.read("B") == "plik ucznia" && l.read("B \(Self.label)/zadanie.txt") == "zadanie")
        #expect(try String(contentsOf: outside.appendingPathComponent("tajne.txt"), encoding: .utf8) == "tajne")
        #expect(try l.fm.contentsOfDirectory(atPath: outside.path) == ["tajne.txt"])
        #expect(l.read("C \(Self.label)/tajne.txt") == "nadpisane")
        let link = { (n: String) in try? l.fm.destinationOfSymbolicLink(atPath: l.student.appendingPathComponent(n).path) }
        #expect(link("nowy") == "D.txt" && link("ten sam") == "D.txt" && link("inny") == "A")
        #expect(link("inny \(Self.label)") == "D.txt")
        #expect(link("D.txt") != nil && link("D \(Self.label).txt") == nil && l.read("D \(Self.label).txt") == "tajne")
    }

    /// A pipe a student left under the name must not hang the script.
    @Test func aStudentsPipeIsNotOpened() throws {
        let l = try Lesson()
        try l.write(l.materials, "plik.txt", "")
        #expect(mkfifo(l.student.appendingPathComponent("plik.txt").path, 0o644) == 0)
        let r = try l.send()
        #expect(r.rc == 0 && r.counts?.kept == 1, "\(r.out)\(r.err)")
        #expect(l.read("plik \(Self.label).txt") == "")
    }

    @Test func packagesAreHandledAsAWhole() throws {
        let l = try Lesson()
        for app in ["Ta sama.app", "Inna.app", "Nowa.app"] {
            try l.write(l.materials, app + "/Contents/Info.plist", "1")
            try l.write(l.materials, app + "/Contents/MacOS/x", "nauczyciel")
        }
        try l.write(l.student, "Ta sama.app/Contents/Info.plist", "1")
        try l.write(l.student, "Ta sama.app/Contents/MacOS/x", "nauczyciel")
        try l.write(l.student, "Inna.app/Contents/Info.plist", "1")
        try l.write(l.student, "Inna.app/Contents/MacOS/x", "uczeń")
        // One more file inside makes a package different, too.
        try l.write(l.materials, "Notatki.rtfd/TXT.rtf", "tekst")
        try l.write(l.student, "Notatki.rtfd/TXT.rtf", "tekst")
        try l.write(l.student, "Notatki.rtfd/obraz.png", "obraz ucznia")
        let r = try l.send()
        #expect(r.rc == 0 && r.counts == KeptMaterials(new: 1, same: 1, kept: 2), "\(r.out)\(r.err)")
        #expect(l.read("Inna.app/Contents/MacOS/x") == "uczeń")
        #expect(try l.names("Inna.app/Contents") == ["Info.plist", "MacOS"])
        #expect(l.read("Inna \(Self.label).app/Contents/MacOS/x") == "nauczyciel")
        #expect(l.read("Notatki \(Self.label).rtfd/TXT.rtf") == "tekst")
        #expect(try l.names("Notatki.rtfd") == ["TXT.rtf", "obraz.png"])
        #expect(try l.names() == ["Inna \(Self.label).app", "Inna.app", "Notatki \(Self.label).rtfd", "Notatki.rtfd",
                                  "Nowa.app", "Ta sama.app"])
    }

    /// NFC and NFD spellings are one name on the Mac: the student's file is found, not doubled.
    @Test func unicodeSpellingsAreOneName() throws {
        let l = try Lesson()
        let nfc = "Zażółć é.txt".precomposedStringWithCanonicalMapping, nfd = nfc.decomposedStringWithCanonicalMapping
        try l.write(l.materials, nfd, "nauczyciel")
        try l.write(l.student, nfc, "uczeń")
        try l.write(l.materials, "pakiet.bundle/" + nfc, "x")
        try l.write(l.student, "pakiet.bundle/" + nfd, "x")
        let r = try l.send()
        #expect(r.rc == 0 && r.counts == KeptMaterials(new: 0, same: 1, kept: 1), "\(r.out)\(r.err)")
        #expect(l.read(nfc) == "uczeń" && l.read("Zażółć é \(Self.label).txt") == "nauczyciel")
        #expect(try l.names().count == 3)
    }

    @Test func modesApplyToSentFilesOnlyAndFinderFilesAreLeftOut() throws {
        let l = try Lesson()
        try l.write(l.materials, "Projekt/a.txt", "nowy")
        try l.write(l.materials, "Projekt/b.txt", "nauczyciel")
        try l.write(l.materials, "Projekt/.DS_Store", "finder nauczyciela")
        try l.write(l.materials, "Nowy/.DS_Store", "finder nauczyciela")
        try l.write(l.materials, "Nowy/c.txt", "c")
        try l.write(l.student, "Projekt/b.txt", "uczeń")
        try l.write(l.student, "Projekt/.DS_Store", "finder ucznia")
        try l.fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: l.student.appendingPathComponent("Projekt/b.txt").path)
        let r = try l.send(mode: "777")
        #expect(r.rc == 0 && r.counts == KeptMaterials(new: 2, same: 0, kept: 1), "\(r.out)\(r.err)")
        let mode = { (p: String) in
            (try? l.fm.attributesOfItem(atPath: l.student.appendingPathComponent(p).path))?[.posixPermissions] as? Int
        }
        #expect(mode("Projekt/a.txt") == 0o666 && mode("Projekt/b \(Self.label).txt") == 0o666)
        #expect(mode("Projekt/b.txt") == 0o600)
        #expect(mode("Nowy") == 0o777 && mode("Projekt") == 0o777)
        #expect(try l.names("Nowy") == ["c.txt"])
        #expect(l.read("Projekt/.DS_Store") == "finder ucznia")
        #expect(try l.names("Projekt") == [".DS_Store", "a.txt", "b \(Self.label).txt", "b.txt"])
    }

    /// An item that cannot be written is reported and fails the step; the rest arrives, the student's files stay.
    @Test func aFailureLosesNothing() throws {
        let l = try Lesson()
        try l.write(l.materials, "Zamknięty/nowy.txt", "nowy")
        try l.write(l.materials, "Zamknięty/praca.txt", "nauczyciel")
        try l.write(l.materials, "zwykły.txt", "zwykły")
        try l.write(l.student, "Zamknięty/praca.txt", "uczeń")
        let locked = l.student.appendingPathComponent("Zamknięty").path
        try l.fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked)
        defer { try? l.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        let r = try l.send()
        #expect(r.rc == 1 && r.err.contains("✘") && r.err.contains("Zamknięty/nowy.txt"), "\(r.out)\(r.err)")
        #expect(l.read("Zamknięty/praca.txt") == "uczeń" && l.read("zwykły.txt") == "zwykły")
        #expect(try l.names("Zamknięty") == ["praca.txt"])
        #expect(!r.out.contains("✔ \(l.student.path)/Zamknięty"))
    }

    /// The destination itself is a link the student planted: refused as for every push.
    @Test func aPlantedDestinationIsRefused() throws {
        let l = try Lesson()
        try l.write(l.materials, "plik.txt", "x")
        let link = l.dir.appendingPathComponent("podstawiony")
        try l.fm.createSymbolicLink(at: link, withDestinationURL: l.student)
        let r = try l.send(destination: link.path)
        #expect(r.rc == 2 && r.err.contains("Odmowa"), "\(r.out)\(r.err)")
        #expect(try l.names().isEmpty)
    }

    /// Thousands of files, a third of them changed: one process does it all (no `cmp`, `mv` or `chmod` per file).
    @Test func manyFilesNeedNoProcessEach() throws {
        let l = try Lesson()
        for i in 0..<3000 {
            let path = "Gra/Assets/\(i / 100)/plik \(i).asset"
            try l.write(l.materials, path, "nauczyciel \(i)")
            if i % 3 != 0 { try l.write(l.student, path, i % 3 == 1 ? "nauczyciel \(i)" : "uczeń \(i)") }
        }
        let calls = l.dir.appendingPathComponent("procesy")
        let count = ["chmod", "chown", "mv", "cmp", "ditto", "ln", "cp", "stat"].map {
            "\($0)() { echo \($0) >> \(shQuote(calls.path)); command \($0) \"$@\"; }"
        }.joined(separator: "\n") + "\n"
        let r = try l.send(mode: "777", prelude: count)
        #expect(r.rc == 0 && r.counts == KeptMaterials(new: 1000, same: 1000, kept: 1000), "\(r.err)")
        #expect(l.read("Gra/Assets/0/plik 2.asset") == "uczeń 2")
        #expect(l.read("Gra/Assets/0/plik 2 \(Self.label).asset") == "nauczyciel 2")
        let processes = (try? String(contentsOf: calls, encoding: .utf8))?.split(separator: "\n").count ?? 0
        #expect(processes < 60, "\(processes) procesów")
    }

    /// „Zastąp pliki uczniów” and every other push work as before.
    @Test func replacingStaysTheDefaultOfAPush() throws {
        let l = try Lesson()
        try l.write(l.materials, "projekt.txt", "nauczyciel")
        try l.write(l.student, "projekt.txt", "uczeń")
        let r = try l.send(existing: .replace)
        #expect(r.rc == 0 && l.read("projekt.txt") == "nauczyciel" && r.counts == nil, "\(r.out)\(r.err)")
        #expect(try l.names() == ["projekt.txt"])
        let plain = Scripts.pushFinalize(remoteTar: "/tmp/x.tar", destination: "/Users/x", owner: "", mode: "", asRoot: true).body
        #expect(!plain.contains("/usr/bin/perl"))
    }

    @Test func thePerlProgramCompiles() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-wc", "-e", Scripts.keepProgram]
        let err = Pipe()
        p.standardError = err
        try p.run()
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(p.terminationStatus == 0 && text == "-e syntax OK\n", "\(text)")
    }

    // MARK: - Plan, configuration and texts

    @Test func theLessonKeepsStudentsFilesUnlessAskedOtherwise() throws {
        var c = LessonStartConfig()
        c.sendMaterials = true
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour) = (2026, 12, 21, 12)
        let day = try #require(Calendar(identifier: .gregorian).date(from: parts))
        let keep = LessonPlan.start(c, settings: AppSettings(), date: day)
        #expect(keep.materialsExisting == .keep(date: "2026-12-21") && !keep.replacesStudentFiles)
        c.replaceMaterials = true
        let replace = LessonPlan.start(c, settings: AppSettings(), date: day)
        #expect(replace.materialsExisting == .replace && replace.replacesStudentFiles)
        // Nothing to confirm when no materials are sent.
        c.sendMaterials = false
        #expect(!LessonPlan.start(c, settings: AppSettings()).replacesStudentFiles)
    }

    @Test func olderConfigurationsKeepStudentsFiles() throws {
        let old = try JSONDecoder().decode(LessonStartConfig.self, from: Data(#"{"sendMaterials": true}"#.utf8))
        #expect(old.sendMaterials && !old.replaceMaterials)
        var c = LessonStartConfig()
        c.replaceMaterials = true
        #expect(try JSONDecoder().decode(LessonStartConfig.self, from: JSONEncoder().encode(c)) == c)
    }

    @Test func theStepResultIsPlainPolish() {
        #expect(KeptMaterials(new: 12, same: 4, kept: 3).summary == "12 nowych, 3 zostawiono, bo uczeń je zmienił")
        #expect(KeptMaterials(new: 1, same: 0, kept: 1).summary == "1 nowy, 1 zostawiono, bo uczeń go zmienił")
        #expect(KeptMaterials(new: 2, same: 0, kept: 0).summary == "2 nowe")
        #expect(KeptMaterials(new: 0, same: 7, kept: 0).summary == "bez zmian")
        #expect(KeptMaterials(output: "→ x\nRazem: nowe 12, bez zmian 5, zostawione u ucznia 3\n") == KeptMaterials(new: 12, same: 5, kept: 3))
        #expect(KeptMaterials(output: "✔ /Users/x/plik") == nil)
    }
}
