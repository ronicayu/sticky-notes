import XCTest
@testable import StickyNotesKit

final class MarkdownBlocksTests: XCTestCase {

    /// One word per line: the kind, `d` and the depth for a list item, `^` and the line of its parent.
    private func describe(_ text: String, frontmatter: Bool = true) -> [String] {
        MarkdownBlocks(text, allowsFrontmatter: frontmatter).lines.map { line in
            var word: String
            switch line.kind {
            case .blank: word = "blank"
            case .paragraph: word = "para"
            case .heading(let level): word = "h\(level)"
            case .bullet: word = "bullet"
            case .ordered: word = "ordered"
            case .task: word = line.isChecked ? "task-x" : "task"
            case .quote: word = "quote"
            case .fence: word = "fence"
            case .code: word = "code"
            case .rule: word = "rule"
            case .tableRow: word = "row"
            case .frontmatter: word = "front"
            case .rawBlock: word = "raw"
            }
            if line.kind == .ordered && line.isTask { word += "-task" }
            if line.isListItem { word += " d\(line.depth)" }
            if let parent = line.parent { word += " ^\(parent)" }
            return word
        }
    }

    func testEachKindOfLineIsRecognised() {
        let cases: [(String, [String])] = [
            ("", ["blank"]),
            ("plain", ["para"]),
            ("# One\n## Two\n###### Six", ["h1", "h2", "h6"]),
            ("#tag is not a heading", ["para"]),
            ("####### seven", ["para"]),
            ("- a\n* b\n+ c", ["bullet d0", "bullet d0", "bullet d0"]),
            ("1. a\n2) b", ["ordered d0", "ordered d0"]),
            ("- [ ] a\n- [x] b\n- [X] c", ["task d0", "task-x d0", "task-x d0"]),
            ("- [y] a", ["bullet d0"]),
            ("1. [ ] a", ["ordered-task d0"]),
            ("> quote\n> [!note] callout", ["quote", "quote"]),
            ("---\ntext\n---", ["front", "front", "front"]),
            ("a\n\n---\n\nb", ["para", "blank", "rule", "blank", "para"]),
            ("***\n___\n- - -", ["rule", "rule", "rule"]),
            ("| a | b |\n|---|---|\n| 1 | 2 |", ["row", "row", "row"]),
            ("a | b\nplain", ["para", "para"]),
            ("```\n- not a list\n# not a heading\n```", ["fence", "code", "code", "fence"]),
            ("~~~\n1. x\n~~~", ["fence", "code", "fence"]),
            ("para\n\n    indented code", ["para", "blank", "code"]),
            ("\t- tab item", ["code"]),
            ("![[embed.png]] and [[link]]", ["para"]),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(describe(text), expected, text.debugDescription)
        }
    }

    func testSetextUnderlinesAndTheRuleAreTold() {
        XCTAssertEqual(describe("Title\n---"), ["para", "para"])
        XCTAssertEqual(describe("Title\n===="), ["para", "para"])
        XCTAssertEqual(describe("Title\n\n---"), ["para", "blank", "rule"])
        XCTAssertEqual(describe("Title\n- - -"), ["para", "rule"])
    }

    func testFrontmatterNeedsItsClosingLineAndTheStartOfTheText() {
        XCTAssertEqual(describe("---\na: 1\n---\n- item"), ["front", "front", "front", "bullet d0"])
        XCTAssertEqual(describe("---\na: 1\n...\ntext"), ["front", "front", "front", "para"])
        XCTAssertEqual(describe("---\nnever closed\n- item"), ["rule", "para", "bullet d0"])
        XCTAssertEqual(describe("text\n---\na\n---"), ["para", "para", "para", "para"])
        XCTAssertEqual(describe("---\na\n---", frontmatter: false), ["rule", "para", "para"])
    }

    func testListLinesInsideFrontmatterAreNotItems() {
        XCTAssertTrue(MarkdownBlocks("---\ntags:\n  - a\n  - b\n---\n- real").lines.filter { $0.isListItem }.count == 1)
    }

    func testNestingFollowsTheIndentation() {
        XCTAssertEqual(describe("- a\n  - b\n    - c\n- d"), ["bullet d0", "bullet d1 ^0", "bullet d2 ^1", "bullet d0"])
        XCTAssertEqual(describe("- a\n\t- b\n\t\t- c\n- d"), ["bullet d0", "bullet d1 ^0", "bullet d2 ^1", "bullet d0"])
        XCTAssertEqual(describe("- a\n    - b\n        - c"), ["bullet d0", "bullet d1 ^0", "bullet d2 ^1"])
        XCTAssertEqual(describe("1. a\n  1. b\n2. c"), ["ordered d0", "ordered d1 ^0", "ordered d0"])
    }

