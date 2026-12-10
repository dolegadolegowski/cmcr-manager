import CMCRCore
import Foundation

/// Speed of each iMac's connection with this Mac (SpeedTest.swift): a small automatic sample after a Mac comes online
/// and then every 30 minutes, and „Test prędkości” on request. Always one Mac at a time, never together with cmcrctl's
/// own measurement (SpeedGate), and the automatic one waits while jobs or a lesson routine run, so it neither slows them
/// down nor measures a network they keep busy.
extension AppModel {
    /// Queues an automatic sample of `m` when one is due (called after each successful status check).
    func queueAutoSpeedTest(_ m: Machine, now: Date = Date()) {
        guard settings.autoSpeedTest, !speedQueue.contains(m.id), !speedInFlight.contains(m.id) else { return }
        let st = statuses[m.id]
        guard SpeedTestPolicy.autoDue(last: st?.speed, reachability: st?.reachability ?? .unknown, now: now) else { return }
        speedQueue.append(m.id)
        startSpeedDrain()
    }

    /// The automatic sample waits: other work runs, or the status round has not ended.
    var speedTestPaused: Bool { hasRunningWork || statusChecksRunning }

    private func startSpeedDrain() {
        guard speedDrain == nil else { return }
        speedDrain = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.speedQueue.isEmpty {
                if self.speedTestPaused {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                let id = self.speedQueue.removeFirst()
                guard self.settings.autoSpeedTest, let m = self.machine(id),
                      SpeedTestPolicy.autoDue(last: self.statuses[id]?.speed,
                                              reachability: self.statuses[id]?.reachability ?? .unknown,
                                              now: Date()) else { continue }
                // cmcrctl is measuring: try again a little later.
                guard let lease = SpeedGate.shared.tryAcquire() else {
                    self.speedQueue.insert(id, at: 0)
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    continue
                }
                _ = await self.measureSpeed(m, bytes: SpeedTestPolicy.autoBytes, manual: false, handle: nil)
                lease.release()
            }
            self?.speedDrain = nil
        }
    }

    /// One measurement of `m`, stored in its status. A failure keeps the numbers from before (with the reason).
    func measureSpeed(_ m: Machine, bytes: Int, manual: Bool, handle: ProcessHandle?) async -> SpeedTestOutcome {
        speedInFlight.insert(m.id)
        defer { speedInFlight.remove(m.id) }
        let o: SpeedTestOutcome
        if let override = speedRunnerOverride {
            o = await override(m, bytes, manual, handle)
        } else {
            o = await SpeedTest.run(on: m, password: password(for: m), settings: sshSettings, bytes: bytes,
                                    manual: manual, handle: handle)
        }
        guard !o.result.cancelled else { return o }
        var st = statuses[m.id] ?? HostStatus()
        if let sample = o.sample {
            st.speed = sample
        } else {
            st.speed = SpeedSample.failure(o.error ?? "Pomiar nieudany.", previous: st.speed, at: Date(), manual: manual,
                                           bytes: bytes)
        }
        statuses[m.id] = st
        return o
    }

    /// „Test prędkości połączenia”: a bigger sample of every target, one after another, as a job (progress, cancel,
    /// history, „Powtórz” in Zadania).
    @discardableResult
    func runSpeedTest(_ targets: [Machine]) -> Batch? {
        let bytes = SpeedTestPolicy.manualBytes
        return runBatch("Test prędkości połączenia", on: targets, maxParallel: 1) { m, job in
            job.append("Pomiar prędkości przez SSH z tym Makiem: próbka \(SpeedFormat.size(bytes)) w każdą stronę…\n")
            guard let lease = await SpeedGate.shared.acquire(handle: job.handle, onWait: { [weak job] in
                DispatchQueue.main.async { job?.append("Czekam na zakończenie innego pomiaru prędkości…\n") }
            }) else { return .cancelledResult }
            defer { lease.release() }
            let o = await self.measureSpeed(m, bytes: bytes, manual: true, handle: job.handle)
            for line in o.details { job.append(line + "\n") }
            if let s = o.sample, let text = s.shortText {
                job.append("\(text) Mb/s" + (s.rttMs.map { ", opóźnienie \(SpeedFormat.latency($0))" } ?? "")
                           + (s.isSlow ? " – wolne połączenie" : "") + "\n")
            }
            return o.jobResult
        }
    }
}
