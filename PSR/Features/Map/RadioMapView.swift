import SwiftUI
import MapKit
import CoreLocation

struct RadioMapView: View {
    @Environment(AppModel.self) private var model

    enum Layer: String, CaseIterable, Identifiable {
        case police, fire, ems, feeds, repeaters, alerts
        var id: String { rawValue }
        var title: String {
            switch self {
            case .police: return "Police"
            case .fire: return "Fire"
            case .ems: return "Hospitals/EMS"
            case .feeds: return "Feeds"
            case .repeaters: return "Repeaters"
            case .alerts: return "Warnings"
            }
        }
        var icon: String {
            switch self {
            case .police: return "shield.lefthalf.filled"
            case .fire: return "flame.fill"
            case .ems: return "cross.case.fill"
            case .feeds: return "waveform"
            case .repeaters: return "antenna.radiowaves.left.and.right"
            case .alerts: return "exclamationmark.triangle.fill"
            }
        }
    }

    enum Selection: Equatable {
        case facility(Facility), feed(AudioFeed), repeater(Repeater), alert(EmergencyAlert)
    }

    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var layers: Set<Layer> = Set(Layer.allCases)
    @State private var radiusMiles: Double = 15
    @State private var center: GeoPoint? = nil
    @State private var visibleCenter: GeoPoint? = nil
    @State private var areaState: String? = nil
    @State private var query = ""
    @State private var selection: Selection? = nil
    @State private var showStateWide = true
    @State private var openRepeater: Repeater? = nil
    @State private var openAlert: EmergencyAlert? = nil
    @State private var loading = false
    @State private var searchError: String? = nil

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                map
                    .ignoresSafeArea(edges: .top)
                VStack(spacing: 8) {
                    searchBar
                    layerChips
                    if let c = visibleCenter, let current = center, c.distance(to: current) > radiusMiles * 1609.344 * 0.5 {
                        Button { Task { await load(around: c, state: nil) } } label: {
                            Label("Search this area", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Capsule().fill(PSRTheme.signal))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .padding(.top, 6)
                VStack {
                    Spacer()
                    if let selection { selectionCard(selection).padding(.horizontal).padding(.bottom, 8) }
                    radiusControl.padding(.horizontal).padding(.bottom, 8)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $openRepeater) { RepeaterDetailView(repeater: $0) }
            .sheet(item: $openAlert) { AlertDetailView(alert: $0) }
            .task {
                if center == nil, let p = model.monitoredPoint {
                    camera = .region(region(p))
                    await load(around: p, state: model.monitoredState)
                }
            }
        }
    }

    private func region(_ p: GeoPoint) -> MKCoordinateRegion {
        let meters = radiusMiles * 1609.344 * 2.2
        return MKCoordinateRegion(center: p.coordinate, latitudinalMeters: meters, longitudinalMeters: meters)
    }

    // MARK: Map content

    private var map: some View {
        Map(position: $camera) {
            UserAnnotation()
            if let c = center {
                MapCircle(center: c.coordinate, radius: radiusMiles * 1609.344)
                    .foregroundStyle(PSRTheme.signal.opacity(0.05))
                    .stroke(PSRTheme.signal.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            }
            if layers.contains(.alerts) {
                ForEach(alertsForMap) { alert in
                    ForEach(Array(alert.polygons.enumerated()), id: \.offset) { item in
                        MapPolygon(coordinates: item.element.map(\.coordinate))
                            .foregroundStyle(AlertRow.color(for: alert.severity).opacity(0.22))
                            .stroke(AlertRow.color(for: alert.severity), lineWidth: 1.5)
                    }
                }
                ForEach(alertsForMap) { alert in
                    if let anchor = Self.centroid(alert.polygons.first ?? []) {
                        Annotation(alert.event, coordinate: anchor.coordinate) {
                            pin(icon: alert.kind.systemImage, color: AlertRow.color(for: alert.severity)) { selection = .alert(alert) }
                        }
                        .annotationTitles(.hidden)
                    }
                }
            }
            ForEach(visibleFacilities) { f in
                Annotation(f.name, coordinate: f.point.coordinate) {
                    pin(icon: f.kind.systemImage, color: color(for: f.kind)) { selection = .facility(f) }
                }
                .annotationTitles(.hidden)
            }
            if layers.contains(.feeds) {
                ForEach(model.library.feeds.filter { $0.point != nil }) { feed in
                    Annotation(feed.name, coordinate: feed.point!.coordinate) {
                        pin(icon: "waveform", color: PSRTheme.ok) { selection = .feed(feed) }
                    }
                }
            }
            if layers.contains(.repeaters) {
                ForEach(model.repeaters.results.compactMap { $0.repeater.point == nil ? nil : $0.repeater }) { r in
                    Annotation(r.callsign, coordinate: r.point!.coordinate) {
                        Button { selection = .repeater(r) } label: {
                            Text(String(format: "%.3f", r.outputMHz))
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(PSRTheme.signal))
                                .foregroundStyle(.white)
                        }
                    }
                    .annotationTitles(.hidden)
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { ctx in
            visibleCenter = GeoPoint(ctx.region.center)
        }
    }

    static func centroid(_ ring: [GeoPoint]) -> GeoPoint? {
        guard !ring.isEmpty else { return nil }
        let lat = ring.map(\.latitude).reduce(0, +) / Double(ring.count)
        let lon = ring.map(\.longitude).reduce(0, +) / Double(ring.count)
        return GeoPoint(latitude: lat, longitude: lon)
    }

    private var alertsForMap: [EmergencyAlert] {
        var seen = Set<String>()
        let combined = model.alerts.alerts + (showStateWide ? model.alerts.regionAlerts : [])
        return combined.filter { !$0.polygons.isEmpty && seen.insert($0.id).inserted }
    }

    private var visibleFacilities: [Facility] {
        model.facilities.facilities.filter {
            switch $0.kind {
            case .police: return layers.contains(.police)
            case .fire: return layers.contains(.fire)
            case .hospital: return layers.contains(.ems)
            }
        }
    }

    private func color(for kind: FacilityKind) -> Color {
        switch kind {
        case .police: return Color(red: 0.3, green: 0.55, blue: 1)
        case .fire: return Color(red: 1, green: 0.4, blue: 0.25)
        case .hospital: return Color(red: 0.95, green: 0.3, blue: 0.5)
        }
    }

    private func pin(icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(color))
                .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1.5))
                .shadow(radius: 2)
        }
    }

