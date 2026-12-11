import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// The app's side of the speed test (lab update „Prędkość”): the result survives the status refresh, the automatic
/// samples run one Mac at a time and wait while other work runs, a failure keeps the numbers from before, and
/// „Test prędkości połączenia” stores its result and writes it into the job.
@MainActor
@Suite(.serialized, .enabled(if: AppTestEnvironment.isIsolated, "uruchamiaj przez scripts/test.sh (izolowana konfiguracja)"))
struct LabSpeedAppTests {
    /// Counts measurements and how many ran at once.
    final class FakeRunner: @unchecked Sendable {
        private let lock = NSLock()
        private var running = 0
        private(set) var maxRunning = 0
        private(set) var calls: [(name: String, bytes: Int, manual: Bool)] = []
        var fail: String?

        func run(_ m: Machine, _ bytes: Int, _ manual: Bool) async -> SpeedTestOutcome {
            lock.withLock {
                running += 1
                maxRunning = max(maxRunning, running)
                calls.append((m.name, bytes, manual))
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
            lock.withLock { running -= 1 }
            if let fail {
                return SpeedTestOutcome(sample: nil, error: fail, result: CommandResult(exitCode: 1, started: true), details: [])
            }
            let sample = SpeedSample(downMbps: 400, upMbps: 15, rttMs: 2, bytes: bytes, measuredAt: Date(), manual: manual,
                                     link: "Ethernet, 1000 Mb/s")
            return SpeedTestOutcome(sample: sample, error: nil, result: CommandResult(exitCode: 0, started: true),
                                    details: ["Z iMaca do tego Maca: 400 Mb/s"])
        }

        var count: Int { lock.withLock { calls.count } }
    }

    static func model(_ n: Int, runner: FakeRunner) -> (AppModel, [Machine]) {
        let hosts = (1...n).map { AppTestEnvironment.closedHost(String(format: "imac%02d", $0)) }
        let model = AppTestEnvironment.makeModel(hosts)
        model.speedRunnerOverride = { m, bytes, manual, _ in await runner.run(m, bytes, manual) }
        for h in hosts {
            var st = HostStatus()
            st.reachability = .online
            model.statuses[h.id] = st
        }
        return (model, hosts)
    }

    @Test func theResultSurvivesAStatusRefresh() async {
        let m = AppTestEnvironment.closedHost("imac01")
        let model = AppTestEnvironment.makeModel([m])
        var st = HostStatus()
        st.speed = SpeedSample(downMbps: 300, upMbps: 200, bytes: 1, measuredAt: Date(), manual: true)
        model.statuses[m.id] = st
        model.refreshStatus([m])
        #expect(await AppTestEnvironment.wait { model.status(m).reachability != .checking && model.status(m).updatedAt != nil })
        #expect(model.status(m).speed?.downMbps == 300)
    }

    @Test func automaticSamplesRunOneMacAtATimeAndOnlyWhenDue() async {
        let runner = FakeRunner()
        let (model, hosts) = Self.model(3, runner: runner)
        hosts.forEach { model.queueAutoSpeedTest($0) }
        #expect(await AppTestEnvironment.wait { hosts.allSatisfy { model.status($0).speed != nil } && model.speedDrain == nil })
        #expect(runner.maxRunning == 1)
        #expect(runner.calls.map(\.bytes) == Array(repeating: SpeedTestPolicy.autoBytes, count: 3))
        #expect(runner.calls.allSatisfy { !$0.manual })
        #expect(model.status(hosts[0]).speed?.isSlow == true)
        // Measured just now: not due again.
        hosts.forEach { model.queueAutoSpeedTest($0) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(runner.count == 3)
        // A Mac that is off is not measured.
        let off = AppTestEnvironment.closedHost("imac09")
        model.machines.append(off)
        var st = HostStatus()
        st.reachability = .offline
        model.statuses[off.id] = st
        model.queueAutoSpeedTest(off)
        #expect(model.speedQueue.isEmpty)
    }

    @Test func automaticSamplesWaitWhileOtherWorkRuns() async {
        let runner = FakeRunner()
        let (model, hosts) = Self.model(1, runner: runner)
        model.lessonInProgress = true
        model.queueAutoSpeedTest(hosts[0])
        try? await Task.sleep(nanoseconds: 700_000_000)
        #expect(runner.count == 0)
        model.lessonInProgress = false
        // Also until the queue is drained, so the shared speed-test slot is free for the next test.
        #expect(await AppTestEnvironment.wait() { runner.count == 1 && model.speedDrain == nil })
    }

    @Test func switchedOffInSettingsNothingIsQueued() {
        let runner = FakeRunner()
        let (model, hosts) = Self.model(1, runner: runner)
        model.settings.autoSpeedTest = false
        model.queueAutoSpeedTest(hosts[0])
        #expect(model.speedQueue.isEmpty)
        model.settings.autoSpeedTest = true
    }

    @Test func aFailureKeepsTheNumbersFromBefore() async {
        let runner = FakeRunner()
        let (model, hosts) = Self.model(1, runner: runner)
        let m = hosts[0]
        var st = model.status(m)
        st.speed = SpeedSample(downMbps: 300, upMbps: 200, bytes: 1, measuredAt: Date().addingTimeInterval(-3600), manual: false)
        model.statuses[m.id] = st
        runner.fail = "Pomiar przerwany – test."
        model.queueAutoSpeedTest(m)
        #expect(await AppTestEnvironment.wait { model.status(m).speed?.error != nil })
        #expect(model.status(m).speed?.downMbps == 300)
        #expect(model.status(m).speed?.error == "Pomiar przerwany – test.")
    }

    @Test func speedTestOnRequestStoresTheResultAndLogsIt() async {
        let runner = FakeRunner()
        let (model, hosts) = Self.model(2, runner: runner)
        let batch = model.runSpeedTest(hosts)
        #expect(await AppTestEnvironment.wait { batch?.finished == true })
        #expect(runner.maxRunning == 1)
        #expect(runner.calls.allSatisfy { $0.manual && $0.bytes == SpeedTestPolicy.manualBytes })
        #expect(hosts.allSatisfy { model.status($0).speed?.manual == true })
        let log = batch?.jobs.first?.output ?? ""
        #expect(log.contains("Z iMaca do tego Maca: 400 Mb/s"))
        #expect(log.contains("↓400 ↑15 Mb/s"))
        #expect(batch?.jobs.allSatisfy { $0.state == .succeeded } == true)
    }

    /// The column is part of the table and gives way to the details panel like Wolne miejsce and macOS (AUDIT UI-13).
    @Test func theColumnHidesWithTheDetailsPanel() throws {
        let text = try RevR6appTests.source("DashboardView.swift")
        let column = try #require(text.range(of: "TableColumn(\"Prędkość\""))
        let rest = text[column.upperBound...].prefix(400)
        #expect(rest.contains(".customizationID(\"speed\")"))
        #expect(rest.contains(".defaultVisibility(showInspector ? .hidden : .automatic)"))
    }
}
