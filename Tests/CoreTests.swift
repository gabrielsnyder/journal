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
        XCTAssertFalse(EntryContent(text: "", clips: [ClipInfo(recordedAt: .now, duration: 3)]).isEmpty)
    }

    func testDayPartUsesTheEntrysTimeZone() throws {
        // 2026-01-01 12:00 UTC is 07:00 in New York and 21:00 in Tokyo.
        let date = Date(timeIntervalSince1970: 1_767_268_800)
        XCTAssertEqual(DayPart(date: date, timeZone: try XCTUnwrap(TimeZone(identifier: "America/New_York"))), .morning)
        XCTAssertEqual(DayPart(date: date, timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))), .night)
    }
}
