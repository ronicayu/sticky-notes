import XCTest
@testable import StickyNotesKit

/// Today's daily note with no window: a real `DailyDocument` over real files in
/// a temp vault, with time moved by hand. Nothing here waits for a run loop or
/// for midnight.
///
/// The rule several of these pin down is *when the file gets created*: a person
/// asking for today's note creates it, the clock never does. Creating it on the
/// rollover is what let two Macs collide, since that timer fires at the same
/// wall-clock second on every machine, so both wrote the same new path and
/// iCloud kept both, renaming one `<name> 2.md`.
final class DailyDocumentTests: XCTestCase {
    private var vault: URL!
    private var isolated: IsolatedSettings!
    private var clock: ManualClock!
    private var scheduler: TestScheduler!
    private var settings: Settings { isolated.settings }

    private let pattern = "Daily/{YYYY}-{MM}-{DD}.md"
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        WriteLineage.shared.reset()
        NoteStore.systemComputerName = "This Mac"
        isolated = IsolatedSettings()
        clock = ManualClock()
        scheduler = TestScheduler(clock: clock)
        vault = FileManager.default.temporaryDirectory
            .appendingPathComponent("DailyDocument-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        settings.obsidianVaultPath = vault.path
        settings.dailyNotesPattern = pattern
        settings.dailyTemplatePath = nil
    }

    override func tearDownWithError() throws {
        isolated.tearDown()
        WriteLineage.shared.reset()
        try? FileManager.default.removeItem(at: vault)
    }

    // MARK: - Harness

    private func makeDocument() -> DailyDocument {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        document.load()
        return document
    }

    private func url(daysFromNow days: Int = 0) throws -> URL {
        try XCTUnwrap(DailyNote.resolvedURL(for: clock.now().addingTimeInterval(Double(days) * day), settings: settings))
    }

    private func exists(daysFromNow days: Int = 0) throws -> Bool {
        FileManager.default.fileExists(atPath: try url(daysFromNow: days).path)
    }

    private func text(daysFromNow days: Int = 0) throws -> String {
        try String(contentsOf: url(daysFromNow: days), encoding: .utf8)
    }

    /// A file this Mac wrote: the lineage knows it, so this Mac has authority over its conflicts.
    private func write(_ body: String, daysFromNow days: Int = 0) throws {
        try writeForeign(body, daysFromNow: days)
        let file = try url(daysFromNow: days)
        WriteLineage.shared.record(
            body: body, at: clock.now(), bytes: Fingerprint(of: try Data(contentsOf: file)), for: NoteStore.lineageKey(file))
    }

