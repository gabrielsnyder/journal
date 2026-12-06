import Foundation
import AVFoundation
import UIKit
import Observation

enum RecorderError: LocalizedError {
    case microphoneUnavailable

    var errorDescription: String? { "The microphone isn't available right now." }
}

/// Records the microphone to an AAC file.
///
/// Adapted from Transcribe's recorder, keeping the parts that earned their
/// place there: `AVAudioEngine` with interruption and route-change recovery,
/// and elapsed time measured from bytes actually written, so a stalled capture
/// shows a frozen clock instead of an inflated one. The live ticker and chunked
/// transcription are dropped: journal clips are short, and a file pass over a
/// finished clip takes seconds.
@Observable @MainActor
final class AudioRecorder {
    private(set) var isRecording = false
    private(set) var level: Float = 0
    private(set) var levels: [Float] = []
    private(set) var elapsed: TimeInterval = 0
    private(set) var wasInterrupted = false

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var sink: CaptureSink?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var outputURL: URL?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    private let maxLevels = 60

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated { self?.handleInterruption(typeRaw: typeRaw, optionRaw: optionRaw) }
        })
        // The engine stops itself when the hardware reconfigures (route change,
        // screen lock) and sends no interruption for it.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
                                            object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartIfStalled(reason: "configuration change") }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartIfStalled(reason: "foreground") }
        })
    }

    /// Start recording to a new temporary file and return its URL.
    func start() throws -> URL {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw RecorderError.microphoneUnavailable }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clip-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let sink = CaptureSink(file: file)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            sink.process(buffer)
        }
        engine.prepare()
        try engine.start()

        self.sink = sink
        outputURL = url
        elapsed = 0
        level = 0
        levels = []
        wasInterrupted = false
        isRecording = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        return url
    }

    /// Stop and return the finished file and its true duration.
    func stop() -> (url: URL, duration: TimeInterval)? {
        guard isRecording, let url = outputURL else { return nil }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        timer?.invalidate()
        timer = nil

        var duration = sink?.seconds ?? 0
        sink = nil   // releases the writer so the file is finalized
        if let readback = try? AVAudioFile(forReading: url), readback.fileFormat.sampleRate > 0 {
            duration = Double(readback.length) / readback.fileFormat.sampleRate
        }

        isRecording = false
        outputURL = nil
        level = 0
        levels = []
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return (url, duration)
    }

    func cancel() {
        if let result = stop() { try? FileManager.default.removeItem(at: result.url) }
    }

    private func tick() {
        guard let sink else { return }
        level = sink.level
        elapsed = sink.seconds
        levels.append(level)
        if levels.count > maxLevels { levels.removeFirst(levels.count - maxLevels) }
    }

    private func handleInterruption(typeRaw: UInt?, optionRaw: UInt?) {
        guard isRecording, let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            wasInterrupted = true
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionRaw ?? 0)
            if options.contains(.shouldResume) { restartIfStalled(reason: "interruption") }
        @unknown default:
            break
        }
    }

    private func restartIfStalled(reason: String) {
        guard isRecording, !engine.isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            engine.prepare()
            try engine.start()
            appLog.info("Recorder restarted after \(reason, privacy: .public)")
        } catch {
            appLog.error("Recorder restart failed after \(reason, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Audio-thread side: writes buffers to the file and meters them. Touched from
/// the realtime thread and the main actor, so state is lock-guarded.
private final class CaptureSink: @unchecked Sendable {
    private let file: AVAudioFile
    private let lock = NSLock()
    private var _level: Float = 0
    private var _seconds: TimeInterval = 0

    init(file: AVAudioFile) { self.file = file }

    var level: Float { lock.withLock { _level } }
    var seconds: TimeInterval { lock.withLock { _seconds } }

    func process(_ buffer: AVAudioPCMBuffer) {
        do {
            try file.write(from: buffer)
        } catch {
            appLog.error("Audio write failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        let level = Self.meter(buffer)
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        lock.withLock { _level = level; _seconds = seconds }
    }

    /// RMS → dB → 0…1 with a -60 dB floor.
    static func meter(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let samples = channels[0]
        var sum: Float = 0
        for i in 0..<frames { sum += samples[i] * samples[i] }
        let rms = sqrtf(sum / Float(frames))
        let db = 20 * log10f(max(rms, 1e-7))
        return max(0, min(1, (db + 60) / 60))
    }
}
