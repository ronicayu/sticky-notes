import AppKit

/// `[[Some Note]]` links.
///
/// The styler turns the target into a `stickynotes-wiki:` URL so it can ride
/// the normal `.link` attribute. Resolution happens at click time, because
/// what a target points at changes as notes are created and renamed.
enum WikiLink {
    static let scheme = "stickynotes-wiki"

    static func url(for target: String) -> URL? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = ""
        components.queryItems = [URLQueryItem(name: "target", value: trimmed)]
        return components.url
    }

    /// The note name a wiki URL points at, or nil if this isn't one.
    static func target(of url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "target" })?.value
    }

    /// Obsidian's own URL scheme, used when the target isn't one of our notes
    /// but the user has a vault that might contain it.
    static func obsidianURL(vaultPath: String, target: String) -> URL? {
        let vaultName = (vaultPath as NSString).lastPathComponent
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "vault", value: vaultName),
            URLQueryItem(name: "file", value: target)
        ]
        return components.url
    }

    /// The names a note can be linked by: its title, or its first line when it has none, then its aliases.
    static func names(of note: Note) -> [String] {
        let summary = NoteSearch.summary(of: note).trimmingCharacters(in: .whitespacesAndNewlines)
        return (summary.isEmpty ? [] : [summary]) + note.aliases
    }

    /// Every name the notes can be linked by, without repeats, for the list that opens after `[[`.
    static func completionNames(in notes: [Note]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for name in notes.flatMap(names(of:)) where seen.insert(name.lowercased()).inserted { result.append(name) }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The names that start with, or hold, what has been typed, those that start with it first.
    static func matches(for typed: String, in names: [String], limit: Int = 30) -> [String] {
        func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let wanted = fold(typed.trimmingCharacters(in: .whitespaces))
        guard !wanted.isEmpty else { return Array(names.prefix(limit)) }
        let starting = names.filter { fold($0).hasPrefix(wanted) }
        let holding = names.filter { !fold($0).hasPrefix(wanted) && fold($0).contains(wanted) }
        return Array((starting + holding).prefix(limit))
    }

    /// Find the note a target names. Titles and then aliases are matched case-insensitively,
    /// and a note with no title falls back to its first line — which is what
    /// the panel and switcher display as its name too.
    static func resolve(_ target: String, in notes: [Note]) -> Note? {
        let wanted = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }

        if let exact = notes.first(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
        }) {
            return exact
        }
        if let alias = notes.first(where: {
            $0.aliases.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted }
        }) {
            return alias
        }
        return notes.first(where: { NoteSearch.summary(of: $0).lowercased() == wanted })
    }
}
