import Foundation
import Observation

/// Unified radio connection state for the dashboard, regardless of link type.
@MainActor
@Observable
final class RadioController {
    enum Link: String {
        case none = "None"
        case rigctld = "Hamlib rigctld (Wi-Fi)"
        case bluetooth = "Bluetooth LE"
    }

    enum ConnectionState: Equatable {
        case disconnected, connecting, connected, failed(String)

        var label: String {
            switch self {
            case .disconnected: return "Disconnected"
            case .connecting: return "Connecting…"
            case .connected: return "Connected"
            case .failed(let m): return m
            }
        }
    }

    enum PTTBlock: Equatable {
        case notConnected, linkHasNoPTT, noCallsign, notAcknowledged

        var message: String {
            switch self {
            case .notConnected: return "Connect a radio to use push-to-talk."
            case .linkHasNoPTT: return "This connection can't key the transmitter. Benshi radios don't support PTT over Bluetooth LE; use rigctld."
            case .noCallsign: return "Enter your amateur radio callsign in Settings before transmitting."
            case .notAcknowledged: return "Confirm your license authorization in Settings before transmitting."
            }
        }
    }

    private(set) var link: Link = .none
    private(set) var state: ConnectionState = .disconnected
    private(set) var modelName = ""
    private(set) var frequencyHz: Int?
    private(set) var mode: String?
    private(set) var isTransmitting = false
    private(set) var isReceiving: Bool?
    private(set) var signal: Double?
    private(set) var signalText: String?
    private(set) var channelLabel: String?
    private(set) var toneLabel: String?
    private(set) var offsetLabel: String?
    private(set) var operationLog: [String] = []
    private(set) var transmitStartedAt: Date?
    var selectedRepeater: Repeater?

    let ble = BenshiBLEManager()

    private let rig = RigctldClient()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var txWatchdog: Task<Void, Never>?
    @ObservationIgnored private var rigDisconnectTask: Task<Void, Never>?
    @ObservationIgnored private var settingsProvider: () -> AppSettings = { AppSettings() }

    init() {
        ble.onChange = { [weak self] in self?.syncFromBLE() }
    }

    func configure(settings: @escaping () -> AppSettings) {
        settingsProvider = settings
    }

    var isConnected: Bool { state == .connected }

    func pttBlockReason() -> PTTBlock? {
        guard isConnected else { return .notConnected }
        guard link == .rigctld else { return .linkHasNoPTT }
        let s = settingsProvider()
        guard s.hasValidCallsign else { return .noCallsign }
        guard s.licenseAcknowledged else { return .notAcknowledged }
        return nil
    }

    private func log(_ s: String) {
        operationLog.insert("\(Fmt.dateTime.string(from: Date())) — \(s)", at: 0)
        if operationLog.count > 40 { operationLog.removeLast() }
    }

    // MARK: rigctld

