import Foundation

/// How „Zbierz prace” (and cmcr-pull) moves a student's folder.
public struct CollectOptions: Equatable, Sendable {
    /// The iMac packs with `gzip -1`: student folders (text, project files) shrink several times, which matters
    /// more over Wi‑Fi than the little CPU it costs. The local copy is the same either way.
    public var compress: Bool
    /// „Pomijaj foldery podręczne Unity”: leaves out Library, Temp, Logs and obj of every Unity project (a folder
    /// with both Assets and ProjectSettings). Unity rebuilds them, and they are usually most of a project's files
    /// and size. They are not collected, so the cleanup leaves them on the Mac too.
    public var skipUnityCaches: Bool

    public init(compress: Bool = true, skipUnityCaches: Bool = false) {
        self.compress = compress
        self.skipUnityCaches = skipUnityCaches
    }

    /// The folders of a Unity project that Unity rebuilds on its own.
    public static let unityCacheFolders = ["Library", "Temp", "Logs", "obj"]
}
