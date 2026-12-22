import CMCRCore
import SwiftUI

/// One row of the overview table: a Mac with its (possibly last-known) status, flattened for sorting.
struct DashboardRow: Identifiable {
    let machine: Machine
    let status: HostStatus
    let lastSeen: Date?
    let locked: Bool

    var id: UUID { machine.id }
    var name: String { machine.name }
    var account: String { machine.destination }
    /// The logged-in user is shown only while the Mac answers; for offline Macs it would be stale.
    var user: String { [.online, .checking].contains(status.reachability) ? (status.consoleUser ?? "") : "" }
    var os: String { status.osVersion ?? "" }
    var model: String { status.model ?? "" }
    var ip: String { status.ip ?? "" }
    var mac: String { status.preferredMAC ?? machine.macAddress }
    var uptime: Double { status.liveUptime ?? -1 }
    var freeGB: Double { status.freeDiskGB ?? -1 }
    var seen: Date { lastSeen ?? .distantPast }
    /// The slower direction of the last speed test; -1 without one.
    var speedRank: Double { status.speed?.slowestMbps ?? -1 }
    var note: String { status.message.isEmpty ? machine.notes : status.message }

    /// Online first, then states that need attention, unknown last.
    var stateRank: Int {
        switch status.reachability {
        case .online: return 0
        case .checking: return 1
        case .authFailed: return 2
        case .error: return 3
        case .offline: return 4
        case .unknown: return 5
        }
    }

    static let lowDiskGB = 15.0
    var lowDisk: Bool { freeGB >= 0 && freeGB < Self.lowDiskGB }
}

