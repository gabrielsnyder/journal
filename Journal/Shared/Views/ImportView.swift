import SwiftUI
import UniformTypeIdentifiers

enum ImportFormat: String, CaseIterable, Identifiable {
    case dayOne, appleNotes, markdown

    var id: String { rawValue }

    var name: String {
        switch self {
        case .dayOne: return "Day One"
        case .appleNotes: return "Apple Notes"
        case .markdown: return "Markdown or Text Files"
        }
    }

    var instructions: String {
        switch self {
        case .dayOne:
            return "In Day One, choose Export → JSON, with media included. Unzip the file (tap it in Files), then choose the unzipped folder here. Every field comes across: text, dates and time zone, tags, starred and pinned, location, weather, activity, photos, audio, video and PDFs."
        case .appleNotes:
            return "On a Mac with macOS 26, select the notes (⌘A in a folder) and choose File → Export as → Markdown into a new folder, then choose that folder here. Each note becomes an entry dated by its file, with its images attached."
        case .markdown:
            return "Choose a folder of .md or .txt files. Each file becomes an entry, dated by when the file was created; linked images and audio are attached."
        }
    }
}

/// Imports run in two stages: parse the export off the main thread, then seal
/// and store entries one at a time so memory stays flat even with thousands
/// of photos. Entries already imported (same source and original id) are
/// skipped, so an import can be safely re-run.
@Observable @MainActor
final class ImportRunner {
    private(set) var isRunning = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var summary: String?

    func run(format: ImportFormat, folder: URL, store: JournalStore) async {
        guard !isRunning else { return }
        isRunning = true
        summary = nil
        done = 0
        total = 0
        defer { isRunning = false }

        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let parsed: [ImportedEntry]
        do {
            parsed = try await Task.detached(priority: .userInitiated) {
                switch format {
                case .dayOne: return try DayOneImporter.parse(folder: folder)
                case .appleNotes: return try MarkdownFolderImporter.parse(folder: folder, appName: "Apple Notes")
                case .markdown: return try MarkdownFolderImporter.parse(folder: folder, appName: "Markdown")
                }
            }.value
        } catch {
            summary = error.localizedDescription
            return
        }

        total = parsed.count
        let existing = store.importedSourceKeys()
        var imported = 0, skipped = 0, failed = 0, missingMedia = 0

        for entry in parsed {
            defer { done += 1 }
            if let key = entry.content.source?.dedupeKey, existing.contains(key) {
                skipped += 1
                continue
            }
            missingMedia += entry.missingFiles.count
            let record = store.newRecord(createdAt: entry.createdAt)
            var content = entry.content
            var stored: [Attachment] = []
            for attachment in content.attachments {
                guard let file = entry.files[attachment.id], let data = try? Data(contentsOf: file) else {
                    missingMedia += 1
                    continue
                }
                do {
                    try store.addAttachment(data, attachmentID: attachment.id, entryID: record.entryID, save: false)
                    stored.append(attachment)
                } catch {
                    missingMedia += 1
                }
            }
            content.attachments = stored
            do {
                try store.save(content, to: record, modifiedAt: entry.modifiedAt)
                imported += 1
            } catch {
                store.delete(record)
                failed += 1
            }
            await Task.yield()
        }

        var parts = ["Imported \(imported) of \(parsed.count) entries."]
        if skipped > 0 { parts.append("\(skipped) were already here.") }
        if failed > 0 { parts.append("\(failed) couldn't be saved.") }
        if missingMedia > 0 { parts.append("\(missingMedia) media files were missing from the export.") }
        summary = parts.joined(separator: " ")
    }
}

struct ImportView: View {
    @Environment(JournalStore.self) private var store
    @State private var format: ImportFormat = .dayOne
    @State private var runner = ImportRunner()
    @State private var choosingFolder = false

    var body: some View {
        Form {
            Section {
                Picker("Import from", selection: $format) {
                    ForEach(ImportFormat.allCases) { Text($0.name).tag($0) }
                }
                Text(format.instructions)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Choose Folder…") { choosingFolder = true }
                    .disabled(runner.isRunning)
                if runner.isRunning {
                    if runner.total > 0 {
                        ProgressView(value: Double(runner.done), total: Double(runner.total)) {
                            Text("Importing \(runner.done) of \(runner.total)…")
                        }
                    } else {
                        ProgressView("Reading export…")
                    }
                }
                if let summary = runner.summary {
                    Text(summary)
                }
            } footer: {
                Text("Imported entries are encrypted like everything else. The original record from the other app is kept inside each entry, so nothing it recorded is lost.")
            }

            Section {
                Text("Apple Journal exports aren't supported yet: their format isn't documented, so support is being built from a sample export.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Import")
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            Task { await runner.run(format: format, folder: folder, store: store) }
        }
    }
}
