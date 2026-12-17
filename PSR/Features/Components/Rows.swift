import SwiftUI
import MapKit

// MARK: - Feed row with live availability probe

struct FeedRow: View {
    @Environment(AppModel.self) private var model
    let feed: AudioFeed
    var distance: Double? = nil
    var queue: [AudioFeed]? = nil

    @State private var probe: StreamResolver.ProbeResult? = nil

    private var isCurrent: Bool { model.player.current?.id == feed.id }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(PSRTheme.panelRaised)
                Image(systemName: feed.category.systemImage)
                    .foregroundStyle(PSRTheme.signal)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(feed.name).font(.subheadline.weight(.semibold)).foregroundStyle(PSRTheme.textPrimary).lineLimit(1)
                Text([feed.agency, feed.locationLine].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(PSRTheme.textSecondary).lineLimit(1)
                HStack(spacing: 6) {
                    statusPill
                    if let distance { Text(Fmt.distance(distance)).font(.caption2).foregroundStyle(PSRTheme.textSecondary) }
                }
            }
            Spacer(minLength: 4)
            Button {
                model.library.toggleFavorite(feed)
            } label: {
                Image(systemName: model.library.isFavorite(feed) ? "star.fill" : "star")
                    .foregroundStyle(model.library.isFavorite(feed) ? PSRTheme.warn : PSRTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.library.isFavorite(feed) ? "Remove favorite" : "Add favorite")

            Button {
                if isCurrent { model.player.togglePlayPause() } else { model.play(feed, from: queue) }
            } label: {
                Image(systemName: isCurrent && model.player.state.isActive ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(PSRTheme.signal)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCurrent && model.player.state.isActive ? "Pause" : "Play \(feed.name)")
        }
        .padding(.vertical, 4)
        .task(id: feed.streamURL) {
            probe = nil
            probe = await StreamResolver.probe(feed.streamURL)
        }
    }

    @ViewBuilder private var statusPill: some View {
        if isCurrent {
            StatusPill(text: model.player.state.label,
                       color: model.player.state == .playing ? PSRTheme.ok : PSRTheme.warn,
                       systemImage: "dot.radiowaves.left.and.right")
        } else {
            switch probe {
            case nil: StatusPill(text: "Checking…", color: PSRTheme.textSecondary)
            case .online?: StatusPill(text: "Audio available", color: PSRTheme.ok, systemImage: "checkmark")
            case .offline(let why)?: StatusPill(text: "Offline · \(why)", color: PSRTheme.danger, systemImage: "xmark")
            }
        }
    }
}

// MARK: - Repeater row

