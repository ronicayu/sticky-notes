import Foundation

/// What Return, Tab, Shift-Tab and Backspace do on a list item or a quote line,
/// as pure functions from the text and the selection to the text and the selection
/// after the key. `nil` means the key has no list meaning here and the text view
/// should do what it always does.
///
/// Nesting is decided by `MarkdownBlocks`. This file only decides what a key does
/// to it, and writes the least text that says so: the indentation of the lines
/// that move, the marker of the line that changes, and, in an ordered list, the
/// numbers of the list the edit is in. Numbers are changed only in a list whose
/// numbers ran 1, 2, 3 (or n, n+1, n+2) before the key; a list written 1. 1. 1.
/// or with gaps is the author's, and stays as it is.
enum ListEditing {
    enum Key {
        case newline
        case tab
        case backtab
        case backspace
    }

    /// A cheap test for Backspace, which is pressed far more than the other keys: it
    /// can only be at the start of an item's text when nothing but a marker and
    /// indentation stand between the start of the line and the caret.
    static func backspaceMayApply(in text: String, at selection: NSRange) -> Bool {
        guard selection.length == 0, selection.location > 0 else { return false }
        let ns = text as NSString
        var index = selection.location
        guard index <= ns.length else { return false }
        while index > 0 {
            let unit = ns.character(at: index - 1)
            if unit == 0x0A || unit == 0x0D { return true }
            let isMarkerCharacter = unit == 0x20 || unit == 0x09 || unit == 0x2D || unit == 0x2A || unit == 0x2B
                || unit == 0x2E || unit == 0x29 || unit == 0x5B || unit == 0x5D || unit == 0x78 || unit == 0x58
                || (unit >= 0x30 && unit <= 0x39)
            if !isMarkerCharacter { return false }
            index -= 1
        }
        return true
    }

    static func handle(
        _ key: Key, in text: String, selection: NSRange, allowsFrontmatter: Bool = true
    ) -> MarkdownEditing.Edit? {
        let ns = text as NSString
        let location = min(max(0, selection.location), ns.length)
        let selection = NSRange(location: location, length: min(selection.length, ns.length - location))
        let session = Session(
            text: ns, blocks: MarkdownBlocks(ns, allowsFrontmatter: allowsFrontmatter), selection: selection,
            allowsFrontmatter: allowsFrontmatter)
        let draft: Draft?
        switch key {
        case .newline: draft = session.newline()
        case .tab: draft = session.shift(outward: false)
        case .backtab: draft = session.shift(outward: true)
        case .backspace: draft = session.backspace()
        }
        return draft.map { session.finish($0) }
    }

    // MARK: - Drafts

    private struct Replacement {
        var range: NSRange
        var text: String
    }

    /// An ordered list to renumber after the edit: any line of it, as numbered in
    /// the text after the structural edits, and whether it was numbered in sequence before.
    private struct Renumber {
        var line: Int
        var inSequence: Bool
        /// The number the list starts at when its first item has left it.
        var start: Int?
    }

    private struct Draft {
        var replacements: [Replacement]
        var selection: NSRange
        var renumber: [Renumber] = []
        /// Items that moved into another list. One that comes first in its new list starts it at 1.
        var moved: Set<Int> = []
        /// True when the selection is already in the coordinates of the new text.
        var selectionIsFinal = false
    }

    // MARK: - Session

    private struct Session {
        let text: NSString
        let blocks: MarkdownBlocks
        let selection: NSRange
        let allowsFrontmatter: Bool

        private var lines: [MarkdownBlocks.Line] { blocks.lines }

        init(text: NSString, blocks: MarkdownBlocks, selection: NSRange, allowsFrontmatter: Bool) {
            self.allowsFrontmatter = allowsFrontmatter
            self.text = text
            self.blocks = blocks
            self.selection = selection
        }

        // MARK: Line endings

        /// The line break the note already uses, so a new line does not mix endings in.
        private var lineBreak: String {
            for line in lines where line.terminatorLength > 0 {
                return text.substring(with: NSRange(location: NSMaxRange(line.range), length: line.terminatorLength))
            }
            return "\n"
        }

        private func substring(_ range: NSRange) -> String { text.substring(with: range) }

