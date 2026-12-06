import Foundation

/// Everything about an entry except its id and dates. Serialized to JSON and
/// sealed as one blob, so CloudKit stores only ciphertext.
///
/// Decoding is deliberately forgiving (every field falls back to a default
/// when missing) because sealed entries outlive the app version that wrote
/// them: a field added next year must not make this year's entries unreadable.
struct EntryContent: Codable, Equatable {
    var text: String = ""
    var title: String?
    var tags: [String] = []
    var starred = false
    var pinned = false
    var isAllDay = false
    var metadata = EntryMetadata()
    var attachments: [Attachment] = []
    /// Set on entries brought in from another journal app.
    var source: ImportSource?

    init(text: String = "", title: String? = nil, tags: [String] = [], starred: Bool = false,
         pinned: Bool = false, isAllDay: Bool = false, metadata: EntryMetadata = EntryMetadata(),
         attachments: [Attachment] = [], source: ImportSource? = nil) {
        self.text = text
        self.title = title
        self.tags = tags
        self.starred = starred
        self.pinned = pinned
        self.isAllDay = isAllDay
        self.metadata = metadata
        self.attachments = attachments
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        starred = try c.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        isAllDay = try c.decodeIfPresent(Bool.self, forKey: .isAllDay) ?? false
        metadata = try c.decodeIfPresent(EntryMetadata.self, forKey: .metadata) ?? EntryMetadata()
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
        source = try c.decodeIfPresent(ImportSource.self, forKey: .source)
    }

    /// Nothing worth keeping: no words and no attachments.
    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (title ?? "").isEmpty
            && attachments.isEmpty
    }

    func attachments(of kind: Attachment.Kind) -> [Attachment] {
        attachments.filter { $0.kind == kind }
    }

    /// The text for a list row: whitespace collapsed, capped in length.
    func preview(maxLength: Int = 280) -> String {
        let collapsed = text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if collapsed.isEmpty {
            if let title, !title.isEmpty { return title }
            if let spoken = attachments.lazy.compactMap(\.transcript).first { return spoken }
        }
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength)) + "…"
    }
}

/// A file attached to an entry: a voice recording, photo, video, PDF or
/// anything else. The bytes are a separate sealed record (they can be large);
/// this is the description that travels with the entry.
struct Attachment: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case audio, photo, video, pdf, file
    }

    var id: UUID = UUID()
    var kind: Kind
    var createdAt: Date?
    /// Lowercased, without the dot: "m4a", "jpeg", "mov", "pdf".
    var fileExtension: String
    var filename: String?
    var title: String?
    var duration: TimeInterval?
    var width: Int?
    var height: Int?
    /// Audio only: nil until transcription finishes, or if it failed (the
    /// audio is kept either way and can be transcribed again).
    var transcript: String?
    var location: LocationInfo?

    init(id: UUID = UUID(), kind: Kind, createdAt: Date? = nil, fileExtension: String,
         filename: String? = nil, title: String? = nil, duration: TimeInterval? = nil,
         width: Int? = nil, height: Int? = nil, transcript: String? = nil, location: LocationInfo? = nil) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.fileExtension = fileExtension
        self.filename = filename
        self.title = title
        self.duration = duration
        self.width = width
        self.height = height
        self.transcript = transcript
        self.location = location
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .file
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        fileExtension = try c.decodeIfPresent(String.self, forKey: .fileExtension) ?? ""
        filename = try c.decodeIfPresent(String.self, forKey: .filename)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        transcript = try c.decodeIfPresent(String.self, forKey: .transcript)
        location = try c.decodeIfPresent(LocationInfo.self, forKey: .location)
    }

    /// Best-guess kind from a file extension.
    static func kind(forExtension ext: String) -> Kind {
        switch ext.lowercased() {
        case "m4a", "aac", "mp3", "wav", "caf", "aiff", "aif", "opus", "ogg": return .audio
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp": return .photo
        case "mov", "mp4", "m4v", "avi", "3gp": return .video
        case "pdf": return .pdf
        default: return .file
        }
    }
}

/// Where an imported entry came from. `raw` keeps the source's original
/// record verbatim, so nothing the source knew is lost even when this app
/// doesn't model a field yet; it can be re-read later without re-importing.
struct ImportSource: Codable, Equatable {
    var app: String
    var journal: String?
    var originalID: String?
    var importedAt: Date
    var raw: JSONValue?

    /// Identifies the same source entry across repeated imports.
    var dedupeKey: String? { originalID.map { "\(app)|\(journal ?? "")|\($0)" } }
}

/// Context captured when an entry was written (by this app, or by the app it
/// was imported from).
struct EntryMetadata: Codable, Equatable {
    var capturedAt: Date?
    var timeZoneID: String?
    var device: String?
    var deviceModel: String?
    var osName: String?
    var osVersion: String?
    var location: LocationInfo?
    var weather: WeatherInfo?
    var activity: ActivityInfo?
    var stateOfMind: StateOfMind?

    var timeZone: TimeZone { timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current }

    /// Morning / afternoon / … in the time zone the entry was written in.
    var dayPart: DayPart? {
        capturedAt.map { DayPart(date: $0, timeZone: timeZone) }
    }
}

struct LocationInfo: Codable, Equatable {
    var latitude: Double
    var longitude: Double
    /// Meters; negative when unknown.
    var horizontalAccuracy: Double = -1
    var placeName: String?
    var locality: String?
    var administrativeArea: String?
    var country: String?
    var timeZoneID: String?

    /// The most useful short label: the town, falling back to the place name.
    var shortLabel: String? { locality ?? placeName ?? administrativeArea }
}

struct WeatherInfo: Codable, Equatable {
    var temperatureCelsius: Double?
    var condition: String?
    var symbolName: String?
    /// 0…1.
    var humidity: Double?
    /// 0…1.
    var cloudCover: Double?
    var isDaylight: Bool?
    var pressureMillibars: Double?
    var windSpeedKPH: Double?
    var windBearingDegrees: Double?
    var visibilityKM: Double?
    var sunrise: Date?
    var sunset: Date?
    var moonPhase: Double?
    var serviceName: String?
}

struct ActivityInfo: Codable, Equatable {
    var name: String?
    var stepCount: Int?
}

/// Apple's State of Mind (HealthKit) as recorded in a journal entry.
struct StateOfMind: Codable, Equatable {
    /// -1 (very unpleasant) … 1 (very pleasant).
    var valence: Double?
    var labels: [String] = []
    var associations: [String] = []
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

/// Any JSON value, for keeping an import source's original record verbatim.
enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// From a `JSONSerialization` result.
    init(any value: Any) {
        switch value {
        case let n as NSNumber:
            // NSNumber bridges both Bool and numbers; tell them apart.
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
            else { self = .number(n.doubleValue) }
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map(JSONValue.init(any:)))
        case let o as [String: Any]: self = .object(o.mapValues(JSONValue.init(any:)))
        default: self = .null
        }
    }
}
