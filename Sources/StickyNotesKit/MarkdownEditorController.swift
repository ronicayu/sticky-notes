import AppKit

/// The text a slash menu entry puts in place of the `/` that opened it.
final class SlashReplacement: NSObject {
    let slashLocation: Int
    let replacement: String

    init(slashLocation: Int, replacement: String) {
        self.slashLocation = slashLocation
        self.replacement = replacement
    }
}

/// The Markdown editor both note windows host: a `TodoTextView` on a TextKit 1
/// stack, restyled as the text changes, with markers that hide when the caret
/// is elsewhere, list continuation, slash commands, label completion and
/// checkbox toggling. It knows nothing about notes, files or windows; the host
/// feeds it text and listens to `onTextChange`.
@MainActor final class MarkdownEditorController: NSObject, NSTextViewDelegate, NSTextStorageDelegate, TodoTextViewDelegate {
    /// What differs between the editors that host this. The rest is shared.
    struct Options {
        var verticalInset: CGFloat
        var lineFragmentPadding: CGFloat?
        /// Turns off smart insert, text replacement and spelling correction.
        var quietSubstitutions = false
        /// Enter continues a list item and Tab indents it.
        var listEditing = false
        /// Typing `/` opens the date, time and block menu.
        var slashMenu = false
        /// The text is a whole file, which may start with YAML front matter. A note's body
        /// has had its front matter cut off already, so a `---` at its start is a rule.
        var hasFrontmatter = true

        static let note = Options(verticalInset: 8, listEditing: true, slashMenu: true, hasFrontmatter: false)
        static let daily = Options(
            verticalInset: 4,
            lineFragmentPadding: TodoTextView.leadingPaddingForCheckbox,
            quietSubstitutions: true,
            listEditing: true,
            slashMenu: true
        )
    }

    let textView: TodoTextView
    let textStorage: NSTextStorage
    let layoutManager: NSLayoutManager

    /// Called first on every user edit, before the text is restyled.
    var onTextChange: ((String) -> Void)?
    /// Called when showing or hiding markers changed how the text is laid out, which can change
    /// how tall it is.
    var onLayoutChange: (() -> Void)?
    /// Called when Up is pressed on the first line. Nil leaves the key alone.
    var onMoveUpFromFirstLine: (() -> Void)?
    /// The labels offered when a `#word` is typed. Nil turns the completion off.
    var labelProvider: (() -> [String])?
    /// Called with the label the person picked from the completion list.
    var onLabelTyped: ((String) -> Void)?
    /// The names offered after `[[`: the titles of the notes in the store, unless the host says
    /// otherwise. Nil turns the completion off.
    var linkTargetProvider: (() -> [WikiLink.Candidate])?

    private let options: Options
    private let clock: AppClock
    private let markerLayout = HiddenMarkerLayoutDelegate()
    let restyler = MarkdownRestyler()
    /// What has changed in the text since it was last styled: the text now at
    /// `range`, and how much longer the text became in all. Several edits are
    /// merged into the one range that holds them all. Nil when nothing changed.
    private var pendingEdit: (range: NSRange, changeInLength: Int)?
    private var orphanCheckQueued = false
    /// The selection the hidden markers were last worked out for. Markers away
    /// from it, and from what was restyled, are already right.
    private var visibilitySelection: NSRange?
    /// Whether the markers around the caret show. Off while the window is not key: nobody
    /// is editing then, so the note reads as finished text.
    private(set) var showsMarkersAtCaret = true
    /// A full restyle was asked for during a composition and is done when it ends.
    private var restyleWaitsForComposition = false
    private var labelPanel: LabelCompletionPanel?
    /// Character index of the `#` that opened the active completion, if any.
    private var labelTriggerStart: Int?
    /// Character index just after the `[[` that opened the active link completion, if any.
    private var linkTriggerStart: Int?

