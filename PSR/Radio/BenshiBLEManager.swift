import Foundation
import CoreBluetooth
import Observation

/// Bluetooth LE control of Benshi-protocol handhelds. iOS permits third-party apps to use BLE (GATT)
/// without MFi certification, which is why these radios can be supported while Classic-Bluetooth
/// serial radios (e.g. Kenwood TH-D74/D75) cannot.
///
/// Supported: device info, live TX/RX/squelch/RSSI status, current channel readout, and
/// (after explicit user confirmation) programming a repeater into a memory channel.
/// Not possible over BLE on these radios: transmit audio / PTT (audio uses Classic Bluetooth).
@MainActor
@Observable
final class BenshiBLEManager: NSObject {
    struct Discovered: Identifiable, Hashable {
        let id: UUID
        let name: String
        var rssi: Int
    }

    enum State: Equatable {
        case poweredOff, unauthorized, unsupported, idle, scanning, connecting(String), ready, failed(String)
    }

    private(set) var state: State = .idle
    private(set) var discovered: [Discovered] = []
    private(set) var deviceName: String?
    private(set) var deviceInfo: BenshiDeviceInfo?
    private(set) var status: BenshiStatus?
    private(set) var channel: BenshiChannel?
    private(set) var lastWriteResult: String?

    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var writeChar: CBCharacteristic?
    @ObservationIgnored private var indicateChar: CBCharacteristic?
    @ObservationIgnored private var peripheralsByID: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var wantsScan = false
    @ObservationIgnored private var pendingWrite: BenshiChannel?

    private func ensureCentral() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func startScan() {
        wantsScan = true
        discovered.removeAll()
        ensureCentral()
        guard let central, central.state == .poweredOn else { return }
        state = .scanning
        // Benshi radios don't reliably advertise their service UUID, so scan broadly and verify on connect.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopScan() {
        wantsScan = false
        central?.stopScan()
        if state == .scanning { state = .idle }
    }

    func connect(_ device: Discovered) {
        guard let central, let p = peripheralsByID[device.id] else { return }
        stopScan()
        state = .connecting(device.name)
        deviceName = device.name
        peripheral = p
        p.delegate = self
        central.connect(p, options: nil)
    }

    func disconnect() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        resetConnection()
        state = .idle
        onChange?()
    }

    private func resetConnection() {
        peripheral = nil
        writeChar = nil
        indicateChar = nil
        deviceInfo = nil
        status = nil
        channel = nil
        pendingWrite = nil
    }

    func refreshStatus() {
        send(.getStatus)
    }

    /// Programs the repeater into the radio's *current* memory channel. Requires the caller to have
    /// obtained explicit user confirmation, because it overwrites that channel.
    func program(_ repeater: Repeater) -> String? {
        guard state == .ready else { return "Radio not connected." }
        guard let current = channel else { return "Current channel not read yet — try again in a moment." }
        guard repeater.modes.isEmpty || repeater.modes.contains(where: { $0.uppercased().contains("FM") }) else {
            return "Only analog FM repeaters can be programmed over Bluetooth."
        }
        let updated = current.programmed(for: repeater)
        pendingWrite = updated
        lastWriteResult = "Writing channel \(updated.channelID + 1)…"
        send(.writeChannel(updated))
        return nil
    }

    private func send(_ message: BenshiMessage) {
        guard let p = peripheral, let w = writeChar else { return }
        p.writeValue(Data(message.encoded()), for: w, type: .withResponse)
    }

    private func handle(_ data: Data) {
        guard let msg = try? BenshiMessage.decode([UInt8](data)), msg.group == BenshiMessage.basicGroup else { return }
        switch (msg.command, msg.isReply) {
        case (BenshiCommand.getDevInfo.rawValue, true):
            deviceInfo = try? BenshiDeviceInfo.parseReply(msg.body)
            send(.register(.htStatusChanged))
            send(.register(.htChannelChanged))
            send(.getStatus)
        case (BenshiCommand.getHTStatus.rawValue, true):
            if let s = try? BenshiStatus.parseReply(msg.body) { applyStatus(s) }
        case (BenshiCommand.readRFChannel.rawValue, true):
            if let ch = try? BenshiChannel.parseReply(msg.body) { channel = ch }
        case (BenshiCommand.writeRFChannel.rawValue, true):
            let code = msg.body.first.map(Int.init) ?? -1
            if code == 0, let written = pendingWrite {
                channel = written
                lastWriteResult = "Channel \(written.channelID + 1) programmed: \(written.name)"
            } else {
                lastWriteResult = "Radio rejected the channel write (code \(code))."
            }
            pendingWrite = nil
            if let s = status { send(.readChannel(s.channelID)) }
        case (BenshiCommand.eventNotification.rawValue, false):
            guard let type = msg.body.first else { break }
            var r = BitReader(Array(msg.body.dropFirst()))
            if Int(type) == BenshiEvent.htStatusChanged.rawValue, let s = try? BenshiStatus.parse(&r) {
                applyStatus(s)
            } else if Int(type) == BenshiEvent.htChannelChanged.rawValue, let ch = try? BenshiChannel.parse(&r) {
                if ch.channelID == status?.channelID { channel = ch }
            }
        default:
            break
        }
        onChange?()
    }

    private func applyStatus(_ s: BenshiStatus) {
        let channelChanged = status?.channelID != s.channelID
        status = s
        if channelChanged || channel == nil { send(.readChannel(s.channelID)) }
    }
}

