import AppKit
import XCTest
@testable import StickyNotesKit

/// The pointer shapes over links and checkboxes, and the formatting commands in the context menu.
@MainActor final class EditorPointerTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var window: NSWindow!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("EditorPointer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = NoteStore(rootURL: root)
    }

    override func tearDown() async throws {
        store?.stopWatching()
        window?.close()
        try? FileManager.default.removeItem(at: root)
    }

    private func editor(_ text: String) -> MarkdownEditorController {
        let editor = MarkdownEditorController(text: text, store: store, clock: ManualClock(), options: .note)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        editor.textView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView = editor.textView
        editor.textView.layoutManager?.ensureLayout(for: editor.textView.textContainer!)
        return editor
    }

    func testALinkGetsAPointingHandAndACheckboxAnArrow() {
        let editor = editor("see [the docs](https://example.com) now\n\n- [ ] todo")
        let regions = editor.textView.cursorRegions()

        XCTAssertTrue(regions.contains { $0.cursor == .pointingHand }, "a link shows a hand")
        XCTAssertTrue(regions.contains { $0.cursor == .arrow }, "a checkbox shows an arrow")
        let hand = regions.first { $0.cursor == .pointingHand }!.rect
        let arrow = regions.first { $0.cursor == .arrow }!.rect
        XCTAssertLessThan(hand.midY, arrow.midY, "the link is on the first line, above the task (the view is flipped)")
    }

    func testOnlyWhatIsOnScreenIsWalkedInALongNote() {
        let lines = (0..<1500).map { "- [ ] task [link \($0)](https://example.com/\($0))" }.joined(separator: "\n")
        let editor = editor(lines)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        scroll.documentView = editor.textView
        window.contentView = scroll
        editor.textView.frame.size.height = 30_000
        editor.textView.layoutManager?.ensureLayout(for: editor.textView.textContainer!)

        let started = DispatchTime.now().uptimeNanoseconds
        let regions = editor.textView.cursorRegions()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6

        XCTAssertFalse(regions.isEmpty)
        XCTAssertLessThan(regions.count, 120, "regions for the visible lines only")
        XCTAssertLessThan(elapsed, 8, "walking 1500 lines took \(elapsed) ms")
        let visible = editor.textView.visibleRect
        XCTAssertTrue(regions.allSatisfy { $0.rect.intersects(visible) })
    }

    func testPlainTextHasNoSpecialPointer() {
        XCTAssertTrue(editor("only words here").textView.cursorRegions().isEmpty)
    }

    func testTheContextMenuLeadsWithFormatCommandsThatRunOnTheSelection() throws {
        let editor = editor("make this bold")
        editor.textView.setSelectedRange(NSRange(location: 10, length: 4))
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(editor.textView.menu(for: event))

        let format = try XCTUnwrap(menu.items.first?.submenu)
        XCTAssertEqual(menu.items.first?.title, "Format")
        let titles = format.items.map(\.title).filter { !$0.isEmpty }
        XCTAssertEqual(titles, ["Bold", "Italic", "Strikethrough", "Code", "Link", "Heading 1", "Heading 2", "Heading 3",
                                "Heading 4", "Heading 5", "Heading 6", "Toggle Task"])

        let bold = try XCTUnwrap(format.items.first { $0.title == "Bold" })
        _ = bold.target?.perform(bold.action, with: bold)
        XCTAssertEqual(editor.textView.string, "make this **bold**")
    }

    func testAskingForTheMenuTwiceAddsTheFormatEntryOnce() throws {
        let editor = editor("text")
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let first = editor.textView.menu(for: event)
        let second = editor.textView.menu(for: event)
        XCTAssertEqual(first?.items.filter { $0.title == "Format" }.count, 1)
        XCTAssertEqual(second?.items.filter { $0.title == "Format" }.count, 1)
    }
}
