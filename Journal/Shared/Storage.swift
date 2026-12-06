import Foundation
import SwiftData
import Security
import CryptoKit
import Observation
import os

let appLog = Logger(subsystem: "com.gabrielsnyder.Journal", category: "journal")

// MARK: - Persisted records

/// What SwiftData stores and CloudKit syncs: an id, two dates, and ciphertext.
/// The creation date stays readable so the timeline can sort without
/// decrypting; everything else (text, place, weather, transcripts) is sealed.
///
/// CloudKit-backed SwiftData requires every property to be optional or have a
/// default, and allows no unique constraints.
@Model
final class EntryRecord {
    var entryID: UUID = UUID()
    var createdAt: Date = Date.now
    var modifiedAt: Date = Date.now
    var sealedContent: Data?

    init(createdAt: Date = .now) {
        self.entryID = UUID()
        self.createdAt = createdAt
        self.modifiedAt = createdAt
    }
}

/// One attachment's bytes (audio, photo, video, PDF…), sealed. Linked to its
/// entry by id rather than a SwiftData relationship to keep CloudKit sync
/// simple. External storage keeps large files out of the database file, and
/// CloudKit syncs them as assets.
@Model
final class AttachmentRecord {
    var attachmentID: UUID = UUID()
    var entryID: UUID = UUID()
    var createdAt: Date = Date.now
    @Attribute(.externalStorage) var sealedData: Data?

    init(attachmentID: UUID, entryID: UUID, sealedData: Data) {
        self.attachmentID = attachmentID
        self.entryID = entryID
        self.sealedData = sealedData
    }
}

// MARK: - Container

enum SyncMode {
    case iCloud, localOnly, inMemory

    var label: String {
        switch self {
        case .iCloud: return "iCloud (encrypted)"
        case .localOnly: return "This device only"
        case .inMemory: return "Temporary (not saved)"
        }
    }
}

enum JournalContainer {
    static let cloudKitContainerID = "iCloud.com.gabrielsnyder.Journal"

    /// iCloud if the app is signed for it; otherwise a local store, so an
    /// unsigned simulator build still works.
    static func make() -> (ModelContainer, SyncMode) {
        let schema = Schema([EntryRecord.self, AttachmentRecord.self])
        do {
            let config = ModelConfiguration(schema: schema, cloudKitDatabase: .private(cloudKitContainerID))
            return (try ModelContainer(for: schema, configurations: [config]), .iCloud)
        } catch {
            appLog.error("CloudKit store unavailable, falling back to local: \(error.localizedDescription, privacy: .public)")
        }
        do {
            let config = ModelConfiguration(schema: schema, cloudKitDatabase: .none)
            return (try ModelContainer(for: schema, configurations: [config]), .localOnly)
        } catch {
            appLog.fault("Local store unavailable: \(error.localizedDescription, privacy: .public)")
        }
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return (try! ModelContainer(for: schema, configurations: [config]), .inMemory)
    }
}

// MARK: - Keychain

enum KeyStoreError: LocalizedError {
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
            return "Keychain error: \(message)"
        }
    }
}

/// Content keys live in iCloud Keychain (synchronizable items), which Apple
/// end-to-end encrypts, so every device signed in to the same Apple Account
/// gets the key without it ever reaching CloudKit or any server of ours.
enum KeyStore {
    static let service = "com.gabrielsnyder.Journal.content-key"

    static func loadKeyring() throws -> Keyring {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecUseDataProtectionKeychain as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return Keyring() }
        guard status == errSecSuccess else { throw KeyStoreError.keychain(status) }

        var ring = Keyring()
        for item in result as? [[String: Any]] ?? [] {
            guard let account = item[kSecAttrAccount as String] as? String,
                  let id = UUID(uuidString: account),
                  let data = item[kSecValueData as String] as? Data,
                  data.count == 32 else { continue }
            ring.add(ContentKey(id: id, key: SymmetricKey(data: data)))
        }
        return ring
    }

    static func save(_ key: ContentKey) throws {
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.id.uuidString,
            kSecAttrLabel as String: "Journal encryption key",
            kSecValueData as String: key.rawKey,
            kSecAttrSynchronizable as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecUseDataProtectionKeychain as String: true,
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw KeyStoreError.keychain(status)
        }
    }

    static func loadOrCreateKeyring() throws -> Keyring {
        var ring = try loadKeyring()
        if ring.isEmpty {
            let key = ContentKey()
            try save(key)
            ring.add(key)
            appLog.info("Created a new content key")
        }
        return ring
    }
}

// MARK: - Store

enum StoreError: LocalizedError {
    case noKey, badRecoveryKey

