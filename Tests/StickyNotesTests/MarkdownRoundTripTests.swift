import AppKit
import XCTest
@testable import StickyNotesKit

/// Obsidian edits the same files, so a note that is only opened must stay byte for byte as it
/// was, and one edit may change only the bytes it touches. Driven through the real daily-note
/// window, whose file is the raw Markdown file with nothing added by this app.
@MainActor final class MarkdownRoundTripTests: XCTestCase {
    private var vault: URL!
    private var isolated: IsolatedSettings!
    private var store: NoteStore!
    private var clock: ManualClock!
    private var scheduler: TestScheduler!
    private var controllers: [DailyNoteWindowController] = []

    override func setUp() async throws {
        isolated = IsolatedSettings()
        clock = ManualClock()
        scheduler = TestScheduler(clock: clock)
        vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("RoundTrip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        store = NoteStore(rootURL: vault.appendingPathComponent("StickyNotes"))
        isolated.settings.obsidianVaultPath = vault.path
        isolated.settings.dailyNotesPattern = "Daily/{YYYY}-{MM}-{DD}.md"
        isolated.settings.dailyTemplatePath = nil
        MarkdownStyler.showsSource = false
    }

    override func tearDown() async throws {
        store?.stopWatching()
        controllers.forEach { $0.window?.close() }
        controllers = []
        isolated.tearDown()
        try? FileManager.default.removeItem(at: vault)
    }

    private var fileURL: URL {
        get throws { try XCTUnwrap(DailyNote.resolvedURL(for: clock.now(), settings: isolated.settings)) }
    }

    private func open(_ text: String) throws -> DailyNoteWindowController {
        let file = try fileURL
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        let controller = DailyNoteWindowController(
            settings: isolated.settings, store: store, clock: clock, scheduler: scheduler)
        controllers.append(controller)
        return controller
    }

    private func bytesOnDisk() throws -> String {
        String(decoding: try Data(contentsOf: fileURL), as: UTF8.self)
    }

    /// Put the caret at the end of the first occurrence of `marker`, press `command`, and
    /// return the file as it is after the save.
    private func press(
        _ command: Selector, after marker: String, in text: String, line: UInt = #line
    ) throws -> (handled: Bool, file: String) {
        let controller = try open(text)
        let found = (controller.textView.string as NSString).range(of: marker)
        XCTAssertNotEqual(found.location, NSNotFound, marker, line: line)
        controller.textView.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0))
        let handled = controller.editor.textView(controller.textView, doCommandBy: command)
        scheduler.advance(by: 1)
        _ = controller.flushPendingSave()
        return (handled, try bytesOnDisk())
    }

    private static let notes: [(name: String, text: String)] = [
        ("frontmatter", "---\ntitle: Plan\ntags: [a, b]\naliases:\n  - one\n---\n\n- one\n- two\n"),
        ("callout", "> [!note] Title\n> - item\n> body\n\n- a\n- b\n"),
        ("table", "| a | b |\n|---|---|\n| 1 | 2 |\n\n- x\n- y\n"),
        ("embeds", "![[img.png]]\n[[Note|alias]]\n\n- see [[X]]\n- ![[Y]]\n"),
        ("two spaces", "- a\n  - b\n  - c\n- d\n"),
        ("four spaces", "- a\n    - b\n    - c\n- d\n"),
        ("tabs", "- a\n\t- b\n\t- c\n- d\n"),
        ("ordered from three", "3. a\n4. b\n5. c\n\nafter\n"),
        ("crlf", "- a\r\n- b\r\n\r\ntext\r\n"),
        ("fence", "```\n- not a list\n1. nor this\n```\n\n- a\n- b\n"),
        ("trailing whitespace", "- a  \n- b \n\ntext   \n\n"),
        ("no final newline", "- a\n- b"),
    ]

    func testOpeningRenderingAndClosingWritesNothing() throws {
        for (name, text) in Self.notes {
            let controller = try open(text)
            let modified = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date
            XCTAssertEqual(controller.textView.string, text, name)
            controller.textView.setSelectedRange(NSRange(location: 2, length: 0))
            scheduler.advance(by: 5)
            XCTAssertTrue(controller.flushPendingSave(), name)
            XCTAssertEqual(try bytesOnDisk(), text, name)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date, modified,
                           "\(name): the file was written again")
            controller.window?.close()
        }
    }

    func testIndentingOneItemChangesOnlyThatLine() throws {
        let tab = #selector(NSResponder.insertTab(_:))
        let cases: [(name: String, marker: String, expected: String)] = [
            ("frontmatter", "- two", "---\ntitle: Plan\ntags: [a, b]\naliases:\n  - one\n---\n\n- one\n\t- two\n"),
            ("callout", "- b", "> [!note] Title\n> - item\n> body\n\n- a\n\t- b\n"),
            ("table", "- y", "| a | b |\n|---|---|\n| 1 | 2 |\n\n- x\n\t- y\n"),
            ("embeds", "- ![[Y]]", "![[img.png]]\n[[Note|alias]]\n\n- see [[X]]\n\t- ![[Y]]\n"),
            ("two spaces", "- c", "- a\n  - b\n    - c\n- d\n"),
            ("four spaces", "- c", "- a\n    - b\n        - c\n- d\n"),
            ("tabs", "- c", "- a\n\t- b\n\t\t- c\n- d\n"),
            ("crlf", "- b", "- a\r\n\t- b\r\n\r\ntext\r\n"),
            ("fence", "- b", "```\n- not a list\n1. nor this\n```\n\n- a\n\t- b\n"),
            ("trailing whitespace", "- b", "- a  \n\t- b \n\ntext   \n\n"),
            ("no final newline", "- b", "- a\n\t- b"),
        ]
        for item in cases {
            let text = try XCTUnwrap(Self.notes.first { $0.name == item.name }).text
            let result = try press(tab, after: item.marker, in: text)
            XCTAssertTrue(result.handled, item.name)
            XCTAssertEqual(result.file, item.expected, item.name)
            controllers.forEach { $0.window?.close() }
            controllers = []
        }
    }

    func testIndentingInTheMiddleOfAnOrderedListRenumbersOnlyThatList() throws {
        let text = "3. a\n4. b\n5. c\n\nafter\n\n1. x\n2. y\n"
        let result = try press(#selector(NSResponder.insertTab(_:)), after: "4. b", in: text)
        XCTAssertTrue(result.handled)
        XCTAssertEqual(result.file, "3. a\n\t1. b\n4. c\n\nafter\n\n1. x\n2. y\n")
    }

    func testListLikeLinesInsideAFenceAreLeftToTheTextView() throws {
        let text = "```\n- not a list\n```\n"
        let result = try press(#selector(NSResponder.insertTab(_:)), after: "- not a list", in: text)
        XCTAssertFalse(result.handled)
        XCTAssertEqual(result.file, text)
    }

    func testReturnOnAListLineAddsOnlyTheNewMarker() throws {
        for (name, text) in Self.notes where name != "frontmatter" {
            guard let marker = ["- b", "- y", "- ![[Y]]", "- c", "4. b"].first(where: { text.contains($0) }) else { continue }
            let result = try press(#selector(NSResponder.insertNewline(_:)), after: marker, in: text)
            let at = (text as NSString).range(of: marker)
            let end = NSMaxRange(at)
            let ending = text.contains("\r\n") ? "\r\n" : "\n"
            XCTAssertTrue(result.file.hasPrefix((text as NSString).substring(to: end) + ending), name)
            XCTAssertTrue(result.file.hasSuffix((text as NSString).substring(from: end)) || marker == "4. b", name)
            controllers.forEach { $0.window?.close() }
            controllers = []
        }
    }

    func testShiftTabAndBackspaceChangeOnlyTheirOwnLine() throws {
        var result = try press(#selector(NSResponder.insertBacktab(_:)), after: "- c", in: "- a\n\t- b\n\t- c\n\nend\n")
        XCTAssertEqual(result.file, "- a\n\t- b\n- c\n\nend\n")
        controllers.forEach { $0.window?.close() }
        controllers = []

        result = try press(#selector(NSResponder.deleteBackward(_:)), after: "- ", in: "- \n\nend  \n")
        XCTAssertEqual(result.file, "\n\nend  \n")
    }

    func testOneKeyIsOneUndoStepThatTouchesOnlyTheChangedText() throws {
        let controller = try open("- a\n- b\n- c\n")
        let view = controller.textView
        view.setSelectedRange(NSRange(location: 7, length: 0))
        let undo = try XCTUnwrap(view.undoManager)
        XCTAssertFalse(undo.canUndo, "nothing was typed yet")
        var edited: [NSRange] = []
        let token = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: view.textStorage, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                if let storage = view.textStorage, storage.editedMask.contains(.editedCharacters) {
                    edited.append(storage.editedRange)
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertTrue(controller.editor.textView(view, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertEqual(view.string, "- a\n\t- b\n- c\n")
        XCTAssertEqual(edited.map(\.length), [1], "only the tab was typed")
        undo.undo()
        XCTAssertEqual(view.string, "- a\n- b\n- c\n")
        XCTAssertFalse(undo.canUndo, "one key left more than one step")
    }

    func testUndoAndRedoPutTheCaretWhereTheKeyStartedAndEnded() throws {
        let cases: [(name: String, text: String, caret: Int, command: Selector)] = [
            ("tab in an ordered list", "1. a\n2. b\n3. c", 9, #selector(NSResponder.insertTab(_:))),
            ("return", "- a", 3, #selector(NSResponder.insertNewline(_:))),
            ("shift-tab", "- a\n\t- b\n\t- c", 12, #selector(NSResponder.insertBacktab(_:))),
            ("backspace", "1. a\n2. b\n3. c", 8, #selector(NSResponder.deleteBackward(_:))),
        ]
        for item in cases {
            let controller = try open(item.text)
            let view = controller.textView
            let undo = try XCTUnwrap(view.undoManager)
            view.setSelectedRange(NSRange(location: item.caret, length: 0))

            XCTAssertTrue(controller.editor.textView(view, doCommandBy: item.command), item.name)
            let changed = view.string
            let after = view.selectedRange()
            undo.undo()
            XCTAssertEqual(view.string, item.text, item.name)
            XCTAssertEqual(view.selectedRange(), NSRange(location: item.caret, length: 0), "\(item.name): after undo")
            undo.redo()
            XCTAssertEqual(view.string, changed, item.name)
            XCTAssertEqual(view.selectedRange(), after, "\(item.name): after redo")
            undo.undo()
            XCTAssertEqual(view.selectedRange(), NSRange(location: item.caret, length: 0), "\(item.name): after a second undo")
            controller.window?.close()
        }
    }

    func testNoListKeyActsWhileAnInputMethodHasUnfinishedText() throws {
        let controller = try open("- a\n- b")
        let view = controller.textView
        view.setSelectedRange(NSRange(location: 7, length: 0))
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: view.selectedRange())
        XCTAssertTrue(view.hasMarkedText())
        let before = view.string

        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
                        #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.deleteBackward(_:))] {
            XCTAssertFalse(controller.editor.textView(view, doCommandBy: command), NSStringFromSelector(command))
            XCTAssertEqual(view.string, before, NSStringFromSelector(command))
        }
    }
}
