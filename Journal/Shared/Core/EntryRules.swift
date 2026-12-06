import Foundation

/// Small decisions about entries, kept free of UI so they can be tested.
enum EntryRules {
    /// Reopening the app within this window continues the entry you were
    /// writing; after it, you get a fresh page.
    static let continuationWindow: TimeInterval = 10 * 60

    static func shouldContinue(lastEdited: Date?, now: Date) -> Bool {
        guard let lastEdited else { return false }
        return now.timeIntervalSince(lastEdited) < continuationWindow
    }

    /// Append a transcript to typed text as a new paragraph, or as the start of
    /// the entry if nothing has been typed yet.
    static func appending(_ addition: String, to text: String) -> String {
        let addition = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addition.isEmpty else { return text }
        let base = text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return base.isEmpty ? addition : base + "\n\n" + addition
    }
}
