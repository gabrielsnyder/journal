import Foundation

/// Everything about an entry except its creation date. Serialized to JSON and
/// sealed as one blob, so CloudKit stores only ciphertext.
struct EntryContent: Codable, Equatable {
    var text: String = ""
    var metadata = EntryMetadata()
    var clips: [ClipInfo] = []

    /// Nothing worth keeping: no words and no recordings.
    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && clips.isEmpty
    }

    /// The text for a list row: whitespace collapsed, capped in length.
    func preview(maxLength: Int = 280) -> String {
        let collapsed = text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if collapsed.isEmpty, let spoken = clips.first?.transcript { return spoken }
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength)) + "…"
    }
}

/// One voice recording attached to an entry. The audio itself is a separate
/// sealed record (it can be megabytes); this is the lightweight description.
struct ClipInfo: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var recordedAt: Date
    var duration: TimeInterval
    /// nil until transcription finishes (or if it failed: the audio is kept
    /// either way and can be transcribed again).
    var transcript: String?
}

/// Context captured passively when an entry is started.
struct EntryMetadata: Codable, Equatable {
    var capturedAt: Date?
    var timeZoneID: String?
    var device: String?
    var location: LocationInfo?
    var weather: WeatherInfo?

    var timeZone: TimeZone { timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current }

    /// Morning / afternoon / … in the time zone the entry was written in.
    var dayPart: DayPart? {
        capturedAt.map { DayPart(date: $0, timeZone: timeZone) }
    }
}

struct LocationInfo: Codable, Equatable {
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double
    var placeName: String?
    var locality: String?
    var administrativeArea: String?
    var country: String?

    /// The most useful short label: the town, falling back to the place name.
    var shortLabel: String? { locality ?? placeName ?? administrativeArea }
}

struct WeatherInfo: Codable, Equatable {
    var temperatureCelsius: Double
    var condition: String
    var symbolName: String
    var humidity: Double
    var cloudCover: Double
    var isDaylight: Bool
}

enum DayPart: String, Codable, CaseIterable {
    case lateNight, morning, afternoon, evening, night

    init(date: Date, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        switch calendar.component(.hour, from: date) {
        case 0..<5: self = .lateNight
        case 5..<12: self = .morning
        case 12..<17: self = .afternoon
        case 17..<21: self = .evening
        default: self = .night
        }
    }

    var label: String {
        switch self {
        case .lateNight: return "Late night"
        case .morning: return "Morning"
        case .afternoon: return "Afternoon"
        case .evening: return "Evening"
        case .night: return "Night"
        }
    }
}
