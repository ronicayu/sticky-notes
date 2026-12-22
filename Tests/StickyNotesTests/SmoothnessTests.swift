import AppKit
import XCTest
@testable import StickyNotesKit

/// Where the marks beside the text sit, and what an unfocused note shows.
@MainActor final class SmoothnessTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var controllers: [NoteWindowController] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Smoothness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = NoteStore(rootURL: root)
    }

    override func tearDown() async throws {
        store?.stopWatching()
        controllers.forEach { $0.window?.close() }
        try? FileManager.default.removeItem(at: root)
    }

    private func open(_ text: String, labels: [String] = []) -> NoteWindowController {
        var note = Note.makeNew(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        note.title = "Title"
        note.content = text
        note.labels = labels
        store.save(note)
        let controller = NoteWindowController(
            note: note, store: store,
            layout: DeviceLayoutStore(url: root.appendingPathComponent("\(note.id).json"), scheduler: TestScheduler()),
            onClosed: { _ in })
        controllers.append(controller)
        return controller
    }

    private func isHidden(_ location: Int, in controller: NoteWindowController) -> Bool {
        controller.editor.textStorage.attribute(.mdHidden, at: location, effectiveRange: nil) != nil
    }

    // MARK: - Markers and focus

    func testMarkersShowAtTheCaretOnlyWhileTheNoteHasFocus() throws {
        let controller = open("## Plan\ntext")
        controller.textView.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertTrue(isHidden(0, in: controller), "a note that never had focus shows its markers")

        controller.editor.setShowsMarkersAtCaret(true, mouseIsDown: false)
        XCTAssertFalse(isHidden(0, in: controller))

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.window))
        XCTAssertTrue(isHidden(0, in: controller), "the markers stayed after the focus left")
        XCTAssertEqual(controller.textView.selectedRange().location, 4, "the caret moved")
        XCTAssertEqual(controller.textView.string, "## Plan\ntext")
    }

    func testMarkersWaitForTheClickThatGivesFocus() {
        let controller = open("## Plan\ntext")
        controller.editor.setShowsMarkersAtCaret(true, mouseIsDown: true)
        XCTAssertTrue(isHidden(0, in: controller), "the text moved under the pointer")
        controller.textView.setSelectedRange(NSRange(location: 5, length: 0))
        XCTAssertFalse(isHidden(0, in: controller))
    }

    // MARK: - Footer and edges

    /// Where the view's content starts, in the window: a text field's frame begins 2 pt before it.
    private func left(_ view: NSView) -> CGFloat {
        view.superview!.convert(view.alignmentRect(forFrame: view.frame), to: nil).minX
    }

    func testLabelsStartWhereTheTextStartsAndStayPutWhenTheDateShows() throws {
        let controller = open("text", labels: ["work"])
        let content = try XCTUnwrap(controller.window?.contentView as? HoverTrackingView)
        content.layoutSubtreeIfNeeded()

        let before = left(controller.labelStack)
        XCTAssertEqual(before, left(controller.titleField), accuracy: 0.5)
        let text = left(controller.textView.enclosingScrollView!) + (controller.textView.textContainer?.lineFragmentPadding ?? 0)
        XCTAssertEqual(left(controller.titleField), text, accuracy: 0.5)

        content.onHoverChange?(true)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(left(controller.labelStack), before, accuracy: 0.5)
        XCTAssertGreaterThan(left(controller.dateLabel), before)
    }

    func testTheDateStartsAtTheTextWhenThereAreNoLabels() {
        let controller = open("text")
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(left(controller.dateLabel), left(controller.titleField), accuracy: 0.5)
    }

    // MARK: - Update windows

    func testAnUpdateWindowIsRaisedAboveTheNotesWhenItAppears() {
        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                                  styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        let update = makeWindow(), other = makeWindow()
        let raiser = UpdateWindowRaiser(isUpdateWindow: { $0 === update })
        for window in [update, other] {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        XCTAssertGreaterThan(update.level.rawValue, NSWindow.Level.floating.rawValue)
        XCTAssertEqual(other.level, .normal)
        withExtendedLifetime(raiser) {}
    }
}
