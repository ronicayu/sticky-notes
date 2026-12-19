import AppKit
import Markdown

extension NSAttributedString.Key {
    /// Marks a range as a markdown marker. Value is a `MarkerScope` holding the
    /// element's full scope (e.g. for `**bold**`, the range covering both `**`s
    /// and the inner text). When the cursor / selection is inside the scope the
    /// markers stay visible; otherwise they get the `mdHidden` flag.
    static let mdMarkerScope = NSAttributedString.Key("mdMarkerScope")

    /// Set on glyph ranges that the layout manager should collapse to zero width.
    static let mdHidden = NSAttributedString.Key("mdHidden")
}

/// The range of the element a marker belongs to. A class so that restyling one
/// paragraph can move the scopes of everything after it, when text was typed
/// before them, without writing attributes into those runs: a write would make
/// the layout manager redo the layout of all that text. Equality is identity,
/// so changing `range` never changes how the storage files the value.
final class MarkerScope: NSObject {
    var range: NSRange
    init(_ range: NSRange) { self.range = range }
}

/// Colors and metrics shared by the styler and the views that host it.
extension MarkdownStyler {
    static var linkColor: NSColor {
        Appearance.isDark
            ? NSColor(srgbRed: 0.51, green: 0.74, blue: 1.0, alpha: 1.0)
            : NSColor(srgbRed: 0.13, green: 0.38, blue: 0.78, alpha: 1.0)
    }
}

/// WYSIWYG markdown styling for an `NSTextView`. Applies live styling, tracks
/// marker ranges so the layout manager can hide them when the cursor is not
/// editing that element, à la Obsidian / TickTick live-preview.
///
/// Parsing is done by Apple's `swift-markdown` (CommonMark + GFM AST). The
/// regex-based approach this replaced mis-handled nested emphasis (`***x***`),
/// escaped markers (`\*x\*`), and markers inside code spans.
@MainActor
enum MarkdownStyler {
    /// Body text size. Follows the user's ⌘+ / ⌘- choice; heading sizes and
    /// the code font are derived from it so the whole note scales together.
    /// `AppDelegate` sets it from its `Settings` at launch and on every change.
    static var baseFontSize: CGFloat = Settings.defaultBodyFontSize

    /// Spacing that keeps multi-line notes from reading as a wall of text.
    static let lineHeightMultiple: CGFloat = 1.14
    static let paragraphSpacing: CGFloat = 4

    /// Height of one line of body text as the editor lays it out.
    static func bodyLineHeight() -> CGFloat {
        let font = NSFont.systemFont(ofSize: baseFontSize)
        return ceil(NSLayoutManager().defaultLineHeight(for: font) * lineHeightMultiple)
    }