struct DashboardView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var classroom = ClassroomModel.shared
    @ObservedObject private var wifi = WiFiModel.shared
    @ViewState private var sortOrder = [KeyPathComparator(\DashboardRow.name, comparator: .localizedStandard)]
    @ViewState private var columns = TableColumnCustomization<DashboardRow>()
    @ViewState private var columnsLoaded = false
    @ViewState private var showRename = false
    @ViewState private var showVersions = false
    @AppStorage("dashboardInspector") private var showInspector = false

    var body: some View {
        VStack(spacing: 0) {
            if PasswordBanner.isNeeded(model) { PasswordBanner() }
            VStack(alignment: .leading, spacing: 14) {
                TargetHeader(section: .dashboard,
                             subtitle: "Kliknij kafelek, aby zaznaczyć pasujące komputery. Kliknięcie wiersza pokazuje jego szczegóły w panelu (⌥⌘I) i nie zmienia zaznaczenia.")
                tiles
                VStack(alignment: .leading, spacing: 6) {
                    table
                    statusLine
                }
            }
            .padding(20)
        }
        .inspector(isPresented: $showInspector) {
            HostInspector()
                .inspectorColumnWidth(min: 240, ideal: 280, max: 420)
        }
        .toolbar {
            ToolbarItemGroup {
                screenSharingButton
                Button {
                    showInspector.toggle()
                } label: {
                    Label("Szczegóły", systemImage: "info.circle")
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help(showInspector ? "Ukryj panel szczegółów (⌥⌘I)" : "Pokaż szczegóły i notatki klikniętego komputera (⌥⌘I)")
                moreMenu
            }
        }
        .sheet(isPresented: $showRename) { RenameComputersSheet() }
        .sheet(isPresented: $showVersions) { AppVersionsSheet() }
        .modifier(WiFiDialogs())
        .onAppear(perform: loadColumns)
        .onChange(of: columns) { _, new in saveColumns(new) }
    }

    // MARK: Toolbar

    /// Terminal and Screen Sharing open one window per Mac, so they act on at most this many selected Macs.
    static let windowLimit = 4

    var windowTargets: (machines: [Machine], note: String) {
        let selected = model.selectedMachines
        let note = selected.count > Self.windowLimit ? " Otworzy się okno dla pierwszych \(Self.windowLimit) z \(selected.count) zaznaczonych." : ""
        return (Array(selected.prefix(Self.windowLimit)), note)
    }

    var screenSharingButton: some View {
        let targets = windowTargets
        return Button {
            targets.machines.forEach(model.openScreenSharing)
        } label: {
            Label("Steruj ekranem", systemImage: "rectangle.on.rectangle")
        }
        .disabled(targets.machines.isEmpty)
        .help("Przejmij mysz i klawiaturę zaznaczonego komputera w aplikacji Udostępnianie ekranu.\(targets.note)")
    }

    var moreMenu: some View {
        let targets = windowTargets
        return Menu {
            Section("Zaznaczone komputery") {
                Button {
                    model.section = .screens
                } label: {
                    Label("Podgląd ekranów", systemImage: "eye")
                }
                Button {
                    targets.machines.forEach(model.openTerminal)
                } label: {
                    Label("Sesja SSH w Terminalu (dla zaawansowanych)", systemImage: "terminal")
                }
                .help("Sesja SSH w aplikacji Terminal.\(targets.note)")
                Button {
                    showRename = true
                } label: {
                    Label("Zmień nazwy komputerów…", systemImage: "pencil")
                }
                Button {
                    wifi.forgetOthers(model, model.selectedMachines)
                } label: {
                    Label("Zapomnij inne sieci Wi‑Fi…", systemImage: "wifi.slash")
                }
                .disabled(model.settings.labWiFi.isEmpty)
                .help(model.settings.labWiFi.isEmpty ? "Najpierw ustaw sieć Wi‑Fi pracowni w Ustawieniach"
                      : "Usuń z zaznaczonych iMaców zapamiętane sieci Wi‑Fi inne niż sieć pracowni – najpierw pokaże listę")
                Button {
                    model.runSpeedTest(model.selectedMachines)
                } label: {
                    Label("Test prędkości połączenia", systemImage: "speedometer")
                }
                .help(SpeedCell.testHelp)
            }
            .disabled(model.selection.isEmpty)
            Section("Raporty") {
                Button {
                    classroom.exportInventory(model)
                } label: {
                    Label("Zapisz raport o komputerach (CSV)…", systemImage: "square.and.arrow.up")
                }
                Button {
                    showVersions = true
                } label: {
                    Label("Porównaj wersje aplikacji…", systemImage: "app.badge.checkmark")
                }
            }
        } label: {
            Label("Więcej", systemImage: "ellipsis.circle")
        }
        .help("Więcej działań: Terminal, zmiana nazw komputerów, raporty")
    }

    // MARK: Tiles

    var tiles: some View {
        let rows = self.rows
        // While the Macs are checked again the tiles keep their last known state (AUDIT KOM-05).
        let known = { (row: DashboardRow) in model.knownReachability(row.machine) }
        let online = rows.filter { known($0) == .online }
        let offline = rows.filter { known($0) == .offline }
        let users = rows.filter { !$0.user.isEmpty && known($0) == .online }
        let problems = rows.filter { [.authFailed, .error].contains(known($0)) }
        let lowDisk = rows.filter(\.lowDisk)
        let lab = model.settings.labWiFi
        let otherWiFi = lab.isEmpty ? [] : rows.filter { known($0) == .online && wifi.state(model, $0.machine).isMismatch(lab: lab) }
        let all = Group {
            tile("Włączone", "\(online.count) z \(rows.count)", "checkmark", .green, online,
                 help: "Zaznacz komputery, które są włączone i odpowiadają")
            tile("Niedostępne", "\(offline.count)", "moon.zzz.fill", .gray, offline,
                 help: "Zaznacz komputery, które nie odpowiadają – są wyłączone lub uśpione (np. aby je obudzić)")
            tile("Zalogowani uczniowie", "\(users.count)", "person.2.fill", .blue, users,
                 help: "Zaznacz komputery, przy których ktoś jest zalogowany")
            tile("Wymaga uwagi", "\(problems.count)", "exclamationmark.triangle.fill",
                 problems.isEmpty ? .gray : .orange, problems,
                 help: "Zaznacz komputery z błędem logowania lub połączenia")
            tile("Mało miejsca na dysku", "\(lowDisk.count)", "externaldrive.fill",
                 lowDisk.isEmpty ? .gray : .orange, lowDisk,
                 help: "Zaznacz komputery, na których zostało mniej niż \(Int(DashboardRow.lowDiskGB)) GB wolnego miejsca")
            if !lab.isEmpty {
                tile("Inna sieć Wi‑Fi", "\(otherWiFi.count)", "wifi.exclamationmark", otherWiFi.isEmpty ? .gray : .orange, otherWiFi,
                     help: "Zaznacz komputery połączone z inną siecią Wi‑Fi niż sieć pracowni „\(lab)”")
            }
        }
        // One row when there is room; with the inspector open in a small window, two or three rows.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { all }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) { all }
        }
    }

    func tile(_ title: String, _ value: String, _ icon: String, _ color: Color, _ rows: [DashboardRow],
              help: String) -> some View {
        let ids = Set(rows.map(\.id))
        // A tile without Macs selects nothing: clicking it must not clear the checked Macs (AUDIT KOM-08).
        return StatTile(title: title, value: value, icon: icon, color: color,
                        active: !ids.isEmpty && ids == model.selection, help: help) {
            if !ids.isEmpty { model.changeSelection(to: ids) }
        }
        .disabled(ids.isEmpty)
    }

    /// When the overview was last checked; it refreshes by itself every 2 minutes.
    var statusLine: some View {
        let checking = model.machines.contains { model.status($0).reachability == .checking }
        let refreshed = model.machines.compactMap { model.status($0).updatedAt }.max()
        let time = refreshed?.formatted(date: .omitted, time: .shortened) ?? ""
        return HStack(spacing: 6) {
            if checking {
                ProgressView().controlSize(.mini)
                Text("Sprawdzanie stanu komputerów…")
            } else if refreshed != nil {
                Image(systemName: "clock").accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    if model.settings.autoSpeedTest {
                        Text("Stan z godz. \(time) – odświeżany automatycznie co 2 minuty, prędkość połączenia co 30 minut")
                    }
                    Text("Stan z godz. \(time) – odświeżany automatycznie co 2 minuty")
                    Text("Stan z godz. \(time)")
                }
            } else {
                Text("Stan nie był jeszcze sprawdzany")
            }
            Spacer(minLength: 8)
            Text("Komputery: \(model.machines.count)")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .help("Kliknij „Odśwież” na pasku narzędzi (⌘R), aby sprawdzić stan teraz")
    }

    // MARK: Table

    var rows: [DashboardRow] {
        model.machines.map { m in
            DashboardRow(machine: m, status: model.status(m), lastSeen: classroom.lastSeen[m.id],
                         locked: classroom.isLocked(m.id))
        }
    }

    typealias Column = TableColumnContent<DashboardRow, KeyPathComparator<DashboardRow>>

    var table: some View {
        // Clicking a row only highlights it (as in the host list): the checked Macs, the targets of every action,
        // stay as they are (AUDIT KOM-09).
        Table(rows.sorted(using: sortOrder), selection: $model.highlightedMachines, sortOrder: $sortOrder,
              columnCustomization: $columns) {
            mainColumns
            detailColumns
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            // Right-clicking a selected row hands over every selected Mac: the menu acts on all of them.
            if ids.count == 1, let id = ids.first {
                Button {
                    model.highlightedMachines = [id]
                    showInspector = true
                } label: {
                    Label("Pokaż szczegóły", systemImage: "info.circle")
                }
                Divider()
            }
            if !ids.isEmpty { MachineContextMenu(ids: ids) }
        } primaryAction: { ids in
            // Double-click or Return on one row shows its details.
            if ids.count == 1, let id = ids.first {
                model.highlightedMachines = [id]
                showInspector = true
            }
        }
    }

    @TableColumnBuilder<DashboardRow, KeyPathComparator<DashboardRow>>
    var mainColumns: some Column {
        TableColumn("Komputer", value: \.name) { row in
            Text(row.name).fontWeight(.medium).lineLimit(1)
        }
        .width(min: 60, ideal: 65)
        .customizationID("name")
        TableColumn("Stan", value: \.stateRank) { row in
            HStack(spacing: 5) {
                StatusDot(reachability: row.status.reachability)
                Text(row.status.reachability.displayName).lineLimit(1)
                if row.locked {
                    Image(systemName: "lock.display")
                        .foregroundStyle(.secondary)
                        .help("Ekran zablokowany (tryb uwagi)")
                        .accessibilityLabel("Ekran zablokowany")
                }
            }
        }
        .width(min: 80, ideal: 105)
        .customizationID("state")
        TableColumn("Zalogowany", value: \.user) { row in
            Text(row.user.isEmpty ? "—" : row.user).lineLimit(1)
        }
        .width(min: 60, ideal: 70)
        .customizationID("user")
        TableColumn("Wolne miejsce", value: \.freeGB) { row in
            DiskCell(status: row.status)
        }
        .width(min: 55, ideal: 65)
        .customizationID("disk")
        // With the details panel open (it shows the disk and macOS of the clicked Mac) these two give way, so
        // the table fits a 1180 pt window without scrolling sideways (AUDIT UI-13); a column the user showed or
        // hid explicitly stays as chosen.
        .defaultVisibility(showInspector ? .hidden : .automatic)
        TableColumn("macOS", value: \.os) { row in
            Text(row.os.isEmpty ? "—" : row.os)
        }
        .width(min: 45, ideal: 50)
        .customizationID("os")
        .defaultVisibility(showInspector ? .hidden : .automatic)
        TableColumn("Prędkość", value: \.speedRank) { row in
            SpeedCell(status: row.status, measuring: model.speedInFlight.contains(row.id))
        }
        .width(min: 60, ideal: 80)
        .customizationID("speed")
        .defaultVisibility(showInspector ? .hidden : .automatic)
    }

    /// Hidden at first, so the default columns (with Uwagi) fit a 1180 pt window; the inspector shows all of these,
    /// and a right-click on the table header adds them to the table.
    @TableColumnBuilder<DashboardRow, KeyPathComparator<DashboardRow>>
    var detailColumns: some Column {
        TableColumn("Ostatnio widziany", value: \.seen) { row in
            LastSeenText(row: row)
        }
        .width(min: 80, ideal: 105)
        .customizationID("lastSeen")
        .defaultVisibility(.hidden)
        TableColumn("Włączony od", value: \.uptime) { row in
            Text(row.status.liveUptimeText ?? "—").lineLimit(1)
        }
        .width(min: 60, ideal: 75)
        .customizationID("uptime")
        .defaultVisibility(.hidden)
        TableColumn("Adres IP", value: \.ip) { row in
            Text(row.ip.isEmpty ? "—" : row.ip).font(.body.monospacedDigit())
        }
        .width(min: 80, ideal: 105)
        .customizationID("ip")
        .defaultVisibility(.hidden)
        TableColumn("Adres MAC", value: \.mac) { row in
            Text(row.mac.isEmpty ? "—" : row.mac).font(.body.monospaced())
        }
        .width(min: 120, ideal: 140)
        .customizationID("mac")
        .defaultVisibility(.hidden)
        TableColumn("Model", value: \.model) { row in
            Text(row.model.isEmpty ? "—" : row.model)
        }
        .width(min: 70, ideal: 90)
        .customizationID("model")
        .defaultVisibility(.hidden)
        TableColumn("Konto administratora", value: \.account) { row in
            Text(row.account)
        }
        .width(min: 120, ideal: 160)
        .customizationID("account")
        .defaultVisibility(.hidden)
        TableColumn("Uwagi", value: \.note) { row in
            Text(row.note)
                .lineLimit(1)
                .foregroundStyle(row.status.message.isEmpty ? Color.secondary : Color.orange)
                .help(row.note)
        }
        .width(min: 60, ideal: 60)
        .customizationID("notes")
    }

    // MARK: Column layout persistence

    func loadColumns() {
        guard !columnsLoaded else { return }
        columnsLoaded = true
        let state = classroom.config.dashboardTableState
        guard !state.isEmpty, let data = Data(base64Encoded: state),
              let saved = try? JSONDecoder().decode(TableColumnCustomization<DashboardRow>.self, from: data) else { return }
        columns = saved
    }

    func saveColumns(_ value: TableColumnCustomization<DashboardRow>) {
        guard columnsLoaded, let data = try? JSONEncoder().encode(value) else { return }
        let encoded = data.base64EncodedString()
        if classroom.config.dashboardTableState != encoded { classroom.config.dashboardTableState = encoded }
    }
}

