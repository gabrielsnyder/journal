import SwiftUI

extension Font {
    /// The writing face: a serif at a comfortable reading size that still
    /// follows Dynamic Type.
    static let journalBody = Font.system(.title3, design: .serif)
}

/// The page. Opens focused with the keyboard up, saves as you type.
/// `accessory` sits pinned to the bottom edge (above the keyboard on iPhone):
/// the iOS app puts the microphone there.
struct EditorView<Accessory: View>: View {
    @Bindable var session: EditorSession
    var onRetryClip: ((UUID) -> Void)? = nil
    @ViewBuilder var accessory: () -> Accessory

    @FocusState private var focused: Bool

    private static var prompts: [String] {
        [
            "What's on your mind?",
            "How are you, really?",
            "What happened today?",
            "What's been taking up space in your head?",
            "What are you looking forward to?",
            "What surprised you lately?",
            "Start anywhere.",
        ]
    }

    /// Stable per session, so the placeholder doesn't change while you look at it.
    private var prompt: String {
        let prompts = Self.prompts
        let seed = session.id.uuid.0
        return prompts[Int(seed) % prompts.count]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            EntryHeader(createdAt: session.createdAt, metadata: session.content.metadata)
                .padding(.horizontal, 20)
                .padding(.top, 8)

            if !session.content.clips.isEmpty {
                ClipStrip(clips: session.content.clips,
                          onRetry: onRetryClip,
                          onDelete: { session.deleteClip($0) })
                    .padding(.top, 8)
            }

            if session.isLocked {
                LockedNotice()
                    .padding(20)
                Spacer()
            } else {
                ZStack(alignment: .topLeading) {
                    if session.text.isEmpty {
                        Text(prompt)
                            .font(.journalBody)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $session.text)
                        .font(.journalBody)
                        .lineSpacing(6)
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                }
                .padding(.horizontal, 15)
            }

            if let error = session.saveError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
            }
        }
        .safeAreaInset(edge: .bottom) { accessory() }
        .task(id: session.id) {
            // A beat after appearing, or the keyboard request is ignored.
            try? await Task.sleep(for: .milliseconds(250))
            if !session.isLocked { focused = true }
        }
        .onDisappear { session.saveNow() }
    }
}

extension EditorView where Accessory == EmptyView {
    init(session: EditorSession) {
        self.init(session: session, onRetryClip: nil, accessory: { EmptyView() })
    }
}

/// Date, time, place and weather above the page, quietly.
struct EntryHeader: View {
    let createdAt: Date?
    let metadata: EntryMetadata

    var body: some View {
        let date = createdAt ?? .now
        VStack(alignment: .leading, spacing: 2) {
            Text(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                Text(date.formatted(.dateTime.hour().minute()))
                if let place = metadata.location?.shortLabel {
                    Text("·")
                    Text(place)
                }
                if let weather = metadata.weather {
                    Text("·")
                    Image(systemName: weather.symbolName)
                    Text(Formatting.temperature(weather.temperatureCelsius))
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LockedNotice: View {
    var body: some View {
        Label {
            Text("This entry was encrypted with a key this device doesn't have yet. It usually arrives through iCloud Keychain within a few minutes; you can also add your recovery key in Settings.")
        } icon: {
            Image(systemName: "lock")
        }
        .foregroundStyle(.secondary)
    }
}

/// The recordings attached to an entry, each playable.
struct ClipStrip: View {
    let clips: [ClipInfo]
    var onRetry: ((UUID) -> Void)?
    var onDelete: (UUID) -> Void

    @Environment(ClipPlayer.self) private var player
    @Environment(JournalStore.self) private var store
    @State private var pendingDelete: UUID?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(clips) { clip in
                    chip(for: clip)
                }
            }
            .padding(.horizontal, 20)
        }
        .confirmationDialog("Delete this recording?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete Recording", role: .destructive) {
                if let id = pendingDelete { onDelete(id) }
                pendingDelete = nil
            }
        } message: {
            Text("The audio is removed. Any transcribed text stays in the entry.")
        }
    }

    private func chip(for clip: ClipInfo) -> some View {
        HStack(spacing: 6) {
            Button {
                player.toggle(clipID: clip.id) { store.audioData(clipID: clip.id) }
            } label: {
                Image(systemName: player.playingID == clip.id ? "stop.fill" : "play.fill")
            }
            .buttonStyle(.plain)
            Text(Formatting.duration(clip.duration))
                .monospacedDigit()
            if clip.transcript == nil, let onRetry {
                Button("Transcribe") { onRetry(clip.id) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
            }
        }
        .font(.footnote)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary, in: Capsule())
        .contextMenu {
            Button("Delete Recording", systemImage: "trash", role: .destructive) { pendingDelete = clip.id }
        }
    }
}

enum Formatting {
    static func temperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
