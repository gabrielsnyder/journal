import Foundation

/// One entry read from another app's export, ready to be sealed and stored.
struct ImportedEntry {
    var createdAt: Date
    var modifiedAt: Date
    var content: EntryContent
    /// Attachment id → the file in the export that holds its bytes.
    var files: [UUID: URL] = [:]
    /// Media the entry referenced but the export didn't contain.
    var missingFiles: [String] = []
}

enum ImportError: LocalizedError, Equatable {
    case nothingFound(String)

    var errorDescription: String? {
        switch self {
        case .nothingFound(let detail): return detail
        }
    }
}

// MARK: - Day One

/// Day One's "JSON" export: an unzipped folder holding one `<Journal>.json`
/// per journal, plus `photos/`, `audios/`, `videos/` and `pdfs/` with files
/// named by MD5 hash.
///
/// Every field Day One records is carried over: text, dates, time zone, tags,
/// starred, pinned, all-day, location, weather, activity, device, and every
/// media type. The original JSON record is also kept verbatim (`source.raw`).
enum DayOneImporter {
    static let appName = "Day One"

    static func parse(folder: URL) throws -> [ImportedEntry] {
        let fm = FileManager.default
        let jsonFiles = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var result: [ImportedEntry] = []
        var sawJournal = false
        let media = MediaIndex(root: folder)
        for file in jsonFiles {
            guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
                  let entries = root["entries"] as? [[String: Any]] else { continue }
            sawJournal = true
            let journal = file.deletingPathExtension().lastPathComponent
            for raw in entries {
                if let entry = parseEntry(raw, journal: journal, media: media) { result.append(entry) }
            }
        }
        guard sawJournal else {
            throw ImportError.nothingFound("No Day One journal (a .json file with entries) was found in that folder. Export from Day One as JSON, unzip it, and choose the unzipped folder.")
        }
        return result
    }

    static func parseEntry(_ e: [String: Any], journal: String?, media: MediaIndex) -> ImportedEntry? {
        guard let created = date(e["creationDate"]) else { return nil }
        let modified = date(e["modifiedDate"]) ?? created

        var content = EntryContent()
        content.text = cleanText(e["text"] as? String ?? "")
        content.tags = e["tags"] as? [String] ?? []
        content.starred = e["starred"] as? Bool ?? false
        content.pinned = e["isPinned"] as? Bool ?? false
        content.isAllDay = e["isAllDay"] as? Bool ?? false

        var meta = EntryMetadata()
        meta.capturedAt = created
        meta.timeZoneID = e["timeZone"] as? String
        meta.device = e["creationDevice"] as? String
        meta.deviceModel = e["creationDeviceModel"] as? String ?? e["creationDeviceType"] as? String
        meta.osName = e["creationOSName"] as? String
        meta.osVersion = e["creationOSVersion"] as? String
        meta.location = location(e["location"])
        meta.weather = weather(e["weather"])
        if let activity = e["userActivity"] as? [String: Any] {
            meta.activity = ActivityInfo(name: activity["activityName"] as? String,
                                         stepCount: (activity["stepCount"] as? NSNumber)?.intValue)
        }
        content.metadata = meta

        content.source = ImportSource(app: appName, journal: journal,
                                      originalID: e["uuid"] as? String,
                                      importedAt: .now, raw: JSONValue(any: e))

        var imported = ImportedEntry(createdAt: created, modifiedAt: modified, content: content)

        let groups: [(key: String, folder: String, kind: Attachment.Kind, extKey: String?, fallbackExt: String)] = [
            ("photos", "photos", .photo, "type", "jpeg"),
            ("audios", "audios", .audio, "format", "m4a"),
            ("videos", "videos", .video, "type", "mov"),
            ("pdfAttachments", "pdfs", .pdf, nil, "pdf"),
        ]
        for group in groups {
            let items = (e[group.key] as? [[String: Any]] ?? [])
                .sorted { ($0["orderInEntry"] as? Int ?? 0) < ($1["orderInEntry"] as? Int ?? 0) }
            for item in items {
                guard let md5 = item["md5"] as? String else { continue }
                let declaredExt = group.extKey.flatMap { item[$0] as? String }
                guard let file = media.file(md5: md5, folder: group.folder) else {
                    imported.missingFiles.append("\(group.folder)/\(md5)")
                    continue
                }
                let ext = file.pathExtension.isEmpty ? (declaredExt ?? group.fallbackExt) : file.pathExtension.lowercased()
                let attachment = Attachment(
                    kind: group.kind,
                    createdAt: date(item["date"]),
                    fileExtension: ext,
                    filename: item["filename"] as? String ?? item["pdfName"] as? String,
                    title: item["title"] as? String,
                    duration: (item["duration"] as? NSNumber)?.doubleValue,
                    width: (item["width"] as? NSNumber)?.intValue,
                    height: (item["height"] as? NSNumber)?.intValue,
                    transcript: item["transcription"] as? String,
                    location: location(item["location"]))
                imported.content.attachments.append(attachment)
                imported.files[attachment.id] = file
            }
        }
        return imported
    }

