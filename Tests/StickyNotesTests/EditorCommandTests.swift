import XCTest
@testable import StickyNotesKit

/// The text edits behind the heading, link and strikethrough keys, as pure functions of the
/// text and the selection. The caret is written `|` and a selection `‹…›`.
final class EditorCommandTests: XCTestCase {
    private func parse(_ annotated: String) -> (String, NSRange) {
        var text = annotated
        if let open = text.range(of: "‹"), let close = text.range(of: "›") {
            let before = String(text[..<open.lowerBound])
            let inner = String(text[open.upperBound..<close.lowerBound])
            let after = String(text[close.upperBound...])
            return (before + inner + after, NSRange(location: (before as NSString).length, length: (inner as NSString).length))
        }
        let caret = text.range(of: "|")!
        let before = String(text[..<caret.lowerBound])
        text.removeSubrange(caret)
        return (text, NSRange(location: (before as NSString).length, length: 0))
    }

    private func show(_ edit: MarkdownEditing.Edit) -> String {
        let ns = edit.text as NSString
        if edit.selection.length == 0 {
            return ns.substring(to: edit.selection.location) + "|" + ns.substring(from: edit.selection.location)
        }
        return ns.substring(to: edit.selection.location) + "‹" + ns.substring(with: edit.selection) + "›"
            + ns.substring(from: NSMaxRange(edit.selection))
    }

    private func heading(_ annotated: String, _ level: Int, frontmatter: Bool = false) -> String {
        let (text, selection) = parse(annotated)
        return show(MarkdownEditing.toggleHeading(text, selection: selection, level: level, allowsFrontmatter: frontmatter))
    }

    private func link(_ annotated: String, clipboard: String? = nil) -> String {
        let (text, selection) = parse(annotated)
        return show(MarkdownEditing.link(text, selection: selection, clipboardURL: clipboard))
    }

    // MARK: Headings

    func testAParagraphBecomesAHeadingAndTheCaretStaysInTheWords() {
        XCTAssertEqual(heading("plain te|xt", 2), "## plain te|xt")
        XCTAssertEqual(heading("|plain", 1), "# |plain")
        XCTAssertEqual(heading("first\n\nsecond| line\nthird", 3), "first\n\n### second| line\nthird")
    }

    func testTheSameLevelAgainTakesTheHeadingOff() {
        XCTAssertEqual(heading("## Title| here", 2), "Title| here")
        XCTAssertEqual(heading("##|  Title", 2), "|Title")
    }

    func testAnotherLevelChangesTheLevel() {
        XCTAssertEqual(heading("# Ti|tle", 3), "### Ti|tle")
        XCTAssertEqual(heading("###### Ti|tle", 1), "# Ti|tle")
    }

    func testAnEmptyLineGetsAMarkerToTypeAfter() {
        XCTAssertEqual(heading("a\n|\nb", 2), "a\n## |\nb")
    }

    func testListItemsQuotesAndCodeAreNotMadeHeadings() {
        for text in ["- it|em", "> quo|te", "1. nu|mber", "```\nco|de\n```", "- [ ] ta|sk"] {
            XCTAssertEqual(heading(text, 1), text, text)
        }
    }

    func testTheHeadingKeyActsOnTheLineWhereTheSelectionStarts() {
        XCTAssertEqual(heading("‹one two›\nthree", 1), "# ‹one two›\nthree")
    }

    // MARK: Links

    func testSelectedWordsBecomeALinkWithTheCaretInTheAddress() {
        XCTAssertEqual(link("see ‹the docs› now"), "see [the docs](|) now")
    }

    func testSelectedWordsTakeTheAddressOnTheClipboard() {
        XCTAssertEqual(link("see ‹docs› now", clipboard: "https://example.com/a"), "see [docs](https://example.com/a)| now")
        XCTAssertEqual(link("see ‹docs› now", clipboard: "not an address"), "see [docs](|) now")
    }

    func testASelectedAddressBecomesTheTargetWithTheCaretInTheText() {
        XCTAssertEqual(link("go ‹https://example.com› now"), "go [|](https://example.com) now")
    }

    func testNoSelectionMakesAnEmptyLinkWithTheCaretInTheText() {
        XCTAssertEqual(link("a |b"), "a [|]()b")
        XCTAssertEqual(link("a |b", clipboard: "https://example.com"), "a [|](https://example.com)b")
    }

    func testASelectedLinkBecomesItsTextAgain() {
        XCTAssertEqual(link("x ‹[docs](https://example.com)› y"), "x ‹docs› y")
    }

    // MARK: Strikethrough

    func testStrikethroughWrapsAndUnwrapsTheSelection() {
        let (text, selection) = parse("a ‹b› c")
        let wrapped = MarkdownEditing.toggleWrap(text, selection: selection, marker: "~~")
        XCTAssertEqual(show(wrapped), "a ~~‹b›~~ c")
        XCTAssertEqual(show(MarkdownEditing.toggleWrap(wrapped.text, selection: wrapped.selection, marker: "~~")), "a ‹b› c")
    }
}
