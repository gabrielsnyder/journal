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

            if let title = session.content.title, !title.isEmpty {
                Text(title)
                    .font(.system(.title2, design: .serif).weight(.semibold))
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
            }
            if !session.content.tags.isEmpty {
                Text(session.content.tags.map { "#" + $0 }.joined(separator: " "))
                    .font(.footnote)
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 20)
                    .padding(.top, 2)
            }

            if !session.content.attachments.isEmpty {
                AttachmentStrip(attachments: session.content.attachments,
                                onRetryTranscript: onRetryClip,
                                onDelete: { session.deleteAttachment($0) })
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
                    WeatherLabel(weather: weather)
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

/// Compact "· ☁️ 4°" label; tolerates imported weather with partial fields.
struct WeatherLabel: View {
    let weather: WeatherInfo

    var body: some View {
        if weather.temperatureCelsius != nil || weather.condition != nil {
            Text("·")
            Image(systemName: weather.symbolName ?? "thermometer.medium")
            if let celsius = weather.temperatureCelsius {
                Text(Formatting.temperature(celsius))
            } else if let condition = weather.condition {
                Text(condition)
            }
        }
    }
}

/// An entry's attachments in a horizontal strip: photo thumbnails, playable
/// audio, and labeled chips for video, PDF and other files.
struct AttachmentStrip: View {
    let attachments: [Attachment]
    var onRetryTranscript: ((UUID) -> Void)?
    var onDelete: (UUID) -> Void

    @Environment(ClipPlayer.self) private var player
    @Environment(JournalStore.self) private var store
    @State private var pendingDelete: UUID?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    item(for: attachment)
                        .contextMenu {
                            Button("Delete Attachment", systemImage: "trash", role: .destructive) {
                                pendingDelete = attachment.id
                            }
                        }
                }
            }
            .padding(.horizontal, 20)
        }
        .confirmationDialog("Delete this attachment?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let id = pendingDelete { onDelete(id) }
                pendingDelete = nil
            }
        } message: {
            Text("The file is removed from all your devices. Any transcribed text stays in the entry.")
        }
    }

    @ViewBuilder
    private func item(for attachment: Attachment) -> some View {
        switch attachment.kind {
        case .photo:
            PhotoThumbnail(attachmentID: attachment.id)
        case .audio:
            audioChip(attachment)
        case .video:
            chip(icon: "video", label: attachment.duration.map(Formatting.duration) ?? "Video")
        case .pdf:
            chip(icon: "doc.richtext", label: attachment.filename ?? "PDF")
        case .file:
            chip(icon: "doc", label: attachment.filename ?? attachment.fileExtension.uppercased())
        }
    }

    private func audioChip(_ attachment: Attachment) -> some View {
        HStack(spacing: 6) {
            Button {
                player.toggle(clipID: attachment.id) { store.attachmentData(attachment.id) }
            } label: {
                Image(systemName: player.playingID == attachment.id ? "stop.fill" : "play.fill")
            }
            .buttonStyle(.plain)
            Text(attachment.duration.map(Formatting.duration) ?? attachment.title ?? "Audio")
                .monospacedDigit()
            if attachment.transcript == nil, let onRetryTranscript {
                Button("Transcribe") { onRetryTranscript(attachment.id) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
            }
        }
        .font(.footnote)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary, in: Capsule())
    }

    private func chip(icon: String, label: String) -> some View {
        Label(label, systemImage: icon)
            .lineLimit(1)
            .font(.footnote)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary, in: Capsule())
    }
}

/// Decrypts and decodes a photo off the main thread's critical path, once.
struct PhotoThumbnail: View {
    let attachmentID: UUID
    @Environment(JournalStore.self) private var store
    @State private var image: Image?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            if let image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: attachmentID) {
            guard image == nil, let data = store.attachmentData(attachmentID) else { return }
            image = await Task.detached(priority: .userInitiated) { PlatformImage.thumbnail(from: data) }.value
        }
    }
}

#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
extension UIImage {
    static func thumbnail(from data: Data) -> Image? {
        guard let image = UIImage(data: data),
              let thumb = image.preparingThumbnail(of: CGSize(width: 216, height: 216)) else { return nil }
        return Image(uiImage: thumb)
    }
}
#else
import AppKit
typealias PlatformImage = NSImage
extension NSImage {
    static func thumbnail(from data: Data) -> Image? {
        NSImage(data: data).map { Image(nsImage: $0) }
    }
}
#endif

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
