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
        NoteStore.systemComputerName = "This Mac"
    }

    override func tearDownWithError() throws {
        stores.forEach { $0.stopWatching() }
        try? fm.removeItem(at: root)
    }

    private func makeMac() -> NoteStore {
        let store = NoteStore(
            rootURL: root.appendingPathComponent("vault"), clock: clock, lineage: WriteLineage(), trashLedger: TrashLedger())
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

    private func version(of note: Note, content: String) throws -> URL {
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
        let computer: String?
        init(_ urls: [URL], computer: String? = nil) {
            self.urls = urls
            self.computer = computer
        }

        func install(on store: NoteStore) {
            store.conflictVersionsProvider = { [self] _ in
                urls.map { url in .init(url: url, markResolved: { [self] in resolved += 1 }, savingComputer: computer) }
            }
            store.otherVersionsRemover = { [self] _ in
                removals += 1
                urls = []
            }
        }
    }

    /// The Mac that last wrote the note merges the versions on disk; any other Mac shows the
    /// file as it is and leaves the versions alone, so two Macs never race one merge.
    func testAMacWithNoWritesOfItsOwnLeavesTheFileAndItsVersionsAlone() throws {
        let macA = makeMac()
        let macB = makeMac()
        var note = newNote("first line")
        macA.save(note)
        note.content = "first line\nsecond line"
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        XCTAssertEqual(macB.loadActive().map(\.content), ["first line\nsecond line"])
        let versions = Versions([
            try version(of: note, content: "first line"),
            try version(of: note, content: "first line\nline from the laptop")
        ])
        versions.install(on: macB)
        let before = try snapshotOfFile(file)
        let bytesOfTheVersions = try versions.urls.map { try Data(contentsOf: $0) }

        XCTAssertEqual(macB.resolveConflicts(), 0)
        macB.handleFileSystemEvent(.all)
        macB.resolveConflictsInBackground(files: [file])
        clock.advance(by: 120)
        macB.resolveConflicts()

        let after = try snapshotOfFile(file)
        XCTAssertEqual(after.bytes, before.bytes)
        XCTAssertEqual(after.modified, before.modified)
        XCTAssertEqual(versions.resolved, 0, "nothing is marked resolved")
        XCTAssertEqual(versions.removals, 0, "no version is removed")
        XCTAssertEqual(try versions.urls.map { try Data(contentsOf: $0) }, bytesOfTheVersions)
        XCTAssertEqual(try XCTUnwrap(macB.loadNote(id: note.id)).content, "first line\nsecond line")

        // The Mac that wrote the file does merge them.
        versions.install(on: macA)
        XCTAssertEqual(macA.resolveConflicts(), 1)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("line from the laptop"))
        XCTAssertEqual(versions.resolved, 2)
    }

    func testAFileThatAnotherMacWroteGivesNoAuthorityAfterThisMacSavedItEarlier() throws {
        let macA = makeMac()
        let macB = makeMac()
        var note = newNote("first line")
        macA.save(note)
        note.content = "first line\nwritten on B"
        macB.save(note)
        let file = try fileURL(of: note, in: macA)
        let versions = Versions([try version(of: note, content: "first line\nline from the laptop")])
        versions.install(on: macA)
        let before = try snapshotOfFile(file)

        XCTAssertEqual(macA.resolveConflicts(), 0, "B wrote the file since A's save")

        XCTAssertEqual(try snapshotOfFile(file).bytes, before.bytes)
        XCTAssertEqual(versions.resolved, 0)
        XCTAssertEqual(versions.removals, 0)
    }

    func testAMacKeepsItsAuthorityAfterARelaunchButNotOverAnotherMacsWrite() throws {
        let lineageFile = root.appendingPathComponent("lineage-A.json")
        let first = WriteLineage()
        first.useFile(lineageFile)
        let macA = NoteStore(
            rootURL: root.appendingPathComponent("vault"), clock: clock, lineage: first, trashLedger: TrashLedger())
        macA.offMain = .inline
        stores.append(macA)
        var note = newNote("first line")
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        first.saveNow()

        let relaunchedLineage = WriteLineage()
        relaunchedLineage.useFile(lineageFile)
        let relaunched = NoteStore(
            rootURL: root.appendingPathComponent("vault"), clock: clock,
            lineage: relaunchedLineage, trashLedger: TrashLedger())
        relaunched.offMain = .inline
        stores.append(relaunched)
        let versions = Versions([try version(of: note, content: "first line\nline from the laptop")])
        versions.install(on: relaunched)

        XCTAssertEqual(relaunched.resolveConflicts(), 1, "the file is still the one this Mac wrote")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("line from the laptop"))

        // Another Mac writes after that: the relaunched Mac has no say over its conflicts.
        let macB = makeMac()
        note.content = "first line\nwritten on B"
        macB.save(note)
        let otherVersions = Versions([try version(of: note, content: "first line\nanother line")])
        otherVersions.install(on: relaunched)
        let before = try snapshotOfFile(file)
        XCTAssertEqual(relaunched.resolveConflicts(), 0)
        XCTAssertEqual(try snapshotOfFile(file).bytes, before.bytes)
        XCTAssertEqual(otherVersions.resolved, 0)
    }

    /// The other Mac saved the text this Mac last wrote (a colour change keeps the text), then
    /// rewrote it. That save is no proof that this Mac wrote the file.
    func testASaveOfTheOtherMacThatHoldsThisMacsLastTextGivesNoAuthority() throws {
        let macA = makeMac()
        let macB = makeMac()
        var note = newNote("first line")
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        note.content = "first line\nrewritten on B"
        macB.save(note)
        let versions = Versions([try version(of: note, content: "first line")], computer: "The Laptop")
        versions.install(on: macA)
        let before = try snapshotOfFile(file)

        XCTAssertEqual(macA.resolveConflicts(), 0)

        XCTAssertEqual(try snapshotOfFile(file).bytes, before.bytes)
        XCTAssertEqual(versions.resolved, 0)
    }

    func testASaveOfTheOtherMacThatHoldsThisMacsTextAgainGivesNoAuthorityOverTheFile() throws {
        let macA = makeMac()
        let macB = makeMac()
        var note = newNote("one\ntwo")
        macB.save(note)
        XCTAssertEqual(macA.loadActive().count, 1)
        note.content = "one\nthree"
        macA.save(note)
        XCTAssertEqual(macB.loadActive().map(\.content), ["one\nthree"])
        note.color = .blue
        clock.advance(by: 5)
        macB.save(note)
        let file = try fileURL(of: note, in: macA)
        let versions = Versions([try version(of: note, content: "one\ntwo")], computer: "The Laptop")
        versions.install(on: macA)
        let before = try snapshotOfFile(file)

        XCTAssertEqual(macA.resolveConflicts(), 0)
        macA.resolveConflictsInBackground(files: [file])

        XCTAssertEqual(try snapshotOfFile(file).bytes, before.bytes, "the idle Mac wrote the file")
        XCTAssertEqual(versions.resolved, 0)
        XCTAssertEqual(versions.removals, 0)
    }

    func testACommandThatCouldNotWriteTheMergeKeepsTheMarkAndItsRetryIsTheCommandAgain() throws {
        let macA = makeMac()
        let macB = NoteStore(
            rootURL: root.appendingPathComponent("vault"), clock: clock, scheduler: scheduler, lineage: WriteLineage(),
            trashLedger: TrashLedger())
        macB.offMain = .inline
        stores.append(macB)
        let note = newNote("first line")
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        XCTAssertEqual(macB.loadActive().count, 1)
        let versions = Versions([try version(of: note, content: "first line\nfrom the laptop")], computer: "The Laptop")
        versions.install(on: macB)
        macB.resolveConflictsInBackground()
        XCTAssertTrue(macB.hasOtherVersions(id: note.id))
        let folder = file.deletingLastPathComponent()
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        XCTAssertFalse(macB.mergeOtherVersions(id: note.id))
        XCTAssertTrue(macB.hasOtherVersions(id: note.id), "the mark went although nothing was written")
        XCTAssertEqual(versions.resolved, 0)

        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        scheduler.advance(by: 4 * NoteDocument.retryDelay)

        XCTAssertEqual(versions.resolved, 1, "the retry was not the person's command")
        XCTAssertFalse(macB.hasOtherVersions(id: note.id))
    }

    func testASaveOfThisMacThatHoldsItsLastTextKeepsTheAuthority() throws {
        let macA = makeMac()
        let macB = makeMac()
        var note = newNote("first line")
        macA.save(note)
        note.content = "first line\nrewritten on B"
        macB.save(note)
        let versions = Versions([try version(of: note, content: "first line")], computer: "This Mac")
        versions.install(on: macA)

        macA.resolveConflicts()

        XCTAssertEqual(versions.resolved, 1)
    }

    /// The window of an idle Mac has the caret in the note while the other Mac types. Losing
    /// the key takes the other Mac's text in; that must not write it back.
    func testAnIdleMacWhoseWindowHasTheCaretWritesNothingWhenItLosesTheKey() throws {
        let macA = makeMac()
        let macB = makeMac()
        var note = newNote("first line")
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        let document = NoteDocument(
            note: try XCTUnwrap(macB.loadNote(id: note.id)), repository: macB, scheduler: scheduler, clock: clock)
        document.isEditing = { true }

        note.content = "first line\ntyped on A"
        macA.save(note)
        document.storeDidChange()
        XCTAssertNotNil(document.pendingExternal, "held while the caret is in the note")
        let before = try snapshotOfFile(file)

        document.isEditing = { false }
        _ = document.blur()
        scheduler.advance(by: 60)
        document.flush()

        XCTAssertEqual(document.buffer.content, "first line\ntyped on A")
        let after = try snapshotOfFile(file)
        XCTAssertEqual(after.bytes, before.bytes)
        XCTAssertEqual(after.modified, before.modified)
        XCTAssertFalse(macB.lineage.history(for: NoteStore.lineageKey(file)).entries.contains {
            $0.full == NoteStore.contentHash(try! XCTUnwrap(macB.loadNote(id: note.id)))
        }, "no write of B is recorded")

        // Nor does it gain authority over a conflict of that file.
        let versions = Versions([try version(of: note, content: "first line\nline from the laptop")])
        versions.install(on: macB)
        XCTAssertEqual(macB.resolveConflicts(), 0)
        XCTAssertEqual(try snapshotOfFile(file).bytes, before.bytes)
        XCTAssertEqual(versions.resolved, 0)
    }

    func testTheFirstEditOnAnIdleMacIsAWriteOfItsOwn() throws {
        let macA = makeMac()
        let macB = makeMac()
        let note = newNote("first line")
        macA.save(note)
        let file = try fileURL(of: note, in: macA)
        let document = NoteDocument(
            note: try XCTUnwrap(macB.loadNote(id: note.id)), repository: macB, scheduler: scheduler, clock: clock)

        document.setBody("first line\ntyped on B")
        scheduler.advance(by: NoteDocument.debounce + 1)

        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("typed on B"))
        let versions = Versions([try version(of: note, content: "first line\nline from the laptop")])
        versions.install(on: macB)
        XCTAssertEqual(macB.resolveConflicts(), 1, "B wrote the file now")
    }

    // MARK: - Trash

    func testATrashedFileIsPurgedOnlyOnTheMacThatTrashedIt() throws {
        let macA = makeMac()
        let macB = makeMac()
        let mine = newNote("trashed here")
        let theirs = newNote("trashed on the other Mac")
        macA.save(mine)
        macB.save(theirs)
        macA.discardActive(mine)
        macB.discardActive(theirs)

        let later = clock.now().addingTimeInterval(NoteStore.trashRetention + 3600)
        XCTAssertEqual(macA.purgeExpiredTrash(now: later), 1)

        XCTAssertEqual(macA.loadTrashed().map(\.id), [theirs.id], "only the file this Mac trashed is purged")
    }

    func testARestoredNoteIsNoLongerInTheLedger() throws {
        let store = makeMac()
        let note = newNote("kept")
        store.save(note)
        store.discardActive(note)
        let trashed = try XCTUnwrap(store.loadTrashed().first)
        let file = try XCTUnwrap(fm.contentsOfDirectory(at: store.trashURL, includingPropertiesForKeys: nil).first)
        XCTAssertTrue(store.trashLedger.contains(file))

        store.restoreFromTrash(trashed)

        XCTAssertFalse(store.trashLedger.contains(file))
    }

    func testTheTrashLedgerSurvivesARelaunch() throws {
        let file = root.appendingPathComponent("trash-ledger.json")
        let trashed = root.appendingPathComponent("vault/.trash/a.md")
        let ledger = TrashLedger()
        ledger.useFile(file)
        ledger.record(trashed)

        let relaunched = TrashLedger()
        relaunched.useFile(file)
        XCTAssertTrue(relaunched.contains(trashed))
        relaunched.forget(trashed)

        let again = TrashLedger()
        again.useFile(file)
        XCTAssertFalse(again.contains(trashed))
    }

    // MARK: - Welcome note

    func testNoWelcomeNoteWhenTheVaultHoldsFilesThatHaveNotDownloaded() throws {
        let store = makeMac()
        // iCloud lists a file that is not on this Mac yet as a hidden placeholder.
        try Data().write(to: store.activeURL.appendingPathComponent(".note.md.icloud"))
        let suite = root.appendingPathComponent("defaults").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(store.loadActive().isEmpty)
        XCTAssertNil(WelcomeNote.makeIfNeeded(store: store, defaults: defaults))

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.activeURL.path), [".note.md.icloud"])
    }
}
