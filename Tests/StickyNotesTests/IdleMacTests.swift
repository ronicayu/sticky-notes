import XCTest
@testable import StickyNotesKit

/// Two Macs have one vault open. The person types on one; the other shows the same notes and
/// nobody touches it. A Mac where the note was not edited must never write its file: a write
/// from there races the Mac that is being typed on, and iCloud turns the race into
/// "Conflicted copy" blocks. Each store over the same folder stands in for one Mac.
final class IdleMacTests: XCTestCase {
    private var root: URL!
    private var versionsFolder: URL!
    private var clock: ManualClock!
    private var scheduler: TestScheduler!
    private var stores: [NoteStore] = []
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("IdleMac-\(UUID().uuidString)", isDirectory: true)
        versionsFolder = root.appendingPathComponent("versions", isDirectory: true)
        try fm.createDirectory(at: versionsFolder, withIntermediateDirectories: true)
        clock = ManualClock()
        scheduler = TestScheduler(clock: clock)
    }

    override func tearDownWithError() throws {
        stores.forEach { $0.stopWatching() }
        try? fm.removeItem(at: root)
    }

    private func makeMac() -> NoteStore {
        let store = NoteStore(rootURL: root.appendingPathComponent("vault"), clock: clock)
        store.offMain = .inline
        stores.append(store)
        return store
    }

    private func newNote(_ content: String) -> Note {
        var note = Note.makeNew(frame: NSRect(x: 0, y: 0, width: 240, height: 200), now: clock.now())
        note.content = content
        return note
    }

    private func fileURL(of note: Note, in store: NoteStore) throws -> URL {
        try XCTUnwrap(fm.contentsOfDirectory(at: store.activeURL, includingPropertiesForKeys: nil)
            .first { (try? String(contentsOf: $0, encoding: .utf8))?.contains(note.id.uuidString) == true })
    }

    private func version(of note: Note, content: String, savedOn computer: String? = nil) throws -> URL {
        let url = versionsFolder.appendingPathComponent("version-\(UUID().uuidString).md")
        let text = "---\nid: \(note.id.uuidString)\nupdated: 2030-01-01T00:00:00Z\n---\n\(content)\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func snapshotOfFile(_ url: URL) throws -> (bytes: Data, modified: Date) {
        let attributes = try fm.attributesOfItem(atPath: url.path)
        return (try Data(contentsOf: url), try XCTUnwrap(attributes[.modificationDate] as? Date))
    }

    /// The versions iCloud keeps for a file, as a test supplies them; marking one resolved
    /// and removing the rest are counted, and the versions are gone once both were done.
    private final class Versions {
        var urls: [URL]
        var resolved = 0
        var removals = 0
        init(_ urls: [URL]) { self.urls = urls }

        func install(on store: NoteStore) {
            store.conflictVersionsProvider = { [self] _ in
                urls.map { url in .init(url: url, markResolved: { [self] in resolved += 1 }) }
            }
            store.otherVersionsRemover = { [self] _ in
                removals += 1
                urls = []
            }
        }
    }

    func testAnIdleMacWritesNothingWhileTheOtherMacIsTypedOn() throws {
        let macA = makeMac()
        let macB = makeMac()
        var note = newNote("first line")
        macA.save(note)
        note.content = "first line\nsecond line"
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        // Mac B has the note open and is idle.
        XCTAssertEqual(macB.loadActive().map(\.content), ["first line\nsecond line"])

        // iCloud keeps an older save of A and a line from a third writer as conflict versions.
        let versions = Versions([
            try version(of: note, content: "first line"),
            try version(of: note, content: "first line\nline from the laptop")
        ])
        versions.install(on: macB)
        let before = try snapshotOfFile(file)
        let bytesOfTheVersions = try versions.urls.map { try Data(contentsOf: $0) }

        XCTAssertEqual(macB.resolveConflicts(), 1, "the merge is made, in memory")
        macB.handleFileSystemEvent(.all)
        macB.resolveConflictsInBackground(files: [file])
        macB.resolveConflicts()
        clock.advance(by: 120)
        macB.resolveConflicts()

        let after = try snapshotOfFile(file)
        XCTAssertEqual(after.bytes, before.bytes)
        XCTAssertEqual(after.modified, before.modified)
        XCTAssertEqual(versions.resolved, 0, "nothing is marked resolved")
        XCTAssertEqual(versions.removals, 0, "no version is removed")
        XCTAssertEqual(try versions.urls.map { try Data(contentsOf: $0) }, bytesOfTheVersions)
        XCTAssertFalse(macB.isLocallyEdited(id: note.id))
        let shown = try XCTUnwrap(macB.loadNote(id: note.id)).content
        XCTAssertTrue(shown.contains("second line") && shown.contains("line from the laptop"), shown)
    }

    func testTheFirstEditOnTheIdleMacWritesTheMergeOnceAndResolvesTheVersions() throws {
        let macA = makeMac()
        let macB = makeMac()
        let note = newNote("first line\nsecond line")
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        _ = macB.loadActive()
        let versions = Versions([try version(of: note, content: "first line\nsecond line\nline from the laptop")])
        versions.install(on: macB)
        macB.resolveConflicts()
        XCTAssertEqual(versions.resolved, 0)

        // The person types on B: the window shows the merge and saves it with the typing.
        var shown = try XCTUnwrap(macB.loadNote(id: note.id))
        shown.content += "\ntyped on B"
        let fingerprint = try XCTUnwrap(macB.snapshot(id: note.id)).fingerprint
        guard case .saved = macB.save(shown, expecting: fingerprint) else { return XCTFail("the edit was not saved") }

        let written = try String(contentsOf: file, encoding: .utf8)
        for line in ["first line", "second line", "line from the laptop", "typed on B"] {
            XCTAssertEqual(written.components(separatedBy: line).count - 1, 1, "\(line) in: \(written)")
        }
        XCTAssertFalse(written.contains("Conflicted copy"), written)
        XCTAssertTrue(macB.isLocallyEdited(id: note.id))
        XCTAssertEqual(versions.resolved, 1)
        XCTAssertEqual(versions.removals, 1)
        XCTAssertEqual(try XCTUnwrap(macB.loadNote(id: note.id)).content, shown.content)
    }

    func testAWindowOnTheIdleMacShowsTheMergeAndWritesItOnlyWithTheFirstEdit() throws {
        let macA = makeMac()
        let macB = makeMac()
        let note = newNote("first line")
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        let document = NoteDocument(
            note: try XCTUnwrap(macB.loadNote(id: note.id)), repository: macB, scheduler: scheduler, clock: clock)
        let versions = Versions([try version(of: note, content: "first line\nline from the laptop")])
        versions.install(on: macB)
        let before = try snapshotOfFile(file)

        macB.resolveConflicts()
        document.storeDidChange()
        document.blur()
        scheduler.advance(by: 60)
        document.flush()

        XCTAssertEqual(
            document.buffer.content.trimmingCharacters(in: .whitespacesAndNewlines), "first line\nline from the laptop")
        let idle = try snapshotOfFile(file)
        XCTAssertEqual(idle.bytes, before.bytes)
        XCTAssertEqual(idle.modified, before.modified)
        XCTAssertEqual(versions.resolved, 0)

        document.setBody(document.buffer.content + "typed on B")
        scheduler.advance(by: NoteDocument.debounce + 1)

        let written = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(written.contains("line from the laptop") && written.contains("typed on B"), written)
        XCTAssertEqual(versions.resolved, 1)
        XCTAssertEqual(versions.removals, 1)
    }

    func testAMergeThatIsHeldInMemoryGoesWhenTheFileChanges() throws {
        let macA = makeMac()
        let macB = makeMac()
        var note = newNote("first line")
        macA.save(note)
        _ = macB.loadActive()
        let versions = Versions([try version(of: note, content: "first line\nline from the laptop")])
        versions.install(on: macB)
        macB.resolveConflicts()
        XCTAssertTrue(try XCTUnwrap(macB.loadNote(id: note.id)).content.contains("line from the laptop"))

        // Mac A is typed on and iCloud brings the file to B: the held merge no longer applies.
        note.content = "first line\ntyped on A"
        macA.save(note)
        versions.urls = []
        macB.handleFileSystemEvent(.all)

        XCTAssertEqual(try XCTUnwrap(macB.loadNote(id: note.id)).content, "first line\ntyped on A")
    }

    // MARK: - Trash

    func testATrashedFileIsPurgedOnlyOnTheMacThatTrashedIt() throws {
        let macA = makeMac()
        let macB = makeMac()
        let mine = newNote("trashed here")
        let theirs = newNote("trashed on the other Mac")
        macA.save(mine)
        macA.save(theirs)
        // The other Mac's file reaches the trash by sync: this Mac did not put it there.
        let theirFile = try fileURL(of: theirs, in: macA)
        let inTrash = macA.trashURL.appendingPathComponent(theirFile.lastPathComponent)
        try fm.moveItem(at: theirFile, to: inTrash)
        macA.discardActive(mine)
        _ = macB

        let later = clock.now().addingTimeInterval(NoteStore.trashRetention + 3600)
        XCTAssertEqual(macA.purgeExpiredTrash(now: later), 1)

        XCTAssertEqual(macA.loadTrashed().map(\.id), [theirs.id], "only the file this Mac trashed is purged")
    }

    // MARK: - Welcome note

    func testNoWelcomeNoteWhenTheVaultHoldsFilesThatHaveNotDownloaded() throws {
        let store = makeMac()
        // iCloud lists a file that is not on this Mac yet as a hidden placeholder.
        try Data().write(to: store.activeURL.appendingPathComponent(".note.md.icloud"))
        let suite = "IdleMac-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(store.loadActive().isEmpty)
        XCTAssertNil(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.activeURL.path), [".note.md.icloud"])
    }
}
