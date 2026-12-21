import CMCRCore
import SwiftUI

/// „Niezebrane prace” above every part of Zajęcia: which Macs still hold work of an earlier lesson.
struct OutstandingWorkBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var classroom = ClassroomModel.shared
    @ObservedObject private var preflight = ClassroomModel.shared.outstandingPreflight
    @Binding var confirm: ConfirmRequest?
    @ViewState private var expanded = false

    var body: some View {
        let entries = classroom.outstanding
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "tray.full.fill").foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Niezebrane prace: \(Self.names(entries))").fontWeight(.semibold).lineLimit(2)
                    Text(OutstandingWork.sharedAccountNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)       // not fixedSize: that made the whole window's content taller than it
                }
                Spacer(minLength: 8)
                Button(expanded ? "Ukryj" : "Szczegóły") { expanded.toggle() }
                    .buttonStyle(.link)
                    .help("Zajęcia, powód i usuwanie z listy")
                Button {
                    classroom.collectOutstanding(model, entries)
                } label: {
                    Label("Zbierz teraz", systemImage: "tray.and.arrow.down.fill")
                }
                .disabled(preflight.isBusy || !entries.contains { model.machine($0.machineID) != nil })
                .help("Tylko zbiera prace do folderu tamtych zajęć – niczego nie zamyka, nie czyści, nie wylogowuje ani nie wyłącza")
            }
            PreflightProgress(preflight: preflight)
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(entries) { row($0) }
                    }
                }
                .frame(maxHeight: min(CGFloat(entries.count) * 40, 170))
            }
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .spaceQuestion(preflight)
    }

    private func row(_ e: OutstandingWork) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(e.machineName).fontWeight(.medium).frame(width: 90, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.lesson)
                Text(model.machine(e.machineID) == nil ? "komputera nie ma już na liście" : e.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(e.reason)
            }
            Spacer()
            Button("Usuń z listy…") {
                confirm = ConfirmRequest(
                    title: "Usunąć z listy niezebranych prac?",
                    message: "\(e.machineName), zajęcia: \(e.lesson). Prace nie zostaną zebrane, a aplikacja przestanie o nich "
                        + "przypominać. Pliki na komputerze ucznia zostaną na miejscu.",
                    button: "Usuń z listy", targets: []) {
                    classroom.removeOutstanding(model, [e.id])
                }
            }
            .buttonStyle(.link)
        }
        .font(.callout)
        .help("Folder zajęć: \(e.folder)")
    }

    static func names(_ entries: [OutstandingWork]) -> String {
        var seen = Set<UUID>()
        return entries.filter { seen.insert($0.machineID).inserted }.map(\.machineName).joined(separator: ", ")
    }
}
