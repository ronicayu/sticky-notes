import XCTest
@testable import StickyNotesKit

/// Every case is written the way it looks on screen: `|` is the caret, `‹…›` a
/// selection, so a row reads as "this, then that key, gives this".
final class ListEditingTests: XCTestCase {

    private func parse(_ annotated: String) -> (text: String, selection: NSRange) {
        if let open = annotated.range(of: "‹"), let close = annotated.range(of: "›") {
            let before = String(annotated[..<open.lowerBound])
            let inner = String(annotated[open.upperBound..<close.lowerBound])
            let after = String(annotated[close.upperBound...])
            return (before + inner + after,
                    NSRange(location: (before as NSString).length, length: (inner as NSString).length))
        }
        guard let caret = annotated.range(of: "|") else { return (annotated, NSRange(location: 0, length: 0)) }
        let before = String(annotated[..<caret.lowerBound])
        let after = String(annotated[caret.upperBound...])
        return (before + after, NSRange(location: (before as NSString).length, length: 0))
    }

    private func render(_ edit: MarkdownEditing.Edit) -> String {
        let ns = edit.text as NSString
        let selection = edit.selection
        if selection.length == 0 { return ns.substring(to: selection.location) + "|" + ns.substring(from: selection.location) }
        return ns.substring(to: selection.location) + "‹" + ns.substring(with: selection) + "›"
            + ns.substring(from: NSMaxRange(selection))
    }

    /// The annotated result, or nil when the key is left to the text view.
    private func press(_ key: ListEditing.Key, _ annotated: String) -> String? {
        let (text, selection) = parse(annotated)
        return ListEditing.handle(key, in: text, selection: selection).map(render)
    }

    private func assertRows(
        _ key: ListEditing.Key, _ rows: [(String, String?)], file: StaticString = #filePath, line: UInt = #line
    ) {
        for (input, expected) in rows {
            XCTAssertEqual(press(key, input), expected, "\(key) on \(input.debugDescription)", file: file, line: line)
        }
    }

    // MARK: - Return

    func testReturnContinuesEachKindOfItem() {
        assertRows(.newline, [
            ("- a|", "- a\n- |"),
            ("* a|", "* a\n* |"),
            ("+ a|", "+ a\n+ |"),
            ("2. a|", "2. a\n3. |"),
            ("4) a|", "4) a\n5) |"),
            ("- [ ] a|", "- [ ] a\n- [ ] |"),
            ("  - [x] milk|", "  - [x] milk\n  - [ ] |"),
            ("* [X] a|", "* [X] a\n* [ ] |"),
            ("- p\n\t- a|", "- p\n\t- a\n\t- |"),
            ("- p\n    - a|", "- p\n    - a\n    - |"),
            ("-   wide|", "-   wide\n-   |"),
            ("- 买菜|", "- 买菜\n- |"),
        ])
    }

    func testReturnInTheMiddleSplitsTheItem() {
        assertRows(.newline, [
            ("- a|b", "- a\n- |b"),
            ("- |ab", "- \n- |ab"),
            ("3. ab|c", "3. ab\n4. |c"),
        ])
    }

    func testReturnReplacesTheSelection() {
        assertRows(.newline, [
            ("- ‹foo› bar", "- \n- | bar"),
            ("- a‹b\n- c›d", "- a\n- |d"),
        ])
    }

    func testReturnBeforeTheMarkerPutsAnEmptyItemAboveAndKeepsTheCaretWithTheItem() {
        assertRows(.newline, [
            ("|- foo", "- \n|- foo"),
            ("-| foo", "- \n-| foo"),
            ("  |- foo", "  - \n  |- foo"),
            ("- [ ]| foo", "- [ ] \n- [ ]| foo"),
            ("- [x]| foo", "- [ ] \n- [x]| foo"),
        ])
    }

    func testReturnOnAnEmptyItemEndsTheListWhereverTheCaretIs() {
        assertRows(.newline, [
            ("- a\n- |", "- a\n\n|"),
            ("|- ", "\n|"),
            ("-| ", "\n|"),
            ("- [ ] |", "\n|"),
            ("1. |", "\n|"),
            ("- a\n- |\n- b", "- a\n\n|\n- b"),
        ])
    }

    func testReturnOnAnEmptyNestedItemMovesItOutOneLevelAtATime() {
        assertRows(.newline, [
            ("- a\n  - |", "- a\n- |"),
            ("- a\n\t- |", "- a\n- |"),
            ("- a\n    - |", "- a\n- |"),
            ("- a\n\t- b\n\t\t- |", "- a\n\t- b\n\t- |"),
        ])
        XCTAssertEqual(press(.newline, "- a\n- |"), "- a\n\n|")
    }