    static func bodyParagraphStyle() -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        style.paragraphSpacing = paragraphSpacing
        return style
    }

    /// Exported so other views can match the body text tone (cursor, typing
    /// attrs). Computed rather than stored: note windows paint their own paper
    /// and text, so every tone has to be re-derived when the system flips
    /// between light and dark.
    static var bodyTextColor: NSColor {
        Appearance.isDark
            ? NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1.0)
            : NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 1.0)
    }

    fileprivate static var markerColor: NSColor {
        Appearance.isDark
            ? NSColor.white.withAlphaComponent(0.35)
            : NSColor.black.withAlphaComponent(0.28)
    }
    fileprivate static var bodyColor: NSColor { bodyTextColor }
    fileprivate static var codeColor: NSColor {
        Appearance.isDark
            ? NSColor(srgbRed: 0.95, green: 0.68, blue: 0.82, alpha: 1.0)
            : NSColor(srgbRed: 0.42, green: 0.18, blue: 0.32, alpha: 1.0)
    }

    /// Re-style the entire text storage. Caller should subsequently call
    /// `updateMarkerVisibility(in:selection:)` to apply the hidden flag.
    static func apply(to textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        apply(to: storage)
    }

    /// Storage-level entry point. Split out from `apply(to:)` so styling can be
    /// exercised without a view hierarchy.
    static func apply(to storage: NSTextStorage) {
        let full = NSRange(location: 0, length: storage.length)
        guard full.length > 0 else { return }

        storage.beginEditing()
        defer { storage.endEditing() }

        // Reset baseline (clears prior markers/attributes).
        storage.setAttributes([
            .font: baseFont(),
            .foregroundColor: bodyColor,
            .paragraphStyle: bodyParagraphStyle()
        ], range: full)

        let source = storage.string
        let document = Document(parsing: source)
        let table = LineOffsetTable(source)
        var visitor = StylingVisitor(
            storage: storage, source: source as NSString, table: table,
            baseFontSize: baseFontSize, baseFont: baseFont(),
            markerColor: markerColor, bodyColor: bodyTextColor,
            linkColor: linkColor, codeColor: codeColor,
            bodyParagraphStyle: bodyParagraphStyle(), listMarkerColor: Appearance.secondaryInk
        )
        visitor.visit(document)

        // Checkbox lines: tag the "- [ ] " / "- [x] " prefix so the editor can
        // hide the source markdown and overlay-draw a real checkbox. Kept as a
        // regex pass — it has app-specific kerning + foreground-clear semantics
        // that don't belong in the AST walk.
        applyCheckboxes(in: storage, full: full)

        // Bare URLs aren't links to CommonMark without the autolink extension,
        // but people type them constantly. Detect them separately, skipping
        // anything the AST already turned into a link.
        applyBareURLs(in: storage, full: full)
        applyWikiLinks(in: storage, full: full)
    }

    // Compiled once: building them per keystroke was a large share of a restyle.
    private static let wikiLinkRegex = try? NSRegularExpression(pattern: #"\[\[([^\[\]\n]+)\]\]"#)
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let checkboxRegex = try? NSRegularExpression(
        // `\s` also matches a newline, which let a match span two
        // lines and paint the user\'s text invisible.
        pattern: #"^[ \t]*-[ \t]\[([ xX])\](?:[ \t]|$)"#,
        options: [.anchorsMatchLines]
    )

    /// `[[Some Note]]` — Obsidian's link syntax, which CommonMark sees as
    /// nested bracket text. Encoded as a `stickynotes-wiki:` URL so the click
    /// handler can decide between opening one of our notes and handing off to
    /// Obsidian.
    private static func applyWikiLinks(in storage: NSTextStorage, full: NSRange) {
        guard let regex = wikiLinkRegex else { return }
        let ns = storage.string as NSString

        for match in regex.matches(in: storage.string, range: full) {
            let whole = match.range
            let inner = match.range(at: 1)
            // A wiki link inside a code span is literal text.
            if let font = storage.attribute(.font, at: whole.location, effectiveRange: nil) as? NSFont,
               font.fontDescriptor.symbolicTraits.contains(.monoSpace) { continue }

            let target = ns.substring(with: inner)
            guard let url = WikiLink.url(for: target) else { continue }

            let scope = MarkerScope(whole)
            for marker in [NSRange(location: whole.location, length: 2),
                           NSRange(location: whole.location + whole.length - 2, length: 2)] {
                storage.addAttributes([
                    .foregroundColor: markerColor,
                    .mdMarkerScope: scope
                ], range: marker)
            }
            storage.addAttributes([
                .link: url,
                .foregroundColor: linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: inner)
        }
    }

    /// Looked for one paragraph at a time. Run over the whole text, the detector
    /// can answer differently depending on what else is in it: one odd address
    /// with a backtick in it made it report no links at all. A paragraph on its own
    /// gives the same answer in a full restyle and in a restyle of a few paragraphs.
    private static func applyBareURLs(in storage: NSTextStorage, full: NSRange) {
        guard let detector = linkDetector else { return }
        let text = storage.string as NSString
        for paragraph in MarkdownRestyler.paragraphRanges(in: text) {
            let chunk = text.substring(with: paragraph)
            for match in detector.matches(in: chunk, range: NSRange(location: 0, length: (chunk as NSString).length)) {
                guard let url = match.url else { continue }
                let range = NSRange(location: paragraph.location + match.range.location, length: match.range.length)
                if storage.attribute(.link, at: range.location, effectiveRange: nil) != nil { continue }
                // Inside a code span the text is deliberately literal.
                if let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont,
                   font.fontDescriptor.symbolicTraits.contains(.monoSpace) { continue }
                storage.addAttributes([
                    .link: url,
                    .foregroundColor: linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ], range: range)
            }
        }
    }

    /// Sets/removes `mdHidden` on the tagged marker ranges based on whether the
    /// caret/selection currently sits inside the marker's scope. `range` limits
    /// the work to the text whose answer may have changed; nil means all of it.
    static func updateMarkerVisibility(in storage: NSTextStorage, selection: NSRange, within range: NSRange? = nil) {
        let full = NSRange(location: 0, length: storage.length)
        let scanned = range.map { NSIntersectionRange($0, full) } ?? full
        guard scanned.length > 0 else { return }

        storage.beginEditing()
        defer { storage.endEditing() }

        storage.removeAttribute(.mdHidden, range: scanned)

        storage.enumerateAttribute(.mdMarkerScope, in: scanned, options: []) { value, markerRange, _ in
            guard let scope = (value as? MarkerScope)?.range else { return }
            if !selectionTouches(scope: scope, selection: selection) {
                storage.addAttribute(.mdHidden, value: true, range: markerRange)
            }
        }
    }

    private static func selectionTouches(scope: NSRange, selection: NSRange) -> Bool {
        let selStart = selection.location
        let selEnd = selection.location + selection.length
        let scopeEnd = scope.location + scope.length
        return selStart <= scopeEnd && selEnd >= scope.location
    }

    // MARK: - Checkboxes

    private static func applyCheckboxes(in storage: NSTextStorage, full: NSRange) {
        guard let regex = checkboxRegex else { return }

        let plain = storage.string
        let nsstring = plain as NSString
        let matches = regex.matches(in: plain, range: full)

        // The bracket char ("x"/"X" or " ") has different glyph widths in
        // SF, so checked vs unchecked markers normally consume different
        // horizontal space — making body text after them visually
        // misaligned. Compensate with negative kerning on the wider char.
        let attrFont = baseFont()
        let xWidth = ("x" as NSString).size(withAttributes: [.font: attrFont]).width
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: attrFont]).width
        let widthDelta = xWidth - spaceWidth

        for match in matches {
            let bracketRange = match.range(at: 1)
            let bracket = nsstring.substring(with: bracketRange)
            let isChecked = bracket.lowercased() == "x"

            // Only the run matters to readers; the length keeps the value free of
            // positions, which move when text is typed before it.
            storage.addAttribute(.checkboxRange, value: NSValue(range: NSRange(location: 0, length: match.range.length)), range: match.range)
            storage.addAttribute(.checkboxChecked, value: isChecked, range: match.range)
            // Make the markdown source itself invisible (still counted in
            // layout for natural width). The TodoTextView paints a real
            // checkbox over the same span.
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: match.range)

            // Compress the trailing kern of "x" so its effective width
            // matches a literal space — keeps body text aligned across
            // checked/unchecked rows.
            if isChecked && widthDelta > 0 {
                storage.addAttribute(.kern, value: -widthDelta, range: bracketRange)
            }
        }
    }

    // MARK: - Fonts

    fileprivate static func baseFont() -> NSFont {
        NSFont.systemFont(ofSize: baseFontSize)
    }

    fileprivate static func italicFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        if let descriptor = base.fontDescriptor.withSymbolicTraits(.italic) as NSFontDescriptor?,
           let font = NSFont(descriptor: descriptor, size: size) {
            return font
        }
        return base
    }
}

