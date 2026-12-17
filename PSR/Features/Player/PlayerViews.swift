import SwiftUI
import AVKit
import MediaPlayer

struct MiniPlayerBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let feed = model.player.current {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(PSRTheme.panelRaised)
                    if model.player.state == .playing {
                        LiveDot()
                    } else {
                        Image(systemName: feed.category.systemImage).foregroundStyle(PSRTheme.signal)
                    }
                }
                .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.player.streamTitle ?? feed.name)
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                        .foregroundStyle(PSRTheme.textPrimary)
                    Text(model.player.state.label)
                        .font(.caption)
                        .foregroundStyle(model.player.state == .playing ? PSRTheme.ok : PSRTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Button { model.player.togglePlayPause() } label: {
                    Image(systemName: model.player.state.isActive ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 40, height: 40)
                }
                .accessibilityLabel(model.player.state.isActive ? "Pause" : "Play")
                Button { model.player.next() } label: {
                    Image(systemName: "forward.fill").font(.body).frame(width: 32, height: 40)
                }
                .disabled(model.player.queue.count < 2)
                .accessibilityLabel("Next channel")
            }
            .foregroundStyle(PSRTheme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(PSRTheme.panelRaised)
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
            )
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(PSRTheme.signal.opacity(0.35), lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture { model.showFullPlayer = true }
        }
    }
}