extension BenshiBLEManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let s = central.state
        MainActor.assumeIsolated {
            switch s {
            case .poweredOn:
                if wantsScan { startScan() } else if state != .ready { state = .idle }
            case .poweredOff: state = .poweredOff
            case .unauthorized: state = .unauthorized
            case .unsupported: state = .unsupported
            default: break
            }
            onChange?()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let id = peripheral.identifier
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            guard let name, !name.isEmpty else { return }
            peripheralsByID[id] = peripheral
            if let i = discovered.firstIndex(where: { $0.id == id }) {
                discovered[i].rssi = rssi
            } else {
                discovered.append(Discovered(id: id, name: name, rssi: rssi))
                discovered.sort { $0.rssi > $1.rssi }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            peripheral.discoverServices([CBUUID(string: BenshiUUID.service)])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let message = error?.localizedDescription ?? "Connection failed."
        MainActor.assumeIsolated {
            resetConnection()
            state = .failed(message)
            onChange?()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let message = error?.localizedDescription
        MainActor.assumeIsolated {
            guard self.peripheral?.identifier == peripheral.identifier else { return }
            resetConnection()
            state = message.map { State.failed("Disconnected: \($0)") } ?? State.idle
            onChange?()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: BenshiUUID.service) }) else {
                state = .failed("This device doesn't expose the Benshi radio control service. It isn't a supported radio.")
                central?.cancelPeripheralConnection(peripheral)
                onChange?()
                return
            }
            peripheral.discoverCharacteristics([CBUUID(string: BenshiUUID.write), CBUUID(string: BenshiUUID.indicate)], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for c in service.characteristics ?? [] {
                if c.uuid == CBUUID(string: BenshiUUID.write) { writeChar = c }
                if c.uuid == CBUUID(string: BenshiUUID.indicate) { indicateChar = c }
            }
            guard let ind = indicateChar, writeChar != nil else {
                state = .failed("Radio control characteristics not found.")
                onChange?()
                return
            }
            peripheral.setNotifyValue(true, for: ind)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let message = error?.localizedDescription
        MainActor.assumeIsolated {
            if let message {
                state = .failed("Could not subscribe to radio updates: \(message)")
            } else {
                state = .ready
                send(.getDeviceInfo)
            }
            onChange?()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        MainActor.assumeIsolated { handle(data) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            lastWriteResult = "Bluetooth write failed: \(message)"
            onChange?()
        }
    }
}