    func testReturnOnAnEmptyNestedItemKeepsTheItemsAfterItWhereTheyAre() {
        let result = press(.newline, "- a\n\t- b\n\t- |\n\t- c")
        XCTAssertEqual(result, "- a\n\t- b\n- |\n\t- c")
    }

    func testReturnContinuesAQuoteAndEndsItOnAnEmptyLine() {
        assertRows(.newline, [
            ("> a|", "> a\n> |"),
            ("> [!note] Title|", "> [!note] Title\n> |"),
            (">> a|", ">> a\n>> |"),
            ("> > a|", "> > a\n> > |"),
            ("> a|b", "> a\n> |b"),
            ("> |", "\n|"),
            (">|", "\n|"),
            ("‹> a›", nil),
        ])
    }

    func testReturnIsLeftToTheTextViewOutsideListsAndQuotes() {
        assertRows(.newline, [
            ("plain|", nil),
            ("# heading|", nil),
            ("|", nil),
            ("```\n- a|\n```", nil),
            ("---\n- a|\n---\n", nil),
            ("| a | b |\n|---|---|\n| 1|", nil),
            ("‹- fo›o", nil),
            ("‹- ›foo", nil),
            ("‹  - foo›", nil),
        ])
    }

    func testReturnUsesTheLineEndingOfTheNote() {
        XCTAssertEqual(press(.newline, "- a|\r\n- b"), "- a\r\n- |\r\n- b")
        XCTAssertEqual(press(.newline, "- a\r\n- |\r\n- b"), "- a\r\n\r\n|\r\n- b")
    }

    // MARK: - Numbers

    func testReturnRenumbersTheListItIsIn() {
        assertRows(.newline, [
            ("1. a\n2. b|\n3. c", "1. a\n2. b\n3. |\n4. c"),
            ("3. a|\n4. b", "3. a\n4. |\n5. b"),
            ("1. a|\n2. b\n3. c\n4. d", "1. a\n2. |\n3. b\n4. c\n5. d"),
            ("9. a|\n10. b", "9. a\n10. |\n11. b"),
            ("1. a\n2. b|\n\ntext\n\n1. x\n3. y", "1. a\n2. b\n3. |\n\ntext\n\n1. x\n3. y"),
        ])
    }

    func testReturnBeforeTheMarkerRenumbersTheItemsBelow() {
        XCTAssertEqual(press(.newline, "1. a\n|2. b\n3. c"), "1. a\n2. \n|3. b\n4. c")
    }

    func testAListNumberedByTheAuthorIsNotRenumbered() {
        assertRows(.newline, [
            ("1. a|\n1. b\n1. c", "1. a\n1. |\n1. b\n1. c"),
            ("1. a|\n3. b", "1. a\n2. |\n3. b"),
            ("1. a|\n2. b\n7. c", "1. a\n2. |\n2. b\n7. c"),
        ])
    }

    func testNumbersInAnotherListAreNeverTouched() {
        let text = "1. a\n2. b\n\ntext\n\n5. x\n5. y\n\n- bullet\n\n1. later\n3. gap"
        let (_, _) = parse(text)
        let edit = ListEditing.handle(.newline, in: text, selection: NSRange(location: 8, length: 0))
        let after = edit?.text ?? ""
        XCTAssertTrue(after.hasSuffix("\n\ntext\n\n5. x\n5. y\n\n- bullet\n\n1. later\n3. gap"), after)
    }

    // MARK: - Tab

    func testTabNestsAnItemUnderTheOneAboveWithATab() {
        assertRows(.tab, [
            ("- a\n- b|", "- a\n\t- b|"),
            ("- a\n- |b", "- a\n\t- |b"),
            ("- a\n|- b", "- a\n\t|- b"),
            ("* a\n* b|", "* a\n\t* b|"),
            ("1. a\n2. b|", "1. a\n\t1. b|"),
            ("- [ ] a\n- [ ] b|", "- [ ] a\n\t- [ ] b|"),
            ("- a\n\t- b\n- c|", "- a\n\t- b\n\t- c|"),
        ])
    }

