import SwiftUI
import AVFoundation

/// Record → save audio → transcribe → append to the entry.
///
/// The audio is sealed and stored the moment recording stops, before
/// transcription starts, so a failed or interrupted transcription never costs
/// the recording; the clip just shows a "Transcribe" button to try again.
@Observable @MainActor
final class VoiceCapture {
    enum Phase: Equatable {
        case idle, recording, transcribing
    }

    private(set) var phase: Phase = .idle
    var message: String?
    let recorder = AudioRecorder()
    private let transcriber = Transcriber()

    func start() async {
        guard phase == .idle else { return }
        message = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Microphone access is off for Journal. Turn it on in Settings."
            return
        }
        do {
            _ = try recorder.start()
            phase = .recording
        } catch {
            message = error.localizedDescription
        }
    }

    func stop(into session: EditorSession) async {
        guard phase == .recording, let result = recorder.stop() else {
            phase = .idle
            return
        }
        let url = result.url, duration = result.duration
        defer { try? FileManager.default.removeItem(at: url) }
        guard duration >= 0.5, let audio = try? Data(contentsOf: url) else {
            phase = .idle
            return
        }
        guard let clipID = session.attachClip(audio: audio, duration: duration) else {
            message = "Couldn't save the recording."
            phase = .idle
            return
        }
        phase = .transcribing
        await transcribe(fileURL: url, clipID: clipID, session: session)
        phase = .idle
    }

    /// Transcribe a stored clip again (after an earlier failure).
    func retry(clipID: UUID, session: EditorSession, store: JournalStore) async {
        guard phase == .idle, let audio = store.audioData(clipID: clipID) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("retry-\(clipID).m4a")
        do { try audio.write(to: url) } catch { return }
        defer { try? FileManager.default.removeItem(at: url) }
        phase = .transcribing
        await transcribe(fileURL: url, clipID: clipID, session: session)
        phase = .idle
    }

    private func transcribe(fileURL: URL, clipID: UUID, session: EditorSession) async {
        do {
            let text = try await transcriber.transcribe(fileURL: fileURL)
            session.setTranscript(text, for: clipID, appendToText: true)
        } catch {
            message = error.localizedDescription
        }
    }
}

/// The bar pinned above the keyboard: a mic button, or the live recording
/// meter with a stop button.
struct VoiceControls: View {
    let voice: VoiceCapture
    let session: EditorSession

    var body: some View {
        VStack(spacing: 6) {
            if let message = voice.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture { voice.message = nil }
            }
            HStack(spacing: 12) {
                switch voice.phase {
                case .idle:
                    Spacer()
                    Button {
                        Task { await voice.start() }
                    } label: {
                        Image(systemName: "mic.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.glass)
                    .disabled(session.isLocked)
                    .accessibilityLabel("Record")
                case .recording:
                    LevelMeter(levels: voice.recorder.levels)
                        .frame(height: 28)
                    Text(Formatting.duration(voice.recorder.elapsed))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await voice.stop(into: session) }
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
                    .accessibilityLabel("Stop recording")
                case .transcribing:
                    ProgressView()
                    Text("Transcribing on this iPhone…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }
}

struct LevelMeter: View {
    let levels: [Float]

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 2) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(.red.opacity(0.8))
                        .frame(width: 3, height: max(3, CGFloat(level) * geo.size.height))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
    }
}
