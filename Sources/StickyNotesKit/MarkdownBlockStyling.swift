import AppKit

/// What the blocks that are not lists look like: headings, quotes and callouts, code, rules and
/// tables, and the line height of text in Chinese, Japanese and Korean. Everything here reads
/// the line kinds `MarkdownBlocks` found and never the Markdown parser, so a block means the
/// same here as it does to the list keys.
///
/// In source mode the fonts and colours stay, and nothing is hidden, indented or drawn.
extension MarkdownStyler {
    /// The size and weight of a heading's text; `level` is 1 to 6.
    static func headingFont(level: Int) -> NSFont {
        switch level {
        case 1: return NSFont.systemFont(ofSize: baseFontSize + 4, weight: .bold)
        case 2: return NSFont.systemFont(ofSize: baseFontSize + 2, weight: .semibold)
        case 3: return NSFont.systemFont(ofSize: baseFontSize + 1, weight: .semibold)
        default: return NSFont.systemFont(ofSize: baseFontSize, weight: .bold)
        }
    }

    /// Room above a heading, so that it starts a section.
    private static func spaceAbove(level: Int) -> CGFloat {
        switch level {
        case 1: return 10
        case 2: return 8
        case 3: return 6
        default: return 4
        }
    }

    static var codeFont: NSFont { NSFont.monospacedSystemFont(ofSize: baseFontSize - 1, weight: .regular) }

    private static let quoteIndentPerLevel: CGFloat = 12
    private static let codePadding: CGFloat = 6

