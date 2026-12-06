import XCTest
import CryptoKit

final class SealerTests: XCTestCase {
    func testRoundTrip() throws {
        let key = ContentKey()
        let sealed = try Sealer.sealData(Data("dear diary".utf8), with: key)
        let opened = try Sealer.openData(sealed, keyring: Keyring([key]))
        XCTAssertEqual(String(decoding: opened, as: UTF8.self), "dear diary")
    }

    func testCiphertextDoesNotContainPlaintext() throws {
        let sealed = try Sealer.sealData(Data("secret words".utf8), with: ContentKey())
        XCTAssertNil(sealed.range(of: Data("secret".utf8)))
    }

    func testTamperedCiphertextFails() throws {
        let key = ContentKey()
        var sealed = try Sealer.sealData(Data("hello".utf8), with: key)
        sealed[sealed.count - 1] ^= 0x01
        XCTAssertThrowsError(try Sealer.openData(sealed, keyring: Keyring([key])))
    }

    func testHeaderIsAuthenticated() throws {
        // Re-labeling a blob with another key id must not decrypt, even if the
        // attacker also holds that other key.
        let a = ContentKey(), b = ContentKey(key: ContentKey().key)
        var sealed = try Sealer.sealData(Data("hello".utf8), with: a)
        sealed.replaceSubrange(1..<17, with: b.id.bytes)
        XCTAssertThrowsError(try Sealer.openData(sealed, keyring: Keyring([a, b])))
    }

    func testUnknownKeyIsReported() throws {
        let key = ContentKey()
        let sealed = try Sealer.sealData(Data("x".utf8), with: key)
        XCTAssertThrowsError(try Sealer.openData(sealed, keyring: Keyring())) { error in
            XCTAssertEqual(error as? SealError, .unknownKey(key.id))
        }
    }

    func testValueRoundTrip() throws {
        let key = ContentKey()
        var content = EntryContent(text: "Walked to the river.")
        content.metadata.weather = WeatherInfo(temperatureCelsius: 4, condition: "Cloudy",
                                               symbolName: "cloud", humidity: 0.8,
                                               cloudCover: 0.9, isDaylight: true)
        let sealed = try Sealer.sealValue(content, with: key)
        let opened = try Sealer.openValue(EntryContent.self, from: sealed, keyring: Keyring([key]))
        XCTAssertEqual(opened, content)
    }
}

final class KeyringTests: XCTestCase {
    func testWritingKeyIsTheSameOnEveryDevice() {
        let a = ContentKey(), b = ContentKey()
        XCTAssertEqual(Keyring([a, b]).writingKey?.id, Keyring([b, a]).writingKey?.id)
    }

    func testRecoveryStringRoundTrip() throws {
        let key = ContentKey()
        let restored = try XCTUnwrap(ContentKey(recoveryString: key.recoveryString))
        XCTAssertEqual(restored.id, key.id)
        XCTAssertEqual(restored.rawKey, key.rawKey)
    }

    func testRecoveryStringRejectsGarbage() {
        XCTAssertNil(ContentKey(recoveryString: "jk1-nope"))
        XCTAssertNil(ContentKey(recoveryString: "hello"))
    }
}

final class EntryRulesTests: XCTestCase {
    func testContinuationWindow() {
        let now = Date()
        XCTAssertTrue(EntryRules.shouldContinue(lastEdited: now.addingTimeInterval(-60), now: now))
        XCTAssertFalse(EntryRules.shouldContinue(lastEdited: now.addingTimeInterval(-3600), now: now))
        XCTAssertFalse(EntryRules.shouldContinue(lastEdited: nil, now: now))
    }

    func testAppendingTranscript() {
        XCTAssertEqual(EntryRules.appending("spoken", to: ""), "spoken")
        XCTAssertEqual(EntryRules.appending("spoken", to: "typed  \n"), "typed\n\nspoken")
        XCTAssertEqual(EntryRules.appending("  ", to: "typed"), "typed")
    }

    func testEmptyEntry() {
        XCTAssertTrue(EntryContent(text: "  \n").isEmpty)
        XCTAssertFalse(EntryContent(text: "", attachments: [Attachment(kind: .audio, fileExtension: "m4a")]).isEmpty)
    }

    func testDayPartUsesTheEntrysTimeZone() throws {
        // 2026-01-01 12:00 UTC is 07:00 in New York and 21:00 in Tokyo.
        let date = Date(timeIntervalSince1970: 1_767_268_800)
        XCTAssertEqual(DayPart(date: date, timeZone: try XCTUnwrap(TimeZone(identifier: "America/New_York"))), .morning)
        XCTAssertEqual(DayPart(date: date, timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))), .night)
    }
}

final class SchemaEvolutionTests: XCTestCase {
    func testOldMinimalContentStillDecodes() throws {
        // An entry sealed by an earlier version, before most fields existed.
        let json = Data(#"{"text":"hello","metadata":{}}"#.utf8)
        let content = try JSONDecoder().decode(EntryContent.self, from: json)
        XCTAssertEqual(content.text, "hello")
        XCTAssertEqual(content.tags, [])
        XCTAssertFalse(content.starred)
    }

    func testUnknownAttachmentKindFallsBackToFile() throws {
        let json = Data(#"{"kind":"hologram","fileExtension":"holo"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Attachment.self, from: json).kind, .file)
    }

    func testJSONValueKeepsBooleansDistinctFromNumbers() {
        let value = JSONValue(any: ["starred": true, "count": 1] as [String: Any])
        XCTAssertEqual(value, .object(["starred": .bool(true), "count": .number(1)]))
    }
}

final class DayOneImporterTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dayone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("audios"), withIntermediateDirectories: true)
        try Data([0xFF, 0xD8]).write(to: folder.appendingPathComponent("photos/abc123.jpeg"))
        try Data([0x00]).write(to: folder.appendingPathComponent("audios/def456.m4a"))