    var errorDescription: String? {
        switch self {
        case .noKey: return "No encryption key is available, so nothing can be saved."
        case .badRecoveryKey: return "That isn't a valid recovery key."
        }
    }
}

/// Reads and writes entries, sealing on the way out and opening on the way in.
@Observable @MainActor
final class JournalStore {
    let container: ModelContainer
    let syncMode: SyncMode
    private(set) var keyring = Keyring()
    private(set) var keyProblem: String?

    private struct Cached {
        let sealed: Data
        let content: EntryContent?
    }

    /// Decrypted content by entry, invalidated when the ciphertext changes
    /// (an edit here or a sync from another device).
    @ObservationIgnored private var cache: [UUID: Cached] = [:]

    var context: ModelContext { container.mainContext }

    init(container: ModelContainer, syncMode: SyncMode) {
        self.container = container
        self.syncMode = syncMode
        reloadKeys()
    }

    func reloadKeys() {
        do {
            keyring = try KeyStore.loadOrCreateKeyring()
            keyProblem = nil
        } catch {
            keyProblem = error.localizedDescription
            appLog.error("Key load failed: \(error.localizedDescription, privacy: .public)")
        }
        cache.removeAll()
    }

    func importRecoveryKey(_ string: String) throws {
        guard let key = ContentKey(recoveryString: string) else { throw StoreError.badRecoveryKey }
        try KeyStore.save(key)
        reloadKeys()
    }

    // MARK: Entries

    /// The entry's content, or nil if it was sealed with a key this device
    /// doesn't have (yet: iCloud Keychain may still be syncing it).
    func content(of record: EntryRecord) -> EntryContent? {
        guard let sealed = record.sealedContent else { return EntryContent() }
        if let cached = cache[record.entryID], cached.sealed == sealed { return cached.content }
        let content = try? Sealer.openValue(EntryContent.self, from: sealed, keyring: keyring)
        cache[record.entryID] = Cached(sealed: sealed, content: content)
        return content
    }

    func newRecord(createdAt: Date = .now) -> EntryRecord {
        let record = EntryRecord(createdAt: createdAt)
        context.insert(record)
        return record
    }

    func save(_ content: EntryContent, to record: EntryRecord, modifiedAt: Date = .now) throws {
        guard let key = keyring.writingKey else { throw StoreError.noKey }
        let sealed = try Sealer.sealValue(content, with: key)
        record.sealedContent = sealed
        record.modifiedAt = modifiedAt
        cache[record.entryID] = Cached(sealed: sealed, content: content)
        try context.save()
    }

    func delete(_ record: EntryRecord) {
        for attachment in attachmentRecords(entryID: record.entryID) { context.delete(attachment) }
        cache[record.entryID] = nil
        context.delete(record)
        try? context.save()
    }

    func mostRecentRecord() -> EntryRecord? {
        var descriptor = FetchDescriptor<EntryRecord>(sortBy: [SortDescriptor(\.modifiedAt, order: .reverse)])
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Dedupe keys of every imported entry already in the journal, so running
    /// the same import twice doesn't duplicate anything.
    func importedSourceKeys() -> Set<String> {
        let records = (try? context.fetch(FetchDescriptor<EntryRecord>())) ?? []
        return Set(records.compactMap { content(of: $0)?.source?.dedupeKey })
    }

    // MARK: Attachments

    func addAttachment(_ data: Data, attachmentID: UUID, entryID: UUID, save: Bool = true) throws {
        guard let key = keyring.writingKey else { throw StoreError.noKey }
        let sealed = try Sealer.sealData(data, with: key)
        context.insert(AttachmentRecord(attachmentID: attachmentID, entryID: entryID, sealedData: sealed))
        if save { try context.save() }
    }

    func attachmentData(_ attachmentID: UUID) -> Data? {
        let target = attachmentID
        var descriptor = FetchDescriptor<AttachmentRecord>(predicate: #Predicate<AttachmentRecord> { $0.attachmentID == target })
        descriptor.fetchLimit = 1
        guard let sealed = (try? context.fetch(descriptor))?.first?.sealedData else { return nil }
        return try? Sealer.openData(sealed, keyring: keyring)
    }

    func deleteAttachment(_ attachmentID: UUID) {
        let target = attachmentID
        let descriptor = FetchDescriptor<AttachmentRecord>(predicate: #Predicate<AttachmentRecord> { $0.attachmentID == target })
        for record in (try? context.fetch(descriptor)) ?? [] { context.delete(record) }
        try? context.save()
    }

    private func attachmentRecords(entryID: UUID) -> [AttachmentRecord] {
        let target = entryID
        let descriptor = FetchDescriptor<AttachmentRecord>(predicate: #Predicate<AttachmentRecord> { $0.entryID == target })
        return (try? context.fetch(descriptor)) ?? []
    }
}
