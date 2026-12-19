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

    /// A name offered after `[[`, and the text that goes between the brackets when it is picked.
    struct Candidate: Equatable {
        let name: String
        let insertion: String
        init(name: String, insertion: String? = nil) {
            self.name = name
            self.insertion = insertion ?? WikiLink.safeTarget(name)
        }
    }

    /// `text` as the part of a link that names a note: Obsidian reads `#` as a heading, `^` as
    /// a block and `|` as the start of the shown text, and `[` and `]` as the link's own edges.
    static func safeTarget(_ text: String) -> String {
        let cleaned = text.map { "#^|[]".contains($0) ? " " : $0 }.map(String.init).joined()
        return cleaned.split(whereSeparator: { $0 == " " || $0 == "\n" }).joined(separator: " ")
    }

    /// Every name the notes can be linked by, without repeats, for the list that opens after `[[`.
    /// An alias is written `[[Title|alias]]`: the link names the note by its title and reads as
    /// the alias. `resolve` cuts the target at the bar.
    static func completionCandidates(in notes: [Note]) -> [Candidate] {
        var seen = Set<String>()
        var result: [Candidate] = []
        for note in notes {
            let summary = NoteSearch.summary(of: note).trimmingCharacters(in: .whitespacesAndNewlines)
            let title = safeTarget(summary)
            if !summary.isEmpty, seen.insert(summary.lowercased()).inserted { result.append(Candidate(name: summary)) }
            for alias in note.aliases where seen.insert(alias.lowercased()).inserted {
                let shown = safeTarget(alias)
                let insertion = title.isEmpty || title.lowercased() == shown.lowercased() ? shown : "\(title)|\(shown)"
                result.append(Candidate(name: alias, insertion: insertion))
            }
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The candidates whose names start with, or hold, what has been typed, those that start with it first.
    static func matches(for typed: String, in candidates: [Candidate], limit: Int = 30) -> [Candidate] {
        func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let wanted = fold(typed.trimmingCharacters(in: .whitespaces))
        guard !wanted.isEmpty else { return Array(candidates.prefix(limit)) }
        let starting = candidates.filter { fold($0.name).hasPrefix(wanted) }
        let holding = candidates.filter { !fold($0.name).hasPrefix(wanted) && fold($0.name).contains(wanted) }
        return Array((starting + holding).prefix(limit))
    }

    /// Find the note a target names. Titles and then aliases are matched case-insensitively,
    /// and a note with no title falls back to its first line — which is what
    /// the panel and switcher display as its name too.
    static func resolve(_ target: String, in notes: [Note]) -> Note? {
        // A link may carry shown text after `|` and a heading after `#`; a title that holds a `#`
        // itself is tried whole first.
        let whole = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let head = String(target.prefix { $0 != "|" && $0 != "#" }).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for wanted in [whole, head] where !wanted.isEmpty {
            if let note = find(wanted, in: notes) { return note }
        }
        return nil
    }

    private static func find(_ wanted: String, in notes: [Note]) -> Note? {
        func matches(_ name: String) -> Bool {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed == wanted || safeTarget(trimmed) == wanted
        }
        if let exact = notes.first(where: { matches($0.title) }) { return exact }
        if let alias = notes.first(where: { $0.aliases.contains(where: matches) }) { return alias }
        return notes.first(where: { matches(NoteSearch.summary(of: $0)) })
    }
}