/// Clickable summary tile (laid out like the smart lists in Reminders): a number that selects the matching Macs.
struct StatTile: View {
    let title: String
    let value: String
    let icon: String
    let color: Color
    /// The tile's Macs are exactly the checked ones.
    var active = false
    var help: String
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(color.gradient))
                    Spacer(minLength: 2)
                    Text(value)
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Text(title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minWidth: 100, idealWidth: 108, maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.background.secondary)))
            .overlay(shape.strokeBorder(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator),
                                        lineWidth: active ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel("\(title): \(value)")
        .accessibilityHint(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct DiskCell: View {
    let status: HostStatus

    var body: some View {
        if let free = status.freeDiskGB, let total = status.totalDiskGB, total > 0 {
            let low = free < DashboardRow.lowDiskGB
            let text = Text(String(format: "%.0f GB", free))
                .monospacedDigit()
                .foregroundStyle(low ? .orange : .primary)
            // Low disk space is marked by a shape too, not only the colour (AUDIT UI-19).
            let mark = Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel("Mało miejsca")
            // In a narrow column (details panel open in a small window) the gauge gives way (AUDIT UI-13).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Gauge(value: max(0, total - free), in: 0...total) { EmptyView() }
                        .gaugeStyle(.accessoryLinearCapacity)
                        .tint(low ? .orange : .accentColor)
                        .frame(width: 44)
                    text
                    if low { mark }
                }
                HStack(spacing: 4) {
                    text
                    if low { mark }
                }
            }
            .help(String(format: "Wolne %.0f z %.0f GB", free, total))
        } else {
            Text("—")
        }
    }
}

