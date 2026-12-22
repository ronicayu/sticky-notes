import Foundation

extension RichPaste {
    /// Markdown for a piece of HTML as a browser or a mail puts on the pasteboard. Tags the
    /// converter does not know are dropped and their text kept; nothing in the page that is not
    /// text, such as scripts, styles and `data:` images, reaches the note.
    static func markdown(fromHTML html: String) -> String {
        var converter = HTMLConverter()
        converter.run(html)
        return converter.result()
    }
}

private struct HTMLConverter {
    private struct List { var ordered: Bool; var next: Int }
    private struct Link { var target: String; var start: Int }

    /// The output, one string per block, and the inline text of the block being written.
    private var blocks: [String] = []
    private var line = ""
    private var lists: [List] = []
    private var links: [Link] = []
    private var marks: [(marker: String, start: Int)] = []
    private var quoteDepth = 0
    private var skipDepth = 0
    private var skipTag = ""
    private var preDepth = 0
    private var heading = 0
    private var pendingMarker: String?
    private var wroteSpace = true
    private var inCode = false
    private var plainBold: [Bool] = []
    private var startsNewList = false
    /// The line being written opens a list item.
    private var lineIsItem = false

    mutating func run(_ html: String) {
        var index = html.startIndex
        while index < html.endIndex {
            if html[index] == "<", let close = tagEnd(in: html, from: index) {
                let inside = String(html[html.index(after: index)..<close])
                index = html.index(after: close)
                if inside.hasPrefix("!--") {
                    if let end = html.range(of: "-->", range: index..<html.endIndex) { index = end.upperBound }
                    continue
                }
                handle(tag: inside)
            } else {
                let next = html[html.index(after: index)...].firstIndex(of: "<") ?? html.endIndex
                text(String(html[index..<next]))
                index = next
            }
        }
        finishBlock()
    }

    func result() -> String {
        blocks.joined(separator: "\n\n").replacingOccurrences(of: "\n\n\n", with: "\n\n")
    }