    func testTabKeepsTheUnitAListAlreadyUses() {
        assertRows(.tab, [
            ("- a\n  - b\n- c|", "- a\n  - b\n  - c|"),
            ("- a\n    - b\n- c|", "- a\n    - b\n    - c|"),
            ("- a\n\t- b\n- c|", "- a\n\t- b\n\t- c|"),
            ("- a\n   - b\n- c|", "- a\n   - b\n   - c|"),
        ])
    }

    func testTabNeverGoesDeeperThanOneLevelUnderTheItemAbove() {
        assertRows(.tab, [
            ("- a|", "- a|"),
            ("- a\n\t- b|", "- a\n\t- b|"),
            ("- a\n  - b|", "- a\n  - b|"),
            ("- a\n\t- b\n\t\t- c|", "- a\n\t- b\n\t\t- c|"),
            ("- a\n- b\n  - c|", "- a\n- b\n  - c|"),
            ("text\n\n- a|", "text\n\n- a|"),
        ])
    }

    func testTabOnTheFirstItemOfASecondListDoesNotJoinTheFirst() {
        assertRows(.tab, [("- a\n\ntext\n\n- b|", "- a\n\ntext\n\n- b|"), ("- a\n\n1. b|", "- a\n\n1. b|")])
    }

    func testTabMovesTheItemsNestedInIt() {
        assertRows(.tab, [
            ("- a\n- b|\n  - c", "- a\n  - b|\n    - c"),
            ("- a\n- b|\n\t- c\n- d", "- a\n\t- b|\n\t\t- c\n- d"),
            ("- a\n- b|\n  wrapped\n- c", "- a\n\t- b|\n\t  wrapped\n- c"),
        ])
    }

    func testTabOnAWrappedLineMovesItsItem() {
        XCTAssertEqual(press(.tab, "- a\n- b\n  cont|"), "- a\n\t- b\n\t  cont|")
    }

    func testTabNestsEveryItemInTheSelection() {
        assertRows(.tab, [
            ("- a\n‹- b\n- c›", "- a\n‹\t- b\n\t- c›"),
            ("- a\n‹- b\n\t- c\n- d›", "- a\n‹\t- b\n\t\t- c\n\t- d›"),
            ("- a\n‹- b\n\n- c›", "- a\n‹\t- b\n\n\t- c›"),
            ("- a\n‹- b\n›- c", "- a\n‹\t- b\n›- c"),
        ])
    }

    func testTabInOrderedListsRenumbersBothLists() {
        assertRows(.tab, [
            ("1. a\n2. b|\n3. c", "1. a\n\t1. b|\n2. c"),
            ("1. a\n\t1. x\n2. b|\n3. c", "1. a\n\t1. x\n\t2. b|\n2. c"),
            ("1. a\n2. b\n3. c|", "1. a\n2. b\n\t1. c|"),
            ("1. a\n2. b|\n3. c\n4. d", "1. a\n\t1. b|\n2. c\n3. d"),
            ("3. a\n4. b|\n5. c", "3. a\n\t1. b|\n4. c"),
        ])
    }

    func testTabLeavesAnAuthorsNumbersAlone() {
        XCTAssertEqual(press(.tab, "1. a\n1. b|\n1. c"), "1. a\n\t1. b|\n1. c")
    }

    func testTabIsLeftToTheTextViewOutsideLists() {
        assertRows(.tab, [("plain|", nil), ("# h|", nil), ("> q|", nil), ("```\n- a|\n```", nil), ("|", nil)])
    }

    // MARK: - Shift-Tab

    func testShiftTabMovesAnItemOutOneLevel() {
        assertRows(.backtab, [
            ("- a\n\t- b|", "- a\n- b|"),
            ("- a\n  - b|", "- a\n- b|"),
            ("- a\n    - b|", "- a\n- b|"),
            ("- a\n   - b|", "- a\n- b|"),
            ("- a\n\t- b\n\t\t- c|", "- a\n\t- b\n\t- c|"),
            ("- [ ] a\n\t- [x] b|", "- [ ] a\n- [x] b|"),
        ])
    }

    func testShiftTabOnATopLevelItemChangesNothingAndIsStillHandled() {
        assertRows(.backtab, [("- a|", "- a|"), ("plain|", nil), ("# h|", nil)])
    }

    func testShiftTabTakesTheNestedItemsAlong() {
        assertRows(.backtab, [
            ("- a\n\t- b|\n\t\t- c", "- a\n- b|\n\t- c"),
            ("- a\n  - b|\n    wrapped\n    - c", "- a\n- b|\n  wrapped\n  - c"),
        ])
    }