/// The last speed test of a Mac: „↓412 ↑380 Mb/s” (iMac → this Mac, this Mac → iMac). A slow connection (below
/// 20 Mb/s either way) is orange with a mark; an old result of a Mac that is off or whose last attempt failed is grey.
struct SpeedCell: View {
    let status: HostStatus
    let measuring: Bool

    static let testHelp = "Zmierz po kolei, z jaką prędkością zaznaczone komputery łączą się z tym Makiem "
        + "(przez SSH, próbka 32 MB w każdą stronę, po jednym komputerze)"

    var body: some View {
        HStack(spacing: 4) {
            if measuring {
                ProgressView().controlSize(.mini)
            }
            if let s = status.speed, let text = s.shortText {
                let stale = status.reachability != .online || s.error != nil
                ViewThatFits(in: .horizontal) {
                    Text(text + " Mb/s")
                    Text(text)
                }
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(s.isSlow ? Color.orange : stale ? Color.secondary : Color.primary)
                // Marked by a shape too, not only the colour (AUDIT UI-19).
                if s.isSlow {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Wolne połączenie")
                }
            } else if !measuring {
                Text("—").foregroundStyle(.secondary)
            }
        }
        .help(help)
    }

    var help: String {
        var lines = status.speed?.detailLines ?? []
        if measuring { lines.insert("Trwa pomiar prędkości…", at: 0) }
        if lines.isEmpty {
            lines = ["Prędkość połączenia z tym Makiem nie była jeszcze mierzona (Więcej › Test prędkości połączenia)."]
        }
        return lines.joined(separator: "\n")
    }
}

struct LastSeenText: View {
    let row: DashboardRow

    var body: some View {
        if row.status.reachability == .online {
            Text("teraz").foregroundStyle(.secondary)
        } else if let seen = row.lastSeen {
            Text(seen, format: .relative(presentation: .named))
                .help(seen.formatted(date: .abbreviated, time: .shortened))
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }
}
