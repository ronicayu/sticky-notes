import AppKit
import XCTest
@testable import StickyNotesKit

/// When the markers of a heading, emphasis, link or quote show: for a caret in the element or a
/// selection wholly inside it, and not while the mouse is still selecting.
@MainActor final class MarkerRevealTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        MarkdownStyler.showsSource = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MarkerReveal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func styled(_ text: String, selection: NSRange) -> NSTextStorage {
        let storage = NSTextStorage(string: text)
        MarkdownStyler.apply(to: storage)
        MarkdownStyler.updateMarkerVisibility(in: storage, selection: selection)
        return storage
    }

    private func isHidden(_ storage: NSTextStorage, _ needle: String) -> Bool {
        let at = (storage.string as NSString).range(of: needle).location
        return storage.attribute(.mdHidden, at: at, effectiveRange: nil) != nil
    }

    func testACaretAtEitherEdgeOfTheElementShowsItsMarkers() {
        for caret in [0, 8] {
            let storage = styled("**bold** and more", selection: NSRange(location: caret, length: 0))
            XCTAssertFalse(isHidden(storage, "**bold"), "caret at \(caret)")
        }
    }

    func testASelectionInsideTheElementShowsItsMarkers() {
        let storage = styled("**bold** and more", selection: NSRange(location: 2, length: 4))

        XCTAssertFalse(isHidden(storage, "**bold"))
    }

    func testASelectionThatReachesOutOfTheElementLeavesItsMarkersHidden() {
        let storage = styled("**bold** and *more* words", selection: NSRange(location: 4, length: 12))

        XCTAssertTrue(isHidden(storage, "**bold"), "the selection starts inside and ends outside")
        XCTAssertTrue(isHidden(storage, "*more"))
    }

    func testSelectingEverythingShowsNoMarkers() {
        let text = "# Head\n\n**bold** and [link](https://example.com) words"
        let storage = styled(text, selection: NSRange(location: 0, length: (text as NSString).length))

        XCTAssertTrue(isHidden(storage, "# "))
        XCTAssertTrue(isHidden(storage, "**bold"))
        XCTAssertTrue(isHidden(storage, "](https"))
    }

    func testTheMarkersDoNotMoveWhileTheMouseIsStillSelecting() {
        let store = NoteStore(rootURL: root)
        let editor = MarkdownEditorController(
            text: "# Head\n\nbody words here", store: store, clock: ManualClock(), options: .note)
        let storage = editor.textStorage
        editor.textView.setSelectedRange(NSRange(location: 20, length: 0))
        XCTAssertTrue(isHidden(storage, "# Head"))

        editor.textView.beginMouseSelection()
        editor.textView.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertTrue(isHidden(storage, "# Head"), "the heading jumped sideways under the pointer")
        editor.textView.setSelectedRange(NSRange(location: 3, length: 2))
        XCTAssertTrue(isHidden(storage, "# Head"))

        editor.textView.endMouseSelection()
        XCTAssertFalse(isHidden(storage, "# Head"), "the markers did not settle when the mouse was let go")
    }

    func testMarkersFollowTheCaretAtOnceWhenTheMouseIsNotInvolved() {
        let store = NoteStore(rootURL: root)
        let editor = MarkdownEditorController(
            text: "# Head\n\nbody words here", store: store, clock: ManualClock(), options: .note)
        editor.textView.setSelectedRange(NSRange(location: 20, length: 0))
        XCTAssertTrue(isHidden(editor.textStorage, "# Head"))

        editor.textView.setSelectedRange(NSRange(location: 3, length: 0))

        XCTAssertFalse(isHidden(editor.textStorage, "# Head"))
    }
}