    func testAnItemIndentedBetweenTwoLevelsNestsUnderTheShallowerOne() {
        XCTAssertEqual(describe("- a\n    - b\n  - c"), ["bullet d0", "bullet d1 ^0", "bullet d1 ^0"])
    }

    func testAnItemIndentedByFourColumnsWithNoListOpenIsCode() {
        XCTAssertEqual(describe("\t- a\n\t- b"), ["code", "code"])
        XCTAssertEqual(describe("text\n\n    - a"), ["para", "blank", "code"])
        XCTAssertEqual(describe("text\n    - a"), ["para", "para"])
        XCTAssertEqual(describe("  - a\n  - b"), ["bullet d0", "bullet d0"])
        XCTAssertEqual(describe("para\n\n    plain indented"), ["para", "blank", "code"])
    }

    func testWrappedAndIndentedLinesBelongToTheItem() {
        XCTAssertEqual(describe("- a\nlazy\n  more"), ["bullet d0", "para ^0", "para ^0"])
        XCTAssertEqual(describe("- a\n\n  second paragraph\n\nnot in the list"), ["bullet d0", "blank", "para ^0", "blank", "para"])
        XCTAssertEqual(describe("- a\n  - b\nlazy"), ["bullet d0", "bullet d1 ^0", "para ^1"])
    }

    func testAFencedBlockInsideAnItemBelongsToIt() {
        XCTAssertEqual(
            describe("- a\n  ```\n  - not\n  ```\n- b"),
            ["bullet d0", "fence ^0", "code ^0", "fence ^0", "bullet d0"])
    }

    func testAnOrderedItemThatDoesNotStartAtOneCannotInterruptAParagraph() {
        XCTAssertEqual(describe("text\n2. two"), ["para", "para"])
        XCTAssertEqual(describe("text\n1. one"), ["para", "ordered d0"])
        XCTAssertEqual(describe("text\n- bullet"), ["para", "bullet d0"])
        XCTAssertEqual(describe("text\n\n2. two"), ["para", "blank", "ordered d0"])
    }

    func testAHeadingEndsTheList() {
        XCTAssertEqual(describe("- a\n# h\n  - b"), ["bullet d0", "h1", "bullet d0"])
    }

    func testAListItemDoesNotNestUnderAnotherKindOfListAtTheSameLevel() {
        let blocks = MarkdownBlocks("- a\n- b\n1. c\n2. d\n* e")
        XCTAssertEqual(blocks.lines.map(\.position), [0, 1, 0, 1, 0])
        XCTAssertEqual(blocks.lines.map { $0.runStart }, [0, 0, 2, 2, 4])
    }

    // MARK: - Positions

    func testMarkerContentCheckboxAndNumberAreRecorded() {
        let text = "  - [x] done\n12.   twelve\n> quoted"
        let blocks = MarkdownBlocks(text)
        let task = blocks.lines[0]
        XCTAssertEqual(task.indent, NSRange(location: 0, length: 2))
        XCTAssertEqual(task.marker, NSRange(location: 2, length: 1))
        XCTAssertEqual(task.checkbox, NSRange(location: 4, length: 3))
        XCTAssertEqual(task.contentStart, 8)
        let ordered = blocks.lines[1]
        XCTAssertEqual(ordered.number, 12)
        XCTAssertEqual(ordered.marker, NSRange(location: 13, length: 3))
        XCTAssertEqual(ordered.contentStart, 19)
        XCTAssertEqual(ordered.markerCharacter, 0x2E)
        let quote = blocks.lines[2]
        XCTAssertEqual(quote.marker, NSRange(location: 26, length: 2))
        XCTAssertEqual(quote.contentStart, 28)
    }

    func testLineEndingsOfAllKindsAreMeasured() {
        let blocks = MarkdownBlocks("a\r\nb\rc\nd")
        XCTAssertEqual(blocks.lines.map(\.terminatorLength), [2, 1, 1, 0])
        XCTAssertEqual(blocks.lines.map(\.range), [
            NSRange(location: 0, length: 1), NSRange(location: 3, length: 1),
            NSRange(location: 5, length: 1), NSRange(location: 7, length: 1)])
    }