        // MARK: Return

        func newline() -> Draft? {
            let index = blocks.lineIndex(at: selection.location)
            let line = lines[index]
            if line.kind == .quote && line.parent == nil { return continuationOfQuote(index) }
            guard line.isListItem else { return nil }
            // A selection that starts in the marker or the indent would cut it in two.
            if selection.length > 0 && selection.location < line.contentStart { return nil }

            if isEmptyItem(line) {
                if line.depth > 0 { return shift(outward: true, lines: index...index) }
                return exit(index)
            }
            if selection.length == 0 && selection.location < line.contentStart {
                return emptyItemAbove(index)
            }
            return continueItem(index)
        }

        private func isEmptyItem(_ line: MarkdownBlocks.Line) -> Bool {
            line.contentStart >= NSMaxRange(line.range)
        }

        private static let quotedMarker = try? NSRegularExpression(
            pattern: #"^(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#)

        /// The list marker a quote line's text starts with, as a range of the text.
        private func quoteMarker(of line: MarkdownBlocks.Line) -> NSRange? {
            guard line.kind == .quote, line.parent == nil, line.contentStart < NSMaxRange(line.range),
                  let match = Self.quotedMarker?.firstMatch(
                    in: text as String, range: NSRange(location: line.contentStart, length: NSMaxRange(line.range) - line.contentStart))
            else { return nil }
            return match.range
        }

        func quoteHoldsListMarker(_ line: MarkdownBlocks.Line) -> Bool { quoteMarker(of: line) != nil }

        private func continuationOfQuote(_ index: Int) -> Draft? {
            let line = lines[index]
            if selection.length > 0 && selection.location < line.contentStart { return nil }
            if line.contentStart >= NSMaxRange(line.range) { return exit(index) }
            var prefix = substring(NSRange(location: line.range.location, length: line.contentStart - line.range.location))
            if let marker = quoteMarker(of: line) {
                if NSMaxRange(marker) >= NSMaxRange(line.range) { return exit(index) }
                if selection.location < NSMaxRange(marker) { return nil }
                var next = substring(marker)
                if let number = Int(next.prefix(while: \.isNumber)) {
                    next = String(number + 1) + next.drop(while: \.isNumber)
                }
                next = next.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
                prefix += next
            }
            let insertion = lineBreak + prefix
            return Draft(
                replacements: [Replacement(range: selection, text: insertion)],
                selection: NSRange(location: selection.location + (insertion as NSString).length, length: 0),
                selectionIsFinal: true)
        }

        /// Return on an empty item or quote line: the line becomes empty and the caret
        /// goes to a new line below it, which is where the list ends.
        private func exit(_ index: Int) -> Draft? {
            let line = lines[index]
            guard NSMaxRange(selection) <= NSMaxRange(line.range) else { return nil }
            let breakText = lineBreak
            var draft = Draft(
                replacements: [Replacement(range: line.range, text: breakText)],
                selection: NSRange(location: line.range.location + (breakText as NSString).length, length: 0),
                selectionIsFinal: true)
            if line.kind == .ordered, let other = remainingMember(of: line) {
                // The line break adds a line, so the members after this one are one line further down.
                let moved = other.line > index ? other.line + 1 : other.line
                draft.renumber.append(Renumber(line: moved, inSequence: other.inSequence, start: other.start))
            }
            return draft
        }

        private func emptyItemAbove(_ index: Int) -> Draft? {
            let line = lines[index]
            var prefix = substring(NSRange(location: line.range.location, length: line.contentStart - line.range.location))
            if let box = line.checkbox {
                let offset = box.location + 1 - line.range.location
                prefix = (prefix as NSString).replacingCharacters(in: NSRange(location: offset, length: 1), with: " ")
            }
            let insertion = prefix + lineBreak
            let at = NSRange(location: line.range.location, length: 0)
            var draft = Draft(
                replacements: [Replacement(range: at, text: insertion)],
                selection: NSRange(location: selection.location + (insertion as NSString).length, length: 0))
            draft.selectionIsFinal = true
            if line.kind == .ordered {
                draft.renumber.append(Renumber(line: index, inSequence: runInSequence(index), start: nil))
            }
            return draft
        }

        private func continueItem(_ index: Int) -> Draft? {
            let line = lines[index]
            var prefix = substring(NSRange(location: line.range.location, length: line.contentStart - line.range.location))
            if let box = line.checkbox {
                let offset = box.location + 1 - line.range.location
                prefix = (prefix as NSString).replacingCharacters(in: NSRange(location: offset, length: 1), with: " ")
            }
            var inSequence = true
            if line.kind == .ordered, let number = line.number, let marker = line.marker {
                inSequence = runInSequence(index)
                let next = runIsAllEqual(index) ? number : number + 1
                let digits = NSRange(location: marker.location - line.range.location, length: marker.length - 1)
                prefix = (prefix as NSString).replacingCharacters(in: digits, with: String(next))
            }
            let insertion = lineBreak + prefix
            var draft = Draft(
                replacements: [Replacement(range: selection, text: insertion)],
                selection: NSRange(location: selection.location + (insertion as NSString).length, length: 0))
            draft.selectionIsFinal = true
            if line.kind == .ordered {
                draft.renumber.append(Renumber(line: blocks.lineIndex(at: selection.location) + 1, inSequence: inSequence, start: nil))
            }
            return draft
        }

        // MARK: Tab and Shift-Tab

        func shift(outward: Bool) -> Draft? {
            let first = blocks.lineIndex(at: selection.location)
            var last = blocks.lineIndex(at: NSMaxRange(selection))
            if selection.length > 0 && last > first && lines[last].range.location == NSMaxRange(selection) { last -= 1 }
            return shift(outward: outward, lines: first...last)
        }

        private func shift(outward: Bool, lines span: ClosedRange<Int>) -> Draft? {
            var selected: [Int] = []
            for index in span {
                let line = lines[index]
                if line.isListItem {
                    selected.append(index)
                } else if line.kind == .code || line.kind == .fence {
                    continue
                } else if line.isContinuation, let owner = line.parent, !selected.contains(owner) {
                    selected.append(owner)
                }
            }
            let noChange = Draft(replacements: [], selection: selection, selectionIsFinal: true)
            if selected.isEmpty {
                // A list written inside a quote is not an item here, but a tab in it would be text.
                return span.contains(where: { quoteHoldsListMarker(lines[$0]) }) ? noChange : nil
            }

            var roots: [Int] = []
            var covered = -1
            for index in selected.sorted() where index > covered {
                if outward && lines[index].depth == 0 && lines[index].indent.length == 0 { continue }
                roots.append(index)
                covered = blocks.lastLine(ofItem: index)
            }
            guard let top = roots.first else { return noChange }

            let unit = blocks.indentUnit(forLine: top)
            var inSequence = true
            if !outward {
                guard let above = previousItem(before: top), lines[top].depth <= lines[above].depth else { return noChange }
                if let sibling = lastChild(of: above, before: top) { inSequence = runInSequence(sibling) }
            } else if let parent = lines[top].parent {
                inSequence = runInSequence(parent)
            }

            var replacements: [Replacement] = []
            var moved = Set<Int>()
            for root in roots {
                moved.insert(root)
                for index in root...blocks.lastLine(ofItem: root) where !lines[index].isBlank {
                    let line = lines[index]
                    if outward {
                        let width = removableIndent(of: line, unit: unit)
                        if width > 0 {
                            replacements.append(Replacement(range: NSRange(location: line.range.location, length: width), text: ""))
                        }
                    } else {
                        replacements.append(Replacement(range: NSRange(location: line.range.location, length: 0), text: unit.text))
                    }
                }
            }

            var draft = Draft(replacements: replacements, selection: selection)
            draft.moved = moved
            for root in roots where lines[root].kind == .ordered {
                draft.renumber.append(Renumber(line: root, inSequence: inSequence, start: nil))
                if let other = remainingMember(of: lines[root], excluding: moved) {
                    draft.renumber.append(Renumber(line: other.line, inSequence: other.inSequence, start: other.start))
                }
            }
            return draft
        }

        /// The nearest item above `index` in the same list, which the item would nest under. An
        /// item that opens a list with another marker (`*` under `-`, or `1.` under `-`) looks
        /// at the list directly above it, as it is drawn as the same list.
        private func previousItem(before index: Int) -> Int? {
            guard let root = lines[index].treeRoot else { return nil }
            var candidate = index - 1
            while candidate >= root {
                if lines[candidate].isListItem { return candidate }
                candidate -= 1
            }
            candidate = index - 1
            while candidate >= 0, lines[candidate].isContinuation, lines[candidate].kind == .paragraph { candidate -= 1 }
            if candidate >= 0, lines[candidate].isListItem, lines[candidate].treeRoot != root { return candidate }
            return nil
        }


        private func lastChild(of parent: Int, before index: Int) -> Int? {
            var candidate = index - 1
            while candidate > parent {
                if lines[candidate].isListItem && lines[candidate].parent == parent { return candidate }
                candidate -= 1
            }
            return nil
        }

        /// How many characters of its indentation a line gives up to move out one level.
        private func removableIndent(of line: MarkdownBlocks.Line, unit: MarkdownBlocks.IndentUnit) -> Int {
            guard line.indent.length > 0 else { return 0 }
            if text.character(at: line.indent.location) == 0x09 { return 1 }
            var spaces = 0
            while spaces < line.indent.length && text.character(at: line.indent.location + spaces) == 0x20 { spaces += 1 }
            if case .spaces(let width) = unit { return min(spaces, width) }
            return min(spaces, 4)
        }

        // MARK: Backspace

        func backspace() -> Draft? {
            guard selection.length == 0 else { return nil }
            let index = blocks.lineIndex(at: selection.location)
            let line = lines[index]
            if line.isListItem, let marker = line.marker {
                // The caret has a stop between the hidden indent and the marker. There the key
                // takes the item out one level, as Shift-Tab does, and never cuts into the indent.
                if selection.location == marker.location && line.indent.length > 0 {
                    return shift(outward: true, lines: index...index)
                }
                guard selection.location == line.contentStart else { return nil }
                let removed = NSRange(location: marker.location, length: line.contentStart - marker.location)
                var replacements = [Replacement(range: removed, text: "")]
                // Renumbered from the list as it was: once the marker is gone the next number
                // may no longer read as a list item.
                if line.kind == .ordered, line.runStart != nil, runInSequence(index) {
                    let members = segment(of: index)
                    let begin = line.position == 0 ? line.number : members.first.flatMap { lines[$0].number }
                    for (offset, member) in members.filter({ $0 != index }).enumerated() {
                        guard let begin = begin, let other = lines[member].marker, let number = lines[member].number,
                              number != begin + offset else { continue }
                        replacements.append(Replacement(
                            range: NSRange(location: other.location, length: other.length - 1), text: String(begin + offset)))
                    }
                }
                var draft = Draft(replacements: replacements, selection: NSRange(location: marker.location, length: 0))
                draft.selectionIsFinal = true
                return draft
            }
            if line.isContinuation, line.parent != nil, line.indent.length > 0,
               selection.location == NSMaxRange(line.indent), line.kind == .paragraph {
                let unit = blocks.indentUnit(forLine: index)
                let width = removableIndent(of: line, unit: unit)
                guard width > 0 else { return nil }
                return Draft(
                    replacements: [Replacement(range: NSRange(location: line.indent.location, length: width), text: "")],
                    selection: selection)
            }
            return nil
        }

        // MARK: Numbering

        private func numbers(inRunOf index: Int) -> [Int] {
            segment(of: index).compactMap { lines[$0].number }
        }

        private func segment(of index: Int) -> [Int] {
            Self.segment(of: index, in: blocks)
        }

        /// The members of the list `index` is in, up to where a blank line is followed by a
        /// number that starts over: CommonMark reads that as one list, the author wrote two.
        static func segment(of index: Int, in blocks: MarkdownBlocks) -> [Int] {
            let members = blocks.run(containing: index)
            var parts: [[Int]] = []
            for member in members {
                if let previous = parts.last?.last, let before = blocks.lines[previous].number,
                   let number = blocks.lines[member].number, number <= before,
                   blocks.lines[(previous + 1)..<member].contains(where: { $0.isBlank }) {
                    parts.append([member])
                } else if parts.isEmpty {
                    parts.append([member])
                } else {
                    parts[parts.count - 1].append(member)
                }
            }
            return parts.first(where: { $0.contains(index) }) ?? members
        }

        /// True when the numbers of the list run n, n+1, n+2...
        private func runInSequence(_ index: Int) -> Bool {
            let values = numbers(inRunOf: index)
            guard values.count > 1 else { return true }
            for (offset, value) in values.enumerated() where value != values[0] + offset { return false }
            return true
        }

        private func runIsAllEqual(_ index: Int) -> Bool {
            let values = numbers(inRunOf: index)
            return values.count > 1 && values.allSatisfy { $0 == values[0] }
        }

        /// Another item of the list `line` is in, to renumber the list by after `line` has left it.
        private func remainingMember(
            of line: MarkdownBlocks.Line, excluding moved: Set<Int> = []
        ) -> (line: Int, inSequence: Bool, start: Int?)? {
            guard let start = line.runStart else { return nil }
            let members = segment(of: start)
            guard let other = members.first(where: { lines[$0].range.location != line.range.location && !moved.contains($0) }) else {
                return nil
            }
            return (other, runInSequence(other), line.position == 0 ? line.number : nil)
        }

        // MARK: Finishing

        func finish(_ draft: Draft) -> MarkdownEditing.Edit {
            let middle = Self.apply(draft.replacements, to: text)
            var selection = draft.selectionIsFinal
                ? draft.selection
                : Self.map(draft.selection, through: draft.replacements)
            let numbering = Self.renumber(draft, in: MarkdownBlocks(middle as NSString, allowsFrontmatter: allowsFrontmatter, strictNesting: false))
            var result = middle
            if !numbering.isEmpty {
                result = Self.apply(numbering, to: middle)
                selection = Self.map(selection, through: numbering)
            }
            return MarkdownEditing.Edit(text: result as String, selection: selection)
        }

        private static func apply(_ replacements: [Replacement], to text: NSString) -> NSMutableString {
            let result = NSMutableString(string: text as String)
            for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
                result.replaceCharacters(in: replacement.range, with: replacement.text)
            }
            return result
        }

