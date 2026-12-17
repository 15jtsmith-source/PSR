import SwiftUI

struct ScannerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var query = ""
    @State private var category: FeedCategory? = nil
    @State private var showAdd = false
    @State private var editing: AudioFeed? = nil
    @State private var showAddLink = false
    @State private var placeCenter: GeoPoint? = nil
    @State private var placeLabel: String? = nil
    @State private var searchError: String? = nil

    private var center: GeoPoint? { placeCenter ?? model.monitoredPoint }

    private var filtered: [(AudioFeed, Double?)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return model.library.feeds
            .filter { category == nil || $0.category == category }
            .filter { placeCenter != nil || q.isEmpty || $0.matches(q) }
            .map { f -> (AudioFeed, Double?) in (f, center.flatMap { c in f.point.map { c.distance(to: $0) } }) }
            .sorted { a, b in
                let da = a.1 ?? Double.greatestFiniteMagnitude
                let db = b.1 ?? Double.greatestFiniteMagnitude
                return da == db ? a.0.name < b.0.name : da < db
            }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    categoryChips
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                    if let placeLabel {
                        HStack {
                            Label("Sorted by distance from \(placeLabel)", systemImage: "mappin.and.ellipse")
                                .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                            Spacer()
                            Button("Clear") { placeCenter = nil; self.placeLabel = nil; query = "" }.font(.caption)
                        }
                        .listRowBackground(Color.clear)
                    }
                    if let searchError {
                        Text(searchError).font(.caption).foregroundStyle(PSRTheme.danger).listRowBackground(Color.clear)
                    }
                }

                if category == .weather || category == nil {
                    weatherRadioSection
                }

                Section {
                    let items = filtered
                    if items.isEmpty {
                        EmptyStateView(
                            systemImage: "waveform.badge.plus",
                            title: model.library.feeds.isEmpty ? "No scanner streams yet" : "No matching feeds",
                            message: model.library.feeds.isEmpty
                                ? "Add any live stream you're authorized to play: agency-published streams, Icecast/SHOUTcast, HLS (.m3u8), .pls/.m3u playlists, or your own trunk-recorder / rdio-scanner / OpenMHz-style server."
                                : "Try a different search or category.",
                            actionTitle: "Add Feed",
                            action: { showAdd = true })
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(items, id: \.0.id) { item in
                            FeedRow(feed: item.0, distance: item.1, queue: items.map(\.0))
                                .listRowBackground(PSRTheme.panel)
                                .swipeActions {
                                    Button(role: .destructive) { model.library.delete(feed: item.0) } label: { Label("Delete", systemImage: "trash") }
                                    Button { editing = item.0 } label: { Label("Edit", systemImage: "pencil") }.tint(PSRTheme.signal)
                                }
                                .contextMenu {
                                    Button { editing = item.0 } label: { Label("Edit", systemImage: "pencil") }
                                    Button { UIPasteboard.general.string = item.0.streamURL.absoluteString } label: { Label("Copy Stream URL", systemImage: "doc.on.doc") }
                                    Button(role: .destructive) { model.library.delete(feed: item.0) } label: { Label("Delete", systemImage: "trash") }
                                }
                        }
                    }
                } header: {
                    Text("Live audio streams")
                }

                broadcastifySection
            }
            .listStyle(.insetGrouped)
            .psrScreen()
            .navigationTitle("Scanner")
            .searchable(text: $query, prompt: "Feed, agency, city, county, state or ZIP")
            .onSubmit(of: .search) { Task { await locationSearch() } }
            .onChange(of: query) { _, new in if new.isEmpty { placeCenter = nil; placeLabel = nil; searchError = nil } }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showAdd = true } label: { Image(systemName: "plus.circle.fill") }
                        .accessibilityLabel("Add feed")
                }
            }
            .sheet(isPresented: $showAdd) { FeedEditorView(feed: nil) }
            .sheet(item: $editing) { FeedEditorView(feed: $0) }
            .sheet(isPresented: $showAddLink) { BroadcastifyLinkEditor() }
        }
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ChipToggle(title: "All", isOn: category == nil) { category = nil }
                ForEach(FeedCategory.allCases) { c in
                    ChipToggle(title: c.title, systemImage: c.systemImage, isOn: category == c) {
                        category = category == c ? nil : c
                    }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    /// ZIP / city / county / state search: if the text isn't a direct feed match, geocode it and sort by distance.
    private func locationSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let direct = model.library.feeds.filter { $0.matches(q) }
        let isZip = q.count == 5 && q.allSatisfy(\.isNumber)
        guard isZip || direct.isEmpty else { return }
        do {
            if let place = try await model.location.geocode(q).first {
                placeCenter = place.point
                placeLabel = place.name
                searchError = nil
            } else {
                searchError = "No feeds or places match “\(q)”."
            }
        } catch {
            searchError = AppError.wrap(error).localizedDescription
        }
    }

    // MARK: NOAA Weather Radio

    private var weatherRadioSection: some View {
        Section {
            Text("NOAA Weather Radio broadcasts on 7 fixed VHF channels. NWS doesn't publish an official internet audio stream, so PSR can tune a connected receiver instead. To get audio in the app, add a weather-radio stream URL you're authorized to play.")
                .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                .listRowBackground(PSRTheme.panel)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(WeatherRadio.channels, id: \.self) { mhz in
                        Button {
                            Task { await model.radio.tune(to: WeatherRadio.repeater(mhz)) }
                        } label: {
                            Text(String(format: "%.3f", mhz))
                                .font(PSRTheme.mono(13))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Capsule().fill(PSRTheme.panelRaised))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.radio.link != .rigctld || !model.radio.isConnected)
                    }
                }
            }
            .listRowBackground(PSRTheme.panel)
            if model.radio.link != .rigctld || !model.radio.isConnected {
                Text("Connect a radio via rigctld (Ham → Radio) to tune these channels.")
                    .font(.caption2).foregroundStyle(PSRTheme.textSecondary).listRowBackground(PSRTheme.panel)
            }
        } header: {
            Label("Weather Radio", systemImage: "cloud.bolt.rain")
        }
    }

    // MARK: Broadcastify (external, licensed)

    private var broadcastifySection: some View {
        Section {
            Text("Broadcastify's live catalog is licensed ($2,500/month for the developer feed catalog, and Broadcastify isn't licensing new scanner-style apps), so PSR can't stream it in-app. Save feeds here to open them in Broadcastify's own site or app.")
                .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                .listRowBackground(PSRTheme.panel)
            ForEach(model.library.externalLinks) { link in
                Button {
                    if let url = link.url { openURL(url) }
                } label: {
                    HStack {
                        Image(systemName: link.category.systemImage).foregroundStyle(PSRTheme.signal)
                        VStack(alignment: .leading) {
                            Text(link.name).foregroundStyle(.white)
                            Text("Broadcastify feed \(link.broadcastifyFeedID)").font(.caption2).foregroundStyle(PSRTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right.square").foregroundStyle(PSRTheme.textSecondary)
                    }
                }
                .listRowBackground(PSRTheme.panel)
            }
            .onDelete { model.library.externalLinks.remove(atOffsets: $0) }
            Button { showAddLink = true } label: { Label("Save a Broadcastify feed link", systemImage: "link.badge.plus") }
                .listRowBackground(PSRTheme.panel)
            Button {
                if let url = URL(string: "https://www.broadcastify.com/listen/") { openURL(url) }
            } label: { Label("Browse Broadcastify directory", systemImage: "safari") }
                .listRowBackground(PSRTheme.panel)
        } header: {
            Text("Broadcastify (opens externally)")
        }
    }
}

enum WeatherRadio {
    static let channels: [Double] = [162.400, 162.425, 162.450, 162.475, 162.500, 162.525, 162.550]

    /// A receive-only "repeater" description used to tune a radio to a NOAA channel (simplex, no tone).
    static func repeater(_ mhz: Double) -> Repeater {
        Repeater(id: "wx-\(mhz)", source: .hearHam, callsign: "NOAA WX", outputMHz: mhz, inputMHz: mhz,
                 uplinkTone: nil, downlinkTone: nil, modes: ["FM"], city: "", county: "", state: "",
                 landmark: "", point: nil, details: "NOAA Weather Radio (receive only)", use: "OPEN",
                 operational: true, linkInfo: "", lastUpdated: nil)
    }
}

// MARK: - Feed editor

struct FeedEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let feed: AudioFeed?

    @State private var name = ""
    @State private var agency = ""
    @State private var category: FeedCategory = .police
    @State private var urlText = ""
    @State private var city = ""
    @State private var county = ""
    @State private var state = ""
    @State private var notes = ""
    @State private var point: GeoPoint? = nil
    @State private var testing = false
    @State private var testResult: StreamResolver.ProbeResult? = nil
    @State private var locating = false
    @State private var error: String? = nil

    private var parsedURL: URL? {
        let t = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme), u.host != nil else { return nil }
        return u
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Stream") {
                    TextField("https://… stream, .m3u8, .pls or .m3u", text: $urlText)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Button(testing ? "Testing…" : "Test Stream") { Task { await test() } }
                            .disabled(parsedURL == nil || testing)
                        Spacer()
                        switch testResult {
                        case .online(let type)?: Label(type ?? "Online", systemImage: "checkmark.circle.fill").foregroundStyle(PSRTheme.ok).font(.caption)
                        case .offline(let why)?: Label(why, systemImage: "xmark.octagon.fill").foregroundStyle(PSRTheme.danger).font(.caption)
                        case nil: EmptyView()
                        }
                    }
                    Text("Only add streams you're authorized to listen to. PSR never decrypts encrypted traffic or bypasses access controls.")
                        .font(.caption2).foregroundStyle(PSRTheme.textSecondary)
                }
                Section("Details") {
                    TextField("Feed name (e.g. County Fire Dispatch)", text: $name)
                    TextField("Department / agency", text: $agency)
                    Picker("Category", selection: $category) {
                        ForEach(FeedCategory.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
                    }
                }
                Section {
                    TextField("City", text: $city)
                    TextField("County", text: $county)
                    TextField("State (e.g. VA)", text: $state).textInputAutocapitalization(.characters)
                    HStack {
                        Button(locating ? "Locating…" : "Place on map from city/county") { Task { await locate() } }
                            .disabled(locating || (city.isEmpty && county.isEmpty))
                        Spacer()
                        if point != nil { Image(systemName: "mappin.circle.fill").foregroundStyle(PSRTheme.ok) }
                    }
                    if let current = model.location.current {
                        Button("Use my current location") { point = current }
                    }
                } header: {
                    Text("Location")
                } footer: {
                    Text("Location lets PSR sort feeds by distance and show them on the map.")
                }
                Section("Notes") {
                    TextField("Optional notes", text: $notes, axis: .vertical).lineLimit(2...5)
                }
                if let error { Text(error).foregroundStyle(PSRTheme.danger).font(.caption) }
            }
            .psrScreen()
            .navigationTitle(feed == nil ? "Add Feed" : "Edit Feed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(parsedURL == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let f = feed else { return }
        name = f.name; agency = f.agency; category = f.category; urlText = f.streamURL.absoluteString
        city = f.city; county = f.county; state = f.state; notes = f.notes; point = f.point
    }

    private func test() async {
        guard let url = parsedURL else { return }
        testing = true
        testResult = await StreamResolver.probe(url)
        testing = false
    }

    private func locate() async {
        locating = true
        defer { locating = false }
        let q = [city, county.isEmpty ? "" : "\(county) County", state].filter { !$0.isEmpty }.joined(separator: ", ")
        do {
            if let place = try await model.location.geocode(q).first {
                point = place.point
                if county.isEmpty, let c = place.county { county = c }
                if state.isEmpty, let s = place.state { state = s }
                error = nil
            } else {
                error = "Couldn't locate “\(q)”."
            }
        } catch {
            self.error = AppError.wrap(error).localizedDescription
        }
    }

    private func save() {
        guard let url = parsedURL else { return }
        var f = feed ?? AudioFeed(name: "", agency: "", category: .police, streamURL: url)
        f.name = name.trimmingCharacters(in: .whitespaces)
        f.agency = agency.trimmingCharacters(in: .whitespaces)
        f.category = category
        f.streamURL = url
        f.city = city; f.county = county; f.state = state.uppercased(); f.notes = notes; f.point = point
        model.library.upsert(f)
        dismiss()
    }
}

struct BroadcastifyLinkEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var idText = ""
    @State private var category: FeedCategory = .police

    /// Accepts a bare feed ID or a broadcastify.com/listen/feed/<id> URL.
    private var feedID: String? {
        let t = idText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, t.allSatisfy(\.isNumber) { return t }
        if let r = t.range(of: #"feed/(\d+)"#, options: .regularExpression) {
            return String(t[r].dropFirst(5))
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                TextField("Feed ID or broadcastify.com feed URL", text: $idText)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                Picker("Category", selection: $category) {
                    ForEach(FeedCategory.allCases) { Text($0.title).tag($0) }
                }
                Text("PSR stores only the link; audio plays in Broadcastify.").font(.caption).foregroundStyle(PSRTheme.textSecondary)
            }
            .psrScreen()
            .navigationTitle("Broadcastify Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let id = feedID {
                            model.library.externalLinks.append(ExternalFeedLink(name: name.isEmpty ? "Feed \(id)" : name,
                                                                                broadcastifyFeedID: id, category: category))
                        }
                        dismiss()
                    }
                    .disabled(feedID == nil)
                }
            }
        }
    }
}