    func testTheLastLineIsEmptyWhenTheTextEndsWithABreak() {
        let blocks = MarkdownBlocks("- a\n")
        XCTAssertEqual(blocks.lines.count, 2)
        XCTAssertEqual(blocks.lineIndex(at: 4), 1)
        XCTAssertEqual(blocks.lineIndex(at: 3), 0)
    }

    func testPositionsCountUtf16Units() {
        let blocks = MarkdownBlocks("🎉 emoji\n- 买菜")
        XCTAssertEqual(blocks.lines[1].range.location, 9)
        XCTAssertEqual(blocks.lines[1].contentStart, 11)
    }

    // MARK: - The unit of indentation

    func testTheUnitIsWhatTheFirstNestedItemUses() {
        XCTAssertEqual(MarkdownBlocks("- a\n  - b").indentUnit(forLine: 0), .spaces(2))
        XCTAssertEqual(MarkdownBlocks("- a\n    - b").indentUnit(forLine: 1), .spaces(4))
        XCTAssertEqual(MarkdownBlocks("- a\n\t- b").indentUnit(forLine: 0), .tab)
        XCTAssertEqual(MarkdownBlocks("- a\n- b").indentUnit(forLine: 0), .tab)
        XCTAssertEqual(MarkdownBlocks("- a\n   - b").indentUnit(forLine: 0), .spaces(3))
    }

    func testTheUnitBelongsToTheListNotTheNote() {
        let blocks = MarkdownBlocks("- a\n  - b\n\ntext\n\n- c\n\t- d")
        XCTAssertEqual(blocks.indentUnit(forLine: 1), .spaces(2))
        XCTAssertEqual(blocks.indentUnit(forLine: 6), .tab)
    }

    func testAListWithNoNestedItemTakesTheUnitOfTheFirstListThatHasOne() {
        let blocks = MarkdownBlocks("- a\n- b\n\ntext\n\n- c\n  - d\n\n- e")
        XCTAssertEqual(blocks.indentUnit(forLine: 0), .spaces(2))
        XCTAssertEqual(blocks.indentUnit(forLine: 8), .spaces(2))
        XCTAssertEqual(MarkdownBlocks("- a\n- b").indentUnit(forLine: 1), .tab)
    }

    func testAFenceInAnItemEndsWhereTheItemEnds() {
        let blocks = MarkdownBlocks("- a\n  ```\n  code\n- b\n\n- c")
        XCTAssertEqual(blocks.lines.map(\.kind), [.bullet, .fence, .code, .bullet, .blank, .bullet])
        XCTAssertTrue(blocks.hasAmbiguousBlocks)
        XCTAssertFalse(MarkdownBlocks("```\ncode\n```\n- b").hasAmbiguousBlocks)
    }

    func testATableHeaderNeedsADelimiterRowWithAPipe() {
        XCTAssertEqual(MarkdownBlocks("a | b\n- c").lines.map(\.kind), [.paragraph, .bullet])
        XCTAssertNotEqual(MarkdownBlocks("a | b\n---\nc").lines[0].kind, .tableRow)
        XCTAssertEqual(MarkdownBlocks("a | b\n---|---\nc | d").lines.map(\.kind), [.tableRow, .tableRow, .tableRow])
        XCTAssertEqual(MarkdownBlocks("a | b\n- | -\nc | d").lines.map(\.kind), [.tableRow, .tableRow, .tableRow])
    }

    func testANumberThatDoesNotStartAtOneIsTextInsideAnItemsParagraph() {
        let year = MarkdownBlocks("- born in\n  1986. That year")
        XCTAssertEqual(year.lines.map(\.kind), [.bullet, .paragraph])
        XCTAssertEqual(year.lines[1].parent, 0)

        XCTAssertEqual(MarkdownBlocks("1. a\n   1. b").lines.map(\.kind), [.ordered, .ordered])
        XCTAssertEqual(MarkdownBlocks("1. a\n2. b").lines.map(\.kind), [.ordered, .ordered])
        XCTAssertEqual(MarkdownBlocks("- a\n\n  2. b").lines.map(\.kind), [.bullet, .blank, .ordered])
        XCTAssertEqual(MarkdownBlocks("- a\n  - ").lines.map(\.kind), [.bullet, .bullet])
        XCTAssertEqual(MarkdownBlocks("1. a\n   2. b", strictNesting: false).lines.map(\.kind), [.ordered, .ordered])
    }

