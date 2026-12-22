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

    /// The leading whitespace of a list line. It is drawn as the paragraph's indent
    /// instead, so it is collapsed whatever the caret is doing.
    static let mdIndent = NSAttributedString.Key("mdIndent")

    /// A list bullet written as `-`, `*` or `+`, which the layout manager draws as `•`.
    static let mdBullet = NSAttributedString.Key("mdBullet")

    /// Text the caret never stops inside: a list line's hidden indent, and its marker with
    /// the checkbox and the spaces after it. The value tells the two apart, so that the two
    /// runs stay two runs.
    static let mdAtomic = NSAttributedString.Key("mdAtomic")

    /// Lines of a code block, which the layout manager draws a tinted block behind.
    static let mdCodeBlock = NSAttributedString.Key("mdCodeBlock")

    /// A line of a quote; the value is how many quotes deep it is. The layout manager draws a bar
    /// for each level.
    static let mdQuoteDepth = NSAttributedString.Key("mdQuoteDepth")

    /// A horizontal rule: its text is hidden while the caret is elsewhere, and a line is drawn.
    static let mdRule = NSAttributedString.Key("mdRule")

    /// The text of a code span, which the layout manager draws a rounded tint behind.
    static let mdInlineCode = NSAttributedString.Key("mdInlineCode")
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

    /// Whether every note shows its Markdown as plain source: no hidden markers, no `•`,
    /// no drawn checkboxes. Fonts, colours and heading sizes stay. `AppDelegate` sets it from
    /// `Settings` at launch and on every change.
    static var showsSource = false

    /// How far each level of a list moves in, in points.
    static let listIndentPerDepth: CGFloat = 20

    /// Spacing that keeps multi-line notes from reading as a wall of text.
    static let lineHeightMultiple: CGFloat = 1.14
    static let paragraphSpacing: CGFloat = 4

    /// Chinese, Japanese and Korean text is set at full em height with no ascenders to open it up,
    /// so a line of it needs more room than a line of Latin text.
    static let cjkLineHeightMultiple: CGFloat = 1.35

    /// Space between the items of a list, which read as one block.
    static let listParagraphSpacing: CGFloat = 2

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

    static var markerColor: NSColor {
        Appearance.isDark
            ? NSColor.white.withAlphaComponent(0.35)
            : NSColor.black.withAlphaComponent(0.28)
    }
    static var bodyColor: NSColor { bodyTextColor }
    static var codeColor: NSColor {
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
    /// exercised without a view hierarchy. `atStartOfDocument` is false for text that
    /// was cut from the middle of a note, which cannot start with front matter.
    static func apply(to storage: NSTextStorage, atStartOfDocument: Bool = true) {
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

        let blocks = MarkdownBlocks(storage.string, allowsFrontmatter: atStartOfDocument)
        // Headings, code and tables are styled first, so that the emphasis the parser finds in
        // them is added to their fonts rather than replaced by them.
        applyBlocks(blocks, to: storage)
        // Front matter is data, not prose: the parser reads a blank page there.
        let source = blocks.maskingVerbatimBlocks(in: storage.string)
        let document = Document(parsing: source)
        let table = LineOffsetTable(source, blocks: blocks)
        var visitor = StylingVisitor(
            storage: storage, source: source as NSString, table: table,
            baseFontSize: baseFontSize, baseFont: baseFont(),
            markerColor: markerColor, bodyColor: bodyTextColor,
            linkColor: linkColor, codeColor: codeColor,
            bodyParagraphStyle: bodyParagraphStyle(), drawsSpanTint: !showsSource)
        visitor.visit(document)

        applyLists(blocks, to: storage)
        applyCallouts(blocks, to: storage)
        applyLineHeights(blocks, to: storage)

        // Bare URLs aren't links to CommonMark without the autolink extension,
        // but people type them constantly. Detect them separately, skipping
        // anything the AST already turned into a link.
        applyBareURLs(in: storage, blocks: blocks)
        applyWikiLinks(in: storage, full: full)
    }

    // Compiled once: building them per keystroke was a large share of a restyle.
    private static let wikiLinkRegex = try? NSRegularExpression(pattern: #"\[\[([^\[\]\n]+)\]\]"#)
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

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

    /// Looked for one chunk at a time. Run over the whole text, the detector
    /// can answer differently depending on what else is in it: one odd address
    /// with a backtick in it made it report no links at all. A chunk on its own
    /// gives the same answer in a full restyle and in a restyle of a few chunks.
    private static func applyBareURLs(in storage: NSTextStorage, blocks: MarkdownBlocks) {
        guard let detector = linkDetector else { return }
        let text = storage.string as NSString
        for paragraph in blocks.chunkRanges() {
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
    @discardableResult
    static func updateMarkerVisibility(in storage: NSTextStorage, selection: NSRange?, within range: NSRange? = nil) -> Bool {
        let full = NSRange(location: 0, length: storage.length)
        let scanned = range.map { NSIntersectionRange($0, full) } ?? full
        guard scanned.length > 0 else { return false }

        var desired: [NSRange] = []
        if !showsSource {
            storage.enumerateAttribute(.mdMarkerScope, in: scanned, options: []) { value, markerRange, _ in
                guard let scope = (value as? MarkerScope)?.range else { return }
                if let selection, selectionTouches(scope: scope, selection: selection) { return }
                desired.append(markerRange)
            }
        }
        var current: [NSRange] = []
        storage.enumerateAttribute(.mdHidden, in: scanned, options: []) { value, hiddenRange, _ in
            if value != nil { current.append(hiddenRange) }
        }
        // Writing an attribute, even the one already there, makes the layout manager look at
        // the text again, so a caret move that hides nothing new must not write.
        if merged(desired) == merged(current) { return false }

        storage.beginEditing()
        defer { storage.endEditing() }
        storage.removeAttribute(.mdHidden, range: scanned)
        for hidden in desired { storage.addAttribute(.mdHidden, value: true, range: hidden) }
        return true
    }

    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = result.last, NSMaxRange(last) >= range.location {
                result[result.count - 1].length = max(NSMaxRange(last), NSMaxRange(range)) - last.location
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// A caret in the element, or a selection that lies wholly in it, shows its markers. A
    /// selection that only reaches into it, such as one dragged across several elements, does not.
    static func selectionTouches(scope: NSRange, selection: NSRange) -> Bool {
        let selStart = selection.location
        let selEnd = selection.location + selection.length
        let scopeEnd = scope.location + scope.length
        return selStart >= scope.location && selEnd <= scopeEnd
    }

    // MARK: - Lists

    /// What a list line looks like: where its marker and its text sit, from the depth and
    /// markers the block records hold. The indent is drawn as the paragraph's indent and its
    /// characters collapse; the text of a wrapped line hangs under the text of its item; a
    /// task's `- [ ] ` is painted clear so the box drawn over it is what is seen.
    private static func applyLists(_ blocks: MarkdownBlocks, to storage: NSTextStorage) {
        let font = baseFont()
        let digitsFont = NSFont.monospacedDigitSystemFont(ofSize: baseFontSize, weight: .regular)
        let source = storage.string as NSString
        let plain = showsSource
        var widths: [String: CGFloat] = [:]
        func width(_ text: String, in font: NSFont) -> CGFloat {
            let key = font.fontName + "\u{0}" + text
            if let known = widths[key] { return known }
            let measured = (text as NSString).size(withAttributes: [.font: font]).width
            widths[key] = measured
            return measured
        }
        let spaceWidth = width(" ", in: font)
        var contentIndent: [Int: CGFloat] = [:]

        func style(first: CGFloat, hanging: CGFloat) -> NSParagraphStyle {
            let style = (bodyParagraphStyle().mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.firstLineHeadIndent = first
            style.headIndent = hanging
            style.paragraphSpacing = listParagraphSpacing
            return style
        }

        for (index, line) in blocks.lines.enumerated() {
            if line.isContinuation, line.kind == .paragraph, let parent = line.parent, let hanging = contentIndent[parent] {
                if !plain {
                    storage.addAttribute(.paragraphStyle, value: style(first: hanging, hanging: hanging), range: line.fullRange)
                    if line.indent.length > 0 {
                        storage.addAttribute(.mdIndent, value: true, range: line.indent)
                        storage.addAttribute(.mdAtomic, value: 1, range: line.indent)
                    }
                }
                continue
            }
            guard line.isListItem, let marker = line.marker else { continue }
            let unitText = NSRange(location: marker.location, length: line.contentStart - marker.location)
            storage.addAttribute(.foregroundColor, value: Appearance.secondaryInk, range: NSRange(location: marker.location, length: marker.length))
            if plain { continue }

            let first = CGFloat(line.depth) * listIndentPerDepth
            let gap = CGFloat(max(1, line.contentStart - NSMaxRange(marker))) * spaceWidth
            var advance: CGFloat
            switch line.kind {
            case _ where line.isTask:
                var prefix = source.substring(with: unitText)
                if let box = line.checkbox {
                    prefix = (prefix as NSString).replacingCharacters(
                        in: NSRange(location: box.location + 1 - marker.location, length: 1), with: " ")
                }
                if line.kind == .ordered {
                    // The number stays; only the box and the spaces after it are painted over.
                    storage.addAttribute(.font, value: digitsFont, range: marker)
                    advance = width(source.substring(with: marker), in: digitsFont)
                        + width((prefix as NSString).substring(from: marker.length), in: font)
                } else {
                    advance = width(prefix, in: font)
                }
            case .ordered:
                storage.addAttribute(.font, value: digitsFont, range: marker)
                advance = width(source.substring(with: marker), in: digitsFont) + gap
            default:
                storage.addAttribute(.mdBullet, value: true, range: marker)
                advance = width("\u{2022}", in: font) + gap
            }
            contentIndent[index] = first + advance
            storage.addAttribute(.paragraphStyle, value: style(first: first, hanging: first + advance), range: line.fullRange)
            if line.indent.length > 0 {
                storage.addAttribute(.mdIndent, value: true, range: line.indent)
                storage.addAttribute(.mdAtomic, value: 1, range: line.indent)
            }
            // Spaces after the first are text the person can put the caret in.
            let atomic = line.checkbox != nil || line.contentStart == NSMaxRange(marker)
                ? unitText : NSRange(location: marker.location, length: marker.length + 1)
            storage.addAttribute(.mdAtomic, value: 2, range: atomic)
            if let box = line.checkbox {
                let painted = line.kind == .ordered
                    ? NSRange(location: box.location, length: line.contentStart - box.location) : unitText
                applyCheckbox(box, in: line, unit: painted, to: storage, font: font)
            }
            if line.isChecked { dimText(of: line, in: storage) }
        }
    }

    /// A finished task reads quieter than an open one. Only text that has the plain body ink
    /// changes; links, code and markers keep their own colours.
    private static func dimText(of line: MarkdownBlocks.Line, in storage: NSTextStorage) {
        let range = line.contentRange
        guard range.length > 0 else { return }
        let body = bodyColor
        let quiet = Appearance.secondaryInk
        storage.enumerateAttribute(.foregroundColor, in: range, options: []) { value, run, _ in
            if (value as? NSColor)?.isEqual(body) == true {
                storage.addAttribute(.foregroundColor, value: quiet, range: run)
            }
        }
    }

    /// Tag the `- [ ] ` or `- [x] ` prefix so the editor hides the source and overlay-draws a
    /// real checkbox over it.
    private static func applyCheckbox(
        _ box: NSRange, in line: MarkdownBlocks.Line, unit: NSRange, to storage: NSTextStorage, font: NSFont
    ) {
        // The bracket char ("x" or " ") has different glyph widths in SF, so checked and
        // unchecked markers would take different horizontal space and the text after them
        // would not line up. Negative kerning on the wider char makes them match.
        let xWidth = ("x" as NSString).size(withAttributes: [.font: font]).width
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let widthDelta = xWidth - spaceWidth

        // Only the run matters to readers; the length keeps the value free of positions,
        // which move when text is typed before it.
        storage.addAttribute(.checkboxRange, value: NSValue(range: NSRange(location: 0, length: unit.length)), range: unit)
        storage.addAttribute(.checkboxChecked, value: line.isChecked, range: unit)
        storage.addAttribute(.foregroundColor, value: NSColor.clear, range: unit)
        if line.isChecked && widthDelta > 0 {
            storage.addAttribute(.kern, value: -widthDelta, range: NSRange(location: box.location + 1, length: 1))
        }
    }

    // MARK: - Fonts

    static func baseFont() -> NSFont {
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

    init(_ source: String, blocks: MarkdownBlocks) {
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
            while last + 1 < u16.count && !blankLines[last + 1] && !(last < blocks.lines.count && blocks.lines[last].startsChunk) {
                last += 1
            }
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
    let drawsSpanTint: Bool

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
        var inner: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: baseFontSize - 1, weight: .regular),
            .foregroundColor: codeColor
        ]
        if drawsSpanTint { inner[.mdInlineCode] = true }
        applyInlineMarkerRange(nsr, markerLen: backticks, innerAttrs: inner)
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
}

/// Collapses glyphs tagged `mdHidden` or `mdIndent` to nothing, and draws `•` for a
/// bullet tagged `mdBullet`.
///
/// The attributes only mark text; something has to act on them, and that is a layout
/// manager delegate. `MarkdownEditorController` installs one on every editor;
/// read-only surfaces, like the quick switcher's preview, use it too, so a note reads
/// the same everywhere instead of showing its markdown.
final class HiddenMarkerLayoutDelegate: NSObject, NSLayoutManagerDelegate {
    private static let bullet: unichar = 0x2022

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
        var newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: glyphRange.length))
        var bulletGlyph: CGGlyph?
        for i in 0..<glyphRange.length {
            var prop = props[i]
            let charIndex = charIndexes[i]
            if charIndex < storage.length {
                let attributes = storage.attributes(at: charIndex, effectiveRange: nil)
                if attributes[.mdIndent] != nil {
                    prop = .controlCharacter
                    modified = true
                } else if attributes[.mdHidden] != nil {
                    prop = Self.startsParagraph(hiddenAt: charIndex, in: storage) ? .controlCharacter : .null
                    modified = true
                } else if attributes[.mdBullet] != nil {
                    if bulletGlyph == nil {
                        var character = Self.bullet
                        var glyph = CGGlyph(0)
                        bulletGlyph = CTFontGetGlyphsForCharacters(aFont as CTFont, &character, &glyph, 1) ? glyph : 0
                    }
                    if let glyph = bulletGlyph, glyph != 0 {
                        newGlyphs[i] = glyph
                        modified = true
                    }
                }
            }
            newProps[i] = prop
        }
        guard modified else { return 0 }

        newProps.withUnsafeBufferPointer { properties in
            newGlyphs.withUnsafeBufferPointer { glyphBuffer in
                layoutManager.setGlyphs(
                    glyphBuffer.baseAddress!,
                    properties: properties.baseAddress!,
                    characterIndexes: charIndexes,
                    font: aFont,
                    forGlyphRange: glyphRange
                )
            }
        }
        return glyphRange.length
    }

    /// Whether the hidden run at `index` opens its paragraph. A null glyph there is laid out at the
    /// end of the line above, and both lines then lose the spacing between them, so the text below
    /// would move each time the marker shows or hides. A control character stays on its own line.
    private static func startsParagraph(hiddenAt index: Int, in storage: NSTextStorage) -> Bool {
        var run = NSRange(location: index, length: 0)
        _ = storage.attribute(
            .mdHidden, at: index, longestEffectiveRange: &run, in: NSRange(location: 0, length: storage.length))
        guard run.location > 0 else { return true }
        let before = (storage.string as NSString).character(at: run.location - 1)
        return before == 0x0A || before == 0x0D || before == 0x2029
    }

    /// A hidden indent or marker takes no room, so the text sits at the indent its paragraph asks for.
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldUse action: NSLayoutManager.ControlCharacterAction,
        forControlCharacterAt charIndex: Int
    ) -> NSLayoutManager.ControlCharacterAction {
        guard let storage = layoutManager.textStorage, charIndex < storage.length,
              storage.attribute(.mdIndent, at: charIndex, effectiveRange: nil) != nil
                || storage.attribute(.mdHidden, at: charIndex, effectiveRange: nil) != nil else { return action }
        return .zeroAdvancement
    }
}
