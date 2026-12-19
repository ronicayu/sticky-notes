import Foundation

/// What each line of a note is, found by one scan of the text. The styler, the list
/// keys and the checkbox count all read this, so a line means the same thing to
/// each of them. It is derived from the text whenever it is needed and never kept:
/// there is no second copy of the note to fall out of step with the first.
///
/// Positions are UTF-16 offsets, as `NSString` and `NSTextStorage` count them. The
/// scan reads the lines the way CommonMark does where that matters for lists
/// (a deeper marker nests, a fence hides what is inside it, an ordered item that
/// does not start at 1 cannot interrupt a paragraph), and reads Obsidian's looser
/// habits where people write them (any leading tab or run of spaces nests).
/// Text it does not know is a paragraph, and nothing here ever changes the text.
struct MarkdownBlocks {
    enum Kind: Equatable {
        case blank
        case paragraph
        case heading(Int)
        case bullet
        case ordered
        case task
        case quote
        /// An opening or closing fence line.
        case fence
        /// A line inside a fence, or an indented code block.
        case code
        case rule
        case tableRow
        case frontmatter
        /// A line of a block that is shown as it is written and holds no Markdown: a `$$` math
        /// block, a `%%` comment, an HTML block.
        case rawBlock
    }

    /// What one level of nesting is made of in a list.
    enum IndentUnit: Equatable {
        case tab
        case spaces(Int)

        var text: String {
            switch self {
            case .tab: return "\t"
            case .spaces(let count): return String(repeating: " ", count: count)
            }
        }
    }

    struct Line {
        /// The line without its terminator.
        var range: NSRange
        /// 0 on the last line when the text does not end with a line break.
        var terminatorLength: Int
        var kind: Kind
        /// The leading spaces and tabs.
        var indent: NSRange
        /// Nesting depth of a list item, and of the lines that belong to one. 0 elsewhere.
        var depth = 0
        /// The line of the item this one is nested under, or, for a line that is not an
        /// item itself, the item it belongs to.
        var parent: Int?
        /// The bullet, the number with its delimiter, the `>`s or the `#`s.
        var marker: NSRange?
        /// Where the text of the item, heading or quote begins: after the marker,
        /// the spaces that follow it and a task's checkbox.
        var contentStart: Int
        /// `[ ]`, `[x]` or `[X]` of a task.
        var checkbox: NSRange?
        var isChecked = false
        /// An ordered item's number as written.
        var number: Int?
        /// The bullet character, or the `.` or `)` of an ordered item.
        var markerCharacter: unichar?
        /// Index among the items of the same list at the same level.
        var position = 0
        /// The line of the first item of that run, for list items.
        var runStart: Int?
        /// The depth-0 item this line's list hangs from.
        var treeRoot: Int?
        /// A chunk is a stretch of lines that the styler can read without the lines
        /// around it: a paragraph, a fenced block, a table, or a top-level list
        /// item with everything nested in it.
        var startsChunk = false

        var fullRange: NSRange { NSRange(location: range.location, length: range.length + terminatorLength) }
        var isListItem: Bool { kind == .bullet || kind == .ordered || kind == .task }
        var isTask: Bool { checkbox != nil }
        var isBlank: Bool { kind == .blank }
        /// A line of an item that is not itself an item: a wrapped line, a second paragraph.
        var isContinuation: Bool { parent != nil && !isListItem && kind != .blank }
        var contentRange: NSRange {
            NSRange(location: contentStart, length: max(0, NSMaxRange(range) - contentStart))
        }
    }

    let lines: [Line]
    let length: Int
    private let unitByRoot: [Int: IndentUnit]
    /// True when some line is read in a way a CommonMark parser may read otherwise: a fence
    /// inside a list item. Such text is styled whole, so that a part of it is never read
    /// without what it depends on.
    let hasAmbiguousBlocks: Bool

    // MARK: - Reading

    init(_ text: String, allowsFrontmatter: Bool = true, strictNesting: Bool = true) {
        self.init(text as NSString, allowsFrontmatter: allowsFrontmatter, strictNesting: strictNesting)
    }

