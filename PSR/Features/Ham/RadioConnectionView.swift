import SwiftUI

struct RadioConnectionView: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var port = "4532"
    @State private var pttError: String? = nil
    @State private var showCapabilities = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                dashboard
                if model.radio.isConnected && model.radio.link == .rigctld { pttPanel }
                if model.radio.link == .bluetooth || !model.radio.isConnected { connectPanels }
                if let selected = model.radio.selectedRepeater { selectedRepeaterPanel(selected) }
                if !model.radio.operationLog.isEmpty { logPanel }
                capabilityPanel
            }
            .padding()
        }
        .onAppear {
            if host.isEmpty { host = model.settings.value.rigHost }
            port = String(model.settings.value.rigPort)
        }
    }

    // MARK: Dashboard

    private var dashboard: some View {
        PanelCard {
            HStack {
                SectionHeader(title: "Radio", systemImage: "dot.radiowaves.left.and.right")
                if model.radio.isConnected {
                    Button("Disconnect", role: .destructive) { model.radio.disconnect() }
                        .font(.caption.weight(.semibold))
                }
            }
            HStack(spacing: 8) {
                Circle().fill(stateColor).frame(width: 10, height: 10)
                Text(model.radio.state.label).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                Text(model.radio.link.rawValue).font(.caption).foregroundStyle(PSRTheme.textSecondary)
            }
            if !model.radio.modelName.isEmpty {
                KeyValueRow(key: "Model", value: model.radio.modelName)
            }
            // Frequency display
            VStack(alignment: .leading, spacing: 4) {
                Text(model.radio.frequencyHz.map { Fmt.hzToMHz($0) } ?? "---.-----")
                    .font(PSRTheme.mono(40, weight: .bold))
                    .foregroundStyle(model.radio.isTransmitting ? PSRTheme.transmit : PSRTheme.signalBright)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text("MHz").font(.caption.weight(.bold)).foregroundStyle(PSRTheme.textSecondary)
                    if let m = model.radio.mode { StatusPill(text: m, color: PSRTheme.textSecondary) }
                    if let o = model.radio.offsetLabel { StatusPill(text: o, color: PSRTheme.textSecondary) }
                    if let t = model.radio.toneLabel { StatusPill(text: "T \(t)", color: PSRTheme.textSecondary) }
                }
                if let ch = model.radio.channelLabel { Text(ch).font(.caption).foregroundStyle(PSRTheme.textSecondary) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.45)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(model.radio.isTransmitting ? PSRTheme.transmit : PSRTheme.stroke, lineWidth: model.radio.isTransmitting ? 2 : 1))

            HStack(spacing: 16) {
                indicator("RX", on: model.radio.isReceiving == true, color: PSRTheme.ok, unknown: model.radio.isReceiving == nil)
                indicator("TX", on: model.radio.isTransmitting, color: PSRTheme.transmit, unknown: !model.radio.isConnected)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    SignalBars(level: model.radio.signal, active: model.radio.isConnected)
                    Text(model.radio.signalText ?? "Signal n/a").font(.caption2).foregroundStyle(PSRTheme.textSecondary)
                }
            }
        }
    }

    private var stateColor: Color {
        switch model.radio.state {
        case .connected: return PSRTheme.ok
        case .connecting: return PSRTheme.warn
        case .failed: return PSRTheme.danger
        case .disconnected: return PSRTheme.textSecondary
        }
    }

    private func indicator(_ label: String, on: Bool, color: Color, unknown: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(unknown ? PSRTheme.stroke : (on ? color : color.opacity(0.18)))
                .frame(width: 14, height: 14)
                .shadow(color: on ? color : .clear, radius: 6)
            Text(label).font(.caption.weight(.heavy)).foregroundStyle(on ? color : PSRTheme.textSecondary)
        }
    }

    // MARK: PTT

    private var pttPanel: some View {
        PanelCard {
            SectionHeader(title: "Push to Talk", systemImage: "mic.fill")
            if let block = model.radio.pttBlockReason() {
                Label(block.message, systemImage: "lock.fill").font(.caption).foregroundStyle(PSRTheme.warn)
                if block == .noCallsign || block == .notAcknowledged {
                    Button("Open Settings") { model.selectedTab = .settings }.buttonStyle(.bordered)
                }
            } else {
                PTTButton(error: $pttError)
                Text("Transmits only while held. Auto-unkeys after \(model.settings.value.maxTransmitSeconds) s, when the app leaves the foreground, or if the connection drops. Audio comes from the radio's own microphone or the audio interface on your rigctld computer.")
                    .font(.caption2).foregroundStyle(PSRTheme.textSecondary)
            }
            if let pttError { Text(pttError).font(.caption).foregroundStyle(PSRTheme.danger) }
        }
    }

    // MARK: Connect

    @ViewBuilder private var connectPanels: some View {
        if model.radio.link != .bluetooth {
            PanelCard {
                SectionHeader(title: "Network radio · Hamlib rigctld", systemImage: "wifi")
                Text("Run `rigctld -m <model> -r <port> -t 4532` on a computer or Raspberry Pi wired to your radio (Icom, Yaesu, Kenwood, Elecraft, FlexRadio and ~300 others; wfview and flrig can also emulate rigctld). Then connect over Wi-Fi or a VPN.")
                    .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                TextField("Host or IP (e.g. 192.168.1.50)", text: $host)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(PSRTheme.panelRaised))
                TextField("Port", text: $port)
                    .keyboardType(.numberPad)
                    .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(PSRTheme.panelRaised))
                Button {
                    let p = Int(port) ?? 4532
                    model.settings.value.rigHost = host
                    model.settings.value.rigPort = p
                    Task { await model.radio.connectRigctld(host: host, port: p) }
                } label: {
                    Label(model.radio.state == .connecting ? "Connecting…" : "Connect", systemImage: "link")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(host.isEmpty || model.radio.state == .connecting)
                if case .failed(let why) = model.radio.state, model.radio.link != .bluetooth {
                    Text(why).font(.caption).foregroundStyle(PSRTheme.danger)
                }
            }
        }
        PanelCard {
            SectionHeader(title: "Bluetooth LE radio", systemImage: "antenna.radiowaves.left.and.right")
            Text("Supports Benshi-protocol handhelds: BTECH UV-PRO / GMRS-PRO, Vero VR-N76 / VR-N7500, RadioOddity GA-5WB. Live TX/RX/signal status, channel readout, and programming a repeater into a channel. Close the manufacturer's app first; only one app can connect at a time.")
                .font(.caption).foregroundStyle(PSRTheme.textSecondary)
            if model.radio.link != .bluetooth {
                Button { model.radio.useBluetooth() } label: {
                    Label("Scan for Bluetooth radios", systemImage: "dot.radiowaves.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                bleScanList
            }
        }
    }

    @ViewBuilder private var bleScanList: some View {
        let ble = model.radio.ble
        switch ble.state {
        case .scanning:
            HStack { ProgressView(); Text("Scanning…").font(.caption).foregroundStyle(PSRTheme.textSecondary); Spacer()
                Button("Stop") { ble.stopScan() }.font(.caption) }
        case .poweredOff:
            Label("Bluetooth is off.", systemImage: "exclamationmark.triangle").foregroundStyle(PSRTheme.warn)
        case .unauthorized:
            Label("Bluetooth permission denied (iOS Settings → PSR).", systemImage: "lock").foregroundStyle(PSRTheme.warn)
        case .connecting(let name):
            HStack { ProgressView(); Text("Connecting to \(name)…").font(.caption) }
        case .ready:
            Label("Connected to \(ble.deviceName ?? "radio")", systemImage: "checkmark.circle.fill").foregroundStyle(PSRTheme.ok)
        case .failed(let why):
            Text(why).font(.caption).foregroundStyle(PSRTheme.danger)
            Button("Scan again") { ble.startScan() }.buttonStyle(.bordered)
        default:
            Button("Scan again") { ble.startScan() }.buttonStyle(.bordered)
        }
        if ble.state != .ready {
            ForEach(ble.discovered) { d in
                Button { ble.connect(d) } label: {
                    HStack {
                        Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(PSRTheme.signal)
                        Text(d.name).foregroundStyle(.white)
                        Spacer()
                        Text("\(d.rssi) dBm").font(.caption).foregroundStyle(PSRTheme.textSecondary)
                    }
                    .padding(.vertical, 6)
                }
            }
            Button("Cancel Bluetooth") { model.radio.disconnect() }.font(.caption)
        }
    }

    private func selectedRepeaterPanel(_ r: Repeater) -> some View {
        PanelCard {
            SectionHeader(title: "Selected Repeater", systemImage: "scope")
            RepeaterRow(repeater: r, distance: nil)
            if model.radio.isConnected && model.radio.link == .rigctld {
                Button { Task { await model.radio.tune(to: r) } } label: {
                    Label("Tune radio", systemImage: "dial.medium").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var logPanel: some View {
        PanelCard {
            SectionHeader(title: "Activity", systemImage: "list.bullet.rectangle")
            ForEach(model.radio.operationLog.prefix(8), id: \.self) { line in
                Text(line).font(.caption2.monospaced()).foregroundStyle(PSRTheme.textSecondary)
            }
        }
    }

    private var capabilityPanel: some View {
        PanelCard {
            DisclosureGroup(isExpanded: $showCapabilities) {
                VStack(alignment: .leading, spacing: 8) {
                    capability("checkmark.circle.fill", PSRTheme.ok, "Hamlib rigctld (Wi-Fi/LAN/VPN)", "Frequency, mode, repeater shift/offset/tone, S-meter, PTT. Supports ~300 radio models via a computer or Raspberry Pi.")
                    capability("checkmark.circle.fill", PSRTheme.ok, "Bluetooth LE (Benshi protocol)", "Status, channel readout, repeater programming. No PTT/audio over BLE.")
                    capability("xmark.circle.fill", PSRTheme.danger, "Classic Bluetooth serial (e.g. TH-D74/D75)", "iOS only allows Classic Bluetooth serial for Apple MFi-certified accessories. Use rigctld on a computer instead.")
                    capability("xmark.circle.fill", PSRTheme.danger, "USB CAT / programming cables", "iOS has no generic USB-serial access for third-party apps without MFi. Use rigctld instead.")
                    capability("info.circle.fill", PSRTheme.warn, "Icom LAN (IC-705/IC-9700/IC-7610)", "Icom's network protocol is proprietary. Run wfview with its rigctld server and connect here.")
                    capability("info.circle.fill", PSRTheme.warn, "Digital voice (DMR/D-STAR/Fusion)", "Monitoring status works via rigctld when the radio's Hamlib backend supports it. PSR does not decode or decrypt digital voice.")
                }
                .padding(.top, 8)
            } label: {
                SectionHeader(title: "Supported connections", systemImage: "info.circle")
            }
            .tint(PSRTheme.textSecondary)
        }
    }

    private func capability(_ icon: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.bold)).foregroundStyle(.white)
                Text(detail).font(.caption2).foregroundStyle(PSRTheme.textSecondary)
            }
        }
    }
}

