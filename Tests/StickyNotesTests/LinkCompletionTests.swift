import AppKit
import XCTest
@testable import StickyNotesKit

/// The list of note names that opens after `[[`.
@MainActor final class LinkCompletionTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LinkCompletion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = NoteStore(rootURL: root)
    }

    override func tearDown() async throws {
        store?.stopWatching()
        try? FileManager.default.removeItem(at: root)
    }

    private func editor(names: [String]? = ["Plan A", "Plan B", "Groceries", "Éclair recipe"]) -> MarkdownEditorController {
        let editor = MarkdownEditorController(text: "", store: store, clock: ManualClock(), options: .note)
        if let names = names { editor.linkTargetProvider = { names.map { WikiLink.Candidate(name: $0) } } }
        return editor
    }

    private func type(_ text: String, into editor: MarkdownEditorController, caret: Int? = nil) {
        editor.textView.string = text
        editor.textView.setSelectedRange(NSRange(location: caret ?? (text as NSString).length, length: 0))
        editor.textDidChange(Notification(name: NSText.didChangeNotification, object: editor.textView))
    }

    private func accept(in editor: MarkdownEditorController) -> Bool {
        editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }

    func testTwoBracketsOfferEveryNoteAndMoreLettersNarrowTheList() {
        let editor = editor()

        type("see [[", into: editor)
        XCTAssertEqual(editor.offeredLinkNames.sorted(), ["Groceries", "Plan A", "Plan B", "Éclair recipe"])

        type("see [[pl", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, ["Plan A", "Plan B"], "the match ignores case")

        type("see [[eclair", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, ["Éclair recipe"], "the match ignores accents")

        type("see [[cer", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, ["Groceries"], "a name that holds the letters is offered too")
    }

    func testANameThatStartsWithTheLettersComesBeforeOneThatOnlyHoldsThem() {
        let editor = editor(names: ["Big plan", "Plan B", "Another planet"])

        type("[[plan", into: editor)

        XCTAssertEqual(editor.offeredLinkNames, ["Plan B", "Big plan", "Another planet"])
    }

    func testNothingIsOfferedForOneBracketAClosedLinkOrANewLine() {
        let editor = editor()

        type("see [pl", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, [])
        type("see [[Plan A]] pl", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, [])
        type("see [[Pl\nan", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, [])
        type("see [[Plan A|al", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, [], "after a bar comes the alias, which is free text")
        type("see [[zzz", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, [], "no name matches")
    }

    func testAcceptingANameWritesItAndTheClosingBrackets() {
        let editor = editor()
        type("see [[pl", into: editor)

        XCTAssertTrue(accept(in: editor))

        XCTAssertEqual(editor.textView.string, "see [[Plan A]]")
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 14, length: 0))
        XCTAssertEqual(editor.offeredLinkNames, [])
    }

    func testAcceptingBeforeBracketsThatAreThereAlreadyDoesNotDoubleThem() {
        let editor = editor()
        type("see [[Gr]] later", into: editor, caret: 8)

        XCTAssertTrue(accept(in: editor))

        XCTAssertEqual(editor.textView.string, "see [[Groceries]] later")
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 17, length: 0))
    }

    func testTheNotesInTheStoreAreOfferedByDefault() throws {
        for (title, content) in [("Trip plan", "x"), ("", "Reading list\nbooks")] {
            var note = Note.makeNew(frame: NSRect(x: 0, y: 0, width: 240, height: 200), now: Date())
            note.title = title
            note.content = content
            store.save(note)
        }
        let editor = editor(names: nil)

        type("[[", into: editor)

        XCTAssertEqual(editor.offeredLinkNames, ["Reading list", "Trip plan"], "a note with no title is named by its first line")
    }

    func testTheListClosesWhenTheCaretLeavesTheLink() {
        let editor = editor()
        type("[[pl]] and more", into: editor, caret: 4)
        XCTAssertEqual(editor.offeredLinkNames, ["Plan A", "Plan B"])

        editor.textView.setSelectedRange(NSRange(location: 15, length: 0))
        editor.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification, object: editor.textView))

        XCTAssertEqual(editor.offeredLinkNames, [], "the caret is now outside the link")
    }

    func testAnAliasIsOfferedAndWrittenAfterTheTitleOfItsNote() {
        var note = Note.makeNew(frame: NSRect(x: 0, y: 0, width: 240, height: 200), now: Date())
        note.title = "Trip plan"
        note.preserved.layout = [.verbatim("aliases: [Holiday, trip plan]")]
        store.save(note)
        let editor = editor(names: nil)

        type("[[hol", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, ["Holiday"])
        XCTAssertTrue(accept(in: editor))

        XCTAssertEqual(editor.textView.string, "[[Trip plan|Holiday]]", "the link names the note by its title")
    }

    func testCharactersThatBreakALinkAreLeftOutOfTheInsertedName() {
        let editor = editor(names: ["C# notes | drafts [v2]"])
        type("[[c", into: editor)

        XCTAssertTrue(accept(in: editor))

        XCTAssertEqual(editor.textView.string, "[[C notes drafts v2]]")
    }

    func testNothingIsOfferedInsideCode() {
        let editor = editor()
        type("```\n[[pl", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, [], "in a fenced block")
        type("use `[[pl", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, [], "in a code span")
        type("    [[pl", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, [], "in indented code")
        type("a `x` [[pl", into: editor)
        XCTAssertEqual(editor.offeredLinkNames, ["Plan A", "Plan B"], "after a closed code span")
    }

    func testEveryLinkTheListWritesOpensItsNote() {
        var notes: [Note] = []
        for (title, aliases) in [("Trip plan", "[Holiday, Vacation]"), ("C# notes", "[Sharp | notes]"), ("Plain", "[]"), ("A [b] ^c", "[]")] {
            var note = Note.makeNew(frame: NSRect(x: 0, y: 0, width: 240, height: 200), now: Date())
            note.title = title
            note.preserved.layout = [.verbatim("aliases: \(aliases)")]
            notes.append(note)
        }
        let candidates = WikiLink.completionCandidates(in: notes)
        XCTAssertEqual(candidates.count, 7)
        for candidate in candidates {
            let owner = notes.first { $0.title == candidate.name || $0.aliases.contains(candidate.name) }
            XCTAssertEqual(WikiLink.resolve(candidate.insertion, in: notes)?.id, owner?.id, "[[\(candidate.insertion)]]")
        }
        XCTAssertEqual(WikiLink.resolve("C# notes", in: notes)?.title, "C# notes", "a title with a # still resolves whole")
    }
}