        let journal: [String: Any] = [
            "metadata": ["version": "1.0"],
            "entries": [[
                "uuid": "E1",
                "creationDate": "2021-06-01T08:30:00Z",
                "modifiedDate": "2021-06-02T09:00:00Z",
                "timeZone": "Europe/Lisbon",
                "text": "# Lisbon\\.\n\n![](dayone-moment://P1)\n\nGreat day\\!\n\n![](dayone-moment:/audio/A1)",
                "starred": true,
                "isPinned": false,
                "tags": ["travel", "portugal"],
                "creationDevice": "Phone",
                "creationDeviceModel": "iPhone13,2",
                "creationOSName": "iOS",
                "creationOSVersion": "14.6",
                "location": ["latitude": 38.71, "longitude": -9.14, "localityName": "Lisbon",
                             "country": "Portugal", "placeName": "Alfama",
                             "region": ["center": ["latitude": 38.71, "longitude": -9.14], "radius": 75]],
                "weather": ["temperatureCelsius": 24.5, "conditionsDescription": "Sunny",
                            "relativeHumidity": 55, "pressureMB": 1015, "windSpeedKPH": 12,
                            "sunriseDate": "2021-06-01T05:12:00Z", "weatherServiceName": "Forecast.io"],
                "userActivity": ["activityName": "Walking", "stepCount": 18000],
                "photos": [["identifier": "P1", "md5": "abc123", "type": "jpeg", "width": 4032, "height": 3024, "orderInEntry": 0]],
                "audios": [["identifier": "A1", "md5": "def456", "format": "m4a", "duration": 42.5]],
                "videos": [["identifier": "V1", "md5": "missing789", "type": "mov"]],
            ]],
        ]
        try JSONSerialization.data(withJSONObject: journal).write(to: folder.appendingPathComponent("Travel.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testParsesEverything() throws {
        let entries = try DayOneImporter.parse(folder: folder)
        let entry = try XCTUnwrap(entries.first)
        let c = entry.content

        XCTAssertEqual(entry.createdAt, ISODate.parse("2021-06-01T08:30:00Z"))
        XCTAssertEqual(entry.modifiedAt, ISODate.parse("2021-06-02T09:00:00Z"))
        XCTAssertEqual(c.text, "# Lisbon.\n\nGreat day!")
        XCTAssertEqual(c.tags, ["travel", "portugal"])
        XCTAssertTrue(c.starred)
        XCTAssertEqual(c.metadata.timeZoneID, "Europe/Lisbon")
        XCTAssertEqual(c.metadata.deviceModel, "iPhone13,2")
        XCTAssertEqual(c.metadata.location?.locality, "Lisbon")
        XCTAssertEqual(c.metadata.location?.horizontalAccuracy, 75)
        XCTAssertEqual(c.metadata.weather?.temperatureCelsius, 24.5)
        XCTAssertEqual(c.metadata.weather?.humidity, 0.55)
        XCTAssertEqual(c.metadata.weather?.serviceName, "Forecast.io")
        XCTAssertEqual(c.metadata.activity?.stepCount, 18000)

        XCTAssertEqual(c.attachments.map(\.kind), [.photo, .audio])
        XCTAssertEqual(c.attachments[0].width, 4032)
        XCTAssertEqual(c.attachments[1].duration, 42.5)
        XCTAssertEqual(entry.files[c.attachments[0].id]?.lastPathComponent, "abc123.jpeg")
        XCTAssertEqual(entry.missingFiles, ["videos/missing789"])

        XCTAssertEqual(c.source?.app, "Day One")
        XCTAssertEqual(c.source?.journal, "Travel")
        XCTAssertEqual(c.source?.dedupeKey, "Day One|Travel|E1")
        guard case .object(let raw)? = c.source?.raw else { return XCTFail("raw record not kept") }
        XCTAssertNotNil(raw["weather"])
    }

    func testFolderWithoutJournalIsReported() {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertThrowsError(try DayOneImporter.parse(folder: empty))
    }
}

final class MarkdownImporterTests: XCTestCase {
    func testNoteWithImage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Attachments"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([0x89, 0x50]).write(to: folder.appendingPathComponent("Attachments/sky one.png"))
        try "# Sunday walk\n\nCold but bright.\n\n![](Attachments/sky%20one.png)\n".write(
            to: folder.appendingPathComponent("Sunday walk.md"), atomically: true, encoding: .utf8)

        let entry = try XCTUnwrap(MarkdownFolderImporter.parse(folder: folder, appName: "Apple Notes").first)
        XCTAssertEqual(entry.content.title, "Sunday walk")
        XCTAssertEqual(entry.content.text, "Cold but bright.")
        XCTAssertEqual(entry.content.attachments.map(\.kind), [.photo])
        XCTAssertEqual(entry.content.source?.dedupeKey, "Apple Notes|\(folder.lastPathComponent)|Sunday walk.md")
    }
}
