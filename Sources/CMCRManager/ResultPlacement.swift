import CMCRCore
import SwiftUI

/// The part of a long page (Pliki, Instalacja) an action was started from: its result is shown right under that part.
enum PagePart: String, CaseIterable {
    case filesPush, filesCollect, filesClean, filesConvention
    case installLocal, installURL, installBrew, installUnity, installLMStudio

    var section: AppSection {
        switch self {
        case .filesPush, .filesCollect, .filesClean, .filesConvention: return .files
        case .installLocal, .installURL, .installBrew, .installUnity, .installLMStudio: return .install
        }
    }
}

extension Batch {
    /// Where on the page of `section` this batch's result goes; nil = at the bottom (the batch was not started from a
    /// part of that page).
    func place(on section: AppSection) -> PagePart? {
        origin.flatMap { $0.section == section ? $0 : nil }
    }
}

extension AppModel {
    /// Runs `action` (which starts batches synchronously); the batches remember that they were started from `part`.
    @discardableResult
    func from<T>(_ part: PagePart?, _ action: () -> T) -> T {
        let outer = pendingOrigin
        pendingOrigin = part
        defer { pendingOrigin = outer }
        return action()
    }
}

/// „Wynik ostatniego działania” on a page with parts: put one under every part and one with `part: nil` at the bottom;
/// only the one at the place of the last batch shows anything.
struct PlacedResult: View {
    @EnvironmentObject var model: AppModel
    let section: AppSection
    let part: PagePart?

    var body: some View {
        if let batch = model.lastBatch[section], batch.place(on: section) == part {
            Section {
                BatchResultsView(batch: batch)
            } header: {
                Label("Wynik ostatniego działania", systemImage: "list.bullet.rectangle")
            }
            .id(batch.id)
        }
    }
}

/// Brings the result of an action just started from this page into view, when it is not there already.
private struct ScrollToNewResult: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let section: AppSection

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: model.lastBatch[section]?.id) { _, id in
                guard let id else { return }
                // After the update that adds the box to the page.
                DispatchQueue.main.async {
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id) }
                }
            }
        }
    }
}

extension View {
    func scrollsToNewResult(of section: AppSection) -> some View { modifier(ScrollToNewResult(section: section)) }
}
