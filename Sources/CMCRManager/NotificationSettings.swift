import AppKit
import CMCRCore
import SwiftUI
import UserNotifications

/// Whether macOS lets the app show its notifications.
enum NotificationPermission: Equatable {
    /// Not read yet.
    case unknown
    /// macOS has not asked the user yet (it does with the first notification).
    case notAsked
    case allowed
    /// Allowed, but without banners: they only wait in Notification Centre.
    case noBanners
    case denied
    /// Started outside an app bundle (`swift run`): there are no notifications.
    case unavailable

    init(_ status: UNAuthorizationStatus, alerts: UNNotificationSetting) {
        switch status {
        case .notDetermined: self = .notAsked
        case .denied: self = .denied
        case .authorized, .provisional: self = alerts == .enabled ? .allowed : .noBanners
        @unknown default: self = .unknown
        }
    }

    var text: String {
        switch self {
        case .unknown: return "Sprawdzanie…"
        case .notAsked: return "Jeszcze nieustawione"
        case .allowed: return "Włączone"
        case .noBanners: return "Bez banerów"
        case .denied: return "Zablokowane"
        case .unavailable: return "Niedostępne"
        }
    }

    var caption: String {
        switch self {
        case .unknown, .allowed:
            return "Gdy pracujesz w innej aplikacji: każdy błąd, koniec zajęć i działania dłuższe niż 30 s"
        case .notAsked:
            return "Kliknij „Zezwól…”, aby macOS zapytał o zgodę teraz, a nie dopiero przy pierwszym powiadomieniu"
        case .noBanners:
            return "macOS nie pokazuje banerów tej aplikacji – powiadomienia o błędach i końcu zajęć zobaczysz tylko w Centrum powiadomień"
        case .denied:
            return "macOS blokuje powiadomienia tej aplikacji – o błędach i końcu zajęć dowiesz się dopiero po przejściu do jej okna"
        case .unavailable:
            return "Ta kopia działa poza pakietem aplikacji (.app), więc macOS nie pokazuje jej powiadomień"
        }
    }

    var needsAttention: Bool { self == .denied || self == .noBanners }

    static func current() async -> NotificationPermission {
        guard JobNotifier.isAvailable else { return .unavailable }
        return await withCheckedContinuation { done in
            UNUserNotificationCenter.current().getNotificationSettings {
                done.resume(returning: NotificationPermission($0.authorizationStatus, alerts: $0.alertSetting))
            }
        }
    }

    /// Ustawienia systemowe › Powiadomienia, on the page of this app.
    static func systemSettingsURL(bundleID: String?) -> URL {
        let page = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        return URL(string: page + (bundleID.map { "?id=\($0)" } ?? "")) ?? URL(string: page)!
    }
}

/// Ustawienia › Powiadomienia: whether macOS shows them, with a way to the system settings.
struct NotificationSettings: View {
    @ViewState private var permission = NotificationPermission.unknown

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    Label {
                        Text(permission.text)
                    } icon: {
                        if permission == .allowed {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if permission.needsAttention {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                    .foregroundStyle(.secondary)
                    if permission == .notAsked {
                        Button("Zezwól…") {
                            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                                Task { @MainActor in permission = await .current() }
                            }
                        }
                        .help("macOS zapyta, czy CMCR Manager może wysyłać powiadomienia")
                    }
                    Button("Ustawienia systemowe…") {
                        NSWorkspace.shared.open(NotificationPermission.systemSettingsURL(bundleID: Bundle.main.bundleIdentifier))
                    }
                    .help("Otwiera Ustawienia systemowe › Powiadomienia")
                }
                .fixedSize()
            } label: {
                SettingLabel(title: "Powiadomienia macOS", caption: permission.caption, icon: "bell.badge.fill", color: .red)
            }
        } header: {
            Text("Powiadomienia")
        }
        .task { permission = await .current() }
        // Changed in the system settings meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { @MainActor in permission = await .current() }
        }
    }
}
