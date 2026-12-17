import SwiftUI
import MapKit

struct HamRadioView: View {
    @Environment(AppModel.self) private var model
    enum Pane: String, CaseIterable { case repeaters = "Repeaters", radio = "Radio" }
    @State private var pane: Pane = .repeaters
    @State private var query = ""
    @State private var showMap = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $pane) {
                    ForEach(Pane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                switch pane {
                case .repeaters: repeaterList
                case .radio: RadioConnectionView()
                }
            }
            .psrScreen()
            .navigationTitle("Ham Radio")
            .navigationDestination(for: Repeater.self) { RepeaterDetailView(repeater: $0) }
            .toolbar {
                if pane == .repeaters {
                    ToolbarItem(placement: .primaryAction) {
                        Button { showMap.toggle() } label: { Image(systemName: showMap ? "list.bullet" : "map") }
                            .accessibilityLabel(showMap ? "Show list" : "Show map")
                    }
                }
            }
        }
    }

    // MARK: Repeaters

    private var repeaterList: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(PSRTheme.textSecondary)
                TextField("ZIP, city, county, callsign or frequency", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { Task { await runSearch() } }
                if !query.isEmpty {
                    Button { query = ""; Task { if let p = model.monitoredPoint { await model.repeaters.loadNearby(p) } } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(PSRTheme.textSecondary)
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(PSRTheme.panel))
            .padding(.horizontal)

            bandChips.padding(.vertical, 8)

            if showMap {
                repeaterMap
            } else {
                List {
                    Section {
                        if model.repeaters.isLoading {
                            HStack { ProgressView(); Text("Searching…").foregroundStyle(PSRTheme.textSecondary) }
                                .listRowBackground(PSRTheme.panel)
                        }
                        if let error = model.repeaters.error {
                            Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(PSRTheme.warn)
                                .listRowBackground(PSRTheme.panel)
                        }
                        if !model.repeaters.isLoading && model.repeaters.results.isEmpty {
                            EmptyStateView(systemImage: "dot.radiowaves.left.and.right", title: "No repeaters",
                                           message: model.monitoredPoint == nil
                                           ? "Allow location or search a ZIP code, city, county, callsign or frequency."
                                           : "Nothing matched. Try a wider radius in Settings or another band.")
                            .listRowBackground(Color.clear)
                        }
                        ForEach(model.repeaters.results, id: \.repeater.id) { item in
                            NavigationLink(value: item.repeater) {
                                RepeaterRow(repeater: item.repeater, distance: item.distance)
                            }
                            .listRowBackground(PSRTheme.panel)
                        }
                    } header: {
                        HStack {
                            Text(model.repeaters.resultsTitle)
                            Spacer()
                            Text("\(model.repeaters.results.count)")
                        }
                    } footer: {
                        Text("\(RepeaterSource.hearHam.attribution) (\(model.repeaters.directoryCount) listings, synced \(Fmt.relativeString(model.repeaters.lastSync)))." +
                             (model.settings.value.useRepeaterBook ? " \(RepeaterSource.repeaterBook.attribution)." : "") +
                             " Always verify on-air before relying on a listing.")
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .refreshable {
                    await model.repeaters.syncDirectory(force: true)
                    await runSearch()
                }
            }
        }
        .task {
            if model.repeaters.results.isEmpty, let p = model.monitoredPoint { await model.repeaters.loadNearby(p) }
        }
    }

    private var bandChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ChipToggle(title: "All bands", isOn: model.repeaters.bandFilter.isEmpty) {
                    model.repeaters.bandFilter = []
                    Task { await model.repeaters.applyBandFilter() }
                }
                ForEach([HamBand.tenMeters, .sixMeters, .twoMeters, .oneTwentyFive, .seventyCm, .thirtyThreeCm, .twentyThreeCm, .gmrs], id: \.self) { band in
                    ChipToggle(title: band.rawValue, isOn: model.repeaters.bandFilter.contains(band)) {
                        if model.repeaters.bandFilter.contains(band) { model.repeaters.bandFilter.remove(band) }
                        else { model.repeaters.bandFilter.insert(band) }
                        Task { await model.repeaters.applyBandFilter() }
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    private var repeaterMap: some View {
        Map {
            if let c = model.repeaters.resultsCenter {
                Annotation("Search center", coordinate: c.coordinate) {
                    Image(systemName: "scope").foregroundStyle(PSRTheme.signalBright)
                }
            }
            ForEach(model.repeaters.results.filter { $0.repeater.point != nil }, id: \.repeater.id) { item in
                Annotation(item.repeater.callsign, coordinate: item.repeater.point!.coordinate) {
                    NavigationLink(value: item.repeater) {
                        Text(String(format: "%.3f", item.repeater.outputMHz))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(PSRTheme.signal))
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            if let p = model.monitoredPoint { await model.repeaters.loadNearby(p) }
        } else {
            await model.repeaters.search(q, near: model.monitoredPoint)
        }
    }
}

// MARK: - Repeater detail

struct RepeaterDetailView: View {
    @Environment(AppModel.self) private var model
    let repeater: Repeater
    @State private var confirmProgram = false
    @State private var message: String? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                PanelCard {
                    HStack {
                        Text(repeater.callsign).font(.title.weight(.black)).foregroundStyle(.white)
                        Spacer()
                        Button { model.library.toggleFavorite(repeater) } label: {
                            Image(systemName: model.library.isFavorite(repeater) ? "star.fill" : "star")
                                .font(.title2).foregroundStyle(PSRTheme.warn)
                        }
                        .accessibilityLabel("Favorite")
                    }
                    Text(Fmt.mhz(repeater.outputMHz) + " MHz")
                        .font(PSRTheme.mono(34, weight: .bold)).foregroundStyle(PSRTheme.signalBright)
                    HStack {
                        StatusPill(text: repeater.band.rawValue)
                        ForEach(repeater.modes, id: \.self) { StatusPill(text: $0, color: PSRTheme.textSecondary) }
                        if let op = repeater.operational {
                            StatusPill(text: op ? "On-air" : "Off-air", color: op ? PSRTheme.ok : PSRTheme.danger)
                        }
                    }
                }

                PanelCard {
                    SectionHeader(title: "Programming", systemImage: "slider.horizontal.3")
                    KeyValueRow(key: "Output (radio RX)", value: Fmt.mhz(repeater.outputMHz) + " MHz", mono: true)
                    KeyValueRow(key: "Input (radio TX)", value: Fmt.mhz(repeater.inputMHz) + " MHz", mono: true)
                    KeyValueRow(key: "Offset", value: repeater.offsetDisplay, mono: true)
                    KeyValueRow(key: "Uplink tone (encode)", value: repeater.uplinkTone?.display ?? "None", mono: true)
                    KeyValueRow(key: "Downlink tone (decode)", value: repeater.downlinkTone?.display ?? "None", mono: true)
                    KeyValueRow(key: "CTCSS / DCS", value: toneType)
                }

                PanelCard {
                    SectionHeader(title: "Location & Access", systemImage: "mappin.and.ellipse")
                    KeyValueRow(key: "Location", value: repeater.locationLine)
                    if !repeater.landmark.isEmpty { KeyValueRow(key: "Landmark", value: repeater.landmark) }
                    KeyValueRow(key: "Use", value: repeater.use.capitalized)
                    if !repeater.linkInfo.isEmpty { KeyValueRow(key: "Linking", value: repeater.linkInfo) }
                    if let u = repeater.lastUpdated { KeyValueRow(key: "Last updated", value: u) }
                    if let d = model.monitoredPoint.flatMap({ c in repeater.point.map { c.distance(to: $0) } }) {
                        KeyValueRow(key: "Distance", value: Fmt.distance(d))
                    }
                    if let p = repeater.point {
                        Map(initialPosition: .region(MKCoordinateRegion(center: p.coordinate, latitudinalMeters: 40_000, longitudinalMeters: 40_000))) {
                            Marker(repeater.callsign, systemImage: "antenna.radiowaves.left.and.right", coordinate: p.coordinate)
                                .tint(PSRTheme.signal)
                            MapCircle(center: p.coordinate, radius: 24_000)
                                .foregroundStyle(PSRTheme.signal.opacity(0.12))
                                .stroke(PSRTheme.signal.opacity(0.6), lineWidth: 1)
                        }
                        .frame(height: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        Text("Circle shows a nominal ~15 mi radius for orientation only; actual coverage depends on terrain, antenna height and power.")
                            .font(.caption2).foregroundStyle(PSRTheme.textSecondary)
                    }
                }

                if !repeater.details.isEmpty {
                    PanelCard {
                        SectionHeader(title: "Description", systemImage: "text.alignleft")
                        Text(repeater.details).font(.subheadline).foregroundStyle(PSRTheme.textPrimary).textSelection(.enabled)
                    }
                }

                PanelCard {
                    SectionHeader(title: "Connected Radio", systemImage: "cable.connector")
                    switch model.radio.link {
                    case .rigctld where model.radio.isConnected:
                        Button {
                            Task { await model.radio.tune(to: repeater); message = model.radio.operationLog.first }
                        } label: {
                            Label("Tune radio to this repeater", systemImage: "dial.medium").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Text("Sets frequency, FM mode, shift, offset and tone. Never transmits.")
                            .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                    case .bluetooth where model.radio.isConnected:
                        Button { confirmProgram = true } label: {
                            Label("Program into current channel", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        if let r = model.radio.ble.lastWriteResult { Text(r).font(.caption).foregroundStyle(PSRTheme.textSecondary) }
                    default:
                        Button {
                            model.radio.selectedRepeater = repeater
                            message = "Selected. Connect a radio in Ham → Radio to tune it."
                        } label: {
                            Label("Select for radio", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    if let message { Text(message).font(.caption).foregroundStyle(PSRTheme.textSecondary) }
                }

                Text(repeater.source.attribution).font(.caption2).foregroundStyle(PSRTheme.textSecondary)
            }
            .padding()
        }
        .psrScreen()
        .navigationTitle(repeater.callsign)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: shareText) { Image(systemName: "square.and.arrow.up") }
            }
        }
        .confirmationDialog("Overwrite the radio's current memory channel with \(repeater.callsign)?",
                            isPresented: $confirmProgram, titleVisibility: .visible) {
            Button("Program Channel", role: .destructive) {
                message = model.radio.programBluetooth(repeater) ?? "Sent to radio."
            }
        } message: {
            Text("RX \(Fmt.mhz(repeater.outputMHz)), TX \(Fmt.mhz(repeater.inputMHz)), tone \(repeater.uplinkTone?.display ?? "none"). Nothing is transmitted.")
        }
    }

    private var toneType: String {
        switch repeater.uplinkTone {
        case .ctcss?: return "CTCSS"
        case .dcs?: return "DCS"
        case nil: return "Carrier squelch"
        }
    }

    private var shareText: String {
        "\(repeater.callsign) \(Fmt.mhz(repeater.outputMHz)) MHz \(repeater.offsetDisplay), tone \(repeater.uplinkTone?.display ?? "none") — \(repeater.locationLine)"
    }
}
