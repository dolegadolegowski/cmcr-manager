import Foundation
import Testing
@testable import CMCRCore

/// „Pobierz raz na tym Macu i roześlij”: the download to this Mac (with a stand-in for curl), its checks and clean-up,
/// and the estimate shown before the start.
@Suite struct OnceDownloadTests {
    /// A folder of the test with a „curl” that runs `body`: OUT is the file to write (empty for the size question).
    struct Fake {
        let dir: URL
        var curl: String { dir.appendingPathComponent("curl").path }
        var base: URL { dir.appendingPathComponent("tmp") }

        init(_ body: String) throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-once-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("tmp"), withIntermediateDirectories: true)
            let script = """
            #!/bin/bash
            D="\(dir.path)"; printf '%s\\n' "$*" >> "$D/args"; cat >> "$D/config"
            OUT=""; HEAD=0
            while [ $# -gt 0 ]; do case "$1" in -o) OUT="$2"; shift ;; -I) HEAD=1 ;; esac; shift; done
            \(body)
            """
            try script.write(toFile: curl, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl)
        }

        func fetch(_ installer: OnceInstaller, limits: DownloadWatch.Limits = .init(), handle: ProcessHandle? = nil,
                   onProgress: TransferHandler? = nil) async -> Result<OnceFile, ShareError> {
            await installer.fetch(curl: curl, limits: limits, base: base, handle: handle, onProgress: onProgress)
        }
        var left: [String] { (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? ["?"] }
        func text(_ name: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        func remove() { try? FileManager.default.removeItem(at: dir) }
    }

    static let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    @Test func onlyHTTPS() throws {
        for bad in ["http://x.pl/a.pkg", "file:///tmp/a.pkg", "https://", "https://x.pl/a b.pkg", "https://x.pl/\na", "ftp://x.pl/a", "", "a.pkg"] {
            #expect(throws: ShareError.self) { _ = try OnceInstaller(bad) }
        }
        #expect(throws: ShareError.self) { _ = try OnceInstaller("https://x.pl/a.pkg", sha256: "abc") }
        #expect(try OnceInstaller(" https://x.pl/a.pkg\n", sha256: Self.abc.uppercased()).sha256 == Self.abc)
    }

    @Test func fileNames() {
        for (url, name) in [("https://x.pl/d/Gra.pkg?x=1/2#z", "Gra.pkg"), ("https://x.pl", "download"), ("https://x.pl/d/", "download"),
                            ("https://x.pl/.ukryty", "download"), ("https://x.pl/..", "download"), ("https://x.pl/a:b", "download"),
                            ("https://x.pl/" + String(repeating: "a", count: 300), "download")] {
            #expect(OnceInstaller.fileName(url) == name, "\(url)")
        }
    }

    @Test func sizeOfTheLastResponse() {
        #expect(OnceInstaller.contentLength("HTTP/1.1 302 Found\r\nContent-Length: 12\r\n\r\nHTTP/2 200\r\ncontent-length: 5000\r\n\r\n") == 5000)
        #expect(OnceInstaller.contentLength("HTTP/1.1 302 Found\r\nContent-Length: 12\r\n\r\nHTTP/2 200\r\n\r\n") == nil)
        #expect(OnceInstaller.contentLength("") == nil)
        #expect(OnceInstaller.contentLength("HTTP/2 200\r\ncontent-length: \(Int64.max)\r\n") == nil)
        #expect(OnceInstaller.contentLength("HTTP/2 200\r\ncontent-length: \(Int64(1) << 50)\r\n") == nil)
    }

    @Test func downloadsOnceAndPacks() async throws {
        let fake = try Fake(#"if [ $HEAD = 1 ]; then printf 'HTTP/2 200\r\ncontent-length: 3\r\n\r\n'; else printf abc > "$OUT"; stat -f %Lp "$(dirname "$OUT")" > "$D/mode"; fi"#)
        defer { fake.remove() }
        let seen = Locked<[TransferProgress.Phase]>([])
        let file = try await fake.fetch(try OnceInstaller("https://x.pl/Gra.pkg?token=tajny", sha256: Self.abc),
                                        onProgress: { p in seen.withValue { $0.append(p.phase) } }).get()
        #expect(file.sha256 == Self.abc && file.verified && file.bytes == 3 && file.name == "Gra.pkg")
        #expect(file.line.contains("SHA-256: \(Self.abc) (zgodna z podaną)"))
        #expect(seen.withValue { $0.first } == .downloading)
        #expect(fake.text("mode") == "700\n")
        // The address may hold a token: on stdin, not among the arguments. Never a protocol but https.
        #expect(fake.text("config").contains("url = \"https://x.pl/Gra.pkg?token=tajny\""))
        #expect(!fake.text("args").contains("tajny"))
        for line in fake.text("args").split(separator: "\n") {
            #expect(line.hasPrefix("-q ") && line.contains("--proto =https --proto-redir =https"))
        }
        let list = await ProcessRunner.run("/usr/bin/tar", ["-tf", file.archive.path])
        #expect(list.stdoutText.contains("Gra.pkg"))
        PrivateTemp.discard(file.archive)
        #expect(fake.left.isEmpty)
    }

    @Test func failuresLeaveNothing() async throws {
        let cases: [(String, String?, String)] = [
            (#"[ $HEAD = 1 ] || printf abc > "$OUT""#, String(repeating: "0", count: 64), "Suma kontrolna SHA-256"),
            (#"[ $HEAD = 1 ] || : > "$OUT""#, nil, "pusty plik"),
            (#"[ $HEAD = 1 ] && exit 1; printf ab > "$OUT"; echo "curl: (22) 404" >&2; exit 22"#, nil, "curl: (22) 404"),
            (#"if [ $HEAD = 1 ]; then printf 'HTTP/2 200\ncontent-length: 900000000000000\n'; else : > "$D/pobrano"; fi"#, nil, "Za mało miejsca na tym Macu"),
        ]
        for (body, sha, text) in cases {
            let fake = try Fake(body)
            defer { fake.remove() }
            guard case .failure(let e) = await fake.fetch(try OnceInstaller("https://x.pl/a.pkg", sha256: sha)) else {
                Issue.record("pobrano mimo błędu: \(text)")
                continue
            }
            #expect(e.message.contains(text), "\(e.message)")
            #expect(fake.left.isEmpty)
            #expect(fake.text("pobrano").isEmpty && !FileManager.default.fileExists(atPath: fake.dir.appendingPathComponent("pobrano").path))
        }
    }

    @Test func stalledDownloadIsStopped() async throws {
        let fake = try Fake(#"[ $HEAD = 1 ] && exit 1; printf abc > "$OUT"; exec sleep 600"#)
        defer { fake.remove() }
        let result = await fake.fetch(try OnceInstaller("https://x.pl/a.pkg"), limits: .init(stall: 1, total: 3600, interval: 0.05))
        guard case .failure(let e) = result else { Issue.record("nie przerwano"); return }
        #expect(e.message.contains("Pobieranie stoi"))
        #expect(fake.left.isEmpty)
    }

    @Test func cancelStopsTheDownload() async throws {
        let fake = try Fake(#"[ $HEAD = 1 ] && exit 1; printf abc > "$OUT"; exec sleep 600"#)
        defer { fake.remove() }
        let handle = ProcessHandle()
        // Cancelled once the first bytes are there.
        let result = await fake.fetch(try OnceInstaller("https://x.pl/a.pkg"), limits: .init(interval: 0.05), handle: handle) { p in
            if p.sent > 0 { handle.cancel() }
        }
        #expect(result == .failure(.interrupted))
        #expect(fake.left.isEmpty)
    }

    @Test func leftoversOfDeadProcessesAreSwept() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("cmcr-sweep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // Above the largest process id of macOS; launchd (1) always runs.
        for name in ["cmcr-share-9999999-X", "cmcr-share-1-X", "cmcr-share-abc", "inny"] {
            try FileManager.default.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let mine = try PrivateTemp.make(in: base)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: base.path))
            == ["cmcr-share-1-X", "cmcr-share-abc", "inny", mine.lastPathComponent])
        #expect(try FileManager.default.attributesOfItem(atPath: mine.path)[.posixPermissions] as? Int == 0o700)
        PrivateTemp.discard(mine.appendingPathComponent("plik.tar"))
        #expect(!FileManager.default.fileExists(atPath: mine.path))
    }

    @Test func freeSpace() {
        #expect(LocalSpace.problem(need: 10, free: LocalSpace.reserve + 10) == nil)
        #expect(LocalSpace.problem(need: 11, free: LocalSpace.reserve + 10) != nil)
        #expect(LocalSpace.problem(need: 11, free: nil) == nil)
    }

    @Test func progressText() {
        var p = TransferProgress(phase: .downloading, sent: 0, total: 0)
        #expect(p.shortText == "Pobieranie na ten Mac…" && p.barFraction == nil && p.isActive && p.isPreparing)
        p = TransferProgress(phase: .downloading, sent: 1_200_000_000, total: 5_000_000_000)
        #expect(p.shortText == "Pobieranie na ten Mac: 1,2 GB z 5 GB · 24%")
        #expect(p.barFraction == 0.24)
        // Not counted as bytes sent to the iMacs.
        let t = TransferTotals([p, TransferProgress(phase: .sending, sent: 50, total: 100)], hosts: 2)
        #expect(t.sent == 50 && t.total == 200 && t.active == 2)
        #expect(TransferText.statusLine([("a", p), ("b", p)], hostCount: 2, width: 200) == "↓ Pobieranie na ten Mac: 1,2 GB z 5 GB · 24%")
    }

    @Test func estimate() {
        var e = ShareEstimate(bytes: 5_000_000_000, computers: 15, speeds: Array(repeating: 100, count: 15))
        #expect(e.internet(once: true) == "Z internetu: szacunkowo 5 GB raz na ten Mac (zamiast 75 GB, gdyby każdy z 15 komputerów pobierał sam).")
        #expect(e.internet(once: false) == "Z internetu: szacunkowo 75 GB (5 GB na każdy z 15 komputerów).")
        #expect(e.seconds == 6000)
        #expect(e.sending == "Rozsyłanie w sieci szkoły: razem ok. 75 GB, szacunkowo ok. 1 h 40 min (według prędkości zmierzonej "
            + "na 15 komputerach; w zajętej sieci dłużej).")
        e.speeds = [100] + Array(repeating: nil, count: 14)
        #expect(e.seconds == 6000)
        #expect(e.sending.contains("zmierzonej na 1 z 15 komputerów"))
        e.speeds = Array(repeating: nil, count: 15)
        #expect(e.seconds == nil && e.sending.contains("czas nieznany"))
        e.bytes = nil
        #expect(e.internet(once: true).contains("Rozmiar pliku nieznany") && e.sending == "Czas rozsyłania nieznany.")
        #expect(ShareEstimate.rough(59) == "poniżej minuty" && ShareEstimate.rough(61) == "ok. 2 min" && ShareEstimate.rough(3600) == "ok. 1 h")
    }
}
