import Foundation

/// How „Zbierz prace” (and cmcr-pull) moves a student's folder.
public struct CollectOptions: Equatable, Sendable {
    /// The iMac packs with `gzip -1`: student folders (text, project files) shrink several times, which matters
    /// more over Wi‑Fi than the little CPU it costs. The local copy is the same either way.
    public var compress: Bool
    /// „Zbieraj tylko pliki projektów”: leaves out what a program makes or downloads again from the project's own files –
    /// Unity's Library and builds, node_modules, Gradle and Xcode products… (`Scripts.projectFilesProgram`). It is not
    /// collected, so the cleanup leaves it on the Mac too.
    public var projectFilesOnly: Bool
    /// Items at the top of the collected folder that are never collected (the „old” folder of a student's Desktop).
    public var leaveOut: [String]

    public init(compress: Bool = true, projectFilesOnly: Bool = false, leaveOut: [String] = []) {
        self.compress = compress
        self.projectFilesOnly = projectFilesOnly
        self.leaveOut = leaveOut
    }

    var leavesOutAnything: Bool { projectFilesOnly || !leaveOut.isEmpty }
}
