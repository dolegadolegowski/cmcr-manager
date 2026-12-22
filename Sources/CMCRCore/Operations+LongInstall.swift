import Foundation

public extension Operations {
    /// Runs a long installation on the Mac (`Scripts.startInstall`) and follows it to its end, over as many sessions as it
    /// takes: when the connection is lost or this Mac slept, it connects again and continues at the byte of the log where
    /// it was. The same work already going on the Mac is joined. The result is that of the work itself; a run that ended
    /// without one, or a Mac that stays silent for `policy.giveUpAfter`, is a failure that says so.
    ///
    /// Cancelling `handle` stops the work on the Mac, unless it is installing something that would be left half done; the
    /// output then says that it goes on.
    static func longInstall(_ install: LongInstall, on host: Machine, password: String?, settings: SSHSettings,
                            handle: ProcessHandle? = nil, limits: LongInstallLimits? = nil,
                            policy: UpdateFollowPolicy = .install, maxCapture: Int = ProcessRunner.defaultMaxCapture,
                            onOutput: Output? = nil) async -> CommandResult {
        let run = RemoteJobs.newID()
        return await longInstall(install, script: Scripts.startInstall(install, runID: run, limits: limits), run: run,
                                 policy: policy, handle: handle, onOutput: onOutput, remote: UpdateRemote(
            run: { script, first, output in
                // „Przerwij” ends the session; what SSH.run says about that would be about the session, not the
                // installation, which `stop` reports.
                await SSH.run(script, on: host, password: password, settings: settings, handle: handle,
                              retry: first ? .job : .transient, maxCapture: maxCapture,
                              onOutput: { channel, data in
                    if handle?.isCancelled != true { output?(channel, data) }
                })
            },
            stop: { run in
                await SSH.run(Scripts.stopInstall(install, runID: run), on: host, password: password, settings: settings,
                              timeout: OperationTimeout.cancel)
            }))
    }

    internal static func longInstall(_ install: LongInstall, script: RemoteScript, run: String, policy: UpdateFollowPolicy,
                                     handle: ProcessHandle?, onOutput: Output?, remote: UpdateRemote) async -> CommandResult {
        let (first, named, position) = await runFollowingMarker(script, first: true, remote: remote, onOutput: onOutput)
        if first.cancelled || handle?.isCancelled == true {
            // The script may have started the run without this Mac having heard of it; a run that is only about to
            // start finds the request and does not begin.
            return first.started ? await stopRun(named ?? run, remote: remote, onOutput: onOutput) : first
        }
        guard sessionBrokeOff(first) else { return first }
        onOutput?(.stderr, Data(("▸ Połączenie z komputerem zostało przerwane, ale instalacja trwa na nim dalej – "
                                 + "łączę się ponownie, aby śledzić jej postęp…\n").utf8))
        var r = await followUpdate(run: named ?? run, attached: true, stopOnCancel: true, policy: policy, handle: handle,
                                   onOutput: onOutput, remote: remote, kind: .install(install), offset: position)
        r.stdout = first.stdout + r.stdout
        return r
    }
}
