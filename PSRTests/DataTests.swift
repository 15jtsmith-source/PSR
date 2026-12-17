import XCTest
@testable import PSR

@MainActor
final class DataTests: XCTestCase {
    // MARK: Tones & repeaters

    func testToneParsing() {
        XCTAssertEqual(ToneSquelch.parse("100.0"), .ctcss(100.0))
        XCTAssertNil(ToneSquelch.parse("0.00"))
        XCTAssertNil(ToneSquelch.parse(""))
        XCTAssertEqual(ToneSquelch.parse("D023"), .dcs(code: 23, inverted: false))
        XCTAssertEqual(ToneSquelch.parse("D754I"), .dcs(code: 754, inverted: true))
        XCTAssertEqual(ToneSquelch.parse("D023N"), .dcs(code: 23, inverted: false))
        XCTAssertEqual(ToneSquelch.ctcss(88.5).display, "88.5 Hz")
        XCTAssertEqual(ToneSquelch.dcs(code: 23, inverted: false).display, "D023N")
    }

    func testHearHamRecord() throws {
        let json = """
        [{"id":1,"callsign":"ve7rhs","latitude":49.26973,"longitude":-123.24992,"city":"Vancouver, BC Canada",
          "group":"IRLP","internet_node":"1000","mode":"FM","encode":"100.0","decode":"0.00",
          "frequency":145270000,"offset":-600000,"description":"Club repeater","power":"unknown","operational":1,"restriction":""}]
        """
        let list = try HearHamDirectory.parse(Data(json.utf8))
        XCTAssertEqual(list.count, 1)
        let r = list[0]
        XCTAssertEqual(r.callsign, "VE7RHS")
        XCTAssertEqual(r.outputMHz, 145.27, accuracy: 0.00001)
        XCTAssertEqual(r.inputMHz, 144.67, accuracy: 0.00001)
        XCTAssertEqual(r.offsetDirection, .minus)
        XCTAssertEqual(r.uplinkTone, .ctcss(100.0))
        XCTAssertNil(r.downlinkTone)
        XCTAssertEqual(r.city, "Vancouver")
        XCTAssertEqual(r.state, "BC")
        XCTAssertEqual(r.band, .twoMeters)
        XCTAssertEqual(r.operational, true)
        XCTAssertEqual(r.linkInfo, "IRLP node 1000")
        XCTAssertTrue(r.matches("145.27"))
        XCTAssertTrue(r.matches("ve7rhs"))
    }

    func testHearHamToleratesStringNumbers() throws {
        let json = #"[{"id":"7","callsign":"W1AW","latitude":"41.71","longitude":"-72.72","frequency":"146940000","offset":"-600000","encode":"","decode":"","mode":"FM","city":"Newington, CT"}]"#
        let r = try XCTUnwrap(HearHamDirectory.parse(Data(json.utf8)).first)
        XCTAssertEqual(r.id, "hh-7")
        XCTAssertEqual(r.outputMHz, 146.94, accuracy: 0.00001)
        XCTAssertNotNil(r.point)
    }

    func testRepeaterBookRecord() throws {
        let json = """
        {"State ID":"09","Rptr ID":"123","Frequency":"146.94000","Input Freq":"146.34000","PL":"110.9","TSQ":"",
         "Nearest City":"Newington","Landmark":"","County":"Hartford","State":"Connecticut","Country":"United States",
         "Lat":"41.7","Long":"-72.7","Callsign":"W1AW","Use":"OPEN","Operational Status":"On-air",
         "FM Analog":"Yes","DMR":"No","EchoLink Node":"12345","Notes":"","Last Update":"2025-01-01"}
        """
        let obj = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
        let r = try XCTUnwrap(RepeaterBookClient.repeater(from: obj))
        XCTAssertEqual(r.id, "rb-09-123")
        XCTAssertEqual(r.offsetDirection, .minus)
        XCTAssertEqual(r.uplinkTone, .ctcss(110.9))
        XCTAssertEqual(r.modes, ["FM"])
        XCTAssertEqual(r.linkInfo, "EchoLink 12345")
        XCTAssertEqual(r.operational, true)
        XCTAssertEqual(RepeaterBookClient.stateFIPS["CT"], "09")
    }

    func testBands() {
        XCTAssertEqual(HamBand.classify(mhz: 146.52), .twoMeters)
        XCTAssertEqual(HamBand.classify(mhz: 442.0), .seventyCm)
        XCTAssertEqual(HamBand.classify(mhz: 462.6), .gmrs)
        XCTAssertEqual(HamBand.classify(mhz: 224.5), .oneTwentyFive)
    }

    func testQueryClassification() {
        XCTAssertEqual(RepeaterService.QueryKind.classify("02134"), .zip("02134"))
        XCTAssertEqual(RepeaterService.QueryKind.classify("146.94"), .frequency(146.94))
        XCTAssertEqual(RepeaterService.QueryKind.classify("w1aw"), .callsign("W1AW"))
        XCTAssertEqual(RepeaterService.QueryKind.classify("KD2ABC"), .callsign("KD2ABC"))
        XCTAssertEqual(RepeaterService.QueryKind.classify("Fairfax County"), .place("Fairfax County"))
    }

    // MARK: Streams

