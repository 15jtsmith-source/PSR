import Foundation
import Observation

// MARK: - Settings

struct AppSettings: Codable, Equatable {
    // Identity / API etiquette
    var contactEmail: String = ""
    var callsign: String = ""
    var licenseAcknowledged: Bool = false

    // Data sources
    var useRepeaterBook: Bool = false
    var repeaterBookUserAgent: String = ""
    var searchRadiusMiles: Double = 25

    // Alerts
    var notificationsEnabled: Bool = true
    var enabledAlertKinds: [AlertKind] = AlertKind.allCases
    var minimumNotifySeverity: AlertSeverity = .moderate
    var monitorCurrentLocation: Bool = true

    // Audio
    var autoReconnect: Bool = true

    // Radio
    var rigHost: String = ""
    var rigPort: Int = 4532
    var maxTransmitSeconds: Int = 120

    // Dashboard
    var dashboardSections: [DashboardSection] = DashboardSection.allCases

    init() {}

    init(from decoder: Decoder) throws {
        let d = AppSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contactEmail = (try? c.decode(String.self, forKey: .contactEmail)) ?? d.contactEmail
        callsign = (try? c.decode(String.self, forKey: .callsign)) ?? d.callsign
        licenseAcknowledged = (try? c.decode(Bool.self, forKey: .licenseAcknowledged)) ?? d.licenseAcknowledged
        useRepeaterBook = (try? c.decode(Bool.self, forKey: .useRepeaterBook)) ?? d.useRepeaterBook
        repeaterBookUserAgent = (try? c.decode(String.self, forKey: .repeaterBookUserAgent)) ?? d.repeaterBookUserAgent
        searchRadiusMiles = (try? c.decode(Double.self, forKey: .searchRadiusMiles)) ?? d.searchRadiusMiles
        notificationsEnabled = (try? c.decode(Bool.self, forKey: .notificationsEnabled)) ?? d.notificationsEnabled
        enabledAlertKinds = (try? c.decode([AlertKind].self, forKey: .enabledAlertKinds)) ?? d.enabledAlertKinds
        minimumNotifySeverity = (try? c.decode(AlertSeverity.self, forKey: .minimumNotifySeverity)) ?? d.minimumNotifySeverity
        monitorCurrentLocation = (try? c.decode(Bool.self, forKey: .monitorCurrentLocation)) ?? d.monitorCurrentLocation
        autoReconnect = (try? c.decode(Bool.self, forKey: .autoReconnect)) ?? d.autoReconnect
        rigHost = (try? c.decode(String.self, forKey: .rigHost)) ?? d.rigHost
        rigPort = (try? c.decode(Int.self, forKey: .rigPort)) ?? d.rigPort
        maxTransmitSeconds = (try? c.decode(Int.self, forKey: .maxTransmitSeconds)) ?? d.maxTransmitSeconds
        dashboardSections = (try? c.decode([DashboardSection].self, forKey: .dashboardSections)) ?? d.dashboardSections
    }

    /// User-Agent sent to public APIs. NWS asks for an app identifier plus contact info.
    var userAgent: String {
        let contact = contactEmail.trimmingCharacters(in: .whitespaces)
        return contact.isEmpty
            ? "PublicSafetyRadio/1.0 (iOS; personal use)"
            : "PublicSafetyRadio/1.0 (iOS; \(contact))"
    }

    var hasValidCallsign: Bool {
        let c = callsign.trimmingCharacters(in: .whitespaces).uppercased()
        // Loose ITU-style check: letters+digits, contains at least one digit, 3–8 chars.
        guard (3...8).contains(c.count), c.contains(where: \.isNumber), c.contains(where: \.isLetter) else { return false }
        return c.allSatisfy { $0.isLetter || $0.isNumber }
    }
}

@MainActor
@Observable
final class SettingsStore {
    private static let key = "psr.settings.v1"

    var value: AppSettings {
        didSet {
            guard value != oldValue else { return }
            if let data = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            value = decoded
        } else {
            value = AppSettings()
        }
    }

    /// RepeaterBook per-user token lives in the Keychain, never in UserDefaults.
    var repeaterBookToken: String {
        get { KeychainStore.get(KeychainStore.Keys.repeaterBookToken) ?? "" }
        set { KeychainStore.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), for: KeychainStore.Keys.repeaterBookToken) }
    }
}

