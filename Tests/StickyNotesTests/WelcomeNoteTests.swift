import KeyboardShortcuts
import XCTest
@testable import StickyNotesKit

final class WelcomeNoteTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WelcomeNoteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // A real suite, so the "only ever once" flag is genuinely exercised
        // without touching the developer's own preferences.
        suiteName = root.appendingPathComponent("defaults").path
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeStore() -> NoteStore {
        NoteStore(rootURL: root)
    }

    private func makeNote() -> Note {
        Note(
            id: UUID(), title: "existing", content: "x",
            width: 240, height: 200, color: .yellow, labels: [],
            createdAt: Date(), updatedAt: Date()
        )
    }

    /// What is on disk and what the store last failed at, for the message of a
    /// failed assertion, so a failure on another machine names its cause.
    private func diagnostics(_ store: NoteStore) -> String {
        let paths = (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String]) ?? []
        return "files: \(paths.sorted()); last failure: \(String(describing: store.lastFailure))"
    }

    func testAFreshInstallGetsAWelcomeNote() throws {
        let store = makeStore()
        let note = try XCTUnwrap(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))
        XCTAssertEqual(note.title, "Welcome")
        XCTAssertEqual(store.loadActive().count, 1, "the note should be saved, not just returned")
    }

    func testTheWelcomeNoteIdIsKeptForItsChecklistOnlyWhenOneWasMade() throws {
        let note = try XCTUnwrap(WelcomeNote.makeIfNeeded(store: makeStore(), defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: WelcomeNote.noteIDKey), note.id.uuidString)

        let other = try XCTUnwrap(UserDefaults(suiteName: suiteName + "-other"))
        defer { other.removePersistentDomain(forName: suiteName + "-other") }
        let store = makeStore()
        store.save(makeNote())
        XCTAssertNil(WelcomeNote.makeIfNeeded(store: store, defaults: other))
        XCTAssertNil(other.string(forKey: WelcomeNote.noteIDKey))
    }

    func testTheWelcomeNoteIsOnlyEverCreatedOnce() {
        let store = makeStore()
        XCTAssertNotNil(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))
        XCTAssertNil(WelcomeNote.makeIfNeeded(store: store, defaults: defaults),
                     "a second launch should not create another")
        XCTAssertEqual(store.loadActive().count, 1, diagnostics(store))
    }

    /// Deleting it is a normal thing to do; it must not come back.
    func testDeletingTheWelcomeNoteDoesNotBringItBack() throws {
        let store = makeStore()
        let note = try XCTUnwrap(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))
        store.discardActive(note)

        XCTAssertNil(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))
        XCTAssertTrue(store.loadActive().isEmpty)
    }

    /// Someone upgrading from an older build already has notes — dropping a
    /// welcome note on their desk would just be noise.
    func testAnExistingLibraryGetsNoWelcomeNote() {
        let store = makeStore()
        store.save(makeNote())
        XCTAssertNil(WelcomeNote.makeIfNeeded(store: store, defaults: defaults), diagnostics(store))
        XCTAssertEqual(store.loadActive().count, 1, diagnostics(store))
    }

    func testAnArchiveOnlyLibraryAlsoCountsAsExisting() {
        let store = makeStore()
        let note = makeNote()
        store.save(note)
        store.archive(note)

        XCTAssertNil(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))
        XCTAssertTrue(store.loadActive().isEmpty, "no welcome note should have been created")
    }

    func testTheWelcomeNoteIsAnOrdinaryEditableNote() throws {
        let store = makeStore()
        let note = try XCTUnwrap(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))

        var edited = try XCTUnwrap(store.loadActive().first, diagnostics(store))
        edited.content = "I made this mine"
        store.save(edited)

        XCTAssertEqual(store.loadActive().first?.content, "I made this mine")
        XCTAssertEqual(store.loadActive().first?.id, note.id)
    }

    func testTheWelcomeNoteHasTasksToTickOff() throws {
        let progress = try XCTUnwrap(MarkdownEditing.checkboxProgress(in: WelcomeNote.body))
        XCTAssertGreaterThan(progress.total, 0)
        XCTAssertEqual(progress.done, 0, "nothing should start already ticked")
    }

    /// The note teaches shortcuts, so it must not teach the wrong ones. It
    /// now renders the live bindings, so this compares against exactly what
    /// the app registers rather than against a chord spelled out by hand.
    @MainActor
    func testTheAdvertisedShortcutsAreTheOnesTheAppRegisters() throws {
        let body = WelcomeNote.body
        let newNote = try XCTUnwrap(HotkeyAdvice.describe(.newNote))
        let find = try XCTUnwrap(HotkeyAdvice.describe(.quickSwitcher))
        XCTAssertTrue(body.contains(newNote), "new-note shortcut missing, got: \(body)")
        XCTAssertTrue(body.contains(find), "find-note shortcut missing, got: \(body)")
        XCTAssertTrue(newNote.contains("S"), "new-note default is \(newNote)")
        XCTAssertTrue(find.contains("F"), "find-note default is \(find)")
    }

    /// A label on the welcome note itself would hide the note the checklist
    /// lives in, so the task sends the label to another note.
    func testTheLabelTaskPutsTheLabelOnAnotherNote() throws {
        let body = WelcomeNote.body
        let task = try XCTUnwrap(WelcomeNote.taskLine(for: .hideLabel, in: body))
        let line = (body as NSString).substring(with: task.line)
        XCTAssertTrue(line.contains("#label` on a new note"), line)
    }

    func testTheWelcomeNoteOpensOnScreen() throws {
        let store = makeStore()
        let note = try XCTUnwrap(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))
        XCTAssertGreaterThan(note.width, 0)
        XCTAssertGreaterThan(note.height, 0)
    }
}
