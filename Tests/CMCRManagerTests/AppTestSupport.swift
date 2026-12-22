import AppKit
import Foundation
import Testing
@testable import CMCRCore
@testable import CMCRManager

/// The app's model tests need a configuration folder, Keychain service and update cache of their own:
/// scripts/test.sh starts `swift test` with them (CMCR_CONFIG_DIR, CMCR_KEYCHAIN_SERVICE, CMCR_PASSWORD,
/// CMCR_UPDATE_STATE_DIR). Without them the suite is skipped, so a plain `swift test` never touches the
/// user's real configuration or Keychain items.
enum AppTestEnvironment {
    static var isIsolated: Bool {
        let env = ProcessInfo.processInfo.environment
        guard let config = env["CMCR_CONFIG_DIR"], let service = env["CMCR_KEYCHAIN_SERVICE"],
              let state = env["CMCR_UPDATE_STATE_DIR"], let mux = env["CMCR_SSH_CONTROL_DIR"],
              env["CMCR_PASSWORD"]?.isEmpty == false else { return false }
        let temporary = [NSTemporaryDirectory(), "/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]
        return service != "pl.cmcr.manager" && service.hasPrefix("pl.cmcr.manager.")
            && [config, state, mux].allSatisfy { path in temporary.contains { path.hasPrefix($0) } }
    }

    /// Host keys the tests trust: a file in the test configuration (never ~/.ssh/known_hosts).
    static var knownHostsFile: URL { ConfigStore.directory.appendingPathComponent("test_known_hosts") }

    /// A Mac that refuses every connection at once (nothing listens on port 1). Each call gets its own account name,
    /// so its connections have their own `HostGate` key: with one shared `nikt@127.0.0.1:1` every closedHost test in
    /// the parallel run queued behind the others' ssh attempts (limit 6) and timed out on a busy CI runner.
    static func closedHost(_ name: String, mac: String = "") -> Machine {
        let user = "nikt" + UUID().uuidString.prefix(8).lowercased()
        return Machine(name: name, address: "127.0.0.1", user: user, port: 1, macAddress: mac)
    }

    @MainActor
    static func makeModel(_ hosts: [Machine]) -> AppModel {
        _ = NSApplication.shared          // NSApp is used for the Dock badge and notifications
        precondition(Keychain.service != "pl.cmcr.manager", "testy nie mogą używać prawdziwego Pęku kluczy")
        let model = AppModel()
        model.settings.extraSSHOptions = "UserKnownHostsFile=\(knownHostsFile.path)"
        precondition(HostTrust.files(model.sshSettings) == [knownHostsFile.path])
        model.machines = hosts
        model.statuses = [:]
        return model
    }

    /// An answer of the status script (`AppModel.statusProbe`): who is at the screen, nil for a Mac that cannot be asked.
    static func status(user: String?) -> CommandResult {
        guard let user else { return CommandResult(exitCode: 1, stderr: Data("sudo: a password is required\n".utf8)) }
        return CommandResult(exitCode: 0, stdout: Data("console=\(user)\nsessions=\(user)\n".utf8))
    }

    /// Polls `condition` on the main actor until it holds or `timeout` passes.
    @MainActor
    /// Returns as soon as `condition` holds, so a generous limit costs nothing when the test passes. 120 s (the longest
    /// operation limit the app tests reach, `AppModel.inventoryTimeout`): the whole suite runs in one parallel
    /// `swift test`, and on a 4-core CI runner the ssh start and the hop back to the main actor took over 30 s.
    static func wait(_ timeout: TimeInterval = 120, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }
}
