import XCTest
@testable import StickyNotesKit

/// A file that starts with a UTF-8 byte-order mark keeps it through a save: an edit changes
/// the bytes it touched and nothing else, and the front matter after the mark is still read.
final class ByteOrderMarkTests: XCTestCase {
    private var root: URL!
    private let mark: [UInt8] = [0xEF, 0xBB, 0xBF]

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ByteOrderMark-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testFrontMatterAfterTheMarkIsStillRead() {
        let document = MarkdownFile.parse("\u{FEFF}---\nid: ABC\ncolor: blue\n---\n\nbody")

        XCTAssertEqual(document.value(for: "id"), "ABC")
        XCTAssertEqual(document.body, "body")
        XCTAssertTrue(document.hasByteOrderMark)
    }

    func testAFileWithoutFrontMatterKeepsTheMarkOutOfItsBody() {
        let document = MarkdownFile.parse("\u{FEFF}# Title\ntext")

        XCTAssertEqual(document.body, "# Title\ntext")
        XCTAssertTrue(document.hasByteOrderMark)
        XCTAssertTrue(MarkdownFile.serialize(document).hasPrefix("\u{FEFF}---\n"))
    }

    func testDecodingDropsOneLeadingMarkOnEveryMacOSVersion() {
        XCTAssertEqual(UTF8Text.decode(Data(mark + Array("a".utf8))), "a")
        XCTAssertEqual(UTF8Text.decode(Data(mark + mark + Array("a".utf8))), "\u{FEFF}a")
        XCTAssertEqual(UTF8Text.decode(Data("a\u{FEFF}".utf8)), "a\u{FEFF}")
        XCTAssertNil(UTF8Text.decode(Data([0x61, 0xFF])))
    }

    func testANoteFileWithAMarkIsSavedWithTheMarkAndTheEditedBodyOnly() throws {
        let id = UUID()
        let original = "---\nid: \(id.uuidString)\ntitle: \"Plan\"\ncolor: blue\n---\n\nfirst line\n"
        let store = NoteStore(rootURL: root)
        let url = store.activeURL.appendingPathComponent("Plan.md")
        try FileManager.default.createDirectory(at: store.activeURL, withIntermediateDirectories: true)
        try Data(mark + Array(original.utf8)).write(to: url)

        var note = try XCTUnwrap(store.loadActive().first { $0.id == id }, "the note with a mark was not read")
        XCTAssertEqual(note.title, "Plan")
        XCTAssertEqual(note.content, "first line\n")

        note.content = "first line, edited\n"
        store.save(note)

        let bytes = [UInt8](try Data(contentsOf: url))
        XCTAssertEqual(Array(bytes.prefix(3)), mark, "the mark was dropped by the save")
        let text = String(decoding: bytes.dropFirst(3), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("---\nid: \(id.uuidString)\n"), text)
        XCTAssertTrue(text.hasSuffix("\n\nfirst line, edited\n"), text)
        XCTAssertFalse(text.contains("\u{FEFF}"))
    }

    func testTheDailyNoteKeepsItsMarkWhenTheBodyIsEdited() throws {
        let isolated = IsolatedSettings()
        defer { isolated.tearDown() }
        let clock = ManualClock()
        let scheduler = TestScheduler(clock: clock)
        isolated.settings.obsidianVaultPath = root.path
        isolated.settings.dailyNotesPattern = "Daily/{YYYY}-{MM}-{DD}.md"
        isolated.settings.dailyTemplatePath = nil
        let url = try XCTUnwrap(DailyNote.resolvedURL(for: clock.now(), settings: isolated.settings))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(mark + Array("# Today\n- one\n".utf8)).write(to: url)

        let document = DailyDocument(settings: isolated.settings, clock: clock, scheduler: scheduler)
        document.offMain = .inline
        document.load()
        XCTAssertEqual(document.body, "# Today\n- one\n", "the mark is not part of the text shown")

        document.setBody("# Today\n- one\n- two\n")
        scheduler.advance(by: 0.6)

        XCTAssertEqual([UInt8](try Data(contentsOf: url)), mark + Array("# Today\n- one\n- two\n".utf8))
    }
}
