import AppKit
import XCTest
@testable import StickyNotesKit

/// The ⌘K palette over the real menus, the real desk and real note windows. A
/// window cannot become key in the test host, so the desk is told which note is key.
@MainActor final class ActionPaletteTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var isolated: IsolatedSettings!
    private var clock: ManualClock!
    private var desk: DeskController!
    private var menuBar: MenuBarController!
    private var savedMainMenu: NSMenu?
    private var keyWindow: NSWindow?

    override func setUp() async throws {
        _ = NSApplication.shared
        savedMainMenu = NSApp.mainMenu
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Palette-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = NoteStore(rootURL: root)
        isolated = IsolatedSettings()
        clock = ManualClock()
        let undo = UndoCenter(clock: clock)
        desk = DeskController(
            store: store, settings: isolated.settings, clock: clock, undo: undo,
            recovery: RecoveryFiles(settings: isolated.settings, store: store, clock: clock),
            layout: DeviceLayoutStore(url: root.appendingPathComponent("layout.json"), scheduler: TestScheduler())
        )
        desk.motionDuration = { _ in 0 }
        desk.activateApp = {}
        desk.isKeyWindow = { [unowned self] in $0 === keyWindow }
        menuBar = MenuBarController(
            store: store, settings: isolated.settings, desk: desk,
            capture: CaptureCoordinator(desk: desk, store: store),
            storage: StorageCoordinator(store: store, settings: isolated.settings, desk: desk),
            undo: undo,
            updates: UpdateService(bundle: Bundle(for: ActionPaletteTests.self), settings: isolated.settings)
        )
        menuBar.install()
    }

    override func tearDown() async throws {
        desk.actionPaletteController?.window?.orderOut(nil)
        store?.stopWatching()
        desk.windowControllers.values.forEach { $0.window?.close() }
        menuBar = nil
        NSApp.mainMenu = savedMainMenu
        isolated.tearDown()
        try? FileManager.default.removeItem(at: root)
    }

    private func openNote(_ title: String = "Note", content: String = "body") throws -> NoteWindowController {
        var note = Note.makeNew(frame: NSRect(x: 100, y: 300, width: 260, height: 220), now: clock.now())
        note.title = title
        note.content = content
        store.save(note)
        desk.presentWindow(for: note)
        let controller = try XCTUnwrap(desk.windowControllers[note.id])
        keyWindow = controller.window
        return controller
    }

    private func openPalette() throws -> ActionPaletteController {
        desk.showActionPalette()
        return try XCTUnwrap(desk.actionPaletteController)
    }

    /// Type `query` and press Return, as the person does.
    private func run(_ query: String, in palette: ActionPaletteController) {
        palette.search(query)
        palette.perform(#selector(NSResponder.insertNewline(_:)))
    }

    private func command(_ title: String, in palette: ActionPaletteController) throws -> PaletteCommand {
        try XCTUnwrap(palette.commands.first { $0.title == title }, "no command titled \(title): \(palette.titles)")
    }

    private func cmdK(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40
        ))
    }

    // MARK: - What it lists

    func testItListsTheCommandsOfTheNoteAndOfTheApp() throws {
        _ = try openNote()
        let palette = try openPalette()
        let titles = palette.titles

        for expected in [
            "Color: Yellow", "Color: Pink", "Color: Gray", "Float on Top", "Translucent", "Collapse", "Archive",
            "Labels…", "Find in Note", "Arrange: Grid", "Arrange: Cascade", "Show Markdown Source", "New Note",
            "Find Note…", "Float All Notes", "Bigger Text", "Next Note"
        ] {
            XCTAssertTrue(titles.contains(expected), "\(expected) is missing from \(titles)")
        }
        XCTAssertEqual(titles.filter { $0 == "Show Markdown Source" }.count, 1, "listed once, though two menus have it")
        XCTAssertFalse(titles.contains("Actions…"), "the palette lists the command that opens it")
        XCTAssertEqual(Set(titles).count, titles.count)
    }

    func testEachCommandCarriesTheShortcutOfItsMenuItem() throws {
        _ = try openNote()
        let palette = try openPalette()

        XCTAssertEqual(try command("Float on Top", in: palette).shortcut, "⌥⌘F")
        XCTAssertEqual(try command("Archive", in: palette).shortcut, "⌘W")
        XCTAssertEqual(try command("Color: Pink", in: palette).shortcut, "⌘2")
        XCTAssertEqual(try command("Show Markdown Source", in: palette).shortcut, "⌥⌘U")
        XCTAssertEqual(try command("Previous Note", in: palette).shortcut, "⇧⌘~")
    }

    func testNoteCommandsAreOffWhenNoNoteIsKey() throws {
        _ = try openNote()
        keyWindow = nil
        let palette = try openPalette()

        XCTAssertFalse(try command("Float on Top", in: palette).isEnabled)
        XCTAssertFalse(try command("Color: Pink", in: palette).isEnabled)
        XCTAssertTrue(try command("New Note", in: palette).isEnabled)
        XCTAssertTrue(try command("Show Markdown Source", in: palette).isEnabled)
    }

    func testAMenuItemAddedLaterShowsUpWithoutTouchingThePalette() throws {
        let extra = NSMenuItem(title: "Brand New", action: #selector(DeskController.newNote), keyEquivalent: "")
        extra.target = desk
        let menu = NSMenu()
        menu.addItem(extra)
        desk.paletteMenus = { [menu] in [menu] }
        let palette = try openPalette()
        XCTAssertEqual(palette.titles, ["Brand New"])
    }

    // MARK: - Searching

    func testTypingNarrowsTheListAndAnyWordOrderMatches() throws {
        _ = try openNote()
        let palette = try openPalette()

        palette.search("float")
        XCTAssertEqual(palette.titles.first, "Float on Top")
        palette.search("pink color")
        XCTAssertEqual(palette.titles.first, "Color: Pink")
        palette.search("zzzz")
        XCTAssertEqual(palette.titles, [])
        palette.search("")
        XCTAssertGreaterThan(palette.titles.count, 10)
    }

    func testACommandThatDoesNotApplySortsBelowOneThatDoes() throws {
        _ = try openNote()
        keyWindow = nil
        let palette = try openPalette()
        palette.search("note")
        let firstDisabled = palette.commands.firstIndex { !$0.isEnabled }
        let lastEnabled = palette.commands.lastIndex { $0.isEnabled }
        if let firstDisabled, let lastEnabled { XCTAssertLessThan(lastEnabled, firstDisabled) }
    }

    // MARK: - Running

    func testCommandsRunTheCodeOfTheirMenuItems() throws {
        let note = try openNote()
        var palette = try openPalette()

        run("Float on Top", in: palette)
        XCTAssertEqual(note.floatLevel, .desktop, "Float on Top did not run (the note starts floating)")

        palette = try openPalette()
        run("Translucent", in: palette)
        XCTAssertTrue(note.isTranslucent)

        palette = try openPalette()
        run("Color: Pink", in: palette)
        XCTAssertEqual(note.color, .pink)

        palette = try openPalette()
        run("Collapse", in: palette)
        XCTAssertTrue(note.isCollapsed)

        palette = try openPalette()
        XCTAssertFalse(desk.showsMarkdownSource)
        run("Show Markdown Source", in: palette)
        XCTAssertTrue(desk.showsMarkdownSource)
    }

    func testTheNewNoteAndSwitcherCommandsRun() throws {
        _ = try openNote()
        var palette = try openPalette()
        let before = desk.windowControllers.count
        run("New Note", in: palette)
        XCTAssertEqual(desk.windowControllers.count, before + 1)

        palette = try openPalette()
        run("Find Note…", in: palette)
        XCTAssertTrue(desk.switcher?.isVisible == true)
        desk.switcher?.dismiss()
    }

    func testArrangeRunsFromThePalette() throws {
        let first = try openNote("A")
        _ = try openNote("B")
        keyWindow = first.window
        let before = first.window?.frame
        let palette = try openPalette()

        run("Arrange: Grid", in: palette)

        XCTAssertNotEqual(first.window?.frame, before, "the grid left the note where it was")
    }

    func testArchiveRunsFromThePalette() throws {
        let note = try openNote()
        let id = note.noteId
        let palette = try openPalette()

        run("Archive", in: palette)

        XCTAssertTrue(store.loadArchived().contains { $0.id == id })
    }

    func testTheLabelsCommandIsThereAndEnabled() throws {
        _ = try openNote()
        let palette = try openPalette()
        let labels = try command("Labels…", in: palette)
        XCTAssertTrue(labels.isEnabled)
        XCTAssertEqual(labels.shortcut, "⌥⌘L")
    }

    func testACommandThatDoesNotApplyLeavesThePaletteOpen() throws {
        _ = try openNote()
        keyWindow = nil
        let palette = try openPalette()

        run("Float on Top", in: palette)

        XCTAssertTrue(palette.isVisible)
    }

    func testThePaletteActsOnTheNoteThatWasKeyEvenThoughItIsKeyItself() throws {
        let note = try openNote()
        let palette = try openPalette()
        keyWindow = palette.window
        XCTAssertTrue(try command("Float on Top", in: palette).isEnabled, "the commands were gathered without the note")

        run("Float on Top", in: palette)

        XCTAssertEqual(note.floatLevel, .desktop)
        XCTAssertNil(desk.focusedController(), "the note was still the target after the command ran")
    }

    func testTheNoteMenuShortcutsDoNotReachTheNoteWhileThePaletteIsOpen() throws {
        let note = try openNote()
        let id = note.noteId
        let palette = try openPalette()
        keyWindow = palette.window
        let window = try XCTUnwrap(palette.window)
        let mainMenu = try XCTUnwrap(NSApp.mainMenu)

        XCTAssertNil(desk.focusedController())
        func press(_ key: String, _ flags: NSEvent.ModifierFlags) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 13
            ))
            _ = mainMenu.performKeyEquivalent(with: event)
        }
        try press("w", .command)
        try press("m", .command)
        try press("2", .command)

        XCTAssertNil(store.loadArchived().first { $0.id == id }, "⌘W archived the note under the palette")
        XCTAssertFalse(note.isCollapsed)
        XCTAssertEqual(note.color, .yellow)
        XCTAssertTrue(palette.isVisible)
    }

    func testACommandThatMovesFocusAwayFromAnEmptyNewNoteSweepsItAsItsMenuItemWould() throws {
        let id = desk.makeNote()
        let note = try XCTUnwrap(desk.windowControllers[id])
        keyWindow = note.window
        let palette = try openPalette()
        keyWindow = nil
        note.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: note.window))

        run("Find Note", in: palette)
        let swept = expectation(description: "the sweep after the command has run")
        DispatchQueue.main.async { swept.fulfill() }
        wait(for: [swept], timeout: 5)

        XCTAssertNil(desk.windowControllers[id], "the empty note was left on the desk")
        desk.switcher?.dismiss()
    }

    func testASwitchThatIsOnShowsACheckAndSaysSo() throws {
        _ = try openNote()
        XCTAssertFalse(desk.showsMarkdownSource)
        var palette = try openPalette()
        palette.search("Show Markdown Source")
        XCTAssertFalse(try XCTUnwrap(palette.commands.first).isOn)
        XCTAssertFalse(try XCTUnwrap(palette.rowView(0)).showsCheck)
        palette.perform(#selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(desk.showsMarkdownSource)

        palette = try openPalette()
        palette.search("Show Markdown Source")
        XCTAssertTrue(try XCTUnwrap(palette.commands.first).isOn)
        let row = try XCTUnwrap(palette.rowView(0))
        XCTAssertTrue(row.showsCheck)
        XCTAssertEqual(row.accessibilityValue() as? String, "on")
        desk.toggleMarkdownSource()
    }

    func testADimmedCommandIsReportedAsDisabledAndTheRowKeepsItsOwnRole() throws {
        _ = try openNote()
        keyWindow = nil
        let palette = try openPalette()
        palette.search("Float on Top")
        let row = try XCTUnwrap(palette.rowView(0))
        XCTAssertFalse(row.isAccessibilityEnabled())
        XCTAssertNotEqual(row.accessibilityRole(), .row)

        palette.search("New Note")
        XCTAssertTrue(try XCTUnwrap(palette.rowView(0)).isAccessibilityEnabled())
    }

    // MARK: - Keyboard

    func testArrowsMoveReturnRunsAndEscapeCloses() throws {
        let note = try openNote()
        let palette = try openPalette()
        XCTAssertEqual(palette.selectedRow, 0)

        palette.perform(#selector(NSResponder.moveDown(_:)))
        palette.perform(#selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(palette.selectedRow, 2)
        palette.perform(#selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(palette.selectedRow, 1)
        palette.perform(#selector(NSResponder.moveUp(_:)))
        palette.perform(#selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(palette.selectedRow, 0, "the selection ran off the top")

        let before = note.color
        palette.search("pink")
        palette.perform(#selector(NSResponder.insertNewline(_:)))
        XCTAssertNotEqual(note.color, before)
        XCTAssertFalse(palette.isVisible)

        let again = try openPalette()
        XCTAssertTrue(again.isVisible)
        again.perform(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(again.isVisible)
    }

    func testTheSelectionStopsAtTheLastRow() throws {
        _ = try openNote()
        let palette = try openPalette()
        for _ in 0..<(palette.titles.count + 5) { palette.perform(#selector(NSResponder.moveDown(_:))) }
        XCTAssertEqual(palette.selectedRow, palette.titles.count - 1)
    }

    // MARK: - Opening

    func testItOpensAboveTheNotesAndTheNotesPanel() throws {
        _ = try openNote()
        let palette = try openPalette()
        let level = try XCTUnwrap(palette.window?.level)

        XCTAssertGreaterThan(level.rawValue, NSWindow.Level.floating.rawValue)
        XCTAssertGreaterThanOrEqual(level.rawValue, AppWindowPlacement.raisedLevel.rawValue)
        XCTAssertEqual(level, AppWindowPlacement.switcherLevel)
        XCTAssertTrue(palette.isVisible)
    }

    func testCommandKOpensAndClosesItFromTheNoteMenu() throws {
        let note = try openNote()
        let window = try XCTUnwrap(note.window)
        let mainMenu = try XCTUnwrap(NSApp.mainMenu)

        XCTAssertTrue(mainMenu.performKeyEquivalent(with: try cmdK(in: window)))
        XCTAssertTrue(desk.actionPaletteController?.isVisible == true)

        XCTAssertTrue(mainMenu.performKeyEquivalent(with: try cmdK(in: window)))
        XCTAssertFalse(desk.actionPaletteController?.isVisible == true)
    }

    func testCommandKBelongsToNothingElseInTheNoteWindow() throws {
        let note = try openNote()
        let window = try XCTUnwrap(note.window)
        let mods = NSEvent.ModifierFlags.command

        func claims(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { item -> [String] in
                let own = item.keyEquivalent.lowercased() == "k" && item.keyEquivalentModifierMask == mods ? [item.title] : []
                return own + (item.submenu.map(claims) ?? [])
            }
        }
        XCTAssertEqual(claims(try XCTUnwrap(NSApp.mainMenu)), ["Actions…"])
        XCTAssertEqual(claims(try XCTUnwrap(menuBar.statusMenu)), [])

        window.makeFirstResponder(note.textView)
        XCTAssertFalse(note.textView.performKeyEquivalent(with: try cmdK(in: window)),
                       "the text view claims ⌘K, so the menu never sees it")
    }

    func testOpeningItDoesNotSweepAwayAnEmptyNewNote() throws {
        let id = desk.makeNote()
        let note = try XCTUnwrap(desk.windowControllers[id])
        keyWindow = note.window
        let palette = try openPalette()

        note.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: note.window))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        XCTAssertNotNil(desk.windowControllers[id], "the new note was thrown away when the palette opened")
        palette.perform(#selector(NSResponder.cancelOperation(_:)))
    }

    func testLeavingForAnotherWindowSweepsTheEmptyNoteAsBefore() throws {
        let id = desk.makeNote()
        let note = try XCTUnwrap(desk.windowControllers[id])
        keyWindow = note.window
        let palette = try openPalette()
        keyWindow = nil

        note.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: note.window))
        palette.dismiss(.lostFocus)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        XCTAssertNil(desk.windowControllers[id])
    }

    // MARK: - No file is written

    func testOpeningSearchingAndRunningCommandsLeavesTheNoteFileAlone() throws {
        let note = try openNote("Plain", content: "text that stays")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: store.activeURL, includingPropertiesForKeys: nil
        ).first { $0.pathExtension == "md" })
        let bytes = try Data(contentsOf: file)
        let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date

        for query in ["Float on Top", "Translucent", "Collapse", "Collapse", "Arrange: Grid", "Show Markdown Source", "Show Markdown Source"] {
            keyWindow = note.window
            run(query, in: try openPalette())
        }
        desk.flushPendingSaves().forEach { _ in }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, modified)
    }

    /// Auto-height, the footer, the palette and aliases only read the note. Its file
    /// keeps its bytes and its modification time through all of them.
    func testAutoHeightTheFooterThePaletteAndAliasesNeverWriteTheNoteFile() throws {
        var note = Note.makeNew(frame: NSRect(x: 100, y: 300, width: 260, height: 220), now: clock.now())
        note.title = "Groceries"
        note.content = (1...40).map { "item \($0)" }.joined(separator: "\n")
        note.preserved.layout = [.verbatim("aliases: [Shopping]")]
        store.save(note)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: store.activeURL, includingPropertiesForKeys: nil
        ).first { $0.pathExtension == "md" })
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("aliases: [Shopping]"))
        let bytes = try Data(contentsOf: file)
        let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date

        desk.presentWindow(for: note)
        let controller = try XCTUnwrap(desk.windowControllers[note.id])
        keyWindow = controller.window
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(controller.bufferedNote.aliases, ["Shopping"])

        // Auto-height.
        controller.visibleScreenFrames = { [window] in [window.frame.insetBy(dx: -800, dy: -400)] }
        controller.fitHeightToText()
        XCTAssertGreaterThan(window.frame.height, 220 as CGFloat)

        // Footer.
        let hover = try XCTUnwrap(window.contentView as? HoverTrackingView)
        hover.onHoverChange?(true)
        XCTAssertTrue(controller.isFooterShown)
        hover.onHoverChange?(false)
        XCTAssertFalse(controller.isFooterShown)

        // Palette.
        for query in ["Float on Top", "Translucent", "Arrange: Cascade", "Show Markdown Source", "Show Markdown Source"] {
            keyWindow = window
            run(query, in: try openPalette())
        }

        // Aliases.
        XCTAssertEqual(NoteSearch.rank(store.loadActive(), query: "shoppng").first?.note.id, note.id)
        desk.showQuickSwitcher(query: "shopping")
        XCTAssertEqual(desk.switcher?.resultCount, 1)
        desk.switcher?.dismiss()
        XCTAssertEqual(WikiLink.resolve("shopping", in: store.loadActive())?.id, note.id)

        _ = desk.flushPendingSaves()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, modified)
    }

    func testTheWelcomeNoteNamesTheShortcutsTheAppHas() throws {
        _ = try openNote()
        let palette = try openPalette()
        let body = WelcomeNote.body

        XCTAssertTrue(body.contains(try command("Float on Top", in: palette).shortcut))
        XCTAssertTrue(body.contains(try command("Show Markdown Source", in: palette).shortcut))
        let actions = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu)
            .flatMap(\.items).first { $0.title == "Actions…" })
        XCTAssertTrue(body.contains(ActionPalette.shortcut(of: actions)))
    }
}