// MARK: - Source range mapping

/// Converts swift-markdown `SourceRange` (1-based line/column where column is
/// a UTF-8 byte offset within the line) into the `NSRange` (UTF-16 offsets)
/// that NSAttributedString uses.
private struct LineOffsetTable {
    private let source: String
    /// UTF-8 byte offset of the first character of each line. Index 0 unused;
    /// index N corresponds to line N (1-based, matching swift-markdown).
    private let utf8LineStarts: [Int]
    /// UTF-16 unit offset of the first character of each line, parallel to
    /// `utf8LineStarts`.
    private let utf16LineStarts: [Int]
    /// Scalar index of the first character of each line, parallel to the two
    /// offset tables. Without it, resolving a position meant walking the
    /// scalars from the start of the document every single time — which, once
    /// per AST node, made styling quadratic in the note's length.
    private let scalarLineStarts: [String.UnicodeScalarView.Index]
    /// Where the paragraph (the lines between blank lines) holding each line
    /// starts and ends, in UTF-16 units, parallel to the tables above. A blank
    /// line's bounds are empty.
    private let paragraphBounds: [Range<Int>]

    init(_ source: String) {
        self.source = source
        let scalars = source.unicodeScalars
        var u8: [Int] = [0, 0]
        var u16: [Int] = [0, 0]
        var starts: [String.UnicodeScalarView.Index] = [scalars.startIndex, scalars.startIndex]
        var blankLines: [Bool] = [true]
        var lineIsBlank = true
        var u8Cursor = 0
        var u16Cursor = 0
        var i = scalars.startIndex
        while i < scalars.endIndex {
            let scalar = scalars[i]
            u8Cursor += UTF8.width(scalar)
            u16Cursor += UTF16.width(scalar)
            scalars.formIndex(after: &i)
            if scalar == "\n" {
                u8.append(u8Cursor)
                u16.append(u16Cursor)
                starts.append(i)
                blankLines.append(lineIsBlank)
                lineIsBlank = true
            } else if scalar != " " && scalar != "\t" && scalar != "\r" {
                lineIsBlank = false
            }
        }
        blankLines.append(lineIsBlank)
        self.utf8LineStarts = u8
        self.utf16LineStarts = u16
        self.scalarLineStarts = starts

        var bounds = [Range<Int>](repeating: 0..<0, count: u16.count)
        var line = 1
        while line < u16.count {
            guard !blankLines[line] else {
                bounds[line] = u16[line]..<u16[line]
                line += 1
                continue
            }
            var last = line
            while last + 1 < u16.count && !blankLines[last + 1] { last += 1 }
            let end = last + 1 < u16.count ? u16[last + 1] : u16Cursor
            for member in line...last { bounds[member] = u16[line]..<end }
            line = last + 1
        }
        self.paragraphBounds = bounds
    }

