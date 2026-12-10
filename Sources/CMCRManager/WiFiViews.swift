import CMCRCore
import SwiftUI

/// Wi‑Fi of the iMacs in the app (README › Sieć Wi‑Fi): the lab's network in Settings, the Wi‑Fi section of the panel
/// szczegółów, the „Inna sieć Wi‑Fi” tile and „Zapomnij inne sieci Wi‑Fi…”. The periodic status reads Wi‑Fi without
/// sudo; macOS 15 and later hide the network's name from it, so „Sprawdź Wi‑Fi” (and the removal) read it again with
/// the administrator's password.
@MainActor
final class WiFiModel: ObservableObject {
    static let shared = WiFiModel()

    struct Checked {
        let state: WiFiState
        let at: Date
    }

    /// The last on-demand check per Mac (with root for a hidden name).
    @Published var checked: [UUID: Checked] = [:]
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var checking = Set<UUID>()
    @Published var confirm: ConfirmRequest?
    @Published var notice: String?

    /// A name read as root is shown in place of „nieznana” this long after the check.
    static let checkedValidity: TimeInterval = 15 * 60

    /// Wi‑Fi of `m`: the last status, with the network's name from a recent check when the status could not read it.
    func state(_ model: AppModel, _ m: Machine) -> WiFiState {
        var w = model.status(m).wifi
        guard let c = checked[m.id], Date().timeIntervalSince(c.at) < Self.checkedValidity else { return w }
        if !w.reported { return c.state }
        if w.ssidHidden, c.state.device == w.device, let name = c.state.ssid {
            w.ssid = name
            w.ssidSource = c.state.ssidSource
            w.ssidHidden = false
        }
        return w
    }

    /// Reads Wi‑Fi of the Macs that answer now; returns the fresh states (Macs whose check failed are left out).
    @discardableResult
    func check(_ model: AppModel, _ targets: [Machine]) async -> [UUID: WiFiState] {
        let list = targets.filter { model.knownReachability($0) == .online && !checking.contains($0.id) }
        guard !list.isEmpty else { return [:] }
        let ss = model.sshSettings
        let timeout = TimeInterval(model.settings.connectTimeout + 25)
        let jobs = list.map { ($0, model.password(for: $0)) }
        checking.formUnion(list.map(\.id))
        let results = await withTaskGroup(of: (UUID, CommandResult).self) { group in
            for (m, pw) in jobs {
                group.addTask { (m.id, await SSH.run(Scripts.wifiCheck(), on: m, password: pw, settings: ss, timeout: timeout)) }
            }
            var out: [(UUID, CommandResult)] = []
            for await result in group { out.append(result) }
            return out
        }
        var fresh: [UUID: WiFiState] = [:]
        for (id, r) in results {
            checking.remove(id)
            if r.succeeded {
                let state = WiFiState(info: Parsers.keyValues(r.stdoutText))
                checked[id] = Checked(state: state, at: Date())
                errors[id] = nil
                fresh[id] = state
            } else {
                errors[id] = SSH.diagnose(r).1
            }
        }
        return fresh
    }

    /// „Zapomnij inne sieci Wi‑Fi…”: reads Wi‑Fi of `targets` again, then asks with the networks listed per Mac and
    /// removes only those (the script checks the rules once more on the iMac).
    func forgetOthers(_ model: AppModel, _ targets: [Machine]) {
        let lab = model.settings.labWiFi
        guard !lab.isEmpty else {
            notice = "Najpierw ustaw sieć Wi‑Fi pracowni (Konfiguracja › Ustawienia › Połączenie z iMacami)."
            return
        }
        let online = targets.filter { model.knownReachability($0) == .online }
        guard !online.isEmpty else {
            notice = "Zaznaczone komputery są niedostępne – odśwież ich stan i spróbuj ponownie."
            return
        }
        Task {
            let fresh = await check(model, online)
            var plans: [UUID: WiFiForgetPlan] = [:]
            var lines: [String] = []
            for m in online {
                if let state = fresh[m.id] {
                    let plan = WiFiForgetPlan(state: state, lab: lab)
                    plans[m.id] = plan
                    lines.append("\(m.name): \(plan.summary(lab: lab))")
                } else {
                    lines.append("\(m.name): pominięty – \(errors[m.id] ?? "nie udało się sprawdzić Wi‑Fi")")
                }
            }
            let work = online.filter { !(plans[$0.id]?.remove.isEmpty ?? true) }
            let list = Self.shortList(lines)
            guard !work.isEmpty else {
                notice = "Nie ma czego zapominać.\n\n" + list
                return
            }
            let networks = plans.mapValues(\.remove)
            confirm = ConfirmRequest(
                title: "Zapomnieć inne sieci Wi‑Fi?",
                message: Self.forgetConfirmMessage(lab: lab, list: list),
                button: "Zapomnij sieci", destructive: true, targets: work
            ) {
                model.runScript("Zapomnij inne sieci Wi‑Fi", on: work,
                                script: { m in Scripts.wifiForgetOthers(lab: lab, networks: networks[m.id] ?? []) }) { m, _ in
                    self.checked[m.id] = nil
                    model.refreshStatus([m])
                }
            }
        }
    }

