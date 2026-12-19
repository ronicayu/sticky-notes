import AppKit
import XCTest
@testable import StickyNotesKit

/// What is drawn for list markers in text that Obsidian shows as written, and for a numbered task.
@MainActor final class VerbatimBlockRenderingTests: XCTestCase {
    override func setUp() async throws { MarkdownStyler.showsSource = false }

    private func styled(_ text: String) -> NSTextStorage {
        let storage = NSTextStorage(string: text)
        MarkdownStyler.apply(to: storage)
        return storage
    }

    private func isBullet(_ storage: NSTextStorage, at needle: String) -> Bool {
        let at = (storage.string as NSString).range(of: needle).location
        return storage.attribute(.mdBullet, at: at, effectiveRange: nil) != nil
    }

    private func hasCheckbox(_ storage: NSTextStorage, at needle: String) -> Bool {
        let at = (storage.string as NSString).range(of: needle).location
        return storage.attribute(.checkboxRange, at: at, effectiveRange: nil) != nil
    }

    private func isIndentHidden(_ storage: NSTextStorage, at needle: String) -> Bool {
        let at = (storage.string as NSString).range(of: needle).location
        return storage.attribute(.mdIndent, at: at, effectiveRange: nil) != nil
    }

    func testNoBulletIsDrawnInAMathBlockACommentOrAnHTMLBlock() {
        let storage = styled("$$\n- math\n$$\n\n%%\n- comment\n%%\n\n<div>\n- html\n</div>\n\n- real")

        XCTAssertFalse(isBullet(storage, at: "- math"))
        XCTAssertFalse(isBullet(storage, at: "- comment"))
        XCTAssertFalse(isBullet(storage, at: "- html"))
        XCTAssertTrue(isBullet(storage, at: "- real"))
    }

    func testNoBoxIsDrawnInAVerbatimBlock() {
        let storage = styled("$$\n- [ ] math\n$$\n\n%%\n- [x] comment\n%%")

        XCTAssertFalse(hasCheckbox(storage, at: "- [ ] math"))
        XCTAssertFalse(hasCheckbox(storage, at: "- [x] comment"))
    }

    func testMarkdownInsideAMathBlockIsNotStyled() {
        let storage = styled("$$\na **b** c\n$$")
        let bold = (storage.string as NSString).range(of: "b").location

        XCTAssertNil(storage.attribute(.mdMarkerScope, at: bold - 2, effectiveRange: nil))
    }

    func testAFourSpaceCodeLineIsNotDrawnAsAnItem() {
        let storage = styled("text\n\n    - not an item\n    - [ ] nor a task")

        XCTAssertFalse(isBullet(storage, at: "- not"))
        XCTAssertFalse(isIndentHidden(storage, at: "    - not"))
        XCTAssertFalse(hasCheckbox(storage, at: "- [ ] nor"))
    }

    func testANumberedItemWithABoxIsDrawnAsATaskAndKeepsItsNumber() {
        let storage = styled("1. [ ] first\n2. [x] second")
        let ns = storage.string as NSString

        XCTAssertTrue(hasCheckbox(storage, at: "[ ] first"))
        XCTAssertTrue(hasCheckbox(storage, at: "[x] second"))
        let number = ns.range(of: "2.").location
        XCTAssertNotEqual(storage.attribute(.foregroundColor, at: number, effectiveRange: nil) as? NSColor, NSColor.clear,
                          "the number stays visible")
        XCTAssertNil(storage.attribute(.checkboxRange, at: number, effectiveRange: nil))
    }

    func testTheKeyThatTogglesATaskMakesANumberedItemOne() {
        let edit = MarkdownEditing.toggleCheckbox("1. buy milk", selection: NSRange(location: 4, length: 0))

        XCTAssertEqual(edit.text, "1. [ ] buy milk")
    }
}
