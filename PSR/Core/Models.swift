import Foundation
import CoreLocation

// MARK: - Geography

struct GeoPoint: Codable, Hashable {
    var latitude: Double
    var longitude: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    init(_ c: CLLocationCoordinate2D) {
        latitude = c.latitude
        longitude = c.longitude
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }

    /// Distance in meters.
    func distance(to other: GeoPoint) -> Double {
        location.distance(from: other.location)
    }
}

/// A place the user monitors (current location or a saved place).
struct SavedLocation: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var point: GeoPoint
    var county: String?
    var state: String?
}

// MARK: - Scanner feeds

enum FeedCategory: String, Codable, CaseIterable, Identifiable {
    case police, sheriff, statePolice, fire, ems, multiAgency, emergencyMgmt, weather, aviation, amateur, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .police: return "Police"
        case .sheriff: return "Sheriff"
        case .statePolice: return "State Police"
        case .fire: return "Fire"
        case .ems: return "EMS"
        case .multiAgency: return "Multi-Agency"
        case .emergencyMgmt: return "Emergency Mgmt"
        case .weather: return "Weather Radio"
        case .aviation: return "Aviation"
        case .amateur: return "Amateur"
        case .other: return "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .police: return "shield.lefthalf.filled"
        case .sheriff: return "star.circle"
        case .statePolice: return "car.side"
        case .fire: return "flame"
        case .ems: return "cross.case"
        case .multiAgency: return "antenna.radiowaves.left.and.right"
        case .emergencyMgmt: return "exclamationmark.shield"
        case .weather: return "cloud.bolt.rain"
        case .aviation: return "airplane"
        case .amateur: return "dot.radiowaves.left.and.right"
        case .other: return "radio"
        }
    }
}

/// A live audio stream the user is authorized to play (agency stream, own server, Icecast, HLS...).
struct AudioFeed: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var agency: String
    var category: FeedCategory
    var streamURL: URL
    var city: String = ""
    var county: String = ""
    var state: String = ""
    var point: GeoPoint?
    var notes: String = ""
    var addedAt: Date = Date()

    var locationLine: String {
        [city, county.isEmpty ? "" : "\(county) Co.", state]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    func matches(_ query: String) -> Bool {
        let q = query.lowercased()
        return [name, agency, city, county, state, category.title, notes]
            .contains { $0.lowercased().contains(q) }
    }
}

/// A Broadcastify listing the user saved. PSR does not (and may not) re-stream Broadcastify audio;
/// it opens the feed in Broadcastify's own site/app, which is their licensed "front door".
struct ExternalFeedLink: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var broadcastifyFeedID: String
    var category: FeedCategory

    var url: URL? { URL(string: "https://www.broadcastify.com/listen/feed/\(broadcastifyFeedID)") }
}

// MARK: - Repeaters

enum RepeaterSource: String, Codable, CaseIterable {
    case hearHam = "HearHam"
    case repeaterBook = "RepeaterBook"

    var attribution: String {
        switch self {
        case .hearHam: return "Data: HearHam.com repeater listing"
        case .repeaterBook: return "Data courtesy of RepeaterBook.com"
        }
    }
}

enum ToneSquelch: Codable, Hashable {
    case ctcss(Double)
    case dcs(code: Int, inverted: Bool)

    /// Parses strings like "100.0", "0.00", "D023", "D023N", "D754I", "023".
    static func parse(_ raw: String?) -> ToneSquelch? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !s.isEmpty else { return nil }
        if s == "CSQ" || s == "NONE" || s == "OFF" { return nil }
        if s.hasPrefix("D") || s.hasPrefix("DCS") {
            s = s.replacingOccurrences(of: "DCS", with: "").replacingOccurrences(of: "D", with: "")
            var inverted = false
            if s.hasSuffix("I") || s.hasSuffix("R") { inverted = true; s.removeLast() }
            if s.hasSuffix("N") { s.removeLast() }
            s = s.trimmingCharacters(in: .whitespaces)
            if let code = Int(s), code > 0 { return .dcs(code: code, inverted: inverted) }
            return nil
        }
        if let v = Double(s), v >= 60, v <= 260 { return .ctcss(v) }
        return nil
    }

    var display: String {
        switch self {
        case .ctcss(let hz): return String(format: "%.1f Hz", hz)
        case .dcs(let code, let inv): return String(format: "D%03d%@", code, inv ? "I" : "N")
        }
    }

    var isCTCSS: Bool { if case .ctcss = self { return true } else { return false } }
}

enum OffsetDirection: String, Codable {
    case plus = "+", minus = "−", simplex = "S", split = "Split"
}