    /// The confirmation of „Zapomnij inne sieci Wi‑Fi…”: the current network stays only when its name is known (the
    /// per-Mac lines warn otherwise, `WiFiForgetPlan.currentUnknownWarning`).
    static func forgetConfirmMessage(lab: String, list: String) -> String {
        "Zostaną zapomniane zapamiętane sieci Wi‑Fi inne niż sieć pracowni „\(lab)” – razem z zapisanymi hasłami: aby "
            + "znów się z nimi połączyć, trzeba będzie wpisać hasło przy komputerze. Sieć pracowni zostaje zawsze, a sieć, "
            + "z którą iMac jest teraz połączony – gdy znana jest jej nazwa (inaczej przy iMacu jest uwaga).\n\n" + list
    }

    /// At most 12 Macs in a dialog, then „… i N innych”.
    static func shortList(_ lines: [String]) -> String {
        guard lines.count > 12 else { return lines.joined(separator: "\n") }
        return (lines.prefix(11) + ["… i \(Polish.computers(lines.count - 11)) więcej"]).joined(separator: "\n")
    }
}

/// The confirmation and the notices of `WiFiModel`, attached once to the Komputery view (the panel szczegółów is
/// part of it).
struct WiFiDialogs: ViewModifier {
    @ObservedObject private var wifi = WiFiModel.shared

    func body(content: Content) -> some View {
        content
            .confirmation($wifi.confirm)
            .alert("Sieci Wi‑Fi", isPresented: Binding(get: { wifi.notice != nil }, set: { if !$0 { wifi.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(wifi.notice ?? "")
            }
    }
}

/// „Sieć Wi‑Fi pracowni” in Konfiguracja › Ustawienia › Połączenie z iMacami (and the Settings window).
struct WiFiLabSetting: View {
    @EnvironmentObject var model: AppModel

    /// Networks remembered on the iMacs at the last check, so nobody has to type the name.
    var seen: [String] {
        Set(model.machines.flatMap { model.status($0).wifi.remembered }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        let lab = model.settings.labWiFi
        LabeledContent {
            HStack(spacing: 8) {
                TextField("Sieć Wi‑Fi pracowni", text: $model.settings.labWiFi, prompt: Text("nie sprawdzaj"))
                    .labelsHidden()
                    .frame(minWidth: 140)
                if !seen.isEmpty {
                    Menu("Wybierz…") {
                        ForEach(seen, id: \.self) { name in
                            Button(name) { model.settings.labWiFi = name }
                        }
                    }
                    .fixedSize()
                    .help("Sieci zapamiętane na iMacach (z ostatniego sprawdzenia stanu)")
                }
            }
        } label: {
            SettingLabel(title: "Sieć Wi‑Fi pracowni",
                         caption: "Nazwa sieci (SSID), z którą mają być połączone iMaki – puste: nie sprawdzaj. Wielkość liter i spacje mają znaczenie",
                         icon: "wifi", color: .blue)
        }
        if lab != lab.trimmingCharacters(in: .whitespacesAndNewlines) {
            Label("Nazwa zaczyna się lub kończy spacją – sprawdź, czy tak nazywa się sieć.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

/// The Wi‑Fi part of the panel szczegółów.
struct WiFiInspectorSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var wifi = WiFiModel.shared
    let machine: Machine

    var body: some View {
        let lab = model.settings.labWiFi
        let w = wifi.state(model, machine)
        let verdict = w.verdict(lab: lab)
        Section("Wi‑Fi") {
            LabeledContent("Sieć") {
                Text(verdict.text)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(verdict == .hidden || verdict == .notReported ? .secondary : .primary)
                    .textSelection(.enabled)
            }
            if w.isMismatch(lab: lab) {
                Label("Inna niż sieć pracowni „\(lab)”", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if verdict == .hidden {
                Text("macOS ukrywa nazwę sieci przed połączeniem zdalnym. „Sprawdź Wi‑Fi” odczyta ją z hasłem administratora.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if w.ssidSource == "wdutil", let at = wifi.checked[machine.id]?.at {
                Text("Nazwa odczytana jako administrator o \(at.formatted(date: .omitted, time: .shortened)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if w.device != nil {
                LabeledContent("Połączenie z aplikacją", value: w.managementText)
                LabeledContent("Zapamiętane sieci") {
                    Text(w.remembered.isEmpty ? "brak" : w.remembered.map { "„\($0)”" }.joined(separator: ", "))
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                if !lab.isEmpty, !w.remembered.contains(lab) {
                    Label("Sieć pracowni „\(lab)” nie jest zapamiętana na tym iMacu", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = wifi.errors[machine.id] {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if wifi.checking.contains(machine.id) { ProgressView().controlSize(.small) }
                Spacer()
                Button {
                    Task { await wifi.check(model, [machine]) }
                } label: {
                    Label("Sprawdź Wi‑Fi", systemImage: "arrow.clockwise")
                }
                .disabled(wifi.checking.contains(machine.id))
                .help("Odczytaj Wi‑Fi jeszcze raz – z zapisanym hasłem administratora także nazwę sieci, którą macOS ukrywa")
                Button {
                    wifi.forgetOthers(model, [machine])
                } label: {
                    Label("Zapomnij inne sieci Wi‑Fi…", systemImage: "wifi.slash")
                }
                .disabled(lab.isEmpty || w.otherNetworks(lab: lab).isEmpty || wifi.checking.contains(machine.id))
                .help(lab.isEmpty ? "Najpierw ustaw sieć Wi‑Fi pracowni w Ustawieniach"
                      : "Usuń z tego iMaca zapamiętane sieci inne niż „\(lab)” (z ich hasłami) – najpierw pokaże listę")
            }
            .controlSize(.small)
        }
    }
}
