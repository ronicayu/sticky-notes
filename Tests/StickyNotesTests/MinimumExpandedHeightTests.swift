import AppKit
import XCTest
@testable import StickyNotesKit

/// An expanded note must never be as short as a collapsed bar, however small it
/// was stored, so an open note and a collapsed one cannot be mistaken.
@MainActor final class MinimumExpandedHeightTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var isolated: IsolatedSettings!
    private var clock: ManualClock!
    private var scheduler: TestScheduler!
    private var layout: DeviceLayoutStore!
    private var notes: [NoteWindowController] = []
    private var dailies: [DailyNoteWindowController] = []
    private var minimum: CGFloat { NoteWindowController.minimumExpandedHeight }
    private var dailyMinimum: CGFloat { DailyNoteWindowController.minimumExpandedHeight }

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinHeight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = ManualClock()
        scheduler = TestScheduler(clock: clock)
        store = NoteStore(rootURL: root.appendingPathComponent("StickyNotes"), clock: clock)
        isolated = IsolatedSettings()
        layout = DeviceLayoutStore(url: root.appendingPathComponent("layout.json"), scheduler: TestScheduler())
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        isolated.settings.obsidianVaultPath = vault.path
        isolated.settings.dailyNotesPattern = "Daily/{YYYY}-{MM}-{DD}.md"
        isolated.settings.dailyTemplatePath = nil
    }

    override func tearDown() async throws {
        scheduler.advance(by: 1)
        store?.stopWatching()
        notes.forEach { $0.window?.close() }
        dailies.forEach { $0.window?.close() }
        notes = []
        dailies = []
        isolated.tearDown()
        try? FileManager.default.removeItem(at: root)
    }

    private func makeNote(storedHeight: Double, collapsed: Bool = false) -> NoteWindowController {
        var note = Note.makeNew(frame: NSRect(x: 100, y: 300, width: 240, height: 200), now: clock.now())
        note.title = "Small"
        store.save(note)
        layout.set(
            NoteLayout(x: 100, y: 300, width: 240, height: storedHeight, collapsed: collapsed, sizedByHand: true),
            for: note.id
        )
        let controller = NoteWindowController(
            note: note, store: store, layout: layout, clock: clock, scheduler: scheduler, onClosed: { _ in }
        )
        notes.append(controller)
        return controller
    }

    private func makeDaily(height: Double, collapsed: Bool = false) -> DailyNoteWindowController {
        var state = DailyNote.loadState(settings: isolated.settings)
        state.height = height
        state.collapsed = collapsed
        state.positionX = 100
        state.positionY = 300
        DailyNote.saveState(state, settings: isolated.settings)
        let controller = DailyNoteWindowController(
            settings: isolated.settings, store: store, clock: clock, scheduler: scheduler
        )
        dailies.append(controller)
        return controller
    }

    /// The window animates its size change; wait until it settles at `height`.
    private func settle(_ window: NSWindow, at height: CGFloat) {
        let deadline = Date().addingTimeInterval(3)
        while abs(window.frame.height - height) > 0.5, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    func testTheMinimumIsClearlyTallerThanTheCollapsedBars() {
        XCTAssertGreaterThan(minimum, NoteWindowController.collapsedHeight + 40)
    }

    func testAnExpandedNoteCannotBeResizedBelowTheMinimum() throws {
        let window = try XCTUnwrap(makeNote(storedHeight: 200).window)
        XCTAssertEqual(window.minSize.height, minimum)
        XCTAssertEqual(window.contentMinSize.height, minimum)
        XCTAssertEqual(window.minSize.width, NoteWindow.minimumWidth)
    }

    func testANoteStoredBelowTheMinimumOpensAtTheMinimum() throws {
        let window = try XCTUnwrap(makeNote(storedHeight: 22).window)
        XCTAssertEqual(window.frame.height, minimum)
    }

    func testANoteStoredBelowTheMinimumExpandsToTheMinimum() throws {
        let controller = makeNote(storedHeight: 22, collapsed: true)
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.frame.height, NoteWindowController.collapsedHeight)
        XCTAssertEqual(window.minSize.height, NoteWindowController.collapsedHeight)

        controller.toggleCollapse()
        settle(window, at: minimum)

        XCTAssertFalse(controller.isCollapsed)
        XCTAssertGreaterThanOrEqual(window.frame.height, minimum)
        XCTAssertLessThan(window.frame.height, minimum + 10 as CGFloat)
        XCTAssertEqual(window.minSize.height, minimum)
    }

    func testANoteStillCollapsesToItsBar() throws {
        let controller = makeNote(storedHeight: 200)
        let window = try XCTUnwrap(controller.window)

        controller.toggleCollapse()
        settle(window, at: NoteWindowController.collapsedHeight)

        XCTAssertEqual(window.frame.height, NoteWindowController.collapsedHeight)
        XCTAssertEqual(window.minSize.height, NoteWindowController.collapsedHeight)

        controller.toggleCollapse()
        settle(window, at: 200)
        XCTAssertEqual(window.frame.height, 200 as CGFloat)
        XCTAssertEqual(window.minSize.height, minimum)
    }

    func testAnExpandedDailyNoteCannotBeResizedBelowTheMinimum() throws {
        let window = try XCTUnwrap(makeDaily(height: 380).window)
        XCTAssertEqual(window.minSize.height, dailyMinimum)
        XCTAssertEqual(window.contentMinSize.height, dailyMinimum)
        XCTAssertEqual(window.minSize.width, NoteWindow.minimumWidth)
    }

    func testADailyNoteStoredBelowTheMinimumOpensAtTheMinimum() throws {
        let window = try XCTUnwrap(makeDaily(height: 26).window)
        XCTAssertEqual(window.frame.height, dailyMinimum)
    }

    func testADailyNoteStoredBelowTheMinimumExpandsToTheMinimum() throws {
        let controller = makeDaily(height: 26, collapsed: true)
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.frame.height, 26 as CGFloat)
        XCTAssertEqual(window.minSize.height, 26 as CGFloat)

        controller.toggleCollapse()
        settle(window, at: dailyMinimum)
        XCTAssertEqual(window.frame.height, dailyMinimum)
        XCTAssertEqual(window.minSize.height, dailyMinimum)
    }

    func testADailyNoteStillCollapsesToItsBar() throws {
        let controller = makeDaily(height: 380)
        let window = try XCTUnwrap(controller.window)

        controller.toggleCollapse()
        settle(window, at: 26)

        // Auto Layout keeps the hidden editor's margins, so the bar is a little
        // taller than 26 here; it only has to stay clearly below an open note.
        XCTAssertLessThan(window.frame.height, dailyMinimum - 30 as CGFloat)
        XCTAssertEqual(window.minSize.height, 26 as CGFloat)
    }

    // MARK: - What the minimum leaves for the text

    private func visibleBodyHeight(of textView: NSTextView, in window: NSWindow) throws -> CGFloat {
        window.contentView?.layoutSubtreeIfNeeded()
        return try XCTUnwrap(textView.enclosingScrollView).frame.height
    }

    func testANoteAtTheMinimumShowsAtLeastThreeLinesOfBody() throws {
        let original = MarkdownStyler.baseFontSize
        defer { MarkdownStyler.baseFontSize = original }
        for size in [original, CGFloat(20)] {
            MarkdownStyler.baseFontSize = size
            let controller = makeNote(storedHeight: 22)
            let window = try XCTUnwrap(controller.window)
            XCTAssertEqual(window.frame.height, minimum, "size \(size)")
            XCTAssertEqual(controller.bufferedNote.title, "Small")

            let shown = try visibleBodyHeight(of: controller.textView, in: window)

            XCTAssertGreaterThanOrEqual(shown, 3 * MarkdownStyler.bodyLineHeight(), "text size \(size)")
        }
    }

    func testTheLayoutHoldsTheMinimumItAsksTheWindowFor() throws {
        let controller = makeNote(storedHeight: 22)
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()

        let required = try XCTUnwrap(window.contentView).fittingSize.height
        XCTAssertLessThanOrEqual(required, minimum, "the constraints need more than minSize allows")
        XCTAssertEqual(window.minSize.height, minimum)
    }

    func testADailyNoteAtTheMinimumShowsAtLeastThreeLinesOfBody() throws {
        let controller = makeDaily(height: 26)
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.frame.height, dailyMinimum)

        let shown = try visibleBodyHeight(of: controller.textView, in: window)

        XCTAssertGreaterThanOrEqual(shown, 3 * MarkdownStyler.bodyLineHeight())
    }

    func testTheMinimumWidthLeavesTheBarAtLeast62PointsToDragBy() throws {
        let controller = makeNote(storedHeight: 200)
        let window = try XCTUnwrap(controller.window)
        var frame = window.frame
        frame.size.width = NoteWindow.minimumWidth
        window.setFrame(frame, display: true)
        XCTAssertEqual(window.minSize.width, NoteWindow.minimumWidth)
        window.contentView?.layoutSubtreeIfNeeded()

        var leftmost = CGFloat.greatestFiniteMagnitude
        func walk(_ view: NSView) {
            if let button = view as? NSButton, button.accessibilityLabel() == "Collapse note" {
                leftmost = button.convert(button.bounds, to: nil).minX
            }
            view.subviews.forEach(walk)
        }
        walk(try XCTUnwrap(window.contentView))
        XCTAssertLessThan(leftmost, CGFloat.greatestFiniteMagnitude, "no collapse button")
        XCTAssertGreaterThanOrEqual(leftmost, CGFloat(62))
    }
}
