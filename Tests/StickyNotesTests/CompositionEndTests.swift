import AppKit
import XCTest
@testable import StickyNotesKit

/// An input method's draft (unfinished pinyin) reaches the note when the
/// composition ends any way other than a commit, and a cancelled one changes
/// nothing on disk. Driven through a real `NoteWindowController` and `NoteStore`.
@MainActor final class CompositionEndTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var clock: ManualClock!
    private var scheduler: TestScheduler!
    private var layout: DeviceLayoutStore!
    private var layoutURL: URL!
    private var controllers: [NoteWindowController] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Composition-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = ManualClock()
        scheduler = TestScheduler(clock: clock)
        store = NoteStore(rootURL: root, clock: clock)
        layoutURL = root.appendingPathComponent("layout.json")
        layout = DeviceLayoutStore(url: layoutURL, scheduler: TestScheduler())
    }

    override func tearDown() async throws {
        store?.stopWatching()
        controllers.forEach { $0.window?.close() }
        try? FileManager.default.removeItem(at: root)
    }

    private func open(content: String, saved: Bool = true) -> NoteWindowController {
        var note = Note.makeNew(frame: NSRect(x: 100, y: 300, width: 240, height: 200), now: clock.now())
        note.title = saved ? "Note" : ""
        note.content = content
        if saved { store.save(note) }
        let controller = NoteWindowController(
            note: note, store: store, layout: layout, clock: clock, scheduler: scheduler, onClosed: { _ in })
        controllers.append(controller)
        controller.showWindow(nil)
        controller.window?.makeFirstResponder(controller.textView)
        controller.textView.setSelectedRange(NSRange(location: (content as NSString).length, length: 0))
        return controller
    }

    /// One composition step, reported as a text view in a key window reports it.
    private func compose(_ draft: String, in controller: NoteWindowController) {
        let view = controller.textView
        view.setMarkedText(
            draft, selectedRange: NSRange(location: (draft as NSString).length, length: 0),
            replacementRange: view.hasMarkedText() ? view.markedRange() : view.selectedRange())
        controller.editor.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    }

    private func cancelComposition(in controller: NoteWindowController) {
        let view = controller.textView
        view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: view.markedRange())
        view.unmarkText()
        controller.editor.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    }

    private func onDisk(_ controller: NoteWindowController) throws -> Note {
        try XCTUnwrap(store.loadNote(id: controller.noteId), "note is not in the active folder")
    }

    private func noteFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: store.activeURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
    }

    // MARK: - A composition that ends without a commit keeps its draft

    func testLosingFocusKeepsTheDraft() throws {
        let controller = open(content: "买")
        compose("ni", in: controller)
        XCTAssertEqual(controller.bufferedNote.content, "买", "the draft reached the document early")

        controller.window?.makeFirstResponder(nil)

        XCTAssertEqual(controller.bufferedNote.content, "买ni")
        XCTAssertTrue(controller.flushPendingSave())
        XCTAssertEqual(try onDisk(controller).content, "买ni")
    }

    func testCollapsingKeepsTheDraft() throws {
        let controller = open(content: "买")
        compose("hao", in: controller)

        controller.toggleCollapse()

        XCTAssertEqual(controller.bufferedNote.content, "买hao")
    }

    func testFlushingKeepsTheDraft() throws {
        let controller = open(content: "买")
        compose("ni", in: controller)

        XCTAssertTrue(controller.flushPendingSave())

        XCTAssertEqual(try onDisk(controller).content, "买ni", "quitting mid-composition lost the draft")
    }

    func testArchivingKeepsTheDraft() throws {
        let controller = open(content: "买")
        compose("ni", in: controller)

        controller.closeNote()

        let archived = try XCTUnwrap(store.loadNote(id: controller.noteId, archived: true))
        XCTAssertEqual(archived.content, "买ni")
    }

    func testTheViewLosingKeyKeepsTheDraft() throws {
        let controller = open(content: "买")
        compose("ni", in: controller)
        let window = try XCTUnwrap(controller.window)

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))

        XCTAssertEqual(controller.bufferedNote.content, "买ni")
    }

    // MARK: - A cancelled composition is not an edit

    func testACancelledCompositionDoesNotRewriteTheNoteFile() throws {
        let controller = open(content: "买")
        let file = try XCTUnwrap(noteFiles().first)
        let bytes = try Data(contentsOf: file)
        clock.advance(by: 5)

        compose("ni", in: controller)
        cancelComposition(in: controller)
        controller.window?.makeFirstResponder(nil)
        XCTAssertTrue(controller.flushPendingSave())
        scheduler.advance(by: 5)

        XCTAssertEqual(try Data(contentsOf: file), bytes, "a cancelled composition rewrote an unchanged note")
    }

    func testACancelledCompositionInAnEmptyNewNoteCreatesNoFile() throws {
        let controller = open(content: "", saved: false)
        XCTAssertTrue(controller.isAbandonedCapture)

        compose("ni", in: controller)
        cancelComposition(in: controller)
        scheduler.advance(by: 5)

        XCTAssertTrue(controller.isAbandonedCapture, "the note counts as edited")
        XCTAssertEqual(try noteFiles(), [], "an empty note file was created")
    }

    func testTypingBackToTheOriginalAfterAnEditIsStillAnEdit() throws {
        let controller = open(content: "买")
        controller.textView.string = "买a"
        controller.editor.textDidChange(Notification(name: NSText.didChangeNotification, object: controller.textView))
        controller.textView.string = "买"
        controller.editor.textDidChange(Notification(name: NSText.didChangeNotification, object: controller.textView))

        XCTAssertEqual(controller.bufferedNote.content, "买")
    }

    func testARestyleAskedForDuringACompositionWaitsForItsEnd() throws {
        defer { MarkdownStyler.showsSource = false }
        let controller = open(content: "- a\n\t- b")
        let view = controller.textView
        compose("ni", in: controller)
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertNotNil(view.textStorage?.attribute(.mdIndent, at: 4, effectiveRange: nil))
        let restyles = controller.editor.restyler.fullCount

        MarkdownStyler.showsSource = true
        controller.editor.restyle()
        XCTAssertEqual(controller.editor.restyler.fullCount, restyles, "restyled while the draft was marked")
        XCTAssertNotNil(view.textStorage?.attribute(.mdIndent, at: 4, effectiveRange: nil))

        cancelComposition(in: controller)
        XCTAssertGreaterThan(controller.editor.restyler.fullCount, restyles, "the restyle never came")
        XCTAssertNil(view.textStorage?.attribute(.mdIndent, at: 4, effectiveRange: nil))
    }
}