    private static func paragraphStyle(
        indent: CGFloat = 0, before: CGFloat = 0, after: CGFloat? = nil
    ) -> NSParagraphStyle {
        let style = (bodyParagraphStyle().mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after ?? paragraphSpacing
        return style
    }

    static func applyBlocks(_ blocks: MarkdownBlocks, to storage: NSTextStorage) {
        let plain = showsSource
        let source = storage.string as NSString
        let lines = blocks.lines
        func kind(_ index: Int) -> MarkdownBlocks.Kind? { index >= 0 && index < lines.count ? lines[index].kind : nil }
        func isCode(_ kind: MarkdownBlocks.Kind?) -> Bool { kind == .fence || kind == .code }

        for (index, line) in lines.enumerated() {
            guard line.range.length > 0 || line.kind == .code || line.kind == .fence else { continue }
            let topLevel = line.parent == nil
            switch line.kind {
            case .heading(let level) where topLevel && line.indent.length == 0:
                guard line.range.length > level, source.character(at: line.range.location + level) == 0x20 else { continue }
                let marker = NSRange(location: line.range.location, length: level + 1)
                storage.addAttributes([
                    .foregroundColor: markerColor, .font: baseFont(), .mdMarkerScope: MarkerScope(line.range)
                ], range: marker)
                let text = NSRange(location: NSMaxRange(marker), length: line.range.length - marker.length)
                if text.length > 0 { storage.addAttribute(.font, value: headingFont(level: level), range: text) }
                if !plain {
                    storage.addAttribute(
                        .paragraphStyle, value: paragraphStyle(before: spaceAbove(level: level)), range: line.fullRange)
                }

            case .quote where topLevel:
                guard let marker = line.marker else { continue }
                let depth = (0..<marker.length).reduce(0) { $0 + (source.character(at: marker.location + $1) == 0x3E ? 1 : 0) }
                storage.addAttributes([.foregroundColor: markerColor, .mdMarkerScope: MarkerScope(line.range)], range: marker)
                guard !plain else { continue }
                let last = kind(index + 1) != .quote || lines[index + 1].parent != nil
                storage.addAttribute(
                    .paragraphStyle,
                    value: paragraphStyle(indent: CGFloat(depth) * quoteIndentPerLevel, after: last ? paragraphSpacing : 0),
                    range: line.fullRange)
                storage.addAttribute(.mdQuoteDepth, value: depth, range: line.fullRange)

            case .fence, .code:
                let full = line.fullRange
                if full.length == 0 { continue }
                storage.addAttribute(.font, value: codeFont, range: full)
                if line.kind == .fence { storage.addAttribute(.foregroundColor, value: markerColor, range: full) }
                guard !plain else { continue }
                storage.addAttribute(.mdCodeBlock, value: true, range: full)
                guard topLevel else { continue }
                let first = !isCode(kind(index - 1))
                let last = !isCode(kind(index + 1))
                storage.addAttribute(
                    .paragraphStyle,
                    value: paragraphStyle(
                        indent: codePadding, before: first ? codePadding : 0, after: last ? codePadding : 0),
                    range: full)

            case .rule where topLevel:
                storage.addAttribute(.foregroundColor, value: markerColor, range: line.range)
                guard !plain else { continue }
                storage.addAttributes([.mdMarkerScope: MarkerScope(line.range), .mdRule: true], range: line.range)
                storage.addAttribute(.paragraphStyle, value: paragraphStyle(before: 4), range: line.fullRange)

            case .tableRow:
                let full = line.fullRange
                storage.addAttribute(.font, value: codeFont, range: full)
                if isDelimiterRow(source.substring(with: line.range)) {
                    storage.addAttribute(.foregroundColor, value: markerColor, range: line.range)
                }
                guard !plain, topLevel else { continue }
                let last = kind(index + 1) != .tableRow
                storage.addAttribute(
                    .paragraphStyle, value: paragraphStyle(after: last ? paragraphSpacing : 0), range: full)

            default:
                continue
            }
        }
    }

    private static func isDelimiterRow(_ text: String) -> Bool {
        text.contains("-") && text.allSatisfy { "|-: \t".contains($0) }
    }

    private static let calloutMarker = try? NSRegularExpression(pattern: #"^\[![^\]\n]+\][+-]?"#)

    /// The first line of a callout, `> [!note] Title`, reads as a title: bold, with the type in
    /// the link colour.
    static func applyCallouts(_ blocks: MarkdownBlocks, to storage: NSTextStorage) {
        guard let regex = calloutMarker else { return }
        let source = storage.string as NSString
        for (index, line) in blocks.lines.enumerated() where line.kind == .quote && line.parent == nil {
            if index > 0, blocks.lines[index - 1].kind == .quote, blocks.lines[index - 1].parent == nil { continue }
            let content = line.contentRange
            guard content.length > 3, source.character(at: content.location) == 0x5B,
                  let match = regex.firstMatch(in: source as String, range: content) else { continue }
            let token = match.range
            storage.addAttribute(.foregroundColor, value: linkColor, range: token)
            addBold(in: content, of: storage)
        }
    }

    private static func addBold(in range: NSRange, of storage: NSTextStorage) {
        storage.enumerateAttribute(.font, in: range, options: []) { value, run, _ in
            let current = (value as? NSFont) ?? baseFont()
            var traits = current.fontDescriptor.symbolicTraits
            traits.insert(.bold)
            if let font = NSFont(descriptor: current.fontDescriptor.withSymbolicTraits(traits), size: current.pointSize) {
                storage.addAttribute(.font, value: font, range: run)
            }
        }
    }

    // MARK: - Line height of CJK text

    private static func isCJK(_ unit: unichar) -> Bool {
        unit >= 0x2E80 && (unit <= 0x9FFF || (unit >= 0xAC00 && unit <= 0xD7AF) || (unit >= 0xF900 && unit <= 0xFAFF)
            || (unit >= 0xFF00 && unit <= 0xFFEF) || (unit >= 0xD840 && unit <= 0xD87F))
    }

    /// A line with Chinese, Japanese or Korean text in it is set with more room between lines.
    static func applyLineHeights(_ blocks: MarkdownBlocks, to storage: NSTextStorage) {
        let length = storage.length
        guard length > 0 else { return }
        var units = [unichar](repeating: 0, count: length)
        (storage.string as NSString).getCharacters(&units, range: NSRange(location: 0, length: length))
        for line in blocks.lines {
            let range = line.fullRange
            guard range.length > 0, units[range.location..<NSMaxRange(range)].contains(where: isCJK) else { continue }
            storage.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, run, _ in
                let style = ((value as? NSParagraphStyle) ?? bodyParagraphStyle()).mutableCopy() as? NSMutableParagraphStyle
                style?.lineHeightMultiple = cjkLineHeightMultiple
                if let style = style { storage.addAttribute(.paragraphStyle, value: style, range: run) }
            }
        }
    }
}
