import AppKit
import XCTest
@testable import StickyNotesKit

/// Float and Desk, Translucent, the two menu bar switches and the screen-sharing
/// option, through a real desk, real note windows and the real daily note window.
/// The choices live in the device layout and `_daily.json`; no note file is written.
@MainActor final class FloatAndDeskTests: XCTestCase {
    private var directory: URL!
    private var root: URL!
    private var vault: URL!
    private var store: NoteStore!
    private var isolated: IsolatedSettings!
    private var clock: ManualClock!
    private var desks: [DeskController] = []
    private let fm = FileManager.default

    override func setUp() async throws {
        _ = NSApplication.shared
        directory = fm.temporaryDirectory.appendingPathComponent("FloatAndDesk-\(UUID().uuidString)", isDirectory: true)
        root = directory.appendingPathComponent("notes", isDirectory: true)
        vault = directory.appendingPathComponent("vault", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)
        clock = ManualClock()
        store = NoteStore(rootURL: root, clock: clock)
        isolated = IsolatedSettings()
        isolated.settings.obsidianVaultPath = vault.path
        isolated.settings.dailyNotesPattern = "Daily/{YYYY}-{MM}-{DD}.md"
    }

    override func tearDown() async throws {
        store?.stopWatching()
        for desk in desks {
            desk.windowControllers.values.forEach { $0.window?.close() }
            desk.dailyNote?.window?.close()
        }
        desks = []
        isolated.tearDown()
        try? fm.removeItem(at: directory)
    }

    // MARK: - Harness

    private func makeDesk() -> DeskController {
        let desk = DeskController(
            store: store, settings: isolated.settings, clock: clock, undo: UndoCenter(clock: clock),
            recovery: RecoveryFiles(settings: isolated.settings, store: store, clock: clock),
            scheduler: TestScheduler(clock: clock)
        )
        desk.activateApp = {}
        desks.append(desk)
        return desk
    }

    @discardableResult
    private func seed(_ title: String, floatLevel: NoteFloatLevel = .floating) -> Note {
        var note = Note.makeNew(frame: NSRect(x: 40, y: 140, width: 240, height: 200), now: clock.now())
        note.title = title
        note.content = "body of \(title)"
        note.floatLevel = floatLevel
        store.save(note)
        return note
    }

    private func window(_ desk: DeskController, _ note: Note) throws -> NSWindow {
        try XCTUnwrap(desk.windowControllers[note.id]?.window)
    }

    private func controller(_ desk: DeskController, _ note: Note) throws -> NoteWindowController {
        try XCTUnwrap(desk.windowControllers[note.id])
    }

    private let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    private func pinButton(in window: NSWindow) throws -> NSButton {
        func buttons(in view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? [] + view.subviews.flatMap(buttons(in:))
        }
        let all = buttons(in: try XCTUnwrap(window.contentView))
        let states = ["Floating above all windows", "On the desk"]
        return try XCTUnwrap(all.first { states.contains($0.accessibilityLabel() ?? "") }, "no pin button")
    }

    private func waitForAlpha(of window: NSWindow, toReach target: CGFloat) {
        let deadline = Date().addingTimeInterval(3)
        while window.alphaValue != target, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func hover(_ window: NSWindow, _ on: Bool) throws {
        func tracker(in view: NSView) -> HoverTrackingView? {
            (view as? HoverTrackingView) ?? view.subviews.lazy.compactMap(tracker(in:)).first
        }
        let view = try XCTUnwrap(tracker(in: try XCTUnwrap(window.contentView)))
        view.onHoverChange?(on)
    }

    private func noteFiles() throws -> [URL] {
        try fm.contentsOfDirectory(at: store.activeURL, includingPropertiesForKeys: nil)
    }

    // MARK: - Float and Desk

    func testANoteFloatsByDefaultAndTheLevelAndSpacesFollowTheState() throws {
        let note = seed("A")
        let desk = makeDesk()
        desk.restoreActiveNotes()
        let window = try window(desk, note)
        XCTAssertEqual(window.level, .floating)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))

