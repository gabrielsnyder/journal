import Foundation
import AVFoundation
import Observation

/// The app's long-lived objects, shared by every window (and, on the Mac, by
/// the quick-capture panel).
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let store: JournalStore
    let metadata = MetadataCapture()
    let player = ClipPlayer()

    private init() {
        let (container, mode) = JournalContainer.make()
        store = JournalStore(container: container, syncMode: mode)
    }

    func newSession(for record: EntryRecord? = nil) -> EditorSession {
        EditorSession(store: store, metadata: metadata, record: record)
    }

    /// Continue the most recent entry if it was touched within the window,
    /// otherwise start a fresh page.
    func continuingSession() -> EditorSession {
        if let recent = store.mostRecentRecord(),
           EntryRules.shouldContinue(lastEdited: recent.modifiedAt, now: .now) {
            return newSession(for: recent)
        }
        return newSession()
    }
}

/// Plays one clip at a time from decrypted audio held in memory.
@Observable @MainActor
final class ClipPlayer {
    private(set) var playingID: UUID?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private let delegate = PlayerDelegate()

    init() {
        delegate.onFinish = { [weak self] in self?.stop() }
    }

    func toggle(clipID: UUID, data: () -> Data?) {
        if playingID == clipID { stop(); return }
        stop()
        guard let audio = data() else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        do {
            let player = try AVAudioPlayer(data: audio)
            player.delegate = delegate
            player.play()
            self.player = player
            playingID = clipID
        } catch {
            appLog.error("Playback failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
    }
}

private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate {
    var onFinish: (@MainActor () -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let onFinish = onFinish
        Task { @MainActor in onFinish?() }
    }
}
