import AppKit

/// Turns what a web page, a word processor or a mail copied into Markdown, so that links, bold,
/// italic, lists and headings arrive as the Markdown that says them. Text that is Markdown
/// already, as the text of a note copied out of Obsidian or out of this app is, is left alone.
enum RichPaste {
    /// The Markdown to paste for what is on `pasteboard`, or nil when it holds nothing to convert:
    /// no HTML or rich text, text that says nothing the plain text does not, or text that is
    /// Markdown already. Images are never converted; they are the attachment code's.
    static func markdown(from pasteboard: NSPasteboard) -> String? {
        let plain = pasteboard.string(forType: .string) ?? ""
        guard !looksLikeMarkdown(plain) else { return nil }

        var converted: String?
        if let html = html(on: pasteboard) {
            guard sayssomething(html) else { return nil }
            converted = markdown(fromHTML: html)
        } else if let rich = richText(on: pasteboard) {
            guard sayssomething(rich) else { return nil }
            converted = markdown(from: rich)
        }
        guard let result = converted?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty else { return nil }
        // Nothing was said that the plain text did not already say.
        if result == plain.trimmingCharacters(in: .whitespacesAndNewlines) { return nil }
        return result
    }

    /// HTML says more than its plain text only through a tag that has a Markdown form. A page of
    /// `div` and `span`, as an editor writes the code it copies, pastes as the plain text, and so
    /// does a table, whose cells Markdown cannot show without losing their tabs.
    static func sayssomething(_ page: String) -> Bool {
        // Google Docs wraps what it copies in a bold tag whose weight is normal.
        let html = page.replacingOccurrences(
            of: #"<(b|strong)\b[^>]*font-weight\s*:\s*(normal|400)[^>]*>"#, with: "<span>",
            options: [.regularExpression, .caseInsensitive])
        if html.range(of: #"<table[\s>]"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        return html.range(
            of: #"<(a\s[^>]*href|(b|strong|i|em|del|s|strike|h[1-6]|ul|ol|li|blockquote|pre|code|img)[\s>/])"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Rich text says more than its plain text through bold, italic, strikethrough, a link or a
    /// list mark in a face that is not monospaced. Terminal and editor output is all monospaced.
    static func sayssomething(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
            if traits.contains(.monoSpace) { return }
            if attributes[.link] != nil || (attributes[.strikethroughStyle] as? Int ?? 0) != 0
                || traits.contains(.bold) || traits.contains(.italic) {
                found = true
                stop.pointee = true
            }
        }
        return found || text.string.range(of: #"(?m)^[ \t]*[•◦▪‣·]\t"#, options: .regularExpression) != nil
    }

    /// Whether the attributes of a `b` or `strong` tag set its weight back to normal.
    static func isNormalWeight(_ attributes: String) -> Bool {
        attributes.range(of: #"font-weight\s*:\s*(normal|400)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func html(on pasteboard: NSPasteboard) -> String? {
        guard let data = pasteboard.data(forType: .html), !data.isEmpty else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: .isoLatin1)
        guard var html = text else { return nil }
        // Browsers wrap the part that was selected in comments, with the rest of the page around it.
        if let start = html.range(of: "<!--StartFragment-->"), let end = html.range(of: "<!--EndFragment-->"),
           start.upperBound <= end.lowerBound {
            html = String(html[start.upperBound..<end.lowerBound])
        }
        return html
    }

    private static func richText(on pasteboard: NSPasteboard) -> NSAttributedString? {
        if let data = pasteboard.data(forType: .rtf), let text = NSAttributedString(rtf: data, documentAttributes: nil) {
            return text
        }
        if let data = pasteboard.data(forType: .rtfd), let text = NSAttributedString(rtfd: data, documentAttributes: nil) {
            return text
        }
        return nil
    }

    /// Whether `text` already uses Markdown's own marks: a heading, list or quote at the start of a
    /// line, or bold, a link or a code span inside one.
    static func looksLikeMarkdown(_ text: String) -> Bool {
        text.range(
            of: #"(?m)^\s{0,3}(#{1,6}\s|[-*+]\s|\d{1,9}[.)]\s|>\s?|```)|\*\*[^*\n]+\*\*|\]\([^)\s]+\)|`[^`\n]+`|~~[^~\n]+~~|\[\[[^\]\n]+\]\]|(?<![*\w])\*[^*\s][^*\n]*\*(?![*\w])"#,
            options: .regularExpression) != nil
    }

    /// The marker of a heading, list item or quote at the start of a line, taken off, for text that
    /// is pasted into the middle of a line.
    static func withoutBlockMarker(_ text: String) -> String {
        text.replacingOccurrences(of: #"^(#{1,6}\s+|>\s?|[-*+]\s+(\[[ xX]\]\s+)?|\d{1,9}[.)]\s+)"#, with: "", options: .regularExpression)
    }

    // MARK: - Rich text

    /// Markdown for a styled string: bold, italic, strikethrough, code and links by their
    /// attributes, headings by size against the body text, and the list markers the text carries.
    static func markdown(from text: NSAttributedString) -> String {
        let string = text.string as NSString
        guard string.length > 0 else { return "" }
        let bodySize = dominantSize(of: text)
        var paragraphs: [String] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { _, range, _, _ in
            paragraphs.append(paragraphMarkdown(text, range: range, bodySize: bodySize))
        }
        var lines: [String] = []
        var previousWasItem = false
        for paragraph in paragraphs {
            let isItem = paragraph.hasPrefix("\t") || paragraph.range(of: #"^([-*+]|\d{1,9}\.)\s"#, options: .regularExpression) != nil
            if paragraph.isEmpty {
                if !(lines.last ?? "").isEmpty { lines.append("") }
            } else {
                if !lines.isEmpty, !(lines.last ?? "").isEmpty, !(isItem && previousWasItem) { lines.append("") }
                lines.append(paragraph)
            }
            previousWasItem = isItem && !paragraph.isEmpty
        }
        return lines.joined(separator: "\n")
    }

    private static func dominantSize(of text: NSAttributedString) -> CGFloat {
        var weight: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            weight[(font.pointSize * 2).rounded() / 2, default: 0] += range.length
        }
        return weight.max { $0.value < $1.value }?.key ?? 12
    }

    private static let listMarker = try? NSRegularExpression(pattern: #"^(\t*)(?:[•◦▪‣·\-*]|(\d{1,9})[.)])[ \t]+"#)

    private static func paragraphMarkdown(_ text: NSAttributedString, range: NSRange, bodySize: CGFloat) -> String {
        let source = text.string as NSString
        var start = range.location
        var prefix = ""
        let line = source.substring(with: range)
        if let regex = listMarker, let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
            let depth = match.range(at: 1).length
            let number = match.range(at: 2)
            let marker = number.location == NSNotFound ? "- " : "\((line as NSString).substring(with: number)). "
            prefix = String(repeating: "\t", count: depth) + marker
            start += match.range.length
        }
        let body = NSRange(location: start, length: NSMaxRange(range) - start)
        guard body.length > 0 else { return prefix.isEmpty ? "" : prefix.trimmingCharacters(in: .whitespaces) }

        var level = 0
        if prefix.isEmpty, let font = text.attribute(.font, at: body.location, effectiveRange: nil) as? NSFont,
           font.fontDescriptor.symbolicTraits.contains(.bold) {
            let ratio = font.pointSize / bodySize
            level = ratio >= 1.7 ? 1 : ratio >= 1.35 ? 2 : ratio >= 1.12 ? 3 : 0
        }

        var out = ""
        text.enumerateAttributes(in: body, options: []) { attributes, run, _ in
            var piece = source.substring(with: run).replacingOccurrences(of: "\u{FFFC}", with: "")
            guard !piece.isEmpty else { return }
            let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
            piece = piece.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ")
            if traits.contains(.monoSpace) {
                piece = wrap(piece, "`")
            } else {
                piece = escape(piece)
                if traits.contains(.bold) && level == 0 { piece = wrap(piece, "**") }
                if traits.contains(.italic) { piece = wrap(piece, "*") }
                if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { piece = wrap(piece, "~~") }
            }
            if let link = attributes[.link] {
                let target = (link as? URL)?.absoluteString ?? (link as? String) ?? ""
                if let destination = linkDestination(target), piece.trimmingCharacters(in: .whitespaces) != target {
                    piece = "[\(piece)](\(destination))"
                }
            }
            out += piece
        }
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        if level > 0 { return String(repeating: "#", count: level) + " " + trimmed }
        return prefix + (prefix.isEmpty ? escapeBlockStart(trimmed) : trimmed)
    }

    // MARK: - Writing Markdown

    /// `text` between `marker`s, with the spaces around it left outside, where Markdown wants them.
    static func wrap(_ text: String, _ marker: String) -> String {
        var core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return text }
        var lead = String(text.prefix(while: { $0.isWhitespace || $0.isNewline }))
        var trail = String(text.reversed().prefix(while: { $0.isWhitespace || $0.isNewline }).reversed())
        if marker != "`" {
            let (head, middle, tail) = splitEdgePunctuation(core)
            if !middle.isEmpty { lead += head; core = middle; trail = tail + trail }
        }
        if marker == "`" {
            let longest = core.split(separator: "`", omittingEmptySubsequences: false).map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: core.contains("`") ? longest + 1 : 1)
            let pad = core.hasPrefix("`") || core.hasSuffix("`") ? " " : ""
            return lead + fence + pad + core + pad + fence + trail
        }
        return lead + marker + core + marker + trail
    }

    /// `text` without the wide punctuation at either end, which a closing `**` cannot follow
    /// when a letter comes next: `**世界。**再见` shows its stars. Returns the parts in order.
    static func splitEdgePunctuation(_ text: String) -> (String, String, String) {
        func isWide(_ character: Character) -> Bool {
            character.unicodeScalars.allSatisfy { $0.value > 0x7F && CharacterSet.punctuationCharacters.contains($0) }
        }
        var characters = Array(text)
        var head = "", tail = ""
        while let first = characters.first, isWide(first) { head.append(first); characters.removeFirst() }
        while let last = characters.last, isWide(last) { tail = String(last) + tail; characters.removeLast() }
        return (head, String(characters), tail)
    }

    /// The text of a link target in Markdown: one with a space or a parenthesis goes between
    /// angle brackets, and nil means the target is relative to the page it came from and points
    /// nowhere once pasted.
    static func linkDestination(_ target: String) -> String? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isAbsolute = trimmed.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#, options: .regularExpression) != nil
        guard isAbsolute else { return nil }
        let safe = trimmed.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
        if safe.contains(where: { $0 == " " || $0 == "(" || $0 == ")" }) { return "<\(safe)>" }
        return safe
    }

    /// Characters that would turn plain words into emphasis or code.
    static func escape(_ text: String) -> String {
        var result = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            switch character {
            case "*", "`", "\\", "~":
                result += "\\\(character)"
            case "<":
                let after = index + 1 < characters.count ? characters[index + 1] : " "
                result += after.isLetter || after == "/" || after == "!" ? "\\<" : "<"
            case "_":
                let before = index > 0 ? characters[index - 1] : " "
                let after = index + 1 < characters.count ? characters[index + 1] : " "
                result += (before.isLetter || before.isNumber) && (after.isLetter || after.isNumber) ? "_" : "\\_"
            default:
                result.append(character)
            }
        }
        return result
    }

    /// A paragraph that starts like a list, heading or quote would become one.
    static func escapeBlockStart(_ line: String) -> String {
        guard line.range(of: #"^(#{1,6}\s|>|[-+*]\s|\d{1,9}[.)]\s|(-{3,}|={3,})$)"#, options: .regularExpression) != nil else {
            return line
        }
        return "\\" + line
    }
}
