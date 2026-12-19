import AppKit

/// Keeps one text storage styled while it is edited, restyling only the chunks
/// an edit touched.
///
/// `MarkdownBlocks` cuts a note into chunks: a paragraph, a fenced block, a table, or
/// a top-level list item with everything nested in it. What `MarkdownStyler` draws
/// sits inside one chunk. After a single edit the chunk it landed in, and the one on
/// each side, are styled again and the rest is left as it was, so a keystroke in a
/// 3,000-item checklist restyles three items. A full restyle is the fallback
/// whenever the edit could change how text elsewhere is read:
///
/// - an HTML block that can run over blank lines is in the text now, or was before the edit;
/// - a fence inside a list item, or an item indented four columns with no list open, is in
///   the text now or was: the block model and the Markdown parser may read those differently,
///   and a part read without its surroundings could differ from the whole;
/// - a fence or the front matter moved, which changes how the lines far from the edit
///   are read;
/// - the restyler has not seen this storage styled yet.
///
/// The result is attribute for attribute what `MarkdownStyler.apply(to:)` gives
/// on the whole text; a test checks that over random edits.
@MainActor final class MarkdownRestyler {
    /// Edits answered by restyling a slice, and by restyling everything. Read by tests.
    private(set) var incrementalCount = 0
    private(set) var fullCount = 0

    /// Whether the text, as last styled, had a block that reads across blank lines.
    /// Nil until the first full restyle.
    private var hadSpanningBlocks: Bool?
    /// Where the chunks were, and what each line was, when the text was last styled. An edit
    /// can split a chunk into several, and the lines that left the edit's chunk have to be
    /// styled again as the chunks they have become.
    private var chunkStarts: [Int] = []
    private var scanStates: [UInt8] = []
    private var knownLength = -1
    /// False for a note's body, which never starts with front matter.
    var allowsFrontmatter = true
    private var styledWithSource = MarkdownStyler.showsSource

    /// Restyle all of `storage`. Returns the range whose attributes were rewritten.
    @discardableResult
    func restyleAll(_ storage: NSTextStorage) -> NSRange {
        MarkdownStyler.apply(to: storage, atStartOfDocument: allowsFrontmatter)
        let blocks = MarkdownBlocks(storage.string, allowsFrontmatter: allowsFrontmatter)
        hadSpanningBlocks = Self.hasSpanningBlocks(storage.string as NSString) || blocks.hasAmbiguousBlocks
        remember(blocks)
        styledWithSource = MarkdownStyler.showsSource
        fullCount += 1
        return NSRange(location: 0, length: storage.length)
    }

    /// Restyle after one edit. `editedRange` is where the changed text now is and
    /// `changeInLength` how much longer the text became, as `NSTextStorage` reports
    /// them. The text outside the returned range keeps its attributes, so the
    /// caller must have restyled before every other edit.
    @discardableResult
    func restyle(_ storage: NSTextStorage, edited editedRange: NSRange, changeInLength: Int) -> NSRange {
        let text = storage.string as NSString
        guard storage.length > 0, hadSpanningBlocks == false, styledWithSource == MarkdownStyler.showsSource,
              !Self.hasSpanningBlocks(text),
              editedRange.location >= 0, NSMaxRange(editedRange) <= text.length
        else {
            return restyleAll(storage)
        }
        let blocks = MarkdownBlocks(text, allowsFrontmatter: allowsFrontmatter)
        guard !blocks.hasAmbiguousBlocks else { return restyleAll(storage) }
        let slice = styledRange(for: blocks, edited: editedRange, changeInLength: changeInLength, length: text.length)
        guard let slice = slice, slice.length < text.length else { return restyleAll(storage) }

        let sliceStorage = NSTextStorage(string: text.substring(with: slice))
        MarkdownStyler.apply(to: sliceStorage, atStartOfDocument: allowsFrontmatter && slice.location == 0)
        Self.copyAttributes(from: sliceStorage, into: storage, at: slice.location)
        Self.moveScopes(in: storage, after: NSMaxRange(slice), by: changeInLength)
        remember(blocks)
        incrementalCount += 1
        return slice
    }

    private func remember(_ blocks: MarkdownBlocks) {
        chunkStarts = blocks.chunkStarts
        scanStates = blocks.scanStates
        knownLength = blocks.length
    }

    /// The chunk holding `range` and the one on each side, from the chunks found when the text
    /// was last styled. Nil when the text has changed since, so that the caller scans it.
    func chunkRange(around range: NSRange, length: Int) -> NSRange? {
        guard length == knownLength, !chunkStarts.isEmpty else { return nil }
        let first = chunkStarts.lastIndex(where: { $0 <= min(range.location, length) }) ?? 0
        let last = chunkStarts.lastIndex(where: { $0 <= min(max(range.location, NSMaxRange(range)), length) }) ?? first
        let start = chunkStarts[max(0, first - 1)]
        let end = last + 2 < chunkStarts.count ? chunkStarts[last + 2] : length
        return NSRange(location: start, length: end - start)
    }

