import Foundation
import AVFoundation
import MediaPlayer
import Network
import Observation

/// Live-stream player with background audio, lock-screen controls, stall detection and automatic reconnect.
@MainActor
@Observable
final class AudioPlayerService {
    enum State: Equatable {
        case idle
        case connecting
        case playing
        case buffering
        case paused
        case reconnecting(attempt: Int, delay: Int)
        case failed(String)

        var label: String {
            switch self {
            case .idle: return "Idle"
            case .connecting: return "Connecting…"
            case .playing: return "Live"
            case .buffering: return "Buffering…"
            case .paused: return "Paused"
            case .reconnecting(let a, let d): return "Reconnecting (try \(a)) in \(d)s"
            case .failed: return "Stream unavailable"
            }
        }

        var isActive: Bool {
            switch self {
            case .connecting, .playing, .buffering, .reconnecting: return true
            default: return false
            }
        }
    }

    private(set) var state: State = .idle
    private(set) var current: AudioFeed?
    private(set) var connectedSince: Date?
    private(set) var streamTitle: String?
    private(set) var reconnectCount = 0
    /// App-level gain (0...1). System volume is controlled via the hardware buttons / MPVolumeView.
    var volume: Float = 1.0 { didSet { player?.volume = volume } }
    /// Feeds available for next/previous switching (set by the screen the user played from).
    var queue: [AudioFeed] = []
    var autoReconnect = true
    /// Called whenever a feed starts (used for "recently played").
    @ObservationIgnored var onStart: ((AudioFeed) -> Void)?

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var stallWatchdog: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var userWantsPlayback = false
    @ObservationIgnored private var attempt = 0
    private let maxAttempts = 10
    private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var networkAvailable = true
    @ObservationIgnored private var metadataDelegate: MetadataDelegate?

    init() {
        configureRemoteCommands()
        observeSession()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(isUp: up) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "psr.audio.path"))
    }

    // MARK: Public controls

    func play(_ feed: AudioFeed, queue: [AudioFeed]? = nil) {
        if let queue { self.queue = queue }
        if current?.id == feed.id, state == .paused {
            resume()
            return
        }
        current = feed
        streamTitle = nil
        userWantsPlayback = true
        attempt = 0
        reconnectCount = 0
        onStart?(feed)
        startStream()
    }

    func togglePlayPause() {
        switch state {
        case .playing, .buffering, .connecting, .reconnecting: pause()
        default:
            if current != nil { resume() }
        }
    }

    func pause() {
        userWantsPlayback = false
        reconnectTask?.cancel()
        stallWatchdog?.cancel()
        player?.pause()
        state = current == nil ? .idle : .paused
        updateNowPlaying()
    }

    func resume() {
        guard current != nil else { return }
        userWantsPlayback = true
        attempt = 0
        // Live streams rejoin the live edge rather than resuming stale buffered audio.
        startStream()
    }

    func stop() {
        userWantsPlayback = false
        teardown()
        current = nil
        state = .idle
        connectedSince = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ delta: Int) {
        guard !queue.isEmpty else { return }
        let idx = current.flatMap { c in queue.firstIndex { $0.id == c.id } } ?? -delta
        let n = (idx + delta + queue.count) % queue.count
        play(queue[n])
    }

    // MARK: Stream lifecycle

    private func startStream() {
        guard let feed = current else { return }
        teardown()
        state = attempt == 0 ? .connecting : .reconnecting(attempt: attempt, delay: 0)
        activateSession()
        loadTask = Task { [weak self] in
            do {
                let url = try await StreamResolver.resolve(feed.streamURL)
                guard let self, !Task.isCancelled, self.current?.id == feed.id else { return }
                self.attach(url: url)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.handleFailure(AppError.wrap(error).localizedDescription)
            }
        }
    }

    private func attach(url: URL) {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 3

        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        let delegate = MetadataDelegate { [weak self] title in
            Task { @MainActor in
                self?.streamTitle = title
                self?.updateNowPlaying()
            }
        }
        output.setDelegate(delegate, queue: .main)
        item.add(output)
        metadataDelegate = delegate

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = volume
        self.player = player

        observations.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription ?? "The stream could not be opened."
            Task { @MainActor in
                guard let self else { return }
                if status == .failed { self.handleFailure(message) }
            }
        })
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in self?.timeControlChanged(status) }
        })

        let nc = NotificationCenter.default
        tokens.append(nc.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in self?.handleFailure(err ?? "Stream interrupted.") }
        })
        tokens.append(nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleFailure("The live stream ended.") }
        })
        tokens.append(nc.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.startStallWatchdog() }
        })

        player.play()
        updateNowPlaying()
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        guard userWantsPlayback else { return }
        switch status {
        case .playing:
            stallWatchdog?.cancel()
            if state != .playing { connectedSince = Date() }
            state = .playing
            attempt = 0
        case .waitingToPlayAtSpecifiedRate:
            if state == .playing { state = .buffering }
            startStallWatchdog()
        case .paused:
            break
        @unknown default:
            break
        }
        updateNowPlaying()
    }

    /// If the stream does not recover from buffering within 15 s, force a reconnect.
    private func startStallWatchdog() {
        stallWatchdog?.cancel()
        stallWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled, self.userWantsPlayback else { return }
            if self.player?.timeControlStatus != .playing {
                self.handleFailure("Stream stalled.")
            }
        }
    }

    private func handleFailure(_ message: String) {
        guard userWantsPlayback, current != nil else { return }
        teardown()
        connectedSince = nil
        guard autoReconnect, attempt < maxAttempts else {
            state = .failed(message)
            updateNowPlaying()
            return
        }
        guard networkAvailable else {
            state = .reconnecting(attempt: attempt + 1, delay: 0)
            return // networkChanged() will resume us
        }
        attempt += 1
        reconnectCount += 1
        let delay = min(Int(pow(2.0, Double(attempt - 1))), 30)
        state = .reconnecting(attempt: attempt, delay: delay)
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.userWantsPlayback else { return }
            self.startStream()
        }
    }

    private func networkChanged(isUp: Bool) {
        let wasDown = !networkAvailable
        networkAvailable = isUp
        if isUp, wasDown, userWantsPlayback, current != nil, state != .playing {
            reconnectTask?.cancel()
            startStream()
        }
    }

    private func teardown() {
        loadTask?.cancel()
        reconnectTask?.cancel()
        stallWatchdog?.cancel()
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
        tokens.removeAll()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        metadataDelegate = nil
    }

    // MARK: Audio session

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        try? session.setActive(true)
    }

    private func observeSession() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let info = note.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    if self.state.isActive { self.player?.pause(); self.state = .paused }
                case .ended:
                    if AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume),
                       self.userWantsPlayback, let c = self.current {
                        self.play(c)
                    }
                @unknown default: break
                }
            }
        }
    }

    // MARK: Lock screen / Control Center

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.changePlaybackPositionCommand.isEnabled = false
    }

    private func updateNowPlaying() {
        guard let feed = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: streamTitle ?? feed.name,
            MPMediaItemPropertyArtist: streamTitle == nil ? feed.agency : feed.name,
            MPMediaItemPropertyAlbumTitle: feed.locationLine.isEmpty ? "Public Safety Radio" : feed.locationLine,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: state == .playing ? 1.0 : 0.0,
        ]
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

