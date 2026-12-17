import SwiftUI
import MapKit

struct AlertsView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: EmergencyAlert? = nil
    @State private var showLocationPicker = false
    @State private var kindFilter: AlertKind? = nil
    @State private var scope: Scope = .local

    enum Scope: String, CaseIterable { case local = "My Area", state = "State-wide" }

    private var source: [EmergencyAlert] {
        scope == .local ? model.alerts.alerts : model.alerts.regionAlerts
    }

    private var visible: [EmergencyAlert] {
        source.filter { kindFilter == nil || $0.kind == kindFilter }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showLocationPicker = true } label: {
                        HStack {
                            Image(systemName: "location.viewfinder").foregroundStyle(PSRTheme.signal)
                            VStack(alignment: .leading) {
                                Text("Monitoring area").font(.caption).foregroundStyle(PSRTheme.textSecondary)
                                Text(model.monitoredName).foregroundStyle(.white)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(PSRTheme.textSecondary)
                        }
                    }
                    .listRowBackground(PSRTheme.panel)
                    Picker("Scope", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ChipToggle(title: "All", isOn: kindFilter == nil) { kindFilter = nil }
                            ForEach(AlertKind.allCases.filter { k in source.contains { $0.kind == k } }) { k in
                                ChipToggle(title: k.title, systemImage: k.systemImage, isOn: kindFilter == k) {
                                    kindFilter = kindFilter == k ? nil : k
                                }
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    if model.alerts.isLoading && source.isEmpty {
                        HStack { ProgressView(); Text("Checking National Weather Service…").foregroundStyle(PSRTheme.textSecondary) }
                            .listRowBackground(PSRTheme.panel)
                    } else if let error = model.alerts.error, source.isEmpty {
                        Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(PSRTheme.danger)
                            .listRowBackground(PSRTheme.panel)
                    } else if visible.isEmpty {
                        EmptyStateView(systemImage: "checkmark.shield",
                                       title: "No active alerts",
                                       message: model.monitoredPoint == nil
                                        ? "Choose a monitoring area to receive alerts."
                                        : "No active NWS alerts\(scope == .local ? " for this location" : " state-wide") right now.")
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(visible) { alert in
                            Button { selected = alert } label: { AlertRow(alert: alert) }
                                .listRowBackground(PSRTheme.panel)
                        }
                    }
                } header: {
                    HStack {
                        Text("\(visible.count) active")
                        Spacer()
                        if let updated = model.alerts.lastUpdated { Text("Updated \(Fmt.relativeString(updated))") }
                    }
                } footer: {
                    Text("Source: National Weather Service (api.weather.gov), including civil emergency messages NWS relays (evacuation, shelter-in-place, law enforcement, child abduction, 911 outages). Local alerts are checked every 2 minutes while PSR is open and periodically in the background as iOS allows. Your iPhone's built-in Emergency Alerts remain the fastest official channel; keep them enabled.")
                }

                if !model.alerts.notificationsAuthorized {
                    Section {
                        Button {
                            Task { await model.alerts.requestNotificationPermission() }
                        } label: {
                            Label("Enable alert notifications", systemImage: "bell.badge")
                        }
                        .listRowBackground(PSRTheme.panel)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .psrScreen()
            .navigationTitle("Alerts")
            .refreshable { await reload() }
            .task(id: scope) { if scope == .state { await loadState() } }
            .sheet(item: $selected) { AlertDetailView(alert: $0) }
            .sheet(isPresented: $showLocationPicker) { LocationPickerView() }
            .onChange(of: model.pendingAlertID) { _, id in openPending(id) }
            .onAppear { openPending(model.pendingAlertID) }
        }
    }

    private func openPending(_ id: String?) {
        guard let id else { return }
        if let a = (model.alerts.alerts + model.alerts.regionAlerts).first(where: { $0.id == id }) {
            selected = a
        }
        model.pendingAlertID = nil
    }

    private func reload() async {
        if let p = model.monitoredPoint { await model.alerts.refresh(for: p) }
        if scope == .state { await loadState() }
    }

    private func loadState() async {
        if let st = model.monitoredState, st.count == 2 { await model.alerts.loadRegion(stateCode: st) }
    }
}

struct AlertDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let alert: EmergencyAlert
    @State private var polygons: [[GeoPoint]] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PanelCard {
                        HStack {
                            Image(systemName: alert.kind.systemImage).font(.title).foregroundStyle(AlertRow.color(for: alert.severity))
                            VStack(alignment: .leading) {
                                Text(alert.event).font(.title3.weight(.bold)).foregroundStyle(.white)
                                Text(alert.senderName).font(.caption).foregroundStyle(PSRTheme.textSecondary)
                            }
                        }
                        Text(alert.headline).font(.subheadline.weight(.semibold)).foregroundStyle(PSRTheme.textPrimary)
                        HStack {
                            StatusPill(text: alert.severity.rawValue, color: AlertRow.color(for: alert.severity))
                            StatusPill(text: alert.urgency, color: PSRTheme.textSecondary)
                            StatusPill(text: alert.certainty, color: PSRTheme.textSecondary)
                            if alert.messageType != "Alert" { StatusPill(text: alert.messageType, color: PSRTheme.warn) }
                        }
                    }

                    if !polygons.isEmpty {
                        Map(initialPosition: .region(Self.region(for: polygons))) {
                            ForEach(Array(polygons.enumerated()), id: \.offset) { item in
                                MapPolygon(coordinates: item.element.map(\.coordinate))
                                    .foregroundStyle(AlertRow.color(for: alert.severity).opacity(0.25))
                                    .stroke(AlertRow.color(for: alert.severity), lineWidth: 2)
                            }
                            if let p = model.monitoredPoint {
                                Marker("Monitored", systemImage: "location.fill", coordinate: p.coordinate).tint(PSRTheme.signal)
                            }
                        }
                        .frame(height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }

                    PanelCard {
                        SectionHeader(title: "Timing", systemImage: "clock")
                        KeyValueRow(key: "Issued", value: alert.sent.map { Fmt.dateTime.string(from: $0) } ?? "—")
                        KeyValueRow(key: "Effective", value: (alert.onset ?? alert.effective).map { Fmt.dateTime.string(from: $0) } ?? "—")
                        KeyValueRow(key: "Ends", value: alert.endsAt.map { Fmt.dateTime.string(from: $0) } ?? "Until further notice")
                    }

                    PanelCard {
                        SectionHeader(title: "Affected Area", systemImage: "map")
                        Text(alert.areaDesc).font(.subheadline).foregroundStyle(PSRTheme.textPrimary)
                    }

                    if !alert.instruction.isEmpty {
                        PanelCard {
                            SectionHeader(title: "What to do", systemImage: "exclamationmark.bubble")
                            Text(alert.instruction).font(.body.weight(.semibold)).foregroundStyle(.white).textSelection(.enabled)
                        }
                    }

                    if !alert.description.isEmpty {
                        PanelCard {
                            SectionHeader(title: "Details", systemImage: "doc.text")
                            Text(alert.description).font(.callout).foregroundStyle(PSRTheme.textPrimary).textSelection(.enabled)
                        }
                    }

                    Text("Official source: \(alert.senderName) via api.weather.gov. Follow instructions from local officials.")
                        .font(.caption2).foregroundStyle(PSRTheme.textSecondary)
                }
                .padding()
            }
            .psrScreen()
            .navigationTitle("Alert")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: "\(alert.event): \(alert.headline)\n\n\(alert.instruction)") { Image(systemName: "square.and.arrow.up") }
                }
            }
            .task { polygons = await model.alerts.polygons(for: alert) }
        }
    }

    static func region(for rings: [[GeoPoint]]) -> MKCoordinateRegion {
        let pts = rings.flatMap { $0 }
        let lats = pts.map(\.latitude), lons = pts.map(\.longitude)
        let minLat = lats.min() ?? 0, maxLat = lats.max() ?? 0, minLon = lons.min() ?? 0, maxLon = lons.max() ?? 0
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(0.05, (maxLat - minLat) * 1.3), longitudeDelta: max(0.05, (maxLon - minLon) * 1.3)))
    }
}