    init(text: String = "", store: NoteStore, clock: AppClock, options: Options) {
        self.options = options
        self.clock = clock
        textStorage = NSTextStorage(string: text)
        lastReportedText = text
        layoutManager = MarkdownLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        if let padding = options.lineFragmentPadding { container.lineFragmentPadding = padding }
        layoutManager.addTextContainer(container)

        textView = TodoTextView(frame: .zero, textContainer: container)
        super.init()

        textView.isRichText = false
        textView.allowsUndo = true
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 0, height: options.verticalInset)
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: MarkdownStyler.baseFontSize),
            .foregroundColor: MarkdownStyler.bodyTextColor
        ]
        textView.insertionPointColor = MarkdownStyler.bodyTextColor
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        if options.quietSubstitutions {
            textView.smartInsertDeleteEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            textView.isAutomaticSpellingCorrectionEnabled = false
        }
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        textView.delegate = self
        textStorage.delegate = self
        textView.todoDelegate = self
        textView.didUnmarkText = { [weak self] in self?.reportTextHeldBackWhileComposing() }
        textView.willResignFirstResponder = { [weak self] in self?.endComposition() }
        textView.onMouseSelectionEnded = { [weak self] in self?.refreshMarkerVisibility() }
        layoutManager.delegate = markerLayout
        textView.attachmentHandler = { [weak store] pasteboard in
            guard let store = store else { return nil }
            return Attachments.handlePaste(pasteboard, for: store)
        }
        textView.attachmentResolver = { [weak store] reference in
            guard let store = store else { return nil }
            return Attachments.resolve(reference, for: store)
        }
        linkTargetProvider = { [weak store] in store.map { WikiLink.completionCandidates(in: $0.loadActive()) } ?? [] }
        restyler.allowsFrontmatter = options.hasFrontmatter
        textView.allowsFrontmatter = options.hasFrontmatter
        restyle()
    }

    // MARK: - Styling

    /// Restyle the whole text and re-hide the markers the caret is not in.
    func restyle() {
        // Restyling resets the attributes of the input method's draft, which it draws with.
        guard !textView.hasMarkedText() else {
            restyleWaitsForComposition = true
            return
        }
        restyleWaitsForComposition = false
        let restyled = restyler.restyleAll(textStorage)
        pendingEdit = nil
        rehideMarkers(restyled: restyled, edit: nil)
    }

    /// Restyle after the text changed: only the paragraphs around the edits, or
    /// everything when nothing says what changed. While a composition (an input
    /// method's marked text) is open nothing is touched: restyling would reset the
    /// marked text's attributes. The restyle happens when it is committed.
    private func restyleAfterEdit() {
        guard !textView.hasMarkedText() else { return }
        if restyleWaitsForComposition {
            pendingEdit = nil
            restyle()
            return
        }
        guard let edit = pendingEdit else {
            restyle()
            return
        }
        pendingEdit = nil
        let restyled = restyler.restyle(textStorage, edited: edit.range, changeInLength: edit.changeInLength)
        rehideMarkers(restyled: restyled, edit: edit)
    }

    /// The text can change with no `textDidChange` after it: a composition cancelled
    /// with Escape or backspaced to nothing, Writing Tools, an inline prediction.
    /// When the turn of the run loop that made the change is over and the delegate
    /// has not been told, the restyle is done here.
    private func checkForUnreportedEdit() {
        guard !orphanCheckQueued else { return }
        orphanCheckQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.orphanCheckQueued = false
            self.reportTextHeldBackWhileComposing()
            if self.pendingEdit != nil && !self.textView.hasMarkedText() { self.restyleAfterEdit() }
        }
    }

    /// Hiding is a layout decision, so changing which markers are hidden has to
    /// invalidate the glyphs the layout manager already generated. Only the
    /// paragraphs around the caret, around where it was, and the ones just
    /// restyled can have changed; everywhere else the answer is still right.
    func refreshMarkerVisibility() {
        rehideMarkers(restyled: nil, edit: nil)
    }

    /// Follow the window's focus. When a click gives it focus the markers wait for the click to
    /// end, or the text would move under the pointer before the caret is placed.
    func setShowsMarkersAtCaret(_ shows: Bool, mouseIsDown: Bool? = nil) {
        guard shows != showsMarkersAtCaret else { return }
        showsMarkersAtCaret = shows
        guard shows, mouseIsDown ?? Self.isHandlingClick else { return refreshMarkerVisibility() }
        // A click outside the text places no caret and so refreshes nothing by itself.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.textView.isSelectingWithMouse else { return }
            self.refreshMarkerVisibility()
        }
    }

    /// The button can be up again by the time the click is handled, so the event counts too.
    private static var isHandlingClick: Bool {
        if NSEvent.pressedMouseButtons != 0 { return true }
        switch NSApp?.currentEvent?.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: return true
        default: return false
        }
    }

    /// `restyled` is the text whose attributes were just rewritten, which lost
    /// its hidden flags; `edit` is the change that came with it, so the old
    /// caret can be found in the new text.
    private func rehideMarkers(restyled: NSRange?, edit: (range: NSRange, changeInLength: Int)?) {
        // An edit is in flight: the text has moved but its markers have not been
        // restyled yet, and the restyle that follows will refresh once they have.
        guard pendingEdit == nil else { return }
        let selection = textView.selectedRange()
        let dirty = dirtyRanges(selection: selection, restyled: restyled, edit: edit)
        visibilitySelection = selection
        var touched = false
        for range in dirty ?? [NSRange(location: 0, length: textStorage.length)] {
            // A restyled range lost its flags and has no glyphs yet, so it is always refreshed;
            // elsewhere only a change in what is hidden touches the layout.
            let changed = MarkdownStyler.updateMarkerVisibility(
                in: textStorage, selection: showsMarkersAtCaret ? selection : nil, within: range)
            guard changed || restyled.map({ NSIntersectionRange($0, range).length > 0 }) == true else { continue }
            layoutManager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            touched = true
        }
        if touched {
            layoutManager.ensureLayout(for: layoutManager.textContainers[0])
            textView.window?.invalidateCursorRects(for: textView)
            onLayoutChange?()
        }
    }

    /// The text whose markers may need another look, or nil for all of it.
    private func dirtyRanges(
        selection: NSRange, restyled: NSRange?, edit: (range: NSRange, changeInLength: Int)?
    ) -> [NSRange]? {
        guard let previous = visibilitySelection else { return nil }
        let text = textStorage.string as NSString
        var before = previous
        if let edit = edit {
            let removedEnd = edit.range.location + edit.range.length - edit.changeInLength
            func moved(_ position: Int) -> Int {
                if position <= edit.range.location { return position }
                return position >= removedEnd ? position + edit.changeInLength : edit.range.location
            }
            let start = moved(previous.location)
            before = NSRange(location: start, length: max(0, moved(NSMaxRange(previous)) - start))
        }
        var ranges: [NSRange] = []
        var blocks: MarkdownBlocks?
        for around in [selection, before] {
            let start = min(around.location, text.length)
            let span = NSRange(location: start, length: min(around.length, text.length - start))
            if let known = restyler.chunkRange(around: span, length: text.length) {
                ranges.append(known)
            } else {
                let scanned = blocks ?? MarkdownBlocks(text, allowsFrontmatter: options.hasFrontmatter)
                blocks = scanned
                ranges.append(scanned.chunkRange(around: span))
            }
        }
        if ranges.count == 2, NSIntersectionRange(ranges[0], ranges[1]).length > 0 || ranges[0] == ranges[1] {
            ranges = [NSUnionRange(ranges[0], ranges[1])]
        }
        if let restyled = restyled {
            if restyled.length >= text.length { return nil }
            ranges.append(restyled)
        }
        return ranges
    }

    /// Repaint what depends on the system appearance. Note windows paint their
    /// own paper, so AppKit never does this for them.
    func applyColors() {
        textView.insertionPointColor = MarkdownStyler.bodyTextColor
        textView.typingAttributes[.foregroundColor] = MarkdownStyler.bodyTextColor
        restyle()
        textView.needsDisplay = true
    }

    /// Re-apply styling after the shared text size changes.
    func applyTextSize() {
        textView.font = NSFont.systemFont(ofSize: MarkdownStyler.baseFontSize)
        restyle()
    }

    /// Show text that arrived from outside. Setting the storage directly does
    /// not call the delegate, so this never counts as an edit.
    func replaceText(_ text: String) {
        let oldSelection = textView.selectedRange()
        lastReportedText = text
        textStorage.replaceCharacters(in: NSRange(location: 0, length: textStorage.length), with: text)
        // The recorded undo operations refer to ranges in the text we just
        // threw away; replaying them against the new string garbles it.
        textView.undoManager?.removeAllActions()
        restyle()
        textView.setSelectedRange(NSRange(location: min(oldSelection.location, textStorage.length), length: 0))
    }

    // MARK: - NSTextViewDelegate

    /// True while the app edits the text itself, such as ticking a task. The
    /// person's caret may sit after a `/` or a `#wo`, and an edit they did not
    /// make must not open a menu for it.
    var isEditingProgrammatically = false

    /// A change arrived while an input method was composing and was not passed on.
    private var textHeldBackWhileComposing = false

    /// The text last handed to `onTextChange`, or put in by `replaceText`. A change
    /// that leaves the text equal to it is not an edit: a cancelled composition
    /// must not make the document save a note the person did not change.
    private var lastReportedText: String

    private func reportText() {
        let text = textView.string
        guard text != lastReportedText else { return }
        lastReportedText = text
        onTextChange?(text)
    }

    /// End an input method's composition that has not been committed, keeping the
    /// draft as typed, and hand the text to the document. Call it before anything
    /// that saves or hides the text, because the input method may never commit.
    func endComposition() {
        if textView.hasMarkedText() { textView.unmarkText() }
        reportTextHeldBackWhileComposing()
        if restyleWaitsForComposition && !textView.hasMarkedText() { restyle() }
    }

    /// Pass on text that was held back during a composition, once nothing is
    /// marked any more. A composition can end without a change notification.
    private func reportTextHeldBackWhileComposing() {
        guard textHeldBackWhileComposing, !textView.hasMarkedText() else { return }
        textHeldBackWhileComposing = false
        reportText()
        restyleAfterEdit()
    }

    func textDidChange(_ notification: Notification) {
        // Marked text is an input method's draft (unfinished pinyin, for one). It
        // is not the person's text yet, so the document must not save it.
        guard !textView.hasMarkedText() else {
            textHeldBackWhileComposing = true
            return
        }
        textHeldBackWhileComposing = false
        reportText()
        restyleAfterEdit()
        guard !isEditingProgrammatically else { return }
        if options.slashMenu { detectSlashTrigger() }
        if detectLinkTrigger() { return }
        detectLabelTrigger()
    }

    /// Remembers what was edited, for the restyle that follows. The storage calls
    /// this on the main thread, while it is still processing the edit, so nothing
    /// here may change the text or its attributes.
    nonisolated func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange, changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            pendingEdit = Self.merged(pendingEdit, with: (editedRange, delta))
            checkForUnreportedEdit()
        }
    }

    /// The one edit that stands for `first` followed by `second`: the range that
    /// holds both, with `first` moved to where `second` left it.
    private static func merged(
        _ first: (range: NSRange, changeInLength: Int)?, with second: (range: NSRange, changeInLength: Int)
    ) -> (range: NSRange, changeInLength: Int) {
        guard let first = first else { return second }
        let removedEnd = second.range.location + second.range.length - second.changeInLength
        func moved(_ position: Int) -> Int {
            if position <= second.range.location { return position }
            return position >= removedEnd ? position + second.changeInLength : second.range.location
        }
        let start = min(moved(first.range.location), second.range.location)
        let end = max(moved(NSMaxRange(first.range)), NSMaxRange(second.range))
        return (NSRange(location: start, length: end - start), first.changeInLength + second.changeInLength)
    }

    /// A caret never rests inside a list line's hidden indent or its marker, checkbox and
    /// the spaces after it: one arrow press crosses each of them, as it crosses one
    /// character. Moving forward lands after the run, moving back before it.
    func textView(
        _ textView: NSTextView, willChangeSelectionFromCharacterRange oldSelectedCharRange: NSRange,
        toCharacterRange newSelectedCharRange: NSRange
    ) -> NSRange {
        let target = newSelectedCharRange
        guard textView === self.textView, !MarkdownStyler.showsSource, textStorage.length > 0,
              !textView.hasMarkedText() else { return target }
        if target.length == 0 {
            // A click left of a line whose marker is hidden means the start of the words that show.
            if self.textView.isSelectingWithMouse, let end = endOfHiddenMarker(openingLineAt: target.location) {
                return NSRange(location: end, length: 0)
            }
            guard let run = atomicRun(containing: target.location), run.location < target.location else { return target }
            return NSRange(location: target.location > oldSelectedCharRange.location ? NSMaxRange(run) : run.location, length: 0)
        }
        // A selection takes in the whole of a marker or an indent it reaches into, so that what
        // it covers is what is drawn as covered.
        var start = target.location
        var end = NSMaxRange(target)
        if let run = atomicRun(containing: start), run.location < start { start = run.location }
        if let run = atomicRun(containing: end), run.location < end { end = NSMaxRange(run) }
        return NSRange(location: start, length: end - start)
    }

    private func endOfHiddenMarker(openingLineAt location: Int) -> Int? {
        guard location < textStorage.length,
              textStorage.attribute(.mdHidden, at: location, effectiveRange: nil) != nil,
              (textStorage.string as NSString).lineRange(for: NSRange(location: location, length: 0)).location == location
        else { return nil }
        var run = NSRange()
        textStorage.attribute(
            .mdHidden, at: location, longestEffectiveRange: &run, in: NSRange(location: 0, length: textStorage.length))
        return NSMaxRange(run)
    }

    /// The hidden indent, marker or checkbox that `location` is in or at the end of, if any.
    private func atomicRun(containing location: Int) -> NSRange? {
        guard location > 0, location < textStorage.length,
              textStorage.attribute(.mdAtomic, at: location, effectiveRange: nil) != nil else { return nil }
        var run = NSRange()
        textStorage.attribute(
            .mdAtomic, at: location, longestEffectiveRange: &run, in: NSRange(location: 0, length: textStorage.length))
        return run
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if pendingEdit != nil {
            // Typing moves the caret before it reports the change, and that report
            // restyles. If none comes, the check restyles instead.
            checkForUnreportedEdit()
        } else if !textView.isSelectingWithMouse {
            refreshMarkerVisibility()
        }
        // Caret moved away from the active `#word` → kill the panel.
        if labelTriggerStart != nil { detectLabelTrigger() }
        if linkTriggerStart != nil { _ = detectLinkTrigger() }
    }

    /// Body editor key handling.
    /// - While the label list is up, arrows, Enter, Tab and Escape drive it.
    /// - Escape otherwise closes the find bar, then ends editing.
    /// - Up on the first line hands over to the host (the title).
    /// - Return, Tab, Shift-Tab and Backspace on a list item or a quote line do
    ///   what `ListEditing` says; anywhere else they keep their normal meaning.
    ///   None of it runs while an input method has marked text.
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard textView === self.textView else { return false }

        if let panel = labelPanel, panel.isVisible {
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                panel.selectNext()
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                panel.selectPrevious()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
               commandSelector == #selector(NSResponder.insertTab(_:)) {
                if panel.acceptSelection() { return true }
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                dismissLabelCompletion()
                return true
            }
        }

        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            return handleEscape()
        }

        if commandSelector == #selector(NSResponder.moveUp(_:)), let handOver = onMoveUpFromFirstLine {
            let selection = textView.selectedRange()
            let str = textView.string as NSString
            let firstNewline = str.range(of: "\n")
            let onFirstLine = firstNewline.location == NSNotFound || selection.location <= firstNewline.location
            guard onFirstLine else { return false }
            handOver()
            return true
        }

        guard options.listEditing, !self.textView.hasMarkedText(), let key = Self.listKey(for: commandSelector) else {
            return false
        }
        if key == .backspace && !ListEditing.backspaceMayApply(in: self.textView.string, at: self.textView.selectedRange()) {
            return false
        }
        guard let edit = ListEditing.handle(
            key, in: self.textView.string, selection: self.textView.selectedRange(), allowsFrontmatter: options.hasFrontmatter) else {
            return false
        }
        return self.textView.perform(edit)
    }

    private static func listKey(for selector: Selector) -> ListEditing.Key? {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): return .newline
        case #selector(NSResponder.insertTab(_:)): return .tab
        case #selector(NSResponder.insertBacktab(_:)): return .backtab
        case #selector(NSResponder.deleteBackward(_:)): return .backspace
        default: return nil
        }
    }

    /// Escape with no label list open. Left to AppKit it would pop the system
    /// word-completion list, so it closes the find bar if one is up and
    /// otherwise ends editing. An input method owns Escape while it composes.
    private func handleEscape() -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if let scrollView = textView.enclosingScrollView, scrollView.isFindBarVisible {
            let hide = NSMenuItem()
            hide.tag = NSTextFinder.Action.hideFindInterface.rawValue
            textView.performTextFinderAction(hide)
        } else {
            textView.window?.makeFirstResponder(nil)
        }
        return true
    }

    // MARK: - TodoTextViewDelegate

    /// Flip the bracket character (`[ ]` ↔ `[x]`) inside the markdown source
    /// for the checkbox at the given character index. The checkbox visual is
    /// re-rendered when the change reaches `textDidChange`.
    func textViewDidToggleCheckbox(at charIndex: Int) {
        let blocks = MarkdownBlocks(textStorage.string, allowsFrontmatter: options.hasFrontmatter)
        guard charIndex >= 0, charIndex <= textStorage.length,
              let box = blocks.lines[blocks.lineIndex(at: charIndex)].checkbox else { return }
        let range = NSRange(location: box.location + 1, length: 1)
        let current = (textStorage.string as NSString).substring(with: range)
        let replacement = current == " " ? "x" : " "
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
    }

    // MARK: - Slash commands

    private static let dateFormatter = slashFormatter("yyyy-MM-dd")
    private static let timeFormatter = slashFormatter("HH:mm")

    private static func slashFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = format
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    /// The date and time entries every slash menu offers, as (menu title, text).
    static func dateTimeEntries(now: Date) -> [(String, String)] {
        let date = dateFormatter.string(from: now)
        let time = timeFormatter.string(from: now)
        let dateTime = "\(date) \(time)"
        return [
            ("Date  →  \(date)", date),
            ("Time  →  \(time)", time),
            ("Date + Time  →  \(dateTime)", dateTime)
        ]
    }

    private func detectSlashTrigger() {
        let selection = textView.selectedRange()
        guard selection.length == 0, selection.location > 0 else { return }
        let str = textView.string as NSString
        guard selection.location <= str.length else { return }
        let lastChar = str.substring(with: NSRange(location: selection.location - 1, length: 1))
        guard lastChar == "/" else { return }

        if selection.location > 1 {
            let prev = str.substring(with: NSRange(location: selection.location - 2, length: 1))
            let allowed: Set<String> = ["\n", " ", "\t"]
            if !allowed.contains(prev) { return }
        }

        let slashLocation = selection.location - 1
        DispatchQueue.main.async { [weak self] in
            self?.showSlashMenu(at: slashLocation)
        }
    }

    private func showSlashMenu(at slashLocation: Int) {
        let entries = MarkdownEditorController.dateTimeEntries(now: clock.now()) + [
            ("To-do  →  - [ ] ", "- [ ] "),
            ("Divider  →  ---", "---"),
            ("Heading  →  # ", "# "),
            ("Subheading  →  ## ", "## ")
        ]

        let menu = NSMenu()
        menu.font = NSFont.systemFont(ofSize: 12)
        for (title, replacement) in entries {
            let item = NSMenuItem(
                title: title,
                action: #selector(insertSlashCommand(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = SlashReplacement(slashLocation: slashLocation, replacement: replacement)
            menu.addItem(item)
        }

        guard let container = textView.textContainer else { return }
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: slashLocation, length: 1),
            actualCharacterRange: nil
        )
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        let popPoint = NSPoint(x: rect.minX, y: rect.maxY + 2)
        menu.popUp(positioning: nil, at: popPoint, in: textView)
    }

    @objc private func insertSlashCommand(_ sender: NSMenuItem) {
        guard let cmd = sender.representedObject as? SlashReplacement else { return }
        let len = textStorage.length
        let loc = cmd.slashLocation
        guard loc >= 0, loc < len else { return }
        let existing = (textView.string as NSString).substring(with: NSRange(location: loc, length: 1))
        guard existing == "/" else { return }

        let range = NSRange(location: loc, length: 1)
        guard textView.shouldChangeText(in: range, replacementString: cmd.replacement) else { return }
        textStorage.replaceCharacters(in: range, with: cmd.replacement)
        textView.didChangeText()
        let inserted = (cmd.replacement as NSString).length
        textView.setSelectedRange(NSRange(location: loc + inserted, length: 0))
    }

    // MARK: - Label completion

    /// How far back from the caret a `#` can be and still start a label. A label is
    /// a word, and a paragraph of Chinese has no spaces to end the scan at, so
    /// without a limit every keystroke walked back to the start of the paragraph.
    static let labelTriggerReach = 64

    /// Look back from the caret for an active `#word` token and either show
    /// or update the completion panel. Dismiss it when the cursor leaves
    /// the token's span.
    private func detectLabelTrigger() {
        guard labelProvider != nil else { return }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { dismissLabelCompletion(); return }
        // The storage's own string: no copy of the document per keystroke.
        let str = textStorage.mutableString
        let cursor = min(selection.location, str.length)
        let limit = max(0, cursor - Self.labelTriggerReach)

        func isSpace(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0x0A }

        var i = cursor - 1
        while i >= limit {
            let unit = str.character(at: i)
            if unit == 0x23 {  // "#"
                if i == 0 || isSpace(str.character(at: i - 1)) {
                    let typedLen = cursor - i - 1
                    let typed = typedLen > 0
                        ? str.substring(with: NSRange(location: i + 1, length: typedLen))
                        : ""
                    showLabelCompletion(at: i, typed: typed)
                    return
                }
                dismissLabelCompletion()
                return
            }
            // Spaces / newlines end the token.
            if isSpace(unit) {
                dismissLabelCompletion()
                return
            }
            i -= 1
        }
        dismissLabelCompletion()
    }

    private func showLabelCompletion(at hashLocation: Int, typed: String) {
        let normalizedQuery = NoteLabel.normalize(typed)
        let known = labelProvider?() ?? []
        let filtered: [String]
        if normalizedQuery.isEmpty {
            filtered = known
        } else {
            filtered = known.filter { $0.contains(normalizedQuery) }
        }

        var items: [LabelCompletionPanel.Item] = filtered.map { .existing($0) }
        if !normalizedQuery.isEmpty && !known.contains(normalizedQuery) {
            items.append(.create(normalizedQuery))
        }
        if items.isEmpty {
            dismissLabelCompletion()
            return
        }

        let panel = completionPanel()
        labelTriggerStart = hashLocation
        panel.setItems(items)
        positionLabelPanel(panel, below: hashLocation)
        if !panel.isVisible {
            panel.orderFront(nil)
        }
    }

    private func completionPanel() -> LabelCompletionPanel {
        if let panel = labelPanel { return panel }
        let panel = LabelCompletionPanel()
        panel.onAccept = { [weak self] item in
            if case .link(let name) = item {
                self?.acceptLinkCompletion(name)
            } else {
                self?.acceptLabelCompletion(item)
            }
        }
        labelPanel = panel
        return panel
    }

    var isShowingLabelCompletion: Bool { labelPanel?.isVisible == true }

    func dismissLabelCompletion() {
        if let panel = labelPanel, panel.isVisible { panel.orderOut(nil) }
        labelTriggerStart = nil
        linkTriggerStart = nil
    }

    private func positionLabelPanel(_ panel: LabelCompletionPanel, below charIndex: Int) {
        guard let win = textView.window, let container = textView.textContainer else { return }
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: charIndex, length: 1),
            actualCharacterRange: nil
        )
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        // Convert from textView (flipped) → window → screen.
        let belowInTextView = NSPoint(x: rect.minX, y: rect.maxY + 2)
        let inWindow = textView.convert(belowInTextView, to: nil)
        let screenPoint = win.convertPoint(toScreen: inWindow)
        var frame = panel.frame
        // Place panel so its TOP edge sits at the caret line.
        frame.origin = NSPoint(x: screenPoint.x, y: screenPoint.y - frame.size.height)
        panel.setFrame(frame, display: false)
    }

    private func acceptLabelCompletion(_ item: LabelCompletionPanel.Item) {
        guard let start = labelTriggerStart else { return }
        let cursor = textView.selectedRange().location
        let length = max(0, cursor - start)
        guard start + length <= textStorage.length else {
            dismissLabelCompletion()
            return
        }
        let range = NSRange(location: start, length: length)
        if textView.shouldChangeText(in: range, replacementString: "") {
            textStorage.replaceCharacters(in: range, with: "")
            textView.didChangeText()
        }
        onLabelTyped?(item.labelName)
        dismissLabelCompletion()
    }

    // MARK: - Link completion

    /// How far back from the caret a `[[` can be and still open a link.
    static let linkTriggerReach = 80

    /// After `[[` and some letters, offer the names of the notes. True while the list is up.
    /// Nothing is offered once the target holds a `|` or a `#`, which are an alias and a
    /// heading, or when the link has been closed.
    @discardableResult
    private func detectLinkTrigger() -> Bool {
        guard let provider = linkTargetProvider else { return false }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { dismissLinkCompletion(); return false }
        let str = textStorage.mutableString
        let cursor = min(selection.location, str.length)
        let limit = max(0, cursor - Self.linkTriggerReach)

        var i = cursor - 1
        while i >= limit {
            let unit = str.character(at: i)
            if unit == 0x0A || unit == 0x5D || unit == 0x7C || unit == 0x23 { break }
            if unit == 0x5B, i > 0, str.character(at: i - 1) == 0x5B {
                let start = i + 1
                let typed = str.substring(with: NSRange(location: start, length: cursor - start))
                guard !isInCode(at: i - 1) else { break }
                let found = WikiLink.matches(for: typed, in: provider())
                guard !found.isEmpty else { break }
                showLinkCompletion(found, openedAt: i - 1, start: start)
                return true
            }
            i -= 1
        }
        if linkTriggerStart != nil { dismissLabelCompletion() }
        return false
    }

    private func dismissLinkCompletion() {
        if linkTriggerStart != nil { dismissLabelCompletion() }
    }

    /// Whether `location` is in a fenced, indented or verbatim block, or in a code span.
    private func isInCode(at location: Int) -> Bool {
        let text = textStorage.string as NSString
        let blocks = MarkdownBlocks(text, allowsFrontmatter: options.hasFrontmatter)
        let line = blocks.lines[blocks.lineIndex(at: location)]
        switch line.kind {
        case .code, .fence, .rawBlock, .frontmatter: return true
        default: break
        }
        let before = text.substring(with: NSRange(location: line.range.location, length: max(0, location - line.range.location)))
        return before.filter { $0 == "`" }.count % 2 == 1
    }

    private func showLinkCompletion(_ candidates: [WikiLink.Candidate], openedAt bracket: Int, start: Int) {
        let panel = completionPanel()
        labelTriggerStart = nil
        linkTriggerStart = start
        offeredCandidates = candidates
        panel.setItems(candidates.map { .link($0.name) })
        positionLabelPanel(panel, below: bracket)
        if !panel.isVisible { panel.orderFront(nil) }
    }

    /// The names on offer while a link is being typed, for tests.
    var offeredLinkNames: [String] {
        guard linkTriggerStart != nil, labelPanel?.isVisible == true else { return [] }
        return labelPanel?.items.map(\.labelName) ?? []
    }

    private var offeredCandidates: [WikiLink.Candidate] = []

    private func acceptLinkCompletion(_ picked: String) {
        guard let start = linkTriggerStart else { return }
        let name = offeredCandidates.first { $0.name == picked }?.insertion ?? WikiLink.safeTarget(picked)
        let cursor = textView.selectedRange().location
        guard cursor >= start, cursor <= textStorage.length else {
            dismissLabelCompletion()
            return
        }
        dismissLabelCompletion()
        let text = textStorage.string as NSString
        let closed = text.length >= cursor + 2 && text.substring(with: NSRange(location: cursor, length: 2)) == "]]"
        let range = NSRange(location: start, length: cursor - start)
        let replacement = closed ? name : name + "]]"
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: start + (name as NSString).length + 2, length: 0))
    }
}
