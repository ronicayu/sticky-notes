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

    func testItemsWhoseTextIsAParagraphStayOneList() {
        XCTAssertEqual(converted("<ul><li><p>one</p></li><li><p>two</p><ul><li><p>inner</p></li></ul></li></ul>"), "- one\n- two\n\t- inner")
        XCTAssertEqual(converted("<ol><li><p>one</p></li><li><div>two</div></li></ol>"), "1. one\n2. two")
        XCTAssertEqual(converted("<ul><li><p></p></li><li><p>two</p></li></ul>"), "- two")
    }

    func testNewlinesBetweenTagsAreNotText() {
        XCTAssertEqual(converted("<ul>\n  <li>one</li>\n  <li><p>two</p>\n    <ul>\n<li>inner</li>\n</ul>\n</li>\n</ul>\n"), "- one\n- two\n\t- inner")
        XCTAssertEqual(converted("<p><b>a</b>\nb   c&nbsp;d</p>"), "**a** b c d")
    }

    func testAnItemHoldingAHeadingACodeBlockOrAnEmptyLineLeavesNoLoneMarker() {
        XCTAssertEqual(converted("<ul><li><h3>one</h3></li><li>two</li></ul>"), "- one\n- two")
        XCTAssertEqual(converted("<ul><li><pre>code</pre></li></ul>"), "```\ncode\n```")
        XCTAssertEqual(converted("<ul><li><p><br></p></li><li>two</li></ul>"), "- two")
        XCTAssertEqual(converted("<h2>1. Intro</h2>"), "## 1. Intro")
    }

    func testOnlyRealCheckboxesMakeATask() {
        XCTAssertEqual(converted("<ul><li data-role=\"checkbox\">one</li></ul>"), "- one")
        XCTAssertEqual(converted("<ul><li><input data-type=\"x\" type=\"checkbox\" checked> one</li></ul>"), "- [x] one")
    }

    func testAListAsGoogleDocsWritesIt() {
        let item = { (text: String) in
            "<li dir=\"ltr\" aria-level=\"1\"><p dir=\"ltr\" role=\"presentation\"><span style=\"font-weight:400\">\(text)</span></p></li>"
        }
        XCTAssertEqual(converted("<b style=\"font-weight:normal;\"><ul>\(item("one"))\(item("two"))</ul></b>"), "- one\n- two")
    }

    func testChecklistsKeepTheirBoxes() {
        XCTAssertEqual(
            converted("<ul><li><input type=\"checkbox\" checked> done</li><li><input class=\"checked\" type=\"checkbox\"> open</li></ul>"),
            "- [x] done\n- [ ] open")
        XCTAssertEqual(
            converted("<ul><li role=\"checkbox\" aria-checked=\"true\"><p>done</p></li><li role=\"checkbox\" aria-checked=\"false\"><p>open</p></li></ul>"),
            "- [x] done\n- [ ] open")
        XCTAssertEqual(converted("<p><input type=\"checkbox\"> <b>not</b> a list</p>"), "**not** a list")
    }

    func testCodeAndQuotes() {
        let html = "<p>Use <code>a*b</code> here</p><pre><code>let x = 1\nlet y = 2</code></pre><blockquote><p>said</p></blockquote>"
        XCTAssertEqual(converted(html, plain: "x"), "Use `a*b` here\n\n```\nlet x = 1\nlet y = 2\n```\n\n> said")
    }

    func testEmphasisKeepsItsSpacesOutsideTheMarks() {
        XCTAssertEqual(converted("<p>a<b> bold </b>b</p>", plain: "x"), "a **bold** b")
    }

    func testWordsThatLookLikeMarkdownAreEscaped() {
        XCTAssertEqual(converted("<p>2 * 3 and snake_case_name <b>ok</b></p><p># not a heading</p>", plain: "x"), "2 \\* 3 and snake_case_name **ok**\n\n\\# not a heading")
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

    private func paste(into text: String, at caret: Int? = nil, from board: NSPasteboard, plain: Bool = false) -> TodoTextView {
        let view = textView(text)
        view.pasteboard = board
        view.setSelectedRange(NSRange(location: caret ?? (text as NSString).length, length: 0))
        plain ? view.pasteAsPlainText(nil) : view.paste(nil)
        return view
    }

    func testPasteInsertsMarkdownAndLeavesTheCaretAfterIt() {
        let view = paste(into: "Hello ", from: board(html: "<p>a <b>bold</b> move</p>", plain: "a bold move"))
        XCTAssertEqual(view.string, "Hello a **bold** move")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 21, length: 0))
    }

    func testPasteAsPlainTextKeepsThePlainText() {
        let view = paste(into: "", from: board(html: "<p>a <b>bold</b> move</p>", plain: "a bold move"), plain: true)
        XCTAssertEqual(view.string, "a bold move")
    }

    func testHeadingPastedMidLineLosesItsMark() {
        let view = paste(into: "Intro: ", from: board(html: "<h1>Title</h1>", plain: "Titles"))
        XCTAssertEqual(view.string, "Intro: Title")
    }

    // MARK: Code, terminal output and cells paste as they were copied

    func testCodeCopiedFromAnEditorPastesExactly() {
        let code = "def foo_bar(a, b):\n    return a * b"
        let html = "<meta charset='utf-8'><div style=\"font-family: Menlo, monospace; white-space: pre;\">"
            + "<div><span style=\"color:#00f\">def</span> foo_bar(a, b):</div>"
            + "<div>&nbsp;&nbsp;&nbsp;&nbsp;<span>return</span> a * b</div></div>"
        let view = paste(into: "", from: board(html: html, plain: code))
        XCTAssertEqual(view.string, code)
    }

    func testTerminalOutputInAMonospacedFacePastesExactly() {
        let output = "$ ls -la\ntotal 8\ndrwxr-xr-x  2 me  staff  64 Dec 20 notes"
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let styled = NSAttributedString(string: output, attributes: [.font: mono])
        let view = paste(into: "", from: board(rtf: styled, plain: output))
        XCTAssertEqual(view.string, output)
    }

    func testBoldMonospacedTerminalTextStillPastesExactly() {
        let bold = NSFontManager.shared.convert(NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), toHaveTrait: .boldFontMask)
        let output = "error: failed"
        let view = paste(into: "", from: board(rtf: NSAttributedString(string: output, attributes: [.font: bold]), plain: output))
        XCTAssertEqual(view.string, output)
    }

    func testSpreadsheetCellsPasteWithTheirTabs() {
        let cells = "Name\tQty\nApple\t3"
        let html = "<table><tbody><tr><td><b>Name</b></td><td>Qty</td></tr><tr><td>Apple</td><td>3</td></tr></tbody></table>"
        let view = paste(into: "", from: board(html: html, plain: cells))
        XCTAssertEqual(view.string, cells)
    }

    func testHTMLOfDivsAndSpansOnlyPastesAsPlainText() {
        let view = paste(into: "", from: board(html: "<div><span>one</span></div><div><span>  two</span></div>", plain: "one\n  two"))
        XCTAssertEqual(view.string, "one\n  two")
    }

    // MARK: Markdown that reads the same everywhere

    func testTagLikeWordsAreEscapedSoTheyStayVisible() {
        XCTAssertEqual(converted("<p>Use the &lt;div&gt; tag, <b>now</b></p>", plain: "x"), "Use the \\<div> tag, **now**")
    }

    func testPunctuationAtTheEdgeOfEmphasisMovesOutsideTheMarks() {
        XCTAssertEqual(converted("你好，<b>世界。</b>再见", plain: "x"), "你好，**世界**。再见")
        let bold = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 12), toHaveTrait: .boldFontMask)
        let rich = NSMutableAttributedString(string: "你好，", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        rich.append(NSAttributedString(string: "世界。", attributes: [.font: bold]))
        rich.append(NSAttributedString(string: "再见", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        XCTAssertEqual(RichPaste.markdown(from: rich), "你好，**世界**。再见")
    }

    func testLinkTargetsWithSpacesOrParenthesesAreWrapped() {
        XCTAssertEqual(
            converted("<a href=\"https://en.wikipedia.org/wiki/Foo_(bar)\">Foo</a>", plain: "Foo"),
            "[Foo](<https://en.wikipedia.org/wiki/Foo_(bar)>)")
        XCTAssertEqual(
            converted("<a href=\"https://x.test/a b\">A</a>", plain: "A"), "[A](<https://x.test/a b>)")
    }

    func testARelativeLinkKeepsOnlyItsText() {
        XCTAssertEqual(converted("<p>see <a href=\"/wiki/Foo\">Foo</a> and <b>more</b></p>", plain: "x"), "see Foo and **more**")
    }

    func testTrackingPixelsAreDropped() {
        XCTAssertEqual(
            converted("<p>Hi <b>there</b></p><img src=\"https://track.example.com/o?id=1\" width=\"1\" height=\"1\">", plain: "x"),
            "Hi **there**")
    }

    func testGoogleDocsWrapperIsNotBoldAndPastesAsPlainText() {
        let code = "def f():\n    return 1"
        let wrapper = "<meta charset='utf-8'><b style=\"font-weight:normal;\" id=\"docs-internal-guid-1\">"
            + "<p><span>def f():</span></p><p><span>    return 1</span></p></b>"
        XCTAssertNil(RichPaste.markdown(from: board(html: wrapper, plain: code)))
    }

    func testGoogleDocsWrapperAroundRealBoldKeepsOnlyTheBold() {
        let html = "<b style=\"font-weight:normal;\" id=\"docs-internal-guid-2\"><p><span>Plain and </span><b>strong</b><span> words</span></p></b>"
        XCTAssertEqual(RichPaste.markdown(from: board(html: html, plain: "Plain and strong words")), "Plain and **strong** words")
        XCTAssertEqual(converted("<b style=\"font-weight:400\"><p>x <i>y</i></p></b>", plain: "x y"), "x *y*")
    }

    func testMarkdownTheTextAlreadyHasIsNotRewritten() {
        for text in ["see [[Other Note]] and *this*", "some ~~gone~~ text"] {
            XCTAssertNil(RichPaste.markdown(from: board(html: "<p>x <b>y</b></p>", plain: text)), text)
        }
    }
}
