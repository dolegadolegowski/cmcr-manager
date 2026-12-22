import Foundation
import Testing
@testable import CMCRCore

/// An application open at a student's is never replaced by an installer from a file or an address
/// (`Scripts.openAppsLibrary`, `Scripts.installLibrary`). The functions run locally in /bin/bash; `ps`, `spctl` and
/// `installer` are stubbed.
@Suite struct OpenAppsInstallTests {
    static func bash(_ script: String, processes: String, dir: URL, allowUnsigned: Bool = true) async throws -> (code: Int32, out: String) {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Applications"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        try processes.write(to: dir.appendingPathComponent("ps"), atomically: true, encoding: .utf8)
        // From a file, not `-c`: Process passes arguments decomposed (NFD), the real scripts arrive as they are.
        let file = dir.appendingPathComponent("script.sh")
        try """
        \(RemoteScript.library)
        CMCR_TMP=\(shQuote(dir.path))/tmp; CMCR_APPS_DIR=\(shQuote(dir.path))/Applications
        \(Scripts.installPrelude(allowUnsigned: allowUnsigned))
        cmcr_ps() { cat \(shQuote(dir.path))/ps; }
        spctl() { echo "no usable signature"; return 3; }
        installer() { echo "INSTALLER $*"; }
        chown() { :; }
        \(script)
        """.write(to: file, atomically: true, encoding: .utf8)
        let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", file.path],
                                        environment: ["BASH_ENV": "", "LC_ALL": "C"], timeout: 120)
        return (r.exitCode, r.stdoutText + r.stderrText)
    }

    static func scratch() throws -> URL {
        let dir = URL(fileURLWithPath: "/private/tmp/cmcr-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func app(_ name: String, in dir: URL, version: String) throws {
        let macos = dir.appendingPathComponent("\(name)/Contents/MacOS")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try Data(version.utf8).write(to: dir.appendingPathComponent("\(name)/Contents/version"))
    }

    /// Paths as `ps` shows them: directly, on the data volume, a helper inside, translocated, in a subfolder; daemons
    /// (uid < 501) and other applications do not count.
    @Test func openBundles() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.path + "/Applications"
        let r = try await Self.bash("""
        cmcr_open_bundles "$CMCR_APPS_DIR"
        echo "--"
        cmcr_open_procs "$CMCR_APPS_DIR" "Gra Zółw.app" | cmcr_users_of
        cmcr_open_procs "$CMCR_APPS_DIR" "gra.app
        Inna.app" | cmcr_users_of
        cmcr_open_procs "$CMCR_APPS_DIR" "Zamknięta.app" | cmcr_users_of
        """, processes: """
          101   501 jan              \(a)/Gra.app/Contents/MacOS/Gra
          102   502 ola              /System/Volumes/Data\(a)/Gra Zółw.app/Contents/Helpers/H.app/Contents/MacOS/H
          103     0 root             \(a)/Gra.app/Contents/MacOS/daemon
          104   503 a+b              /private/var/folders/x/T/AppTranslocation/0A-1/d/Gra.app/Contents/MacOS/Gra
          105   501 jan              /Applications/Gdzie indziej.app/Contents/MacOS/X
          106   501 jan              \(a)/Utilities/N.app/Contents/MacOS/N
          107   501 jan              \(a)/Gra.app/Contents/MacOS/Gra

        """, dir: dir)
        #expect(r.out == """
            101 501 jan\tGra.app
            102 502 ola\tGra Zółw.app
            104 503 a+b\tGra.app
            106 501 jan\tUtilities/N.app
            107 501 jan\tGra.app
            --
            ola
            jan, ?


            """, "\(r.out)")
    }

    @Test func anOpenApplicationIsNotReplaced() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.app("Gra.app", in: dir.appendingPathComponent("Applications"), version: "1")
        try Self.app("Gra.app", in: dir.appendingPathComponent("in"), version: "2")
        let installed = dir.appendingPathComponent("Applications/Gra.app/Contents/version")
        let call = "rc=0; cmcr_install_item \(shQuote(dir.path + "/in/Gra.app"))"
        let open = try await Self.bash(call, processes: "101 501 jan \(dir.path)/Applications/Gra.app/Contents/MacOS/Gra\n", dir: dir)
        #expect(open.code == ScriptCode.caskAppRunning)
        #expect(open.out.contains("↷ Program Gra jest otwarty u: jan – pominięto, nic nie zmieniono"), "\(open.out)")
        #expect(try String(contentsOf: installed, encoding: .utf8) == "1")
        // The signature is still checked, and first.
        let unsigned = try await Self.bash(call, processes: "", dir: dir, allowUnsigned: false)
        #expect(unsigned.code == 1 && unsigned.out.contains("nie instaluję"), "\(unsigned.out)")
        #expect(try String(contentsOf: installed, encoding: .utf8) == "1")
        let closed = try await Self.bash(call, processes: "101 501 jan /Applications/Inna.app/Contents/MacOS/X\n", dir: dir)
        #expect(closed.code == 0, "\(closed.out)")
        #expect(try String(contentsOf: installed, encoding: .utf8) == "2")
    }

    /// Opened while the new copy was being written: found by the second check, right before the swap.
    @Test func openedDuringTheCopy() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.app("Gra.app", in: dir.appendingPathComponent("Applications"), version: "1")
        try Self.app("Gra.app", in: dir.appendingPathComponent("in"), version: "2")
        let r = try await Self.bash("""
        ditto() { command ditto "$@"; echo "101 501 ola $CMCR_APPS_DIR/Gra.app/Contents/MacOS/Gra" > \(shQuote(dir.path))/ps; }
        cmcr_install_item \(shQuote(dir.path + "/in/Gra.app")); echo "rc=$?"; ls -A "$CMCR_APPS_DIR"
        """, processes: "", dir: dir)
        #expect(r.out.contains("otwarty u: ola") && r.out.contains("rc=10\nGra.app\n"), "\(r.out)")
        #expect(try String(contentsOf: dir.appendingPathComponent("Applications/Gra.app/Contents/version"), encoding: .utf8) == "1")
    }

    /// A package that carries an open application is skipped; one that carries another is installed.
    @Test func aPackageWithAnOpenApplicationIsSkipped() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.app("Gra.app", in: dir.appendingPathComponent("root/Applications"), version: "2")
        let pkg = dir.appendingPathComponent("Gra.pkg").path
        let built = await ProcessRunner.run("/usr/bin/pkgbuild", ["--quiet", "--root", dir.path + "/root", "--identifier",
                                                                  "pl.cmcr.unit.gra", "--version", "2", "--install-location", "/", pkg])
        try #require(built.succeeded, "pkgbuild niedostępny")
        let call = "cmcr_install_item \(shQuote(pkg))"
        let open = try await Self.bash(call, processes: "101 501 jan \(dir.path)/Applications/Gra.app/Contents/MacOS/Gra\n", dir: dir)
        #expect(open.code == ScriptCode.caskAppRunning && open.out.contains("Program Gra jest otwarty u: jan"), "\(open.out)")
        #expect(!open.out.contains("INSTALLER"))
        // „Moja Gra.app” is another application than the package's „Gra.app”.
        let other = try await Self.bash(call, processes: "101 501 jan \(dir.path)/Applications/Moja Gra.app/Contents/MacOS/Gra\n", dir: dir)
        #expect(other.code == 0 && other.out.contains("INSTALLER -pkg \(pkg) -target /"), "\(other.out)")
    }

    /// The package's payload is the inside of the application (`--install-location …/X.app`): no path names it. The same
    /// component inside a distribution package.
    @Test func aPackageInstalledAsTheApplicationIsSkipped() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let apps = dir.path + "/Applications"
        try Self.app("Gra & Co.app", in: dir.appendingPathComponent("root"), version: "2")
        // Its name is also that of the component in the distribution package: xar would take it for a regular expression.
        let pkg = dir.path + "/-Żółta C++ (x) [1].a*b.pkg", dist = dir.path + "/Zestaw.pkg"
        let built = await ProcessRunner.run("/usr/bin/pkgbuild", ["--quiet", "--root", dir.path + "/root/Gra & Co.app", "--identifier",
                                                                  "pl.cmcr.unit.gra", "--version", "2", "--install-location",
                                                                  apps + "/Gra & Co.app", pkg])
        try #require(built.succeeded, "pkgbuild niedostępny")
        let product = await ProcessRunner.run("/usr/bin/productbuild", ["--quiet", "--package", pkg, dist])
        try #require(product.succeeded, "productbuild niedostępny")
        for item in [pkg, dist] {
            let call = "cmcr_install_item \(shQuote(item)); rc=$?; ls -d \"$CMCR_TMP\"/pkg-info.* 2>/dev/null; exit $rc"
            let open = try await Self.bash(call, processes: "101 501 jan \(apps)/Gra & Co.app/Contents/MacOS/Gra\n", dir: dir)
            #expect(open.code == ScriptCode.caskAppRunning && open.out.contains("Program Gra & Co jest otwarty u: jan"), "\(open.out)")
            #expect(!open.out.contains("INSTALLER") && !open.out.contains("pkg-info."), "\(open.out)")
            let other = try await Self.bash(call, processes: "101 501 jan \(apps)/Co.app/Contents/MacOS/Gra\n", dir: dir)
            #expect(other.code == 0 && other.out.contains("INSTALLER -pkg \(item) -target /"), "\(other.out)")
        }
    }

    /// The output of a download goes to a log on the iMac: a token in the address does not.
    @Test func theOutputDoesNotShowTheTokenOfAnAddress() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("x".utf8).write(to: dir.appendingPathComponent("Gra.pkg"))
        for (url, shown) in [("file://\(dir.path)/Gra.pkg?token=TAJNE#TAJNE", "→ Pobieranie file://\(dir.path)/Gra.pkg\n"),
                             ("http://jan:TAJNE@x.invalid/Gra.pkg?token=TAJNE", "Podano: http://***@x.invalid/Gra.pkg\n")] {
            let r = try await Self.bash(Scripts.installFromURL(url, allowUnsigned: true).body, processes: "", dir: dir)
            #expect(r.out.contains(shown) && !r.out.contains("TAJNE"), "\(r.out)")
        }
    }

    /// Several items: the rest is installed; a real failure is reported as 1, not as „open”.
    @Test func codesOfSeveralItems() async throws {
        let dir = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try await Self.bash("""
        rc=0; cmcr_worse 10; echo $rc; cmcr_worse 1; echo $rc; cmcr_worse 10; echo $rc; rc=0; cmcr_worse 2; echo $rc
        """, processes: "", dir: dir)
        #expect(r.out == "10\n1\n1\n1\n", "\(r.out)")
    }

    /// The ready-made command of Polecenia must not go round the protection of open applications.
    @Test func readyMadeCommandUpdatesOnlyFormulae() {
        for snippet in Snippet.builtIn where snippet.command.contains("brew upgrade") {
            #expect(snippet.command.contains("brew upgrade --formula"), "\(snippet.name)")
        }
    }
}
