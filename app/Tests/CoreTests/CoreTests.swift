import XCTest
@testable import Core

/// Build one fake Biome record with the fields the parser reads.
private func fakeRecord(_ unix: Double, _ app: String, begin: Bool) -> [UInt8] {
    let bits = (unix - appleEpoch).bitPattern
    let time = (0..<8).map { UInt8(truncatingIfNeeded: bits >> (8 * UInt64($0))) }
    return [0x10, 0x01, 0x18, begin ? 1 : 0, 0x21] + time + [0x32, UInt8(app.utf8.count)] + Array(app.utf8)
}

private let base = 1_700_000_000.0  // 2023-11-14 22:13:20 UTC

final class BiomeTests: XCTestCase {
    func testParseEventsReadsRecordsAfterHeader() {
        let data = Data(Array("SEGB".utf8) + [0, 0, 0]
            + fakeRecord(base, "com.apple.Safari", begin: true)
            + fakeRecord(base + 60, "com.apple.Safari", begin: false))
        let events = parseEvents(data)
        XCTAssertEqual(events.map(\.isBegin), [true, false])
        XCTAssertEqual(events.map(\.app), ["com.apple.Safari", "com.apple.Safari"])
        XCTAssertEqual(events[1].time - events[0].time, 60, accuracy: 0.001)
    }

    func testErrorMessageHidesHomeFolder() {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/x")
        let text = BiomeError.unreadable(url, "denied").description
        XCTAssertEqual(text, "Cannot read ~/Library/x: denied")
    }

    func testParseEventsRejectsOtherFilesAndBadNames() {
        XCTAssertTrue(parseEvents(Data(fakeRecord(base, "com.apple.Safari", begin: true))).isEmpty)
        let bad = Data(Array("SEGB".utf8) + fakeRecord(base, "not a bundle", begin: true))
        XCTAssertTrue(parseEvents(bad).isEmpty)
        let outOfRange = Data(Array("SEGB".utf8) + fakeRecord(1_000_000, "com.a.b", begin: true))
        XCTAssertTrue(parseEvents(outOfRange).isEmpty)
    }

    func testPairEventsDropsUnmatchedAndDuplicates() {
        let events = [
            Event(time: 10, app: "a.b", isBegin: true),
            Event(time: 10, app: "a.b", isBegin: true),  // duplicate
            Event(time: 40, app: "a.b", isBegin: false),
            Event(time: 50, app: "c.d", isBegin: false),  // end without begin
            Event(time: 60, app: "e.f", isBegin: true),  // begin without end
        ]
        let spans = pairEvents(events)
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans[0].app, "a.b")
        XCTAssertEqual(spans[0].end - spans[0].start, 30)
    }
}

final class PayloadTests: XCTestCase {
    func testDayText() {
        XCTAssertEqual(dayText(0), "1970-01-01")
        XCTAssertEqual(dayText(19_675), "2023-11-14")
        XCTAssertEqual(dayText(19_782), "2024-02-29")
    }

    func testSplitByHourCrossesMidnight() {
        // 23:30 to 00:30 in UTC+8 is 15:30 to 16:30 UTC.
        let day = 19_675.0 * 86_400
        let pieces = splitByHour(start: day + 15.5 * 3600, end: day + 16.5 * 3600, offset: 8 * 3600)
        XCTAssertEqual(pieces.map(\.day), ["2023-11-14", "2023-11-15"])
        XCTAssertEqual(pieces.map(\.hour), [23, 0])
        XCTAssertEqual(pieces.map(\.seconds), [1800, 1800])
    }

    func testSplitByDayKeepsStartAndEndSeconds() {
        // 23:30 to 00:30 in UTC+8: the first piece ends at midnight, the second starts there.
        let day = 19_675.0 * 86_400
        let pieces = splitByDay(start: day + 15.5 * 3600, end: day + 16.5 * 3600, offset: 8 * 3600)
        XCTAssertEqual(pieces.map(\.day), ["2023-11-14", "2023-11-15"])
        XCTAssertEqual(pieces.map(\.first), [84_600, 0])
        XCTAssertEqual(pieces.map(\.last), [86_400, 1_800])
    }

