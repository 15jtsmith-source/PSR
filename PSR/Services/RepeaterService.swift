import Foundation
import Observation

// MARK: - Lenient JSON value (providers mix strings and numbers)

enum JSONValue: Decodable, Hashable {
    case string(String), number(Double), bool(Bool), null, array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { self = .null }
    }

    var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
        case .bool(let b): return b ? "Yes" : "No"
        default: return nil
        }
    }

    var double: Double? {
        switch self {
        case .number(let d): return d
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }
}

extension Dictionary where Key == String, Value == JSONValue {
    func str(_ key: String) -> String { self[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    func num(_ key: String) -> Double? { self[key]?.double }
    func yes(_ key: String) -> Bool { str(key).lowercased() == "yes" || str(key) == "1" }
}

// MARK: - HearHam (free, no key)

/// HearHam.com publishes its repeater listing as free JSON for use in applications.
/// The full list (~20k repeaters, a few MB) is downloaded once, cached on-device, and refreshed weekly.
actor HearHamDirectory {
    static let endpoint = URL(string: "https://hearham.com/api/repeaters/v1")!
    private static let cacheName = "hearham_repeaters"
    private static let maxAge: TimeInterval = 7 * 24 * 3600

    private var repeaters: [Repeater] = []
    private(set) var lastSync: Date?

    var count: Int { repeaters.count }

    func ensureLoaded(userAgent: String, forceRefresh: Bool = false) async throws {
        if repeaters.isEmpty, !forceRefresh, let cached = loadCache() {
            repeaters = cached
            lastSync = JSONStore.modificationDate(of: Self.cacheName)
        }
        let stale = lastSync.map { Date().timeIntervalSince($0) > Self.maxAge } ?? true
        guard forceRefresh || repeaters.isEmpty || stale else { return }
        do {
            let data = try await HTTPClient.shared.data(Self.endpoint, headers: ["User-Agent": userAgent])
            let parsed = try Self.parse(data)
            guard !parsed.isEmpty else { throw AppError.unavailable("HearHam returned an empty repeater list.") }
            repeaters = parsed
            lastSync = Date()
            try? data.write(to: JSONStore.url(for: Self.cacheName), options: .atomic)
        } catch {
            // Keep serving the cached copy when the refresh fails.
            if repeaters.isEmpty { throw error }
        }
    }

    private func loadCache() -> [Repeater]? {
        guard let data = try? Data(contentsOf: JSONStore.url(for: Self.cacheName)) else { return nil }
        return try? Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [Repeater] {
        let records: [[String: JSONValue]]
        do {
            records = try JSONDecoder().decode([[String: JSONValue]].self, from: data)
        } catch {
            throw AppError.decoding("HearHam list could not be read.")
        }
        return records.compactMap(Self.repeater(from:))
    }

    static func repeater(from r: [String: JSONValue]) -> Repeater? {
        guard let hz = r.num("frequency"), hz > 1_000_000 else { return nil }
        let offsetHz = r.num("offset") ?? 0
        let cityField = r.str("city")
        let parts = cityField.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let city = parts.first ?? ""
        let state = parts.count > 1 ? (parts[1].components(separatedBy: " ").first ?? "") : ""
        var point: GeoPoint?
        if let lat = r.num("latitude"), let lon = r.num("longitude"), lat != 0 || lon != 0 {
            point = GeoPoint(latitude: lat, longitude: lon)
        }
        let group = r.str("group")
        let node = r.str("internet_node")
        let link = [group, node.isEmpty || node == "0" ? "" : "node \(node)"].filter { !$0.isEmpty }.joined(separator: " ")
        let restriction = r.str("restriction")
        let operational = r.num("operational").map { $0 != 0 }
        return Repeater(
            id: "hh-\(r.str("id"))",
            source: .hearHam,
            callsign: r.str("callsign").uppercased(),
            outputMHz: hz / 1_000_000,
            inputMHz: (hz + offsetHz) / 1_000_000,
            uplinkTone: ToneSquelch.parse(r.str("encode")),
            downlinkTone: ToneSquelch.parse(r.str("decode")),
            modes: [r.str("mode")].filter { !$0.isEmpty },
            city: city,
            county: "",
            state: state,
            landmark: "",
            point: point,
            details: r.str("description"),
            use: restriction.isEmpty ? "OPEN" : restriction,
            operational: operational,
            linkInfo: link,
            lastUpdated: nil
        )
    }

    func near(_ point: GeoPoint, radiusMeters: Double, bands: Set<HamBand>, limit: Int) -> [(Repeater, Double)] {
        var out: [(Repeater, Double)] = []
        for r in repeaters {
            guard let p = r.point else { continue }
            // Cheap bounding pre-filter (~1 degree lat ≈ 111 km) before exact distance.
            if abs(p.latitude - point.latitude) * 111_000 > radiusMeters { continue }
            if !bands.isEmpty && !bands.contains(r.band) { continue }
            let d = p.distance(to: point)
            if d <= radiusMeters { out.append((r, d)) }
        }
        out.sort { $0.1 < $1.1 }
        return Array(out.prefix(limit))
    }

    func search(_ query: String, limit: Int) -> [Repeater] {
        Array(repeaters.lazy.filter { $0.matches(query) }.prefix(limit))
    }
}

// MARK: - RepeaterBook (approved per-user token required)

/// RepeaterBook Export API. Since March 2026 access requires an approved app token (sent in
/// `X-RB-App-Token`) and the exact User-Agent registered with RepeaterBook. Personal use only.
struct RepeaterBookClient {
    var token: String
    var userAgent: String
    static let base = URL(string: "https://www.repeaterbook.com/api/export.php")!

    struct Query {
        var callsign: String?
        var city: String?
        var stateFIPS: String?
        var county: String?
        var frequency: String?
    }

    func search(_ q: Query) async throws -> [Repeater] {
        guard !token.isEmpty else {
            throw AppError.notConfigured("RepeaterBook needs your approved API token (Settings → Data Sources).")
        }
        guard !userAgent.isEmpty else {
            throw AppError.notConfigured("RepeaterBook needs the User-Agent string you registered with them (Settings → Data Sources).")
        }
        var comps = URLComponents(url: Self.base, resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = []
        if let v = q.callsign, !v.isEmpty { items.append(.init(name: "callsign", value: v)) }
        if let v = q.city, !v.isEmpty { items.append(.init(name: "city", value: v)) }
        if let v = q.stateFIPS, !v.isEmpty { items.append(.init(name: "state_id", value: v)) }
        if let v = q.county, !v.isEmpty { items.append(.init(name: "county", value: v)) }
        if let v = q.frequency, !v.isEmpty { items.append(.init(name: "frequency", value: v)) }
        guard !items.isEmpty else { return [] }
        comps.queryItems = items
        // No redirects are followed with credentials attached (RepeaterBook requirement).
        let data = try await HTTPClient.noRedirect.data(comps.url!, headers: [
            "X-RB-App-Token": token,
            "User-Agent": userAgent,
            "Accept": "application/json",
        ])
        let root = try JSONDecoder().decode([String: JSONValue].self, from: data)
        if case .array(let results)? = root["results"] {
            return results.compactMap { v -> Repeater? in
                guard case .object(let o) = v else { return nil }
                return Self.repeater(from: o)
            }
        }
        if root["count"]?.double == 0 { return [] }
        let code = root.str("code").isEmpty ? root.str("error") : root.str("code")
        let message = root.str("message")
        throw AppError.unauthorized("RepeaterBook: \(message.isEmpty ? code : message)")
    }

    static func repeater(from r: [String: JSONValue]) -> Repeater? {
        guard let out = r.num("Frequency"), out > 1 else { return nil }
        let input = r.num("Input Freq") ?? out
        var modes: [String] = []
        let flags: [(String, String)] = [("FM Analog", "FM"), ("DMR", "DMR"), ("D-Star", "D-STAR"),
                                         ("System Fusion", "Fusion"), ("APCO P-25", "P25"), ("NXDN", "NXDN"),
                                         ("M17", "M17"), ("Tetra", "TETRA")]
        for (key, name) in flags where r.yes(key) { modes.append(name) }
        if modes.isEmpty { modes = ["FM"] }
        var links: [String] = []
        for (key, name) in [("AllStar Node", "AllStar"), ("EchoLink Node", "EchoLink"), ("IRLP Node", "IRLP"), ("Wires Node", "WIRES-X")] {
            let v = r.str(key)
            if !v.isEmpty && v != "0" { links.append("\(name) \(v)") }
        }
        var point: GeoPoint?
        if let lat = r.num("Lat"), let lon = r.num("Long") { point = GeoPoint(latitude: lat, longitude: lon) }
        let status = r.str("Operational Status")
        return Repeater(
            id: "rb-\(r.str("State ID"))-\(r.str("Rptr ID"))",
            source: .repeaterBook,
            callsign: r.str("Callsign").uppercased(),
            outputMHz: out,
            inputMHz: input,
            uplinkTone: ToneSquelch.parse(r.str("PL")),
            downlinkTone: ToneSquelch.parse(r.str("TSQ")),
            modes: modes,
            city: r.str("Nearest City"),
            county: r.str("County"),
            state: r.str("State"),
            landmark: r.str("Landmark"),
            point: point,
            details: r.str("Notes"),
            use: r.str("Use"),
            operational: status.isEmpty ? nil : status.lowercased() == "on-air",
            linkInfo: links.joined(separator: " · "),
            lastUpdated: r.str("Last Update").isEmpty ? nil : r.str("Last Update")
        )
    }

    /// US state postal code → FIPS code used by RepeaterBook's `state_id`.
    static let stateFIPS: [String: String] = [
        "AL": "01", "AK": "02", "AZ": "04", "AR": "05", "CA": "06", "CO": "08", "CT": "09", "DE": "10", "DC": "11",
        "FL": "12", "GA": "13", "HI": "15", "ID": "16", "IL": "17", "IN": "18", "IA": "19", "KS": "20", "KY": "21",
        "LA": "22", "ME": "23", "MD": "24", "MA": "25", "MI": "26", "MN": "27", "MS": "28", "MO": "29", "MT": "30",
        "NE": "31", "NV": "32", "NH": "33", "NJ": "34", "NM": "35", "NY": "36", "NC": "37", "ND": "38", "OH": "39",
        "OK": "40", "OR": "41", "PA": "42", "RI": "44", "SC": "45", "SD": "46", "TN": "47", "TX": "48", "UT": "49",
        "VT": "50", "VA": "51", "WA": "53", "WV": "54", "WI": "55", "WY": "56", "PR": "72",
    ]
}

// MARK: - Repeater service

@MainActor
@Observable
final class RepeaterService {
    enum QueryKind: Equatable {
        case frequency(Double), zip(String), callsign(String), place(String), text(String)

        static func classify(_ raw: String) -> QueryKind {
            let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.count == 5, q.allSatisfy(\.isNumber) { return .zip(q) }
            if let f = Double(q) {
                let mhz = f > 10_000 ? f / 1000 : f
                if (25...1300).contains(mhz) { return .frequency(mhz) }
            }
            let upper = q.uppercased()
            if upper.range(of: #"^[A-Z0-9]{1,3}[0-9][A-Z]{1,4}$"#, options: .regularExpression) != nil,
               upper.contains(where: \.isLetter) { return .callsign(upper) }
            if q.count >= 3 { return .place(q) }
            return .text(q)
        }
    }

    private(set) var results: [(repeater: Repeater, distance: Double?)] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var directoryCount = 0
    private(set) var lastSync: Date?
    private(set) var resultsCenter: GeoPoint?
    private(set) var resultsTitle = "Nearby repeaters"
    var bandFilter: Set<HamBand> = []

    let directory = HearHamDirectory()
    @ObservationIgnored private var settingsProvider: () -> AppSettings = { AppSettings() }
    @ObservationIgnored private var tokenProvider: () -> String = { "" }
    @ObservationIgnored private var geocoder: ((String) async throws -> [LocationService.Place])?

    func configure(settings: @escaping () -> AppSettings, token: @escaping () -> String,
                   geocode: @escaping (String) async throws -> [LocationService.Place]) {
        settingsProvider = settings
        tokenProvider = token
        geocoder = geocode
    }

    func syncDirectory(force: Bool = false) async {
        do {
            try await directory.ensureLoaded(userAgent: settingsProvider().userAgent, forceRefresh: force)
            error = nil
        } catch {
            self.error = "Repeater directory unavailable: \(AppError.wrap(error).localizedDescription)"
        }
        directoryCount = await directory.count
        lastSync = await directory.lastSync
    }

    func loadNearby(_ point: GeoPoint, title: String = "Nearby repeaters", radiusMiles: Double? = nil) async {
        isLoading = true
        defer { isLoading = false }
        await syncDirectory()
        let radius = (radiusMiles ?? settingsProvider().searchRadiusMiles) * 1609.344
        let found = await directory.near(point, radiusMeters: radius, bands: bandFilter, limit: 300)
        results = dedupe(found.map { (repeater: $0.0, distance: Optional($0.1)) })
        resultsCenter = point
        resultsTitle = title
    }

    func search(_ text: String, near: GeoPoint?) async {
        let kind = QueryKind.classify(text)
        isLoading = true
        defer { isLoading = false }
        await syncDirectory()
        switch kind {
        case .zip(let z):
            await searchPlace(z, label: "ZIP \(z)")
        case .place(let p):
            // Try callsign/text matches first; if none, treat as a city/county and search around it.
            let textHits = await directory.search(p, limit: 50)
            if textHits.count >= 3 {
                results = textHits.map { r in (repeater: r, distance: Self.distance(from: near, to: r)) }
                resultsTitle = "Matches for “\(p)”"
            } else {
                await searchPlace(p, label: p)
            }
        case .callsign(let c):
            var hits = await directory.search(c, limit: 100).map { r in (repeater: r, distance: Self.distance(from: near, to: r)) }
            hits += await repeaterBookSearch(.init(callsign: c))
            results = dedupe(hits)
            resultsTitle = "Callsign \(c)"
        case .frequency(let mhz):
            var hits = await directory.search(String(format: "%.4f", mhz), limit: 2000)
                .map { r in (repeater: r, distance: Self.distance(from: near, to: r)) }
            hits += await repeaterBookSearch(.init(frequency: String(format: "%.4f", mhz)))
            hits.sort { ($0.distance ?? .greatestFiniteMagnitude) < ($1.distance ?? .greatestFiniteMagnitude) }
            results = dedupe(Array(hits.prefix(300)))
            resultsTitle = String(format: "%.4f MHz", mhz)
        case .text(let t):
            results = await directory.search(t, limit: 100).map { ($0, nil) }
            resultsTitle = "Matches for “\(t)”"
        }
    }

    private func searchPlace(_ query: String, label: String) async {
        guard let geocoder else { return }
        do {
            guard let place = try await geocoder(query).first else {
                error = "Couldn't find “\(query)”."
                results = []
                return
            }
            await loadNearby(place.point, title: "Near \(place.name.isEmpty ? label : place.name)")
            if settingsProvider().useRepeaterBook, let st = place.state, let fips = RepeaterBookClient.stateFIPS[st.uppercased()],
               let county = place.county {
                let more = await repeaterBookSearch(.init(stateFIPS: fips, county: county), from: place.point)
                results = dedupe(results + more)
            }
        } catch {
            self.error = AppError.wrap(error).localizedDescription
        }
    }

    private func repeaterBookSearch(_ q: RepeaterBookClient.Query, from point: GeoPoint? = nil) async -> [(repeater: Repeater, distance: Double?)] {
        let s = settingsProvider()
        guard s.useRepeaterBook else { return [] }
        do {
            let list = try await RepeaterBookClient(token: tokenProvider(), userAgent: s.repeaterBookUserAgent).search(q)
            return list.map { r in (r, point.flatMap { p in r.point.map { p.distance(to: $0) } }) }
        } catch {
            self.error = AppError.wrap(error).localizedDescription
            return []
        }
    }

    nonisolated static func distance(from point: GeoPoint?, to r: Repeater) -> Double? {
        guard let point, let p = r.point else { return nil }
        return point.distance(to: p)
    }

    private func dedupe(_ list: [(repeater: Repeater, distance: Double?)]) -> [(repeater: Repeater, distance: Double?)] {
        var seen = Set<String>()
        var out: [(repeater: Repeater, distance: Double?)] = []
        for item in list {
            let key = "\(item.repeater.callsign)-\(String(format: "%.4f", item.repeater.outputMHz))"
            if seen.insert(key).inserted { out.append(item) }
        }
        return out
    }

    func applyBandFilter() async {
        if let c = resultsCenter { await loadNearby(c, title: resultsTitle) }
    }
}