    // MARK: - Subtrees and runs

    func testTheLastLineOfAnItemTakesInItsChildrenAndContinuations() {
        let blocks = MarkdownBlocks("- a\n  - b\n  wrapped\n\n  - c\n- d")
        XCTAssertEqual(blocks.lastLine(ofItem: 0), 4)
        XCTAssertEqual(blocks.lastLine(ofItem: 1), 2)
        XCTAssertEqual(blocks.lastLine(ofItem: 5), 5)
    }

    func testRunsListTheItemsOfOneLevel() {
        let blocks = MarkdownBlocks("1. a\n  1. x\n  2. y\n2. b\n3. c")
        XCTAssertEqual(blocks.run(containing: 3), [0, 3, 4])
        XCTAssertEqual(blocks.run(containing: 2), [1, 2])
    }

    // MARK: - Chunks

    func testAChunkIsAParagraphAFencedBlockOrATopLevelItemWithItsChildren() {
        let text = "intro\nline\n\n```\ncode\n\nmore\n```\n\n- a\n  - b\n- c\n\nlast"
        let blocks = MarkdownBlocks(text)
        XCTAssertEqual(blocks.lines.enumerated().filter { $0.element.startsChunk }.map(\.offset), [0, 3, 9, 11, 13])
    }

    func testTheChunkRangeTakesInTheChunksOnEachSide() {
        let text = "a\n\nb\n\nc\n\nd\n\ne"
        let blocks = MarkdownBlocks(text)
        let range = blocks.chunkRange(around: NSRange(location: 6, length: 1))
        XCTAssertEqual((text as NSString).substring(with: range), "b\n\nc\n\nd\n\n")
    }

    func testAFlatListIsReadItemByItem() {
        let text = (0..<50).map { "- item \($0)" }.joined(separator: "\n")
        let blocks = MarkdownBlocks(text)
        let range = blocks.chunkRange(around: NSRange(location: (text as NSString).range(of: "item 25").location, length: 1))
        XCTAssertEqual((text as NSString).substring(with: range), "- item 24\n- item 25\n- item 26\n")
    }
    // MARK: - Blocks that show their text as written

    func testListMarkersInsideAMathBlockAreNotItems() {
        XCTAssertEqual(describe("$$\n- a\n\n1. b\n$$\n- c"), ["raw", "raw", "raw", "raw", "raw", "bullet d0"])
        XCTAssertEqual(describe("$$x$$\n- c"), ["para", "bullet d0"], "a one-line span opens no block")
    }

    func testListMarkersInsideACommentAreNotItems() {
        XCTAssertEqual(describe("%%\n- [ ] hidden\n%%\n- shown"), ["raw", "raw", "raw", "bullet d0"])
        XCTAssertEqual(describe("%% note %%\n- shown"), ["para", "bullet d0"])
    }

    func testListMarkersInsideAnHTMLBlockAreNotItems() {
        XCTAssertEqual(describe("<div>\n- a\n- b\n</div>\n\n- c"), ["raw", "raw", "raw", "raw", "blank", "bullet d0"])
        XCTAssertEqual(describe("<!--\n- a\n\n- b\n-->\n- c"), ["raw", "raw", "raw", "raw", "raw", "bullet d0"])
        XCTAssertEqual(describe("<pre>\n- a\n\n- b\n</pre>\n- c"), ["raw", "raw", "raw", "raw", "raw", "bullet d0"])
    }

    func testATagInsideTextIsNotABlockAndASingleTagCannotInterruptAParagraph() {
        XCTAssertEqual(describe("<b>bold</b> text\n- a"), ["para", "bullet d0"])
        XCTAssertEqual(describe("text\n<span>\n- a"), ["para", "para", "bullet d0"])
        XCTAssertEqual(describe("text\n<div>\n- a"), ["para", "raw", "raw"])
    }

    func testANumberedItemWithABoxIsATaskThatKeepsItsNumber() {
        let line = MarkdownBlocks("2. [x] done").lines[0]
        XCTAssertEqual(line.kind, .ordered)
        XCTAssertTrue(line.isTask)
        XCTAssertTrue(line.isChecked)
        XCTAssertEqual(line.number, 2)
        XCTAssertEqual(MarkdownEditing.checkboxProgress(in: "1. [ ] a\n2. [x] b\n3. c")?.total, 2)
    }
}