    private func tagEnd(in html: String, from start: String.Index) -> String.Index? {
        var quote: Character?
        var index = html.index(after: start)
        guard index < html.endIndex, html[index].isLetter || html[index] == "/" || html[index] == "!" else { return nil }
        while index < html.endIndex {
            let character = html[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ">" {
                return index
            }
            index = html.index(after: index)
        }
        return nil
    }

    // MARK: Text

    private mutating func text(_ raw: String) {
        guard skipDepth == 0 else { return }
        var value = decode(raw)
        if preDepth > 0 {
            line += value
            return
        }
        value = value.replacingOccurrences(of: #"[ \t\r\n\x{00A0}]+"#, with: " ", options: .regularExpression)
        if wroteSpace && value.hasPrefix(" ") { value.removeFirst() }
        guard !value.isEmpty else { return }
        beginLineIfNeeded()
        line += inCode ? value : RichPaste.escape(value)
        wroteSpace = value.hasSuffix(" ")
    }

    private mutating func beginLineIfNeeded() {
        if let marker = pendingMarker {
            line = marker + line
            pendingMarker = nil
            lineIsItem = true
        }
    }

    private mutating func finishBlock() {
        beginLineIfNeeded()
        var text = line
        let isItemLine = lineIsItem
        line = ""
        lineIsItem = false
        wroteSpace = true
        links.removeAll()
        marks.removeAll()
        if preDepth == 0 { text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ")) }
        guard !text.isEmpty else { return }
        if heading > 0, !isItemLine {
            text = String(repeating: "#", count: heading) + " " + text
        } else if !text.hasPrefix("\t"), !text.hasPrefix("- "), text.range(of: #"^\d+\. "#, options: .regularExpression) == nil {
            text = RichPaste.escapeBlockStart(text)
        }
        if quoteDepth > 0 {
            let prefix = String(repeating: "> ", count: quoteDepth)
            text = text.split(separator: "\n", omittingEmptySubsequences: false).map { prefix + $0 }.joined(separator: "\n")
        }
        // Items of one list stay on adjacent lines.
        let continuesList = !startsNewList
        startsNewList = false
        if continuesList, !lists.isEmpty, let last = blocks.last, isItem(text), isItem(last.split(separator: "\n").last.map(String.init) ?? "") {
            blocks[blocks.count - 1] = last + "\n" + text
        } else {
            blocks.append(text)
        }
    }

    /// The end of a paragraph or a box. One that opens an item (`<li><p>text`) must
    /// not part the item's marker from the text that is still to come.
    private mutating func finishParagraph() {
        if pendingMarker != nil, line.isEmpty { return }
        finishBlock()
    }

    /// Make the bullet that is about to be written a task.
    private mutating func markTask(done: Bool) {
        guard let marker = pendingMarker, marker.hasSuffix("- "), line.isEmpty else { return }
        pendingMarker = marker + (done ? "[x] " : "[ ] ")
    }

    private func isItem(_ line: String) -> Bool {
        line.range(of: #"^\t*(- |\d+\. )"#, options: .regularExpression) != nil
    }

    // MARK: Tags

    private mutating func handle(tag inside: String) {
        let closing = inside.hasPrefix("/")
        let body = closing ? String(inside.dropFirst()) : inside
        let name = String(body.prefix { $0.isLetter || $0.isNumber }).lowercased()
        guard !name.isEmpty else { return }

        if skipDepth > 0 {
            if name == skipTag { skipDepth += closing ? -1 : (inside.hasSuffix("/") ? 0 : 1) }
            return
        }
        if !closing, ["script", "style", "head", "title", "template", "svg"].contains(name) {
            skipTag = name
            skipDepth = 1
            return
        }
        closing ? close(name) : open(name, attributes: body)
    }

    private mutating func open(_ name: String, attributes: String) {
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            finishParagraph()
            heading = Int(String(name.last!))!
        case "p", "div", "section", "article", "header", "footer", "table", "tr", "figure", "figcaption", "main", "nav":
            finishParagraph()
        case "br":
            if preDepth > 0 { line += "\n" } else if pendingMarker == nil || !line.isEmpty {
                beginLineIfNeeded()
                line += "  \n"
                wroteSpace = true
            }
        case "hr":
            finishBlock()
            blocks.append("---")
        case "strong", "b":
            let plain = RichPaste.isNormalWeight(attributes)
            plainBold.append(plain)
            if heading == 0, !plain { inlineOpen("**") }
        case "em", "i":
            inlineOpen("*")
        case "del", "s", "strike":
            inlineOpen("~~")
        case "code":
            if preDepth == 0 { inlineOpen("`"); inCode = true }
        case "pre":
            finishParagraph()
            preDepth += 1
            line = ""
        case "blockquote":
            finishBlock()
            quoteDepth += 1
        case "ul", "ol":
            finishBlock()
            if lists.isEmpty { startsNewList = true }
            lists.append(List(ordered: name == "ol", next: Int(attribute("start", in: attributes) ?? "") ?? 1))
        case "li":
            finishBlock()
            if lists.isEmpty { lists.append(List(ordered: false, next: 1)) }
            let depth = lists.count - 1
            let marker: String
            if lists[depth].ordered {
                marker = "\(lists[depth].next). "
                lists[depth].next += 1
            } else {
                marker = "- "
            }
            pendingMarker = String(repeating: "\t", count: depth) + marker
            if attribute("role", in: attributes)?.lowercased() == "checkbox" {
                markTask(done: attribute("aria-checked", in: attributes)?.lowercased() == "true")
            }
        case "input":
            if attribute("type", in: attributes)?.lowercased() == "checkbox" {
                markTask(done: hasFlag("checked", in: attributes))
            }
        case "a":
            if let target = attribute("href", in: attributes), let destination = RichPaste.linkDestination(target) {
                beginLineIfNeeded()
                links.append(Link(target: destination, start: line.count))
            } else {
                links.append(Link(target: "", start: line.count))
            }
        case "img":
            if let source = attribute("src", in: attributes), !source.hasPrefix("data:"), !source.isEmpty,
               !isTiny(attributes) {
                beginLineIfNeeded()
                let alt = attribute("alt", in: attributes) ?? ""
                line += "![\(alt)](\(source))"
                wroteSpace = false
            }
        default:
            break
        }
    }

    private mutating func close(_ name: String) {
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            finishBlock()
            heading = 0
        case "p", "div", "section", "article", "header", "footer", "table", "tr", "figure", "figcaption", "main", "nav":
            finishParagraph()
        case "li":
            if pendingMarker == nil || !line.isEmpty { finishBlock() } else { pendingMarker = nil }
        case "ul", "ol":
            finishBlock()
            if !lists.isEmpty { lists.removeLast() }
        case "strong", "b":
            let plain = plainBold.popLast() ?? false
            if heading == 0, !plain { inlineClose("**") }
        case "em", "i":
            inlineClose("*")
        case "del", "s", "strike":
            inlineClose("~~")
        case "code":
            if preDepth == 0 { inlineClose("`"); inCode = false }
        case "pre":
            let code = line.trimmingCharacters(in: .newlines)
            line = ""
            if preDepth > 0 { preDepth -= 1 }
            if !code.isEmpty {
                let fence = code.contains("```") ? "~~~" : "```"
                blocks.append("\(fence)\n\(code)\n\(fence)")
            }
        case "blockquote":
            finishBlock()
            if quoteDepth > 0 { quoteDepth -= 1 }
        case "a":
            guard let link = links.popLast() else { return }
            if !link.target.isEmpty {
                let characters = Array(line)
                let start = min(link.start, characters.count)
                let label = String(characters[start...])
                if label.trimmingCharacters(in: .whitespaces).isEmpty {
                    line = String(characters[..<start])
                } else if label != link.target {
                    line = String(characters[..<start]) + "[" + label + "](" + link.target + ")"
                }
            }
        default:
            break
        }
    }

    /// The opening mark goes in at once; the closing one takes the spaces around the text outside
    /// the marks, because Markdown does not read `** bold **` as bold.
    private mutating func inlineOpen(_ marker: String) {
        beginLineIfNeeded()
        marks.append((marker, line.count))
        line += marker
        wroteSpace = false
    }

    private mutating func inlineClose(_ marker: String) {
        guard let index = marks.lastIndex(where: { $0.marker == marker }) else { return }
        let start = marks[index].start
        marks.removeSubrange(index...)
        guard start <= line.count else { return }
        let characters = Array(line)
        let inner = String(characters[(start + marker.count)...])
        let head = String(characters[..<start])
        var core = inner.trimmingCharacters(in: .whitespaces)
        if core.isEmpty {
            line = head + inner
            return
        }
        var lead = String(inner.prefix { $0 == " " })
        var trail = String(inner.reversed().prefix { $0 == " " })
        if marker != "`" {
            let (before, middle, after) = RichPaste.splitEdgePunctuation(core)
            if !middle.isEmpty { lead += before; core = middle; trail = after + trail }
        }
        line = head + lead + marker + core + marker + trail
        wroteSpace = trail.last == " "
    }

    /// A one-pixel picture is a tracker, not content.
    private func isTiny(_ attributes: String) -> Bool {
        for name in ["width", "height"] {
            if let value = attribute(name, in: attributes), let size = Double(value.filter { $0.isNumber || $0 == "." }), size <= 2,
               !value.contains("%") {
                return true
            }
        }
        return false
    }

    // MARK: Attributes and entities

    /// Whether an attribute that needs no value, such as `checked`, is there.
    private func hasFlag(_ name: String, in tag: String) -> Bool {
        let names = tag.replacingOccurrences(of: "\"[^\"]*\"|'[^']*'", with: "", options: .regularExpression)
        return names.range(of: "(?i)\\s\(name)(?=[\\s=/]|$)", options: .regularExpression) != nil
    }

    private func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?i)(?<![\\w-])\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in 1...3 where match.range(at: group).location != NSNotFound {
            return decode((tag as NSString).substring(with: match.range(at: group)))
        }
        return nil
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "\u{2013}",
        "mdash": "\u{2014}", "hellip": "\u{2026}", "lsquo": "\u{2018}", "rsquo": "\u{2019}",
        "ldquo": "\u{201C}", "rdquo": "\u{201D}", "copy": "\u{00A9}", "middot": "\u{00B7}", "bull": "\u{2022}"
    ]

    private func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[amp...]
            if let semi = rest.prefix(12).firstIndex(of: ";") {
                let entity = String(rest[rest.index(after: rest.startIndex)..<semi])
                var replacement: String?
                if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                    replacement = UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if entity.hasPrefix("#") {
                    replacement = UInt32(entity.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    replacement = Self.named[entity]
                }
                if let replacement {
                    out += replacement
                    rest = rest[rest.index(after: semi)...]
                    continue
                }
            }
            out.append("&")
            rest = rest.dropFirst()
        }
        return out + rest
    }
}
