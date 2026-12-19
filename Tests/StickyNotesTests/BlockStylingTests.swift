import AppKit
import XCTest
@testable import StickyNotesKit

/// What quotes, callouts, code, rules, tables, headings, finished tasks and Chinese text look like.
@MainActor final class BlockStylingTests: XCTestCase {
    override func setUp() async throws { MarkdownStyler.showsSource = false }
    override func tearDown() async throws { MarkdownStyler.showsSource = false }

    private func styled(_ text: String, caret: Int? = nil) -> NSTextStorage {
        let storage = NSTextStorage(string: text)
        MarkdownStyler.apply(to: storage)
        MarkdownStyler.updateMarkerVisibility(in: storage, selection: NSRange(location: caret ?? NSNotFound, length: 0))
        return storage
    }

    private func at(_ needle: String, in storage: NSTextStorage) -> Int {
        let found = (storage.string as NSString).range(of: needle)
        XCTAssertNotEqual(found.location, NSNotFound, needle)
        return found.location
    }

    private func font(_ storage: NSTextStorage, _ needle: String) -> NSFont? {
        storage.attribute(.font, at: at(needle, in: storage), effectiveRange: nil) as? NSFont
    }

    private func paragraph(_ storage: NSTextStorage, _ needle: String) -> NSParagraphStyle? {
        storage.attribute(.paragraphStyle, at: at(needle, in: storage), effectiveRange: nil) as? NSParagraphStyle
    }

    private func has(_ key: NSAttributedString.Key, _ storage: NSTextStorage, _ needle: String) -> Bool {
        storage.attribute(key, at: at(needle, in: storage), effectiveRange: nil) != nil
    }

    // MARK: Quotes

