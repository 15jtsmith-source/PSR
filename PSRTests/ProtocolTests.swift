import XCTest
@testable import PSR

/// Hamlib rigctld parsing, using responses captured from a real `rigctld` 4.5.5 (dummy rig).
final class RigctlParserTests: XCTestCase {
    func testGetFreq() {
        var p = RigctlStreamParser()
        let r = p.feed("get_freq:\nFrequency: 145000000\nRPRT 0\n")
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].command, "get_freq")
        XCTAssertEqual(r[0].values["Frequency"], "145000000")
        XCTAssertTrue(r[0].ok)
    }

    func testSetEchoAndError() {
        var p = RigctlStreamParser()
        let r = p.feed("set_ptt: 1\nRPRT -11\n")
        XCTAssertEqual(r.first?.command, "set_ptt")
        XCTAssertEqual(r.first?.code, -11)
        XCTAssertFalse(r.first?.ok ?? true)
        XCTAssertEqual(r.first?.errorDescription, "Feature not available on this radio")
    }

    func testBareLevelValue() {
        var p = RigctlStreamParser()
        let r = p.feed("get_level: STRENGTH\n-44\nRPRT 0\n")
        XCTAssertEqual(r.first?.command, "get_level")
        XCTAssertEqual(r.first?.bareValues, ["-44"])
    }

    func testSplitAcrossPacketsAndMultipleBlocks() {
        var p = RigctlStreamParser()
        XCTAssertTrue(p.feed("get_mode:\nMode: F").isEmpty)
        let r = p.feed("M\nPassband: 15000\nRPRT 0\nget_ptt:\nPTT: 1\nRPRT 0\n")
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r[0].values["Mode"], "FM")
        XCTAssertEqual(r[0].values["Passband"], "15000")
        XCTAssertEqual(r[1].values["PTT"], "1")
    }

    func testDumpCapsTabSeparated() {
        var p = RigctlStreamParser()
        let r = p.feed("dump_caps:\nCaps dump for model: 1\nModel name:\tDummy\nMfg name:\tHamlib\n\nRPRT 0\n")
        XCTAssertEqual(r.first?.values["Model name"], "Dummy")
        XCTAssertEqual(r.first?.values["Mfg name"], "Hamlib")
    }

    func testCommandLineFormat() {
        XCTAssertEqual(RigctlCommand.line("set_freq", ["146940000"]), "+\\set_freq 146940000\n")
    }

    func testSMeter() {
        XCTAssertEqual(RigctlCommand.sMeter(fromDB: 0), "S9")
        XCTAssertEqual(RigctlCommand.sMeter(fromDB: -54), "S0")
        XCTAssertEqual(RigctlCommand.sMeter(fromDB: -12), "S7")
        XCTAssertEqual(RigctlCommand.sMeter(fromDB: 20), "S9+20")
    }
}

/// Benshi BLE protocol vectors derived from the benlink bitfield definitions.
final class BenshiProtocolTests: XCTestCase {
    func testRequestEncoding() {
        XCTAssertEqual(BenshiMessage.getDeviceInfo.encoded(), [0x00, 0x02, 0x00, 0x04, 0x03])
        XCTAssertEqual(BenshiMessage.getStatus.encoded(), [0x00, 0x02, 0x00, 0x14])
        XCTAssertEqual(BenshiMessage.readChannel(5).encoded(), [0x00, 0x02, 0x00, 0x0D, 0x05])
        XCTAssertEqual(BenshiMessage.register(.htStatusChanged).encoded(), [0x00, 0x02, 0x00, 0x06, 0x01])
    }

    func testReplyHeaderDecoding() throws {
        let m = try BenshiMessage.decode([0x00, 0x02, 0x80, 0x14, 0x00, 0xB4, 0x38])
        XCTAssertEqual(m.group, 2)
        XCTAssertTrue(m.isReply)
        XCTAssertEqual(m.command, BenshiCommand.getHTStatus.rawValue)
        XCTAssertEqual(m.body, [0x00, 0xB4, 0x38])
    }

    func testBasicStatus() throws {
        let s = try BenshiStatus.parseReply([0x00, 0xB4, 0x38])
        XCTAssertTrue(s.isPowerOn)
        XCTAssertFalse(s.isTransmitting)
        XCTAssertTrue(s.isSquelchOpen)
        XCTAssertTrue(s.isReceiving)
        XCTAssertEqual(s.dualWatch, 1)
        XCTAssertEqual(s.channelID, 3)
        XCTAssertTrue(s.isGPSLocked)
        XCTAssertNil(s.rssi)
    }

    func testExtendedStatus() throws {
        let s = try BenshiStatus.parseReply([0x00, 0xB4, 0x38, 0xF0, 0x04])
        XCTAssertEqual(s.channelID, 19)
        XCTAssertEqual(s.rssi ?? 0, 100, accuracy: 0.01)
        XCTAssertEqual(s.region, 0)
    }

    func testFailedReplyThrows() {
        XCTAssertThrowsError(try BenshiStatus.parseReply([0x01]))
    }

    private func sampleChannel() -> BenshiChannel {
        BenshiChannel(channelID: 2, txModulation: 0, txFrequencyHz: 146_340_000, rxModulation: 0, rxFrequencyHz: 146_940_000,
                      txSubAudio: .ctcss(100.0), rxSubAudio: BenshiSubAudio.none, scan: false, txAtMaxPower: true, talkAround: false,
                      wideBandwidth: true, preDeEmphBypass: false, sign: false, txAtMedPower: false, txDisable: false,
                      fixedFrequency: false, fixedBandwidth: false, fixedTxPower: false, mute: false, name: "W1AW")
    }

    func testChannelEncodingVector() {
        let hex = sampleChannel().encoded().map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, "0208b8f8a008c2206027100000500057314157000000000000")
    }

    func testChannelRoundTrip() throws {
        let ch = sampleChannel()
        var r = BitReader(ch.encoded())
        let parsed = try BenshiChannel.parse(&r)
        XCTAssertEqual(parsed, ch)
    }

    func testSubAudioMapping() {
        XCTAssertEqual(BenshiSubAudio(raw: 0), BenshiSubAudio.none)
        XCTAssertEqual(BenshiSubAudio(raw: 23), .dcs(23))
        XCTAssertEqual(BenshiSubAudio(raw: 8850), .ctcss(88.5))
        XCTAssertEqual(BenshiSubAudio.ctcss(123.0).raw, 12300)
    }

    @MainActor
    func testProgrammingForRepeater() {
        let rep = Repeater(id: "t", source: .hearHam, callsign: "K1ABC", outputMHz: 442.1, inputMHz: 447.1,
                           uplinkTone: .ctcss(131.8), downlinkTone: nil, modes: ["FM"], city: "", county: "", state: "",
                           landmark: "", point: nil, details: "", use: "OPEN", operational: true, linkInfo: "", lastUpdated: nil)
        let c = sampleChannel().programmed(for: rep)
        XCTAssertEqual(c.rxFrequencyHz, 442_100_000)
        XCTAssertEqual(c.txFrequencyHz, 447_100_000)
        XCTAssertEqual(c.txSubAudio, .ctcss(131.8))
        XCTAssertEqual(c.rxSubAudio, BenshiSubAudio.none)
        XCTAssertEqual(c.name, "K1ABC")
        XCTAssertTrue(c.txAtMaxPower, "Power settings are preserved from the existing channel")
    }
}
