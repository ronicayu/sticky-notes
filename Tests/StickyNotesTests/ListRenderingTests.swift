import AppKit
import XCTest
@testable import StickyNotesKit

/// What a list looks like in the real editor: indents per depth, hanging wraps,
/// hidden indentation, the bullet glyph, caret snapping, and the source mode.
@MainActor final class ListRenderingTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var clock: ManualClock!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ListRendering-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = NoteStore(rootURL: root)
        clock = ManualClock()
        MarkdownStyler.showsSource = false
    }

    override func tearDown() async throws {
        MarkdownStyler.showsSource = false
        store?.stopWatching()
        try? FileManager.default.removeItem(at: root)
    }

    private func makeEditor(_ text: String) -> MarkdownEditorController {
        MarkdownEditorController(text: text, store: store, clock: clock, options: .note)
    }

    private func style(_ editor: MarkdownEditorController, at location: Int) -> NSParagraphStyle? {
        editor.textStorage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
    }

    private func location(of needle: String, in editor: MarkdownEditorController) -> Int {
        let found = (editor.textStorage.string as NSString).range(of: needle)
        XCTAssertNotEqual(found.location, NSNotFound, needle)
        return found.location
    }

    func testEachDepthIndentsByTheSameStep() throws {
        let editor = makeEditor("- a\n\t- b\n\t\t- c")
        let styles = try ["a", "b", "c"].map { try XCTUnwrap(style(editor, at: location(of: $0, in: editor))) }

        XCTAssertEqual(styles[0].firstLineHeadIndent, 0 as CGFloat)
        XCTAssertEqual(styles[1].firstLineHeadIndent, MarkdownStyler.listIndentPerDepth)
        XCTAssertEqual(styles[2].firstLineHeadIndent, 2 * MarkdownStyler.listIndentPerDepth)
    }

    func testIndentWidthDoesNotDependOnTheWhitespaceTheFileUses() throws {
        for unit in ["\t", "  ", "    "] {
            let editor = makeEditor("- a\n\(unit)- b")
            let nested = try XCTUnwrap(style(editor, at: location(of: "b", in: editor)))
            XCTAssertEqual(nested.firstLineHeadIndent, MarkdownStyler.listIndentPerDepth, unit.debugDescription)
        }
    }

    func testWrappedLinesHangUnderTheTextNotTheMarker() throws {
        let editor = makeEditor("- plain\n- [ ] task\n1. number")
        for needle in ["plain", "task", "number"] {
            let style = try XCTUnwrap(style(editor, at: location(of: needle, in: editor)))
            XCTAssertGreaterThan(style.headIndent, style.firstLineHeadIndent, needle)
        }
        let task = try XCTUnwrap(style(editor, at: location(of: "task", in: editor)))
        let bullet = try XCTUnwrap(style(editor, at: location(of: "plain", in: editor)))
        XCTAssertGreaterThan(task.headIndent, bullet.headIndent, "a task's text starts after its checkbox")
    }

    func testTheIndentIsHiddenAndTheCaretCannotRestInsideIt() throws {
        let editor = makeEditor("- a\n    - b")
        let indent = location(of: "    ", in: editor)
        XCTAssertNotNil(editor.textStorage.attribute(.mdIndent, at: indent, effectiveRange: nil))

        let forward = editor.textView(editor.textView, willChangeSelectionFromCharacterRange: NSRange(location: indent, length: 0),
                                      toCharacterRange: NSRange(location: indent + 2, length: 0))
        XCTAssertEqual(forward.location, indent + 4)
        let back = editor.textView(editor.textView, willChangeSelectionFromCharacterRange: NSRange(location: indent + 4, length: 0),
                                   toCharacterRange: NSRange(location: indent + 2, length: 0))
        XCTAssertEqual(back.location, indent)
    }

    func testABulletIsDrawnAsADotAndTheFileKeepsItsDash() throws {
        let editor = makeEditor("- one\n* two")
        for marker in [0, 6] {
            XCTAssertNotNil(editor.textStorage.attribute(.mdBullet, at: marker, effectiveRange: nil))
        }
        XCTAssertEqual(editor.textStorage.string, "- one\n* two")

        let layout = editor.textView.layoutManager!
        layout.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: editor.textStorage.length))
        let font = try XCTUnwrap(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        var dot: unichar = 0x2022
        var expected = CGGlyph(0)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(font as CTFont, &dot, &expected, 1))
        XCTAssertEqual(layout.cgGlyph(at: layout.glyphIndexForCharacter(at: 0)), expected)
    }

    func testOrderedNumbersUseTheMarkerInkAndFixedWidthDigits() throws {
        let editor = makeEditor("1. one\n2. two")
        let marker = editor.textStorage.attributes(at: 0, effectiveRange: nil)
        let body = editor.textStorage.attributes(at: location(of: "one", in: editor), effectiveRange: nil)

        XCTAssertNotEqual(marker[.foregroundColor] as? NSColor, body[.foregroundColor] as? NSColor)
        let font = try XCTUnwrap(marker[.font] as? NSFont)
        let widths = ["1", "2", "8"].map { ($0 as NSString).size(withAttributes: [.font: font]).width }
        XCTAssertEqual(widths[0], widths[1], accuracy: 0.001)
        XCTAssertEqual(widths[1], widths[2], accuracy: 0.001)
    }

    func testSourceModeShowsEveryMarkerAsPlainText() throws {
        MarkdownStyler.showsSource = true
        let editor = makeEditor("# Title\n- a\n\t- [x] b\n1. c\n**bold**")
        let storage = editor.textStorage
        editor.textView.setSelectedRange(NSRange(location: storage.length, length: 0))
        editor.restyle()

        for key in [NSAttributedString.Key.mdHidden, .mdIndent, .mdBullet, .mdAtomic, .checkboxRange] {
            var found = false
            storage.enumerateAttribute(key, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if value != nil { found = true }
            }
            XCTAssertFalse(found, "\(key) is set in source mode")
        }
        let heading = try XCTUnwrap(storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        let body = try XCTUnwrap(storage.attribute(.font, at: location(of: "- a", in: editor), effectiveRange: nil) as? NSFont)
        XCTAssertGreaterThan(heading.pointSize, body.pointSize, "heading sizes stay")
        let bold = try XCTUnwrap(storage.attribute(.font, at: location(of: "bold", in: editor), effectiveRange: nil) as? NSFont)
        XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold), "emphasis stays")
    }

    func testSourceModeDoesNotMoveTheCaretOverTheIndent() {
        MarkdownStyler.showsSource = true
        let editor = makeEditor("- a\n    - b")
        let indent = location(of: "    ", in: editor)
        let moved = editor.textView(editor.textView, willChangeSelectionFromCharacterRange: NSRange(location: indent, length: 0),
                                    toCharacterRange: NSRange(location: indent + 2, length: 0))
        XCTAssertEqual(moved.location, indent + 2)
    }

    func testSwitchingSourceModeRestylesTheSameEditor() {
        let editor = makeEditor("- a\n\t- b")
        XCTAssertNotNil(editor.textStorage.attribute(.mdIndent, at: 4, effectiveRange: nil))

        MarkdownStyler.showsSource = true
        editor.restyle()
        XCTAssertNil(editor.textStorage.attribute(.mdIndent, at: 4, effectiveRange: nil))

        MarkdownStyler.showsSource = false
        editor.restyle()
        XCTAssertNotNil(editor.textStorage.attribute(.mdIndent, at: 4, effectiveRange: nil))
    }

    func testTheIndentOfAContinuationLineIsHiddenSoItSitsUnderTheItemText() throws {
        let editor = makeEditor("- item\n  cont\n1. one\n   more\n- [ ] task\n      wrapped\n\t- nested\n\t  tail")
        let layout = try XCTUnwrap(editor.textView.layoutManager)
        layout.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: editor.textStorage.length))
        for (item, continuation) in [("item", "cont"), ("one", "more"), ("task", "wrapped"), ("nested", "tail")] {
            let itemAt = location(of: item, in: editor)
            let contAt = location(of: continuation, in: editor)
            XCTAssertNotNil(editor.textStorage.attribute(.mdIndent, at: contAt - 1, effectiveRange: nil), continuation)
            XCTAssertNotNil(editor.textStorage.attribute(.mdAtomic, at: contAt - 1, effectiveRange: nil), continuation)
            let itemX = layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: itemAt)).x
                + layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: itemAt), effectiveRange: nil).minX
            let contX = layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: contAt)).x
                + layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: contAt), effectiveRange: nil).minX
            XCTAssertEqual(contX, itemX, accuracy: 0.5, "\(continuation) does not sit under \(item)")
        }
    }

    func testASelectionEndsAtTheEdgeOfTheMarkerItReaches() {
        let editor = makeEditor("- a\n    - nested")
        let marker = location(of: "- nested", in: editor)
        let start = marker + 2
        // Shift-Left from the start of the text takes in the space after the marker.
        let selected = editor.textView(
            editor.textView, willChangeSelectionFromCharacterRange: NSRange(location: start, length: 0),
            toCharacterRange: NSRange(location: start - 1, length: 1))
        XCTAssertEqual(selected, NSRange(location: marker, length: 2))
        // Shift-Right from the start of the line goes through the indent in one step.
        let indent = location(of: "    ", in: editor)
        let forward = editor.textView(
            editor.textView, willChangeSelectionFromCharacterRange: NSRange(location: indent, length: 0),
            toCharacterRange: NSRange(location: indent, length: 2))
        XCTAssertEqual(forward, NSRange(location: indent, length: 4))
    }

    func testAHiddenIndentTakesNoRoomSoTheMarkerSitsAtTheDepthIndent() throws {
        for unit in ["\t", "  ", "    "] {
            let editor = makeEditor("- a\n\(unit)- nested\n\(unit)\(unit)- deep")
            let layout = try XCTUnwrap(editor.textView.layoutManager)
            layout.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: editor.textStorage.length))
            func x(of needle: String) -> CGFloat {
                let glyph = layout.glyphIndexForCharacter(at: location(of: needle, in: editor))
                return layout.location(forGlyphAt: glyph).x + layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX
            }
            let padding = editor.textView.textContainer?.lineFragmentPadding ?? 0
            XCTAssertEqual(x(of: "- nested"), padding + MarkdownStyler.listIndentPerDepth, accuracy: 0.5, unit.debugDescription)
            XCTAssertEqual(x(of: "- deep"), padding + 2 * MarkdownStyler.listIndentPerDepth, accuracy: 0.5, unit.debugDescription)
            let style = try XCTUnwrap(style(editor, at: location(of: "nested", in: editor)))
            XCTAssertEqual(x(of: "nested"), padding + style.headIndent, accuracy: 0.5, unit.debugDescription)
        }
    }
}
