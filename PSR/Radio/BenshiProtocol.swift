import Foundation

// Benshi radio control protocol (BTECH UV-PRO / GMRS-PRO, Vero VR-N76 / VR-N7500, RadioOddity GA-5WB).
// Message layouts follow the open-source `benlink` project (Apache-2.0), which documents the
// protocol from captures. Over BLE, each GATT write / indication carries exactly one message
// (no GAIA framing). All fields are packed MSB-first.

enum BenshiUUID {
    static let service = "00001100-d102-11e1-9b23-00025b00a5a5"
    static let write = "00001101-d102-11e1-9b23-00025b00a5a5"
    static let indicate = "00001102-d102-11e1-9b23-00025b00a5a5"
}

enum BenshiError: Error, Equatable {
    case truncated
    case badReply(Int)
}

// MARK: - Bit packing

struct BitReader {
    let bytes: [UInt8]
    private(set) var position = 0  // in bits

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count * 8 - position }

    mutating func read(_ n: Int) throws -> UInt64 {
        guard n >= 0, n <= remaining, n <= 64 else { throw BenshiError.truncated }
        var value: UInt64 = 0
        for _ in 0..<n {
            let byte = bytes[position / 8]
            let bit = (byte >> UInt8(7 - position % 8)) & 1
            value = (value << 1) | UInt64(bit)
            position += 1
        }
        return value
    }

    mutating func int(_ n: Int) throws -> Int { Int(try read(n)) }
    mutating func bool() throws -> Bool { try read(1) == 1 }

    mutating func bytes(_ count: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        for _ in 0..<count { out.append(UInt8(try read(8))) }
        return out
    }

    mutating func rest() -> [UInt8] {
        var out: [UInt8] = []
        while remaining >= 8, let b = try? read(8) { out.append(UInt8(b)) }
        return out
    }
}

struct BitWriter {
    private(set) var bits: [Bool] = []

    mutating func write(_ value: UInt64, _ n: Int) {
        for i in stride(from: n - 1, through: 0, by: -1) {
            bits.append((value >> UInt64(i)) & 1 == 1)
        }
    }

    mutating func write(_ value: Int, _ n: Int) { write(UInt64(max(0, value)), n) }
    mutating func write(_ flag: Bool) { bits.append(flag) }
    mutating func write(bytes: [UInt8]) { for b in bytes { write(UInt64(b), 8) } }

    var bytes: [UInt8] {
        precondition(bits.count % 8 == 0, "BitWriter not byte aligned")
        var out: [UInt8] = []
        for i in stride(from: 0, to: bits.count, by: 8) {
            var b: UInt8 = 0
            for j in 0..<8 { b = (b << 1) | (bits[i + j] ? 1 : 0) }
            out.append(b)
        }
        return out
    }
}

// MARK: - Messages

enum BenshiCommand: Int {
    case getDevInfo = 4
    case registerNotification = 6
    case eventNotification = 9
    case readSettings = 10
    case readRFChannel = 13
    case writeRFChannel = 14
    case getHTStatus = 20
}

enum BenshiEvent: Int {
    case htStatusChanged = 1
    case dataReceived = 2
    case htChannelChanged = 5
    case htSettingsChanged = 6
}

struct BenshiMessage: Equatable {
    static let basicGroup = 2

    var group: Int = BenshiMessage.basicGroup
    var isReply: Bool = false
    var command: Int
    var body: [UInt8] = []

    func encoded() -> [UInt8] {
        var w = BitWriter()
        w.write(group, 16)
        w.write(isReply)
        w.write(command, 15)
        w.write(bytes: body)
        return w.bytes
    }

    static func decode(_ data: [UInt8]) throws -> BenshiMessage {
        var r = BitReader(data)
        let group = try r.int(16)
        let reply = try r.bool()
        let command = try r.int(15)
        return BenshiMessage(group: group, isReply: reply, command: command, body: r.rest())
    }

    // Requests
    static let getDeviceInfo = BenshiMessage(command: BenshiCommand.getDevInfo.rawValue, body: [0x03])
    static let getStatus = BenshiMessage(command: BenshiCommand.getHTStatus.rawValue)

    static func readChannel(_ id: Int) -> BenshiMessage {
        BenshiMessage(command: BenshiCommand.readRFChannel.rawValue, body: [UInt8(clamping: id)])
    }

    static func register(_ event: BenshiEvent) -> BenshiMessage {
        BenshiMessage(command: BenshiCommand.registerNotification.rawValue, body: [UInt8(event.rawValue)])
    }

