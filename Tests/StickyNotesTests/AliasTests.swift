import XCTest
@testable import StickyNotesKit

/// Obsidian's `aliases` property names a note for the quick switcher and for
/// `[[wiki links]]`. The app reads it and never writes it.
final class AliasTests: XCTestCase {
    private var root: URL!
    private var clock: ManualClock!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Aliases-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = ManualClock()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A note whose file carries `aliasLines` in its frontmatter, read back by a store
    /// that has never seen it.
    private func noteWithAliases(_ aliasLines: String, title: String = "Groceries") throws -> (Note, URL) {
        let writer = NoteStore(rootURL: root, clock: clock)
        var note = Note.makeNew(frame: NSRect(x: 0, y: 0, width: 240, height: 200), now: clock.now())
        note.title = title
        note.content = "milk"
        writer.save(note)
        writer.stopWatching()
        let url = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: writer.activeURL, includingPropertiesForKeys: nil
        ).first { $0.pathExtension == "md" })
        try """
        ---
        id: \(note.id.uuidString)
        title: \(title)
        \(aliasLines)
        labels: []
        updated: 2030-01-01T00:00:00Z
        ---

        milk
        """.write(to: url, atomically: true, encoding: .utf8)
        let reader = NoteStore(rootURL: root, clock: clock)
        defer { reader.stopWatching() }
        return (try XCTUnwrap(reader.loadActive().first), url)
    }

    func testAFlowListABlockListAndASingleValueAllRead() throws {
        XCTAssertEqual(try noteWithAliases("aliases: [Shopping, 'Food, drink', \"Plan B\"]").0.aliases,
                       ["Shopping", "Food, drink", "Plan B"])
        XCTAssertEqual(try noteWithAliases("aliases:\n  - Shopping\n  - \"Plan: B\"").0.aliases,
                       ["Shopping", "Plan: B"])
        XCTAssertEqual(try noteWithAliases("aliases:\n- Shopping").0.aliases, ["Shopping"])
        XCTAssertEqual(try noteWithAliases("aliases: Shopping").0.aliases, ["Shopping"])
        XCTAssertEqual(try noteWithAliases("alias: Shopping").0.aliases, ["Shopping"])
        XCTAssertEqual(try noteWithAliases("aliases: []").0.aliases, [])
        XCTAssertEqual(try noteWithAliases("tags: [a]").0.aliases, [])
    }

    func testAnApostropheInsideAWordDoesNotOpenAQuote() throws {
        XCTAssertEqual(try noteWithAliases("aliases: [Bob's notes, Other]").0.aliases, ["Bob's notes", "Other"])
        XCTAssertEqual(try noteWithAliases("aliases: [\"Say \\\"hi\\\"\", 'it''s', plain]").0.aliases,
                       ["Say \"hi\"", "it's", "plain"])
    }

    func testAFlowListMayRunOverSeveralLines() throws {
        XCTAssertEqual(try noteWithAliases("aliases: [One,\n  Two,\n  'Three, four']").0.aliases, ["One", "Two", "Three, four"])
    }

    func testNullAndTrailingCommentsReadAsWhatTheyMean() throws {
        XCTAssertEqual(try noteWithAliases("aliases: null").0.aliases, [])
        XCTAssertEqual(try noteWithAliases("aliases: ~").0.aliases, [])
        XCTAssertEqual(try noteWithAliases("aliases:").0.aliases, [])
        XCTAssertEqual(try noteWithAliases("aliases: [One, Two] # old names").0.aliases, ["One", "Two"])
        XCTAssertEqual(try noteWithAliases("aliases: One # old name").0.aliases, ["One"])
        XCTAssertEqual(try noteWithAliases("aliases:\n  - One # first\n  - 'Two # kept'").0.aliases, ["One", "Two # kept"])
        XCTAssertEqual(try noteWithAliases("aliases: [C#, F# notes]").0.aliases, ["C#", "F# notes"])
    }

    func testAliasesAreReadOnceWhenTheNoteLoads() throws {
        var (note, _) = try noteWithAliases("aliases: [Shopping]")
        XCTAssertEqual(note.aliases, ["Shopping"])
        note.preserved.layout = [.verbatim("aliases: [Errands]")]
        XCTAssertEqual(note.aliases, ["Errands"])
        note.preserved = PreservedFrontmatter()
        XCTAssertEqual(note.aliases, [])
    }

    func testTheSwitcherFindsANoteByAnAlias() throws {
        let (note, _) = try noteWithAliases("aliases: [Shopping]")
        let other = Note.makeNew(frame: .zero, now: clock.now())
        let matches = NoteSearch.rank([other, note], query: "shoppng")
        XCTAssertEqual(matches.map(\.note.id), [note.id])
        XCTAssertEqual(matches.first?.excerpt, "Shopping")
    }

    func testATitleHitOutranksAnAliasHit() throws {
        var (aliased, _) = try noteWithAliases("aliases: [Plan]")
        aliased.title = "Other"
        var titled = Note.makeNew(frame: .zero, now: clock.now())
        titled.title = "Plan"
        let ranked = NoteSearch.rank([aliased, titled], query: "plan")
        XCTAssertEqual(ranked.map(\.note.id), [titled.id, aliased.id])
    }

    func testAWikiLinkResolvesThroughAnAlias() throws {
        let (note, _) = try noteWithAliases("aliases: [Shopping]")
        XCTAssertEqual(WikiLink.resolve("shopping", in: [note])?.id, note.id)
        XCTAssertNil(WikiLink.resolve("Errands", in: [note]))
    }

    func testATitleBeatsAnAliasForTheSameLink() throws {
        let (aliased, _) = try noteWithAliases("aliases: [Plan]", title: "Other")
        var titled = Note.makeNew(frame: .zero, now: clock.now())
        titled.title = "Plan"
        XCTAssertEqual(WikiLink.resolve("Plan", in: [aliased, titled])?.id, titled.id)
    }

    func testReadingAliasesLeavesTheFileUntouched() throws {
        let (note, url) = try noteWithAliases("aliases: [Shopping]")
        let before = try Data(contentsOf: url)
        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        _ = NoteSearch.rank([note], query: "shop")
        _ = WikiLink.resolve("Shopping", in: [note])
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, modified)
    }
}