    /// The text to style again: the chunks around the edit, and the chunks that were around it
    /// before, wherever their lines are now. Nil when the lines outside it
    /// are not read as they were, so that only a full restyle is right.
    private func styledRange(
        for blocks: MarkdownBlocks, edited: NSRange, changeInLength: Int, length: Int
    ) -> NSRange? {
        let around = blocks.chunkRange(around: edited)
        var low = around.location
        var high = NSMaxRange(around)

        let oldLength = length - changeInLength
        let oldEditEnd = min(max(edited.location, edited.location + edited.length - changeInLength), oldLength)
        // The chunks on each side of the one the edit was in are read with it, as they are now.
        if let held = chunkStarts.lastIndex(where: { $0 <= min(edited.location, oldLength) }) {
            low = min(low, chunkStarts[max(0, held - 1)])
        }
        let next = chunkStarts.firstIndex(where: { $0 > oldEditEnd })
        let oldHigh = next.flatMap { $0 + 1 < chunkStarts.count ? chunkStarts[$0 + 1] : nil } ?? oldLength
        high = max(high, oldHigh + changeInLength)
        low = blocks.chunkStart(atOrBefore: low)
        high = blocks.chunkStart(atOrAfter: min(high, length))

        let lines = blocks.lines
        let firstLine = blocks.lineIndex(at: low)
        let lastLine = high >= length ? lines.count - 1 : blocks.lineIndex(at: high) - 1
        let states = blocks.scanStates
        let lineDelta = states.count - scanStates.count
        for index in 0..<firstLine where index >= scanStates.count || scanStates[index] != states[index] { return nil }
        if lastLine + 1 < states.count {
            for index in (lastLine + 1)..<states.count {
                let old = index - lineDelta
                if old < 0 || old >= scanStates.count || scanStates[old] != states[index] { return nil }
            }
        }
        return NSRange(location: low, length: high - low)
    }

    // MARK: - Copying

    private static func copyAttributes(from slice: NSTextStorage, into storage: NSTextStorage, at offset: Int) {
        var shifted: [ObjectIdentifier: MarkerScope] = [:]
        storage.beginEditing()
        defer { storage.endEditing() }
        slice.enumerateAttributes(in: NSRange(location: 0, length: slice.length), options: []) { attributes, run, _ in
            var attributes = attributes
            if let scope = attributes[.mdMarkerScope] as? MarkerScope {
                let moved = shifted[ObjectIdentifier(scope)] ?? {
                    let copy = MarkerScope(NSRange(location: scope.range.location + offset, length: scope.range.length))
                    shifted[ObjectIdentifier(scope)] = copy
                    return copy
                }()
                attributes[.mdMarkerScope] = moved
            }
            storage.setAttributes(attributes, range: NSRange(location: run.location + offset, length: run.length))
        }
    }

    /// Text typed before a marker moved its scope with it; the scope object has to
    /// say so. The objects are changed in place, which touches no attribute run,
    /// so the layout of the text after the edit stays valid.
    private static func moveScopes(in storage: NSTextStorage, after location: Int, by delta: Int) {
        guard delta != 0, location < storage.length else { return }
        var seen = Set<ObjectIdentifier>()
        storage.enumerateAttribute(
            .mdMarkerScope, in: NSRange(location: location, length: storage.length - location), options: []
        ) { value, _, _ in
            guard let scope = value as? MarkerScope, seen.insert(ObjectIdentifier(scope)).inserted else { return }
            scope.range.location += delta
        }
    }

    // MARK: - What can reach across blank lines

    /// True when the text holds an HTML block that ends at something other than a
    /// blank line, or a carriage return that is not part of a Windows line break.
    /// Such text is always restyled whole.
    /// A tag at the start of a line opens an HTML block, which runs to the next blank line and
    /// swallows list markers inside it, so the lines after it depend on it.
    private static func startsHTMLTag(_ characters: [unichar], at index: Int) -> Bool {
        let next = characters[index + 1]
        let isLetter = (next >= 0x41 && next <= 0x5A) || (next >= 0x61 && next <= 0x7A)
        guard isLetter || next == 0x2F else { return false }
        var back = index
        while back > 0, characters[back - 1] == 0x20 || characters[back - 1] == 0x09 { back -= 1 }
        return back == 0 || characters[back - 1] == 0x0A || characters[back - 1] == 0x0D
    }

    static func hasSpanningBlocks(_ text: NSString) -> Bool {
        let count = text.length
        var characters = [unichar](repeating: 0, count: count)
        text.getCharacters(&characters, range: NSRange(location: 0, length: count))
        let prefixes: [[unichar]] = ["!", "?", "pre", "script", "style", "textarea"].map { Array($0.utf16) }
        for index in 0..<count {
            let unit = characters[index]
            if unit == 0x0D {
                if index + 1 >= count || characters[index + 1] != 0x0A { return true }
            } else if unit == 0x3C {
                if index + 1 < count, startsHTMLTag(characters, at: index) { return true }
                for prefix in prefixes where index + 1 + prefix.count <= count {
                    var matches = true
                    for (offset, expected) in prefix.enumerated() {
                        var actual = characters[index + 1 + offset]
                        if actual >= 0x41 && actual <= 0x5A { actual += 0x20 }
                        if actual != expected { matches = false; break }
                    }
                    if matches { return true }
                }
            }
        }
        return false
    }
}