    /// A file another Mac wrote: this Mac's lineage has never seen it.
    private func writeForeign(_ body: String, daysFromNow days: Int = 0) throws {
        let file = try url(daysFromNow: days)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: file, atomically: true, encoding: .utf8)
    }

    @discardableResult
    private func configureTemplate(_ body: String) throws -> URL {
        let template = vault.appendingPathComponent("Template.md")
        try body.write(to: template, atomically: true, encoding: .utf8)
        settings.dailyTemplatePath = template.path
        return template
    }

    /// Bytes that are not UTF-8: the file exists, and cannot be read.
    private func makeUnreadable(daysFromNow days: Int = 0) throws {
        let file = try url(daysFromNow: days)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xff, 0xfe, 0xfd]).write(to: file)
    }

    private func lockDailyFolder() throws {
        let folder = try url().deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }
    }

    private func unlockDailyFolder() throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: try url().deletingLastPathComponent().path
        )
    }

    // MARK: - Nothing the clock does creates the file

    /// Resolving today's note, at launch, at the rollover, on wake, seeds the
    /// buffer and stops there. On a Mac nobody is typing at, the file never appears.
    /// (Regress scenario: cbbec66, the clock created the daily file on both Macs.)
    func testResolvingTodaysNoteDoesNotCreateIt() throws {
        try configureTemplate("## Today\n\n- [ ] ")
        let document = makeDocument()

        XCTAssertEqual(document.body, "## Today\n\n- [ ] ", "the template still seeds the buffer")
        XCTAssertFalse(try exists(), "the template must not reach disk before the user types")
    }

    func testResolvingTodaysNoteWithNoTemplateCreatesNothingEither() throws {
        _ = makeDocument()
        XCTAssertFalse(try exists())
    }

    /// (Regress scenario: cbbec66.) A Mac that sits through midnight with nobody
    /// typing must not write tomorrow's file, by timer or on wake.
    func testMidnightAndWakeNeverCreateTheNewDaysFile() throws {
        try configureTemplate("## Today\n\n- [ ] ")
        let document = makeDocument()
        document.startRollover()
        var fileChanges = 0
        document.onFileChanged = { fileChanges += 1 }

        scheduler.advance(by: day)

        XCTAssertEqual(document.day, Calendar.current.startOfDay(for: clock.now()), "did not roll over")
        XCTAssertEqual(document.body, "## Today\n\n- [ ] ")
        XCTAssertFalse(try exists(daysFromNow: -1), "the clock created yesterday's file")
        XCTAssertFalse(try exists(), "the clock created the new day's file")

        clock.advance(by: day)
        document.wakeDidHappen()
        XCTAssertFalse(try exists())
        XCTAssertEqual(fileChanges, 2, "the watcher was not told the file moved")
    }

    func testTheFirstKeystrokeCreatesTodaysFile() throws {
        try configureTemplate("## Today\n\n")
        let document = makeDocument()
        document.setBody("## Today\n\nbought milk")
        scheduler.advance(by: 0.6)

        XCTAssertEqual(try text(), "## Today\n\nbought milk", "the seeded template is written along with what was typed")
    }

    /// The rollover flushes the outgoing day before swapping. A day the user
    /// never touched has nothing to flush, and writing the untouched template
    /// there would put the collision back, one day late.
    func testFlushingAnUntouchedTemplateWritesNothing() throws {
        try configureTemplate("## Today\n\n- [ ] ")
        let document = makeDocument()

        XCTAssertTrue(document.flush())
        document.patternDidChange()

        XCTAssertFalse(try exists(), "an untouched buffer must not create the file")
    }

    // MARK: - Existing files

    func testAnExistingFileIsLoadedRatherThanReseeded() throws {
        try configureTemplate("## Today\n\n- [ ] ")
        try write("written on the other Mac")

        let document = makeDocument()

        XCTAssertEqual(document.body, "written on the other Mac")
        XCTAssertEqual(try text(), "written on the other Mac")
    }

    /// Reseeding from a newly configured template is a write to an established
    /// path, so it does not race, but only when the file is there.
    func testChangingTheTemplateRewritesAnExistingEmptyFileButCreatesNone() throws {
        try write("")
        let document = makeDocument()
        try configureTemplate("## Today\n\n")

        document.templateDidChange()

        XCTAssertEqual(try text(), "## Today\n\n")
    }

    func testChangingTheTemplateDoesNotCreateAMissingFile() throws {
        let document = makeDocument()
        try configureTemplate("## Today\n\n")
        document.templateDidChange()

        XCTAssertEqual(document.body, "## Today\n\n", "the buffer still picks it up")
        XCTAssertFalse(try exists())
    }

    func testAFolderOfDuplicatesIsFoldedIntoTheNoteOnLoad() throws {
        try write("first line")
        let file = try url()
        let duplicate = file.deletingLastPathComponent()
            .appendingPathComponent(file.deletingPathExtension().lastPathComponent + " 2.md")
        try "first line\nadded on the other Mac".write(to: duplicate, atomically: true, encoding: .utf8)
        // The sweep moves the duplicate to the Trash, which may not exist in a
        // sandbox; the text reaching the note is what is checked.
        let document = makeDocument()

        XCTAssertTrue(document.body.contains("added on the other Mac"), document.body)
    }

    // MARK: - Creating on an explicit open

    /// The counterpart: asking for today's note is a reason to create it, so it
    /// lands in Obsidian whether or not anything gets typed.
    func testOpeningTodaysNoteOnPurposeCreatesItFromTheTemplate() throws {
        try configureTemplate("## Today\n\n- [ ] ")
        let document = makeDocument()
        XCTAssertFalse(try exists(), "not until asked")

        document.createTodaysFileIfMissing()

        XCTAssertEqual(try text(), "## Today\n\n- [ ] ")
        XCTAssertEqual(document.body, "## Today\n\n- [ ] ")
    }

    func testOpeningTodaysNoteWithNoTemplateCreatesAnEmptyOne() throws {
        let document = makeDocument()
        document.createTodaysFileIfMissing()

        XCTAssertEqual(try text(), "")
    }

    func testOpeningTodaysNoteLeavesAnExistingOneAlone() throws {
        try configureTemplate("## Today\n\n- [ ] ")
        try write("written on the other Mac")

        let document = makeDocument()
        document.createTodaysFileIfMissing()

        XCTAssertEqual(try text(), "written on the other Mac")
    }

    /// iCloud hides an evicted note behind a `.<name>.icloud` stub, so the note
    /// is entirely real and still fails `fileExists`. Creating it here would put
    /// an empty file on top of it.
    func testOpeningTodaysNoteWaitsWhileItIsStillComingDownFromICloud() throws {
        let file = try url()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).icloud"))

        let document = makeDocument()
        document.createTodaysFileIfMissing()

        XCTAssertFalse(try exists(), "never write over a note that is only undownloaded")
    }

    func testOpeningTodaysNoteTwiceKeepsWhatWasTyped() throws {
        let document = makeDocument()
        document.createTodaysFileIfMissing()
        document.setBody("bought milk")
        document.flush()

        document.createTodaysFileIfMissing()

        XCTAssertEqual(try text(), "bought milk")
    }

    // MARK: - Rollover

    func testTheOldDayIsSavedBeforeTheNewDayIsLoaded() throws {
        let document = makeDocument()
        document.startRollover()
        document.setBody("typed just before midnight")
        try write("from the other Mac", daysFromNow: 1)

        scheduler.advance(by: day)

        XCTAssertEqual(try text(daysFromNow: -1), "typed just before midnight")
        XCTAssertEqual(document.body, "from the other Mac")
        XCTAssertFalse(document.hasUnsavedEdits)
    }

    func testAWakeAfterSleepingThroughMidnightRollsOver() throws {
        let document = makeDocument()
        let before = document.day
        clock.advance(by: day)

        document.wakeDidHappen()

        XCTAssertNotEqual(document.day, before)
    }

    func testRollingOverWithinTheSameDayChangesNothing() throws {
        let document = makeDocument()
        document.setBody("keep")
        clock.advance(by: 60)

        guard case .unchanged = document.rolloverIfNeeded(now: clock.now()) else { return XCTFail("rolled over") }
        XCTAssertEqual(document.body, "keep")
        XCTAssertTrue(document.hasUnsavedEdits)
    }

    /// A save that fails at midnight used to be followed by a reload that
    /// replaced the buffer with the new day's file, so the text existed nowhere.
    /// (Model finding R15.)
    func testAFailedSaveAtMidnightKeepsTheTextAndRetries() throws {
        let document = makeDocument()
        document.startRollover()
        document.createTodaysFileIfMissing()
        document.setBody("typed before the disk filled up")
        try lockDailyFolder()
        let oldDay = document.day

        clock.advance(by: day)
        guard case .blocked = document.rolloverIfNeeded(now: clock.now()) else { return XCTFail("rolled over anyway") }

        XCTAssertEqual(document.body, "typed before the disk filled up", "the buffer was replaced")
        XCTAssertEqual(document.day, oldDay)
        XCTAssertTrue(document.hasUnsavedEdits)

        try unlockDailyFolder()
        scheduler.advance(by: NoteDocument.retryDelay + 0.1)

        XCTAssertEqual(try text(daysFromNow: -1), "typed before the disk filled up")
        XCTAssertNotEqual(document.day, oldDay, "never rolled over once the write worked")
        XCTAssertFalse(document.hasUnsavedEdits)
    }

    func testChangingThePatternWhenTheTextCannotBeKeptStaysOnTheOldFile() throws {
        let document = makeDocument()
        document.createTodaysFileIfMissing()
        document.setBody("cannot be written or recovered")
        try lockDailyFolder()
        let dailyFolder = try url().deletingLastPathComponent()
        let oldURL = document.url
        var fileChanges = 0
        document.onFileChanged = { fileChanges += 1 }
        document.saveRecovery = { _, _ in false }

        settings.dailyNotesPattern = "Elsewhere/{YYYY}-{MM}-{DD}.md"
        document.patternDidChange()

        XCTAssertEqual(document.body, "cannot be written or recovered", "the buffer was replaced")
        XCTAssertEqual(document.url, oldURL)
        XCTAssertTrue(document.hasUnsavedEdits)
        XCTAssertEqual(fileChanges, 0)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dailyFolder.path)
        scheduler.advance(by: NoteDocument.retryDelay + 0.1)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(oldURL), encoding: .utf8), "cannot be written or recovered")
    }

    /// While the write keeps failing, every midnight finds the document still
    /// blocked; the timers must not pile up.
    func testRepeatedMidnightsWhileBlockedDoNotArmMoreTimers() throws {
        let document = makeDocument()
        document.startRollover()
        document.createTodaysFileIfMissing()
        document.setBody("stuck")
        try lockDailyFolder()

        clock.advance(by: day)
        document.wakeDidHappen()
        let armed = scheduler.pendingCount
        clock.advance(by: day)
        document.wakeDidHappen()
        document.wakeDidHappen()

        XCTAssertEqual(scheduler.pendingCount, armed)
        XCTAssertLessThanOrEqual(armed, 3)
        XCTAssertEqual(document.body, "stuck")
    }

    func testChangingThePatternWithTextThatCannotBeSavedOffersItForRecovery() throws {
        let document = makeDocument()
        document.createTodaysFileIfMissing()
        document.setBody("cannot be written")
        try lockDailyFolder()
        var recovered: [String] = []
        document.saveRecovery = { body, _ in recovered.append(body); return true }

        settings.dailyNotesPattern = "Elsewhere/{YYYY}-{MM}-{DD}.md"
        document.patternDidChange()

        XCTAssertEqual(recovered, ["cannot be written"])
    }

    // MARK: - Outside edits

    func testAnOutsideEditReachesAnIdleDailyNote() throws {
        try write("one")
        let document = makeDocument()
        var replaced = 0
        document.onBodyReplaced = { replaced += 1 }

        try write("one\ntwo")
        document.storeDidChange()

        XCTAssertEqual(document.body, "one\ntwo")
        XCTAssertEqual(replaced, 1)
    }

    /// The daily copy used to apply the file over an unsaved buffer whenever the
    /// window was not key, so grabbing the title bar mid-sentence and a sync
    /// arriving threw the typing away. (Model finding F7; regress scenario
    /// 6cbd1f0 in the daily copy.)
    func testADailyNoteChangeDoesNotDiscardUnsavedTyping() throws {
        try write("one")
        let document = makeDocument()
        document.isEditing = { false }
        document.setBody("one plus mine")

        try write("one\nfrom the other Mac")
        document.storeDidChange()

        XCTAssertEqual(document.body, "one plus mine", "unsaved typing was replaced by the file")
        XCTAssertEqual(document.pendingExternalBody, "one\nfrom the other Mac")
        document.flush()
        let saved = try text()
        XCTAssertTrue(saved.contains("one plus mine") && saved.contains("from the other Mac"), saved)
    }

    func testAnOutsideEditIsHeldBackUnderACaretEvenWhenNothingIsUnsaved() throws {
        try write("one")
        let document = makeDocument()
        document.isEditing = { true }

        try write("one\ntwo")
        document.storeDidChange()

        XCTAssertEqual(document.body, "one")
        XCTAssertNotNil(document.pendingExternalBody)
    }

    func testTwoOutsideEditsInARowBothReachAnIdleDailyNote() throws {
        try write("one")
        let document = makeDocument()
        document.setBody("one\ntyped")
        document.flush()

        try write("one\ntyped\nfirst")
        document.storeDidChange()
        try write("one\ntyped\nfirst\nsecond")
        document.storeDidChange()

        XCTAssertEqual(document.body, "one\ntyped\nfirst\nsecond", "the second outside edit was held back")
    }

    func testTheOwnSaveEchoIsNotMergedAsAnOutsideEdit() throws {
        try write("one")
        let document = makeDocument()
        document.setBody("hello world")
        document.flush()
        document.setBody("hello wrld")
        document.storeDidChange()
        document.flush()

        XCTAssertEqual(try text(), "hello wrld")
    }

    func testLosingFocusMergesAHeldBackEditAndSavesIt() throws {
        try write("one")
        let document = makeDocument()
        document.setBody("one plus mine")
        try write("one\nfrom the other Mac")
        document.storeDidChange()

        document.blur()

        let saved = try text()
        XCTAssertTrue(saved.contains("one plus mine") && saved.contains("from the other Mac"), saved)
        XCTAssertNil(document.pendingExternalBody)
    }

    /// The note was created empty on purpose and the caret is in it; the other
    /// Mac's text arrives. The old rule took the outside text as it was. A merge
    /// would append it under a "Conflicted copy" divider.
    func testAnOutsideEditIntoAnEmptyNoteIsTakenWithoutADivider() throws {
        let document = makeDocument()
        document.createTodaysFileIfMissing()
        document.isEditing = { true }

        try write("call mom")
        document.storeDidChange()
        XCTAssertNotNil(document.pendingExternalBody)
        document.blur()

        XCTAssertEqual(try text(), "call mom")
        XCTAssertEqual(document.body, "call mom")
    }

    func testAnOutsideEditIntoAnEmptyUnsavedBufferIsTakenWithoutADivider() throws {
        try write("one")
        let document = makeDocument()
        document.setBody("")

        try write("from the other Mac")
        document.storeDidChange()
        document.flush()

        XCTAssertEqual(try text(), "from the other Mac")
    }

    // MARK: - Template changes against a file that has text

    func testChangingTheTemplateNeverWritesOverTextTheWatcherHasNotReported() throws {
        try write("")
        let document = makeDocument()
        try write("written a moment ago on the other Mac")
        try configureTemplate("## Today\n\n")

        document.templateDidChange()

        XCTAssertEqual(try text(), "written a moment ago on the other Mac")
        XCTAssertEqual(document.body, "written a moment ago on the other Mac")
    }

    func testChangingTheTemplateKeepsAHeldBackOutsideEdit() throws {
        try write("")
        let document = makeDocument()
        document.isEditing = { true }
        try write("held back text")
        document.storeDidChange()
        try configureTemplate("## Today\n\n")

        document.templateDidChange()

        XCTAssertEqual(try text(), "held back text", "the template was written over the held-back edit")
        XCTAssertEqual(document.pendingExternalBody, "held back text")
    }

    // MARK: - Time zones

    func testAChangeOfTimeZoneWhileRunningMovesTheDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 14 * 3600)!
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler, calendar: { calendar })
        document.offMain = .inline
        document.load()
        let before = document.day

        calendar.timeZone = TimeZone(secondsFromGMT: -12 * 3600)!
        guard case .rolled = document.rolloverIfNeeded(now: clock.now()) else { return XCTFail("the day did not move") }

        XCTAssertEqual(document.day, calendar.startOfDay(for: clock.now()))
        XCTAssertNotEqual(document.day, before)
    }

    // MARK: - A note that cannot be read yet

    /// The "waiting for today's note" placeholder accepted typing, saving was
    /// suspended, and the download replaced what was typed. The document now
    /// refuses the text. (Model finding F10.)
    func testTypingWhileTodaysNoteDownloadsIsNotLost() throws {
        try makeUnreadable()
        let document = makeDocument()
        XCTAssertTrue(document.isUnavailable)

        document.setBody("typed into the placeholder")
        scheduler.advance(by: 1)

        XCTAssertEqual(document.body, "", "typing was accepted while the note could not be read")
        XCTAssertFalse(document.hasUnsavedEdits)
        XCTAssertEqual(try Data(contentsOf: url()), Data([0xff, 0xfe, 0xfd]), "the unreadable file was written over")
    }

    func testTheNoteAppearsWhenItsDownloadArrivesThroughTheWatcher() throws {
        try makeUnreadable()
        let document = makeDocument()
        var replaced = 0
        document.onBodyReplaced = { replaced += 1 }

        document.storeDidChange()
        XCTAssertTrue(document.isUnavailable, "a read that still fails must not blank the note")

        try write("the real note")
        document.storeDidChange()

        XCTAssertFalse(document.isUnavailable)
        XCTAssertEqual(document.body, "the real note")
        XCTAssertEqual(replaced, 1)
    }

    func testTheNoteIsRetriedOnItsOwnWhenNoFileEventReportsTheDownload() throws {
        try makeUnreadable()
        let document = makeDocument()
        try write("the real note")

        scheduler.advance(by: DailyDocument.unavailableRetryDelay + 0.1)

        XCTAssertFalse(document.isUnavailable)
        XCTAssertEqual(document.body, "the real note")
    }

    /// A note that is only undownloaded is not a missing one: seeding the
    /// template over it, on launch or at the rollover, would replace real text.
    /// (Regress scenario: stub-as-missing, an unreadable file seeded with the template.)
    func testAnUndownloadedNoteIsNeverSeededWithTheTemplate() throws {
        try configureTemplate("## Today\n\n")
        let file = try url()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stub = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).icloud")
        try Data().write(to: stub)

        let document = makeDocument()
        XCTAssertTrue(document.isUnavailable)
        XCTAssertEqual(document.body, "", "the template was shown in place of a note that is only undownloaded")

        document.setBody("typed anyway")
        document.createTodaysFileIfMissing()
        document.flush()
        scheduler.advance(by: 1)

        XCTAssertFalse(try exists(), "a file was written over the undownloaded note")
    }

    func testRollingOntoAnUndownloadedDayDoesNotSeedItEither() throws {
        try configureTemplate("## Today\n\n")
        let document = makeDocument()
        let tomorrow = try url(daysFromNow: 1)
        try FileManager.default.createDirectory(at: tomorrow.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: tomorrow.deletingLastPathComponent().appendingPathComponent(".\(tomorrow.lastPathComponent).icloud"))

        clock.advance(by: day)
        document.wakeDidHappen()

        XCTAssertTrue(document.isUnavailable)
        XCTAssertFalse(try exists())
    }

    func testNoVaultMeansNothingIsKeptAndNothingIsWritten() throws {
        settings.obsidianVaultPath = nil
        let document = makeDocument()

        document.setBody("nowhere to go")

        XCTAssertTrue(document.flush())
        XCTAssertNil(document.url)
    }

    // MARK: - Saving

    func testTypingReachesDiskOnlyOnceTheDebounceElapses() throws {
        try write("")
        let document = makeDocument()
        document.setBody("groceries")

        scheduler.advance(by: 0.49)
        XCTAssertEqual(try text(), "", "saved before the debounce elapsed")
        scheduler.advance(by: 0.02)
        XCTAssertEqual(try text(), "groceries")
    }

    func testAFailedSaveIsRetriedAndKeepsTheNoteDirty() throws {
        let document = makeDocument()
        document.createTodaysFileIfMissing()
        try lockDailyFolder()
        document.setBody("on the way to a full disk")

        XCTAssertFalse(document.flush())
        XCTAssertTrue(document.hasUnsavedEdits)

        try unlockDailyFolder()
        scheduler.advance(by: NoteDocument.retryDelay + 0.1)

        XCTAssertEqual(try text(), "on the way to a full disk")
        XCTAssertFalse(document.hasUnsavedEdits)
    }

    // MARK: - Never overwriting a file that was not read

    /// iCloud finished a download the watcher has not reported, then the person's
    /// pause in typing saved over it. (Model finding F8.)
    func testADailySaveDoesNotOverwriteAnUnreportedDownload() throws {
        try write("one")
        let document = makeDocument()
        document.setBody("one\nmine")
        try write("one\nfrom the other Mac")

        scheduler.advance(by: 1)

        let saved = try text()
        XCTAssertTrue(saved.contains("mine") && saved.contains("from the other Mac"), saved)
        XCTAssertEqual(document.body, saved)
        XCTAssertFalse(document.hasUnsavedEdits)
    }

    func testADailySaveOfANewNoteDoesNotOverwriteAFileThatArrivedFirst() throws {
        let document = makeDocument()
        document.setBody("typed on this Mac")
        try write("written on the other Mac")

        scheduler.advance(by: 1)

        let saved = try text()
        XCTAssertTrue(saved.contains("typed on this Mac") && saved.contains("written on the other Mac"), saved)
    }

    func testAnUnreportedOutsideSupersetOfTodaysNoteIsTakenWithoutADivider() throws {
        try write("one")
        let document = makeDocument()
        document.setBody("one\nmine")
        try write("one\nmine\nand more")

        scheduler.advance(by: 1)

        XCTAssertEqual(try text(), "one\nmine\nand more")
    }

    func testClosingTodaysNoteDoesNotOverwriteAnUnreportedOutsideEdit() throws {
        try write("one")
        let document = makeDocument()
        document.setBody("one\nmine")
        try write("one\nfrom the other Mac")

        XCTAssertTrue(document.flush())

        let saved = try text()
        XCTAssertTrue(saved.contains("mine") && saved.contains("from the other Mac"), saved)
    }

    func testOurOwnDailySaveIsNeverMetAsAConflict() throws {
        try write("one")
        let document = makeDocument()
        var replaced = 0
        document.onBodyReplaced = { replaced += 1 }

        for body in ["one a", "one a b", "one a b c"] {
            document.setBody(body)
            scheduler.advance(by: 1)
            document.storeDidChange()
        }

        XCTAssertEqual(try text(), "one a b c")
        XCTAssertEqual(replaced, 0, "our own write came back as an outside edit")
        XCTAssertFalse(document.hasUnsavedEdits)
    }

    func testADailyNoteDeletedUnderTheWindowIsWrittenAgainWithTheTypedText() throws {
        try write("one")
        let document = makeDocument()
        try FileManager.default.removeItem(at: try url())

        document.setBody("one\nstill typing")
        scheduler.advance(by: 1)

        XCTAssertEqual(try text(), "one\nstill typing")
    }

    // MARK: - Conflict versions

    /// A stand-in for an `NSFileVersion`: a real file holding `body`.
    private func conflictVersion(
        _ body: String?, modified: Date? = nil, computer: String? = "This Mac", resolved: @escaping () -> Void = {}
    ) throws -> NoteStore.ConflictVersionHandle {
        let versionURL = vault.appendingPathComponent("version-\(UUID().uuidString).md")
        if let body {
            try body.write(to: versionURL, atomically: true, encoding: .utf8)
            if let modified {
                try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: versionURL.path)
            }
        }
        return .init(url: versionURL, markResolved: resolved, modificationDate: modified, savingComputer: computer)
    }

    private func makeDocument(conflicts: [NoteStore.ConflictVersionHandle]) -> DailyDocument {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        document.conflictVersionsProvider = { _ in conflicts }
        document.otherVersionsRemover = { _ in }
        document.load()
        return document
    }

    /// Two Macs edited today's note inside the sync delay; one Mac's text lives
    /// only in a hidden conflict version. (Model finding F9.)
    func testADailyNoteConflictVersionIsMergedIn() throws {
        try write("from this Mac")
        var resolved = 0
        var removed = false
        let version = try conflictVersion("from the laptop\nsecond line") { resolved += 1 }
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        document.conflictVersionsProvider = { _ in [version] }
        document.otherVersionsRemover = { _ in removed = true }

        document.load()

        XCTAssertTrue(document.body.contains("from this Mac"), document.body)
        XCTAssertTrue(document.body.contains("from the laptop") && document.body.contains("second line"), document.body)
        XCTAssertEqual(try text(), document.body, "the merge must reach the file")
        XCTAssertEqual(resolved, 1)
        XCTAssertTrue(removed)
    }

    func testAConflictVersionThatArrivesWhileTheNoteIsOpenIsMergedOnTheNextChange() throws {
        try write("from this Mac")
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()

        versions = [try conflictVersion("from the laptop")]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertTrue(document.body.contains("from this Mac") && document.body.contains("from the laptop"), document.body)
        XCTAssertEqual(try text(), document.body)
    }

    func testAConflictVersionMergedWhileTypingKeepsTheTypingAndTheVersion() throws {
        try write("from this Mac")
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("from this Mac\nand typing")

        versions = [try conflictVersion("from the laptop")]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        scheduler.advance(by: 1)

        let saved = try text()
        XCTAssertTrue(
            saved.contains("and typing") && saved.contains("from the laptop") && saved.contains("from this Mac"), saved
        )
        XCTAssertEqual(saved.components(separatedBy: "Conflicted copy").count - 1, 1, "nested dividers: \(saved)")
        XCTAssertEqual(saved.components(separatedBy: "and typing").count - 1, 1, "the typing was duplicated: \(saved)")
        XCTAssertEqual(saved.components(separatedBy: "from this Mac").count - 1, 1, "duplicated: \(saved)")
        XCTAssertEqual(document.body, saved)
        XCTAssertFalse(document.hasUnsavedEdits)
    }

    func testABlankDailyFileTakesAConflictVersionWithoutADivider() throws {
        try write("")
        let document = makeDocument(conflicts: [try conflictVersion("from the laptop\nsecond line")])

        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertEqual(document.body.trimmingCharacters(in: .whitespacesAndNewlines), "from the laptop\nsecond line")
        XCTAssertFalse(document.body.contains("Conflicted copy"), document.body)
    }

    /// The merge could not be written (the disk refused), so the version stays and
    /// the merge is tried again on its own, with a growing delay.
    func testAConflictMergeThatCouldNotBeWrittenIsRetried() throws {
        try write("from this Mac")
        var resolved = 0
        var attempts = 0
        var versions: [NoteStore.ConflictVersionHandle] = []
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        document.conflictVersionsProvider = { _ in attempts += 1; return versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        versions = [try conflictVersion("from the laptop") { resolved += 1 }]
        let folder = try url().deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let d = NoteDocument.retryDelay

        attempts = 0
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        XCTAssertEqual(resolved, 0)
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(try text(), "from this Mac", "the write was meant to fail")

        scheduler.advance(by: d - 1)
        XCTAssertEqual(attempts, 1, "retried before the first delay")
        scheduler.advance(by: 1)
        XCTAssertEqual(attempts, 2, "no retry after the first delay")
        scheduler.advance(by: 2 * d - 1)
        XCTAssertEqual(attempts, 2, "the second retry did not wait twice as long")
        scheduler.advance(by: 1)
        XCTAssertEqual(attempts, 3)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        scheduler.advance(by: 4 * d)

        XCTAssertEqual(resolved, 1)
        XCTAssertTrue(try text().contains("from this Mac") && text().contains("from the laptop"))
        XCTAssertEqual(document.body, try text())
    }

    /// iCloud keeps this Mac's earlier saves as conflict versions. While the file
    /// holds our newest save, such a copy holds only text since edited away.
    func testAnOlderOwnDailySaveWithATypoFixedLaterIsDroppedWithNoDivider() throws {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        var resolved = 0
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("teh cat\nsat down")
        scheduler.advance(by: 1)
        let typo = try conflictVersion("teh cat\nsat down") { resolved += 1 }
        document.setBody("the cat\nsat down")
        scheduler.advance(by: 1)

        versions = [typo]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertEqual(try text(), "the cat\nsat down")
        XCTAssertEqual(document.body, "the cat\nsat down")
        XCTAssertFalse(document.body.contains("Conflicted copy"))
        XCTAssertEqual(resolved, 1, "the dropped version must still be marked resolved")
    }

    /// Obsidian put back an older copy of this Mac's own text that the newest text
    /// covers, while iCloud kept another earlier save as a conflict version: the
    /// newest text stands in for the copy, with no divider.
    func testAnOlderOwnDailySaveIsDroppedWhenACoveredEarlierOwnCopyWasPutBack() throws {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        var resolved = 0
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("a line")
        scheduler.advance(by: 1)
        document.setBody("a line\ntypo")
        scheduler.advance(by: 1)
        let older = try conflictVersion("a line\ntypo") { resolved += 1 }
        document.setBody("a line\nsecond line")
        scheduler.advance(by: 1)
        try writeForeign("a line")

        versions = [older]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertEqual(try text(), "a line\nsecond line")
        XCTAssertEqual(document.body, "a line\nsecond line")
        XCTAssertEqual(resolved, 1)
    }

    /// The person deleted a line on this Mac and the other Mac put it back on
    /// purpose: the file equals an earlier write of ours, and the sweep keeps it.
    func testADeliberateRestoreOnTheOtherMacSurvivesTheDailySweep() throws {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        var resolved = 0
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("A\nP")
        scheduler.advance(by: 1)
        let earlier = try conflictVersion("A\nP") { resolved += 1 }
        document.setBody("A")
        scheduler.advance(by: 1)
        try write("A\nP")

        versions = [earlier]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        let saved = try text()
        XCTAssertTrue(saved.contains("P"), "the restored line was written over: \(saved)")
        XCTAssertTrue(document.body.contains("P"), document.body)
        XCTAssertEqual(resolved, 1)
    }

    func testAnotherWritersVersionIsMergedEvenAfterThisMacSavedTheNote() throws {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("the cat\nsat down")
        scheduler.advance(by: 1)

        versions = [try conflictVersion("a line from another Mac")]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertTrue(document.body.contains("the cat") && document.body.contains("a line from another Mac"), document.body)
        XCTAssertEqual(try text(), document.body)
    }

    /// Once another writer's text has replaced the file, this Mac's lineage of it has ended and
    /// the other Mac owns its conflicts: this Mac neither merges its older save nor resolves it.
    func testAnOlderOwnSaveIsLeftAloneOnceAnotherWriterHasReplacedTheFile() throws {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        var resolved = 0
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in XCTFail("removed without authority") }
        document.load()
        document.setBody("morning notes\nlunch plan")
        scheduler.advance(by: 1)
        let older = try conflictVersion("morning notes\nlunch plan") { resolved += 1 }
        try writeForeign("evening notes only")
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        versions = [older]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertEqual(document.body, "evening notes only")
        XCTAssertEqual(try text(), "evening notes only")
        XCTAssertEqual(resolved, 0)
    }

    func testAnUnreadableDailyVersionIsLeftUnresolved() throws {
        try write("current text")
        var resolved: [String] = []
        var removed = false
        let readable = try conflictVersion("from the laptop") { resolved.append("readable") }
        let missing = try conflictVersion(nil) { resolved.append("missing") }
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        document.conflictVersionsProvider = { _ in [readable, missing] }
        document.otherVersionsRemover = { _ in removed = true }

        document.load()

        XCTAssertEqual(resolved, ["readable"])
        XCTAssertFalse(removed, "other versions were removed while one was still unread")
        XCTAssertTrue(document.body.contains("from the laptop"), document.body)
    }

    func testAConflictVersionIsLeftAloneWhileTheNoteItselfCannotBeRead() throws {
        try makeUnreadable()
        var resolved = 0
        let version = try conflictVersion("the only readable copy") { resolved += 1 }

        let document = makeDocument(conflicts: [version])

        XCTAssertTrue(document.isUnavailable)
        XCTAssertEqual(resolved, 0)
    }

    func testAVersionThatAddsNothingChangesNothing() throws {
        try write("one\ntwo")
        var resolved = 0
        let version = try conflictVersion("one") { resolved += 1 }
        let before = try FileManager.default.attributesOfItem(atPath: try url().path)[.modificationDate] as? Date

        let document = makeDocument(conflicts: [version])

        XCTAssertEqual(document.body, "one\ntwo")
        XCTAssertEqual(resolved, 1)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: try url().path)[.modificationDate] as? Date, before)
    }

    func testAConflictVersionIsLeftForLaterWhenTheTypingCannotBeWritten() throws {
        try write("from this Mac")
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        var resolved = 0
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("from this Mac\nand typing")
        try lockDailyFolder()

        versions = [try conflictVersion("from the laptop") { resolved += 1 }]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertEqual(resolved, 0, "merged without the typing")
        XCTAssertEqual(try text(), "from this Mac")
        XCTAssertTrue(document.hasUnsavedEdits)
    }

    func testAVersionsSaveDateDecidesWhichDailyTextLeads() throws {
        try write("current")
        let newer = try conflictVersion("saved later elsewhere")
        let handle = NoteStore.ConflictVersionHandle(
            url: newer.url, markResolved: {}, modificationDate: Date(timeIntervalSince1970: 4_000_000_000)
        )

        let document = makeDocument(conflicts: [handle])

        XCTAssertTrue(document.body.hasPrefix("saved later elsewhere"), document.body)
        XCTAssertTrue(document.body.contains("current"), document.body)
    }

    func testAVersionWithAnOlderSaveDateLeavesTheCurrentTextOnTop() throws {
        try write("current")
        let older = try conflictVersion("saved long ago elsewhere")
        let handle = NoteStore.ConflictVersionHandle(
            url: older.url, markResolved: {}, modificationDate: Date(timeIntervalSince1970: 1)
        )

        let document = makeDocument(conflicts: [handle])

        XCTAssertTrue(document.body.hasPrefix("current"), document.body)
        XCTAssertTrue(document.body.contains("saved long ago elsewhere"), document.body)
    }

    /// The template write is this Mac's newest write like any other. Left out of
    /// the lineage it ended it, and iCloud's older copy of an earlier save came
    /// back as a "Conflicted copy".
    func testAnOlderOwnSaveIsStillDroppedAfterTheTemplateIsApplied() throws {
        try write("")
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("teh cat")
        scheduler.advance(by: 1)
        let older = try conflictVersion("teh cat")
        document.setBody("")
        scheduler.advance(by: 1)
        try configureTemplate("## Today")
        document.templateDidChange()
        XCTAssertEqual(try text(), "## Today")

        versions = [older]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertEqual(document.body, "## Today")
        XCTAssertEqual(try text(), "## Today")
    }

    func testChangingTheTemplateDoesNotOverwriteAFileThatChangedSinceItWasRead() throws {
        try write("")
        let document = makeDocument()
        try configureTemplate("## Today")
        let file = try url()
        // The write that lands between the template's read of the blank file and its own.
        try "from the other Mac".write(to: file, atomically: true, encoding: .utf8)

        document.templateDidChange()

        XCTAssertEqual(try text(), "from the other Mac")
    }

    /// iCloud drops a numbered duplicate in while the person has unsaved typing:
    /// the typing is written before the duplicate is folded in.
    func testADuplicateIsHealedAfterTheUnsavedTypingIsWritten() throws {
        try write("A")
        let document = makeDocument()
        document.setBody("A\ntyping")
        let file = try url()
        try "B".write(
            to: file.deletingLastPathComponent().appendingPathComponent("\(file.deletingPathExtension().lastPathComponent) 2.md"),
            atomically: true, encoding: .utf8
        )
        clock.advance(by: DailyDocument.duplicateSweepInterval + 1)

        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        scheduler.advance(by: 1)

        let saved = try text()
        XCTAssertEqual(saved.components(separatedBy: "Conflicted copy").count - 1, 1, saved)
        XCTAssertEqual(saved.components(separatedBy: "\n").filter { $0 == "A" }.count, 1, saved)
        XCTAssertTrue(saved.contains("typing") && saved.contains("B"), saved)
        XCTAssertEqual(document.body, saved)
        XCTAssertFalse(document.hasUnsavedEdits)
    }

    /// This Mac wrote "A\nP", then "A"; the other Mac put "A\nP" back on purpose; the
    /// restore reaches iCloud as a conflict version equal to our first write, saved
    /// after our next one. It is not our own earlier save, and the line survives.
    func testARestoreThatArrivesAsADailyConflictVersionKeepsTheLine() throws {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("A\nP")
        scheduler.advance(by: 1)
        let t0 = clock.now()
        scheduler.advance(by: 10)
        document.setBody("A")
        scheduler.advance(by: 10)
        document.setBody("A\nnew")
        scheduler.advance(by: 10)

        versions = [try conflictVersion("A\nP", modified: t0.addingTimeInterval(15), computer: "The Other Mac")]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        let saved = try text()
        XCTAssertTrue(saved.contains("P") && saved.contains("new"), saved)
    }

    func testAnOlderOwnDailySaveThatThisMacSavedBeforeItsNextWriteIsStillDropped() throws {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        var versions: [NoteStore.ConflictVersionHandle] = []
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        document.setBody("teh cat\nsat down")
        scheduler.advance(by: 1)
        let t0 = clock.now()
        scheduler.advance(by: 10)
        document.setBody("the cat\nsat down")
        scheduler.advance(by: 10)

        versions = [try conflictVersion("teh cat\nsat down", modified: t0.addingTimeInterval(1), computer: "This Mac")]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertEqual(try text(), "the cat\nsat down")
        XCTAssertFalse(document.body.contains("Conflicted copy"))
    }

    /// The template is the person's own write. When it is put back while a second line
    /// is unsaved, the first line they saved on top of it survives.
    func testATemplatePutBackWhileTypingDoesNotWipeTheSavedLines() throws {
        try write("")
        let document = makeDocument()
        let template = try configureTemplate("## Today")
        _ = template
        document.templateDidChange()
        XCTAssertEqual(try text(), "## Today")
        document.setBody("## Today\nline one")
        scheduler.advance(by: 1)
        document.isEditing = { true }
        document.setBody("## Today\nline one\nline two")
        try writeForeign("## Today")
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        document.flush()

        let saved = try text()
        XCTAssertTrue(saved.contains("line one") && saved.contains("line two"), saved)
    }

    /// The template is the person's own write, so a put-back of it counts as an older
    /// copy of our own text: our newest text stands in, and our other earlier save is
    /// dropped with no divider.
    func testAnOlderOwnSaveIsDroppedWhenTheTemplateIsPutBack() throws {
        try write("")
        var versions: [NoteStore.ConflictVersionHandle] = []
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        document.conflictVersionsProvider = { _ in versions }
        document.otherVersionsRemover = { _ in }
        document.load()
        try configureTemplate("## Today")
        document.templateDidChange()
        XCTAssertEqual(try text(), "## Today")
        scheduler.advance(by: 1)
        document.setBody("## Today\nteh line")
        scheduler.advance(by: 10)
        let typo = try conflictVersion("## Today\nteh line")
        document.setBody("## Today\nthe line")
        scheduler.advance(by: 10)
        try writeForeign("## Today")

        versions = [typo]
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertEqual(try text(), "## Today\nthe line")
        XCTAssertEqual(document.body, "## Today\nthe line")
    }

    // MARK: - A Mac that did not write the file leaves it alone

    private func modification(of file: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
    }

    /// A second Mac: its own lineage knows nothing of what the other one wrote.
    private func makeOtherMac(conflicts: @escaping () -> [NoteStore.ConflictVersionHandle]) -> DailyDocument {
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler, lineage: WriteLineage())
        document.offMain = .inline
        document.conflictVersionsProvider = { _ in conflicts() }
        document.otherVersionsRemover = { _ in XCTFail("versions removed on a Mac without authority") }
        return document
    }

    func testAMacThatDidNotWriteTheFileLeavesItsConflictVersionsAlone() throws {
        try writeForeign("from the other Mac")
        let file = try url()
        let before = try Data(contentsOf: file)
        let modified = try modification(of: file)
        var resolved = 0
        let version = try conflictVersion("from the laptop\nsecond line", computer: "Laptop") { resolved += 1 }
        let document = makeOtherMac { [version] }

        document.load()
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        scheduler.advance(by: 60)

        XCTAssertEqual(document.body, "from the other Mac")
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try modification(of: file), modified)
        XCTAssertEqual(resolved, 0)
    }

    func testAMacThatDidNotWriteTheFileLeavesItsDuplicateAlone() throws {
        try writeForeign("first line")
        let file = try url()
        let duplicate = file.deletingLastPathComponent()
            .appendingPathComponent(file.deletingPathExtension().lastPathComponent + " 2.md")
        try "first line\nadded on the other Mac".write(to: duplicate, atomically: true, encoding: .utf8)
        let before = try Data(contentsOf: file)
        let modified = try modification(of: file)
        let document = makeOtherMac { [] }
        document.load()

        clock.advance(by: DailyDocument.duplicateSweepInterval + 1)
        document.storeDidChange()
        scheduler.advance(by: 60)

        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try modification(of: file), modified)
        XCTAssertTrue(FileManager.default.fileExists(atPath: duplicate.path))
    }

    func testOpeningTheDailyNoteGivesNoAuthority() throws {
        try writeForeign("from the other Mac")
        let file = try url()
        let before = try Data(contentsOf: file)
        let version = try conflictVersion("from the laptop", computer: "Laptop")
        let document = makeOtherMac { [version] }
        document.load()

        document.createTodaysFileIfMissing()
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        scheduler.advance(by: 60)

        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    /// Typing Monday's note on Mac B must not make B the owner of Tuesday's file.
    func testTypingYesterdayGivesNoAuthorityOverTodaysConflict() throws {
        let document = makeOtherMac { [] }
        document.load()
        document.setBody("typed on Monday")
        scheduler.advance(by: NoteDocument.debounce + 1)
        scheduler.advance(by: 1)
        XCTAssertEqual(try text(), "typed on Monday")

        // The app stays open; the other Mac types Tuesday's note, and a conflict version of it appears.
        clock.advance(by: day)
        try writeForeign("typed on Tuesday")
        let tuesday = try url()
        let before = try Data(contentsOf: tuesday)
        let modified = try modification(of: tuesday)
        var resolved = 0
        let version = try conflictVersion("a Tuesday version", computer: "Laptop") { resolved += 1 }
        var asked = 0
        document.conflictVersionsProvider = { _ in asked += 1; return [version] }
        guard case .rolled = document.rolloverIfNeeded(now: clock.now()) else { return XCTFail("the day did not move") }
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        scheduler.advance(by: 60)

        XCTAssertGreaterThan(asked, 0, "the sweep of Tuesday's file did not run")
        XCTAssertTrue(document.hasOtherVersions, "the sweep ran and left the version")
        XCTAssertEqual(try Data(contentsOf: tuesday), before)
        XCTAssertEqual(try modification(of: tuesday), modified)
        XCTAssertEqual(resolved, 0)
    }

    func testAVersionOfTheOtherMacWithThisMacsLastTextGivesNoAuthority() throws {
        let lineage = WriteLineage()
        let file = DailyFile(clock: clock, lineage: lineage)
        let url = try url()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "rewritten on the laptop".write(to: url, atomically: true, encoding: .utf8)
        file.url = url
        file.computerName = "This Mac"
        file.otherVersionsRemover = { _ in XCTFail("removed without authority") }
        lineage.record(body: "last text of this Mac", at: clock.now(), for: NoteStore.lineageKey(url))
        let other = try conflictVersion("last text of this Mac", computer: "The Laptop")
        let own = try conflictVersion("last text of this Mac", computer: "This Mac")
        file.otherVersionsRemover = { _ in }

        XCTAssertEqual(file.resolveConflictsReporting([other]), .leftAlone)
        XCTAssertNotEqual(file.resolveConflictsReporting([own]), .leftAlone)
    }

    func testASaveOfTheOtherMacThatHoldsThisMacsTextAgainGivesTheDailyNoteNoAuthority() throws {
        let lineage = WriteLineage()
        let file = DailyFile(clock: clock, lineage: lineage)
        let url = try url()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "same text, other bytes".write(to: url, atomically: true, encoding: .utf8)
        file.url = url
        file.computerName = "This Mac"
        file.otherVersionsRemover = { _ in XCTFail("removed without authority") }
        lineage.record(
            body: "same text, other bytes", at: clock.now(), bytes: Fingerprint(of: Data("what this Mac wrote".utf8)),
            for: NoteStore.lineageKey(url))
        let other = try conflictVersion("an older text", computer: "The Laptop")

        XCTAssertEqual(file.resolveConflictsReporting([other]), .leftAlone)

        lineage.record(
            body: "same text, other bytes", at: clock.now(), bytes: Fingerprint(of: try Data(contentsOf: url)),
            for: NoteStore.lineageKey(url))
        file.otherVersionsRemover = { _ in }
        XCTAssertNotEqual(file.resolveConflictsReporting([other]), .leftAlone)
    }

    func testTheDailyNoteShowsOtherVersionsAndTheCommandMergesThem() throws {
        try writeForeign("from the other Mac")
        var present = true
        var resolved = 0
        let version = try conflictVersion("from the laptop", computer: "Laptop") { resolved += 1; present = false }
        let document = makeOtherMac { present ? [version] : [] }
        document.otherVersionsRemover = { _ in present = false }
        var changes = 0
        document.otherVersionsDidChange = { changes += 1 }
        document.load()
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        scheduler.advance(by: 60)
        XCTAssertTrue(document.hasOtherVersions)
        XCTAssertEqual(resolved, 0)

        document.mergeOtherVersions()

        XCTAssertEqual(resolved, 1)
        XCTAssertTrue(try text().contains("from the laptop"))
        XCTAssertFalse(document.hasOtherVersions)
        XCTAssertEqual(changes, 2, "the marker came and went once")
    }

    func testADailyCommandThatCouldNotWriteTheMergeKeepsTheMarkAndItsRetryIsTheCommandAgain() throws {
        try writeForeign("from the other Mac")
        var present = true
        var resolved = 0
        let version = try conflictVersion("from the laptop", computer: "Laptop") { resolved += 1; present = false }
        let document = makeOtherMac { present ? [version] : [] }
        document.otherVersionsRemover = { _ in present = false }
        document.load()
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        XCTAssertTrue(document.hasOtherVersions)
        let folder = try url().deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        document.mergeOtherVersions()
        XCTAssertTrue(document.hasOtherVersions, "the mark went although nothing was written")
        XCTAssertEqual(resolved, 0)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        scheduler.advance(by: 4 * NoteDocument.retryDelay)

        XCTAssertEqual(resolved, 1, "the retry was not the person's command")
        XCTAssertFalse(document.hasOtherVersions)
    }

    func testTheDailyMarkerGoesWhenTheVersionsAreGone() throws {
        try writeForeign("from the other Mac")
        var present = true
        let version = try conflictVersion("from the laptop", computer: "Laptop")
        let document = makeOtherMac { present ? [version] : [] }
        document.load()
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()
        XCTAssertTrue(document.hasOtherVersions)

        present = false
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        document.storeDidChange()

        XCTAssertFalse(document.hasOtherVersions)
    }

    func testAMacMergesAConflictOverItsOwnWriteAfterARelaunch() throws {
        let lineageFile = vault.appendingPathComponent("lineage.json")
        let first = WriteLineage()
        first.useFile(lineageFile)
        let document = DailyDocument(settings: settings, clock: clock, scheduler: scheduler, lineage: first)
        document.offMain = .inline
        document.load()
        document.setBody("typed here")
        scheduler.advance(by: NoteDocument.debounce + 1)
        scheduler.advance(by: 1)
        first.saveNow()

        let relaunched = WriteLineage()
        relaunched.useFile(lineageFile)
        let version = try conflictVersion("from the laptop", computer: "Laptop")
        let again = DailyDocument(settings: settings, clock: clock, scheduler: scheduler, lineage: relaunched)
        again.offMain = .inline
        again.conflictVersionsProvider = { _ in [version] }
        again.otherVersionsRemover = { _ in }
        again.load()
        clock.advance(by: DailyDocument.conflictCheckInterval + 1)
        again.storeDidChange()
        scheduler.advance(by: 60)

        let saved = try text()
        XCTAssertTrue(saved.contains("typed here") && saved.contains("from the laptop"), saved)
    }
}
