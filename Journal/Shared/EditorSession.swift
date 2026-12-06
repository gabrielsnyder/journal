import Foundation
import Observation

/// The entry currently open in an editor.
///
/// A new session has no record: nothing is written until the first keystroke
/// (or recording), so opening the app and closing it again leaves no blank
/// entry behind. The first change creates the record and starts capturing
/// place and weather in the background; typing is never blocked on it.
@Observable @MainActor
final class EditorSession: Identifiable {
    let id = UUID()
    private(set) var record: EntryRecord?
    private(set) var content: EntryContent
    /// True when the entry was sealed with a key this device lacks. It is shown
    /// read-only and never saved, so it can't be overwritten with a blank.
    private(set) var isLocked = false
    private(set) var saveError: String?

    @ObservationIgnored private let store: JournalStore
    @ObservationIgnored private let metadata: MetadataCapture
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var metadataStarted = false

    init(store: JournalStore, metadata: MetadataCapture, record: EntryRecord? = nil) {
        self.store = store
        self.metadata = metadata
        self.record = record
        if let record {
            if let content = store.content(of: record) {
                self.content = content
            } else {
                self.content = EntryContent()
                self.isLocked = true
            }
        } else {
            self.content = EntryContent()
        }
    }

    var text: String {
        get { content.text }
        set {
            guard !isLocked, newValue != content.text else { return }
            content.text = newValue
            beginIfNeeded()
            scheduleSave()
        }
    }

    var lastEdited: Date? { record?.modifiedAt }
    var createdAt: Date? { record?.createdAt }

    // MARK: Saving

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard let record, !isLocked else { return }
        do {
            try store.save(content, to: record)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
            appLog.error("Save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Leave this entry. One that ended up empty is deleted rather than kept
    /// as a blank row in the timeline.
    func finish() {
        saveNow()
        if let record, !isLocked, content.isEmpty {
            store.delete(record)
            self.record = nil
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func beginIfNeeded() {
        guard record == nil else { return }
        let now = Date.now
        record = store.newRecord(createdAt: now)
        content.metadata.capturedAt = now
        content.metadata.timeZoneID = TimeZone.current.identifier
        content.metadata.device = DeviceInfo.name
        startMetadataCapture()
    }

    private func startMetadataCapture() {
        guard !metadataStarted else { return }
        metadataStarted = true
        Task { [weak self] in
            guard let capture = self?.metadata else { return }
            let result = await capture.capture()
            guard let self else { return }
            self.content.metadata.location = result.location
            self.content.metadata.weather = result.weather
            self.saveNow()
        }
    }

    // MARK: Attachments

    /// Store a recording's audio right away (before transcription, so the
    /// audio survives even if transcribing fails or the app is killed).
    func attachAudio(_ audio: Data, duration: TimeInterval) -> UUID? {
        guard !isLocked else { return nil }
        beginIfNeeded()
        guard let record else { return nil }
        let attachment = Attachment(kind: .audio, createdAt: .now, fileExtension: "m4a", duration: duration)
        do {
            try store.addAttachment(audio, attachmentID: attachment.id, entryID: record.entryID)
        } catch {
            saveError = error.localizedDescription
            return nil
        }
        content.attachments.append(attachment)
        saveNow()
        return attachment.id
    }

    func setTranscript(_ transcript: String, for attachmentID: UUID, appendToText: Bool) {
        guard let index = content.attachments.firstIndex(where: { $0.id == attachmentID }) else { return }
        content.attachments[index].transcript = transcript
        if appendToText { content.text = EntryRules.appending(transcript, to: content.text) }
        saveNow()
    }

    func deleteAttachment(_ attachmentID: UUID) {
        content.attachments.removeAll { $0.id == attachmentID }
        store.deleteAttachment(attachmentID)
        saveNow()
    }
}

enum DeviceInfo {
    static var name: String {
        #if os(iOS)
        return "iPhone"
        #else
        return "Mac"
        #endif
    }
}
