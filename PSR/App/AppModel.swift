import Foundation
import SwiftUI
import Observation
import BackgroundTasks
import UserNotifications

enum AppTab: String, CaseIterable, Identifiable {
    case home, scanner, ham, map, alerts, favorites, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .scanner: return "Scanner"
        case .ham: return "Ham"
        case .map: return "Map"
        case .alerts: return "Alerts"
        case .favorites: return "Favorites"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house.fill"
        case .scanner: return "waveform"
        case .ham: return "antenna.radiowaves.left.and.right"
        case .map: return "map.fill"
        case .alerts: return "exclamationmark.triangle.fill"
        case .favorites: return "star.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Root dependency container shared through the SwiftUI environment.
@MainActor
@Observable
final class AppModel {
    nonisolated static let refreshTaskID = "com.psr.PublicSafetyRadio.alertRefresh"

    let settings = SettingsStore()
    let library = LibraryStore()
    let location = LocationService()
    let player = AudioPlayerService()
    let alerts = AlertService()
    let repeaters = RepeaterService()
    let facilities = FacilityService()
    let radio = RadioController()

    var selectedTab: AppTab = .home
    var showFullPlayer = false
    var showSearch = false
    /// Alert opened from a notification tap.
    var pendingAlertID: String?

    @ObservationIgnored private var bootstrapped = false

    init() {
        let settings = self.settings
        let location = self.location
        alerts.configure { settings.value }
        radio.configure { settings.value }
        repeaters.configure(settings: { settings.value },
                            token: { settings.repeaterBookToken },
                            geocode: { try await location.geocode($0) })
        player.autoReconnect = settings.value.autoReconnect
        let library = self.library
        player.onStart = { feed in library.recordPlay(feed) }
    }

    /// The point alerts, repeaters and facilities are centered on.
    var monitoredPoint: GeoPoint? {
        if let saved = library.activeSavedLocation { return saved.point }
        return location.current
    }

    var monitoredName: String {
        if let saved = library.activeSavedLocation { return saved.name }
        if let place = location.placeName {
            return [place, location.state].compactMap { $0 }.joined(separator: ", ")
        }
        return location.isAuthorized ? "Locating…" : "Location not set"
    }

    var monitoredState: String? {
        library.activeSavedLocation?.state ?? location.state
    }

    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        location.requestAccess()
        await alerts.refreshNotificationStatus()
        if settings.value.notificationsEnabled && !alerts.notificationsAuthorized {
            await alerts.requestNotificationPermission()
        }
        alerts.startPolling { [weak self] in self?.monitoredPoint }
        Task { await repeaters.syncDirectory() }
        Self.scheduleBackgroundRefresh()
    }

    /// Reloads everything that depends on the monitored location.
    func refreshLocalData() async {
        guard let p = monitoredPoint else { return }
        async let a: Void = alerts.refresh(for: p)
        async let r: Void = repeaters.loadNearby(p)
        async let f: Void = facilities.load(around: p, radiusMeters: settings.value.searchRadiusMiles * 1609.344)
        _ = await (a, r, f)
    }

    func play(_ feed: AudioFeed, from list: [AudioFeed]? = nil) {
        player.autoReconnect = settings.value.autoReconnect
        player.play(feed, queue: list ?? library.feeds)
    }

    // MARK: Background refresh

    nonisolated static func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Shows alert notifications while the app is open and routes taps to the alert.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    var onOpenAlert: (@MainActor (String) -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let id = response.notification.request.content.userInfo["alertID"] as? String {
            Task { @MainActor in self.onOpenAlert?(id) }
        }
        completionHandler()
    }
}
