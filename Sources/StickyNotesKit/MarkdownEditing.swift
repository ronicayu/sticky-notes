import Foundation

/// Text transformations behind the editor's keyboard shortcuts.
///
/// Every operation is a pure function from (text, selection) to (text,
/// selection), so the behavior can be tested without standing up an
/// `NSTextView` — and so the tricky part, keeping the caret where the user
/// expects it, is pinned by tests rather than tried by hand.
enum MarkdownEditing {

    struct Edit: Equatable {
        var text: String
        var selection: NSRange

        /// The one range of `original` that has to be replaced to get `text`, found by
        /// leaving out what the two share at the start and the end. Replacing only that
        /// keeps undo to what was typed and leaves the rest of the note unrestyled.
        func change(from original: String) -> (range: NSRange, replacement: String) {
            let old = original as NSString
            let new = text as NSString
            let limit = min(old.length, new.length)
            var prefix = 0
            while prefix < limit && old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
            var suffix = 0
            while suffix < limit - prefix
                && old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
            // Never cut a surrogate pair in half.
            func isLowSurrogate(_ unit: unichar) -> Bool { unit >= 0xDC00 && unit <= 0xDFFF }
            if prefix > 0 && prefix < old.length && isLowSurrogate(old.character(at: prefix)) { prefix -= 1 }
            if suffix > 0 && old.length - suffix < old.length && isLowSurrogate(old.character(at: old.length - suffix)) {
                suffix -= 1
            }
            let removed = NSRange(location: prefix, length: old.length - prefix - suffix)
            let inserted = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
            return (removed, inserted)
        }
    }

    // MARK: - Emphasis

    /// Wrap the selection in `marker`, or unwrap it if it's already wrapped —
    /// so the same chord turns bold on and off.
    ///
    /// With an empty selection this inserts the pair and puts the caret
    /// between them, ready to type.
    static func toggleWrap(_ text: String, selection: NSRange, marker: String) -> Edit {
        let ns = text as NSString
        let markerLength = (marker as NSString).length

        // Selection already carries the markers on the inside.
        if selection.length >= markerLength * 2 {
            let selected = ns.substring(with: selection)
            if selected.hasPrefix(marker) && selected.hasSuffix(marker) {
                let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
                let updated = ns.replacingCharacters(in: selection, with: inner)
                return Edit(text: updated,
                            selection: NSRange(location: selection.location, length: (inner as NSString).length))
            }
        }

        // Markers sit just outside the selection.
        let outerStart = selection.location - markerLength
        let outerEnd = selection.location + selection.length + markerLength
        if outerStart >= 0 && outerEnd <= ns.length {
            let outer = NSRange(location: outerStart, length: selection.length + markerLength * 2)
            let outerText = ns.substring(with: outer)
            if outerText.hasPrefix(marker) && outerText.hasSuffix(marker) {
                let inner = ns.substring(with: selection)
                let updated = ns.replacingCharacters(in: outer, with: inner)
                return Edit(text: updated,
                            selection: NSRange(location: outerStart, length: selection.length))
            }
        }

        let selected = ns.substring(with: selection)
        let wrapped = marker + selected + marker
        let updated = ns.replacingCharacters(in: selection, with: wrapped)
        return Edit(text: updated,
                    selection: NSRange(location: selection.location + markerLength, length: selection.length))
    }

    // MARK: - Headings

    /// Make the line the caret is on a heading of `level`, or take the heading off when it
    /// already is one of that level. A heading of another level changes level. Lines that are
    /// not plain text, such as list items, quotes and code, are left as they are.
    static func toggleHeading(_ text: String, selection: NSRange, level: Int, allowsFrontmatter: Bool = true) -> Edit {
        let ns = text as NSString
        let blocks = MarkdownBlocks(ns, allowsFrontmatter: allowsFrontmatter)
        let line = blocks.lines[blocks.lineIndex(at: min(max(0, selection.location), ns.length))]
        guard line.parent == nil else { return Edit(text: text, selection: selection) }

        let replaced: NSRange
        let inserted: String
        switch line.kind {
        case .heading(let current):
            guard let marker = line.marker else { return Edit(text: text, selection: selection) }
            replaced = NSRange(location: marker.location, length: line.contentStart - marker.location)
            inserted = current == level ? "" : String(repeating: "#", count: level) + " "
        case .paragraph, .blank:
            replaced = NSRange(location: line.range.location, length: 0)
            inserted = String(repeating: "#", count: level) + " "
        default:
            return Edit(text: text, selection: selection)
        }
        let updated = ns.replacingCharacters(in: replaced, with: inserted)
        let delta = (inserted as NSString).length - replaced.length
        func moved(_ position: Int) -> Int {
            if position < replaced.location || (position == replaced.location && replaced.length > 0) { return position }
            if position >= NSMaxRange(replaced) { return position + delta }
            return replaced.location + (inserted as NSString).length
        }
        let start = moved(selection.location)
        return Edit(text: updated, selection: NSRange(location: start, length: max(0, moved(NSMaxRange(selection)) - start)))
    }