    /// Day One stores Markdown, escapes punctuation with backslashes, and
    /// embeds media as `![](dayone-moment://…)`. Media become attachments,
    /// so the embeds are removed; the original text survives in `source.raw`.
    static func cleanText(_ text: String) -> String {
        var s = text.replacingOccurrences(of: #"!\[[^\]]*\]\(dayone-moment:[^)]*\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\\([\\`*_{}\[\]()#+\-.!>|~])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Media files by folder and MD5, listed once per folder (an export can
    /// hold thousands of photos).
    final class MediaIndex {
        private let root: URL
        private var folders: [String: [String: URL]] = [:]

        init(root: URL) { self.root = root }

        func file(md5: String, folder: String) -> URL? {
            if folders[folder] == nil {
                let files = (try? FileManager.default.contentsOfDirectory(
                    at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)) ?? []
                var index: [String: URL] = [:]
                for f in files { index[f.deletingPathExtension().lastPathComponent.lowercased()] = f }
                folders[folder] = index
            }
            return folders[folder]?[md5.lowercased()]
        }
    }

    private static func location(_ any: Any?) -> LocationInfo? {
        guard let l = any as? [String: Any] else { return nil }
        let region = l["region"] as? [String: Any]
        let center = region?["center"] as? [String: Any]
        guard let lat = (l["latitude"] as? NSNumber ?? center?["latitude"] as? NSNumber)?.doubleValue,
              let lon = (l["longitude"] as? NSNumber ?? center?["longitude"] as? NSNumber)?.doubleValue else { return nil }
        return LocationInfo(latitude: lat, longitude: lon,
                            horizontalAccuracy: (region?["radius"] as? NSNumber)?.doubleValue ?? -1,
                            placeName: l["placeName"] as? String,
                            locality: l["localityName"] as? String,
                            administrativeArea: l["administrativeArea"] as? String,
                            country: l["country"] as? String,
                            timeZoneID: l["timeZoneName"] as? String)
    }

    private static func weather(_ any: Any?) -> WeatherInfo? {
        guard let w = any as? [String: Any] else { return nil }
        func num(_ key: String) -> Double? { (w[key] as? NSNumber)?.doubleValue }
        let humidity = num("relativeHumidity").map { $0 > 1 ? $0 / 100 : $0 }
        return WeatherInfo(temperatureCelsius: num("temperatureCelsius"),
                           condition: w["conditionsDescription"] as? String,
                           symbolName: nil,
                           humidity: humidity,
                           cloudCover: nil,
                           isDaylight: nil,
                           pressureMillibars: num("pressureMB"),
                           windSpeedKPH: num("windSpeedKPH"),
                           windBearingDegrees: num("windBearing"),
                           visibilityKM: num("visibilityKM"),
                           sunrise: date(w["sunriseDate"]),
                           sunset: date(w["sunsetDate"]),
                           moonPhase: num("moonPhase"),
                           serviceName: w["weatherServiceName"] as? String)
    }

    static func date(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        return ISODate.parse(s)
    }
}

enum ISODate {
    static func parse(_ s: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let d = plain.date(from: s) { return d }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: s)
    }
}

// MARK: - Markdown and text folders (Apple Notes, and anything else)

/// A folder of Markdown or plain-text files, one entry per file. This is the
/// shape of Apple Notes' "Export as Markdown" (macOS 26 / iOS 26): the note's
/// text in a `.md` file, with images saved beside it and linked relatively.
///
/// Dates come from the file system (creation, then modification), since the
/// exports don't record them anywhere else. Relative links to media become
/// attachments.
enum MarkdownFolderImporter {
    static let textExtensions: Set<String> = ["md", "markdown", "txt", "text"]

