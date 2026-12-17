import Foundation
import CoreLocation
import MapKit
import Observation

/// Wraps Core Location for "near me" features and geocodes ZIP / city / county searches on-device.
@MainActor
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var current: GeoPoint?
    private(set) var placeName: String?
    private(set) var county: String?
    private(set) var state: String?
    private(set) var lastError: String?

    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    @ObservationIgnored private var lastGeocodedPoint: GeoPoint?

    override init() {
        super.init()
        authorization = manager.authorizationStatus
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 250
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    func requestAccess() {
        if authorization == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if isAuthorized {
            manager.startUpdatingLocation()
        }
    }

    func refresh() {
        guard isAuthorized else { requestAccess(); return }
        manager.requestLocation()
    }

    // MARK: Delegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if self.isAuthorized { self.manager.startUpdatingLocation() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.current = GeoPoint(loc.coordinate)
            self.lastError = nil
            await self.reverseGeocodeIfNeeded(loc)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.lastError = message }
    }

    private func reverseGeocodeIfNeeded(_ loc: CLLocation) async {
        let point = GeoPoint(loc.coordinate)
        if let last = lastGeocodedPoint, last.distance(to: point) < 2000 { return }
        lastGeocodedPoint = point
        if let mark = try? await geocoder.reverseGeocodeLocation(loc).first {
            placeName = mark.locality ?? mark.subAdministrativeArea
            county = mark.subAdministrativeArea?.replacingOccurrences(of: " County", with: "")
            state = mark.administrativeArea
        }
    }

    // MARK: Forward geocoding

    struct Place: Hashable {
        var name: String
        var point: GeoPoint
        var county: String?
        var state: String?
    }

    /// Geocode a ZIP code, "City, ST", or "Name County, ST" using Apple's on-device/online geocoder.
    func geocode(_ query: String) async throws -> [Place] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let isZip = q.count == 5 && q.allSatisfy(\.isNumber)
        let text = isZip ? "\(q), United States" : q
        do {
            let marks = try await CLGeocoder().geocodeAddressString(text)
            return marks.compactMap { m in
                guard let c = m.location?.coordinate else { return nil }
                let name = [m.postalCode.flatMap { isZip ? $0 : nil }, m.locality ?? m.subAdministrativeArea, m.administrativeArea]
                    .compactMap { $0 }.joined(separator: ", ")
                return Place(name: name.isEmpty ? q : name,
                             point: GeoPoint(c),
                             county: m.subAdministrativeArea?.replacingOccurrences(of: " County", with: ""),
                             state: m.administrativeArea)
            }
        } catch {
            // Fall back to MapKit search (better at county names).
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.resultTypes = .address
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.map { item in
                Place(name: item.name ?? q,
                      point: GeoPoint(item.placemark.coordinate),
                      county: item.placemark.subAdministrativeArea,
                      state: item.placemark.administrativeArea)
            }
        }
    }
}