    static func writeChannel(_ ch: BenshiChannel) -> BenshiMessage {
        BenshiMessage(command: BenshiCommand.writeRFChannel.rawValue, body: ch.encoded())
    }
}

// MARK: - Payloads

struct BenshiDeviceInfo: Equatable {
    var vendorID: Int
    var productID: Int
    var hardwareVersion: Int
    var softwareVersion: Int
    var supportsRadio: Bool
    var supportsMediumPower: Bool
    var regionCount: Int
    var supportsNOAA: Bool
    var isGMRS: Bool
    var supportsVFO: Bool
    var supportsDMR: Bool
    var channelCount: Int

    /// Parses a GET_DEV_INFO reply body (reply status byte first).
    static func parseReply(_ body: [UInt8]) throws -> BenshiDeviceInfo {
        var r = BitReader(body)
        let status = try r.int(8)
        guard status == 0 else { throw BenshiError.badReply(status) }
        let vendor = try r.int(8)
        let product = try r.int(16)
        let hw = try r.int(8)
        let sw = try r.int(16)
        let supportRadio = try r.bool()
        let medium = try r.bool()
        _ = try r.bool() // fixed_loc_speaker_vol
        _ = try r.bool() // not_support_soft_power_ctrl
        _ = try r.bool() // have_no_speaker
        _ = try r.bool() // have_hm_speaker
        let regions = try r.int(6)
        let noaa = try r.bool()
        let gmrs = try r.bool()
        let vfo = try r.bool()
        let dmr = try r.bool()
        let channels = try r.int(8)
        return BenshiDeviceInfo(vendorID: vendor, productID: product, hardwareVersion: hw, softwareVersion: sw,
                                supportsRadio: supportRadio, supportsMediumPower: medium, regionCount: regions,
                                supportsNOAA: noaa, isGMRS: gmrs, supportsVFO: vfo, supportsDMR: dmr,
                                channelCount: channels)
    }
}

struct BenshiStatus: Equatable {
    var isPowerOn: Bool
    var isTransmitting: Bool
    var isSquelchOpen: Bool
    var isReceiving: Bool
    var dualWatch: Int       // 0 off, 1 A, 2 B
    var isScanning: Bool
    var isFMRadio: Bool
    var channelID: Int
    var isGPSLocked: Bool
    /// 0...100, only present on firmware that sends the extended status.
    var rssi: Double?
    var region: Int?

    /// Parses the 16-bit (basic) or 32-bit (extended) status bitfield.
    static func parse(_ r: inout BitReader) throws -> BenshiStatus {
        let power = try r.bool()
        let tx = try r.bool()
        let sq = try r.bool()
        let rx = try r.bool()
        let dual = try r.int(2)
        let scan = try r.bool()
        let radio = try r.bool()
        let chLower = try r.int(4)
        let gps = try r.bool()
        _ = try r.bool() // hfp connected
        _ = try r.bool() // aoc connected
        _ = try r.bool() // unknown
        var status = BenshiStatus(isPowerOn: power, isTransmitting: tx, isSquelchOpen: sq, isReceiving: rx,
                                  dualWatch: dual, isScanning: scan, isFMRadio: radio, channelID: chLower,
                                  isGPSLocked: gps, rssi: nil, region: nil)
        if r.remaining >= 16 {
            let rssiRaw = try r.int(4)
            let region = try r.int(6)
            let chUpper = try r.int(4)
            _ = try r.int(2)
            status.rssi = Double(rssiRaw) * 100.0 / 15.0
            status.region = region
            status.channelID = (chUpper << 4) | chLower
        }
        return status
    }

    static func parseReply(_ body: [UInt8]) throws -> BenshiStatus {
        var r = BitReader(body)
        let code = try r.int(8)
        guard code == 0 else { throw BenshiError.badReply(code) }
        return try parse(&r)
    }
}

enum BenshiSubAudio: Equatable {
    case none
    case ctcss(Double)
    case dcs(Int)

    init(raw: Int) {
        if raw == 0 { self = BenshiSubAudio.none }
        else if raw < 6700 { self = .dcs(raw) }
        else { self = .ctcss(Double(raw) / 100.0) }
    }

    var raw: Int {
        switch self {
        case .none: return 0
        case .ctcss(let hz): return Int((hz * 100).rounded())
        case .dcs(let code): return code
        }
    }