enum HamBand: String, CaseIterable, Codable, Identifiable {
    case tenMeters = "10m", sixMeters = "6m", twoMeters = "2m", oneTwentyFive = "1.25m",
         seventyCm = "70cm", thirtyThreeCm = "33cm", twentyThreeCm = "23cm", gmrs = "GMRS", other = "Other"

    var id: String { rawValue }

    static func classify(mhz: Double) -> HamBand {
        switch mhz {
        case 28.0...29.7: return .tenMeters
        case 50.0...54.0: return .sixMeters
        case 144.0...148.0: return .twoMeters
        case 219.0...225.0: return .oneTwentyFive
        case 420.0...450.0: return .seventyCm
        case 462.5...467.75: return .gmrs
        case 902.0...928.0: return .thirtyThreeCm
        case 1240.0...1300.0: return .twentyThreeCm
        default: return .other
        }
    }
}

struct Repeater: Codable, Identifiable, Hashable {
    var id: String
    var source: RepeaterSource
    var callsign: String
    var outputMHz: Double
    var inputMHz: Double
    var uplinkTone: ToneSquelch?
    var downlinkTone: ToneSquelch?
    var modes: [String]
    var city: String
    var county: String
    var state: String
    var landmark: String
    var point: GeoPoint?
    var details: String
    var use: String
    var operational: Bool?
    var linkInfo: String
    var lastUpdated: String?

    var offsetMHz: Double { inputMHz - outputMHz }

    var offsetDirection: OffsetDirection {
        let d = offsetMHz
        if abs(d) < 0.0005 { return .simplex }
        if abs(d) > 25 { return .split }
        return d > 0 ? .plus : .minus
    }

    var offsetDisplay: String {
        switch offsetDirection {
        case .simplex: return "Simplex"
        case .split: return "Split"
        case .plus: return String(format: "+%.3f MHz", abs(offsetMHz))
        case .minus: return String(format: "−%.3f MHz", abs(offsetMHz))
        }
    }

    var band: HamBand { HamBand.classify(mhz: outputMHz) }

    var locationLine: String {
        [city, county.isEmpty ? "" : "\(county) Co.", state].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var isOpen: Bool { use.isEmpty || use.uppercased() == "OPEN" }

    func matches(_ query: String) -> Bool {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        if let f = Double(q) {
            // Frequency search: tolerate entry like "146.94" or "146940"
            let mhz = f > 10_000 ? f / 1000 : f
            if abs(outputMHz - mhz) < 0.0051 || abs(inputMHz - mhz) < 0.0051 { return true }
            if String(format: "%.4f", outputMHz).hasPrefix(q) { return true }
        }
        return [callsign, city, county, state, landmark, details, modes.joined(separator: " ")]
            .contains { $0.lowercased().contains(q) }
    }
}

// MARK: - Alerts

enum AlertSeverity: String, Codable, CaseIterable, Comparable {
    case extreme = "Extreme", severe = "Severe", moderate = "Moderate", minor = "Minor", unknown = "Unknown"

    var rank: Int {
        switch self {
        case .extreme: return 4
        case .severe: return 3
        case .moderate: return 2
        case .minor: return 1
        case .unknown: return 0
        }
    }