    /// `strictNesting` false reads a number that does not start at 1, in the middle of an item's
    /// text, as a nested item. Only the key code that is about to renumber such an item asks for it.
    init(_ text: NSString, allowsFrontmatter: Bool = true, strictNesting: Bool = true) {
        var scanner = Scanner(text: text, allowsFrontmatter: allowsFrontmatter)
        scanner.strictNesting = strictNesting
        scanner.run()
        lines = scanner.lines
        length = text.length
        unitByRoot = scanner.unitByRoot
        hasAmbiguousBlocks = scanner.hasAmbiguousBlocks
    }

    /// The index of the line that holds `location`. A location at the very end of the
    /// text is on the last line, which is empty when the text ends with a line break.
    func lineIndex(at location: Int) -> Int {
        var low = 0
        var high = lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lines[middle].range.location <= location { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The text that makes one level of nesting in the list `line` belongs to: what
    /// the first nested item of that list is indented with. A list with no nested item
    /// yet takes the unit of the first list in the note that has one, and a note with
    /// none uses a tab.
    func indentUnit(forLine line: Int) -> IndentUnit {
        guard let root = lines[line].treeRoot else { return .tab }
        if let own = unitByRoot[root] { return own }
        return unitByRoot.min(by: { $0.key < $1.key })?.value ?? .tab
    }

    /// The last line that belongs to the item at `line`: its continuation lines and
    /// everything nested in it. Blank lines between them count when more of the item follows.
    func lastLine(ofItem line: Int) -> Int {
        var last = line
        var index = line + 1
        while index < lines.count {
            let candidate = lines[index]
            if candidate.isBlank { index += 1; continue }
            guard isInside(candidate, item: line) else { break }
            last = index
            index += 1
        }
        return last
    }

    private func isInside(_ line: Line, item: Int) -> Bool {
        var parent = line.parent
        while let current = parent {
            if current == item { return true }
            parent = lines[current].parent
        }
        return false
    }

    /// The list items at the same level, in the same list, as the item at `line`.
    func run(containing line: Int) -> [Int] {
        guard let start = lines[line].runStart else { return [] }
        var members: [Int] = []
        for index in start..<lines.count where lines[index].isListItem && lines[index].runStart == start {
            members.append(index)
        }
        return members
    }

    // MARK: - Chunks

    /// Where each chunk starts.
    var chunkStarts: [Int] { lines.filter(\.startsChunk).map { $0.range.location } }

    /// What each line is as far as the lines around it can tell: 1 inside a fence, 2 in the
    /// front matter, 3 in a verbatim block, 0 elsewhere. A change in these far from an edit means the edit moved a
    /// fence or the front matter, which reaches over everything between.
    var scanStates: [UInt8] {
        lines.map { line in
            switch line.kind {
            case .fence, .code: return 1
            case .frontmatter: return 2
            case .rawBlock: return 3
            default: return 0
            }
        }
    }

    /// The start of the chunk that holds `location`.
    func chunkStart(atOrBefore location: Int) -> Int {
        var index = lineIndex(at: min(max(0, location), length))
        while index > 0 && !lines[index].startsChunk { index -= 1 }
        return lines[index].range.location
    }

    /// `location` if a chunk starts there, otherwise the start of the next chunk, or the
    /// end of the text.
    func chunkStart(atOrAfter location: Int) -> Int {
        guard location < length else { return length }
        var index = lineIndex(at: location)
        if lines[index].range.location == location && lines[index].startsChunk { return location }
        index += 1
        while index < lines.count && !lines[index].startsChunk { index += 1 }
        return index < lines.count ? lines[index].range.location : length
    }

    /// The text ranges of all the chunks, in order.
    func chunkRanges() -> [NSRange] {
        var result: [NSRange] = []
        var start = 0
        for (index, line) in lines.enumerated() where index > 0 && line.startsChunk {
            result.append(NSRange(location: lines[start].range.location, length: line.range.location - lines[start].range.location))
            start = index
        }
        let begin = lines[start].range.location
        result.append(NSRange(location: begin, length: length - begin))
        return result
    }

    /// The text with the front matter, the verbatim blocks and the tables blanked out, line
    /// breaks kept, so a parser that reads it sees no Markdown in them (a table keeps its
    /// markers on show, so that its columns stay in line) and every position in it is still a
    /// position in `text`. The first line of a block that ends a list becomes a rule, which ends
    /// the list for the parser too; blank lines would let the list go on.
    func maskingVerbatimBlocks(in text: String) -> String {
        func isMasked(_ line: Line) -> Bool { line.kind == .frontmatter || line.kind == .rawBlock || line.kind == .tableRow }
        guard lines.contains(where: isMasked) else { return text }
        let masked = NSMutableString(string: text)
        for (index, line) in lines.enumerated() where isMasked(line) {
            guard line.range.length > 0 else { continue }
            let startsBlock = index == 0 || lines[index - 1].kind != line.kind
            let breaksList = line.kind == .tableRow || (line.kind == .rawBlock && startsBlock)
            let rest = line.range.length - line.indent.length
            let filler = breaksList && rest >= 3
                ? String(repeating: " ", count: line.indent.length) + String(repeating: "*", count: rest)
                : String(repeating: " ", count: line.range.length)
            masked.replaceCharacters(in: line.range, with: filler)
        }
        return masked as String
    }

    /// The lines from the chunk before the one holding `range` to the chunk after it,
    /// as the text range they cover. Whatever an edit can change the reading of is
    /// inside it.
    func chunkRange(around range: NSRange) -> NSRange {
        let first = lineIndex(at: min(range.location, length))
        let last = lineIndex(at: min(max(range.location, NSMaxRange(range)), length))
        var low = first
        while low > 0 && !lines[low].startsChunk { low -= 1 }
        if low > 0 { low -= 1 }
        while low > 0 && !lines[low].startsChunk { low -= 1 }
        var high = last + 1
        while high < lines.count && !lines[high].startsChunk { high += 1 }
        if high < lines.count { high += 1 }
        while high < lines.count && !lines[high].startsChunk { high += 1 }
        let start = lines[low].range.location
        let end = high < lines.count ? lines[high].range.location : length
        return NSRange(location: start, length: end - start)
    }
}

// MARK: - Scanner

private struct Scanner {
    let text: NSString
    let allowsFrontmatter: Bool
    var characters: [unichar]
    var lines: [MarkdownBlocks.Line] = []
    var unitByRoot: [Int: MarkdownBlocks.IndentUnit] = [:]
    var hasAmbiguousBlocks = false
    var strictNesting = true
    private var sawCarriageReturn = false

    private struct Item {
        var columns: Int
        var depth: Int
        var line: Int
        var parent: Int?
    }
    private struct Sibling {
        var runStart: Int
        var position: Int
        var key: Int
    }

    private var stack: [Item] = []
    private var lastSibling: [Int: Sibling] = [:]
    private var fence: (character: unichar, length: Int, owner: Int?)?
    private var tableOpen = false
    private var delimiterPending = false
    /// The verbatim block that is open: how it ends, and the item it sits in.
    private var rawBlock: (end: RawEnd, owner: Int?)?

    private enum RawEnd: Equatable {
        case blankLine
        /// A line that holds one of these, compared without regard to case.
        case text([String])
    }

    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09
    private static let newline: unichar = 0x0A
    private static let carriageReturn: unichar = 0x0D

    init(text: NSString, allowsFrontmatter: Bool) {
        self.text = text
        self.allowsFrontmatter = allowsFrontmatter
        characters = [unichar](repeating: 0, count: text.length)
        if text.length > 0 { text.getCharacters(&characters, range: NSRange(location: 0, length: text.length)) }
    }

    // MARK: Lines

    private struct Span {
        var start: Int
        var end: Int
        var terminator: Int
    }

    private mutating func spans() -> [Span] {
        var result: [Span] = []
        var start = 0
        var index = 0
        while index < characters.count {
            let unit = characters[index]
            if unit == Self.newline {
                result.append(Span(start: start, end: index, terminator: 1))
                start = index + 1
            } else if unit == Self.carriageReturn {
                sawCarriageReturn = true
                let crlf = index + 1 < characters.count && characters[index + 1] == Self.newline
                result.append(Span(start: start, end: index, terminator: crlf ? 2 : 1))
                if crlf { index += 1 }
                start = index + 1
            }
            index += 1
        }
        result.append(Span(start: start, end: characters.count, terminator: 0))
        return result
    }

    private func isWhitespace(_ unit: unichar) -> Bool { unit == Self.space || unit == Self.tab }

    /// The first position at or after `from`, up to `end`, that is not a space or a tab.
    private func skipWhitespace(_ from: Int, _ end: Int) -> Int {
        var index = from
        while index < end && isWhitespace(characters[index]) { index += 1 }
        return index
    }

    /// Width of the leading whitespace in columns, a tab going to the next multiple of 4.
    private func columns(from start: Int, to end: Int) -> Int {
        var width = 0
        for index in start..<end {
            width = characters[index] == Self.tab ? (width / 4 + 1) * 4 : width + 1
        }
        return width
    }

    private func isBlank(_ span: Span) -> Bool { skipWhitespace(span.start, span.end) == span.end }

    // MARK: Scan

    mutating func run() {
        let spans = self.spans()
        lines.reserveCapacity(spans.count)
        let frontmatterEnd = allowsFrontmatter ? frontmatterEnd(in: spans) : nil
        var previousBlank = true
        var index = 0
        while index < spans.count {
            let span = spans[index]
            var line = MarkdownBlocks.Line(
                range: NSRange(location: span.start, length: span.end - span.start),
                terminatorLength: span.terminator, kind: .paragraph,
                indent: NSRange(location: span.start, length: 0), contentStart: span.start)
            let wasBlank = previousBlank
            let previous = lines.last

            if let end = frontmatterEnd, index <= end {
                line.kind = .frontmatter
                line.startsChunk = index == 0
                lines.append(line)
                previousBlank = index == end
                index += 1
                continue
            }
            if index == 0 { line.startsChunk = true }
            if let open = rawBlock, !(open.end == .blankLine && isBlank(span)) {
                classifyInsideRawBlock(&line, span: span, open: open)
                lines.append(line)
                previousBlank = false
                index += 1
                continue
            }
            if rawBlock != nil { rawBlock = nil }
            if let open = fence, !fenceEnds(at: span, open: open) {
                classifyInsideFence(&line, span: span, index: index, open: open)
                lines.append(line)
                previousBlank = false
                index += 1
                continue
            }
            if isBlank(span) {
                line.kind = .blank
                line.indent = NSRange(location: span.start, length: span.end - span.start)
                line.contentStart = span.end
                lines.append(line)
                previousBlank = true
                tableOpen = false
                index += 1
                continue
            }

            classify(&line, span: span, index: index, spans: spans, previous: previous, afterBlank: wasBlank)
            lines.append(line)
            previousBlank = false
            index += 1
        }
    }

    /// The line that closes the YAML block opened by a `---` on the first line, if there is one.
    private func frontmatterEnd(in spans: [Span]) -> Int? {
        guard let first = spans.first, spans.count > 1, isDashes(first) else { return nil }
        for index in 1..<spans.count {
            let span = spans[index]
            if isDashes(span) || isDots(span) { return index }
        }
        return nil
    }

    private func isDashes(_ span: Span) -> Bool {
        guard span.end - span.start >= 3 else { return false }
        for index in span.start..<(span.start + 3) where characters[index] != 0x2D { return false }
        return skipWhitespace(span.start + 3, span.end) == span.end
    }

    private func isDots(_ span: Span) -> Bool {
        guard span.end - span.start >= 3 else { return false }
        for index in span.start..<(span.start + 3) where characters[index] != 0x2E { return false }
        return skipWhitespace(span.start + 3, span.end) == span.end
    }

    // MARK: Verbatim blocks

    private mutating func classifyInsideRawBlock(
        _ line: inout MarkdownBlocks.Line, span: Span, open: (end: RawEnd, owner: Int?)
    ) {
        line.kind = .rawBlock
        line.parent = open.owner
        line.depth = open.owner.map { lines[$0].depth } ?? 0
        line.treeRoot = open.owner.flatMap { lines[$0].treeRoot }
        let start = skipWhitespace(span.start, span.end)
        line.indent = NSRange(location: span.start, length: start - span.start)
        line.contentStart = start
        if case .text(let ends) = open.end, contains(ends, in: span, from: span.start) { rawBlock = nil }
    }

    private func contains(_ needles: [String], in span: Span, from start: Int) -> Bool {
        let lowered = needles.map { Array($0.lowercased().utf16) }
        var position = start
        while position < span.end {
            for needle in lowered where position + needle.count <= span.end {
                var matches = true
                for (offset, expected) in needle.enumerated() {
                    var actual = characters[position + offset]
                    if actual >= 0x41 && actual <= 0x5A { actual += 0x20 }
                    if actual != expected { matches = false; break }
                }
                if matches { return true }
            }
            position += 1
        }
        return false
    }

    private func hasPrefix(_ prefix: String, at start: Int, in span: Span) -> Bool {
        let units = Array(prefix.utf16)
        guard start + units.count <= span.end else { return false }
        for (offset, expected) in units.enumerated() {
            var actual = characters[start + offset]
            if actual >= 0x41 && actual <= 0x5A { actual += 0x20 }
            if actual != expected { return false }
        }
        return true
    }

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col",
        "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure",
        "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html",
        "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option",
        "p", "param", "section", "source", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title",
        "tr", "track", "ul"
    ]
    private static let rawTags = ["script", "pre", "style", "textarea"]
    private static let completeTag = try? NSRegularExpression(
        pattern: #"^</?[A-Za-z][A-Za-z0-9-]*(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*/?>\s*$"""#)

    /// How the verbatim block that a line opens ends, when it opens one. `canInterrupt` is
    /// false right under a paragraph, which an HTML tag on a line of its own does not interrupt.
    private func rawBlockOpening(span: Span, from start: Int, canInterrupt: Bool) -> RawEnd? {
        guard start < span.end else { return nil }
        for token in ["$$", "%%"] where hasPrefix(token, at: start, in: span) {
            // The same token again on the line is a one-line span, not a block.
            return contains([token], in: span, from: start + 2) ? nil : .text([token])
        }
        guard characters[start] == 0x3C, start + 1 < span.end else { return nil }
        if hasPrefix("<!--", at: start, in: span) { return .text(["-->"]) }
        if hasPrefix("<![cdata[", at: start, in: span) { return .text(["]]>"]) }
        if hasPrefix("<?", at: start, in: span) { return .text(["?>"]) }
        let next = characters[start + 1]
        let isLetter = (next >= 0x41 && next <= 0x5A) || (next >= 0x61 && next <= 0x7A)
        if next == 0x21, start + 2 < span.end {
            let letter = characters[start + 2]
            if (letter >= 0x41 && letter <= 0x5A) || (letter >= 0x61 && letter <= 0x7A) { return .text([">"]) }
            return nil
        }
        guard isLetter || next == 0x2F else { return nil }
        var nameStart = start + 1
        if next == 0x2F { nameStart += 1 }
        var nameEnd = nameStart
        while nameEnd < span.end {
            let unit = characters[nameEnd]
            let isNameCharacter = (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
                || (unit >= 0x30 && unit <= 0x39) || unit == 0x2D
            if !isNameCharacter { break }
            nameEnd += 1
        }
        let name = text.substring(with: NSRange(location: nameStart, length: nameEnd - nameStart)).lowercased()
        let endsName = nameEnd == span.end || isWhitespace(characters[nameEnd]) || characters[nameEnd] == 0x3E
            || (characters[nameEnd] == 0x2F && nameEnd + 1 < span.end && characters[nameEnd + 1] == 0x3E)
        if next != 0x2F, Self.rawTags.contains(name), endsName || nameEnd == span.end {
            return .text(Self.rawTags.map { "</\($0)>" })
        }
        if Self.blockTags.contains(name), endsName { return .blankLine }
        guard canInterrupt, let regex = Self.completeTag else { return nil }
        let candidate = text.substring(with: NSRange(location: start, length: span.end - start))
        let whole = NSRange(location: 0, length: (candidate as NSString).length)
        return regex.firstMatch(in: candidate, range: whole) != nil ? .blankLine : nil
    }

    // MARK: Fences

    /// A fence inside a list item ends where the item does, as CommonMark closes it: at a line
    /// that is not indented past the item's marker.
    private mutating func fenceEnds(at span: Span, open: (character: unichar, length: Int, owner: Int?)) -> Bool {
        guard let owner = open.owner, !isBlank(span) else { return false }
        let start = skipWhitespace(span.start, span.end)
        guard let item = stack.last(where: { $0.line == owner }) else { return false }
        if columns(from: span.start, to: start) > item.columns { return false }
        fence = nil
        return true
    }

    private mutating func classifyInsideFence(
        _ line: inout MarkdownBlocks.Line, span: Span, index: Int,
        open: (character: unichar, length: Int, owner: Int?)
    ) {
        line.parent = open.owner
        line.depth = open.owner.map { lines[$0].depth } ?? 0
        line.treeRoot = open.owner.flatMap { lines[$0].treeRoot }
        line.kind = .code
        let start = skipWhitespace(span.start, span.end)
        var run = 0
        while start + run < span.end && characters[start + run] == open.character { run += 1 }
        if run >= open.length && skipWhitespace(start + run, span.end) == span.end {
            line.kind = .fence
            fence = nil
        }
        line.indent = NSRange(location: span.start, length: start - span.start)
        line.contentStart = start
    }

    /// The fence a line opens: its character and length.
    private func fenceOpening(span: Span, from start: Int) -> (character: unichar, length: Int)? {
        guard start < span.end else { return nil }
        let character = characters[start]
        guard character == 0x60 || character == 0x7E else { return nil }
        var run = 0
        while start + run < span.end && characters[start + run] == character { run += 1 }
        guard run >= 3 else { return nil }
        if character == 0x60 {
            for position in (start + run)..<span.end where characters[position] == 0x60 { return nil }
        }
        return (character, run)
    }

    // MARK: Classification

    private mutating func classify(
        _ line: inout MarkdownBlocks.Line, span: Span, index: Int, spans: [Span],
        previous: MarkdownBlocks.Line?, afterBlank: Bool
    ) {
        let start = skipWhitespace(span.start, span.end)
        let indentColumns = columns(from: span.start, to: start)
        line.indent = NSRange(location: span.start, length: start - span.start)
        line.contentStart = start
        // Only a line that would belong to an open item reads as inside a list.
        let inList = stack.contains { $0.columns < indentColumns }
        let previousIsParagraph = previous?.kind == .paragraph && previous?.parent == nil && !afterBlank
        // A line indented by four columns with no list open is code, even if it starts with a marker.
        let blockIndentOK = indentColumns < 4 || (inList && indentColumns > 0)

        if delimiterPending {
            delimiterPending = false
            if isDelimiterRow(span) {
                line.kind = .tableRow
                tableOpen = true
                attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
                return
            }
        }
        if blockIndentOK,
           let end = rawBlockOpening(span: span, from: start, canInterrupt: !previousIsParagraph) {
            line.kind = .rawBlock
            attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
            tableOpen = false
            // A block that ends on its opening line has nothing after it to hide.
            if case .text(let ends) = end, contains(ends, in: span, from: start + 2) { return }
            rawBlock = (end, line.parent)
            return
        }
        if blockIndentOK, let opening = fenceOpening(span: span, from: start) {
            line.kind = .fence
            line.marker = NSRange(location: start, length: opening.length)
            attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
            fence = (opening.character, opening.length, line.parent)
            if line.parent != nil { hasAmbiguousBlocks = true }
            tableOpen = false
            return
        }
        if blockIndentOK, let level = headingLevel(span: span, from: start) {
            line.kind = .heading(level)
            line.marker = NSRange(location: start, length: level)
            line.contentStart = skipWhitespace(start + level, span.end)
            attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
            tableOpen = false
            return
        }
        if blockIndentOK, isRule(span: span, from: start, afterParagraph: previousIsParagraph) {
            line.kind = .rule
            attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
            tableOpen = false
            return
        }
        let previousIsText = !afterBlank && previous.map {
            $0.kind == .paragraph || ($0.isListItem && $0.contentRange.length > 0)
        } == true
        if blockIndentOK, let item = listMarker(
            span: span, from: start, indentColumns: indentColumns, previousIsParagraph: previousIsParagraph,
            startsNestedAfterText: strictNesting && previousIsText
                && (stack.last(where: { $0.columns <= indentColumns })?.columns ?? indentColumns) < indentColumns
        ) {
            classifyItem(&line, item: item, span: span, index: index, indentColumns: indentColumns)
            tableOpen = false
            return
        }
        if blockIndentOK, start < span.end, characters[start] == 0x3E {
            line.kind = .quote
            var cursor = start
            while true {
                cursor += 1
                if cursor < span.end && characters[cursor] == Self.space { cursor += 1 }
                let next = skipWhitespace(cursor, span.end)
                guard next < span.end, characters[next] == 0x3E else { break }
                cursor = next
            }
            line.marker = NSRange(location: start, length: cursor - start)
            line.contentStart = cursor
            attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
            tableOpen = false
            return
        }
        if blockIndentOK, isTableRow(span: span, index: index, spans: spans, afterBlank: afterBlank) {
            line.kind = .tableRow
            tableOpen = true
            // The parser reads a table in a text with Windows line breaks differently, in places
            // far from the table; such a text is styled whole.
            if sawCarriageReturn { hasAmbiguousBlocks = true }
            attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
            return
        }
        tableOpen = false
        if indentColumns >= 4 && !inList && (afterBlank || previous == nil || previous?.kind == .code) {
            line.kind = .code
            attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
            return
        }
        line.kind = .paragraph
        attach(&line, columns: indentColumns, afterBlank: afterBlank, previous: previous)
    }

    private func headingLevel(span: Span, from start: Int) -> Int? {
        var level = 0
        while start + level < span.end && characters[start + level] == 0x23 { level += 1 }
        guard level >= 1 && level <= 6 else { return nil }
        let after = start + level
        guard after == span.end || isWhitespace(characters[after]) else { return nil }
        return level
    }

    private func isRule(span: Span, from start: Int, afterParagraph: Bool) -> Bool {
        guard start < span.end else { return false }
        let character = characters[start]
        guard character == 0x2D || character == 0x2A || character == 0x5F else { return false }
        var count = 0
        for index in start..<span.end {
            let unit = characters[index]
            if unit == character { count += 1 } else if !isWhitespace(unit) { return false }
        }
        guard count >= 3 else { return false }
        // Unbroken dashes right under a paragraph underline it as a heading.
        if character == 0x2D && afterParagraph {
            var last = span.end
            while last > start && isWhitespace(characters[last - 1]) { last -= 1 }
            return last - start != count
        }
        return true
    }

    private mutating func isTableRow(span: Span, index: Int, spans: [Span], afterBlank: Bool) -> Bool {
        var hasPipe = false
        for position in span.start..<span.end where characters[position] == 0x7C { hasPipe = true; break }
        guard hasPipe else { return false }
        if tableOpen && !afterBlank { return true }
        guard index + 1 < spans.count, isDelimiterRow(spans[index + 1]) else { return false }
        delimiterPending = true
        return true
    }

    /// A row of dashes, colons and pipes with at least one pipe: a lone `-` or `---` is a list
    /// item or a rule, never the line under a table header.
    private func isDelimiterRow(_ span: Span) -> Bool {
        var sawDash = false
        var sawPipe = false
        for position in span.start..<span.end {
            switch characters[position] {
            case 0x2D: sawDash = true
            case 0x7C: sawPipe = true
            case 0x3A, Self.space, Self.tab: continue
            default: return false
            }
        }
        return sawDash && sawPipe
    }

    // MARK: Items

    private struct Marker {
        var kind: MarkdownBlocks.Kind
        var marker: NSRange
        var contentStart: Int
        var checkbox: NSRange?
        var checked: Bool
        var number: Int?
        var character: unichar
    }

    private func listMarker(
        span: Span, from start: Int, indentColumns: Int, previousIsParagraph: Bool, startsNestedAfterText: Bool
    ) -> Marker? {
        guard start < span.end else { return nil }
        let first = characters[start]
        var markerEnd = start
        var kind = MarkdownBlocks.Kind.bullet
        var number: Int?
        if first == 0x2D || first == 0x2A || first == 0x2B {
            markerEnd = start + 1
        } else if first >= 0x30 && first <= 0x39 {
            var digits = 0
            var value = 0
            while start + digits < span.end, characters[start + digits] >= 0x30, characters[start + digits] <= 0x39, digits < 10 {
                value = value * 10 + Int(characters[start + digits] - 0x30)
                digits += 1
            }
            guard digits <= 9, start + digits < span.end else { return nil }
            let delimiter = characters[start + digits]
            guard delimiter == 0x2E || delimiter == 0x29 else { return nil }
            markerEnd = start + digits + 1
            kind = .ordered
            number = value
        } else {
            return nil
        }
        guard markerEnd == span.end || isWhitespace(characters[markerEnd]) else { return nil }
        let contentStart = skipWhitespace(markerEnd, span.end)
        let empty = contentStart == span.end
        if stack.isEmpty && previousIsParagraph {
            // Indented code cannot interrupt a paragraph, so an indented marker is only text.
            if indentColumns >= 4 { return nil }
            // A list can interrupt a paragraph only when it is not empty and, if ordered, starts at 1.
            if empty { return nil }
            if kind == .ordered && number != 1 { return nil }
        }
        if startsNestedAfterText {
            // The same rule inside an item: a new numbered list in the middle of its text must
            // start at 1, so "1986. That year" is text.
            if kind == .ordered && number != 1 { return nil }
        }
        var marker = Marker(
            kind: kind, marker: NSRange(location: start, length: markerEnd - start), contentStart: contentStart,
            checkbox: nil, checked: false, number: number, character: characters[markerEnd - 1])
        if contentStart + 3 <= span.end,
           characters[contentStart] == 0x5B, characters[contentStart + 2] == 0x5D {
            let state = characters[contentStart + 1]
            let tail = contentStart + 3
            if (state == Self.space || state == 0x78 || state == 0x58),
               tail == span.end || isWhitespace(characters[tail]) {
                // An ordered item with a box stays ordered, for its number; the box is what makes it a task.
                if kind == .bullet { marker.kind = .task }
                marker.checkbox = NSRange(location: contentStart, length: 3)
                marker.checked = state != Self.space
                marker.contentStart = skipWhitespace(tail, span.end)
            }
        }
        return marker
    }

    private mutating func classifyItem(
        _ line: inout MarkdownBlocks.Line, item: Marker, span: Span, index: Int, indentColumns: Int
    ) {
        while let top = stack.last, top.columns > indentColumns { stack.removeLast() }
        var depth = 0
        var parent: Int?
        if let top = stack.last, top.columns == indentColumns {
            depth = top.depth
            parent = top.parent
            stack.removeLast()
        } else if let top = stack.last {
            depth = top.depth + 1
            parent = top.line
        } else {
            lastSibling.removeAll()
        }
        stack.append(Item(columns: indentColumns, depth: depth, line: index, parent: parent))

        let key = Int(item.character) + (item.kind == .ordered ? 1000 : 0)
        let parentKey = parent ?? -1
        if let sibling = lastSibling[parentKey], sibling.key == key {
            line.position = sibling.position + 1
            line.runStart = sibling.runStart
        } else {
            line.position = 0
            line.runStart = index
        }
        lastSibling[parentKey] = Sibling(runStart: line.runStart ?? index, position: line.position, key: key)

        line.kind = item.kind
        line.depth = depth
        line.parent = parent
        line.marker = item.marker
        line.contentStart = item.contentStart
        line.checkbox = item.checkbox
        line.isChecked = item.checked
        line.number = item.number
        line.markerCharacter = item.character
        let root = parent.flatMap { lines[$0].treeRoot } ?? (line.runStart ?? index)
        line.treeRoot = root
        line.startsChunk = depth == 0

        if depth == 1, unitByRoot[root] == nil, let parent = parent {
            unitByRoot[root] = unit(ofChild: line.indent, under: lines[parent].indent)
        }
    }

    private func unit(ofChild child: NSRange, under parent: NSRange) -> MarkdownBlocks.IndentUnit {
        var offset = 0
        while offset < parent.length, offset < child.length,
              characters[parent.location + offset] == characters[child.location + offset] { offset += 1 }
        let extra = NSRange(location: child.location + offset, length: child.length - offset)
        if extra.length == 0 { return .tab }
        if characters[extra.location] == Self.tab { return .tab }
        return .spaces(extra.length)
    }

    /// Places a line that is not an item inside the open list when it belongs to it, and ends
    /// the list when it does not.
    private mutating func attach(
        _ line: inout MarkdownBlocks.Line, columns: Int, afterBlank: Bool, previous: MarkdownBlocks.Line?
    ) {
        var owner: Item?
        if !stack.isEmpty {
            // Text right under an item carries on its paragraph, however far it is indented.
            let previousHasText = previous.map { !($0.isListItem && $0.contentRange.length == 0) } ?? false
            let carriesOn = !afterBlank && line.kind == .paragraph && previousHasText
                && (previous?.isListItem == true || previous?.kind == .paragraph)
            if carriesOn {
                owner = stack.last
            } else if columns > 0 {
                owner = stack.last { $0.columns < columns }
            }
        }
        if let owner = owner {
            line.parent = owner.line
            line.depth = owner.depth
            line.treeRoot = lines[owner.line].treeRoot
            return
        }
        if !stack.isEmpty {
            stack.removeAll()
            lastSibling.removeAll()
        }
        line.startsChunk = afterBlank
    }
}
