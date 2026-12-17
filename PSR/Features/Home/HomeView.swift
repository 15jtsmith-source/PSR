import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var showLocationPicker = false
    @State private var selectedAlert: EmergencyAlert? = nil
    @State private var selectedRepeater: Repeater? = nil

    /// Coarse key so local data reloads when the monitored area moves ~1 km, not on every GPS tick.
    private var locationKey: String {
        guard let p = model.monitoredPoint else { return "none" }
        return String(format: "%.2f,%.2f", p.latitude, p.longitude)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    brandHeader
                    ForEach(model.settings.value.dashboardSections) { section in
                        sectionView(section)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .refreshable { await model.refreshLocalData() }
            .psrScreen()
            .toolbar(.hidden, for: .navigationBar)
            .task(id: locationKey) { await model.refreshLocalData() }
            .sheet(isPresented: $showLocationPicker) { LocationPickerView() }
            .sheet(item: $selectedAlert) { AlertDetailView(alert: $0) }
            .navigationDestination(item: $selectedRepeater) { RepeaterDetailView(repeater: $0) }
        }
    }

    // MARK: Header

    private var brandHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(PSRTheme.signal)
                        Text("PSR").font(.system(size: 28, weight: .black, design: .rounded)).foregroundStyle(.white)
                    }
                    Text("PUBLIC SAFETY RADIO").font(.system(size: 12, weight: .heavy)).tracking(2.2).foregroundStyle(PSRTheme.textSecondary)
                    Text("YOUR WORLD. YOUR SIGNALS.").font(.system(size: 10, weight: .bold)).tracking(1.6).foregroundStyle(PSRTheme.signal)
                }
                Spacer()
                Button { model.showSearch = true } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(PSRTheme.panelRaised))
                }
                .accessibilityLabel("Search")
            }
            Button { showLocationPicker = true } label: {
                HStack {
                    Image(systemName: model.library.activeLocationID == nil ? "location.fill" : "mappin.circle.fill")
                        .foregroundStyle(PSRTheme.signal)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("MONITORING").font(.system(size: 9, weight: .heavy)).tracking(1.4).foregroundStyle(PSRTheme.textSecondary)
                        Text(model.monitoredName).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    }
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(PSRTheme.textSecondary)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(PSRTheme.panel))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(PSRTheme.stroke))
            }
            .buttonStyle(.plain)
            if !model.location.isAuthorized && model.library.activeLocationID == nil {
                PanelCard {
                    Label("Location is off", systemImage: "location.slash").font(.headline).foregroundStyle(.white)
                    Text("Allow location access for nearby alerts, repeaters and departments, or choose a ZIP / city to monitor.")
                        .font(.subheadline).foregroundStyle(PSRTheme.textSecondary)
                    HStack {
                        Button("Allow Location") { model.location.requestAccess() }.buttonStyle(.borderedProminent)
                        Button("Choose Area") { showLocationPicker = true }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(.top, 8)
    }

    // MARK: Sections

    @ViewBuilder private func sectionView(_ section: DashboardSection) -> some View {
        switch section {
        case .alerts: alertsCard
        case .nowPlaying: nowPlayingCard
        case .favoriteFeeds: favoritesCard
        case .nearbyFeeds: nearbyFeedsCard
        case .recent: recentCard
        case .repeaters: repeatersCard
        case .radio: radioCard
        case .facilities: facilitiesCard
        }
    }

    private var alertsCard: some View {
        PanelCard {
            SectionHeader(title: "Active Alerts", systemImage: "exclamationmark.triangle", actionTitle: "All") {
                model.selectedTab = .alerts
            }
            if let error = model.alerts.error, model.alerts.alerts.isEmpty {
                Label(error, systemImage: "wifi.exclamationmark").font(.caption).foregroundStyle(PSRTheme.danger)
            } else if model.alerts.alerts.isEmpty {
                HStack {
                    Image(systemName: "checkmark.shield.fill").foregroundStyle(PSRTheme.ok)
                    VStack(alignment: .leading) {
                        Text(model.monitoredPoint == nil ? "Set a location to monitor alerts" : "No active alerts")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        if let updated = model.alerts.lastUpdated {
                            Text("National Weather Service · checked \(Fmt.relativeString(updated))")
                                .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                        }
                    }
                }
            } else {
                ForEach(model.alerts.alerts.prefix(3)) { alert in
                    Button { selectedAlert = alert } label: { AlertRow(alert: alert) }.buttonStyle(.plain)
                }
                if model.alerts.alerts.count > 3 {
                    Text("+\(model.alerts.alerts.count - 3) more").font(.caption).foregroundStyle(PSRTheme.signal)
                }
            }
        }
    }

    @ViewBuilder private var nowPlayingCard: some View {
        if let feed = model.player.current {
            PanelCard {
                SectionHeader(title: "Now Playing", systemImage: "waveform")
                Button { model.showFullPlayer = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(feed.name).font(.headline).foregroundStyle(.white)
                            Text(model.player.state.label).font(.caption).foregroundStyle(PSRTheme.textSecondary)
                        }
                        Spacer()
                        AudioActivityView(active: model.player.state == .playing).frame(width: 90, height: 28)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var favoritesCard: some View {
        PanelCard {
            SectionHeader(title: "Favorite Channels", systemImage: "star", actionTitle: "Manage") { model.selectedTab = .favorites }
            let favs = model.library.favoriteFeeds
            if favs.isEmpty {
                Text("Star scanner feeds to pin them here.").font(.subheadline).foregroundStyle(PSRTheme.textSecondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(favs) { feed in
                            Button { model.play(feed, from: favs) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Image(systemName: feed.category.systemImage).foregroundStyle(PSRTheme.signal)
                                    Text(feed.name).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                                    Text(feed.category.title).font(.caption2).foregroundStyle(PSRTheme.textSecondary)
                                }
                                .frame(width: 120, height: 86, alignment: .topLeading)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 12).fill(model.player.current?.id == feed.id ? PSRTheme.signal.opacity(0.25) : PSRTheme.panelRaised))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var nearbyFeedsCard: some View {
        PanelCard {
            SectionHeader(title: "Scanner Feeds Near You", systemImage: "antenna.radiowaves.left.and.right", actionTitle: "Scanner") {
                model.selectedTab = .scanner
            }
            let nearby = nearbyFeeds()
            if nearby.isEmpty {
                Text("No scanner streams in your library yet. Add a stream URL you're authorized to play (agency, Icecast, your own trunk-recorder/rdio-scanner server). Broadcastify's catalog is licensed and can't be embedded; PSR can open feeds in Broadcastify instead.")
                    .font(.footnote).foregroundStyle(PSRTheme.textSecondary)
                Button("Add a feed") { model.selectedTab = .scanner }.buttonStyle(.bordered)
            } else {
                ForEach(nearby.prefix(4), id: \.0.id) { item in
                    FeedRow(feed: item.0, distance: item.1, queue: nearby.map(\.0))
                }
            }
        }
    }

    private func nearbyFeeds() -> [(AudioFeed, Double?)] {
        let center = model.monitoredPoint
        return model.library.feeds
            .map { f in (f, center.flatMap { c in f.point.map { c.distance(to: $0) } }) }
            .sorted { ($0.1 ?? .greatestFiniteMagnitude) < ($1.1 ?? .greatestFiniteMagnitude) }
    }

    @ViewBuilder private var recentCard: some View {
        let recents = model.library.recentFeeds
        if !recents.isEmpty {
            PanelCard {
                SectionHeader(title: "Recently Played", systemImage: "clock.arrow.circlepath")
                ForEach(recents.prefix(3), id: \.0.id) { item in
                    FeedRow(feed: item.0, queue: recents.map(\.0))
                }
            }
        }
    }

    private var repeatersCard: some View {
        PanelCard {
            SectionHeader(title: "Nearby Repeaters", systemImage: "dot.radiowaves.left.and.right", actionTitle: "Ham Radio") {
                model.selectedTab = .ham
            }
            if model.repeaters.isLoading && model.repeaters.results.isEmpty {
                HStack { ProgressView(); Text("Loading repeater directory…").font(.caption).foregroundStyle(PSRTheme.textSecondary) }
            } else if model.repeaters.results.isEmpty {
                Text(model.repeaters.error ?? (model.monitoredPoint == nil ? "Set a location to find repeaters." : "No repeaters found within \(Int(model.settings.value.searchRadiusMiles)) mi."))
                    .font(.footnote).foregroundStyle(PSRTheme.textSecondary)
            } else {
                ForEach(model.repeaters.results.prefix(4), id: \.repeater.id) { item in
                    Button { selectedRepeater = item.repeater } label: {
                        RepeaterRow(repeater: item.repeater, distance: item.distance)
                    }
                    .buttonStyle(.plain)
                }
                Text(RepeaterSource.hearHam.attribution).font(.caption2).foregroundStyle(PSRTheme.textSecondary.opacity(0.7))
            }
        }
    }

    private var radioCard: some View {
        PanelCard {
            SectionHeader(title: "Radio Connection", systemImage: "cable.connector", actionTitle: "Open") { model.selectedTab = .ham }
            HStack {
                Circle().fill(model.radio.isConnected ? PSRTheme.ok : PSRTheme.textSecondary).frame(width: 9, height: 9)
                Text(model.radio.isConnected ? (model.radio.modelName.isEmpty ? "Connected" : model.radio.modelName) : "No radio connected")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                if model.radio.isConnected {
                    if model.radio.isTransmitting { StatusPill(text: "TX", color: PSRTheme.transmit) }
                    else if model.radio.isReceiving == true { StatusPill(text: "RX", color: PSRTheme.ok) }
                    SignalBars(level: model.radio.signal)
                }
            }
            if let hz = model.radio.frequencyHz, model.radio.isConnected {
                Text(Fmt.hzToMHz(hz) + " MHz").font(PSRTheme.mono(22, weight: .bold)).foregroundStyle(PSRTheme.signalBright)
            }
        }
    }

    private var facilitiesCard: some View {
        PanelCard {
            SectionHeader(title: "Nearby Public Safety", systemImage: "building.columns", actionTitle: "Map") { model.selectedTab = .map }
            if model.facilities.facilities.isEmpty {
                Text(model.facilities.isLoading ? "Searching Apple Maps…" : (model.facilities.error ?? "No departments found nearby yet."))
                    .font(.footnote).foregroundStyle(PSRTheme.textSecondary)
            } else {
                HStack(spacing: 10) {
                    ForEach(FacilityKind.allCases) { kind in
                        let count = model.facilities.facilities.filter { $0.kind == kind }.count
                        VStack(spacing: 4) {
                            Image(systemName: kind.systemImage).foregroundStyle(PSRTheme.signal)
                            Text("\(count)").font(.title3.weight(.bold)).foregroundStyle(.white)
                            Text(kind.title).font(.caption2).foregroundStyle(PSRTheme.textSecondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(PSRTheme.panelRaised))
                    }
                }
                ForEach(FacilityKind.allCases) { kind in
                    if let nearest = model.facilities.nearest(kind, limit: 1).first, let c = model.monitoredPoint {
                        HStack {
                            Image(systemName: kind.systemImage).foregroundStyle(PSRTheme.textSecondary).frame(width: 20)
                            Text(nearest.name).font(.caption).foregroundStyle(.white).lineLimit(1)
                            Spacer()
                            Text(Fmt.distance(c.distance(to: nearest.point))).font(.caption).foregroundStyle(PSRTheme.textSecondary)
                        }
                    }
                }
            }
        }
    }
}
