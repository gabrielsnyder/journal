import Foundation
import CryptoKit

/// A 256-bit content key and the id it is filed under in the keychain.
struct ContentKey {
    let id: UUID
    let key: SymmetricKey

    init(id: UUID = UUID(), key: SymmetricKey = SymmetricKey(size: .bits256)) {
        self.id = id
        self.key = key
    }

    var rawKey: Data { key.withUnsafeBytes { Data($0) } }

    // MARK: Recovery string

    /// `jk1-` + base64url(id ‖ key). Everything needed to read the journal on a
    /// device that has lost iCloud Keychain; meant for a password manager.
    var recoveryString: String {
        "jk1-" + Base64URL.encode(id.bytes + rawKey)
    }

    init?(recoveryString: String) {
        let trimmed = recoveryString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("jk1-"),
              let data = Base64URL.decode(String(trimmed.dropFirst(4))),
              data.count == 48 else { return nil }
        let bytes = [UInt8](data)
        guard let id = UUID(bytes: Array(bytes[0..<16])) else { return nil }
        self.init(id: id, key: SymmetricKey(data: Data(bytes[16..<48])))
    }
}

/// Every content key this device knows about.
///
/// Normally there is exactly one. Two devices that both start fresh before
/// iCloud Keychain has synced will each generate a key; both end up in the
/// keyring once sync catches up, and old entries stay readable because each
/// sealed blob names the key that sealed it.
struct Keyring {
    private(set) var keys: [UUID: SymmetricKey] = [:]

    init(_ list: [ContentKey] = []) {
        for k in list { add(k) }
    }

    mutating func add(_ key: ContentKey) { keys[key.id] = key.key }

    var isEmpty: Bool { keys.isEmpty }
    var count: Int { keys.count }

    func key(for id: UUID) -> SymmetricKey? { keys[id] }

    /// All keys, in a stable order.
    var all: [ContentKey] {
        keys.keys.sorted { $0.uuidString < $1.uuidString }
            .map { ContentKey(id: $0, key: keys[$0]!) }
    }

    /// The key new data is sealed with. Every device picks the same one (the
    /// lowest id), so a keyring that briefly forked converges on one key.
    var writingKey: ContentKey? { all.first }
}

enum SealError: Error, Equatable {
    case malformed
    case unsupportedVersion(UInt8)
    case unknownKey(UUID)
}

/// Authenticated encryption for everything that leaves the device.
///
/// Format: `[version: 1 byte][key id: 16 bytes][AES-GCM combined: nonce ‖ ciphertext ‖ tag]`.
/// The 17-byte header is bound as additional authenticated data, so it can't be
/// swapped onto another blob without failing authentication.
enum Sealer {
    static let version: UInt8 = 1
    static let headerLength = 17
    private static let gcmOverhead = 12 + 16

    static func sealData(_ plaintext: Data, with key: ContentKey) throws -> Data {
        let header = Data([version]) + key.id.bytes
        let box = try AES.GCM.seal(plaintext, using: key.key, authenticating: header)
        guard let combined = box.combined else { throw SealError.malformed }
        return header + combined
    }

    static func keyID(of sealed: Data) throws -> UUID {
        let bytes = [UInt8](sealed)
        guard bytes.count >= headerLength + gcmOverhead else { throw SealError.malformed }
        guard bytes[0] == version else { throw SealError.unsupportedVersion(bytes[0]) }
        guard let id = UUID(bytes: Array(bytes[1..<headerLength])) else { throw SealError.malformed }
        return id
    }

    static func openData(_ sealed: Data, keyring: Keyring) throws -> Data {
        let id = try keyID(of: sealed)
        guard let key = keyring.key(for: id) else { throw SealError.unknownKey(id) }
        let bytes = [UInt8](sealed)
        let header = Data(bytes[0..<headerLength])
        let box = try AES.GCM.SealedBox(combined: Data(bytes[headerLength...]))
        return try AES.GCM.open(box, using: key, authenticating: header)
    }

    static func sealValue<T: Encodable>(_ value: T, with key: ContentKey) throws -> Data {
        try sealData(JSONEncoder().encode(value), with: key)
    }

    static func openValue<T: Decodable>(_ type: T.Type, from sealed: Data, keyring: Keyring) throws -> T {
        try JSONDecoder().decode(type, from: openData(sealed, keyring: keyring))
    }
}

// MARK: - Helpers

extension UUID {
    var bytes: Data { withUnsafeBytes(of: uuid) { Data($0) } }

    init?(bytes: [UInt8]) {
        guard bytes.count == 16 else { return nil }
        let raw = bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        self.init(uuid: raw)
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        var s = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}
