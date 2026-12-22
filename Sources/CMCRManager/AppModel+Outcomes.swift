import AppKit
import CMCRCore
import SwiftUI

/// How a batch ended, as the toast, the badge, VoiceOver and the system notification report it.
enum BatchEnding: Equatable {
    /// The teacher stopped it: nobody has to be told.
    case stopped
    /// No Mac ran it (all skipped – `announce` said so when it started – or stopped one by one).
    case nothingRan
    case succeeded
    /// At least one Mac failed.
    case failed
}

extension Batch {
    var ending: BatchEnding {
        if cancelRequested && cancelled > 0 { return .stopped }
        if failed > 0 { return .failed }
        return succeeded > 0 ? .succeeded : .nothingRan
    }

    /// Longest title in a toast: the result after it must stay readable (an install lists every file name).
    static let titleInToast = 48

    /// „Wysłano pliki: 14 komputerów · błąd na imac07”, „Nie udało się: „Uruchom: Safari” · błąd na imac07”.
    var outcomeText: String {
        let shown = title.count > Self.titleInToast ? title.prefix(Self.titleInToast - 1) + "…" : title[...]
        var parts: [String] = []
        if succeeded > 0 || failed == 0 {
            let done = doneTitle ?? "Zakończono „\(shown)”"
            let only = jobs.count == 1 ? jobs[0].machine.name : nil
            parts.append(succeeded > 0 ? "\(done): \(only ?? Polish.computers(succeeded))" : done)
        } else {
            parts.append("Nie udało się: „\(shown)”")
        }
        if failed > 0 {
            let names = jobs.filter { $0.state == .failed }.map(\.machine.name)
            parts.append("błąd " + (names.count <= 3 ? "na \(names.joined(separator: ", "))" : Polish.onComputers(names.count)))
        }
        if skipped > 0 { parts.append("pominięto: \(skipped)") }
        if cancelled > 0 { parts.append("przerwano: \(cancelled)") }
        return parts.joined(separator: " · ")
    }

    /// One part of a lesson routine: the warning before the countdown is not the end of the lesson yet, and the end of
    /// the last part is.
    func isPart(of plan: LessonPlan, range: Range<Int>?) {
        let last = (range?.upperBound ?? plan.steps.count) >= plan.steps.count
        continues = !last
        endsLesson = last && plan.kind == .end
        if last { doneTitle = plan.kind == .end ? "Zajęcia zakończone" : plan.kind == .prepare ? "Komputery przygotowane" : "Zajęcia rozpoczęte" }
    }
}

extension AppModel {
    /// A batch ended: the toast, the badge of unseen failures, VoiceOver and – with the app in the background – the
    /// system notification. Once per batch.
    func batchFinished(_ batch: Batch) {
        guard !batch.endReported else { return }
        batch.endReported = true
        let ending = batch.ending
        switch ending {
        case .failed:
            unseenFailures.insert(batch.id)
            // „Uruchomiono…” of this batch is out of date; a message about something else stays.
            if toast?.batchID == batch.id { toast = nil }
            let failure = ActionToast(message: batch.outcomeText, icon: Job.State.failed.symbol, batchID: batch.id, kind: .failure)
            failureToasts.append(failure)
            speak(failure.message, true)
        case .succeeded where !batch.continues:
            showToast(ActionToast(message: batch.outcomeText, icon: Job.State.succeeded.symbol, batchID: batch.id, kind: .success))
        case .stopped:
            speak("Przerwano „\(batch.title)”", false)
        default:
            break
        }
        if JobNotifier.shouldPost(batch, appIsActive: isAppActive()) { postNotification(batch) }
    }

    /// Closes the failure toasts of `ids` (nil: all). The badge stays until the results are looked at.
    func closeFailureToasts(_ ids: Set<UUID>? = nil) {
        failureToasts.removeAll { ids?.contains($0.id) ?? true }
    }

    /// The results of these batches were on screen (Zadania, Aktywność).
    func failuresSeen(_ ids: Set<UUID>) {
        if !unseenFailures.isDisjoint(with: ids) { unseenFailures.subtract(ids) }
    }

    /// The batch is being repeated: its failure was noticed.
    func failureHandled(_ batchID: UUID) {
        failureToasts.removeAll { $0.batchID == batchID }
        failuresSeen([batchID])
    }

    /// „Nieobejrzane działania z błędami: 2”; nil when there are none.
    var unseenFailuresText: String? {
        unseenFailures.isEmpty ? nil : "Nieobejrzane działania z błędami: \(unseenFailures.count)"
    }
}

/// Reads a message aloud with VoiceOver (does nothing when no assistive program listens).
enum VoiceOver {
    static func announce(_ text: String, important: Bool) {
        var message = AttributedString(text)
        // A failure is not cut off by what VoiceOver reads next.
        message.accessibilitySpeechAnnouncementPriority = important ? .high : .default
        AccessibilityNotification.Announcement(message).post()
    }
}

// MARK: - Badge

/// The red number of unseen failed actions at Zadania in the sidebar.
struct FailureBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.red, in: Capsule())
            .accessibilityLabel("Nieobejrzane działania z błędami: \(count)")
    }

    /// The symbol of a toolbar button with the red number at its corner. A toolbar item takes only a plain image and
    /// a title – overlays are dropped, and its own badges need macOS 26 – so the number is drawn into the image.
    static func toolbarImage(symbol: String, count: Int) -> NSImage {
        let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) ?? NSImage()
        let text = NSAttributedString(string: "\(count)", attributes: [
            .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white,
        ])
        let number = text.size()
        let badge = NSSize(width: max(13, ceil(number.width) + 7), height: 13)
        let size = NSSize(width: base.size.width + 1.5 * badge.width, height: max(base.size.height, 14) + 4)
        return NSImage(size: size, flipped: false) { _ in
            // Room on both sides keeps the symbol centred over the button's title.
            let place = NSRect(x: 0.75 * badge.width, y: 0, width: base.size.width, height: base.size.height)
            base.draw(in: place)
            NSColor.labelColor.set()
            place.fill(using: .sourceAtop)
            let corner = NSRect(x: size.width - badge.width, y: size.height - badge.height, width: badge.width, height: badge.height)
            NSColor.systemRed.set()
            NSBezierPath(roundedRect: corner, xRadius: 6.5, yRadius: 6.5).fill()
            text.draw(at: NSPoint(x: corner.midX - number.width / 2, y: corner.midY - number.height / 2))
            return true
        }
    }
}