    // MARK: - Links

    private static func isURL(_ candidate: String) -> Bool {
        guard !candidate.contains(" "), !candidate.contains("\n"), let url = URL(string: candidate),
              let scheme = url.scheme, !scheme.isEmpty else { return false }
        return url.host != nil
    }

    /// Turn the selection into a link: `[text](url)`. A selected address becomes the target and
    /// the caret goes in the text; selected words take the address on the clipboard, if it is
    /// one, or leave the caret in the empty parentheses. A selection that is a link already
    /// becomes its text again.
    static func link(_ text: String, selection: NSRange, clipboardURL: String? = nil) -> Edit {
        let ns = text as NSString
        let selected = ns.substring(with: selection)
        if selection.length > 0, selected.hasPrefix("["), selected.hasSuffix(")"),
           let middle = selected.range(of: "](") {
            let label = String(selected[selected.index(after: selected.startIndex)..<middle.lowerBound])
            return Edit(
                text: ns.replacingCharacters(in: selection, with: label),
                selection: NSRange(location: selection.location, length: (label as NSString).length))
        }
        let label: String
        let target: String
        let caretInLabel: Bool
        if selection.length > 0 && isURL(selected) {
            label = ""; target = selected; caretInLabel = true
        } else if let clipboard = clipboardURL.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }), isURL(clipboard) {
            label = selected; target = clipboard; caretInLabel = selection.length == 0
        } else {
            label = selected; target = ""; caretInLabel = selection.length == 0
        }
        let link = "[\(label)](\(target))"
        let caret = caretInLabel
            ? selection.location + 1
            : selection.location + (link as NSString).length - (target.isEmpty ? 1 : 0)
        return Edit(text: ns.replacingCharacters(in: selection, with: link), selection: NSRange(location: caret, length: 0))
    }

    // MARK: - Checkboxes

    /// Cycle the current line through the task states: plain text gains an
    /// unchecked box, an unchecked box becomes checked, and a checked box
    /// becomes unchecked again. A bullet keeps its indentation on the way.
    static func toggleCheckbox(_ text: String, selection: NSRange, allowsFrontmatter: Bool = true) -> Edit {
        let ns = text as NSString
        let blocks = MarkdownBlocks(ns, allowsFrontmatter: allowsFrontmatter)
        let line = blocks.lines[blocks.lineIndex(at: min(max(0, selection.location), ns.length))]

        // A heading, a code line or a rule is not text that a task can be made of.
        switch line.kind {
        case .heading, .fence, .code, .rawBlock, .frontmatter, .rule, .tableRow:
            return Edit(text: text, selection: selection)
        default: break
        }

        let replacement: NSRange
        let inserted: String
        if let box = line.checkbox {
            replacement = NSRange(location: box.location + 1, length: 1)
            inserted = line.isChecked ? " " : "x"
        } else if line.kind == .bullet || line.kind == .ordered, let marker = line.marker {
            replacement = NSRange(location: NSMaxRange(marker), length: 0)
            inserted = " [ ]"
        } else {
            let start = line.indent.location + line.indent.length
            replacement = NSRange(location: start, length: 0)
            inserted = "- [ ] "
        }
        let updated = ns.replacingCharacters(in: replacement, with: inserted)
        // Keep the caret at the same spot in the text, not the same offset —
        // adding "- [ ] " should carry it along rather than leave it behind.
        let delta = (inserted as NSString).length - replacement.length
        let caret = selection.location >= replacement.location ? selection.location + delta : selection.location
        return Edit(text: updated, selection: NSRange(location: max(line.range.location, caret), length: 0))
    }

    /// Completed and total checkbox counts, or nil when the note has no tasks.
    static func checkboxProgress(in text: String, allowsFrontmatter: Bool = false) -> (done: Int, total: Int)? {
        let tasks = MarkdownBlocks(text, allowsFrontmatter: allowsFrontmatter).lines.filter(\.isTask)
        guard !tasks.isEmpty else { return nil }
        return (tasks.filter(\.isChecked).count, tasks.count)
    }
}