        try controller(desk, note).setFloatLevel(.desktop)
        XCTAssertEqual(window.level, desktopLevel)
        XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(window.collectionBehavior.contains(.fullScreenAuxiliary))

        try controller(desk, note).setFloatLevel(.floating)
        XCTAssertEqual(window.level, .floating)
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    func testThePinButtonIs24PointsStatesItsStateAndTogglesTheNote() throws {
        let note = seed("A")
        let desk = makeDesk()
        desk.restoreActiveNotes()
        let window = try window(desk, note)
        window.contentView?.layoutSubtreeIfNeeded()

        var pin = try pinButton(in: window)
        XCTAssertEqual(pin.accessibilityLabel(), "Floating above all windows")
        XCTAssertFalse(pin.toolTip?.isEmpty ?? true)
        let hitArea = pin.alignmentRect(forFrame: pin.frame)
        XCTAssertEqual(hitArea.width, CGFloat(24))
        XCTAssertEqual(hitArea.height, CGFloat(24))
        XCTAssertGreaterThanOrEqual(pin.frame.height, NoteWindowController.chromeHitSize)

        pin.performClick(nil)
        XCTAssertEqual(try controller(desk, note).floatLevel, .desktop)
        XCTAssertEqual(window.level, desktopLevel)
        pin = try pinButton(in: window)
        XCTAssertEqual(pin.accessibilityLabel(), "On the desk")
        XCTAssertTrue(pin.toolTip?.contains("On the desk") ?? false)

        pin.performClick(nil)
        XCTAssertEqual(try controller(desk, note).floatLevel, .floating)
        XCTAssertEqual(try pinButton(in: window).accessibilityLabel(), "Floating above all windows")
    }

    func testTheColourMenuNoLongerCarriesTheFloatLevel() throws {
        let note = seed("A")
        let desk = makeDesk()
        desk.restoreActiveNotes()
        let controller = try controller(desk, note)
        XCTAssertFalse(controller.responds(to: NSSelectorFromString("pickFloatLevel:")))
    }

    func testTheFloatLevelPersistsAcrossARelaunchThroughTheLayoutStore() throws {
        let floating = seed("Floating"), desk1 = seed("Desk")
        var desk = makeDesk()
        desk.restoreActiveNotes()
        try controller(desk, desk1).setFloatLevel(.desktop)
        desk.layout.flush()

        desk = makeDesk()
        desk.restoreActiveNotes()
        XCTAssertEqual(try controller(desk, floating).floatLevel, .floating)
        XCTAssertEqual(try controller(desk, desk1).floatLevel, .desktop)
        XCTAssertEqual(try window(desk, desk1).level, desktopLevel)
    }

    func testTheFrontmatterLevelIsTheFirstValueAndTheLayoutWinsAfterwards() throws {
        let note = seed("Old", floatLevel: .desktop)
        var desk = makeDesk()
        desk.restoreActiveNotes()
        XCTAssertEqual(try controller(desk, note).floatLevel, .desktop, "the file's level is the initial value")
        XCTAssertEqual(desk.layout.layout(for: note.id)?.level, .desktop, "and it is kept in the layout from then on")

        try controller(desk, note).setFloatLevel(.floating)
        desk.layout.flush()
        XCTAssertEqual(try XCTUnwrap(store.loadNote(id: note.id)).floatLevel, .desktop, "the file still says desktop")

        desk = makeDesk()
        desk.restoreActiveNotes()
        XCTAssertEqual(try controller(desk, note).floatLevel, .floating)
    }

    func testALayoutFileWrittenBeforeTheFieldsExistedStillLoads() throws {
        let id = UUID()
        let old = Data("""
        {"\(id.uuidString)": {"x": 1, "y": 2, "width": 240, "height": 200, "collapsed": false}}
        """.utf8)
        let url = directory.appendingPathComponent("old-layout.json")
        try old.write(to: url)
        let layout = DeviceLayoutStore(url: url)
        XCTAssertEqual(layout.layout(for: id), NoteLayout(x: 1, y: 2, width: 240, height: 200))
        XCTAssertNil(layout.layout(for: id)?.level)
        XCTAssertEqual(layout.layout(for: id)?.translucent, false)
    }

