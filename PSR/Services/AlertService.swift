import Foundation
import UserNotifications
import Observation

// MARK: - NWS GeoJSON decoding

/// GeoJSON geometry limited to what NWS returns for alerts and zones.
struct GeoJSONGeometry: Decodable {
    var polygons: [[GeoPoint]]

    private enum CodingKeys: String, CodingKey { case type, coordinates, geometries }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        func ring(_ raw: [[Double]]) -> [GeoPoint] {
            raw.compactMap { $0.count >= 2 ? GeoPoint(latitude: $0[1], longitude: $0[0]) : nil }
        }
        switch type {
        case "Polygon":
            let coords = try c.decode([[[Double]]].self, forKey: .coordinates)
            polygons = coords.prefix(1).map(ring)            // outer ring only
        case "MultiPolygon":
            let coords = try c.decode([[[[Double]]]].self, forKey: .coordinates)
            polygons = coords.compactMap { $0.first.map(ring) }
        case "GeometryCollection":
            let geoms = try c.decode([GeoJSONGeometry].self, forKey: .geometries)
            polygons = geoms.flatMap(\.polygons)
        default:
            polygons = []
        }
    }
}

struct NWSAlertCollection: Decodable {
    struct Feature: Decodable {
        var geometry: GeoJSONGeometry?
        var properties: Properties
    }

    struct Properties: Decodable {
        var id: String
        var areaDesc: String?
        var geocode: Geocode?
        var affectedZones: [String]?
        var sent: String?
        var effective: String?
        var onset: String?
        var expires: String?
        var ends: String?
        var status: String?
        var messageType: String?
        var severity: String?
        var certainty: String?
        var urgency: String?
        var event: String?
        var senderName: String?
        var headline: String?
        var description: String?
        var instruction: String?
        var response: String?
    }

    struct Geocode: Decodable {
        var SAME: [String]?
        var UGC: [String]?
    }

    var features: [Feature]
    var title: String?
    var updated: String?
}

struct NWSZoneFeature: Decodable {
    var geometry: GeoJSONGeometry?
}

extension EmergencyAlert {
    init(nws f: NWSAlertCollection.Feature) {
        let p = f.properties
        self.init(
            id: p.id,
            event: p.event ?? "Alert",
            headline: p.headline ?? p.event ?? "Alert",
            description: p.description ?? "",
            instruction: p.instruction ?? "",
            areaDesc: p.areaDesc ?? "",
            severity: AlertSeverity(rawValue: p.severity ?? "") ?? .unknown,
            urgency: p.urgency ?? "Unknown",
            certainty: p.certainty ?? "Unknown",
            messageType: p.messageType ?? "Alert",
            status: p.status ?? "Actual",
            senderName: p.senderName ?? "National Weather Service",
            response: p.response ?? "",
            sent: ISODate.parse(p.sent),
            effective: ISODate.parse(p.effective),
            onset: ISODate.parse(p.onset),
            expires: ISODate.parse(p.expires),
            ends: ISODate.parse(p.ends),
            sameCodes: p.geocode?.SAME ?? [],
            ugcCodes: p.geocode?.UGC ?? [],
            affectedZones: (p.affectedZones ?? []).compactMap(URL.init(string:)),
            polygons: f.geometry?.polygons ?? []
        )
    }
}

// MARK: - NWS API client

/// National Weather Service alerts API (api.weather.gov). Free, no key; requires a User-Agent.
/// NWS also relays many non-weather civil alerts (evacuation, shelter-in-place, law enforcement,
/// child abduction, 911 outage, civil danger) through this same feed.
struct NWSClient {
    var userAgent: String
    static let base = URL(string: "https://api.weather.gov")!

    private var headers: [String: String] {
        ["User-Agent": userAgent, "Accept": "application/geo+json"]
    }

    func activeAlerts(at point: GeoPoint) async throws -> [EmergencyAlert] {
        // NWS rejects/redirects coordinates with more than 4 decimal places.
        let q = String(format: "%.4f,%.4f", point.latitude, point.longitude)
        var comps = URLComponents(url: Self.base.appendingPathComponent("alerts/active"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "point", value: q)]
        return try await fetch(comps.url!)
    }

    func activeAlerts(area stateCode: String) async throws -> [EmergencyAlert] {
        var comps = URLComponents(url: Self.base.appendingPathComponent("alerts/active"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "area", value: stateCode.uppercased())]
        return try await fetch(comps.url!)
    }

    private func fetch(_ url: URL) async throws -> [EmergencyAlert] {
        let collection = try await HTTPClient.shared.json(NWSAlertCollection.self, from: url, headers: headers)
        return collection.features
            .map(EmergencyAlert.init(nws:))
            .filter { $0.status == "Actual" && !$0.isExpired }
            .sorted { ($0.severity, $0.sent ?? .distantPast) > ($1.severity, $1.sent ?? .distantPast) }
    }

    func zoneGeometry(_ url: URL) async throws -> [[GeoPoint]] {
        let zone = try await HTTPClient.shared.json(NWSZoneFeature.self, from: url, headers: headers)
        return zone.geometry?.polygons ?? []
    }
}

// MARK: - Alert center

@MainActor
@Observable
final class AlertService {
    private(set) var alerts: [EmergencyAlert] = []
    private(set) var regionAlerts: [EmergencyAlert] = []
    private(set) var lastUpdated: Date?
    private(set) var error: String?
    private(set) var isLoading = false
    private(set) var monitoredPoint: GeoPoint?
    private(set) var notificationsAuthorized = false

