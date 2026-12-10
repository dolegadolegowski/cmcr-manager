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
}