    func testShiftTabMovesEveryItemInTheSelection() {
        assertRows(.backtab, [
            ("- a\n\t‹- b\n\t- c›", "- a\n‹- b\n- c›"),
            ("‹- a\n\t- b›", "‹- a\n- b›"),
        ])
    }

    func testShiftTabInOrderedListsRenumbersBothLists() {
        assertRows(.backtab, [
            ("1. a\n\t1. b|\n2. c", "1. a\n2. b|\n3. c"),
            ("1. a\n\t1. b\n\t2. c|\n2. d", "1. a\n\t1. b\n2. c|\n3. d"),
            ("1. a\n\t1. b|\n\t2. c", "1. a\n2. b|\n\t1. c"),
        ])
    }

    // MARK: - Backspace

    func testBackspaceAtTheStartOfTheTextRemovesTheMarkerAndKeepsTheIndent() {
        assertRows(.backspace, [
            ("- |a", "|a"),
            ("* |a", "|a"),
            ("1. |a", "|a"),
            ("- [ ] |a", "|a"),
            ("- [x] |a", "|a"),
            ("- |", "|"),
            ("- p\n\t- |a", "- p\n\t|a"),
            ("- p\n  - |a", "- p\n  |a"),
            ("-   |wide", "|wide"),
        ])
    }

    func testBackspaceThenOutdentsThenJoinsTheLine() {
        let first = press(.backspace, "- p\n\t- |a")
        XCTAssertEqual(first, "- p\n\t|a")
        let second = press(.backspace, first ?? "")
        XCTAssertEqual(second, "- p\n|a")
        XCTAssertNil(press(.backspace, second ?? ""), "the third press joins the line, which the text view does")
    }

    func testBackspaceOutdentsADeeperWrappedLineOneLevel() {
        XCTAssertNil(press(.backspace, "text\n\t\t|a"), "a line that continues no item is left alone")
        XCTAssertEqual(press(.backspace, "- p\n  - q\n\t\t|a"), "- p\n  - q\n\t|a")
    }

    func testBackspaceElsewhereIsLeftToTheTextView() {
        assertRows(.backspace, [
            ("- a|b", nil),
            ("|- a", nil),
            ("-| a", nil),
            ("- ‹a›", nil),
            ("‹- a›", nil),
            ("plain|", nil),
            ("# |h", nil),
            ("> |q", nil),
            ("```\n- |a\n```", nil),
            ("|", nil),
        ])
    }

    func testBackspaceOnAnOrderedItemClosesTheGap() {
        assertRows(.backspace, [
            ("1. a\n2. |b\n3. c", "1. a\n|b\n2. c"),
            ("1. a\n2. b\n3. |c", "1. a\n2. b\n|c"),
            ("1. a\n1. |b\n1. c", "1. a\n|b\n1. c"),
        ])
    }

    // MARK: - Only what changed is changed

    private func change(_ key: ListEditing.Key, _ annotated: String) -> (range: NSRange, replacement: String)? {
        let (text, selection) = parse(annotated)
        return ListEditing.handle(key, in: text, selection: selection)?.change(from: text)
    }

    func testEachKeyChangesTheLeastText() {
        let tab = change(.tab, "- a\n- b|")
        XCTAssertEqual(tab?.range, NSRange(location: 4, length: 0))
        XCTAssertEqual(tab?.replacement, "\t")

        let ret = change(.newline, "- a|\n- b")
        XCTAssertEqual(ret?.range.length, 0)
        XCTAssertEqual(ret?.replacement.count, 3)

        let back = change(.backspace, "- p\n\t- |a")
        XCTAssertEqual(back?.range, NSRange(location: 5, length: 2))
        XCTAssertEqual(back?.replacement, "")

        let back2 = change(.backtab, "- a\n\t- b|")
        XCTAssertEqual(back2?.range, NSRange(location: 4, length: 1))
    }

    func testRenumberingReachesOnlyAsFarAsTheListGoes() {
        let text = "intro\n\n1. a\n2. b|\n3. c\n4. d\n\nafter\n\n1. other"
        let (plain, selection) = parse(text)
        let edit = ListEditing.handle(.newline, in: plain, selection: selection)
        let change = edit?.change(from: plain)
        let end = NSMaxRange(change?.range ?? NSRange())
        XCTAssertGreaterThanOrEqual(change?.range.location ?? 0, (plain as NSString).range(of: "2. b").location)
        XCTAssertLessThanOrEqual(end, (plain as NSString).range(of: "d\n").location + 1)
        XCTAssertEqual(edit?.text, "intro\n\n1. a\n2. b\n3. \n4. c\n5. d\n\nafter\n\n1. other")
    }