    static func < (lhs: AlertSeverity, rhs: AlertSeverity) -> Bool { lhs.rank < rhs.rank }
}

/// Alert families the user can filter on.
enum AlertKind: String, Codable, CaseIterable, Identifiable {
    case tornado, severeThunderstorm, flashFlood, flood, winter, tropical, fire, heat,
         evacuation, civilEmergency, lawEnforcement, childAbduction, hazmat, marine, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tornado: return "Tornado"
        case .severeThunderstorm: return "Severe Thunderstorm"
        case .flashFlood: return "Flash Flood"
        case .flood: return "Flood"
        case .winter: return "Winter Weather"
        case .tropical: return "Hurricane / Tropical"
        case .fire: return "Fire Weather"
        case .heat: return "Heat"
        case .evacuation: return "Evacuation / Shelter"
        case .civilEmergency: return "Civil Emergency"
        case .lawEnforcement: return "Law Enforcement"
        case .childAbduction: return "Child Abduction"
        case .hazmat: return "Hazardous Materials"
        case .marine: return "Marine"
        case .other: return "Other Advisories"
        }
    }

    var systemImage: String {
        switch self {
        case .tornado: return "tornado"
        case .severeThunderstorm: return "cloud.bolt.rain.fill"
        case .flashFlood, .flood: return "water.waves"
        case .winter: return "snowflake"
        case .tropical: return "hurricane"
        case .fire: return "flame.fill"
        case .heat: return "thermometer.sun.fill"
        case .evacuation: return "figure.walk.departure"
        case .civilEmergency: return "exclamationmark.triangle.fill"
        case .lawEnforcement: return "shield.lefthalf.filled"
        case .childAbduction: return "person.fill.questionmark"
        case .hazmat: return "aqi.high"
        case .marine: return "ferry"
        case .other: return "info.circle"
        }
    }

    /// Classify an NWS/CAP event name.
    static func classify(event: String) -> AlertKind {
        let e = event.lowercased()
        if e.contains("tornado") { return .tornado }
        if e.contains("severe thunderstorm") { return .severeThunderstorm }
        if e.contains("flash flood") { return .flashFlood }
        if e.contains("flood") || e.contains("hydrologic") { return .flood }
        if e.contains("winter") || e.contains("blizzard") || e.contains("ice storm") || e.contains("snow")
            || e.contains("freeze") || e.contains("frost") || e.contains("wind chill") || e.contains("cold") { return .winter }
        if e.contains("hurricane") || e.contains("tropical") || e.contains("storm surge") || e.contains("typhoon") { return .tropical }
        if e.contains("evacuation") || e.contains("shelter in place") { return .evacuation }
        if e.contains("law enforcement") { return .lawEnforcement }
        if e.contains("child abduction") || e.contains("blue alert") { return .childAbduction }
        if e.contains("hazardous materials") || e.contains("radiological") || e.contains("nuclear") { return .hazmat }
        if e.contains("civil") || e.contains("local area emergency") || e.contains("911") || e.contains("earthquake")
            || e.contains("tsunami") || e.contains("avalanche") || e.contains("volcano") { return .civilEmergency }
        if e.contains("fire") || e.contains("red flag") { return .fire }
        if e.contains("heat") { return .heat }
        if e.contains("marine") || e.contains("gale") || e.contains("small craft") || e.contains("rip current") { return .marine }
        return .other
    }
}

struct EmergencyAlert: Codable, Identifiable, Hashable {
    var id: String
    var event: String
    var headline: String
    var description: String
    var instruction: String
    var areaDesc: String
    var severity: AlertSeverity
    var urgency: String
    var certainty: String
    var messageType: String
    var status: String
    var senderName: String
    var response: String
    var sent: Date?
    var effective: Date?
    var onset: Date?
    var expires: Date?
    var ends: Date?
    var sameCodes: [String]
    var ugcCodes: [String]
    var affectedZones: [URL]
    /// Outer rings of polygons (from the alert itself or resolved zone geometry).
    var polygons: [[GeoPoint]]

    var kind: AlertKind { AlertKind.classify(event: event) }
    var isWarning: Bool { event.lowercased().contains("warning") || event.lowercased().contains("emergency") }

    var endsAt: Date? { ends ?? expires }

    var isExpired: Bool {
        guard let end = endsAt else { return false }
        return end < Date()
    }
}

// MARK: - Facilities

enum FacilityKind: String, CaseIterable, Identifiable, Codable {
    case police, fire, hospital

    var id: String { rawValue }
    var title: String {
        switch self {
        case .police: return "Police"
        case .fire: return "Fire"
        case .hospital: return "Hospital / EMS"
        }
    }
    var systemImage: String {
        switch self {
        case .police: return "shield.lefthalf.filled"
        case .fire: return "flame.fill"
        case .hospital: return "cross.case.fill"
        }
    }
}

struct Facility: Identifiable, Hashable {
    var id: String
    var name: String
    var kind: FacilityKind
    var point: GeoPoint
    var phone: String?
    var url: URL?
    var address: String
}

// MARK: - Personalization

struct ChannelList: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var feedIDs: [UUID] = []
    var repeaterIDs: [String] = []
}

struct RecentPlay: Codable, Hashable {
    var feedID: UUID
    var playedAt: Date
}

enum DashboardSection: String, Codable, CaseIterable, Identifiable {
    case alerts, nowPlaying, favoriteFeeds, nearbyFeeds, recent, repeaters, radio, facilities

    var id: String { rawValue }
    var title: String {
        switch self {
        case .alerts: return "Active Alerts"
        case .nowPlaying: return "Now Playing"
        case .favoriteFeeds: return "Favorite Channels"
        case .nearbyFeeds: return "Scanner Feeds Near You"
        case .recent: return "Recently Played"
        case .repeaters: return "Nearby Repeaters"
        case .radio: return "Radio Connection"
        case .facilities: return "Nearby Public Safety"
        }
    }
}
