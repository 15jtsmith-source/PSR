import Foundation
import MapKit
import Observation

/// Police stations, fire stations and hospitals from Apple Maps points of interest (free, on-device API).
@MainActor
@Observable
final class FacilityService {
    private(set) var facilities: [Facility] = []
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var center: GeoPoint?

    func load(around point: GeoPoint, radiusMeters: Double) async {
        isLoading = true
        defer { isLoading = false }
        var all: [Facility] = []
        var failures = 0
        for kind in FacilityKind.allCases {
            do {
                all += try await search(kind: kind, around: point, radius: min(radiusMeters, 50_000))
            } catch {
                failures += 1
            }
        }
        facilities = all.sorted { $0.point.distance(to: point) < $1.point.distance(to: point) }
        center = point
        error = failures == FacilityKind.allCases.count ? "Apple Maps points of interest are unavailable right now." : nil
    }

    private func search(kind: FacilityKind, around point: GeoPoint, radius: Double) async throws -> [Facility] {
        let request = MKLocalPointsOfInterestRequest(center: point.coordinate, radius: radius)
        let category: MKPointOfInterestCategory
        switch kind {
        case .police: category = .police
        case .fire: category = .fireStation
        case .hospital: category = .hospital
        }
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [category])
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.map { item in
            let c = item.placemark.coordinate
            return Facility(
                id: "\(kind.rawValue)-\(item.name ?? "")-\(String(format: "%.5f,%.5f", c.latitude, c.longitude))",
                name: item.name ?? kind.title,
                kind: kind,
                point: GeoPoint(c),
                phone: item.phoneNumber,
                url: item.url,
                address: item.placemark.title ?? ""
            )
        }
    }

    func nearest(_ kind: FacilityKind, limit: Int = 3) -> [Facility] {
        Array(facilities.filter { $0.kind == kind }.prefix(limit))
    }
}