    func testPayloadNamesCategoriesAndExtra() {
        let sessions = [
            Session(app: "a.b", start: base, end: base + 120, device: "Mac"),
            Session(app: "c.d", start: base + 200, end: base + 260, device: "iPhone"),
            Session(app: "z.z", start: base + 300, end: base + 300, device: "Mac"),  // empty
        ]
        let payload = buildPayload(
            sessions: sessions,
            categories: ["a.b": "Social", "gone.app": "Games"],
            names: ["a.b": "Alpha"],
            deviceNames: ["iPhone": "My phone"]
        )
        XCTAssertEqual(payload["apps"] as? [String], ["a.b", "c.d"])
        XCTAssertEqual(payload["names"] as? [String], ["Alpha", "c.d"])
        XCTAssertEqual(payload["devices"] as? [String], ["Mac", "My phone"])
        XCTAssertEqual(payload["cats"] as? [String], ["Other", "Social"])
        XCTAssertEqual(payload["appCat"] as? [Int], [1, 0])
        let extra = payload["extra"] as? [String: [String: String]]
        XCTAssertEqual(extra?["cat"], ["gone.app": "Games"])
        let seconds = (payload["rows"] as? [[Any]])?.compactMap { $0[4] as? Int }.reduce(0, +)
        XCTAssertEqual(seconds, 180)
    }

    func testRenderReportEscapesNothingElseAndReplacesMarker() throws {
        let html = try renderReport(template: "<script>const D=__DATA__;</script>", payload: ["apps": ["a.b"]])
        XCTAssertEqual(html, "<script>const D={\"apps\":[\"a.b\"]};</script>")
    }

    func testRenderReportCannotCloseScriptBlock() throws {
        let html = try renderReport(template: "<script>const D=__DATA__;</script>", payload: ["names": ["</script><script>alert(1)</script>"]])
        XCTAssertEqual(html.components(separatedBy: "</script>").count, 2)  // only the template's own end tag
    }
}

final class UpdateTests: XCTestCase {
    func testIsNewerComparesNumbersNotText() {
        XCTAssertTrue(isNewer("v0.2.0", than: "0.1.0"))
        XCTAssertTrue(isNewer("0.10.0", than: "0.9.0"))  // 10 is higher than 9
        XCTAssertTrue(isNewer("1.0", than: "0.9.9"))
        XCTAssertFalse(isNewer("v0.1.0", than: "0.1.0"))
        XCTAssertFalse(isNewer("0.1", than: "0.1.0"))  // missing part counts as 0
        XCTAssertFalse(isNewer("0.1.0", than: "0.2.0"))
    }
}

final class MapTests: XCTestCase {
    private func temp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    }

    func testAddMissingKeysKeepsValuesAndLayout() throws {
        let url = temp()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{\n \"b.b\": \"Bee\"\n}".utf8).write(to: url)
        XCTAssertEqual(try addMissingKeys(url, seen: ["a.a", "b.b"]), 1)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                       "{\n \"a.a\": \"\",\n \"b.b\": \"Bee\"\n}")
        XCTAssertEqual(try addMissingKeys(url, seen: ["a.a"]), 0)
    }

    func testCreatesMissingFileAndSkipsEmptyValues() throws {
        let url = temp()
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try addMissingKeys(url, seen: ["x.y"]), 1)
        XCTAssertTrue(loadMap(url).isEmpty)  // empty value counts as not set
    }

    func testSetMapValueSavesAndClears() throws {
        let url = temp()
        defer { try? FileManager.default.removeItem(at: url) }
        try setMapValue(url, key: "b.b", value: "Bee")
        try setMapValue(url, key: "a.a", value: "Ay")
        XCTAssertEqual(loadMap(url), ["a.a": "Ay", "b.b": "Bee"])
        try setMapValue(url, key: "a.a", value: "")  // cleared: the key stays, the value is empty
        XCTAssertEqual(loadMap(url), ["b.b": "Bee"])
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                       "{\n \"a.a\": \"\",\n \"b.b\": \"Bee\"\n}")
    }

    func testServiceRejectsUnknownTab() {
        let dir = FileManager.default.temporaryDirectory
        let service = ReportService(stream: dir, syncDB: dir, dataDir: dir, template: dir, defaultCategories: dir, defaultAppNames: dir)
        XCTAssertThrowsError(try service.save(tab: "zzz", key: "a", value: "b"))
    }
}