// MARK: - Library (feeds, favorites, lists, locations, recents)

@MainActor
@Observable
final class LibraryStore {
    var feeds: [AudioFeed] { didSet { JSONStore.save(feeds, to: "feeds") } }
    var externalLinks: [ExternalFeedLink] { didSet { JSONStore.save(externalLinks, to: "externalLinks") } }
    var favoriteFeedIDs: Set<UUID> { didSet { JSONStore.save(Array(favoriteFeedIDs), to: "favoriteFeeds") } }
    var favoriteRepeaters: [Repeater] { didSet { JSONStore.save(favoriteRepeaters, to: "favoriteRepeaters") } }
    var channelLists: [ChannelList] { didSet { JSONStore.save(channelLists, to: "channelLists") } }
    var savedLocations: [SavedLocation] { didSet { JSONStore.save(savedLocations, to: "savedLocations") } }
    var recents: [RecentPlay] { didSet { JSONStore.save(recents, to: "recents") } }
    /// nil = follow the device's current location.
    var activeLocationID: UUID? { didSet { JSONStore.save(activeLocationID.map { [$0] } ?? [], to: "activeLocation") } }

    init() {
        feeds = JSONStore.load([AudioFeed].self, from: "feeds") ?? []
        externalLinks = JSONStore.load([ExternalFeedLink].self, from: "externalLinks") ?? []
        favoriteFeedIDs = Set(JSONStore.load([UUID].self, from: "favoriteFeeds") ?? [])
        favoriteRepeaters = JSONStore.load([Repeater].self, from: "favoriteRepeaters") ?? []
        channelLists = JSONStore.load([ChannelList].self, from: "channelLists") ?? []
        savedLocations = JSONStore.load([SavedLocation].self, from: "savedLocations") ?? []
        recents = JSONStore.load([RecentPlay].self, from: "recents") ?? []
        activeLocationID = JSONStore.load([UUID].self, from: "activeLocation")?.first
    }

    // Feeds
    func feed(id: UUID) -> AudioFeed? { feeds.first { $0.id == id } }

    func upsert(_ feed: AudioFeed) {
        if let i = feeds.firstIndex(where: { $0.id == feed.id }) { feeds[i] = feed } else { feeds.append(feed) }
    }

    func delete(feed: AudioFeed) {
        feeds.removeAll { $0.id == feed.id }
        favoriteFeedIDs.remove(feed.id)
        recents.removeAll { $0.feedID == feed.id }
        for i in channelLists.indices { channelLists[i].feedIDs.removeAll { $0 == feed.id } }
    }

    func isFavorite(_ feed: AudioFeed) -> Bool { favoriteFeedIDs.contains(feed.id) }

    func toggleFavorite(_ feed: AudioFeed) {
        if favoriteFeedIDs.contains(feed.id) { favoriteFeedIDs.remove(feed.id) } else { favoriteFeedIDs.insert(feed.id) }
    }

    var favoriteFeeds: [AudioFeed] { feeds.filter { favoriteFeedIDs.contains($0.id) } }

    func recordPlay(_ feed: AudioFeed) {
        recents.removeAll { $0.feedID == feed.id }
        recents.insert(RecentPlay(feedID: feed.id, playedAt: Date()), at: 0)
        if recents.count > 25 { recents = Array(recents.prefix(25)) }
    }

    var recentFeeds: [(AudioFeed, Date)] {
        recents.compactMap { r in feed(id: r.feedID).map { ($0, r.playedAt) } }
    }

    // Repeaters
    func isFavorite(_ r: Repeater) -> Bool { favoriteRepeaters.contains { $0.id == r.id } }

    func toggleFavorite(_ r: Repeater) {
        if let i = favoriteRepeaters.firstIndex(where: { $0.id == r.id }) {
            favoriteRepeaters.remove(at: i)
        } else {
            favoriteRepeaters.append(r)
        }
    }

    // Locations
    var activeSavedLocation: SavedLocation? {
        guard let id = activeLocationID else { return nil }
        return savedLocations.first { $0.id == id }
    }
}
