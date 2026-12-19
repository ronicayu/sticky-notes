import AppKit
import XCTest
@testable import StickyNotesKit

/// Moving the caret must not rewrite the text's attributes unless something that is hidden
/// has to change; each rewrite makes the layout manager look at that text again.
@MainActor final class CaretMoveCostTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CaretMove-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = NoteStore(rootURL: root)
        MarkdownStyler.showsSource = false
    }

    override func tearDown() async throws {
        store?.stopWatching()
        try? FileManager.default.removeItem(at: root)
    }

    private func edits(during body: () -> Void, in storage: NSTextStorage) -> Int {
        final class Counter: @unchecked Sendable { var value = 0 }
        let counter = Counter()
        let token = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
        ) { _ in counter.value += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        body()
        return counter.value
    }

    func testMovingTheCaretWhereNothingChangesWritesNoAttributes() {
        let text = "intro with **bold**\n\n- a\n- b\n- c\n\n- d\n- e\n\nlast with *em*"
        let editor = MarkdownEditorController(text: text, store: store, clock: ManualClock(), options: .note)
        let ns = text as NSString
        editor.textView.setSelectedRange(NSRange(location: ns.range(of: "- b").location + 3, length: 0))

        let count = edits(during: {
            for needle in ["- c", "- d", "- e"] {
                editor.textView.setSelectedRange(NSRange(location: ns.range(of: needle).location + 3, length: 0))
            }
        }, in: editor.textStorage)

        XCTAssertEqual(count, 0)
    }

    func testMovingTheCaretIntoAMarkedSpanStillShowsItsMarkers() {
        let text = "plain\n\nsome **bold** here"
        let editor = MarkdownEditorController(text: text, store: store, clock: ManualClock(), options: .note)
        let storage = editor.textStorage
        let bold = (text as NSString).range(of: "**bold**")
        XCTAssertNotNil(storage.attribute(.mdHidden, at: bold.location, effectiveRange: nil))

        editor.textView.setSelectedRange(NSRange(location: bold.location + 4, length: 0))
        XCTAssertNil(storage.attribute(.mdHidden, at: bold.location, effectiveRange: nil))

        editor.textView.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertNotNil(storage.attribute(.mdHidden, at: bold.location, effectiveRange: nil))
    }
}