struct RepeaterRow: View {
    @Environment(AppModel.self) private var model
    let repeater: Repeater
    var distance: Double?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.mhz(repeater.outputMHz))
                    .font(PSRTheme.mono(17, weight: .bold))
                    .foregroundStyle(PSRTheme.signalBright)
                Text(repeater.band.rawValue)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(PSRTheme.textSecondary)
            }
            .frame(width: 96, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(repeater.callsign.isEmpty ? "Unknown" : repeater.callsign)
                        .font(.subheadline.weight(.bold)).foregroundStyle(PSRTheme.textPrimary)
                    if repeater.operational == false {
                        StatusPill(text: "Off-air", color: PSRTheme.danger)
                    }
                    if !repeater.isOpen {
                        StatusPill(text: repeater.use.capitalized, color: PSRTheme.warn)
                    }
                }
                Text("\(repeater.offsetDisplay) · Tone \(repeater.uplinkTone?.display ?? "none")")
                    .font(.caption).foregroundStyle(PSRTheme.textSecondary).lineLimit(1)
                Text([repeater.locationLine, repeater.modes.joined(separator: "/")].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(PSRTheme.textSecondary.opacity(0.85)).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                if let distance { Text(Fmt.distance(distance)).font(.caption.weight(.semibold)).foregroundStyle(PSRTheme.textSecondary) }
                Image(systemName: model.library.isFavorite(repeater) ? "star.fill" : "chevron.right")
                    .font(.caption)
                    .foregroundStyle(model.library.isFavorite(repeater) ? PSRTheme.warn : PSRTheme.textSecondary)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Alert row

struct AlertRow: View {
    let alert: EmergencyAlert

    static func color(for severity: AlertSeverity) -> Color {
        switch severity {
        case .extreme: return PSRTheme.danger
        case .severe: return Color(red: 1, green: 0.5, blue: 0.2)
        case .moderate: return PSRTheme.warn
        case .minor: return PSRTheme.signal
        case .unknown: return PSRTheme.textSecondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: alert.kind.systemImage)
                .font(.title3)
                .foregroundStyle(Self.color(for: alert.severity))
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(alert.event).font(.subheadline.weight(.bold)).foregroundStyle(PSRTheme.textPrimary)
                    Spacer()
                    StatusPill(text: alert.severity.rawValue, color: Self.color(for: alert.severity))
                }
                Text(alert.areaDesc).font(.caption).foregroundStyle(PSRTheme.textSecondary).lineLimit(2)
                HStack(spacing: 10) {
                    if let sent = alert.sent { Label(Fmt.relativeString(sent), systemImage: "clock").font(.caption2) }
                    if let end = alert.endsAt { Label("until \(Fmt.dateTime.string(from: end))", systemImage: "hourglass").font(.caption2) }
                }
                .foregroundStyle(PSRTheme.textSecondary.opacity(0.85))
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Location picker (select monitoring area)

struct LocationPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [LocationService.Place] = []
    @State private var searching = false
    @State private var error: String? = nil

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        model.library.activeLocationID = nil
                        model.location.requestAccess()
                        dismiss()
                    } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text("Current location")
                                Text(model.location.isAuthorized ? (model.location.placeName ?? "Locating…") : "Location permission needed")
                                    .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                            }
                        } icon: { Image(systemName: "location.fill") }
                    }
                    .listRowBackground(rowBackground(model.library.activeLocationID == nil))
                }

                if !model.library.savedLocations.isEmpty {
                    Section("Saved places") {
                        ForEach(model.library.savedLocations) { loc in
                            Button {
                                model.library.activeLocationID = loc.id
                                dismiss()
                            } label: {
                                Label(loc.name, systemImage: "mappin.circle")
                            }
                            .listRowBackground(rowBackground(model.library.activeLocationID == loc.id))
                        }
                        .onDelete { idx in
                            let removed = idx.map { model.library.savedLocations[$0].id }
                            model.library.savedLocations.remove(atOffsets: idx)
                            if let a = model.library.activeLocationID, removed.contains(a) { model.library.activeLocationID = nil }
                        }
                    }
                }

                Section {
                    HStack {
                        TextField("ZIP code, city, or county", text: $query)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .onSubmit { Task { await search() } }
                        if searching { ProgressView() }
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(PSRTheme.danger) }
                    ForEach(results, id: \.self) { place in
                        Button {
                            let saved = SavedLocation(name: place.name, point: place.point, county: place.county, state: place.state)
                            model.library.savedLocations.append(saved)
                            model.library.activeLocationID = saved.id
                            dismiss()
                        } label: {
                            VStack(alignment: .leading) {
                                Text(place.name)
                                Text([place.county.map { "\($0) County" }, place.state].compactMap { $0 }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                            }
                        }
                    }
                } header: {
                    Text("Add a place to monitor")
                }
            }
            .psrScreen()
            .navigationTitle("Monitoring Area")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func rowBackground(_ selected: Bool) -> some View {
        (selected ? PSRTheme.signal.opacity(0.18) : PSRTheme.panel)
    }

    private func search() async {
        searching = true
        defer { searching = false }
        do {
            results = try await model.location.geocode(query)
            error = results.isEmpty ? "No matching place found." : nil
        } catch {
            self.error = AppError.wrap(error).localizedDescription
        }
    }
}

// MARK: - Small helpers

struct KeyValueRow: View {
    let key: String
    let value: String
    var mono = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).font(.subheadline).foregroundStyle(PSRTheme.textSecondary)
            Spacer(minLength: 12)
            Text(value.isEmpty ? "—" : value)
                .font(mono ? PSRTheme.mono(15) : .subheadline.weight(.semibold))
                .foregroundStyle(PSRTheme.textPrimary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }
}

struct ChipToggle: View {
    let title: String
    var systemImage: String? = nil
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).font(.caption2) }
                Text(title).font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundStyle(isOn ? Color.white : PSRTheme.textSecondary)
            .background(Capsule().fill(isOn ? PSRTheme.signal.opacity(0.85) : PSRTheme.panelRaised))
        }
        .buttonStyle(.plain)
    }
}