    func paragraphBounds(ofLine line: Int) -> Range<Int>? {
        guard line >= 1 && line < paragraphBounds.count else { return nil }
        return paragraphBounds[line]
    }

    /// Like `nsRange`, but nil when the range does not lie within the paragraph its
    /// first line is in. swift-markdown puts inline nodes on the continuation
    /// lines of a list item or quote too far right by the width of the item's
    /// marker, so the range of the last words of a line can land in the next
    /// paragraph. Styling it would colour text that has nothing to do with it.
    func nsRangeWithinParagraph(_ range: SourceRange) -> NSRange? {
        guard let found = nsRange(range) else { return nil }
        let line = range.lowerBound.line
        guard line >= 1 && line < paragraphBounds.count else { return nil }
        let bounds = paragraphBounds[line]
        guard found.location >= bounds.lowerBound, NSMaxRange(found) <= bounds.upperBound else { return nil }
        return found
    }

    func nsRange(_ range: SourceRange) -> NSRange? {
        guard let start = utf16Offset(line: range.lowerBound.line, column: range.lowerBound.column),
              let end   = utf16Offset(line: range.upperBound.line, column: range.upperBound.column) else {
            return nil
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    /// `nsRange` with the start and end columns moved left by the given numbers of
    /// bytes, for ranges swift-markdown placed too far right.
    func nsRange(_ range: SourceRange, startShift: Int, endShift: Int) -> NSRange? {
        guard let start = utf16Offset(line: range.lowerBound.line, column: range.lowerBound.column - startShift),
              let end = utf16Offset(line: range.upperBound.line, column: range.upperBound.column - endShift),
              end >= start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private func utf16Offset(line: Int, column: Int) -> Int? {
        guard line >= 1 && line < utf16LineStarts.count else { return nil }
        if column <= 1 { return utf16LineStarts[line] }

        let lineU8Start = utf8LineStarts[line]
        let targetU8 = lineU8Start + (column - 1)

        // Walk unicode scalars within this line, summing UTF-8 and UTF-16
        // widths in lockstep, until we've consumed `column - 1` UTF-8 bytes.
        guard line < scalarLineStarts.count else { return nil }
        let lineStartScalar = scalarLineStarts[line]

        var u8 = lineU8Start
        var u16 = utf16LineStarts[line]
        var i = lineStartScalar
        while u8 < targetU8 && i < source.unicodeScalars.endIndex {
            let scalar = source.unicodeScalars[i]
            u8 += UTF8.width(scalar)
            u16 += UTF16.width(scalar)
            source.unicodeScalars.formIndex(after: &i)
        }
        return u16
    }
}

// MARK: - AST walker

/// Walks a swift-markdown `Document` and applies live-preview styling to the
/// underlying `NSTextStorage`. Block-level nodes (Heading, ListItem) are styled
/// from the source line because their AST `range` includes child paragraphs
/// that we don't want to repaint. Inline nodes (Strong, Emphasis, Strikethrough,
/// InlineCode) get their full marker-and-content range from the AST.
///
/// Holds no main-actor state: the sizes and colours it needs are read by the
/// caller and passed in, so the visitor conforms to `MarkupWalker` as it is.
private struct StylingVisitor: MarkupWalker {
    let storage: NSTextStorage
    let source: NSString
    let table: LineOffsetTable
    let baseFontSize: CGFloat
    let baseFont: NSFont
    let markerColor: NSColor
    let bodyColor: NSColor
    let linkColor: NSColor
    let codeColor: NSColor
    let bodyParagraphStyle: NSParagraphStyle
    /// List numbers and bullets are content, so they get more contrast than syntax markers.
    let listMarkerColor: NSColor

    // MARK: Block

    mutating func visitHeading(_ heading: Heading) {
        guard let range = heading.range, let nsr = table.nsRange(range) else {
            descendInto(heading)
            return
        }
        let lineRange = trimmedLineRange(at: nsr.location)
        guard lineRange.length > 0 else {
            descendInto(heading)
            return
        }
        let line = source.substring(with: lineRange)
        // Only style ATX headings (# / ## / ###). Setext headings (=== / ---)
        // aren't part of the app's UX surface; leave them alone.
        let markerLen: Int
        let fontSize: CGFloat
        let weight: NSFont.Weight
        if line.hasPrefix("# ") {
            markerLen = 2; fontSize = baseFontSize + 7; weight = .bold
        } else if line.hasPrefix("## ") {
            markerLen = 3; fontSize = baseFontSize + 4; weight = .semibold
        } else if line.hasPrefix("### ") {
            markerLen = 4; fontSize = baseFontSize + 1; weight = .semibold
        } else {
            descendInto(heading)
            return
        }

        let markerRange = NSRange(location: lineRange.location, length: min(markerLen, lineRange.length))
        storage.addAttributes([
            .foregroundColor: markerColor,
            .font: baseFont,
            .mdMarkerScope: MarkerScope(lineRange)
        ], range: markerRange)

        let textStart = lineRange.location + markerLen
        let textLen = max(0, lineRange.length - markerLen)
        if textLen > 0 {
            storage.addAttribute(
                .font,
                value: NSFont.systemFont(ofSize: fontSize, weight: weight),
                range: NSRange(location: textStart, length: textLen)
            )
        }

        descendInto(heading)
    }

    mutating func visitListItem(_ item: ListItem) {
        // Checkbox items are owned by `applyCheckboxes` — skip the marker
        // styling but still descend so any nested emphasis / code gets styled.
        if item.checkbox != nil {
            descendInto(item)
            return
        }
        guard let range = item.range, let nsr = table.nsRange(range) else {
            descendInto(item)
            return
        }
        let lineRange = trimmedLineRange(at: nsr.location)
        guard lineRange.length > 0 else {
            descendInto(item)
            return
        }
        let line = source.substring(with: lineRange)
        let leadingWhitespace = line.prefix(while: { $0 == " " || $0 == "\t" }).count
        let body = line.dropFirst(leadingWhitespace)

        if body.hasPrefix("- ") || body.hasPrefix("* ") {
            applyListMarker(
                lineRange: lineRange,
                markerStart: lineRange.location + leadingWhitespace,
                markerLength: 2,
                headIndent: 14
            )
        } else if let markerLen = orderedListMarkerLength(body) {
            applyListMarker(
                lineRange: lineRange,
                markerStart: lineRange.location + leadingWhitespace,
                markerLength: markerLen,
                headIndent: CGFloat(markerLen) * 8
            )
        }
        descendInto(item)
    }

    private func applyListMarker(lineRange: NSRange, markerStart: Int, markerLength: Int, headIndent: CGFloat) {
        let markerRange = NSRange(location: markerStart, length: markerLength)
        storage.addAttribute(.foregroundColor, value: listMarkerColor, range: markerRange)

        let para = (bodyParagraphStyle.mutableCopy() as? NSMutableParagraphStyle)
            ?? NSMutableParagraphStyle()
        para.headIndent = headIndent
        para.firstLineHeadIndent = 0
        storage.addAttribute(.paragraphStyle, value: para, range: lineRange)
    }

    private func orderedListMarkerLength(_ text: Substring) -> Int? {
        var digits = 0
        for ch in text {
            if ch.isNumber { digits += 1 } else { break }
        }
        guard digits > 0 else { return nil }
        let after = text.index(text.startIndex, offsetBy: digits)
        guard after < text.endIndex, text[after] == "." else { return nil }
        let space = text.index(after: after)
        guard space < text.endIndex, text[space] == " " else { return nil }
        return digits + 2
    }

    // MARK: Inline

    mutating func visitStrong(_ strong: Strong) {
        applyInlineMarker(node: strong, markerLen: 2, fontTraits: .bold)
        descendInto(strong)
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) {
        applyInlineMarker(node: emphasis, markerLen: 1, fontTraits: .italic)
        descendInto(emphasis)
    }

    mutating func visitStrikethrough(_ strike: Strikethrough) {
        applyInlineMarker(node: strike, markerLen: 2, innerAttrs: [
            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            .strikethroughColor: bodyColor
        ])
        descendInto(strike)
    }

    /// `[text](url)` — the visible text keeps link styling, while the brackets
    /// and the destination hide together when the caret is elsewhere, so a
    /// note reads as prose until you go to edit the link.
    mutating func visitLink(_ link: Markdown.Link) {
        guard let range = link.range, let nsr = table.nsRangeWithinParagraph(range) else {
            descendInto(link)
            return
        }
        let text = source.substring(with: nsr)
        guard text.hasPrefix("["), let closeBracket = text.range(of: "](") else {
            descendInto(link)
            return
        }

        let leadLength = 1
        // Offsets here index into the text storage, which counts UTF-16 units.
        // Measuring in Characters instead makes every emoji in the link text
        // pull the marker range one unit to the left, hiding a character the
        // user typed.
        let trailStart = text.utf16.distance(from: text.startIndex, to: closeBracket.lowerBound)
        let trailLength = (text as NSString).length - trailStart
        guard trailLength > 0, nsr.length > leadLength + trailLength else {
            descendInto(link)
            return
        }

        let scope = MarkerScope(nsr)
        markMarker(NSRange(location: nsr.location, length: leadLength), scope: scope)
        markMarker(NSRange(location: nsr.location + trailStart, length: trailLength), scope: scope)

        let inner = NSRange(location: nsr.location + leadLength, length: trailStart - leadLength)
        if inner.length > 0 {
            var attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
            if let destination = link.destination, let url = URL(string: destination) {
                attrs[.link] = url
            }
            storage.addAttributes(attrs, range: inner)
        }
        descendInto(link)
    }

    private func markMarker(_ range: NSRange, scope: MarkerScope) {
        storage.addAttributes([
            .foregroundColor: markerColor,
            .mdMarkerScope: scope
        ], range: range)
    }

    mutating func visitInlineCode(_ code: InlineCode) {
        // Backtick spans can be opened with ``one``, ``two``, etc. Recover
        // marker length from the source rather than assuming 1.
        guard let nsr = locateInline(code, isValid: { backtickRunLength(in: $0) != nil }),
              let backticks = backtickRunLength(in: nsr) else { return }
        applyInlineMarkerRange(
            nsr,
            markerLen: backticks,
            innerAttrs: [
                .font: NSFont.monospacedSystemFont(ofSize: baseFontSize - 1, weight: .regular),
                .foregroundColor: codeColor
            ]
        )
    }

    /// The length of the backtick run that opens and closes a code span at `range`,
    /// or nil when the source there is not such a span.
    private func backtickRunLength(in range: NSRange) -> Int? {
        var length = 0
        while length < range.length, source.character(at: range.location + length) == 0x60 { length += 1 }
        guard length > 0, range.length >= length * 2 else { return nil }
        for offset in 1...length where source.character(at: NSMaxRange(range) - offset) != 0x60 { return nil }
        return length
    }

    /// Whether `range` begins and ends with the same run of `length` emphasis
    /// characters (`*`, `_` or `~`).
    private func hasMatchingDelimiters(_ range: NSRange, length: Int) -> Bool {
        guard range.length >= length * 2 else { return false }
        let first = source.character(at: range.location)
        guard first == 0x2A || first == 0x5F || first == 0x7E else { return false }
        for offset in 0..<length {
            if source.character(at: range.location + offset) != first { return false }
            if source.character(at: NSMaxRange(range) - length + offset) != first { return false }
        }
        return true
    }

    /// Where an inline node really is. swift-markdown places a node on a
    /// continuation line of a list item or quote too far right, by the width in
    /// bytes of the item's marker; the start and the end are each moved left until
    /// the source there looks like the node's delimiters. A node whose delimiters
    /// are nowhere is left alone, so that no letter of the text is ever taken for
    /// a marker.
    private func locateInline(_ node: Markup, isValid: (NSRange) -> Bool) -> NSRange? {
        guard let range = node.range,
              let bounds = table.paragraphBounds(ofLine: range.lowerBound.line) else { return nil }
        let widest = 16
        for startShift in 0...min(widest, max(0, range.lowerBound.column - 1)) {
            for endShift in 0...min(widest, max(0, range.upperBound.column - 1)) {
                guard let candidate = table.nsRange(range, startShift: startShift, endShift: endShift),
                      candidate.location >= bounds.lowerBound, NSMaxRange(candidate) <= bounds.upperBound,
                      NSMaxRange(candidate) <= source.length, isValid(candidate) else { continue }
                return candidate
            }
        }
        return nil
    }

    private func applyInlineMarker(
        node: Markup,
        markerLen: Int,
        innerAttrs: [NSAttributedString.Key: Any] = [:],
        fontTraits: NSFontDescriptor.SymbolicTraits = []
    ) {
        guard let nsr = locateInline(node, isValid: { hasMatchingDelimiters($0, length: markerLen) }) else { return }
        applyInlineMarkerRange(nsr, markerLen: markerLen, innerAttrs: innerAttrs, fontTraits: fontTraits)
    }

    private func applyInlineMarkerRange(
        _ nsr: NSRange,
        markerLen: Int,
        innerAttrs: [NSAttributedString.Key: Any] = [:],
        fontTraits: NSFontDescriptor.SymbolicTraits = []
    ) {
        let scope = MarkerScope(nsr)
        let lead  = NSRange(location: nsr.location, length: markerLen)
        let trail = NSRange(location: nsr.location + nsr.length - markerLen, length: markerLen)
        storage.addAttributes([
            .foregroundColor: markerColor,
            .mdMarkerScope: scope
        ], range: lead)
        storage.addAttributes([
            .foregroundColor: markerColor,
            .mdMarkerScope: scope
        ], range: trail)

        let innerLen = nsr.length - markerLen * 2
        guard innerLen > 0 else { return }
        let inner = NSRange(location: nsr.location + markerLen, length: innerLen)
        if !innerAttrs.isEmpty {
            storage.addAttributes(innerAttrs, range: inner)
        }
        if !fontTraits.isEmpty {
            addFontTraits(fontTraits, in: inner)
        }
    }

    /// Merge symbolic traits into whatever font each sub-run already carries,
    /// rather than overwriting it. Nested emphasis (`***x***`) visits Strong
    /// then Emphasis over the same text; replacing the font would drop the
    /// outer trait and render bold-italic as italic.
    private func addFontTraits(_ traits: NSFontDescriptor.SymbolicTraits, in range: NSRange) {
        storage.enumerateAttribute(.font, in: range, options: []) { value, subrange, _ in
            let current = (value as? NSFont) ?? baseFont
            var merged = current.fontDescriptor.symbolicTraits
            merged.formUnion(traits)
            let descriptor = current.fontDescriptor.withSymbolicTraits(merged)
            if let font = NSFont(descriptor: descriptor, size: current.pointSize) {
                storage.addAttribute(.font, value: font, range: subrange)
            }
        }
    }

    // MARK: Line range helper

    /// Returns the range of the line containing `location`, *excluding* the
    /// trailing newline. Matches the geometry of `NSString.enumerateSubstrings(.byLines)`
    /// that the previous regex-based block styler used.
    private func trimmedLineRange(at location: Int) -> NSRange {
        let probe = NSRange(location: max(0, min(location, source.length)), length: 0)
        let lr = source.lineRange(for: probe)
        var len = lr.length
        if len > 0 {
            let last = source.character(at: lr.location + len - 1)
            if last == 0x0A {
                len -= 1
                if len > 0 && source.character(at: lr.location + len - 1) == 0x0D {
                    len -= 1
                }
            }
        }
        return NSRange(location: lr.location, length: len)
    }
}

/// Collapses glyphs tagged `mdHidden` to nothing.
///
/// The `mdHidden` attribute only marks text; something has to act on it, and
/// that is a layout manager delegate. `MarkdownEditorController` installs one
/// on every editor; read-only surfaces, like the quick switcher's preview, use
/// it too, so a note reads the same everywhere instead of showing its markdown.
final class HiddenMarkerLayoutDelegate: NSObject, NSLayoutManagerDelegate {
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes charIndexes: UnsafePointer<Int>,
        font aFont: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard let storage = layoutManager.textStorage else { return 0 }

        var modified = false
        var newProps = [NSLayoutManager.GlyphProperty](repeating: .null, count: glyphRange.length)
        for i in 0..<glyphRange.length {
            var prop = props[i]
            let charIndex = charIndexes[i]
            if charIndex < storage.length,
               storage.attributes(at: charIndex, effectiveRange: nil)[.mdHidden] != nil {
                prop = .null
                modified = true
            }
            newProps[i] = prop
        }
        guard modified else { return 0 }

        newProps.withUnsafeBufferPointer { buffer in
            layoutManager.setGlyphs(
                glyphs,
                properties: buffer.baseAddress!,
                characterIndexes: charIndexes,
                font: aFont,
                forGlyphRange: glyphRange
            )
        }
        return glyphRange.length
    }
}