    func testAQuoteIsIndentedAndMarkedForABarAndItsMarkerHidesAwayFromTheCaret() throws {
        let storage = styled("> quoted words\n> second line\n\nafter")

        XCTAssertEqual(storage.attribute(.mdQuoteDepth, at: at("quoted", in: storage), effectiveRange: nil) as? Int, 1)
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "quoted")).headIndent, 12 as CGFloat)
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "quoted")).firstLineHeadIndent, 12 as CGFloat)
        XCTAssertFalse(has(.mdQuoteDepth, storage, "after"))
        XCTAssertTrue(has(.mdHidden, storage, "> quoted"), "the marker is hidden while the caret is elsewhere")
    }

    func testTheMarkerOfAQuoteShowsWhileTheCaretIsOnItsLine() {
        let storage = styled("> quoted words\n\nafter", caret: 6)

        XCTAssertFalse(has(.mdHidden, storage, "> quoted"))
    }

    func testANestedQuoteHasOneBarPerLevelAndIndentsFurther() throws {
        let storage = styled("> > deep\n> shallow")

        XCTAssertEqual(storage.attribute(.mdQuoteDepth, at: at("deep", in: storage), effectiveRange: nil) as? Int, 2)
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "deep")).headIndent, 24 as CGFloat)
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "shallow")).headIndent, 12 as CGFloat)
    }

    func testTheTitleLineOfACalloutIsBoldAndItsTypeUsesTheLinkColour() throws {
        let storage = styled("> [!note] Read this\n> body text")

        XCTAssertTrue(try XCTUnwrap(font(storage, "Read this")).fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertFalse(try XCTUnwrap(font(storage, "body text")).fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertEqual(storage.attribute(.foregroundColor, at: at("[!note]", in: storage), effectiveRange: nil) as? NSColor,
                       MarkdownStyler.linkColor)
    }

    // MARK: Code

    func testFencedCodeIsMonospacedOnATintedBlockWithDimFenceLines() throws {
        let storage = styled("intro\n\n```swift\nlet x = 1\n```\n\nafter")

        XCTAssertTrue(try XCTUnwrap(font(storage, "let x")).fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertTrue(has(.mdCodeBlock, storage, "let x"))
        XCTAssertTrue(has(.mdCodeBlock, storage, "```swift"))
        XCTAssertFalse(has(.mdCodeBlock, storage, "after"))
        XCTAssertEqual(storage.attribute(.foregroundColor, at: at("```swift", in: storage), effectiveRange: nil) as? NSColor,
                       MarkdownStyler.markerColor)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: at("let x", in: storage), effectiveRange: nil) as? NSColor,
                       MarkdownStyler.bodyColor)
        XCTAssertFalse(has(.mdHidden, storage, "```swift"), "a fence is dimmed, never hidden")
    }

    func testIndentedCodeGetsTheSameBlock() throws {
        let storage = styled("text\n\n    indented line")

        XCTAssertTrue(has(.mdCodeBlock, storage, "indented"))
        XCTAssertTrue(try XCTUnwrap(font(storage, "indented")).fontDescriptor.symbolicTraits.contains(.monoSpace))
    }

    func testMarkdownInsideACodeBlockIsLeftAlone() {
        let storage = styled("```\n**not bold** and # not a heading\n```")

        XCTAssertFalse(has(.mdMarkerScope, storage, "**not"))
        XCTAssertFalse(has(.mdMarkerScope, storage, "# not"))
    }

    // MARK: Rules

    func testARuleIsDrawnAndItsTextIsHiddenAwayFromTheCaret() {
        let storage = styled("above\n\n---\n\nbelow")

        XCTAssertTrue(has(.mdRule, storage, "---"))
        XCTAssertTrue(has(.mdHidden, storage, "---"))
    }

    func testTheTextOfARuleShowsWhileTheCaretIsOnIt() {
        let storage = styled("above\n\n---\n\nbelow", caret: 8)

        XCTAssertFalse(has(.mdHidden, storage, "---"))
    }

    // MARK: Tables

    func testATableIsMonospacedWithItsMarkersLeftOnShow() throws {
        let storage = styled("| a | **b** |\n|---|---|\n| 1 | 2 |")

        XCTAssertTrue(try XCTUnwrap(font(storage, "| a")).fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertTrue(try XCTUnwrap(font(storage, "|---")).fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertFalse(has(.mdMarkerScope, storage, "**b"), "a hidden marker would put the columns out of line")
        XCTAssertEqual(storage.attribute(.foregroundColor, at: at("|---", in: storage), effectiveRange: nil) as? NSColor,
                       MarkdownStyler.markerColor)
    }

    // MARK: Headings

    func testHeadingsStepDownInSizeAndTheNoteTitleIsBiggerThanTheLargest() throws {
        let storage = styled("# One\n\n## Two\n\n### Three\n\n#### Four\n\n##### Five\n\n###### Six")
        let base = MarkdownStyler.baseFontSize
        let sizes = try ["One", "Two", "Three", "Four", "Five", "Six"].map { try XCTUnwrap(font(storage, $0)).pointSize }

        XCTAssertEqual(sizes, [base + 4, base + 2, base + 1, base, base, base])
        XCTAssertGreaterThan(NoteWindowController.titleExpandedFont.pointSize, sizes[0], "the title must not look like an H1")
    }

    func testHeadingsFourToSixAreBoldAtBodySizeWithTheirMarkersHidden() throws {
        let storage = styled("#### Four\n\ntext")

        XCTAssertTrue(try XCTUnwrap(font(storage, "Four")).fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(has(.mdHidden, storage, "#### "))
    }

    func testAHeadingStartsAfterRoomAboveItAndBoldInsideKeepsTheHeadingSize() throws {
        let storage = styled("para\n\n## Two with **bold**")

        XCTAssertGreaterThan(try XCTUnwrap(paragraph(storage, "Two")).paragraphSpacingBefore, 0 as CGFloat)
        let bold = try XCTUnwrap(font(storage, "bold"))
        XCTAssertEqual(bold.pointSize, MarkdownStyler.baseFontSize + 2)
        XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold))
    }

    // MARK: Finished tasks

    func testTheTextOfAFinishedTaskIsQuieterThanAnOpenOne() {
        let storage = styled("- [x] done thing\n- [ ] open thing")

        XCTAssertEqual(storage.attribute(.foregroundColor, at: at("done thing", in: storage), effectiveRange: nil) as? NSColor,
                       Appearance.secondaryInk)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: at("open thing", in: storage), effectiveRange: nil) as? NSColor,
                       MarkdownStyler.bodyColor)
    }

    func testALinkInAFinishedTaskKeepsItsOwnColour() {
        let storage = styled("- [x] see [docs](https://example.com) now")

        XCTAssertEqual(storage.attribute(.foregroundColor, at: at("docs", in: storage), effectiveRange: nil) as? NSColor,
                       MarkdownStyler.linkColor)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: at("now", in: storage), effectiveRange: nil) as? NSColor,
                       Appearance.secondaryInk)
    }

    // MARK: Chinese text

    func testALineWithChineseTextHasMoreRoomBetweenLines() throws {
        let storage = styled("plain english line\n\n中文的一行，要有更大的行距。\n\n- 列表里的中文\n- plain item\n\n## 标题")

        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "plain english")).lineHeightMultiple, MarkdownStyler.lineHeightMultiple)
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "中文的")).lineHeightMultiple, MarkdownStyler.cjkLineHeightMultiple)
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "列表里")).lineHeightMultiple, MarkdownStyler.cjkLineHeightMultiple)
        XCTAssertGreaterThan(try XCTUnwrap(paragraph(storage, "列表里")).headIndent, 0 as CGFloat, "the list keeps its indent")
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "plain item")).lineHeightMultiple, MarkdownStyler.lineHeightMultiple)
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "标题")).lineHeightMultiple, MarkdownStyler.cjkLineHeightMultiple)
        XCTAssertGreaterThan(MarkdownStyler.cjkLineHeightMultiple, MarkdownStyler.lineHeightMultiple)
    }

    // MARK: Code spans

    func testACodeSpanIsMarkedForARoundedTint() {
        let storage = styled("use `swift build` now")

        XCTAssertTrue(has(.mdInlineCode, storage, "swift build"))
        XCTAssertFalse(has(.mdInlineCode, storage, "now"))
    }

    // MARK: Source mode

    func testSourceModeKeepsFontsAndColoursButHidesIndentsAndDrawsNothing() throws {
        MarkdownStyler.showsSource = true
        let storage = styled("> quote\n\n```\ncode\n```\n\n---\n\n## Head\n\n| a |\n|---|\n\n`span`")

        for key in [NSAttributedString.Key.mdQuoteDepth, .mdCodeBlock, .mdRule] {
            var found = false
            storage.enumerateAttribute(key, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if value != nil { found = true }
            }
            XCTAssertFalse(found, "\(key.rawValue) is drawn in source mode")
        }
        XCTAssertEqual(try XCTUnwrap(paragraph(storage, "quote")).headIndent, 0 as CGFloat)
        XCTAssertTrue(try XCTUnwrap(font(storage, "code")).fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertTrue(try XCTUnwrap(font(storage, "| a")).fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertEqual(try XCTUnwrap(font(storage, "Head")).pointSize, MarkdownStyler.baseFontSize + 2)
        XCTAssertFalse(has(.mdHidden, storage, "## "), "nothing is hidden")
    }

    // MARK: Drawing

    private func render(_ text: String, size: NSSize = NSSize(width: 240, height: 200)) throws -> NSBitmapImageRep {
        let store = NoteStore(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("BlockDraw-\(UUID().uuidString)"))
        let editor = MarkdownEditorController(text: text, store: store, clock: ManualClock(), options: .note)
        editor.textView.frame = NSRect(origin: .zero, size: size)
        editor.textView.layoutManager?.ensureLayout(for: editor.textView.textContainer!)
        let bitmap = try XCTUnwrap(editor.textView.bitmapImageRepForCachingDisplay(in: editor.textView.bounds))
        editor.textView.cacheDisplay(in: editor.textView.bounds, to: bitmap)
        return bitmap
    }

    /// The alpha of the pixel at a point of the view, whose y grows downwards like the bitmap's.
    private func alpha(_ bitmap: NSBitmapImageRep, x: Int, y: Int) -> CGFloat {
        bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0
    }

    func testTheEditorDrawsABlockBehindCodeABarBesideAQuoteAndALineForARule() throws {
        let code = try render("```\ncode\n```")
        XCTAssertGreaterThan(alpha(code, x: 200, y: 20), 0.01 as CGFloat, "no tint behind the code block")
        XCTAssertEqual(alpha(code, x: 200, y: 150), 0 as CGFloat, "tint below the block")

        let quote = try render("> quoted")
        let bar = (0..<30).map { alpha(quote, x: 6 + 0, y: 8 + $0) }.max() ?? 0
        XCTAssertGreaterThan(bar, 0.1 as CGFloat, "no bar beside the quote")

        let rule = try render("above\n\n---\n\nbelow")
        let row = (0..<80).filter { alpha(rule, x: 120, y: 8 + $0) > 0.1 }
        XCTAssertFalse(row.isEmpty, "no line for the rule")
    }

    func testRedrawingOneLineOfACodeBlockLeavesNoNotchInTheTint() throws {
        let store = NoteStore(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("BlockDraw-\(UUID().uuidString)"))
        let editor = MarkdownEditorController(text: "```\na\nb\nc\nd\n```", store: store, clock: ManualClock(), options: .note)
        let view = editor.textView
        view.frame = NSRect(x: 0, y: 0, width: 240, height: 200)
        let layout = try XCTUnwrap(view.layoutManager)
        layout.ensureLayout(for: view.textContainer!)
        let glyph = layout.glyphIndexForCharacter(at: 8)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)

        let context = try XCTUnwrap(CGContext(
            data: nil, width: 240, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: 200)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        layout.drawBackground(forGlyphRange: NSRange(location: glyph, length: 1), at: view.textContainerOrigin)
        NSGraphicsContext.restoreGraphicsState()
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))

        let corner = bitmap.colorAt(x: Int(view.textContainerOrigin.x), y: Int(line.minY + view.textContainerOrigin.y) + 1)?.alphaComponent ?? 0
        XCTAssertGreaterThan(corner, 0.04 as CGFloat, "the tint has a rounded corner inside the block")
    }

    func testNoTintIsDrawnBehindACodeSpanInSourceMode() {
        MarkdownStyler.showsSource = true
        let storage = NSTextStorage(string: "a `span` b")
        MarkdownStyler.apply(to: storage)
        var found = false
        storage.enumerateAttribute(.mdInlineCode, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if value != nil { found = true }
        }
        XCTAssertFalse(found)
    }

    func testNothingIsDrawnBehindTheTextInSourceMode() throws {
        MarkdownStyler.showsSource = true
        let code = try render("```\ncode\n```")

        XCTAssertEqual(alpha(code, x: 200, y: 20), 0 as CGFloat)
    }
}
