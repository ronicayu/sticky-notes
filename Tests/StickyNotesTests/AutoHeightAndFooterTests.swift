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

    private func makeNote(text: String = "short", top: CGFloat = 800, height: CGFloat = 200) -> NoteWindowController {
        var note = Note.makeNew(frame: .zero, now: clock.now())
        note.title = "Fit"
        note.content = text
        store.save(note)
        layout.set(NoteLayout(x: 100, y: Double(top - height), width: 280, height: Double(height)), for: note.id)
        let controller = NoteWindowController(
            note: note, store: store, layout: layout, clock: clock, scheduler: scheduler, onClosed: { _ in }
        )
        controller.visibleScreenFrames = { [screen] in [screen] }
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

    func testANoteShrinksBackButNeverBelowItsMinimum() throws {
        let controller = makeNote(text: lines(20), top: 800, height: 600)
        let window = try XCTUnwrap(controller.window)
        replaceAll(controller, with: "one line")
        scheduler.advance(by: 0)

        XCTAssertEqual(window.frame.height, minimum)
        XCTAssertEqual(window.frame.maxY, 800 as CGFloat)
    }

    func testANoteStopsAtTheVisibleScreenHeightLessAMargin() throws {
        let controller = makeNote(top: 880)
        let window = try XCTUnwrap(controller.window)
        type("\n" + lines(200), into: controller)
        scheduler.advance(by: 0)

        let cap = screen.height - NoteWindowController.autoHeightMargin
        XCTAssertEqual(window.frame.height, cap)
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

    func testALayoutWrittenBeforeTheFlagExistedReadsAsFollowingTheText() throws {
        let data = Data(#"{"x":1,"y":2,"width":240,"height":200,"collapsed":false}"#.utf8)
        let decoded = try JSONDecoder().decode(NoteLayout.self, from: data)
        XCTAssertFalse(decoded.sizedByHand)
    }

    // MARK: - Footer

    func testTheFooterShowsOnlyWhilePointerIsOverTheNote() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        let hover = try XCTUnwrap(window.contentView as? HoverTrackingView)
        let area = try XCTUnwrap(controller.textView.enclosingScrollView)

        XCTAssertFalse(controller.isFooterShown)
        XCTAssertTrue(controller.footerView.isHidden)
        window.contentView?.layoutSubtreeIfNeeded()
        let restingArea = area.frame

        hover.onHoverChange?(true)
        XCTAssertTrue(controller.isFooterShown)
        XCTAssertFalse(controller.footerView.isHidden)
        XCTAssertEqual(controller.footerView.alphaValue, 1 as CGFloat)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.frame, restingArea, "the text area keeps its size")

        hover.onHoverChange?(false)
        XCTAssertFalse(controller.isFooterShown)
        XCTAssertTrue(controller.footerView.isHidden)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.frame, restingArea)
    }

    func testAHiddenFooterTakesNoClicks() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let center = controller.footerView.convert(
            NSPoint(x: controller.footerView.bounds.midX, y: controller.footerView.bounds.midY), to: nil
        )
        let hit = window.contentView?.hitTest(window.contentView!.convert(center, from: nil))
        XCTAssertFalse(hit?.isDescendant(of: controller.footerView) ?? false)
    }

    func testACollapsedNoteShowsNoFooter() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        let hover = try XCTUnwrap(window.contentView as? HoverTrackingView)
        controller.toggleCollapse()
        hover.onHoverChange?(true)
        XCTAssertFalse(controller.isFooterShown)
    }

    func testTheFooterFadesWhenMotionIsAllowedAndSettlesHidden() throws {
        let controller = makeNote()
        let window = try XCTUnwrap(controller.window)
        let hover = try XCTUnwrap(window.contentView as? HoverTrackingView)
        controller.motionDuration = { $0 }
        hover.onHoverChange?(true)
        hover.onHoverChange?(false)
        let deadline = Date().addingTimeInterval(3)
        while !controller.footerView.isHidden, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(controller.footerView.isHidden)
    }
}