    static func parse(folder: URL, appName: String) throws -> [ImportedEntry] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .isRegularFileKey]
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: keys,
                                         options: [.skipsHiddenFiles]) else {
            throw ImportError.nothingFound("That folder couldn't be read.")
        }
        var result: [ImportedEntry] = []
        for case let file as URL in walker where textExtensions.contains(file.pathExtension.lowercased()) {
            guard let raw = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let values = try? file.resourceValues(forKeys: Set(keys))
            let modified = values?.contentModificationDate ?? .now
            let created = min(values?.creationDate ?? modified, modified)
            // Resolve both sides the same way (/var vs /private/var on macOS).
            let rootPath = folder.resolvingSymlinksInPath().path
            let filePath = file.resolvingSymlinksInPath().path
            let relativePath = filePath.hasPrefix(rootPath)
                ? String(filePath.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                : file.lastPathComponent
            result.append(entry(text: raw, file: file, title: file.deletingPathExtension().lastPathComponent,
                                created: created, modified: modified, appName: appName,
                                journal: folder.lastPathComponent, originalID: relativePath))
        }
        guard !result.isEmpty else {
            throw ImportError.nothingFound("No Markdown or text files were found in that folder.")
        }
        return result.sorted { $0.createdAt < $1.createdAt }
    }

    static func entry(text raw: String, file: URL, title: String, created: Date, modified: Date,
                      appName: String, journal: String?, originalID: String) -> ImportedEntry {
        var content = EntryContent()
        content.title = title
        content.metadata.capturedAt = created
        content.source = ImportSource(app: appName, journal: journal, originalID: originalID,
                                      importedAt: .now, raw: .string(raw))
        var imported = ImportedEntry(createdAt: created, modifiedAt: modified, content: content)

        // Relative media links: ![alt](path) and [label](path) pointing at files.
        let pattern = try! NSRegularExpression(pattern: #"!?\[([^\]]*)\]\(([^)\s]+)\)"#)
        let ns = raw as NSString
        var text = raw
        for match in pattern.matches(in: raw, range: NSRange(location: 0, length: ns.length)).reversed() {
            let target = ns.substring(with: match.range(at: 2))
            guard !target.contains("://"),
                  let decoded = target.removingPercentEncoding else { continue }
            let mediaURL = file.deletingLastPathComponent().appendingPathComponent(decoded)
            let ext = mediaURL.pathExtension.lowercased()
            guard !textExtensions.contains(ext), FileManager.default.fileExists(atPath: mediaURL.path) else {
                if !ext.isEmpty, !textExtensions.contains(ext) { imported.missingFiles.append(decoded) }
                continue
            }
            let attachment = Attachment(kind: Attachment.kind(forExtension: ext), fileExtension: ext,
                                        filename: mediaURL.lastPathComponent)
            imported.content.attachments.insert(attachment, at: 0)
            imported.files[attachment.id] = mediaURL
            text = (text as NSString).replacingCharacters(in: match.range, with: "")
        }

        // Drop a leading heading that just repeats the title.
        var lines = text.components(separatedBy: "\n")
        if let first = lines.first?.trimmingCharacters(in: .whitespaces),
           first.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) == title {
            lines.removeFirst()
        }
        imported.content.text = lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return imported
    }
}
