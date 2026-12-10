import Foundation
import Testing
@testable import CMCRCore

/// Speed test of the connection with the iMacs (lab update „Prędkość”): the open standard input, the stream parser and
/// the arithmetic, the policy of the automatic samples, the saved state and the report columns.
@Suite(.serialized)
struct LabSpeedTests {
    // MARK: - StdinChannel

    @Test func channelAnswersLinesAsTheyArrive() async {
        let channel = StdinChannel()
        let seen = Locked([String]())
        let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c",
                                                      "IFS= read -r p; echo \"pw=$p\"; read a; echo \"a=$a\"; read b; echo \"b=$b\""],
                                        stdin: Data("sekret\n".utf8), stdinChannel: channel) { kind, data in
            guard kind == .stdout else { return }
            let text = String(decoding: data, as: UTF8.self)
            let lines = seen.withValue { $0.append(text); return $0.joined() }
            // Each answer only after the line before it was printed: the input stays open in between.
            if lines.hasSuffix("pw=sekret\n") { channel.send(Data("jeden\n".utf8)) }
            if lines.hasSuffix("a=jeden\n") { channel.send(Data("dwa\n".utf8)); channel.finish() }
        }
        #expect(r.exitCode == 0)
        #expect(r.stdoutText == "pw=sekret\na=jeden\nb=dwa\n")
    }

    @Test func channelSendsRepeatedBlocksAndEndsTheInput() async {
        let channel = StdinChannel()
        let block = Data(repeating: 0x0A, count: 100_000)
        let total = 8 << 20
        let sent = Locked(-1)
        let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", "echo start; wc -c | tr -d ' '"],
                                        timeout: 60, stdinChannel: channel) { kind, data in
            guard kind == .stdout, String(decoding: data, as: UTF8.self).hasPrefix("start") else { return }
            channel.sendRepeating(block, total: total) { n in
                sent.withValue { $0 = n }
                channel.finish()
            }
        }
        #expect(r.stdoutText == "start\n\(total)\n")
        #expect(sent.withValue { $0 } == total)
        #expect(channel.bytesWritten == total)
    }

    @Test func aChildThatStopsReadingEndsTheUploadWithoutACrash() async {
        let channel = StdinChannel()
        let sent = Locked(-1)
        let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", "echo start; head -c 10 >/dev/null; exit 0"],
                                        stdinChannel: channel) { kind, data in
            if kind == .stdout, String(decoding: data, as: UTF8.self).contains("start") {
                channel.sendRepeating(Data(repeating: 1, count: 1 << 20), total: 64 << 20) { n in sent.withValue { $0 = n } }
            }
        }
        #expect(r.exitCode == 0)
        // The write loop stopped when the reader went away (EPIPE, no SIGPIPE).
        let deadline = Date().addingTimeInterval(10)
        while sent.withValue({ $0 }) < 0 && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        let n = sent.withValue { $0 }
        #expect(n >= 0 && n < 64 << 20)
    }

    @Test func aNewAttemptDropsWhatWasSentForTheOldOne() async {
        let channel = StdinChannel()
        // The first attempt ends without reading; what is sent afterwards for it must not reach the second one.
        _ = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", "exit 0"], stdinChannel: channel)
        channel.send(Data("stare\n".utf8))
        let r = await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", "IFS= read -r a; echo \"a=$a\""],
                                        stdin: Data("nowe\n".utf8), stdinChannel: channel)
        #expect(r.stdoutText == "a=nowe\n")
    }

    // MARK: - Parser and arithmetic

    static let n = 300
    static let payload: Data = {
        // Binary data with newlines and text that looks like protocol lines.
        var d = Data("up 5\ngot 7\n".utf8)
        while d.count < n { d.append(contentsOf: [0x0A, 0x00, 0xFF, 0x20, 0x64]) }
        return d.prefix(n)
    }()

    static func stream(got: Int = n, pings: Int = 3) -> Data {
        var d = Data("link_if=en0\nlink_port=Wi-Fi\nlink_rate=866\nlink_channel=36 (5GHz, 80MHz)\nCMCR-SPEED 1\n".utf8)
        for k in 1...pings { d.append(Data("pong \(k)\n".utf8)) }
        d.append(Data("down \(n)\n".utf8))
        d.append(payload)
        d.append(Data("up \(n)\ngot \(got)\n".utf8))
        return d
    }

    @Test func parserFindsTheLinesAroundTheBinaryPayload() {
        var p = SpeedStreamParser()
        let events = p.feed(Self.stream())
        #expect(events.contains(.ready(1)))
        #expect(events.contains(.link("port", "Wi-Fi")))
        #expect(events.contains(.down(Self.n)))
        #expect(events.contains(.downDone(Self.n)))
        // The payload's own „up 5” / „got 7” are data, not lines.
        #expect(events.filter { if case .up = $0 { return true }; return false } == [.up(Self.n)])
        #expect(events.last == .got(Self.n))
    }

    @Test func parserGivesTheSameEventsForEverySplit() {
        let all = Self.stream()
        var whole = SpeedStreamParser()
        let expected = whole.feed(all)
        for cut in 1..<all.count {
            var p = SpeedStreamParser()
            let events = p.feed(all.prefix(cut)) + p.feed(all.dropFirst(cut))
            #expect(events == expected, "podział po \(cut) bajtach")
        }
        // Byte by byte.
        var p = SpeedStreamParser()
        var events: [SpeedStreamParser.Event] = []
        for b in all { events += p.feed(Data([b])) }
        #expect(events == expected)
    }

    /// Feeds `chunks` at the given times and returns the actions and the session.
    static func session(_ chunks: [(Data, Double)], pings: Int = 3) -> ([SpeedSession.Action], SpeedSession) {
        var s = SpeedSession(bytes: n, pings: pings)
        var actions: [SpeedSession.Action] = []
        for (d, t) in chunks { actions += s.feed(d, at: t) }
        return (actions, s)
    }

    @Test func sessionAnswersPingsInOrderThenUploads() {
        let (actions, s) = Self.session([
            (Data("CMCR-SPEED 1\n".utf8), 0.0),
            (Data("pong 1\n".utf8), 0.002),
            (Data("pong 2\n".utf8), 0.006),
            (Data("pong 3\n".utf8), 0.009),
            (Data("down \(Self.n)\n".utf8) + Self.payload.prefix(100), 0.010),
            (Self.payload.dropFirst(100) + Data("up \(Self.n)\n".utf8), 0.040),
            (Data("got \(Self.n)\n".utf8), 0.075),
        ])
        #expect(actions == [.send(Data("1\n".utf8)), .send(Data("2\n".utf8)), .send(Data("3\n".utf8)), .upload(Self.n)])
        guard case .success(let m) = s.measurement() else {
            Issue.record("brak wyniku: \(s.measurement())")
            return
        }
        // Round trips 2, 4 and 3 ms: median 3, max 4.
        #expect(abs(m.rttMs - 3) < 1e-9)
        #expect(abs(m.rttMaxMs - 4) < 1e-9)
        // 300 bytes in 30 ms down; up 35 ms minus one round trip (3 ms) = 32 ms.
        #expect(abs(m.downMbps - 2400.0 / 0.030 / 1e6) < 1e-9)
        #expect(abs(m.upMbps - 2400.0 / 0.032 / 1e6) < 1e-9)
    }

    @Test func aTinyTimeIsClampedNotInfinite() {
        let (_, s) = Self.session([(Self.stream(), 1.0)])
        guard case .success(let m) = s.measurement() else {
            Issue.record("brak wyniku")
            return
        }
        #expect(m.downMbps.isFinite && m.upMbps.isFinite)
        #expect(abs(m.downSeconds - SpeedSession.minimumSeconds) < 1e-12)
    }

    @Test func aShortUploadIsReportedNotMeasured() {
        let (_, s) = Self.session([(Self.stream(got: 120), 1.0)])
        #expect(s.measurement() == .failure(SpeedTestError("Pomiar przerwany – iMac odebrał 120 z 300 bajtów.")))
    }

    @Test func aPayloadCutOffIsReported() {
        let all = Self.stream()
        let cut = all.prefix(all.count - 150)
        let (_, s) = Self.session([(cut, 1.0)])
        guard case .failure(let e) = s.measurement() else {
            Issue.record("pomiar mimo uciętych danych")
            return
        }
        #expect(e.message.hasPrefix("Pomiar przerwany – z iMaca dotarło"))
    }

    @Test func pongsOutOfOrderOrAnotherVersionFail() {
        let (_, s) = Self.session([(Data("CMCR-SPEED 1\npong 2\n".utf8), 0)])
        #expect(s.failure != nil)
        let (actions, v2) = Self.session([(Data("CMCR-SPEED 2\n".utf8), 0)])
        #expect(actions.isEmpty)
        #expect(v2.failure?.contains("wersja") == true)
    }

    // MARK: - The script

    @Test func scriptIsValidBashAndReadsNothingButItsInput() async {
        let script = Scripts.speedTest(bytes: 4 << 20)
        #expect(script.body.contains("N=4194304"))
        #expect(!script.asRoot)
        for word in ["sudo", "asroot", "CMCR_PW", "rm ", "> /"] { #expect(!script.body.contains(word), "\(word)") }
        #expect(ScriptCatalog.samples.contains { $0.name == "speedTest" })
        let problems = await ScriptCatalog.syntaxCheck(ScriptCatalog.samples.filter { $0.name == "speedTest" })
        #expect(problems.isEmpty, "\(problems)")
    }

    /// The whole exchange with the real script run by a local bash (no ssh): the numbers come out and are positive.
    @Test func theScriptAndTheDriverAgree() async {
        let bytes = 256 << 10
        let body = Scripts.speedTest(bytes: bytes, pings: 3).body
        let (r, session) = await SpeedTest.drive(bytes: bytes, pings: 3) { channel, onOutput in
            await ProcessRunner.run("/bin/bash", ["--noprofile", "--norc", "-c", body], timeout: 60,
                                    maxCapture: 64 << 10, stdinChannel: channel, onOutput: onOutput)
        }
        #expect(r.exitCode == 0, "\(r.stderrText)")
        guard case .success(let m) = session.measurement() else {
            Issue.record("brak wyniku: \(session.measurement()) \(r.stderrText)")
            return
        }
        #expect(m.downMbps > 0 && m.upMbps > 0 && m.rttMs >= 0)
    }

    // MARK: - Policy, formats, link

    @Test func autoSamplesAreDueOnlyForOnlineMacsWhoseSampleIsOld() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let fresh = SpeedSample(downMbps: 100, upMbps: 90, bytes: 1, measuredAt: now.addingTimeInterval(-60), manual: false)
        let old = SpeedSample(downMbps: 100, upMbps: 90, bytes: 1, measuredAt: now.addingTimeInterval(-31 * 60), manual: false)
        #expect(SpeedTestPolicy.autoDue(last: nil, reachability: .online, now: now))
        #expect(!SpeedTestPolicy.autoDue(last: nil, reachability: .offline, now: now))
        #expect(!SpeedTestPolicy.autoDue(last: nil, reachability: .checking, now: now))
        #expect(!SpeedTestPolicy.autoDue(last: fresh, reachability: .online, now: now))
        #expect(SpeedTestPolicy.autoDue(last: old, reachability: .online, now: now))
        // A failure is retried after half the interval, also when the numbers from before are kept.
        let failed = SpeedSample.failure("x", previous: fresh, at: now.addingTimeInterval(-10 * 60), manual: false, bytes: 1)
        #expect(failed.downMbps == 100 && failed.error == "x")
        #expect(!SpeedTestPolicy.autoDue(last: failed, reachability: .online, now: now))
        #expect(SpeedTestPolicy.autoDue(last: failed, reachability: .online, now: now.addingTimeInterval(6 * 60)))
    }

    @Test func timeLimitGrowsWithTheSample() {
        let small = SpeedTestPolicy.timeout(bytes: 4 << 20, connectTimeout: 5)
        let big = SpeedTestPolicy.timeout(bytes: 32 << 20, connectTimeout: 5)
        #expect(small > 25 && small < 60)
        #expect(big > small)
    }

    @Test func formatsArePolish() {
        #expect(SpeedFormat.mbps(412.4) == "412")
        #expect(SpeedFormat.mbps(4.25) == "4,2" || SpeedFormat.mbps(4.25) == "4,3")
        #expect(SpeedFormat.megabytes(412) == "51,5 MB/s")
        #expect(SpeedFormat.latency(2, max: 5) == "2,0 ms (maks. 5,0 ms)")
        // A maximum that reads the same is not repeated.
        #expect(SpeedFormat.latency(0.21, max: 0.24) == "0,2 ms")
        #expect(SpeedFormat.size(4 << 20) == "4 MB")
        let s = SpeedSample(downMbps: 412, upMbps: 15, rttMs: 2, bytes: 4 << 20, measuredAt: Date(), manual: false,
                            link: "Wi-Fi 5 GHz, 866 Mb/s")
        #expect(s.shortText == "↓412 ↑15")
        #expect(s.isSlow)
        let help = s.detailLines.joined(separator: "\n")
        #expect(help.contains("Z iMaca do tego Maca: 412 Mb/s (51,5 MB/s)"))
        #expect(help.contains("Z tego Maca do iMaca: 15 Mb/s"))
        #expect(help.contains("Łącze iMaca: Wi-Fi 5 GHz, 866 Mb/s"))
        #expect(help.contains("automatycznie, próbka 4 MB"))
        #expect(help.contains("Wolne połączenie"))
        #expect(!SpeedSample(downMbps: 25, upMbps: 30, bytes: 1, measuredAt: Date(), manual: true).isSlow)
    }

    @Test func linkTextNamesTheBandAndRate() {
        #expect(SpeedTest.linkText(["if": "en1", "port": "Wi-Fi", "rate": "866", "channel": "36 (5GHz, 80MHz)"])
                == "Wi-Fi 5 GHz, 866 Mb/s")
        #expect(SpeedTest.linkText(["port": "Wi-Fi", "rate": "144", "channel": "6 (2GHz, 20MHz)"]) == "Wi-Fi 2,4 GHz, 144 Mb/s")
        #expect(SpeedTest.linkText(["port": "Ethernet", "media": "autoselect (1000baseT <full-duplex>)"]) == "Ethernet, 1000 Mb/s")
        #expect(SpeedTest.linkText(["port": "Ethernet", "media": "autoselect (10GbaseT <full-duplex>)"]) == "Ethernet, 10 Gb/s")
        #expect(SpeedTest.linkText(["if": "en0", "port": ""]) == "en0")
        #expect(SpeedTest.linkText([:]) == nil)
    }

    // MARK: - Gate

    @Test func onlyOneSpeedTestAtATime() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-speedgate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("speedtest.lock").path
        let gate = SpeedGate(lockFile: { path })
        let first = try #require(gate.tryAcquire())
        #expect(gate.tryAcquire() == nil)
        first.release()
        // Another program (another descriptor) holds the lock: this one waits.
        let other = open(path, O_RDWR | O_CREAT, 0o600)
        #expect(flock(other, LOCK_EX | LOCK_NB) == 0)
        #expect(gate.tryAcquire() == nil)
        let waited = Locked(false)
        let task = Task { await gate.acquire(onWait: { waited.withValue { $0 = true } }) }
        try? await Task.sleep(nanoseconds: 400_000_000)
        #expect(waited.withValue { $0 })
        flock(other, LOCK_UN)
        close(other)
        let lease = await task.value
        #expect(lease != nil)
        lease?.release()
    }
    // MARK: - Saved state, settings, report

    @Test func snapshotsKeepTheSampleAndOldFilesStillLoad() throws {
        var st = HostStatus()
        st.reachability = .online
        st.info = ["os": "15.1"]
        st.speed = SpeedSample(downMbps: 300, upMbps: 250, rttMs: 1.5, bytes: 4 << 20,
                               measuredAt: Date(timeIntervalSince1970: 1_700_000_000), manual: false)
        let data = try JSONEncoder().encode(HostSnapshot(st, lastSeen: nil))
        let back = try JSONDecoder().decode(HostSnapshot.self, from: data)
        #expect(back.speed == st.speed)
        #expect(back.restored.speed == st.speed)
        // status-cache.json of 1.3.2: no "speed".
        let old = #"{"reachability":"online","message":"","info":{"os":"14.6"}}"#
        let snap = try JSONDecoder().decode(HostSnapshot.self, from: Data(old.utf8))
        #expect(snap.speed == nil)
        #expect(snap.restored.osVersion == "14.6")
    }

    @Test func autoSpeedTestIsOnByDefaultAndSaved() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"studentUser":"uczen"}"#.utf8))
        #expect(old.autoSpeedTest)
        var s = AppSettings()
        s.autoSpeedTest = false
        let back = try JSONDecoder().decode(AppSettings.self, from: try JSONEncoder().encode(s))
        #expect(!back.autoSpeedTest)
    }

    @Test func reportHasTheSpeedColumns() {
        let m = Machine(name: "imac04", address: "imac04.local", user: "imac04")
        var st = HostStatus()
        let rows0 = InventoryReport.rows(machines: [m], status: { _ in st }, lastSeen: { _ in nil })
        for title in ["Połączenie", "Prędkość z iMaca (Mb/s)", "Prędkość do iMaca (Mb/s)", "Opóźnienie (ms)", "Pomiar prędkości"] {
            #expect(rows0[0].contains(title), "\(title)")
        }
        let i = rows0[0].firstIndex(of: "Prędkość z iMaca (Mb/s)")!
        #expect(rows0[1][i] == "")
        st.speed = SpeedSample(downMbps: 412.3, upMbps: 8.25, rttMs: 2.04, bytes: 1, measuredAt: Date(), manual: true,
                               link: "Ethernet, 1000 Mb/s")
        let rows = InventoryReport.rows(machines: [m], status: { _ in st }, lastSeen: { _ in nil })
        func value(_ title: String) -> String { rows[1][rows[0].firstIndex(of: title)!] }
        #expect(value("Prędkość z iMaca (Mb/s)") == "412")
        #expect(value("Prędkość do iMaca (Mb/s)") == "8,2" || value("Prędkość do iMaca (Mb/s)") == "8,3")
        #expect(value("Opóźnienie (ms)") == "2,0")
        #expect(value("Połączenie") == "Ethernet, 1000 Mb/s")
        #expect(!value("Pomiar prędkości").isEmpty)
        // „Uwagi” stays the last column.
        #expect(rows[0].last == "Uwagi")
    }

}