    // MARK: Overlays

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(PSRTheme.textSecondary)
            TextField("Search ZIP, city, county or address", text: $query)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await searchPlace() } }
            if loading { ProgressView().controlSize(.small) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
        .overlay(alignment: .bottomLeading) {
            if let searchError {
                Text(searchError).font(.caption2).foregroundStyle(PSRTheme.danger).offset(y: 16)
            }
        }
        .padding(.horizontal)
    }

    private var layerChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Layer.allCases) { layer in
                    ChipToggle(title: layer.title, systemImage: layer.icon, isOn: layers.contains(layer)) {
                        if layers.contains(layer) { layers.remove(layer) } else { layers.insert(layer) }
                    }
                }
                if layers.contains(.alerts) {
                    ChipToggle(title: "State-wide", systemImage: "square.dashed", isOn: showStateWide) { showStateWide.toggle() }
                }
            }
            .padding(.horizontal)
        }
    }

    private var radiusControl: some View {
        HStack {
            Image(systemName: "circle.dashed").foregroundStyle(PSRTheme.signal)
            Text("\(Int(radiusMiles)) mi").font(.caption.monospacedDigit().weight(.bold)).frame(width: 44)
            Slider(value: $radiusMiles, in: 5...50, step: 5, onEditingChanged: { editing in
                if !editing, let c = center { Task { await load(around: c, state: areaState) } }
            })
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
    }

    @ViewBuilder private func selectionCard(_ sel: Selection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                Button { selection = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(PSRTheme.textSecondary) }
            }
            switch sel {
            case .facility(let f):
                Label(f.name, systemImage: f.kind.systemImage).font(.headline).foregroundStyle(.white)
                if !f.address.isEmpty { Text(f.address).font(.caption).foregroundStyle(PSRTheme.textSecondary) }
                let linked = model.library.feeds.filter { feed in
                    feed.point.map { $0.distance(to: f.point) < 40_000 } ?? false
                }
                if !linked.isEmpty {
                    Text("Your feeds in this area").font(.caption.weight(.bold)).foregroundStyle(PSRTheme.textSecondary)
                    ForEach(linked.prefix(3)) { feed in FeedRow(feed: feed, queue: linked) }
                } else {
                    Text("No scanner streams in your library near this department.")
                        .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                }
                HStack {
                    if let phone = f.phone, let url = URL(string: "tel:\(phone.filter { "+0123456789".contains($0) })") {
                        Link(destination: url) { Label("Call", systemImage: "phone.fill") }.buttonStyle(.bordered)
                    }
                    if let web = f.url { Link(destination: web) { Label("Website", systemImage: "safari") }.buttonStyle(.bordered) }
                    Button {
                        let item = MKMapItem(placemark: MKPlacemark(coordinate: f.point.coordinate))
                        item.name = f.name
                        item.openInMaps()
                    } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") }
                    .buttonStyle(.bordered)
                }
                Text("Non-emergency info only. In an emergency, call 911.").font(.caption2).foregroundStyle(PSRTheme.textSecondary)
            case .feed(let feed):
                FeedRow(feed: feed, queue: model.library.feeds)
            case .repeater(let r):
                RepeaterRow(repeater: r, distance: center.flatMap { c in r.point.map { c.distance(to: $0) } })
                Button("Repeater details") { openRepeater = r }.buttonStyle(.borderedProminent)
            case .alert(let a):
                AlertRow(alert: a)
                Button("Alert details") { openAlert = a }.buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(PSRTheme.panel.opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(PSRTheme.stroke))
    }

    // MARK: Loading

    private func searchPlace() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        loading = true
        defer { loading = false }
        do {
            guard let place = try await model.location.geocode(q).first else {
                searchError = "Not found"
                return
            }
            searchError = nil
            withAnimation { camera = .region(region(place.point)) }
            await load(around: place.point, state: place.state)
        } catch {
            searchError = AppError.wrap(error).localizedDescription
        }
    }

    private func load(around p: GeoPoint, state: String?) async {
        loading = true
        defer { loading = false }
        center = p
        selection = nil
        var st = state
        if st == nil {
            st = try? await CLGeocoder().reverseGeocodeLocation(p.location).first?.administrativeArea
        }
        areaState = st
        let regionState = st
        let radiusMeters = radiusMiles * 1609.344
        let miles = radiusMiles
        async let fac: Void = model.facilities.load(around: p, radiusMeters: radiusMeters)
        async let rep: Void = model.repeaters.loadNearby(p, title: "Map area", radiusMiles: miles)
        if let regionState, regionState.count == 2 {
            await model.alerts.loadRegion(stateCode: regionState)
        }
        _ = await (fac, rep)
    }
}
