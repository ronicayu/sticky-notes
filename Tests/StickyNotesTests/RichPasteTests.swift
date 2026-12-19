import AppKit
import XCTest
@testable import StickyNotesKit

/// What a paste puts in the note when the pasteboard holds HTML or rich text.
@MainActor
final class RichPasteTests: XCTestCase {
    private func board(html: String? = nil, rtf: NSAttributedString? = nil, plain: String? = nil, png: Data? = nil) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("sticky-test-\(UUID().uuidString)"))
        addTeardownBlock { board.releaseGlobally() }
        board.clearContents()
        if let html { board.setData(Data(html.utf8), forType: .html) }
        if let rtf, let data = try? rtf.data(from: NSRange(location: 0, length: rtf.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            board.setData(data, forType: .rtf)
        }
        if let plain { board.setString(plain, forType: .string) }
        if let png { board.setData(png, forType: .png) }
        return board
    }

    private func converted(_ html: String, plain: String = "") -> String? {
        RichPaste.markdown(from: board(html: html, plain: plain))
    }

    func testHeadingsParagraphsAndEmphasisBecomeMarkdown() {
        let result = converted("<h2>Plan</h2><p>Ship <strong>fast</strong> and <em>clean</em>, not <del>late</del>.</p>", plain: "Plan\nShip fast")
        XCTAssertEqual(result, "## Plan\n\nShip **fast** and *clean*, not ~~late~~.")
    }

    func testLinksAndImages() {
        let result = converted("<p>See <a href=\"https://example.com/a?b=1&amp;c=2\">the page</a> now</p><img src=\"https://x.test/p.png\" alt=\"pic\">", plain: "See the page now")
        XCTAssertEqual(result, "See [the page](https://example.com/a?b=1&c=2) now\n\n![pic](https://x.test/p.png)")
    }

    func testEmbeddedImageDataIsLeftOut() {
        let result = converted("<p>Text</p><img src=\"data:image/png;base64,AAAA\">", plain: "")
        XCTAssertEqual(result, "Text")
    }

    func testListsKeepOrderAndNesting() {
        let html = "<ul><li>one</li><li>two<ul><li>inner</li></ul></li></ul><ol><li>first</li><li>second</li></ol>"
        XCTAssertEqual(converted(html, plain: "x"), "- one\n- two\n\t- inner\n\n1. first\n2. second")
    }

    func testCodeAndQuotes() {
        let html = "<p>Use <code>a*b</code> here</p><pre><code>let x = 1\nlet y = 2</code></pre><blockquote><p>said</p></blockquote>"
        XCTAssertEqual(converted(html, plain: "x"), "Use `a*b` here\n\n```\nlet x = 1\nlet y = 2\n```\n\n> said")
    }

    func testEmphasisKeepsItsSpacesOutsideTheMarks() {
        XCTAssertEqual(converted("<p>a<b> bold </b>b</p>", plain: "x"), "a **bold** b")
    }

    func testWordsThatLookLikeMarkdownAreEscaped() {
        XCTAssertEqual(converted("<p>2 * 3 and snake_case_name</p><p># not a heading</p>", plain: "x"), "2 \\* 3 and snake_case_name\n\n\\# not a heading")
    }

    func testBrowserFragmentMarkersAndScriptsAreHandled() {
        let html = "<html><head><style>p{color:red}</style></head><body><!--StartFragment--><p>Hi <b>there</b></p><!--EndFragment--><script>alert(1)</script></body></html>"
        XCTAssertEqual(converted(html, plain: "x"), "Hi **there**")
    }

    func testRichTextConvertsBoldItalicAndLinks() {
        let body = NSFont.systemFont(ofSize: 12)
        let bold = NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask)
        let italic = NSFontManager.shared.convert(body, toHaveTrait: .italicFontMask)
        let text = NSMutableAttributedString(string: "Plain ", attributes: [.font: body])
        text.append(NSAttributedString(string: "bold", attributes: [.font: bold]))
        text.append(NSAttributedString(string: " ", attributes: [.font: body]))
        text.append(NSAttributedString(string: "slanted", attributes: [.font: italic]))
        text.append(NSAttributedString(string: " ", attributes: [.font: body]))
        text.append(NSAttributedString(string: "site", attributes: [.font: body, .link: URL(string: "https://example.com")!]))
        XCTAssertEqual(RichPaste.markdown(from: text), "Plain **bold** *slanted* [site](https://example.com)")
    }

    func testPlainTextAndMarkdownAreLeftAlone() {
        XCTAssertNil(RichPaste.markdown(from: board(plain: "just words")))
        XCTAssertNil(RichPaste.markdown(from: board(html: "<p><b>x</b></p>", plain: "# Title\n- a\n- b")), "Markdown from Obsidian stays as it is")
        XCTAssertNil(RichPaste.markdown(from: board(html: "<p>same</p>", plain: "same")), "nothing to add")
    }

    func testAnImageIsNeverPastedAsRichText() {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        let attachment = NSTextAttachment()
        attachment.image = image
        let text = NSMutableAttributedString(attachment: attachment)
        XCTAssertNil(RichPaste.markdown(from: board(rtf: text, plain: "\u{FFFC}")))
        XCTAssertNil(RichPaste.markdown(from: board(plain: "", png: Data([0x89, 0x50]))))
    }

    // MARK: In the text view

    private func textView(_ text: String = "") -> TodoTextView {
        let view = TodoTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.isRichText = false
        view.string = text
        return view
    }

    func testPasteInsertsMarkdownAsOneUndoStep() {
        let view = textView("Hello ")
        view.setSelectedRange(NSRange(location: 6, length: 0))
        let general = NSPasteboard.general
        let saved = general.pasteboardItems?.compactMap { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
        defer {
            general.clearContents()
            for pair in saved?.first ?? [] { general.setData(pair.1, forType: pair.0) }
        }
        general.clearContents()
        general.setData(Data("<p>a <b>bold</b> move</p>".utf8), forType: .html)
        general.setString("a bold move", forType: .string)
        view.paste(nil)
        XCTAssertEqual(view.string, "Hello a **bold** move")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 21, length: 0))
    }

    func testPasteAsPlainTextKeepsThePlainText() {
        let view = textView("")
        let general = NSPasteboard.general
        let saved = general.pasteboardItems?.compactMap { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
        defer {
            general.clearContents()
            for pair in saved?.first ?? [] { general.setData(pair.1, forType: pair.0) }
        }
        general.clearContents()
        general.setData(Data("<p>a <b>bold</b> move</p>".utf8), forType: .html)
        general.setString("a bold move", forType: .string)
        view.pasteAsPlainText(nil)
        XCTAssertEqual(view.string, "a bold move")
    }

    func testHeadingPastedMidLineLosesItsMark() {
        let view = textView("Intro: ")
        view.setSelectedRange(NSRange(location: 7, length: 0))
        let general = NSPasteboard.general
        let saved = general.pasteboardItems?.compactMap { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
        defer {
            general.clearContents()
            for pair in saved?.first ?? [] { general.setData(pair.1, forType: pair.0) }
        }
        general.clearContents()
        general.setData(Data("<h1>Title</h1>".utf8), forType: .html)
        general.setString("Titles", forType: .string)
        view.paste(nil)
        XCTAssertEqual(view.string, "Intro: Title")
    }
}
