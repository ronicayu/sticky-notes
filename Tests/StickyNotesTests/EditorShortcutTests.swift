import AppKit
import XCTest
@testable import StickyNotesKit

/// The formatting keys, pressed in a real text view that has focus in a window.
@MainActor final class EditorShortcutTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appendingPathComponent("EditorShortcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = NoteStore(rootURL: root)
        MarkdownStyler.showsSource = false
    }

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        windows = []
        store?.stopWatching()
        try? FileManager.default.removeItem(at: root)
    }

    private func editor(_ text: String, selection: NSRange) -> (MarkdownEditorController, NSWindow) {
        let editor = MarkdownEditorController(text: text, store: store, clock: ManualClock(), options: .note)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scroll.documentView = editor.textView
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        window.makeFirstResponder(editor.textView)
        windows.append(window)
        editor.textView.setSelectedRange(selection)
        return (editor, window)
    }

    private func press(
        _ key: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16 = 0, in window: NSWindow, to view: NSView
    ) throws -> Bool {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode))
        return view.performKeyEquivalent(with: event)
    }

    func testTheKeysWorkWithCapsLockOn() throws {
        let (editor, window) = editor("some words", selection: NSRange(location: 5, length: 5))

        XCTAssertTrue(try press("B", [.command, .capsLock], in: window, to: editor.textView))

        XCTAssertEqual(editor.textView.string, "some **words**")
    }

    func testStrikethroughHeadingsAndTheTaskKeyChangeTheLine() throws {
        let (editor, window) = editor("some words", selection: NSRange(location: 5, length: 5))

        XCTAssertTrue(try press("X", [.command, .shift], in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "some ~~words~~")

        editor.textView.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertTrue(try press("2", [.command, .option], in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "## some ~~words~~")
        XCTAssertTrue(try press("2", [.command, .option], in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "some ~~words~~", "the same level again takes the heading off")

        XCTAssertTrue(try press("\r", .command, keyCode: 36, in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "- [ ] some ~~words~~")
        XCTAssertTrue(try press("\r", .command, keyCode: 36, in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "- [x] some ~~words~~")
    }

    func testTheLinkKeyWrapsTheSelectionAndLeavesTheCaretInTheAddress() throws {
        let (editor, window) = editor("read the docs now", selection: NSRange(location: 9, length: 4))
        let board = NSPasteboard(name: NSPasteboard.Name("sticky-shortcut-\(UUID().uuidString)"))
        addTeardownBlock { board.releaseGlobally() }
        editor.textView.pasteboard = board

        XCTAssertTrue(try press("k", [.command, .option], in: window, to: editor.textView))

        XCTAssertEqual(editor.textView.string, "read the [docs]() now")
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 16, length: 0))
    }

    func testCommandKIsLeftAloneForTheActionPalette() throws {
        let (editor, window) = editor("text", selection: NSRange(location: 0, length: 4))

        XCTAssertFalse(try press("k", .command, in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "text")
    }

    func testOneKeyIsOneUndoStep() throws {
        let (editor, window) = editor("title here", selection: NSRange(location: 3, length: 0))

        XCTAssertTrue(try press("1", [.command, .option], in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "# title here")
        editor.textView.undoManager?.undo()

        XCTAssertEqual(editor.textView.string, "title here")
    }

    func testTheKeysDoNothingWhileAnInputMethodHoldsMarkedText() throws {
        let (editor, window) = editor("", selection: NSRange(location: 0, length: 0))
        editor.textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(editor.textView.hasMarkedText())

        XCTAssertFalse(try press("1", [.command, .option], in: window, to: editor.textView))
        XCTAssertFalse(try press("b", .command, in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "ni")
    }

    func testTheKeysActOnlyWhileTheEditorHasFocus() throws {
        let (editor, window) = editor("text", selection: NSRange(location: 0, length: 4))
        window.makeFirstResponder(nil)

        XCTAssertFalse(try press("b", .command, in: window, to: editor.textView))
        XCTAssertEqual(editor.textView.string, "text")
    }
}
