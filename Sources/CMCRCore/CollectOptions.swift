import Foundation

/// How „Zbierz prace” (and cmcr-pull) moves a student's folder.
public struct CollectOptions: Equatable, Sendable {
    /// The iMac packs with `gzip -1`: student folders (text, project files) shrink several times, which matters
    /// more over Wi‑Fi than the little CPU it costs. The local copy is the same either way.
    public var compress: Bool

    public init(compress: Bool = true) {
        self.compress = compress
    }
}