/// Receives ICY / ID3 timed metadata (e.g. talkgroup names from trunk-recorder/Icecast streams).
final class MetadataDelegate: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    private let handler: (String?) -> Void

    init(handler: @escaping (String?) -> Void) {
        self.handler = handler
    }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                        didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        let items = groups.flatMap(\.items)
        let title = items.first(where: { $0.commonKey == .commonKeyTitle })?.stringValue
            ?? items.first?.stringValue
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        handler((cleaned?.isEmpty ?? true) ? nil : cleaned)
    }
}

// MARK: - Stream URL resolution & probing

enum StreamResolver {
    /// Resolves .pls / .m3u playlists to the first stream URL. HLS (.m3u8) and direct streams pass through.
    static func resolve(_ url: URL) async throws -> URL {
        let ext = url.pathExtension.lowercased()
        guard ext == "pls" || ext == "m3u" else { return url }
        let data = try await HTTPClient.shared.data(url)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw AppError.decoding("Playlist is not text.")
        }
        if let found = parsePlaylist(text) { return found }
        throw AppError.unavailable("Playlist contained no playable stream URL.")
    }

    static func parsePlaylist(_ text: String) -> URL? {
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("[") { continue }
            if line.lowercased().hasPrefix("file"), let eq = line.firstIndex(of: "=") {
                line = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            }
            if line.lowercased().hasPrefix("http"), let u = URL(string: line) { return u }
        }
        return nil
    }

    enum ProbeResult: Equatable {
        case online(contentType: String?)
        case offline(String)
    }

    /// Lightweight availability check: opens the stream, reads headers, then cancels.
    static func probe(_ url: URL) async -> ProbeResult {
        do {
            let resolved = try await resolve(url)
            var request = URLRequest(url: resolved, timeoutInterval: 10)
            request.setValue("1", forHTTPHeaderField: "Icy-MetaData")
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            bytes.task.cancel()
            guard let http = response as? HTTPURLResponse else { return .online(contentType: nil) }
            if (200..<300).contains(http.statusCode) {
                return .online(contentType: http.value(forHTTPHeaderField: "Content-Type"))
            }
            return .offline("HTTP \(http.statusCode)")
        } catch {
            return .offline(AppError.wrap(error).localizedDescription)
        }
    }
}