    func testPlaylistParsing() {
        let pls = "[playlist]\nNumberOfEntries=1\nFile1=http://example.org:8000/stream\nTitle1=Fire\n"
        XCTAssertEqual(StreamResolver.parsePlaylist(pls)?.absoluteString, "http://example.org:8000/stream")
        let m3u = "#EXTM3U\n#EXTINF:-1,Dispatch\nhttps://example.org/live.mp3\n"
        XCTAssertEqual(StreamResolver.parsePlaylist(m3u)?.absoluteString, "https://example.org/live.mp3")
        XCTAssertNil(StreamResolver.parsePlaylist("#EXTM3U\n"))
    }

    // MARK: NWS alerts

    func testNWSAlertDecoding() throws {
        let json = """
        {"type":"FeatureCollection","features":[
          {"id":"a1","type":"Feature",
           "geometry":{"type":"Polygon","coordinates":[[[-97.1,35.2],[-97.0,35.2],[-97.0,35.3],[-97.1,35.2]]]},
           "properties":{"id":"urn:oid:1","areaDesc":"Cleveland, OK","geocode":{"SAME":["040027"],"UGC":["OKC027"]},
             "affectedZones":["https://api.weather.gov/zones/county/OKC027"],
             "sent":"2026-05-01T18:00:00-05:00","effective":"2026-05-01T18:00:00-05:00","onset":null,
             "expires":"2099-05-01T18:45:00-05:00","ends":"2099-05-01T18:45:00-05:00",
             "status":"Actual","messageType":"Alert","category":"Met","severity":"Extreme","certainty":"Observed",
             "urgency":"Immediate","event":"Tornado Warning","senderName":"NWS Norman OK",
             "headline":"Tornado Warning issued","description":"A confirmed tornado...","instruction":"TAKE COVER NOW!","response":"Shelter"}},
          {"id":"a2","type":"Feature","geometry":null,
           "properties":{"id":"urn:oid:2","areaDesc":"Fairfax","status":"Actual","messageType":"Alert",
             "severity":"Severe","event":"Evacuation Immediate","affectedZones":[]}}
        ]}
        """
        let collection = try JSONDecoder().decode(NWSAlertCollection.self, from: Data(json.utf8))
        let alerts = collection.features.map(EmergencyAlert.init(nws:))
        XCTAssertEqual(alerts.count, 2)
        let tornado = alerts[0]
        XCTAssertEqual(tornado.kind, .tornado)
        XCTAssertEqual(tornado.severity, .extreme)
        XCTAssertEqual(tornado.polygons.first?.count, 4)
        XCTAssertEqual(tornado.polygons.first?.first?.latitude ?? 0, 35.2, accuracy: 0.0001)
        XCTAssertEqual(tornado.sameCodes, ["040027"])
        XCTAssertNotNil(tornado.sent)
        XCTAssertFalse(tornado.isExpired)
        XCTAssertEqual(alerts[1].kind, .evacuation)
        XCTAssertTrue(alerts[1].polygons.isEmpty)
    }

    func testMultiPolygonZone() throws {
        let json = #"{"geometry":{"type":"MultiPolygon","coordinates":[[[[-80,25],[-80.1,25],[-80,25.1],[-80,25]]],[[[-81,26],[-81.1,26],[-81,26.1],[-81,26]]]]}}"#
        let zone = try JSONDecoder().decode(NWSZoneFeature.self, from: Data(json.utf8))
        XCTAssertEqual(zone.geometry?.polygons.count, 2)
    }

    func testAlertClassification() {
        XCTAssertEqual(AlertKind.classify(event: "Severe Thunderstorm Warning"), .severeThunderstorm)
        XCTAssertEqual(AlertKind.classify(event: "Flash Flood Warning"), .flashFlood)
        XCTAssertEqual(AlertKind.classify(event: "Winter Storm Watch"), .winter)
        XCTAssertEqual(AlertKind.classify(event: "Hurricane Warning"), .tropical)
        XCTAssertEqual(AlertKind.classify(event: "Shelter In Place Warning"), .evacuation)
        XCTAssertEqual(AlertKind.classify(event: "Law Enforcement Warning"), .lawEnforcement)
        XCTAssertEqual(AlertKind.classify(event: "Child Abduction Emergency"), .childAbduction)
        XCTAssertEqual(AlertKind.classify(event: "Civil Danger Warning"), .civilEmergency)
    }

    // MARK: Settings

    func testSettingsDecodeWithMissingKeys() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"callsign":"KD2ABC"}"#.utf8))
        XCTAssertEqual(s.callsign, "KD2ABC")
        XCTAssertTrue(s.hasValidCallsign)
        XCTAssertEqual(s.maxTransmitSeconds, 120)
        XCTAssertFalse(s.licenseAcknowledged)
        XCTAssertEqual(s.dashboardSections, DashboardSection.allCases)
    }

    func testCallsignValidation() {
        var s = AppSettings()
        s.callsign = "N0CALL"; XCTAssertTrue(s.hasValidCallsign)
        s.callsign = "HELLO"; XCTAssertFalse(s.hasValidCallsign)
        s.callsign = "K1-AB"; XCTAssertFalse(s.hasValidCallsign)
    }

    func testPTTBlockedWithoutConnection() {
        let radio = RadioController()
        XCTAssertEqual(radio.pttBlockReason(), .notConnected)
        XCTAssertFalse(radio.isTransmitting)
    }
}