/// Press-and-hold transmit button. Keys only while the finger is down; releases on lift or cancel.
struct PTTButton: View {
    @Environment(AppModel.self) private var model
    @Binding var error: String?
    @State private var pressing = false

    var body: some View {
        let tx = model.radio.isTransmitting
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(tx ? PSRTheme.transmit : PSRTheme.panelRaised)
                    .shadow(color: tx ? PSRTheme.transmit.opacity(0.7) : .clear, radius: 18)
                Circle().stroke(tx ? Color.white.opacity(0.8) : PSRTheme.signal, lineWidth: 3)
                VStack(spacing: 4) {
                    Image(systemName: tx ? "mic.fill" : "mic").font(.system(size: 34, weight: .bold))
                    Text(tx ? "TRANSMITTING" : "HOLD TO TALK").font(.caption.weight(.heavy)).tracking(1)
                }
                .foregroundStyle(.white)
            }
            .frame(width: 150, height: 150)
            .scaleEffect(pressing ? 0.95 : 1)
            .animation(.easeOut(duration: 0.15), value: pressing)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressing else { return }
                        pressing = true
                        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                        Task {
                            error = await model.radio.pttDown()
                            // If the finger lifted while the key-up command was in flight, unkey now.
                            if !pressing { await model.radio.pttUp() }
                        }
                    }
                    .onEnded { _ in
                        pressing = false
                        Task { await model.radio.pttUp() }
                    }
            )
            .accessibilityLabel("Push to talk")
            .accessibilityHint("Press and hold to transmit")

            if tx, let start = model.radio.transmitStartedAt {
                TimelineView(.periodic(from: start, by: 1)) { ctx in
                    let secs = Int(ctx.date.timeIntervalSince(start))
                    Text("TX \(secs)s / \(model.settings.value.maxTransmitSeconds)s")
                        .font(PSRTheme.mono(13)).foregroundStyle(PSRTheme.transmit)
                }
            }
            if !model.settings.value.callsign.isEmpty {
                Text("Operator \(model.settings.value.callsign.uppercased())").font(.caption2).foregroundStyle(PSRTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