    @ObservationIgnored private var zoneCache: [URL: [[GeoPoint]]] = [:]
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var settingsProvider: () -> AppSettings = { AppSettings() }

    nonisolated static let monitorPointKey = "psr.alerts.monitorPoint"
    nonisolated static let notifiedKey = "psr.alerts.notifiedIDs"

    func configure(settings: @escaping () -> AppSettings) {
        settingsProvider = settings
    }

    // Loading

    func refresh(for point: GeoPoint) async {
        monitoredPoint = point
        Self.persistMonitorPoint(point)
        isLoading = true
        defer { isLoading = false }
        let settings = settingsProvider()
        do {
            let fetched = try await NWSClient(userAgent: settings.userAgent).activeAlerts(at: point)
            alerts = fetched
            lastUpdated = Date()
            error = nil
            await resolveGeometry(for: fetched.prefix(10).map { $0 }, into: \.alerts)
            await Self.notifyNew(fetched, settings: settings)
        } catch {
            self.error = AppError.wrap(error).localizedDescription
        }
    }

    func loadRegion(stateCode: String) async {
        let settings = settingsProvider()
        do {
            let fetched = try await NWSClient(userAgent: settings.userAgent).activeAlerts(area: stateCode)
            regionAlerts = fetched
            await resolveGeometry(for: fetched.filter(\.isWarning).prefix(25).map { $0 }, into: \.regionAlerts)
        } catch {
            self.error = AppError.wrap(error).localizedDescription
        }
    }

    /// Alerts issued by zone (no polygon) get their zone outlines fetched so they can be drawn on the map.
    private func resolveGeometry(for list: [EmergencyAlert], into keyPath: ReferenceWritableKeyPath<AlertService, [EmergencyAlert]>) async {
        let ua = settingsProvider().userAgent
        for alert in list where alert.polygons.isEmpty {
            var rings: [[GeoPoint]] = []
            for zone in alert.affectedZones.prefix(8) {
                if let cached = zoneCache[zone] {
                    rings += cached
                } else if let fetched = try? await NWSClient(userAgent: ua).zoneGeometry(zone) {
                    zoneCache[zone] = fetched
                    rings += fetched
                }
            }
            guard !rings.isEmpty else { continue }
            var current = self[keyPath: keyPath]
            if let i = current.firstIndex(where: { $0.id == alert.id }) {
                current[i].polygons = rings
                self[keyPath: keyPath] = current
            }
        }
    }

    func polygons(for alert: EmergencyAlert) async -> [[GeoPoint]] {
        if !alert.polygons.isEmpty { return alert.polygons }
        let ua = settingsProvider().userAgent
        var rings: [[GeoPoint]] = []
        for zone in alert.affectedZones.prefix(12) {
            if let cached = zoneCache[zone] { rings += cached; continue }
            if let fetched = try? await NWSClient(userAgent: ua).zoneGeometry(zone) {
                zoneCache[zone] = fetched
                rings += fetched
            }
        }
        return rings
    }

    // Foreground polling (every 2 minutes while the app is active)

    func startPolling(point: @escaping () -> GeoPoint?) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if let p = point() { await self?.refresh(for: p) }
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // Notifications

    func requestNotificationPermission() async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        notificationsAuthorized = granted
    }

    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsAuthorized = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    nonisolated static func persistMonitorPoint(_ p: GeoPoint) {
        if let data = try? JSONEncoder().encode(p) { UserDefaults.standard.set(data, forKey: monitorPointKey) }
    }

    nonisolated static func storedMonitorPoint() -> GeoPoint? {
        guard let data = UserDefaults.standard.data(forKey: monitorPointKey) else { return nil }
        return try? JSONDecoder().decode(GeoPoint.self, from: data)
    }

    /// Posts a local notification for each alert not notified before that matches the user's preferences.
    nonisolated static func notifyNew(_ alerts: [EmergencyAlert], settings: AppSettings) async {
        guard settings.notificationsEnabled else { return }
        var notified = Set(UserDefaults.standard.stringArray(forKey: notifiedKey) ?? [])
        let center = UNUserNotificationCenter.current()
        for alert in alerts where !notified.contains(alert.id) {
            notified.insert(alert.id)
            guard settings.enabledAlertKinds.contains(alert.kind),
                  alert.severity >= settings.minimumNotifySeverity || alert.severity == .unknown && alert.isWarning,
                  alert.messageType != "Cancel" else { continue }
            let content = UNMutableNotificationContent()
            content.title = alert.event
            content.subtitle = alert.areaDesc.count > 80 ? String(alert.areaDesc.prefix(77)) + "…" : alert.areaDesc
            content.body = alert.headline
            content.sound = .default
            content.threadIdentifier = alert.kind.rawValue
            content.userInfo = ["alertID": alert.id]
            let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
            try? await center.add(request)
        }
        // Keep the notified list bounded.
        UserDefaults.standard.set(Array(notified.suffix(400)), forKey: notifiedKey)
    }

    /// Used by the background refresh task (no UI). Returns true when the fetch succeeded.
    nonisolated static func backgroundCheck() async -> Bool {
        guard let point = storedMonitorPoint() else { return false }
        let settings: AppSettings = {
            if let data = UserDefaults.standard.data(forKey: "psr.settings.v1"),
               let s = try? JSONDecoder().decode(AppSettings.self, from: data) { return s }
            return AppSettings()
        }()
        do {
            let alerts = try await NWSClient(userAgent: settings.userAgent).activeAlerts(at: point)
            await notifyNew(alerts, settings: settings)
            return true
        } catch {
            return false
        }
    }
}