    func connectRigctld(host: String, port: Int) async {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            state = .failed("Enter the IP address or hostname of the computer running rigctld.")
            return
        }
        if link != .none { disconnect() }
        await rigDisconnectTask?.value
        link = .rigctld
        state = .connecting
        await rig.setCloseHandler { [weak self] reason in
            Task { @MainActor in self?.rigClosed(reason) }
        }
        do {
            try await rig.connect(host: trimmed, port: port)
            state = .connected
            log("Connected to rigctld at \(trimmed):\(port)")
            await loadModelName()
            startPolling()
        } catch {
            state = .failed(AppError.wrap(error).localizedDescription)
            link = .none
        }
    }

    private func loadModelName() async {
        if let caps = try? await rig.send("dump_caps", timeout: 6), caps.ok {
            let mfg = caps.values["Mfg name"] ?? ""
            let model = caps.values["Model name"] ?? ""
            let name = [mfg, model].filter { !$0.isEmpty }.joined(separator: " ")
            modelName = name.isEmpty ? "Hamlib radio" : name
        } else {
            modelName = "Hamlib radio"
        }
    }

    private func rigClosed(_ reason: String) {
        guard link == .rigctld else { return }
        pollTask?.cancel()
        forceUnkeyedState()
        state = .failed(reason)
        log("Disconnected: \(reason)")
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                await self?.pollOnce(full: tick % 5 == 0)
                tick += 1
                try? await Task.sleep(for: .milliseconds(1000))
            }
        }
    }

    private func pollOnce(full: Bool) async {
        guard link == .rigctld, state == .connected else { return }
        if let f = try? await rig.send("get_freq"), f.ok, let v = f.value("Frequency"), let hz = Double(v) {
            frequencyHz = Int(hz)
        }
        if let p = try? await rig.send("get_ptt"), p.ok, let v = p.value("PTT") {
            let tx = v != "0"
            if isTransmitting && !tx { log("Radio reports transmitter unkeyed") }
            isTransmitting = tx
            if !tx { transmitStartedAt = nil }
        }
        if let l = try? await rig.send("get_level", ["STRENGTH"]), l.ok, let v = l.bareValues.first, let db = Int(v) {
            signal = RigctlCommand.normalized(db: db)
            signalText = RigctlCommand.sMeter(fromDB: db)
            isReceiving = db > -54
        } else {
            signal = nil
            signalText = nil
            isReceiving = nil
        }
        if full {
            if let m = try? await rig.send("get_mode"), m.ok { mode = m.values["Mode"] }
            if let sh = try? await rig.send("get_rptr_shift"), sh.ok, let shift = sh.values["Rptr Shift"] {
                if let o = try? await rig.send("get_rptr_offs"), o.ok, let off = o.values["Rptr Offset"].flatMap(Double.init), shift != "None", off > 0 {
                    offsetLabel = "\(shift)\(String(format: "%.3f", off / 1_000_000)) MHz"
                } else {
                    offsetLabel = shift == "None" ? "Simplex" : nil
                }
            }
            if let t = try? await rig.send("get_ctcss_tone"), t.ok, let raw = t.values["CTCSS Tone"].flatMap(Double.init) {
                toneLabel = raw > 0 ? String(format: "%.1f Hz", raw / 10) : nil
            }
        }
    }

    /// Tunes the radio to a repeater: frequency, FM mode, shift, offset and tone. Never transmits.
    func tune(to repeater: Repeater) async {
        selectedRepeater = repeater
        switch link {
        case .rigctld:
            await tuneRigctld(repeater)
        case .bluetooth:
            log("Use “Program into current channel” for Bluetooth radios.")
        case .none:
            log("No radio connected — repeater selected for later.")
        }
    }

    private func tuneRigctld(_ r: Repeater) async {
        guard state == .connected else { return }
        var steps: [String] = []
        func run(_ label: String, _ cmd: String, _ args: [String]) async -> Bool {
            do {
                let resp = try await rig.send(cmd, args)
                steps.append("\(label): \(resp.ok ? "OK" : resp.errorDescription)")
                return resp.ok
            } catch {
                steps.append("\(label): \(AppError.wrap(error).localizedDescription)")
                return false
            }
        }
        let outHz = Int((r.outputMHz * 1_000_000).rounded())
        let offHz = Int((abs(r.offsetMHz) * 1_000_000).rounded())
        _ = await run("Frequency", "set_freq", [String(outHz)])
        if r.modes.isEmpty || r.modes.contains(where: { $0.uppercased().contains("FM") }) {
            _ = await run("Mode", "set_mode", ["FM", "0"])
        }
        switch r.offsetDirection {
        case .plus:
            _ = await run("Shift", "set_rptr_shift", ["+"])
            _ = await run("Offset", "set_rptr_offs", [String(offHz)])
        case .minus:
            _ = await run("Shift", "set_rptr_shift", ["-"])
            _ = await run("Offset", "set_rptr_offs", [String(offHz)])
        case .simplex:
            _ = await run("Shift", "set_rptr_shift", ["None"])
        case .split:
            steps.append("Split repeater: set TX \(Fmt.mhz(r.inputMHz)) MHz on the radio manually")
        }
        switch r.uplinkTone {
        case .ctcss(let hz)?:
            _ = await run("Tone", "set_ctcss_tone", [String(Int((hz * 10).rounded()))])
            _ = await run("Tone encode", "set_func", ["TONE", "1"])
        case .dcs(let code, _)?:
            _ = await run("DCS", "set_dcs_code", [String(code)])
        case nil:
            _ = await run("Tone encode off", "set_func", ["TONE", "0"])
        }
        log("Tuned \(r.callsign) \(Fmt.mhz(r.outputMHz)) — " + steps.joined(separator: "; "))
        await pollOnce(full: true)
    }

    // MARK: Push-to-talk (rigctld only)

    /// Keys the transmitter. Only ever called from a deliberate press-and-hold gesture.
    func pttDown() async -> String? {
        if let block = pttBlockReason() { return block.message }
        guard !isTransmitting else { return nil }
        do {
            let resp = try await rig.send("set_ptt", ["1"])
            guard resp.ok else { return "Radio refused PTT: \(resp.errorDescription)" }
            isTransmitting = true
            transmitStartedAt = Date()
            log("PTT keyed by \(settingsProvider().callsign.uppercased())")
            startTXWatchdog()
            return nil
        } catch {
            return AppError.wrap(error).localizedDescription
        }
    }

    /// Unkeys the transmitter. Always safe to call; retries once.
    func pttUp() async {
        txWatchdog?.cancel()
        guard link == .rigctld, state == .connected else { forceUnkeyedState(); return }
        var ok = (try? await rig.send("set_ptt", ["0"]))?.ok ?? false
        if !ok { ok = (try? await rig.send("set_ptt", ["0"]))?.ok ?? false }
        if isTransmitting { log(ok ? "PTT released" : "PTT release NOT confirmed by radio — check the radio!") }
        isTransmitting = !ok
        if ok { transmitStartedAt = nil }
    }

    /// Hard limit on continuous transmission (Settings → Radio → Transmit time limit).
    private func startTXWatchdog() {
        txWatchdog?.cancel()
        let limit = max(10, settingsProvider().maxTransmitSeconds)
        txWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard let self, !Task.isCancelled, self.isTransmitting else { return }
            self.log("Transmit time limit (\(limit) s) reached — unkeying")
            await self.pttUp()
        }
    }

    private func forceUnkeyedState() {
        txWatchdog?.cancel()
        isTransmitting = false
        transmitStartedAt = nil
    }

    /// Called when the app leaves the foreground: never leave a transmitter keyed.
    func appWillResignActive() async {
        if isTransmitting { await pttUp() }
    }

    // MARK: Bluetooth

    func useBluetooth() {
        if link == .rigctld { disconnect() }
        link = .bluetooth
        ble.startScan()
        syncFromBLE()
    }

    private func syncFromBLE() {
        guard link == .bluetooth else { return }
        switch ble.state {
        case .ready: state = .connected
        case .connecting: state = .connecting
        case .failed(let m): state = .failed(m)
        case .poweredOff: state = .failed("Bluetooth is turned off.")
        case .unauthorized: state = .failed("Bluetooth permission denied. Enable it in iOS Settings → PSR.")
        case .unsupported: state = .failed("Bluetooth LE is unsupported on this device.")
        case .idle, .scanning: state = .disconnected
        }
        modelName = ble.deviceName ?? ""
        if let s = ble.status {
            isTransmitting = s.isTransmitting
            isReceiving = s.isReceiving || s.isSquelchOpen
            signal = s.rssi.map { $0 / 100 }
            signalText = s.rssi.map { String(format: "%.0f%%", $0) }
            channelLabel = "Ch \(s.channelID + 1)"
        } else {
            isTransmitting = false
            isReceiving = nil
            signal = nil
            signalText = nil
        }
        if let ch = ble.channel {
            frequencyHz = ch.rxFrequencyHz
            mode = ch.rxModulation == 0 ? "FM" : (ch.rxModulation == 1 ? "AM" : "DMR")
            channelLabel = "Ch \(ch.channelID + 1)\(ch.name.isEmpty ? "" : " · \(ch.name)")"
            toneLabel = ch.txSubAudio == BenshiSubAudio.none ? nil : ch.txSubAudio.display
            let off = ch.txFrequencyHz - ch.rxFrequencyHz
            offsetLabel = off == 0 ? "Simplex" : String(format: "%@%.3f MHz", off > 0 ? "+" : "−", Double(abs(off)) / 1_000_000)
        }
        if let info = ble.deviceInfo, modelName.isEmpty {
            modelName = "Benshi radio (vendor \(info.vendorID), product \(info.productID))"
        }
    }

    func programBluetooth(_ repeater: Repeater) -> String? {
        let result = ble.program(repeater)
        if result == nil { log("Programming \(repeater.callsign) into current channel") }
        return result
    }

    // MARK: Disconnect

    func disconnect() {
        pollTask?.cancel()
        let wasTransmitting = isTransmitting
        if link == .rigctld {
            rigDisconnectTask = Task { [rig = self.rig] in
                if wasTransmitting { _ = try? await rig.send("set_ptt", ["0"]) }
                await rig.disconnect()
            }
        }
        if link == .bluetooth { ble.disconnect() }
        forceUnkeyedState()
        link = .none
        state = .disconnected
        modelName = ""
        frequencyHz = nil
        mode = nil
        signal = nil
        signalText = nil
        isReceiving = nil
        channelLabel = nil
        toneLabel = nil
        offsetLabel = nil
    }
}