struct PlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var player = model.player
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let feed = model.player.current {
                        header(feed)
                        transport
                        volumeControls(volume: $player.volume)
                        details(feed)
                    } else {
                        EmptyStateView(systemImage: "waveform", title: "Nothing playing",
                                       message: "Choose a feed from Scanner or Favorites.")
                    }
                    quickSwitch
                }
                .padding()
            }
            .psrScreen()
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(role: .destructive) { model.player.stop(); dismiss() } label: { Image(systemName: "stop.fill") }
                        .disabled(model.player.current == nil)
                        .accessibilityLabel("Stop")
                }
            }
        }
    }

    private func header(_ feed: AudioFeed) -> some View {
        PanelCard {
            HStack {
                Image(systemName: feed.category.systemImage).foregroundStyle(PSRTheme.signal)
                Text(feed.category.title.uppercased()).font(.caption.weight(.bold)).tracking(1).foregroundStyle(PSRTheme.textSecondary)
                Spacer()
                statusBadge
            }
            Text(feed.name).font(.title2.weight(.bold)).foregroundStyle(PSRTheme.textPrimary)
            if !feed.agency.isEmpty { Text(feed.agency).font(.headline).foregroundStyle(PSRTheme.textSecondary) }
            if !feed.locationLine.isEmpty {
                Label(feed.locationLine, systemImage: "mappin.and.ellipse").font(.subheadline).foregroundStyle(PSRTheme.textSecondary)
            }
            if let title = model.player.streamTitle {
                Label(title, systemImage: "text.bubble").font(.subheadline.weight(.semibold)).foregroundStyle(PSRTheme.signalBright)
            }
            AudioActivityView(active: model.player.state == .playing)
                .frame(height: 44)
                .padding(.top, 4)
        }
    }

    private var statusBadge: some View {
        let state = model.player.state
        let color: Color = {
            switch state {
            case .playing: return PSRTheme.ok
            case .failed: return PSRTheme.danger
            default: return PSRTheme.warn
            }
        }()
        return HStack(spacing: 6) {
            if state == .playing { LiveDot(color: color) }
            Text(state.label).font(.caption.weight(.bold)).foregroundStyle(color)
        }
    }

    private var transport: some View {
        HStack(spacing: 36) {
            Button { model.player.previous() } label: { Image(systemName: "backward.fill").font(.title2) }
                .disabled(model.player.queue.count < 2)
                .accessibilityLabel("Previous channel")
            Button { model.player.togglePlayPause() } label: {
                Image(systemName: model.player.state.isActive ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 68))
                    .foregroundStyle(PSRTheme.signal)
            }
            .accessibilityLabel(model.player.state.isActive ? "Pause" : "Play")
            Button { model.player.next() } label: { Image(systemName: "forward.fill").font(.title2) }
                .disabled(model.player.queue.count < 2)
                .accessibilityLabel("Next channel")
        }
        .foregroundStyle(PSRTheme.textPrimary)
        .padding(.vertical, 4)
    }

    private func volumeControls(volume: Binding<Float>) -> some View {
        PanelCard {
            SectionHeader(title: "Audio", systemImage: "speaker.wave.2")
            HStack {
                Image(systemName: "speaker.fill").foregroundStyle(PSRTheme.textSecondary)
                Slider(value: volume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(PSRTheme.textSecondary)
            }
            Text("Stream gain. Device volume and output (AirPods, CarPlay, speaker):")
                .font(.caption).foregroundStyle(PSRTheme.textSecondary)
            HStack {
                SystemVolumeSlider().frame(height: 34)
                RoutePicker().frame(width: 34, height: 34)
            }
            if case .failed(let why) = model.player.state {
                Label(why, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(PSRTheme.danger)
                Button("Retry") { model.player.resume() }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func details(_ feed: AudioFeed) -> some View {
        PanelCard {
            SectionHeader(title: "Connection", systemImage: "network")
            KeyValueRow(key: "Status", value: model.player.state.label)
            KeyValueRow(key: "Connected", value: model.player.connectedSince.map { Fmt.relativeString($0) } ?? "—")
            KeyValueRow(key: "Auto-reconnects", value: "\(model.player.reconnectCount)")
            KeyValueRow(key: "Stream", value: feed.streamURL.host ?? feed.streamURL.absoluteString)
            HStack {
                Button {
                    model.library.toggleFavorite(feed)
                } label: {
                    Label(model.library.isFavorite(feed) ? "Favorited" : "Favorite",
                          systemImage: model.library.isFavorite(feed) ? "star.fill" : "star")
                }
                .buttonStyle(.bordered)
                .tint(PSRTheme.warn)
                Spacer()
            }
        }
    }

    @ViewBuilder private var quickSwitch: some View {
        let queue = model.player.queue
        if !queue.isEmpty {
            PanelCard {
                SectionHeader(title: "Quick switch", systemImage: "arrow.left.arrow.right")
                ForEach(queue) { feed in
                    Button { model.play(feed, from: queue) } label: {
                        HStack {
                            Image(systemName: feed.category.systemImage).foregroundStyle(PSRTheme.signal).frame(width: 24)
                            Text(feed.name).foregroundStyle(PSRTheme.textPrimary).lineLimit(1)
                            Spacer()
                            if model.player.current?.id == feed.id {
                                Image(systemName: "speaker.wave.2.fill").foregroundStyle(PSRTheme.ok)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    Divider().overlay(PSRTheme.stroke)
                }
            }
        }
        let recents = model.library.recentFeeds.prefix(6)
        if !recents.isEmpty {
            PanelCard {
                SectionHeader(title: "Recently played", systemImage: "clock.arrow.circlepath")
                ForEach(Array(recents), id: \.0.id) { item in
                    Button { model.play(item.0) } label: {
                        HStack {
                            Text(item.0.name).foregroundStyle(PSRTheme.textPrimary).lineLimit(1)
                            Spacer()
                            Text(Fmt.relativeString(item.1)).font(.caption).foregroundStyle(PSRTheme.textSecondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }
}

/// Animated level-style bars that move only while audio is actually playing (decorative; not a meter).
struct AudioActivityView: View {
    var active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12, paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<28, id: \.self) { i in
                    let h = active ? 0.25 + 0.75 * abs(sin(t * 3.1 + Double(i) * 0.55) * cos(t * 1.7 + Double(i) * 0.31)) : 0.08
                    Capsule()
                        .fill(PSRTheme.signal.opacity(active ? 0.9 : 0.3))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, 44 * h))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.tintColor = UIColor(PSRTheme.signal)
        return v
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.activeTintColor = UIColor(PSRTheme.signal)
        v.tintColor = .white
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
