import Foundation
import Speech
import AVFoundation

enum TranscriptionError: LocalizedError {
    case notAuthorized
    case noSpeechDetected

    var errorDescription: String? {
        switch self {
        case .notAuthorized: return "Speech recognition is off for Journal. Turn it on in Settings."
        case .noSpeechDetected: return "No speech was detected in that recording."
        }
    }
}

/// On-device transcription with iOS 26 `SpeechAnalyzer` / `SpeechTranscriber`,
/// the same file pass Transcribe relies on. No network: audio never leaves the
/// phone to be transcribed.
struct Transcriber {
    var locale: Locale = .current

    func transcribe(fileURL: URL) async throws -> String {
        try await ensureAuthorized()

        let transcriber = SpeechTranscriber(locale: locale,
                                            transcriptionOptions: [],
                                            reportingOptions: [],
                                            attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let collector = Task { () throws -> [String] in
            var parts: [String] = []
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { parts.append(text) }
            }
            return parts
        }

        let audioFile = try AVAudioFile(forReading: fileURL)
        if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
            try await analyzer.finalizeAndFinish(through: lastSample)
        } else {
            await analyzer.cancelAndFinishNow()
        }

        let parts = try await collector.value
        guard !parts.isEmpty else { throw TranscriptionError.noSpeechDetected }
        return parts.joined(separator: " ")
    }

    private func ensureAuthorized() async throws {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return
        case .notDetermined:
            let granted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
            if !granted { throw TranscriptionError.notAuthorized }
        default:
            throw TranscriptionError.notAuthorized
        }
    }
}
