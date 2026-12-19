import AppKit
import XCTest
@testable import StickyNotesKit

/// A real `DailyNoteWindowController` against a temp vault, driven through the
/// delegate callbacks AppKit fires. The rules (when the file is created, merging,
/// rollover) are tested without a window in `DailyDocumentTests`; these prove the
/// window forwards typing to the document and draws what the document holds.
///
/// Settings, the note store, the clock and the scheduler are injected, so nothing
/// here touches the real preferences, Application Support or the wall clock.
@MainActor final class DailyNoteWindowTests: XCTestCase {
    private var vault: URL!
    private var isolated: IsolatedSettings!
    private var store: NoteStore!
    private var clock: ManualClock!
    private var scheduler: TestScheduler!
    private var settings: Settings { isolated.settings }
    private var controllers: [DailyNoteWindowController] = []
    private var topMenus: [NSMenu] = []

    private let pattern = "Daily/{YYYY}-{MM}-{DD}.md"

    override func setUp() async throws {
        isolated = IsolatedSettings()
        clock = ManualClock()
        scheduler = TestScheduler(clock: clock)
        vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("DailyNoteWindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        store = NoteStore(rootURL: vault.appendingPathComponent("StickyNotes"))
        settings.obsidianVaultPath = vault.path
        settings.dailyNotesPattern = pattern
        settings.dailyTemplatePath = nil
    }

    override func tearDown() async throws {
        store?.stopWatching()
        controllers.forEach { $0.window?.close() }
        // The test object lives until the run ends; a window controller keeps a folder watcher open.
        controllers = []
        isolated.tearDown()
        try? FileManager.default.removeItem(at: vault)
    }

    // MARK: - Harness

    private func makeController() -> DailyNoteWindowController {
        let controller = DailyNoteWindowController(settings: settings, store: store, clock: clock, scheduler: scheduler)
        controllers.append(controller)
        return controller
    }

    private func url(daysFromNow days: Int = 0) throws -> URL {
        try XCTUnwrap(DailyNote.resolvedURL(for: clock.now().addingTimeInterval(Double(days) * 86_400), settings: settings))
    }

    private func write(_ body: String, daysFromNow days: Int = 0) throws {
        let file = try url(daysFromNow: days)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Type the way AppKit does: set the text, then fire the delegate callback a
    /// real keystroke would.
    private func type(_ text: String, into controller: DailyNoteWindowController) {
        controller.textView.string = text
        controller.editor.textDidChange(
            Notification(name: NSText.didChangeNotification, object: controller.textView)
        )
    }

    // MARK: - Wiring

    func testOpeningTheWindowShowsTheFileAndLeavesItUntouched() throws {
        try write("written on the other Mac")
        let before = try Data(contentsOf: url())
        let controller = makeController()

        XCTAssertEqual(controller.textView.string, "written on the other Mac")
        XCTAssertEqual(scheduler.pendingCount, 1, "only the midnight timer is armed")
        XCTAssertTrue(controller.flushPendingSave())
        XCTAssertEqual(try Data(contentsOf: url()), before)
    }

    func testTypingCreatesTodaysFileOnceTheDebounceFires() throws {
        let controller = makeController()
        type("bought milk", into: controller)

        XCTAssertFalse(FileManager.default.fileExists(atPath: try url().path))
        scheduler.advance(by: 0.6)
        XCTAssertEqual(try String(contentsOf: url(), encoding: .utf8), "bought milk")
    }

    func testOpeningTodaysNoteOnPurposeCreatesIt() throws {
        let controller = makeController()
        controller.createTodaysFileIfMissing()

        XCTAssertTrue(FileManager.default.fileExists(atPath: try url().path))
    }

    func testAnOutsideEditIsDrawnInAnIdleWindow() throws {
        try write("one")
        let controller = makeController()

        try write("one\ntwo")
        controller.dailyDocument.storeDidChange()

        XCTAssertEqual(controller.textView.string, "one\ntwo")
    }

    /// The window is not key, so the old code applied the file over the typing.
    func testAnOutsideEditDoesNotReplaceUnsavedTypingInAWindowThatIsNotKey() throws {
        try write("one")
        let controller = makeController()
        type("one plus mine", into: controller)

        try write("one\nfrom the other Mac")
        controller.dailyDocument.storeDidChange()

        XCTAssertEqual(controller.textView.string, "one plus mine")
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertTrue(controller.textView.string.contains("from the other Mac"), controller.textView.string)
        XCTAssertTrue(try String(contentsOf: url(), encoding: .utf8).contains("one plus mine"))
    }

    /// The placeholder cannot be typed into, so nothing typed can be lost when
    /// the file arrives.
    func testAWaitingNoteShowsAPlaceholderThatCannotBeTypedInto() throws {
        let file = try url()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xff, 0xfe, 0xfd]).write(to: file)

        let controller = makeController()

        XCTAssertEqual(controller.textView.string, "Waiting for today's note to download…")
        XCTAssertFalse(controller.textView.isEditable)

        try write("the real note")
        controller.dailyDocument.storeDidChange()

        XCTAssertEqual(controller.textView.string, "the real note")
        XCTAssertTrue(controller.textView.isEditable)
    }

