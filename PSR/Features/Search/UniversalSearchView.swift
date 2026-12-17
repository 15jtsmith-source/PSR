import SwiftUI
import MapKit

/// One search box across feeds, repeaters, frequencies, callsigns, departments, places and alerts.
struct UniversalSearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var places: [LocationService.Place] = []
    @State private var departments: [Facility] = []
    @State private var repeaterHits: [Repeater] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>? = nil

    private var feedHits: [AudioFeed] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return model.library.feeds.filter { $0.matches(q) }
    }

    private var alertHits: [EmergencyAlert] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return (model.alerts.alerts + model.alerts.regionAlerts).filter {
            $0.event.lowercased().contains(q) || $0.areaDesc.lowercased().contains(q) || $0.headline.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section {
                        Text("Search scanner feeds, departments, repeaters, frequencies (146.94), callsigns (W1AW), cities, counties, ZIP codes and active alerts.")
                            .font(.subheadline).foregroundStyle(PSRTheme.textSecondary)
                    }
                    .listRowBackground(PSRTheme.panel)
                }
                if searching {
                    HStack { ProgressView(); Text("Searching…").foregroundStyle(PSRTheme.textSecondary) }.listRowBackground(PSRTheme.panel)
                }
                if !feedHits.isEmpty {
                    Section("Scanner feeds") {
                        ForEach(feedHits) { FeedRow(feed: $0, queue: feedHits).listRowBackground(PSRTheme.panel) }
                    }
                }
                if !alertHits.isEmpty {
                    Section("Active alerts") {
                        ForEach(alertHits) { a in
                            NavigationLink { AlertDetailView(alert: a) } label: { AlertRow(alert: a) }
                                .listRowBackground(PSRTheme.panel)
                        }
                    }
                }
                if !repeaterHits.isEmpty {
                    Section("Repeaters") {
                        ForEach(repeaterHits.prefix(25)) { r in
                            NavigationLink { RepeaterDetailView(repeater: r) } label: {
                                RepeaterRow(repeater: r, distance: model.monitoredPoint.flatMap { c in r.point.map { c.distance(to: $0) } })
                            }
                            .listRowBackground(PSRTheme.panel)
                        }
                    }
                }
                if !departments.isEmpty {
                    Section("Departments") {
                        ForEach(departments) { f in
                            Button {
                                let item = MKMapItem(placemark: MKPlacemark(coordinate: f.point.coordinate))
                                item.name = f.name
                                item.openInMaps()
                            } label: {
                                HStack {
                                    Image(systemName: f.kind.systemImage).foregroundStyle(PSRTheme.signal).frame(width: 24)
                                    VStack(alignment: .leading) {
                                        Text(f.name).foregroundStyle(.white)
                                        Text(f.address).font(.caption).foregroundStyle(PSRTheme.textSecondary).lineLimit(1)
                                    }
                                }
                            }
                            .listRowBackground(PSRTheme.panel)
                        }
                    }
                }
                if !places.isEmpty {
                    Section("Places: set as monitoring area") {
                        ForEach(places, id: \.self) { p in
                            Button {
                                let saved = SavedLocation(name: p.name, point: p.point, county: p.county, state: p.state)
                                model.library.savedLocations.append(saved)
                                model.library.activeLocationID = saved.id
                                dismiss()
                            } label: {
                                Label(p.name + (p.county.map { " · \($0) County" } ?? ""), systemImage: "mappin.and.ellipse")
                            }
                            .listRowBackground(PSRTheme.panel)
                        }
                    }
                }
                if !query.isEmpty && !searching && feedHits.isEmpty && alertHits.isEmpty && repeaterHits.isEmpty && departments.isEmpty && places.isEmpty {
                    Text("No results for “\(query)”.").foregroundStyle(PSRTheme.textSecondary).listRowBackground(PSRTheme.panel)
                }
            }
            .listStyle(.insetGrouped)
            .psrScreen()
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Feeds, repeaters, frequency, callsign, place…")
            .onChange(of: query) { _, _ in scheduleSearch() }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            places = []; departments = []; repeaterHits = []
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(450))   // debounce typing
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            async let r = searchRepeaters(q)
            async let d = searchDepartments(q)
            async let p = searchPlaces(q)
            let (rr, dd, pp) = await (r, d, p)
            guard !Task.isCancelled else { return }
            repeaterHits = rr
            departments = dd
            places = pp
        }
    }

    private func searchRepeaters(_ q: String) async -> [Repeater] {
        let dir = model.repeaters.directory
        let kind = RepeaterService.QueryKind.classify(q)
        switch kind {
        case .frequency(let mhz): return await dir.search(String(format: "%.4f", mhz), limit: 50)
        case .callsign(let c): return await dir.search(c, limit: 50)
        case .zip: return []
        case .place(let t), .text(let t): return await dir.search(t, limit: 50)
        }
    }

    private func searchDepartments(_ q: String) async -> [Facility] {
        guard let center = model.monitoredPoint else { return [] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = q
        request.region = MKCoordinateRegion(center: center.coordinate, latitudinalMeters: 120_000, longitudinalMeters: 120_000)
        request.resultTypes = .pointOfInterest
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.police, .fireStation, .hospital])
        guard let response = try? await MKLocalSearch(request: request).start() else { return [] }
        return response.mapItems.prefix(15).map { item in
            let kind: FacilityKind = item.pointOfInterestCategory == .police ? .police
                : (item.pointOfInterestCategory == .fireStation ? .fire : .hospital)
            let c = item.placemark.coordinate
            return Facility(id: "\(item.name ?? "")-\(c.latitude),\(c.longitude)", name: item.name ?? kind.title, kind: kind,
                            point: GeoPoint(c), phone: item.phoneNumber, url: item.url, address: item.placemark.title ?? "")
        }
    }

    private func searchPlaces(_ q: String) async -> [LocationService.Place] {
        // Only geocode inputs that look like places (avoid geocoding frequencies/callsigns).
        switch RepeaterService.QueryKind.classify(q) {
        case .zip, .place: return (try? await model.location.geocode(q)) ?? []
        default: return []
        }
    }
}