    func testAKeyOnANoteWithManyListsLeavesTheOthersByteForByte() {
        let lists = (0..<20).map { "\($0 + 1). one\n\($0 + 3). two" }.joined(separator: "\n\npara\n\n")
        let text = "# Title\n\n" + lists
        let caret = (text as NSString).range(of: "10. one").location
        let edit = ListEditing.handle(.tab, in: text, selection: NSRange(location: caret, length: 0))
        let change = edit?.change(from: text)
        XCTAssertEqual(change?.range.length, 0, "the first item of a list has nothing to nest under")
        XCTAssertEqual(edit?.text, text)
    }

    // MARK: - Review fixes

    func testBackspaceBetweenTheIndentAndTheMarkerTakesTheItemOutOneLevel() {
        assertRows(.backspace, [
            ("- a\n    |- b", "- a\n|- b"),
            ("- a\n  |- b", "- a\n|- b"),
            ("- a\n\t|- b", "- a\n|- b"),
            ("- a\n\t\t|- b", "- a\n\t|- b"),
            ("- a\n  - b\n    |- c\n    - d", "- a\n  - b\n  |- c\n    - d"),
            ("  |- a", "|- a"),
            ("- a\n|- b", nil),
        ])
    }

    func testBackspaceOnTheFirstOrderedItemRenumbersTheRestOfTheList() {
        assertRows(.backspace, [
            ("1. |a\n2. b\n3. c", "|a\n1. b\n2. c"),
            ("1. a\n2. |b\n3. c", "1. a\n|b\n2. c"),
            ("1. |a\n1. b\n1. c", "|a\n1. b\n1. c"),
            ("1. |a\n2. b\n\nplain\n\n1. x\n2. y", "|a\n1. b\n\nplain\n\n1. x\n2. y"),
        ])
    }

    func testTabAndShiftTabLeaveCodeAndFenceLinesToTheTextView() {
        let rows: [(String, String?)] = [
            ("- a\n- b\n  ```\n  co|de\n  ```", nil),
            ("- a\n  ```\n  co|de\n  ```", nil),
            ("- a\n  ```|\n  code\n  ```", nil),
            ("```\nco|de\n```", nil),
        ]
        assertRows(.tab, rows)
        assertRows(.backtab, rows)
    }

    func testTabNestsAnItemUnderTheItemAboveWhateverItsMarker() {
        assertRows(.tab, [
            ("- a\n* b|", "- a\n\t* b|"),
            ("1. a\n- b|", "1. a\n\t- b|"),
            ("- a\n1. b|", "- a\n\t1. b|"),
            ("- a\n\n* b|", "- a\n\n* b|"),
        ])
    }

    func testShiftTabTakesAnIndentedTopLevelItemOut() {
        assertRows(.backtab, [
            ("  - a|", "- a|"),
            ("    1. a|", "1. a|"),
        ])
    }

    func testAListInsideAQuoteKeepsItsQuotePrefixAndNeverTakesATab() {
        assertRows(.newline, [
            ("> - a|", "> - a\n> - |"),
            ("> 1. a|", "> 1. a\n> 2. |"),
            ("> - [x] a|", "> - [x] a\n> - [ ] |"),
            ("> a|", "> a\n> |"),
            ("> - |", "\n|"),
        ])
        for key in [ListEditing.Key.tab, .backtab] {
            XCTAssertEqual(press(key, "> - a|"), "> - a|")
            XCTAssertNil(press(key, "> plain|"))
        }
    }

    func testAListThatStartsOverAfterABlankLineIsNumberedOnItsOwn() {
        assertRows(.newline, [
            ("1. a\n2. b|\n3. c\n\n1. x\n2. y", "1. a\n2. b\n3. |\n4. c\n\n1. x\n2. y"),
            ("1. a\n2. b\n\n3. c|", "1. a\n2. b\n\n3. c\n4. |"),
        ])
    }

    func testANewListNestsWithTheUnitTheNoteAlreadyUses() {
        assertRows(.tab, [
            ("- a\n  - b\n\ntext\n\n- c\n- d|", "- a\n  - b\n\ntext\n\n- c\n  - d|"),
            ("- a\n  - b\n\ntext\n\n- c\n\t- d\n\t- e|", "- a\n  - b\n\ntext\n\n- c\n\t- d\n\t\t- e|"),
            ("- c\n- d|", "- c\n\t- d|"),
        ])
    }
}
