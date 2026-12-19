import AppKit
import XCTest
@testable import StickyNotesKit

/// The two things that move: a new note fades in, an archived note fades out.
/// Both are instant when the person asked for less motion.
@MainActor final class NoteMotionTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var isolated: IsolatedSettings!
    private var clock: ManualClock!
    private var scheduler: TestScheduler!
    private var desk: DeskController!

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Motion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = ManualClock()
        scheduler = TestScheduler(clock: clock)
        store = NoteStore(rootURL: root, clock: clock)
        isolated = IsolatedSettings()
        desk = DeskController(
            store: store, settings: isolated.settings, clock: clock, undo: UndoCenter(clock: clock),
            recovery: RecoveryFiles(settings: isolated.settings, store: store, clock: clock),
            scheduler: scheduler,
            layout: DeviceLayoutStore(url: root.appendingPathComponent("layout.json"), scheduler: TestScheduler())
        )
    }

    override func tearDown() async throws {
        scheduler.advance(by: 1)
        store?.stopWatching()
        desk.windowControllers.values.forEach { $0.window?.close() }
        isolated.tearDown()
        try? FileManager.default.removeItem(at: root)
    }

    private func fullMotion() { desk.motionDuration = { $0 } }
    private func noMotion() { desk.motionDuration = { _ in 0 } }

    private func seedAndOpen(_ title: String = "Seeded") throws -> NoteWindowController {
        var note = Note.makeNew(frame: NSRect(x: 40, y: 40, width: 240, height: 200), now: clock.now())
        note.title = title
        note.content = "body"
        store.save(note)
        desk.presentWindow(for: note)
        return try XCTUnwrap(desk.windowControllers[note.id])
    }

    private func appearAnimation(of controller: NoteWindowController) -> CAAnimationGroup? {
        controller.window?.contentView?.layer?
            .animation(forKey: NoteWindowController.appearAnimationKey) as? CAAnimationGroup
    }

    // MARK: - A new note

    func testANewNoteFadesInFor120MillisecondsAndGrowsFrom98Percent() throws {
        fullMotion()
        let id = desk.makeNote()
        let group = try XCTUnwrap(appearAnimation(of: try XCTUnwrap(desk.windowControllers[id])))

        XCTAssertEqual(group.duration, 0.12, accuracy: 0.0001)
        let fade = try XCTUnwrap(group.animations?.first { ($0 as? CABasicAnimation)?.keyPath == "opacity" } as? CABasicAnimation)
        XCTAssertEqual(fade.fromValue as? Double, 0)
        XCTAssertEqual(fade.toValue as? Double, 1)
        let grow = try XCTUnwrap(group.animations?.first { ($0 as? CABasicAnimation)?.keyPath == "transform" } as? CABasicAnimation)
        let from = try XCTUnwrap(grow.fromValue as? NSValue).caTransform3DValue
        XCTAssertEqual(from.m11, 0.98, accuracy: 0.0001)
        XCTAssertEqual(from.m22, 0.98, accuracy: 0.0001)
        XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(grow.toValue as? NSValue).caTransform3DValue))
    }

    func testANewNoteDoesNotMoveUnderReduceMotion() throws {
        noMotion()
        let id = desk.makeNote()
        XCTAssertNil(appearAnimation(of: try XCTUnwrap(desk.windowControllers[id])))
    }

    /// Nothing else moves: a note restored at launch, or opened from the panel, just appears.
    func testARestoredNoteDoesNotAnimateIn() throws {
        fullMotion()
        let controller = try seedAndOpen()
        XCTAssertNil(appearAnimation(of: controller))
    }

    // MARK: - An archived note

    func testAnArchivedNoteIsGoneFromTheDeskAtOnceButItsWindowFadesFor120Milliseconds() throws {
        fullMotion()
        let controller = try seedAndOpen()
        let id = controller.noteId
        let window = try XCTUnwrap(controller.window)
        var iconAsked = 0
        desk.menuBarIconFrame = { iconAsked += 1; return NSRect(x: 900, y: 880, width: 24, height: 22) }
        XCTAssertTrue(window.isVisible)

        controller.closeNote()

        XCTAssertTrue(store.loadArchived().contains { $0.id == id }, "the note was not archived")
        XCTAssertNil(desk.windowControllers[id])
        XCTAssertTrue(controller.isFadingOut)
        XCTAssertTrue(window.isVisible, "the window closed with no fade")
        XCTAssertTrue(window.ignoresMouseEvents, "a fading note still took clicks")
        XCTAssertEqual(iconAsked, 1)

        let placeAfterClose = try XCTUnwrap(desk.layout.layout(for: id))
        window.setFrameOrigin(NSPoint(x: window.frame.origin.x + 30, y: window.frame.origin.y - 30))
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        XCTAssertEqual(desk.layout.layout(for: id), placeAfterClose, "the fade was taken for the person moving the note")

        scheduler.advance(by: 0.119)
        XCTAssertTrue(window.isVisible, "the fade ended early")
        scheduler.advance(by: 0.002)
        XCTAssertFalse(window.isVisible)
    }

    func testAnArchivedNoteClosesAtOnceUnderReduceMotion() throws {
        noMotion()
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)

        controller.closeNote()

        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(controller.isFadingOut)
        XCTAssertEqual(scheduler.pendingCount, 0, "something was left to wait for")
    }

    func testNothingFadesForAWindowThatIsNotOnScreen() throws {
        fullMotion()
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        window.orderOut(nil)
        let before = scheduler.pendingCount

        controller.closeNote()

        XCTAssertEqual(scheduler.pendingCount, before)
        XCTAssertFalse(controller.isFadingOut)
    }

    func testTypingDuringTheFadeDoesNotReachTheArchivedNote() throws {
        fullMotion()
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        window.makeFirstResponder(controller.textView)
        XCTAssertTrue(window.firstResponder === controller.textView)

        controller.closeNote()

        XCTAssertTrue(controller.isFadingOut)
        XCTAssertFalse(window.firstResponder === controller.textView, "keystrokes would still go into the note")
    }

    /// An untouched note that is closed was never kept, so there is nothing to say goodbye to.
    func testClosingAnUntouchedNoteWithTheArchiveCommandDoesNotFade() throws {
        fullMotion()
        let id = desk.makeNote()
        let controller = try XCTUnwrap(desk.windowControllers[id])
        let window = try XCTUnwrap(controller.window)
        let before = scheduler.pendingCount

        controller.closeNote()

        XCTAssertTrue(store.loadArchived().isEmpty, "the test needs a note that is discarded")
        XCTAssertFalse(controller.isFadingOut)
        XCTAssertEqual(scheduler.pendingCount, before)
        XCTAssertFalse(window.isVisible)
    }

    /// A note that was never used leaves no trace, and that includes no goodbye.
    func testDiscardingAnAbandonedCaptureDoesNotFade() throws {
        fullMotion()
        let id = desk.makeNote()
        let controller = try XCTUnwrap(desk.windowControllers[id])
        let before = scheduler.pendingCount

        controller.discardAbandonedCapture()

        XCTAssertEqual(scheduler.pendingCount, before)
        XCTAssertFalse(controller.isFadingOut)
        XCTAssertFalse(try XCTUnwrap(controller.window).isVisible)
    }

    func testAnUndoDuringTheFadeBringsTheNoteBackOnItsOwn() throws {
        fullMotion()
        let controller = try seedAndOpen()
        let id = controller.noteId
        let old = try XCTUnwrap(controller.window)
        controller.closeNote()
        let archived = try XCTUnwrap(store.loadArchived().first { $0.id == id })

        store.restore(archived)
        desk.focusNote(id: id)
        scheduler.advance(by: 0.2)

        XCTAssertFalse(old.isVisible)
        let back = try XCTUnwrap(desk.windowControllers[id])
        XCTAssertTrue(back.window?.isVisible == true)
        XCTAssertNotNil(store.loadNote(id: id))
    }

    // MARK: - Collapse, expand, show, hide and arrange

    /// Every length the desk is asked to animate, in the order asked.
    private final class Asked: @unchecked Sendable { var lengths: [TimeInterval] = [] }

    /// Records the nominal lengths and plays them in 30 ms, so a real animation
    /// runs and ends within the test.
    private func recordMotion() -> Asked {
        let asked = Asked()
        desk.motionDuration = { asked.lengths.append($0); return $0 > 0 ? 0.03 : 0 }
        return asked
    }

    private func settle(_ controller: NoteWindowController) {
        let deadline = Date().addingTimeInterval(2)
        while controller.isMoving, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertFalse(controller.isMoving, "the animation never ended")
    }

    func testCollapseAndExpandEaseOverEighteenHundredthsAndTheLayoutIsRecordedAtOnce() throws {
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        let asked = recordMotion()

        controller.toggleCollapse()
        XCTAssertTrue(asked.lengths.contains(0.18))
        XCTAssertTrue(controller.isMoving)
        XCTAssertEqual(desk.layout.layout(for: controller.noteId)?.collapsed, true)
        settle(controller)
        XCTAssertEqual(window.frame.height, NoteWindowController.collapsedHeight)

        controller.toggleCollapse()
        let recorded = try XCTUnwrap(desk.layout.layout(for: controller.noteId))
        XCTAssertFalse(recorded.collapsed)
        settle(controller)
        XCTAssertEqual(window.frame.height, CGFloat(recorded.height))
        XCTAssertEqual(window.frame.minY, CGFloat(recorded.y), accuracy: 1)
    }

    func testAnExpandedNoteWhoseTextDoesNotFitMovesOnceToItsFittedHeight() throws {
        let controller = try seedAndOpen("Long")
        let window = try XCTUnwrap(controller.window)
        controller.replaceBody(range: NSRange(location: 0, length: 4), with: (1...30).map { "line \($0)" }.joined(separator: "\n"))
        scheduler.advance(by: 0)
        _ = recordMotion()
        controller.toggleCollapse()
        settle(controller)

        controller.toggleCollapse()
        let fitted = ceil(controller.heightFittingText)
        let recorded = try XCTUnwrap(desk.layout.layout(for: controller.noteId))
        XCTAssertEqual(CGFloat(recorded.height), fitted, "the layout holds another height than the window moves to")
        scheduler.advance(by: 0)
        settle(controller)

        XCTAssertEqual(window.frame.height, fitted)
        XCTAssertEqual(window.frame.minY, CGFloat(recorded.y), accuracy: 1)
        XCTAssertEqual(CGFloat(try XCTUnwrap(desk.layout.layout(for: controller.noteId)).height), fitted)
    }

    func testAToggleDuringTheAnimationKeepsTheHeightThePersonChose() throws {
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        desk.layout.update(controller.noteId) { $0.height = 400; $0.sizedByHand = true }
        let top = window.frame.maxY
        var frame = window.frame
        frame.size.height = 400
        frame.origin.y = top - 400
        window.setFrame(frame, display: false)
        controller.isPersonDraggingOrResizing = { true }
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        controller.isPersonDraggingOrResizing = nil
        _ = recordMotion()

        controller.toggleCollapse()
        controller.toggleCollapse()
        controller.toggleCollapse()
        controller.toggleCollapse()
        settle(controller)

        XCTAssertEqual(CGFloat(try XCTUnwrap(desk.layout.layout(for: controller.noteId)).height), 400)
        XCTAssertEqual(window.frame.height, 400 as CGFloat)
        XCTAssertEqual(window.frame.maxY, top)
    }

    func testTheFramesOfAnAnimationAreNeverTakenForAResizeByHand() throws {
        _ = recordMotion()
        let controller = try seedAndOpen()
        controller.isPersonDraggingOrResizing = { true }
        controller.toggleCollapse()
        settle(controller)
        controller.toggleCollapse()
        settle(controller)
        XCTAssertTrue(controller.followsText)
        XCTAssertEqual(desk.layout.layout(for: controller.noteId)?.sizedByHand, false)
    }

    func testCollapseIsInstantUnderReduceMotion() throws {
        noMotion()
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)

        controller.toggleCollapse()

        XCTAssertEqual(window.frame.height, NoteWindowController.collapsedHeight)
        XCTAssertFalse(controller.isMoving)
        XCTAssertEqual(scheduler.pendingCount, 0, "something was left to wait for")
    }

    func testTheFramesOnTheWayOfACollapseAreNotRecordedAsTheNotesPlace() throws {
        _ = recordMotion()
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        controller.toggleCollapse()
        let recorded = try XCTUnwrap(desk.layout.layout(for: controller.noteId))

        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))

        XCTAssertEqual(desk.layout.layout(for: controller.noteId), recorded)
        settle(controller)
    }

    func testHidingFadesForOneHundredTwentyMillisecondsBeforeTheWindowGoesAway() throws {
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        let asked = recordMotion()
        XCTAssertTrue(window.isVisible)

        desk.toggleHideAll()

        XCTAssertTrue(asked.lengths.contains(0.12))
        XCTAssertTrue(window.isVisible, "the note vanished with no fade")
        scheduler.advance(by: 0.029)
        XCTAssertTrue(window.isVisible, "the fade ended early")
        scheduler.advance(by: 0.002)
        XCTAssertFalse(window.isVisible)
        XCTAssertNotNil(controller.window)
    }

    func testShowingAgainDuringTheFadeKeepsTheNoteOnScreenAtItsRestingOpacity() throws {
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        _ = recordMotion()

        desk.toggleHideAll()
        desk.toggleHideAll()
        scheduler.advance(by: 0.5)

        XCTAssertTrue(window.isVisible)
        let deadline = Date().addingTimeInterval(2)
        while window.alphaValue < 0.69, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertGreaterThanOrEqual(window.alphaValue, 0.69 as CGFloat)
    }

    func testAWindowBroughtBackByAnotherPathDuringTheFadeIsNotOrderedOut() throws {
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        _ = recordMotion()

        desk.toggleHideAll()
        window.makeKeyAndOrderFront(nil)
        scheduler.advance(by: 0.5)

        XCTAssertTrue(window.isVisible, "the pending fade ordered the window out after it was brought back")
    }

    func testAHiddenNoteComesBackAndTheFadeCompletesToItsRestingOpacity() throws {
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)
        _ = recordMotion()
        desk.toggleHideAll()
        scheduler.advance(by: 0.2)
        XCTAssertFalse(window.isVisible)

        desk.toggleHideAll()
        XCTAssertTrue(window.isVisible)
        let deadline = Date().addingTimeInterval(2)
        while window.alphaValue < 0.69, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertGreaterThanOrEqual(window.alphaValue, 0.69 as CGFloat)
    }

    func testHidingIsInstantUnderReduceMotion() throws {
        noMotion()
        let controller = try seedAndOpen()
        let window = try XCTUnwrap(controller.window)

        desk.toggleHideAll()

        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(scheduler.pendingCount, 0)
        desk.toggleHideAll()
        XCTAssertTrue(window.isVisible)
        XCTAssertGreaterThanOrEqual(window.alphaValue, 0.69 as CGFloat)
    }

    func testArrangeEasesOverEighteenHundredthsAndRecordsTheEndFramesAtOnce() throws {
        let first = try seedAndOpen("A")
        let second = try seedAndOpen("B")
        let asked = recordMotion()

        desk.arrangeGrid()

        XCTAssertEqual(asked.lengths.filter { $0 == 0.18 }.count, 2)
        for controller in [first, second] {
            let target = try XCTUnwrap(desk.layout.layout(for: controller.noteId))
            controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: controller.window))
            XCTAssertEqual(desk.layout.layout(for: controller.noteId), target, "a frame on the way was recorded")
            settle(controller)
            XCTAssertEqual(CGFloat(target.x), controller.window?.frame.minX)
            XCTAssertEqual(CGFloat(target.y), controller.window?.frame.minY)
        }
    }

    func testArrangeIsInstantUnderReduceMotion() throws {
        noMotion()
        let first = try seedAndOpen("A")
        let second = try seedAndOpen("B")

        desk.arrangeGrid()

        for controller in [first, second] {
            let target = try XCTUnwrap(desk.layout.layout(for: controller.noteId))
            let frame = try XCTUnwrap(controller.window?.frame)
            XCTAssertEqual(CGFloat(target.x), frame.minX)
            XCTAssertEqual(CGFloat(target.y), frame.minY)
        }
        XCTAssertEqual(scheduler.pendingCount, 0)
    }
}