    func testMidnightRedrawsTheWindowForTheNewDay() throws {
        try write("today's note")
        try write("tomorrow's note", daysFromNow: 1)
        let controller = makeController()

        scheduler.advance(by: 86_400)

        XCTAssertEqual(controller.textView.string, "tomorrow's note")
    }

    func testFlushingWritesTextTypedSinceTheLastPause() throws {
        let controller = makeController()
        type("half a sentence", into: controller)

        XCTAssertTrue(controller.flushPendingSave())
        XCTAssertEqual(try String(contentsOf: url(), encoding: .utf8), "half a sentence")
    }

    // MARK: - Colour, find and the window shortcuts

    private func chromeButton(_ label: String, in controller: DailyNoteWindowController) -> NSButton? {
        func find(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.accessibilityLabel() == label { return button }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        return controller.window?.contentView.flatMap { find(in: $0) }
    }

    /// The Note menu as the app builds it, acting on `controller` as if its window were key.
    private func menu(for controller: DailyNoteWindowController) -> (NoteMenu, NSMenu) {
        let noteMenu = NoteMenu(keyNote: { nil }, keyDaily: { controller }, keyWindow: { controller.window })
        let menu = noteMenu.makeMenu()
        // Items are only validated once their menu hangs off another menu.
        let item = NSMenuItem()
        item.submenu = menu
        let top = NSMenu()
        top.addItem(item)
        topMenus.append(top)
        return (noteMenu, menu)
    }

    private func perform(_ title: String, in menu: NSMenu) throws {
        menu.update()
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title }, "no menu item titled \(title)")
        XCTAssertTrue(menu.items[index].isEnabled, "\(title) is disabled")
        menu.performActionForItem(at: index)
    }

    func testEveryDailyNoteChromeButtonHasAHitAreaOfAtLeast24PointsInsideItsParent() throws {
        let controller = makeController()
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        var found = 0

        func walk(_ view: NSView) {
            if let button = view as? NSButton, let parent = button.superview, button.image != nil {
                found += 1
                let reachable = button.frame.intersection(parent.bounds)
                XCTAssertGreaterThanOrEqual(reachable.width, CGFloat(24), button.toolTip ?? "button")
                XCTAssertGreaterThanOrEqual(reachable.height, CGFloat(24), button.toolTip ?? "button")
            }
            view.subviews.forEach(walk)
        }
        walk(try XCTUnwrap(controller.window?.contentView))

        XCTAssertEqual(found, 5, "expected the hide, collapse, pin, colour and merge buttons")
    }

    func testTheWindowHasAColourButtonAndPickingAColourIsSaved() throws {
        let controller = makeController()
        let button = try XCTUnwrap(chromeButton("Color", in: controller), "the window has no colour button")
        XCTAssertNotNil(button.action)
        XCTAssertEqual(DailyNote.loadState(settings: settings).color, .yellow)

        controller.setColor(.blue)

        XCTAssertEqual(controller.color, .blue)
        XCTAssertEqual(button.accessibilityValue() as? String, NoteColor.blue.displayName)
        XCTAssertEqual(DailyNote.loadState(settings: settings).color, .blue)
    }

    func testTheColourShortcutsChangeTheDailyNote() throws {
        let controller = makeController()
        let (noteMenu, menu) = menu(for: controller)

        try perform(NoteColor.pink.displayName, in: menu)

        XCTAssertEqual(DailyNote.loadState(settings: settings).color, .pink)
        withExtendedLifetime(noteMenu) {}
    }

    func testFindFloatTranslucentAndCollapseAreAvailableInTheDailyNoteButLabelsAreNot() throws {
        let controller = makeController()
        let scroll = try XCTUnwrap(controller.textView.enclosingScrollView)
        let (noteMenu, menu) = menu(for: controller)
        menu.update()
        func enabled(_ title: String) throws -> Bool {
            try XCTUnwrap(menu.items.first { $0.title == title }).isEnabled
        }
        XCTAssertTrue(try enabled("Find in Note"))
        XCTAssertFalse(try enabled("Labels…"))
        XCTAssertTrue(try enabled("Float on Top"))
        XCTAssertTrue(try enabled("Translucent"))

        try perform("Find in Note", in: menu)
        XCTAssertTrue(scroll.isFindBarVisible)

        try perform("Collapse", in: menu)
        XCTAssertTrue(controller.isCollapsed)
        XCTAssertTrue(DailyNote.loadState(settings: settings).collapsed)
        menu.update()
        XCTAssertFalse(try enabled("Find in Note"), "a collapsed note shows no body to search")
        withExtendedLifetime(noteMenu) {}
    }

    func testCommandWHidesTheDailyNoteLikeItsCloseButton() throws {
        let controller = makeController()
        controller.show(userInitiated: false)
        XCTAssertTrue(DailyNote.loadState(settings: settings).visible)
        let (noteMenu, menu) = menu(for: controller)
        menu.update()
        let close = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "w" })
        XCTAssertEqual(close.title, "Close")

        try perform("Close", in: menu)

        XCTAssertEqual(controller.window?.isVisible, false)
        XCTAssertFalse(DailyNote.loadState(settings: settings).visible)
        withExtendedLifetime(noteMenu) {}
    }

    // MARK: - Motion

    private func settle(_ controller: DailyNoteWindowController) {
        let deadline = Date().addingTimeInterval(2)
        while controller.isMoving, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertFalse(controller.isMoving, "the animation never ended")
    }

    func testArrangeMovesTheDailyNoteWithoutBlockingAndEndsAtTheFrame() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        controller.motionDuration = { $0 > 0 ? 0.03 : 0 }
        let target = NSRect(x: window.frame.minX + 120, y: window.frame.minY - 40, width: window.frame.width, height: window.frame.height)

        controller.setArrangedFrame(target)
        XCTAssertTrue(controller.isMoving)
        settle(controller)

        XCTAssertEqual(window.frame, target)
    }

    func testArrangeIsInstantUnderReduceMotion() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        controller.motionDuration = { _ in 0 }
        let target = NSRect(x: window.frame.minX + 120, y: window.frame.minY - 40, width: window.frame.width, height: window.frame.height)

        controller.setArrangedFrame(target)

        XCTAssertFalse(controller.isMoving)
        XCTAssertEqual(window.frame, target)
    }

    func testHidingTheDailyNoteFadesAndShowingItAgainDuringTheFadeKeepsIt() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        controller.motionDuration = { $0 > 0 ? 0.05 : 0 }

        controller.setShown(false)
        XCTAssertTrue(window.isVisible, "the note vanished with no fade")
        scheduler.advance(by: 0.06)
        XCTAssertFalse(window.isVisible)

        controller.setShown(true)
        XCTAssertTrue(window.isVisible)
        controller.setShown(false)
        controller.setShown(true)
        scheduler.advance(by: 0.5)
        XCTAssertTrue(window.isVisible)
    }

    func testHidingTheDailyNoteIsInstantUnderReduceMotion() throws {
        let controller = makeController()
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        controller.motionDuration = { _ in 0 }
        controller.setShown(false)
        XCTAssertFalse(window.isVisible)
    }
}
