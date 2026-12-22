import AppKit
import XCTest
@testable import StickyNotesKit

/// The shared Markdown editor on its own: no window, no note, no `NSApp`. Typing
/// is simulated the way AppKit does it: set the text, then fire the delegate
/// callback a real keystroke would.
@MainActor final class MarkdownEditorControllerTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!
    private var clock: ManualClock!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarkdownEditor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = NoteStore(rootURL: root)
        clock = ManualClock()
    }

    override func tearDown() async throws {
        store?.stopWatching()
        try? FileManager.default.removeItem(at: root)
    }

    private func makeEditor(_ text: String = "", options: MarkdownEditorController.Options = .note) -> MarkdownEditorController {
        MarkdownEditorController(text: text, store: store, clock: clock, options: options)
    }

    private func type(_ text: String, into editor: MarkdownEditorController, caret: Int? = nil) {
        editor.textView.string = text
        editor.textView.setSelectedRange(NSRange(location: caret ?? (text as NSString).length, length: 0))
        editor.textDidChange(Notification(name: NSText.didChangeNotification, object: editor.textView))
    }

    private func pressEnter(in editor: MarkdownEditorController) -> Bool {
        editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }

    // MARK: - The daily note's editing

    func testTheDailyEditorContinuesATaskListOnEnter() {
        let editor = makeEditor(options: .daily)
        type("- [ ] one", into: editor)

        XCTAssertTrue(pressEnter(in: editor))

        XCTAssertEqual(editor.textView.string, "- [ ] one\n- [ ] ")
    }

    func testTheDailyEditorIndentsAListItemOnTab() {
        let editor = makeEditor(options: .daily)
        type("- one\n- two", into: editor)

        XCTAssertTrue(editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertTab(_:))))

        XCTAssertEqual(editor.textView.string, "- one\n\t- two")
    }

    func testTheDailyEditorOffersTheSlashMenuAndTheFindBar() {
        let editor = makeEditor(options: .daily)

        XCTAssertTrue(MarkdownEditorController.Options.daily.slashMenu)
        XCTAssertTrue(editor.textView.usesFindBar)
    }

    // MARK: - Return in a list

    private func pressEnter(in editor: MarkdownEditorController, selecting range: NSRange) -> Bool {
        editor.textView.setSelectedRange(range)
        return pressEnter(in: editor)
    }

    func testReturnWithTextSelectedReplacesTheSelectionAndContinuesTheList() {
        let editor = makeEditor(options: .note)
        type("- foo bar", into: editor)

        XCTAssertTrue(pressEnter(in: editor, selecting: NSRange(location: 2, length: 3)))

        XCTAssertEqual(editor.textView.string, "- \n-  bar")
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 5, length: 0))
    }

    func testReturnWithTheWholeItemSelectedLeavesAnEmptyItemNotAnExit() {
        let editor = makeEditor(options: .note)
        type("1. one\n2. two", into: editor)
        let selected = NSRange(location: 3, length: 3)

        XCTAssertTrue(pressEnter(in: editor, selecting: selected))

        XCTAssertEqual(editor.textView.string, "1. \n2. \n3. two")
    }

    func testReturnAtTheStartOfAnItemInsertsAnEmptyItemAboveAndKeepsTheMarkerWhole() {
        for (text, caret, expected) in [
            ("- foo", 0, "- \n- foo"),
            ("- foo", 1, "- \n- foo"),
            ("  - foo", 0, "  - \n  - foo"),
            ("  - foo", 3, "  - \n  - foo"),
            ("- [ ] foo", 3, "- [ ] \n- [ ] foo"),
            ("3. foo", 1, "3. \n4. foo")
        ] {
            let editor = makeEditor(options: .note)
            type(text, into: editor, caret: caret)

            XCTAssertTrue(pressEnter(in: editor), text)

            XCTAssertEqual(editor.textView.string, expected, "caret \(caret) in \(text.debugDescription)")
            let caretLine = (editor.textView.string as NSString).lineRange(
                for: NSRange(location: editor.textView.selectedRange().location, length: 0))
            XCTAssertEqual((editor.textView.string as NSString).substring(with: caretLine)
                .trimmingCharacters(in: .newlines), (expected as NSString).components(separatedBy: "\n")[1],
                "the caret stays with the item it was in: \(text.debugDescription)")
        }
    }

    func testReturnAfterTheMarkerStillSplitsTheItem() {
        let editor = makeEditor(options: .note)
        type("- foo", into: editor, caret: 2)

        XCTAssertTrue(pressEnter(in: editor))

        XCTAssertEqual(editor.textView.string, "- \n- foo")
    }

    func testReturnOnAnEmptyItemLeavesTheListInOneStep() {
        let editor = makeEditor(options: .note)
        type("- one\n- ", into: editor)

        XCTAssertTrue(pressEnter(in: editor))

        XCTAssertEqual(editor.textView.string, "- one\n\n")
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 7, length: 0))
    }

    /// What the text view does with Return, as AppKit runs it: the editor is asked
    /// first, and a plain newline follows when it declines.
    private func returnKey(in editor: MarkdownEditorController, selecting range: NSRange) {
        editor.textView.setSelectedRange(range)
        if !pressEnter(in: editor) { editor.textView.insertNewline(nil) }
    }

    func testReturnWithASelectionThatStartsInTheMarkerIsAPlainReturn() {
        for (text, range, expected) in [
            ("- foo", NSRange(location: 1, length: 3), "\no"),
            ("- foo", NSRange(location: 0, length: 5), "\n"),
            ("- foo", NSRange(location: 0, length: 2), "\nfoo"),
            ("- a\n- b", NSRange(location: 0, length: 7), "\n"),
            ("1. a\n2. b", NSRange(location: 1, length: 8), "\n"),
            ("  - foo", NSRange(location: 0, length: 4), "\nfoo")
        ] {
            let editor = makeEditor(options: .note)
            type(text, into: editor)

            returnKey(in: editor, selecting: range)

            XCTAssertEqual(editor.textView.string, expected, "\(text.debugDescription) selecting \(range)")
        }
    }

    func testReturnWithASelectionInsideTheTextStillContinuesTheList() {
        let editor = makeEditor(options: .note)
        type("- foo bar", into: editor)

        returnKey(in: editor, selecting: NSRange(location: 2, length: 7))

        XCTAssertEqual(editor.textView.string, "- \n- ")
    }

    func testReturnOnAnEmptyItemLeavesTheListWhereverTheCaretIs() {
        for (text, caret, expected) in [
            ("- ", 0, "\n"),
            ("- ", 1, "\n"),
            ("- ", 2, "\n"),
            ("- [ ] ", 0, "\n"),
            ("1. ", 1, "\n"),
            ("- a\n  - ", 4, "- a\n- ")
        ] {
            let editor = makeEditor(options: .note)
            type(text, into: editor, caret: caret)

            if !pressEnter(in: editor) { editor.textView.insertNewline(nil) }

            XCTAssertEqual(editor.textView.string, expected, "caret \(caret) in \(text.debugDescription)")
        }
    }

    // MARK: - Input method composition

    private func compose(_ draft: String, in editor: MarkdownEditorController) {
        let location = editor.textView.selectedRange().location
        editor.textView.setMarkedText(
            draft, selectedRange: NSRange(location: (draft as NSString).length, length: 0),
            replacementRange: NSRange(location: location, length: 0))
        // A text view in a window reports each composition step like this.
        editor.textDidChange(Notification(name: NSText.didChangeNotification, object: editor.textView))
    }

    func testUnfinishedPinyinIsNotHandedToTheDocument() {
        let editor = makeEditor("买")
        editor.textView.setSelectedRange(NSRange(location: 1, length: 0))
        var reported: [String] = []
        editor.onTextChange = { reported.append($0) }

        compose("n", in: editor)
        compose("ni", in: editor)

        XCTAssertTrue(editor.textView.hasMarkedText())
        XCTAssertEqual(reported, [], "a draft the input method has not committed reached the document")
    }

    func testCommittedPinyinIsHandedToTheDocumentOnce() {
        let editor = makeEditor("买")
        editor.textView.setSelectedRange(NSRange(location: 1, length: 0))
        var reported: [String] = []
        editor.onTextChange = { reported.append($0) }
        compose("ni", in: editor)

        editor.textView.insertText("你", replacementRange: editor.textView.markedRange())

        XCTAssertEqual(reported, ["买你"])
    }

    func testAcceptingTheDraftAsItStandsHandsItToTheDocument() {
        let editor = makeEditor("买")
        editor.textView.setSelectedRange(NSRange(location: 1, length: 0))
        var reported: [String] = []
        editor.onTextChange = { reported.append($0) }
        compose("ni", in: editor)

        editor.textView.unmarkText()

        XCTAssertEqual(reported, ["买ni"], "text the person committed never reached the document")
    }

    func testADraftThatLooksLikeALabelDoesNotOpenTheLabelList() {
        let editor = makeEditor("")
        compose("#wo", in: editor)

        XCTAssertTrue(editor.textView.hasMarkedText())
        XCTAssertFalse(editor.isShowingLabelCompletion)
    }

    // MARK: - Escape

    private func editorInAWindow(_ options: MarkdownEditorController.Options = .note)
        -> (editor: MarkdownEditorController, window: NSWindow) {
        let editor = makeEditor("some text", options: options)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scroll.documentView = editor.textView
        let window = NSWindow(
            contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        window.makeFirstResponder(editor.textView)
        return (editor, window)
    }

    private func pressEscape(in editor: MarkdownEditorController) -> Bool {
        editor.textView(editor.textView, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    }

    func testEscapeEndsEditingInsteadOfOfferingWordCompletions() {
        for options in [MarkdownEditorController.Options.note, .daily] {
            let (editor, window) = editorInAWindow(options)
            XCTAssertTrue(window.firstResponder === editor.textView)

            XCTAssertTrue(pressEscape(in: editor), "Escape fell through to AppKit's completion list")

            XCTAssertFalse(window.firstResponder === editor.textView)
            XCTAssertEqual(editor.textView.string, "some text")
        }
    }

    func testEscapeClosesTheFindBarBeforeItEndsEditing() throws {
        let (editor, window) = editorInAWindow()
        let scroll = try XCTUnwrap(editor.textView.enclosingScrollView)
        let show = NSMenuItem()
        show.tag = NSTextFinder.Action.showFindInterface.rawValue
        editor.textView.performTextFinderAction(show)
        XCTAssertTrue(scroll.isFindBarVisible)
        window.makeFirstResponder(editor.textView)

        XCTAssertTrue(pressEscape(in: editor))
        XCTAssertFalse(scroll.isFindBarVisible)
        XCTAssertTrue(window.firstResponder === editor.textView, "the first Escape also ended editing")

        XCTAssertTrue(pressEscape(in: editor))
        XCTAssertFalse(window.firstResponder === editor.textView)
    }

    func testEscapeWithTheLabelListOpenOnlyClosesTheList() {
        let (editor, window) = editorInAWindow()
        editor.labelProvider = { ["work"] }
        type("#wo", into: editor)
        XCTAssertTrue(editor.isShowingLabelCompletion)
        window.makeFirstResponder(editor.textView)

        XCTAssertTrue(pressEscape(in: editor))

        XCTAssertFalse(editor.isShowingLabelCompletion)
        XCTAssertTrue(window.firstResponder === editor.textView)
    }

    // MARK: - Label completion

    private func editorOfferingLabels() -> MarkdownEditorController {
        let editor = makeEditor()
        editor.labelProvider = { ["work", "工作"] }
        return editor
    }

    func testALabelAfterALongParagraphWithNoSpacesIsStillOffered() {
        let editor = editorOfferingLabels()

        type(String(repeating: "中", count: 5000) + " #wo", into: editor)

        XCTAssertTrue(editor.isShowingLabelCompletion)
    }

    func testAChineseLabelIsOffered() {
        let editor = editorOfferingLabels()

        type("今天的事 #工", into: editor)

        XCTAssertTrue(editor.isShowingLabelCompletion)
    }

    func testAHashFarBackInUnbrokenTextOffersNothing() {
        let editor = editorOfferingLabels()
        let reach = MarkdownEditorController.labelTriggerReach

        type("#" + String(repeating: "中", count: reach + 20), into: editor)

        XCTAssertFalse(editor.isShowingLabelCompletion, "the scan went back past its reach")
    }

    func testAHashWithinTheReachIsStillFound() {
        let editor = editorOfferingLabels()

        type("先 #" + String(repeating: "w", count: MarkdownEditorController.labelTriggerReach - 8), into: editor)

        XCTAssertTrue(editor.isShowingLabelCompletion)
    }

    func testAHashInsideAWordIsNotALabel() {
        let editor = editorOfferingLabels()

        type("issue#12", into: editor)

        XCTAssertFalse(editor.isShowingLabelCompletion)
    }

    func testASpaceEndsTheLabel() {
        let editor = editorOfferingLabels()
        type("#wo", into: editor)
        XCTAssertTrue(editor.isShowingLabelCompletion, "precondition")

        type("#wo ", into: editor)

        XCTAssertFalse(editor.isShowingLabelCompletion)
    }

    // MARK: - Typing

    func testTypingTellsTheHostTheTextBeforeItIsRestyled() {
        let editor = makeEditor()
        var heard: [String] = []
        var headingStyledWhenHeard: [Bool] = []
        editor.onTextChange = { text in
            heard.append(text)
            let size = (editor.textStorage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
            headingStyledWhenHeard.append(size > MarkdownStyler.baseFontSize)
        }

        type("# Title", into: editor)

        XCTAssertEqual(heard, ["# Title"])
        XCTAssertEqual(headingStyledWhenHeard, [false], "the host is told before the restyle")
        let size = (editor.textStorage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
        XCTAssertGreaterThan(size, MarkdownStyler.baseFontSize, "the text was not restyled after the change")
    }

    func testShowingOutsideTextIsNotAnEditAndKeepsTheCaretInRange() {
        let editor = makeEditor("hello world")
        editor.textView.setSelectedRange(NSRange(location: 9, length: 0))
        var heard = 0
        editor.onTextChange = { _ in heard += 1 }

        editor.replaceText("hi")

        XCTAssertEqual(editor.textView.string, "hi")
        XCTAssertEqual(heard, 0)
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 2, length: 0))
    }

    // MARK: - Markers

    private func isCollapsed(_ editor: MarkdownEditorController, at index: Int) -> Bool {
        editor.layoutManager.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: editor.textStorage.length))
        // A marker that opens its line is a control character with no width, any other a null glyph.
        let property = editor.layoutManager.propertyForGlyph(at: editor.layoutManager.glyphIndexForCharacter(at: index))
        return property == .null || property == .controlCharacter
    }

    func testMarkersCollapseWhenTheCaretIsElsewhereAndReturnWhenItIsInside() {
        for options in [MarkdownEditorController.Options.note, .daily] {
            let editor = makeEditor(options: options)
            type("**bold** after", into: editor, caret: 14)
            XCTAssertTrue(isCollapsed(editor, at: 0), "the opening ** stayed visible with the caret outside")

            editor.textView.setSelectedRange(NSRange(location: 4, length: 0))
            XCTAssertFalse(isCollapsed(editor, at: 0), "the ** stayed hidden with the caret inside the bold text")
        }
    }

    // MARK: - Lists

    func testEnterContinuesABulletAndANumberedItemAndATask() {
        let cases: [(String, String)] = [
            ("- milk", "- milk\n- "),
            ("* milk", "* milk\n* "),
            ("2. milk", "2. milk\n3. "),
            ("  - [x] milk", "  - [x] milk\n  - [ ] ")
        ]
        for (before, after) in cases {
            let editor = makeEditor()
            type(before, into: editor)
            XCTAssertTrue(pressEnter(in: editor), before)
            XCTAssertEqual(editor.textView.string, after)
        }
    }

    func testEnterOnAnEmptyItemEndsTheList() {
        let editor = makeEditor()
        type("- milk\n- ", into: editor)

        XCTAssertTrue(pressEnter(in: editor))

        XCTAssertEqual(editor.textView.string, "- milk\n\n")
    }

    func testEnterOutsideAListIsLeftAlone() {
        let editor = makeEditor()
        type("plain", into: editor)
        XCTAssertFalse(pressEnter(in: editor))
        XCTAssertEqual(editor.textView.string, "plain")
    }

    func testListEditingIsOffWhereTheHostDidNotAskForIt() {
        let editor = makeEditor(options: .init(verticalInset: 4))
        type("- milk", into: editor)

        XCTAssertFalse(pressEnter(in: editor))
        XCTAssertEqual(editor.textView.string, "- milk")
        XCTAssertFalse(editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertTab(_:))))
    }

    func testTabNestsAListLineUnderTheOneAboveButNotOtherText() {
        let editor = makeEditor()
        type("- milk\n- eggs", into: editor)
        XCTAssertTrue(editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertEqual(editor.textView.string, "- milk\n\t- eggs")

        let plain = makeEditor()
        type("plain", into: plain)
        XCTAssertFalse(plain.textView(plain.textView, doCommandBy: #selector(NSResponder.insertTab(_:))))
    }

    func testUpOnTheFirstLineHandsOverToTheHostAndElsewhereMovesTheCaret() {
        let editor = makeEditor()
        var handedOver = 0
        editor.onMoveUpFromFirstLine = { handedOver += 1 }
        type("first\nsecond", into: editor, caret: 3)

        XCTAssertTrue(editor.textView(editor.textView, doCommandBy: #selector(NSResponder.moveUp(_:))))
        XCTAssertEqual(handedOver, 1)

        editor.textView.setSelectedRange(NSRange(location: 8, length: 0))
        XCTAssertFalse(editor.textView(editor.textView, doCommandBy: #selector(NSResponder.moveUp(_:))))
        XCTAssertEqual(handedOver, 1)
    }

    // MARK: - Checkboxes

    func testToggleFlipsAnUncheckedBoxAndBack() {
        let editor = makeEditor()
        type("- [ ] milk", into: editor)

        editor.textViewDidToggleCheckbox(at: 0)
        XCTAssertEqual(editor.textView.string, "- [x] milk")

        editor.textViewDidToggleCheckbox(at: 0)
        XCTAssertEqual(editor.textView.string, "- [ ] milk")
    }

    /// A note and the daily note are two hosts of one editor, so a tab-indented
    /// task toggles the same way in both.
    func testANoteAndTheDailyNoteToggleATabIndentedTaskIdentically() throws {
        _ = NSApplication.shared
        let line = "- up\n\t- [ ] call back\nnext"
        var note = Note.makeNew(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
        note.content = line
        store.save(note)
        let noteWindow = NoteWindowController(note: note, store: store, clock: clock, onClosed: { _ in })
        defer { noteWindow.window?.close() }

        let isolated = IsolatedSettings()
        defer { isolated.tearDown() }
        let dailyWindow = DailyNoteWindowController(settings: isolated.settings, store: store, clock: clock)
        defer { dailyWindow.window?.close() }
        type(line, into: dailyWindow.editor)

        for editor in [noteWindow.editor, dailyWindow.editor] {
            editor.textViewDidToggleCheckbox(at: 8)
            XCTAssertEqual(editor.textView.string, "- up\n\t- [x] call back\nnext")
            editor.textViewDidToggleCheckbox(at: 8)
            XCTAssertEqual(editor.textView.string, line)
        }
    }

    func testToggleOnALineWithoutABracketChangesNothing() {
        let editor = makeEditor()
        type("no box here", into: editor)
        editor.textViewDidToggleCheckbox(at: 2)
        XCTAssertEqual(editor.textView.string, "no box here")
    }

    // MARK: - Slash menu

    func testSlashMenuEntriesUseTheInjectedClock() {
        let entries = MarkdownEditorController.dateTimeEntries(now: clock.now())
        XCTAssertEqual(entries.count, 3)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        XCTAssertEqual(entries[0].1, formatter.string(from: clock.now()))
        XCTAssertTrue(entries[2].1.hasPrefix(entries[0].1 + " "))
    }

    // MARK: - Text size

    func testChangingTheTextSizeRestylesTheText() {
        let editor = makeEditor("plain text")
        let original = MarkdownStyler.baseFontSize
        defer { MarkdownStyler.baseFontSize = original }

        MarkdownStyler.baseFontSize = original + 4
        editor.applyTextSize()

        let size = (editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize
        XCTAssertEqual(size, original + 4)
        XCTAssertEqual((editor.textView.typingAttributes[.font] as? NSFont)?.pointSize, original + 4)
    }

    func testANotesBodyThatStartsWithARuleIsNotFrontMatter() {
        let editor = makeEditor("---\n\n- a\n- b\n\n---\n", options: .note)
        XCTAssertNotNil(editor.textStorage.attribute(.mdBullet, at: 5, effectiveRange: nil), "the list under the rule is a list")

        editor.textView.setSelectedRange(NSRange(location: 12, length: 0))
        XCTAssertTrue(pressEnter(in: editor))
        XCTAssertEqual(editor.textView.string, "---\n\n- a\n- b\n- \n\n---\n")

        let file = makeEditor("---\ntitle: x\n---\n\n- a", options: .daily)
        XCTAssertNil(file.textStorage.attribute(.mdBullet, at: 4, effectiveRange: nil), "front matter is not a list")
    }
}
