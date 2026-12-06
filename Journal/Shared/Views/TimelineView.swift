import SwiftUI
import SwiftData

/// Every entry, newest first, grouped by day. Search runs over decrypted text
/// in memory: there is no server-side index to search.
struct TimelineView: View {
    var selectedID: UUID? = nil
    let onSelect: (EntryRecord) -> Void

    @Environment(JournalStore.self) private var store
    @Query(sort: \EntryRecord.createdAt, order: .reverse) private var records: [EntryRecord]
    @State private var query = ""
    @State private var pendingDelete: EntryRecord?

    private struct Item: Identifiable {
        let record: EntryRecord
        let content: EntryContent?
        var id: UUID { record.entryID }
    }

    private struct DaySection: Identifiable {
        let day: Date
        var items: [Item]
        var id: Date { day }
    }

    private var sections: [DaySection] {
        let calendar = Calendar.current
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [DaySection] = []
        for record in records where record.sealedContent != nil {
            let content = store.content(of: record)
            if !needle.isEmpty {
                guard let content, matches(content, needle) else { continue }
            }
            let item = Item(record: record, content: content)
            let day = calendar.startOfDay(for: record.createdAt)
            if result.last?.day == day {
                result[result.count - 1].items.append(item)
            } else {
                result.append(DaySection(day: day, items: [item]))
            }
        }
        return result
    }

    private func matches(_ content: EntryContent, _ needle: String) -> Bool {
        if content.text.localizedStandardContains(needle) { return true }
        if let place = content.metadata.location?.shortLabel, place.localizedStandardContains(needle) { return true }
        if let title = content.title, title.localizedStandardContains(needle) { return true }
        if content.tags.contains(where: { $0.localizedStandardContains(needle) }) { return true }
        return content.attachments.contains { $0.transcript?.localizedStandardContains(needle) ?? false }
    }

    var body: some View {
        let sections = sections
        List {
            ForEach(sections) { section in
                Section(Self.title(for: section.day)) {
                    ForEach(section.items) { item in
                        Button { onSelect(item.record) } label: {
                            EntryRow(record: item.record, content: item.content)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(item.id == selectedID ? Color.accentColor.opacity(0.12) : nil)
                        .swipeActions {
                            Button("Delete", systemImage: "trash") { pendingDelete = item.record }
                                .tint(.red)
                        }
                        .contextMenu {
                            Button("Delete Entry", systemImage: "trash", role: .destructive) { pendingDelete = item.record }
                        }
                    }
                }
            }
        }
        .overlay {
            if records.isEmpty {
                ContentUnavailableView("No entries yet", systemImage: "book.closed",
                                       description: Text("Start writing. Everything saves as you type."))
            } else if sections.isEmpty && !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Search entries")
        .navigationTitle("Journal")
        .confirmationDialog("Delete this entry?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete Entry", role: .destructive) {
                if let record = pendingDelete { store.delete(record) }
                pendingDelete = nil
            }
        } message: {
            Text("This removes it from all your devices. It can't be undone.")
        }
    }

    static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        if calendar.isDate(day, equalTo: .now, toGranularity: .year) {
            return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        }
        return day.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }
}

struct EntryRow: View {
    let record: EntryRecord
    let content: EntryContent?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(record.createdAt.formatted(.dateTime.hour().minute()))
                if let place = content?.metadata.location?.shortLabel {
                    Text("·")
                    Text(place).lineLimit(1)
                }
                if let weather = content?.metadata.weather {
                    WeatherLabel(weather: weather)
                }
                Spacer(minLength: 0)
                if content?.starred == true {
                    Image(systemName: "star.fill").foregroundStyle(.yellow)
                }
                if !(content?.attachments(of: .photo).isEmpty ?? true) {
                    Image(systemName: "photo")
                }
                if !(content?.attachments(of: .audio).isEmpty ?? true) {
                    Image(systemName: "waveform")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let content {
                if let title = content.title, !title.isEmpty, !content.text.isEmpty {
                    Text(title)
                        .font(.system(.headline, design: .serif))
                        .lineLimit(1)
                }
                Text(content.preview())
                    .font(.system(.body, design: .serif))
                    .lineLimit(3)
            } else {
                Label("Locked: waiting for its key", systemImage: "lock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