        private static func map(_ range: NSRange, through replacements: [Replacement]) -> NSRange {
            if range.length == 0 { return NSRange(location: map(range.location, through: replacements), length: 0) }
            let start = map(range.location, through: replacements, isStart: true)
            let end = map(NSMaxRange(range), through: replacements, isStart: false)
            return NSRange(location: start, length: max(0, end - start))
        }

        private static func map(_ location: Int, through replacements: [Replacement], isStart: Bool = false) -> Int {
            var shifted = location
            for replacement in replacements.sorted(by: { $0.range.location < $1.range.location }) {
                let range = replacement.range
                let delta = (replacement.text as NSString).length - range.length
                if location < range.location { break }
                if range.length == 0 && location == range.location {
                    if !isStart { shifted += delta }
                    continue
                }
                if location >= NSMaxRange(range) {
                    shifted += delta
                } else {
                    shifted = shifted - (location - range.location)
                }
            }
            return shifted
        }

        private static func renumber(_ draft: Draft, in blocks: MarkdownBlocks) -> [Replacement] {
            var replacements: [Replacement] = []
            var seen = Set<Int>()
            for request in draft.renumber where request.inSequence {
                let index = request.line
                guard index >= 0, index < blocks.lines.count, blocks.lines[index].kind == .ordered,
                      let start = blocks.lines[index].runStart, seen.insert(start).inserted else { continue }
                let members = Session.segment(of: index, in: blocks)
                guard let firstMember = members.first, let firstNumber = blocks.lines[firstMember].number else { continue }
                let begin = request.start ?? (draft.moved.contains(firstMember) ? 1 : firstNumber)
                for (offset, member) in members.enumerated() {
                    let line = blocks.lines[member]
                    guard let marker = line.marker, let number = line.number, number != begin + offset else { continue }
                    replacements.append(Replacement(
                        range: NSRange(location: marker.location, length: marker.length - 1), text: String(begin + offset)))
                }
            }
            return replacements
        }
    }
}
