import SwiftUI
import CMCRCore

/// Progress of the collections running now („Zbierz prace”, the end of a lesson), by job: Zadania and Aktywność
/// show it instead of the last log line. Changed on the main thread only.
final class CollectProgressBoard: ObservableObject, @unchecked Sendable {
    static let shared = CollectProgressBoard()

    @Published private(set) var byJob: [UUID: CollectProgress] = [:]

    func set(_ job: UUID, _ progress: CollectProgress?) {
        if let progress {
            if byJob[job] != progress { byJob[job] = progress }
        } else if byJob[job] != nil {
            byJob.removeValue(forKey: job)
        }
    }

    /// A handler for one job's collection: at most two updates a second, delivered on the main thread.
    static func reporter(for job: UUID, also: (@Sendable (CollectProgress) -> Void)? = nil) -> CollectProgressHandler {
        let throttle = ProgressThrottle { p in
            DispatchQueue.main.async {
                shared.set(job, p)
                also?(p)
            }
        }
        return { throttle($0) }
    }

    /// Removes a job's line (after its collection ended), behind the updates already on their way.
    static func clear(_ job: UUID) {
        DispatchQueue.main.async { shared.set(job, nil) }
    }
}

/// The progress of a running collection (bar or spinner and „Pobieranie: 340 MB · 11 MB/s”), otherwise `fallback`.
struct CollectProgressOr<Fallback: View>: View {
    let jobID: UUID
    let running: Bool
    @ViewBuilder let fallback: () -> Fallback
    @ObservedObject private var board = CollectProgressBoard.shared

    var body: some View {
        if running, let p = board.byJob[jobID] {
            CollectProgressLabel(progress: p)
        } else {
            fallback()
        }
    }
}

struct CollectProgressLabel: View {
    let progress: CollectProgress

    var body: some View {
        HStack(spacing: 6) {
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
                    .frame(width: 60)
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
            Text(progress.label)
                .lineLimit(1)
                .truncationMode(.tail)
                .monospacedDigit()
        }
        .help(progress.label)
        .accessibilityElement(children: .combine)
    }
}