    // MARK: - Translucent

    func testATranslucentNoteIsAboutThreeQuartersOpaqueUntilHoveredAndPersists() throws {
        try XCTSkipIf(!Appearance.allowsFadedNotes, "Reduce Transparency keeps notes opaque")
        let note = seed("T")
        var desk = makeDesk()
        desk.restoreActiveNotes()
        var window = try window(desk, note)
        try controller(desk, note).refreshAlpha()
        waitForAlpha(of: window, toReach: 1)
        XCTAssertEqual(window.alphaValue, CGFloat(1))

        try controller(desk, note).setTranslucent(true)
        waitForAlpha(of: window, toReach: NoteWindow.translucentAlpha)
        XCTAssertEqual(window.alphaValue, NoteWindow.translucentAlpha)
        XCTAssertEqual(NoteWindow.translucentAlpha, CGFloat(0.75))

        try hover(window, true)
        waitForAlpha(of: window, toReach: 1)
        XCTAssertEqual(window.alphaValue, CGFloat(1), "hovering makes the note opaque")
        try hover(window, false)
        waitForAlpha(of: window, toReach: NoteWindow.translucentAlpha)
        XCTAssertEqual(window.alphaValue, NoteWindow.translucentAlpha)

        desk.layout.flush()
        desk = makeDesk()
        desk.restoreActiveNotes()
        XCTAssertTrue(try controller(desk, note).isTranslucent)
        window = try self.window(desk, note)
        try controller(desk, note).refreshAlpha()
        waitForAlpha(of: window, toReach: NoteWindow.translucentAlpha)
        XCTAssertEqual(window.alphaValue, NoteWindow.translucentAlpha)
    }

    func testTranslucencyIsOpaqueWhenEngagedOrWhenNotSet() {
        XCTAssertEqual(NoteWindow.translucencyAlpha(translucent: false, engaged: false), CGFloat(1))
        XCTAssertEqual(NoteWindow.translucencyAlpha(translucent: true, engaged: true), CGFloat(1))
        if Appearance.allowsFadedNotes {
            XCTAssertEqual(NoteWindow.translucencyAlpha(translucent: true, engaged: false), CGFloat(0.75))
        }
    }

    // MARK: - Float All and Desk All

    func testFloatAllAndDeskAllChangeEveryNoteAndTheDailyNote() throws {
        let a = seed("A"), b = seed("B", floatLevel: .desktop)
        let desk = makeDesk()
        desk.restoreActiveNotes()
        desk.toggleDailyNote()
        let daily = try XCTUnwrap(desk.dailyNote)

        desk.deskAll()
        for note in [a, b] {
            XCTAssertEqual(try controller(desk, note).floatLevel, .desktop)
            XCTAssertEqual(try window(desk, note).level, desktopLevel)
        }
        XCTAssertEqual(daily.floatLevel, .desktop)
        XCTAssertEqual(try XCTUnwrap(daily.window).level, desktopLevel)

        desk.floatAll()
        for note in [a, b] {
            XCTAssertEqual(try controller(desk, note).floatLevel, .floating)
            XCTAssertEqual(try window(desk, note).level, .floating)
        }
        XCTAssertEqual(daily.floatLevel, .floating)
        XCTAssertEqual(try XCTUnwrap(daily.window).level, .floating)
    }

    // MARK: - Full-screen switch and screen sharing

