import AppKit
import XCTest
@testable import StickyNotesKit

private final class Counter: @unchecked Sendable { var count = 0 }

/// A note grows and shrinks with its text until the person resizes it by hand,
/// and its footer shows only while the pointer is over it or it is key. Both go
/// through the real window controller and the real device layout.
@MainActor final class AutoHeightAndFooterTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var clock: ManualClock!
    private var scheduler: TestScheduler!
    private var layout: DeviceLayoutStore!
    private var controllers: [NoteWindowController] = []
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private var minimum: CGFloat { NoteWindowController.minimumExpandedHeight }

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutoHeight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = ManualClock()
        scheduler = TestScheduler(clock: clock)
        store = NoteStore(rootURL: root.appendingPathComponent("StickyNotes"), clock: clock)
        layout = DeviceLayoutStore(url: root.appendingPathComponent("layout.json"), scheduler: TestScheduler())
    }

    override func tearDown() async throws {
        scheduler.advance(by: 1)
        store?.stopWatching()
        controllers.forEach { $0.window?.close() }
        controllers = []
        try? FileManager.default.removeItem(at: root)
    }

    private func lines(_ count: Int) -> String {
        (1...count).map { "line \($0)" }.joined(separator: "\n")
    }

    private func makeNote(text: String = "short", top: CGFloat = 800, height: CGFloat = 200, x: Double = 100) -> NoteWindowController {
        var note = Note.makeNew(frame: .zero, now: clock.now())
        note.title = "Fit"
        note.content = text
        store.save(note)
        layout.set(NoteLayout(x: x, y: Double(top - height), width: 280, height: Double(height)), for: note.id)
        let controller = NoteWindowController(
            note: note, store: store, layout: layout, clock: clock, scheduler: scheduler, screens: { [screen] in [screen] }, onClosed: { _ in }
        )
        controller.motionDuration = { _ in 0 }
        controllers.append(controller)
        return controller
    }

    /// Type `text` at the end of the body, as the person would.
    private func type(_ text: String, into controller: NoteWindowController) {
        let end = (controller.textView.string as NSString).length
        controller.replaceBody(range: NSRange(location: end, length: 0), with: text)
    }

    private func replaceAll(_ controller: NoteWindowController, with text: String) {
        controller.replaceBody(range: NSRange(location: 0, length: (controller.textView.string as NSString).length), with: text)
    }

    // MARK: - Height

    func testANoteGrowsWithItsTextAndKeepsItsTopEdge() throws {
        let controller = makeNote(top: 800)
        let window = try XCTUnwrap(controller.window)
        let top = window.frame.maxY

        type("\n" + lines(12), into: controller)
        scheduler.advance(by: 0)

        XCTAssertGreaterThan(window.frame.height, 200 as CGFloat)
        XCTAssertEqual(window.frame.maxY, top)
        XCTAssertEqual(CGFloat(layout.layout(for: controller.noteId)?.height ?? 0), window.frame.height)
        XCTAssertEqual(CGFloat(layout.layout(for: controller.noteId)?.y ?? 0), window.frame.minY)
        XCTAssertFalse(layout.layout(for: controller.noteId)?.sizedByHand ?? true)
    }

    func testANoteGrowsWhenTheCaretRevealsALongLinkAddressAndDoesNotShrinkUntilItLosesFocus() throws {
        let address = "https://example.com/" + String(repeating: "a", count: 400)
        let text = lines(4) + "\n[the page](\(address))\nafter"
        let controller = makeNote(text: text, top: 800, height: 200)
        let window = try XCTUnwrap(controller.window)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: controller.window))
        controller.textView.setSelectedRange(NSRange(location: 0, length: 0))
        controller.fitHeightToText()
        let hidden = window.frame.height

        controller.textView.setSelectedRange(NSRange(location: (text as NSString).range(of: "the page").location + 2, length: 0))
        scheduler.advance(by: 0)
        let revealed = window.frame.height
        XCTAssertGreaterThan(revealed, hidden, "the revealed address wraps and needs room")

        controller.textView.setSelectedRange(NSRange(location: 0, length: 0))
        scheduler.advance(by: 0)
        XCTAssertEqual(window.frame.height, revealed, "moving the caret away does not make the note jump back")

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        scheduler.advance(by: 0)
        XCTAssertEqual(window.frame.height, hidden, "losing focus fits the text as it is now")
    }

    func testANoteShrinksBackButNeverBelowTheHeightANewNoteOpensAt() throws {
        let controller = makeNote(text: lines(20), top: 800, height: 600)
        let window = try XCTUnwrap(controller.window)
        replaceAll(controller, with: "one line")
        scheduler.advance(by: 0)

        XCTAssertEqual(window.frame.height, NotePlacement.defaultSize.height)
        XCTAssertGreaterThanOrEqual(window.frame.height, minimum)
        XCTAssertEqual(window.frame.maxY, 800 as CGFloat)
    }

    func testANewNoteDoesNotShrinkWhenItsFirstCharacterIsTyped() throws {
        let controller = makeNote(text: "", top: 800, height: 200)
        let window = try XCTUnwrap(controller.window)
        type("a", into: controller)
        scheduler.advance(by: 0)
        XCTAssertEqual(window.frame.height, 200 as CGFloat)
    }

    func testANoteStopsAtSixtyPercentOfTheVisibleScreenHeight() throws {
        let controller = makeNote(top: 880)
        let window = try XCTUnwrap(controller.window)
        type("\n" + lines(200), into: controller)
        scheduler.advance(by: 0)

        XCTAssertEqual(window.frame.height, screen.height * 0.6)
        XCTAssertEqual(window.frame.maxY, 880 as CGFloat)
    }

    func testANoteNearTheBottomOfTheScreenNeverGrowsBelowIt() throws {
        let controller = makeNote(top: 300)
        let window = try XCTUnwrap(controller.window)
        type("\n" + lines(200), into: controller)
        scheduler.advance(by: 0)

        XCTAssertGreaterThanOrEqual(window.frame.minY, screen.minY)
        XCTAssertEqual(window.frame.maxY, 300 as CGFloat)
    }

    func testManyEditsInOneTurnMakeOneResize() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        let resizes = Counter()
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: nil
        ) { _ in resizes.count += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        for index in 1...8 { type("\nmore \(index)", into: controller) }
        XCTAssertEqual(resizes.count, 0, "nothing resizes until the turn ends")
        scheduler.advance(by: 0)
        XCTAssertEqual(resizes.count, 1)
    }

    func testResizingByHandStopsTheNoteFromFollowingItsText() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        controller.isPersonDraggingOrResizing = { true }
        var frame = window.frame
        frame.size.height += 60
        frame.origin.y -= 60
        window.setFrame(frame, display: false)

        XCTAssertFalse(controller.followsText)
        XCTAssertEqual(layout.layout(for: controller.noteId)?.sizedByHand, true)

        controller.isPersonDraggingOrResizing = { false }
        type("\n" + lines(30), into: controller)
        scheduler.advance(by: 0)
        XCTAssertEqual(window.frame.height, frame.height)
    }

    func testMovingOrArrangingANoteOnAStandInFrameIsNotAResizeByHand() throws {
        let controller = makeNote(x: 5000)
        let window = try XCTUnwrap(controller.window)
        controller.isPersonDraggingOrResizing = { true }

        window.setFrameOrigin(NSPoint(x: 300, y: 300))
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
        XCTAssertTrue(controller.followsText, "a move was taken for a resize")

        controller.setArrangedFrame(NSRect(x: 50, y: 50, width: 280, height: 200), animated: false)
        XCTAssertTrue(controller.followsText, "Arrange was taken for a resize")
        XCTAssertEqual(layout.layout(for: controller.noteId)?.sizedByHand, false)
    }

    func testAnotherMouseButtonBeingDownIsNotAResizeByHand() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        controller.isPersonDraggingOrResizing = nil
        var frame = window.frame
        frame.size.height += 30
        window.setFrame(frame, display: false)
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
        XCTAssertTrue(controller.followsText, "a resize outside a live resize was taken for the person's")
    }

    func testFitToTextFollowsTheTextAgainAfterAResizeByHand() throws {
        let controller = makeNote(text: lines(20), top: 800, height: 600)
        let window = try XCTUnwrap(controller.window)
        controller.isPersonDraggingOrResizing = { true }
        var frame = window.frame
        frame.size.height = 700
        frame.origin.y = 800 - 700
        window.setFrame(frame, display: false)
        controller.isPersonDraggingOrResizing = nil
        XCTAssertFalse(controller.followsText)

        controller.fitToText()

        XCTAssertTrue(controller.followsText)
        XCTAssertEqual(window.frame.height, ceil(controller.heightFittingText))
        XCTAssertEqual(window.frame.maxY, 800 as CGFloat)
        XCTAssertEqual(layout.layout(for: controller.noteId)?.sizedByHand, false)
    }

    func testCollapsingAndExpandingIsNotAResizeByHand() throws {
        let controller = makeNote()
        controller.isPersonDraggingOrResizing = { true }
        controller.toggleCollapse()
        controller.toggleCollapse()

        XCTAssertTrue(controller.followsText)
        XCTAssertEqual(layout.layout(for: controller.noteId)?.sizedByHand, false)
    }

    func testTheHandResizeSurvivesARelaunchAndIsNotInTheNoteFile() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        controller.isPersonDraggingOrResizing = { true }
        var frame = window.frame
        frame.size.height += 40
        window.setFrame(frame, display: false)
        layout.flush()

        let reloaded = DeviceLayoutStore(url: root.appendingPathComponent("layout.json"), scheduler: TestScheduler())
        XCTAssertEqual(reloaded.layout(for: controller.noteId)?.sizedByHand, true)

        let note = controller.bufferedNote
        store.save(note)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: store.activeURL, includingPropertiesForKeys: nil
        ).first { $0.pathExtension == "md" })
        let text = try String(contentsOf: file, encoding: .utf8).lowercased()
        XCTAssertFalse(text.contains("byhand"))
        XCTAssertFalse(text.contains("sized"))
    }

    func testALayoutWrittenBeforeTheFlagExistedReadsAsSizedByHand() throws {
        let data = Data(#"{"x":1,"y":2,"width":240,"height":420,"collapsed":false}"#.utf8)
        let decoded = try JSONDecoder().decode(NoteLayout.self, from: data)
        XCTAssertTrue(decoded.sizedByHand)
    }

    func testANoteSizedBeforeThisReleaseKeepsItsHeightWhenTyped() throws {
        var note = Note.makeNew(frame: .zero, now: clock.now())
        note.content = "one line"
        store.save(note)
        let old = try JSONDecoder().decode(
            NoteLayout.self, from: Data(#"{"x":100,"y":380,"width":280,"height":420,"collapsed":false}"#.utf8)
        )
        layout.set(old, for: note.id)
        let controller = NoteWindowController(
            note: note, store: store, layout: layout, clock: clock, scheduler: scheduler, onClosed: { _ in }
        )
        controller.visibleScreenFrames = { [screen] in [screen] }
        controllers.append(controller)
        type("!", into: controller)
        scheduler.advance(by: 0)
        XCTAssertEqual(controller.window?.frame.height, 420 as CGFloat)
    }

    func testANewLayoutFollowsTheText() throws {
        XCTAssertTrue(makeNote().followsText)
    }

    // MARK: - Footer

    private func hover(_ controller: NoteWindowController) throws -> HoverTrackingView {
        try XCTUnwrap(controller.window?.contentView as? HoverTrackingView)
    }

    func testTheFooterShowsOnlyWhilePointerIsOverTheNote() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        let area = try XCTUnwrap(controller.textView.enclosingScrollView)
        let hover = try hover(controller)

        XCTAssertFalse(controller.isFooterShown)
        XCTAssertTrue(controller.dateLabel.isHidden)
        XCTAssertTrue(controller.labelButton.isHidden)
        window.contentView?.layoutSubtreeIfNeeded()
        let restingArea = area.frame

        hover.onHoverChange?(true)
        XCTAssertTrue(controller.isFooterShown)
        XCTAssertFalse(controller.dateLabel.isHidden)
        XCTAssertEqual(controller.dateLabel.alphaValue, 1 as CGFloat)
        XCTAssertEqual(controller.labelButton.alphaValue, 1 as CGFloat)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.frame, restingArea, "the text area keeps its size")

        hover.onHoverChange?(false)
        XCTAssertFalse(controller.isFooterShown)
        XCTAssertTrue(controller.dateLabel.isHidden)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.frame, restingArea)
    }

    func testLabelChipsStayWhileTheRestOfTheFooterIsOut() throws {
        var note = Note.makeNew(frame: .zero, now: clock.now())
        note.content = "x"
        note.labels = ["work"]
        store.save(note)
        layout.set(NoteLayout(x: 100, y: 600, width: 280, height: 200), for: note.id)
        let controller = NoteWindowController(
            note: note, store: store, layout: layout, clock: clock, scheduler: scheduler, onClosed: { _ in }
        )
        controller.motionDuration = { _ in 0 }
        controllers.append(controller)

        XCTAssertFalse(controller.isFooterShown)
        XCTAssertEqual(controller.labelStack.arrangedSubviews.count, 1)
        XCTAssertFalse(controller.labelStack.isHidden)
        XCTAssertEqual(controller.labelStack.alphaValue, 1 as CGFloat)
        XCTAssertTrue(controller.dateLabel.isHidden)
        XCTAssertTrue(controller.labelButton.isHidden)
    }

    func testAHiddenFooterTakesNoClicksOnTheTagButton() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let content = try XCTUnwrap(window.contentView)
        let spot = content.convert(NSPoint(x: controller.labelButton.bounds.midX, y: controller.labelButton.bounds.midY), from: controller.labelButton)
        let hit = content.hitTest(spot)
        XCTAssertFalse(hit === controller.labelButton)
    }

    func testACollapsedNoteShowsNoFooter() throws {
        let controller = makeNote()
        let hover = try hover(controller)
        controller.toggleCollapse()
        hover.onHoverChange?(true)
        XCTAssertTrue(controller.dateLabel.isHidden)
        XCTAssertTrue(controller.labelButton.isHidden)
    }

    func testTheFooterFadesWhenMotionIsAllowedAndSettlesHidden() throws {
        let controller = makeNote()
        let hover = try hover(controller)
        controller.motionDuration = { $0 }
        hover.onHoverChange?(true)
        hover.onHoverChange?(false)
        XCTAssertFalse(controller.dateLabel.isHidden, "the footer vanished with no fade")
        scheduler.advance(by: 0.2)
        XCTAssertTrue(controller.dateLabel.isHidden)
    }

    func testTheFindBarsHeightIsInTheFit() throws {
        let controller = makeNote(text: lines(12))
        let before = controller.heightFittingText
        controller.showFindBar()
        let after = controller.heightFittingText
        let bar = controller.textView.enclosingScrollView?.findBarView?.frame.height ?? 0
        XCTAssertEqual(controller.textView.enclosingScrollView?.isFindBarVisible, true)
        XCTAssertGreaterThan(bar, 0)
        XCTAssertEqual(after - before, bar, accuracy: 0.5)
    }
}
