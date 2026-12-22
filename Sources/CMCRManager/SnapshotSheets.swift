import AppKit
import CMCRCore
import SwiftUI

/// Extra state and sheets for SnapshotRenderer (UI review of Pliki, Przeglądarka plików, Polecenia, Aplikacje,
/// Instalacja, Aktualizacje):
/// - CMCR_SNAPSHOT_BROWSE=<remote folder> opens it in the file browser (and the folder picker) first;
/// - CMCR_SNAPSHOT_PRELOAD=updates,programs,installed,lmstudio,command,advanced fills the pages first: checks macOS updates, reads the
///   installed apps, runs `echo` from Polecenia (only with a demo or test configuration: Tests/ui/demo-env.sh),
///   opens the advanced push options; `outcomes`: made-up uploads and failures (results box, toasts, badges) – nothing
///   is sent to any Mac;
/// - CMCR_SNAPSHOT_SHEETS=folder-picker,save-snippet,lesson-end also renders those sheets on their own: a sheet is a separate
///   window, so the snapshot of the main window does not include it. Files: sheet-<name>-light/dark.png.
@MainActor
enum SnapshotSheets {
    static func prepare(_ model: AppModel, env: [String: String]) {
        if let path = env["CMCR_SNAPSHOT_BROWSE"], !path.isEmpty {
            model.files.browser.open(path, on: model.files.browser.preferredHostID())
        }
        let preload = Set((env["CMCR_SNAPSHOT_PRELOAD"] ?? "").split(separator: ",").map(String.init))
        if preload.contains("advanced") { model.files.showAdvanced = true }
        let targets = model.selectedMachines
        guard !preload.isEmpty, !targets.isEmpty else { return }
        let section = model.section
        if preload.contains("installed") { model.refreshInstalledApps(targets) }
        if preload.contains("lmstudio") { model.refreshLMStudio(targets) }
        if preload.contains("updates") {
            model.section = .updates
            model.checkUpdates(targets)
        }
        if preload.contains("programs") {
            model.section = .updates
            model.checkCaskPrograms(on: targets)
        }
        if preload.contains("command") {
            model.section = .commands
            model.runCommand("echo \"Gotowe na $(hostname -s)\"", asRoot: false, on: targets)
        }
        if preload.contains("outcomes") { prepareOutcomes(model, targets) }
        model.section = section
    }

    /// Jobs that never connect anywhere: two actions that failed on one Mac each, and an upload half-way.
    private static func prepareOutcomes(_ model: AppModel, _ targets: [Machine]) {
        func run(_ title: String, _ part: PagePart, done: String?, _ operation: @escaping @MainActor (Machine, Job) async -> CommandResult) {
            model.from(part) {
                _ = model.runBatch(title, on: targets, includeUnreachable: true, doneTitle: done, operation: operation)
            }
        }
        for (title, part, done) in [("Instalacja: Scratch.pkg", PagePart.installLocal, "Zakończono instalację" as String?),
                                    ("Wyczyść /Users/student/Public/cmcr", .filesClean, nil)] {
            run(title, part, done: done) { m, job in
                job.note("Gotowe.")
                return m.id == targets.last?.id ? .failure("Brak miejsca na dysku.") : CommandResult(exitCode: 0)
            }
        }
        run("Wysyłanie 3 el. → /Users/student/Public/cmcr", .filesPush, done: "Wysłano pliki") { m, job in
            let n = Int64((targets.firstIndex { $0.id == m.id } ?? 0) + 1)
            job.setTransfer(TransferProgress(phase: .sending, sent: 15_000_000 * n, total: 120_000_000,
                                             bytesPerSecond: 11_000_000, eta: 7))
            while !job.handle.isCancelled { try? await Task.sleep(nanoseconds: 200_000_000) }
            return .cancelledResult
        }
    }

    static func renderRequested(_ model: AppModel, env: [String: String], into output: URL, wait: Double) async {
        for name in (env["CMCR_SNAPSHOT_SHEETS"] ?? "").split(separator: ",").map(String.init) {
            await render(name, model: model, into: output, wait: wait)
        }
    }

    static func view(_ name: String, model: AppModel) -> (view: AnyView, size: NSSize?)? {
        switch name {
        case "folder-picker":
            let start = ProcessInfo.processInfo.environment["CMCR_SNAPSHOT_BROWSE"] ?? model.files.destination
            let request = RemoteFolderRequest(purpose: .pushDestination, initialPath: start) { _ in }
            return (AnyView(RemoteFolderPicker(app: model, request: request)), NSSize(width: 1020, height: 680))
        case "save-snippet":
            return (AnyView(SnippetSaveSheet()), nil)
        case "lesson-end":
            // The question before the end of a lesson on the checked Macs.
            let targets = model.selectedMachines
            guard let r = ClassroomModel.shared.endConfirmation(model, targets: targets, silent: []) else { return nil }
            return (AnyView(ConfirmSheet(request: r, targets: targets) {}.environmentObject(model)), nil)
        default:
            return nil
        }
    }

    static func render(_ name: String, model: AppModel, into output: URL, wait: Double) async {
        guard let sheet = view(name, model: model) else {
            FileHandle.standardError.write(Data("Nieznany arkusz: \(name)\n".utf8))
            return
        }
        let host = NSHostingView(rootView: sheet.view
            .background(Color(nsColor: .windowBackgroundColor))
            .environmentObject(model)
            .environmentObject(model.screens))
        let size = sheet.size ?? host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        // Borderless like a sheet: no title bar above the content.
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let url = output.appendingPathComponent("sheet-\(name)-\(suffix).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print(url.path)
        }
    }
}