    func testTheFullScreenSwitchIsOnByDefaultAndAppliesLiveToFloatingNotesOnly() throws {
        let floating = seed("F"), onDesk = seed("D", floatLevel: .desktop)
        let desk = makeDesk()
        desk.restoreActiveNotes()
        desk.toggleDailyNote()
        XCTAssertTrue(isolated.settings.showOverFullScreenApps)
        XCTAssertTrue(try window(desk, floating).collectionBehavior.contains(.fullScreenAuxiliary))

        desk.toggleShowOverFullScreen()
        XCTAssertFalse(isolated.settings.showOverFullScreenApps)
        let floatingWindow = try window(desk, floating)
        XCTAssertFalse(floatingWindow.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(floatingWindow.collectionBehavior.contains(.canJoinAllSpaces), "it still follows you across Spaces")
        XCTAssertFalse(try XCTUnwrap(desk.dailyNote?.window).collectionBehavior.contains(.fullScreenAuxiliary))

        try controller(desk, onDesk).setFloatLevel(.floating)
        XCTAssertFalse(try window(desk, onDesk).collectionBehavior.contains(.fullScreenAuxiliary),
                       "a note floated later obeys the switch")

        desk.toggleShowOverFullScreen()
        XCTAssertTrue(floatingWindow.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(try window(desk, onDesk).collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(try XCTUnwrap(desk.dailyNote?.window).collectionBehavior.contains(.fullScreenAuxiliary))
    }

    func testANoteOpenedWhileTheSwitchIsOffStaysOutOfFullScreenApps() throws {
        isolated.settings.showOverFullScreenApps = false
        let note = seed("N")
        let desk = makeDesk()
        desk.restoreActiveNotes()
        XCTAssertFalse(try window(desk, note).collectionBehavior.contains(.fullScreenAuxiliary))
    }

    func testHideWhileScreenSharingIsOffByDefaultAndSetsTheSharingTypeLive() throws {
        let note = seed("S")
        let desk = makeDesk()
        desk.restoreActiveNotes()
        desk.toggleDailyNote()
        let window = try window(desk, note)
        XCTAssertFalse(isolated.settings.hideWhileScreenSharing)
        XCTAssertEqual(window.sharingType, .readOnly)

        desk.toggleHideWhileScreenSharing()
        XCTAssertEqual(window.sharingType, NSWindow.SharingType.none)
        XCTAssertEqual(try XCTUnwrap(desk.dailyNote?.window).sharingType, NSWindow.SharingType.none)

        let second = makeDesk()
        second.restoreActiveNotes()
        XCTAssertEqual(try self.window(second, note).sharingType, NSWindow.SharingType.none, "the option outlives a relaunch")

        desk.toggleHideWhileScreenSharing()
        // A window that already took `.none` keeps reporting it in a test host, so
        // the way back is read from a window opened after the switch went off.
        let third = makeDesk()
        third.restoreActiveNotes()
        XCTAssertEqual(try self.window(third, note).sharingType, .readOnly)
    }

    // MARK: - Daily note

    func testTheDailyNoteFollowsFloatDeskAndTranslucentAndKeepsThemAcrossARelaunch() throws {
        let desk = makeDesk()
        desk.toggleDailyNote()
        var daily = try XCTUnwrap(desk.dailyNote)
        let window = try XCTUnwrap(daily.window)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.level, .floating)
        XCTAssertEqual(try pinButton(in: window).accessibilityLabel(), "Floating above all windows")

        try pinButton(in: window).performClick(nil)
        XCTAssertEqual(daily.floatLevel, .desktop)
        XCTAssertEqual(window.level, desktopLevel)
        XCTAssertFalse(window.collectionBehavior.contains(.fullScreenAuxiliary))
        daily.setTranslucent(true)

        daily = DailyNoteWindowController(
            settings: isolated.settings, store: store, clock: clock, scheduler: TestScheduler(clock: clock)
        )
        defer { daily.window?.close() }
        XCTAssertEqual(daily.floatLevel, .desktop)
        XCTAssertTrue(daily.isTranslucent)
        XCTAssertEqual(try XCTUnwrap(daily.window).level, desktopLevel)
    }

    func testTheDailyNoteIsOpaqueWhileHoveredAndTranslucentOtherwise() throws {
        try XCTSkipIf(!Appearance.allowsFadedNotes, "Reduce Transparency keeps notes opaque")
        let desk = makeDesk()
        desk.toggleDailyNote()
        let daily = try XCTUnwrap(desk.dailyNote)
        let window = try XCTUnwrap(daily.window)
        daily.setTranslucent(true)
        XCTAssertEqual(window.alphaValue, NoteWindow.translucentAlpha)
        try hover(window, true)
        XCTAssertEqual(window.alphaValue, CGFloat(1))
        try hover(window, false)
        XCTAssertEqual(window.alphaValue, NoteWindow.translucentAlpha)
        daily.setTranslucent(false)
        XCTAssertEqual(window.alphaValue, CGFloat(1))
    }

    // MARK: - Non-activating panel prototype

    func testNotePanelsActivateTheAppByDefault() throws {
        defer { UserDefaults.standard.removeObject(forKey: NoteWindow.nonActivatingDefaultsKey) }
        UserDefaults.standard.removeObject(forKey: NoteWindow.nonActivatingDefaultsKey)
        XCTAssertFalse(NoteWindow.usesNonActivatingPanel)
        let note = seed("P")
        let desk = makeDesk()
        desk.restoreActiveNotes()
        let window = try window(desk, note)
        XCTAssertFalse(window.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertFalse(window.isFloatingPanel)
        XCTAssertEqual(window.level, .floating)
        XCTAssertTrue(window.canBecomeKey)
    }

    func testThePrototypeFlagGivesNotesAPanelThatDoesNotActivateTheApp() throws {
        defer { UserDefaults.standard.removeObject(forKey: NoteWindow.nonActivatingDefaultsKey) }
        UserDefaults.standard.set(true, forKey: NoteWindow.nonActivatingDefaultsKey)
        let note = seed("P")
        let desk = makeDesk()
        desk.restoreActiveNotes()
        let window = try window(desk, note)
        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertEqual(window.level, .floating)
        try controller(desk, note).setFloatLevel(.desktop)
        XCTAssertEqual(window.level, desktopLevel)
    }

    // MARK: - No note file is written

    func testNoToggleWritesANoteFileOrChangesItsModificationDate() throws {
        let a = seed("A"), b = seed("B", floatLevel: .desktop)
        let dailyURL = try XCTUnwrap(DailyNote.resolvedURL(for: clock.now(), settings: isolated.settings))
        try fm.createDirectory(at: dailyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "daily text\n".write(to: dailyURL, atomically: true, encoding: .utf8)

        let past = Date(timeIntervalSinceNow: -3600)
        let files = try noteFiles() + [dailyURL]
        for file in files { try fm.setAttributes([.modificationDate: past], ofItemAtPath: file.path) }
        func snapshot() throws -> [String: Data] {
            Dictionary(uniqueKeysWithValues: try files.map { ($0.path, try Data(contentsOf: $0)) })
        }
        func dates() throws -> [String: Date] {
            Dictionary(uniqueKeysWithValues: try files.map {
                ($0.path, try XCTUnwrap(try fm.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date))
            })
        }
        let bytes = try snapshot()

        let desk = makeDesk()
        desk.restoreActiveNotes()
        desk.toggleDailyNote()
        let daily = try XCTUnwrap(desk.dailyNote)
        XCTAssertEqual(try dates(), Dictionary(uniqueKeysWithValues: files.map { ($0.path, past) }), "opening wrote a file")

        for note in [a, b] {
            let controller = try controller(desk, note)
            controller.setFloatLevel(.desktop)
            controller.setFloatLevel(.floating)
            controller.setTranslucent(true)
            controller.setTranslucent(false)
            try pinButton(in: try window(desk, note)).performClick(nil)
        }
        daily.setFloatLevel(.desktop)
        daily.setTranslucent(true)
        desk.floatAll()
        desk.deskAll()
        desk.toggleShowOverFullScreen()
        desk.toggleHideWhileScreenSharing()
        for controller in desk.windowControllers.values { XCTAssertTrue(controller.flushPendingSave()) }
        XCTAssertTrue(daily.flushPendingSave())
        desk.layout.flush()

        XCTAssertEqual(try snapshot(), bytes)
        XCTAssertEqual(try dates(), Dictionary(uniqueKeysWithValues: files.map { ($0.path, past) }))
    }
}
