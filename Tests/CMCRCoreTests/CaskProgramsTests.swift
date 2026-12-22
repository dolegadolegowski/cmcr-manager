import Foundation
import Testing
@testable import CMCRCore

@Suite("Programy z Homebrew")
struct CaskProgramsTests {
    static let imac1 = Machine(name: "imac01", address: "192.0.2.1", user: "admin"), imac2 = Machine(name: "imac02", address: "192.0.2.2", user: "admin")

    static func cask(_ token: String, _ name: String, _ installed: String, _ latest: String, artifacts: String? = nil,
                     extra: String = "") -> String {
        let app = artifacts ?? #"[{"uninstall":[{"quit":"x.y"}]},{"app":["\#(name).app"],"target":"/Applications/\#(name).app"}]"#
        return #"{"token":"\#(token)","name":["\#(name)"],"installed":"\#(installed)","version":"\#(latest)"\#(extra),"artifacts":\#(app)}"#
    }

    static func output(_ casks: [String], apps: [String] = [], open: [String] = [], run: String = "") -> String {
        let json = Data(#"{"formulae":[],"casks":[\#(casks.joined(separator: ","))]}"#.utf8).base64EncodedString()
        return (["CMCR:CASKS\tinfo\t\t"] + apps.map { "CMCR:CASKS\tapp\t\($0)" } + open.map { "CMCR:CASKS\topen\t\($0)" }
            + (run.isEmpty ? [] : ["CMCR:CASKS\trun\t\(run)"]) + ["CMCR:CASKS\tjson\t\(json)", ""]).joined(separator: "\n")
    }

    static func program(_ cask: String, apps: [String] = ["Kafle.app\t1.0"], open: [String] = []) throws -> CaskProgram {
        try #require(CaskInventory.parse(output([cask], apps: apps, open: open))?.programs.first)
    }

    @Test("Program: wersje, aplikacja, konta, które mają go otwartego")
    func parsing() throws {
        let p = try Self.program(Self.cask("kafle", "Kafle", "1.0", "2.0"), open: ["kafle.app\tjan", "Kafle.app\tola", "Inna.app\tewa"])
        #expect(p.state == .outdated)
        #expect(p.openUsers == ["jan", "ola"])
        #expect(p.app?.appName == "Kafle.app")
        #expect(p.app?.mayBeClosed == false)
        #expect(CaskInventory.parse("Homebrew: coś innego") == nil)
        #expect(CaskInventory.parse("CMCR:CASKS\tjson\tnie-base64") == nil)
    }

    @Test("Czego nie da się bezpiecznie zaktualizować: nazwane, bez aplikacji do aktualizacji")
    func problems() throws {
        func state(_ artifacts: String?, extra: String = "", token: String = "kafle", apps: [String] = ["Kafle.app\t1.0"]) throws -> CaskProgram.State {
            let p = try Self.program(Self.cask(token, "Kafle", "1.0", "2.0", artifacts: artifacts, extra: extra), apps: apps)
            #expect(p.app == nil)
            return p.state
        }
        #expect(try state(#"[{"app":["Kafle.app"]},{"pkg":["x.pkg"]}]"#) == .blocked(.package))
        #expect(try state(#"[{"installer":[{"script":{}}]}]"#) == .blocked(.package))
        #expect(try state(#"[{"font":["x.ttf"]}]"#) == .blocked(.noApp))
        #expect(try state(#"[{"app":["Kafle.app"],"target":"/Users/jan/Kafle.app"}]"#) == .blocked(.elsewhere))
        #expect(try state(#"[{"app":["Kafle.app"]},{"uninstall":[{"quit":"x","on_upgrade":"quit"}]}]"#) == .blocked(.quitsPrograms))
        #expect(try state(nil, apps: []) == .blocked(.missingApp("Kafle.app")))
        #expect(try state(nil, extra: #","pinned":true"#) == .blocked(.pinned))
        #expect(try state(nil, extra: #","disabled":true"#) == .blocked(.disabled))
        #expect(try state(nil, token: "x; rm") == .blocked(.badToken))
    }

    @Test("Program zaktualizowany samodzielnie jest aktualny; bez własnej aktualizacji liczy się wersja z Homebrew")
    func selfUpdated() throws {
        let auto = #","auto_updates":true"#
        #expect(try Self.program(Self.cask("kafle", "Kafle", "1.0", "2.0", extra: auto), apps: ["Kafle.app\t2.0.1"]).state == .current)
        #expect(try Self.program(Self.cask("kafle", "Kafle", "1.0", "2.0", extra: auto), apps: ["Kafle.app\t1.5"]).shownVersion == "1.5")
        #expect(try Self.program(Self.cask("kafle", "Kafle", "1.0", "2.0"), apps: ["Kafle.app\t2.0.1"]).state == .outdated)
        #expect(try Self.program(Self.cask("kafle", "Kafle", "2.0", "2.0", artifacts: #"[{"pkg":["x"]}]"#)).state == .current)
    }

    static func checked() throws -> [(host: Machine, inventory: CaskInventory)] {
        let apps = ["Kafle.app\t1.0", "Lisek.app\t1.0", "Android Studio.app\t1"]
        let studio = cask("android-studio", "Android Studio", "1", "2"), package = cask("pakiet", "Pakiet", "1", "2", artifacts: #"[{"pkg":["x"]}]"#)
        let a = output([cask("kafle", "Kafle", "1.0", "2.0"), cask("lisek", "Lisek", "1.0", "2.0"), studio, package], apps: apps, open: ["Kafle.app\tjan"])
        let b = output([cask("kafle", "Kafle", "1.5", "2.0"), cask("lisek", "Lisek", "2.0", "2.0")], apps: apps)
        return [(imac1, try #require(CaskInventory.parse(a))), (imac2, try #require(CaskInventory.parse(b)))]
    }

    @Test("Zestawienie: jeden wiersz na program, wersje, komputery i konta; Android Studio i pakiety osobno")
    func overview() throws {
        let o = CaskOverview(try Self.checked())
        #expect(o.outdated.map(\.line) == [
            "Kafle: 1.0, 1.5 → 2.0, na 2 komputerach: imac01, imac02; otwarty u: imac01 (jan)",
            "Lisek: 1.0 → 2.0, na 1 komputerze: imac01",
        ])
        #expect(o.androidStudio?.token == "android-studio")
        #expect(o.blocked.map(\.token) == ["pakiet"])
        #expect(o.current.isEmpty)
    }

    @Test("Plan nigdy nie obejmuje Android Studio ani programu z pakietu, także gdy je wskazano")
    func plan() throws {
        let checked = try Self.checked()
        let all = CaskUpdatePlan(checked)
        #expect(all.targets.map(\.name) == ["imac01", "imac02"])
        #expect(all.programs[Self.imac1.id]?.map(\.token) == ["kafle", "lisek"])
        #expect(all.programs[Self.imac2.id]?.map(\.token) == ["kafle"])
        #expect(CaskUpdatePlan(checked, tokens: ["android-studio", "pakiet"]).isEmpty)
        #expect(CaskUpdatePlan(checked, tokens: ["lisek"]).targets.map(\.name) == ["imac01"])
        #expect(all.confirmation(parallel: 3).hasPrefix("2 programy zostaną zaktualizowane na 2 komputerach; naraz pobierają najwyżej 2 komputery."))
    }

    @Test("Nazwy z komputera nie przemycają sekwencji sterujących")
    func escaping() throws {
        let p = CaskProgram(token: "a", title: "Zły\u{1B}[2J", installed: "1\u{1B}[0m", latest: "2")
        let row = CaskOverview.Row(token: "a", title: p.title, places: [.init(host: Self.imac1, program: p)])
        #expect(!row.line.contains("\u{1B}"))
    }

    static func result(_ code: Int32, _ out: String = "") -> CommandResult {
        CommandResult(exitCode: code, stdout: Data(out.utf8), started: true, endCode: code)
    }

    static func programs(_ tokens: String...) -> [CaskProgram] {
        tokens.map { CaskProgram(token: $0, title: $0.uppercased(), installed: "1", latest: "2",
                                 app: CaskApp(token: $0, appName: "\($0).app", title: $0.uppercased())) }
    }

    @Test("Kilka programów: otwarty i nieudany nie zatrzymują reszty; brew update tylko raz")
    func sequence() async {
        var refreshes: [Bool] = []
        let (r, outcomes) = await Operations.updateCasks(Self.programs("a", "b", "c", "d"), handle: nil, onOutput: nil) { app, refresh in
            refreshes.append(refresh)
            switch app.token {
            case "a": return Self.result(1)
            case "b": return Self.result(ScriptCode.caskAppRunning, "↷ Program B jest otwarty u: jan – pominięto\n")
            case "c": return Self.result(0, "✔ Program C jest aktualny (2) – pominięto.\n")
            default: return Self.result(0, "✔ Program D 2 zainstalowany (był 1).\n")
            }
        }
        #expect(refreshes == [true, true, false, false])
        #expect(outcomes == ["a": .failed, "b": .open(["jan"]), "c": .current, "d": .updated])
        #expect(r.exitCode == 1)
        #expect(r.stdoutText == "Zaktualizowane: D; już aktualne: C; pominięte, bo otwarte: B (jan); nieudane: A\n")
    }

    @Test("Zajęty Homebrew i zatrzymane pobieranie kończą pracę na komputerze", arguments:
        [ScriptCode.brewBusy, ScriptCode.downloadStalled, ScriptCode.caskTimedOut])
    func stops(code: Int32) async {
        let (r, outcomes) = await Operations.updateCasks(Self.programs("a", "b"), handle: nil, onOutput: nil) { _, _ in Self.result(code) }
        #expect(r.exitCode == code)
        #expect(outcomes == ["a": .failed, "b": .notStarted])
    }

    @Test("Same pominięte programy: kod „otwarty u ucznia”; Android Studio nigdy tą drogą")
    func onlyOpen() async {
        let (r, _) = await Operations.updateCasks(Self.programs("a"), handle: nil, onOutput: nil) { _, _ in Self.result(ScriptCode.caskAppRunning) }
        #expect(r.exitCode == ScriptCode.caskAppRunning)
        var studio = Self.programs("x")[0]; studio.app = .androidStudio
        var ran = false
        _ = await Operations.updateCasks([studio], handle: nil, onOutput: nil) { _, _ in ran = true; return Self.result(0) }
        #expect(!ran)
    }

    @Test("Zamykania i przejmowania nie da się włączyć dla innego programu niż Android Studio")
    func neverClosed() {
        let other = Scripts.caskUpgrade(Self.programs("a")[0].app!, running: .quit(users: ["jan"]), adoptManual: true).body
        #expect(other.contains("QUIT=0; ADOPT=0"))
        #expect(Scripts.caskUpgrade(.androidStudio, running: .quit(users: ["jan"])).body.contains("QUIT=1; ADOPT=0"))
    }
}