    init(_ tone: ToneSquelch?) {
        switch tone {
        case .ctcss(let hz)?: self = .ctcss(hz)
        case .dcs(let code, _)?: self = .dcs(code)
        case nil: self = BenshiSubAudio.none
        }
    }

    var display: String {
        switch self {
        case .none: return "None"
        case .ctcss(let hz): return String(format: "%.1f Hz", hz)
        case .dcs(let c): return String(format: "D%03d", c)
        }
    }
}

struct BenshiChannel: Equatable {
    var channelID: Int
    var txModulation: Int   // 0 FM, 1 AM, 2 DMR
    var txFrequencyHz: Int
    var rxModulation: Int
    var rxFrequencyHz: Int
    var txSubAudio: BenshiSubAudio
    var rxSubAudio: BenshiSubAudio
    var scan: Bool
    var txAtMaxPower: Bool
    var talkAround: Bool
    var wideBandwidth: Bool
    var preDeEmphBypass: Bool
    var sign: Bool
    var txAtMedPower: Bool
    var txDisable: Bool
    var fixedFrequency: Bool
    var fixedBandwidth: Bool
    var fixedTxPower: Bool
    var mute: Bool
    var name: String
    /// Extra DMR bytes (color codes / slot) preserved untouched on write.
    var dmrTail: [UInt8] = []

    static let baseBits = 200

    static func parse(_ r: inout BitReader) throws -> BenshiChannel {
        let id = try r.int(8)
        let txMod = try r.int(2)
        let txFreq = try r.int(30)
        let rxMod = try r.int(2)
        let rxFreq = try r.int(30)
        let txSub = try r.int(16)
        let rxSub = try r.int(16)
        let flags = try (0..<12).map { _ in try r.bool() }
        _ = try r.int(4)
        let nameBytes = try r.bytes(10)
        let name = String(decoding: nameBytes.prefix { $0 != 0 }, as: UTF8.self)
        let tail = r.rest()
        return BenshiChannel(channelID: id, txModulation: txMod, txFrequencyHz: txFreq, rxModulation: rxMod,
                             rxFrequencyHz: rxFreq, txSubAudio: .init(raw: txSub), rxSubAudio: .init(raw: rxSub),
                             scan: flags[0], txAtMaxPower: flags[1], talkAround: flags[2], wideBandwidth: flags[3],
                             preDeEmphBypass: flags[4], sign: flags[5], txAtMedPower: flags[6], txDisable: flags[7],
                             fixedFrequency: flags[8], fixedBandwidth: flags[9], fixedTxPower: flags[10], mute: flags[11],
                             name: name, dmrTail: tail)
    }

    static func parseReply(_ body: [UInt8]) throws -> BenshiChannel {
        var r = BitReader(body)
        let code = try r.int(8)
        guard code == 0 else { throw BenshiError.badReply(code) }
        return try parse(&r)
    }

    func encoded() -> [UInt8] {
        var w = BitWriter()
        w.write(channelID, 8)
        w.write(txModulation, 2)
        w.write(txFrequencyHz, 30)
        w.write(rxModulation, 2)
        w.write(rxFrequencyHz, 30)
        w.write(txSubAudio.raw, 16)
        w.write(rxSubAudio.raw, 16)
        for f in [scan, txAtMaxPower, talkAround, wideBandwidth, preDeEmphBypass, sign,
                  txAtMedPower, txDisable, fixedFrequency, fixedBandwidth, fixedTxPower, mute] {
            w.write(f)
        }
        w.write(0, 4)
        var nameBytes = Array(name.utf8.prefix(10))
        while nameBytes.count < 10 { nameBytes.append(0) }
        w.write(bytes: nameBytes)
        w.write(bytes: dmrTail)
        return w.bytes
    }

    /// Returns a copy re-programmed for an analog FM repeater, keeping power/scan/etc. from the existing channel.
    func programmed(for repeater: Repeater) -> BenshiChannel {
        var c = self
        c.txModulation = 0
        c.rxModulation = 0
        c.rxFrequencyHz = Int((repeater.outputMHz * 1_000_000).rounded())
        c.txFrequencyHz = Int((repeater.inputMHz * 1_000_000).rounded())
        c.txSubAudio = BenshiSubAudio(repeater.uplinkTone)
        c.rxSubAudio = BenshiSubAudio(repeater.downlinkTone)
        c.wideBandwidth = true
        c.talkAround = false
        c.txDisable = false
        c.name = String(repeater.callsign.prefix(10))
        return c
    }
}
