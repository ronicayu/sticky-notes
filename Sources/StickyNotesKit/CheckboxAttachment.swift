import AppKit

extension NSAttributedString.Key {
    /// Marks the character range of a markdown checkbox prefix
    /// ("- [ ]" / "- [x]" with optional leading whitespace and trailing
    /// space) so the layout manager can hide it and the text view can
    /// overlay-draw a real checkbox in its place.
    static let checkboxRange = NSAttributedString.Key("checkboxRange")
    /// Bool attribute set on the same range. True if the box should render
    /// as checked.
    static let checkboxChecked = NSAttributedString.Key("checkboxChecked")
}

@MainActor
protocol TodoTextViewDelegate: AnyObject {
    func textViewDidToggleCheckbox(at charIndex: Int)
}

/// `NSTextView` subclass that paints a real checkbox over each markdown
/// `- [ ]` line and toggles the source character on click. The text storage
/// itself is never modified — the checkbox is purely a render layer.
final class TodoTextView: NSTextView {
    weak var todoDelegate: TodoTextViewDelegate?
    /// False for a note's body, which has no front matter to skip.
    var allowsFrontmatter = true

    /// Called after an input method's marked text is accepted as it stands. That
    /// path changes no characters, so AppKit sends no change notification for it.
    var didUnmarkText: (() -> Void)?

    override func unmarkText() {
        let hadMarkedText = hasMarkedText()
        super.unmarkText()
        if hadMarkedText { didUnmarkText?() }
    }

    /// Called as the view gives up focus, while its marked text is still there.
    var willResignFirstResponder: (() -> Void)?

    override func resignFirstResponder() -> Bool {
        willResignFirstResponder?()
        return super.resignFirstResponder()
    }

    private var checkboxElements: [NSRange: CheckboxAccessibilityElement] = [:]

    nonisolated static let leadingPaddingForCheckbox: CGFloat = 18

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawCheckboxes(in: dirtyRect)
    }

    /// The characters laid out inside `rect`, in view coordinates, so that walking attributes
    /// costs what is on screen and not the length of the note.
    private func characterRange(in rect: NSRect) -> NSRange {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage else { return NSRange(location: 0, length: 0) }
        let local = rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let glyphs = lm.glyphRange(forBoundingRect: local, in: tc)
        let characters = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return NSIntersectionRange(characters, NSRange(location: 0, length: storage.length))
    }

    private func drawCheckboxes(in dirtyRect: NSRect) {
        guard let storage = textStorage, let lm = layoutManager, let tc = textContainer else { return }
        let full = characterRange(in: dirtyRect)

        storage.enumerateAttribute(.checkboxRange, in: full, options: []) { value, range, _ in
            guard value is NSValue else { return }
            let isChecked = (storage.attribute(.checkboxChecked, at: range.location, effectiveRange: nil) as? Bool) ?? false

            // Use the bounding rect of the (transparent) marker chars: that's
            // the gutter where we paint the real checkbox.
            let markerRect = boundingRectInView(for: range, lm: lm, tc: tc)
            guard !markerRect.isEmpty else { return }

            let cbSize: CGFloat = 13
            let cbRect = NSRect(
                x: markerRect.minX + 1,
                y: middleOfText(at: range.location, lm: lm, storage: storage) - cbSize / 2,
                width: cbSize,
                height: cbSize
            )
            if !cbRect.intersects(dirtyRect) { return }
            drawCheckbox(in: cbRect, checked: isChecked)
        }
    }

    /// The height at which the letters of the line at `location` are centred, in view
    /// coordinates. The line's own rectangle is no guide: its extra height is all above
    /// the text.
    private func middleOfText(at location: Int, lm: NSLayoutManager, storage: NSTextStorage) -> CGFloat {
        let font = storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont
        return textContainerOrigin.y + lm.baseline(atCharacter: location) - (font?.capHeight ?? 9) / 2
    }

    private func drawCheckbox(in rect: NSRect, checked: Bool) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        if checked {
            NSColor(srgbRed: 0.27, green: 0.55, blue: 0.95, alpha: 1.0).setFill()
            path.fill()
            // NSTextView is flipped (y grows downward) — the V's bottom point
            // sits at maxY (the visual bottom in flipped coords) and the
            // top-right tip at minY (the visual top).
            let check = NSBezierPath()
            check.lineWidth = 1.6
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.move(to: NSPoint(x: rect.minX + 2.8, y: rect.midY + 0.2))
            check.line(to: NSPoint(x: rect.minX + 5.2, y: rect.maxY - 3.0))
            check.line(to: NSPoint(x: rect.maxX - 2.4, y: rect.minY + 3.0))
            NSColor.white.setStroke()
            check.stroke()
        } else {
            (Appearance.isDark ? NSColor.white.withAlphaComponent(0.6)
                               : NSColor.black.withAlphaComponent(0.55)).setStroke()
            path.lineWidth = 1.1
            path.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        if let charIdx = checkboxStartIndex(at: viewPoint) {
            todoDelegate?.textViewDidToggleCheckbox(at: charIdx)
            return
        }
        if handleLinkClick(at: viewPoint, event: event) { return }

        // ⌘-drag anywhere moves the note. The 22pt title strip is a precise
        // target for the most common physical action; this is the easy path.
        // (A ⌘-click on a link is handled above and never reaches here.)
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            window?.performDrag(with: event)
            onCommandDragEnded?()
            return
        }
        beginMouseSelection()
        super.mouseDown(with: event)
        endMouseSelection()
    }

    /// True from a mouse press in the text until the button is let go. The markers do not show
    /// or hide while it is, or the text would move sideways under the pointer that is selecting it.
    private(set) var isSelectingWithMouse = false
    /// Called when a press ends, so that the markers can settle on the selection it made.
    var onMouseSelectionEnded: (() -> Void)?

    func beginMouseSelection() { isSelectingWithMouse = true }

    func endMouseSelection() {
        guard isSelectingWithMouse else { return }
        isSelectingWithMouse = false
        onMouseSelectionEnded?()
    }

    /// Called after a ⌘-drag finishes, so the controller can snap the note.
    var onCommandDragEnded: (() -> Void)?

    /// Open a link on ⌘-click, or on a plain click when this editor doesn't
    /// have focus. Clicking a link in the note you're editing places the caret
    /// instead — the same split Obsidian uses, so a link never fights you for
    /// a click while you're writing.
    private func handleLinkClick(at point: NSPoint, event: NSEvent) -> Bool {
        let commandHeld = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        let focused = window?.firstResponder === self
        guard commandHeld || !focused else { return false }

        guard let storage = textStorage, let lm = layoutManager, let tc = textContainer else { return false }
        let container = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = lm.glyphIndex(for: container, in: tc, fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < lm.numberOfGlyphs else { return false }
        let index = lm.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return false }

        guard let value = storage.attribute(.link, at: index, effectiveRange: nil) else { return false }
        let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
        guard let url = url else { return false }

        // Wiki links need the note store to resolve, which the text view has
        // no business knowing about — hand them to whoever is listening.
        if let target = WikiLink.target(of: url) {
            NotificationCenter.default.post(
                name: TodoTextView.didClickWikiLink,
                object: self,
                userInfo: ["target": target]
            )
            return true
        }
        // An attachment reference is relative to the note's folder, which only
        // the controller can resolve — it owns the store.
        if url.scheme == nil {
            guard let resolved = attachmentResolver?(url.relativeString) else { return false }
            NSWorkspace.shared.open(resolved)
            return true
        }
        NSWorkspace.shared.open(url)
        return true
    }

    /// Posted when a `[[wiki link]]` is clicked. `userInfo["target"]` is the
    /// note name it points at.
    static let didClickWikiLink = Notification.Name("TodoTextView.didClickWikiLink")

    /// Turn pasteboard contents into an attachment and return the markdown to
    /// insert, or nil to let the paste proceed normally. Set by the controller,
    /// which owns the store the file has to be written next to.
    /// Where paste and the link key read from. The general pasteboard, except in tests.
    var pasteboard: NSPasteboard = .general

    var attachmentHandler: ((NSPasteboard) -> String?)?

    /// Turns a note-relative attachment path into a file URL. Set by the
    /// controller for the same reason as `attachmentHandler`.
    var attachmentResolver: ((String) -> URL?)?

    /// Paste handling, in order: a file or image becomes an attachment; a URL
    /// pasted over selected text wraps the selection in a markdown link, since
    /// that is the usual reason to paste a URL onto words; anything else
    /// pastes normally.
    override func paste(_ sender: Any?) {
        if let markdown = attachmentHandler?(pasteboard) {
            insertAsParagraph(markdown)
            return
        }
        if let markdown = richMarkdown(from: pasteboard) {
            insertText(markdown)
            return
        }
        let selection = selectedRange()
        guard selection.length > 0,
              let pasted = pasteboard.string(forType: .string)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              isLinkLike(pasted) else {
            pasteFromBoard(sender)
            return
        }

        let selected = (string as NSString).substring(with: selection)
        // Don't nest a link inside a link.
        guard !selected.contains("]("), !isLinkLike(selected) else {
            pasteFromBoard(sender)
            return
        }

        let replacement = "[\(selected)](\(pasted))"
        guard shouldChangeText(in: selection, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: selection, with: replacement)
        didChangeText()
        setSelectedRange(NSRange(location: selection.location + (replacement as NSString).length, length: 0))
    }

    private func pasteFromBoard(_ sender: Any?) {
        if pasteboard === NSPasteboard.general { super.paste(sender); return }
        _ = readSelection(from: pasteboard)
    }

    /// The Markdown for rich text or HTML on the pasteboard, or nil when it holds only plain text,
    /// text that is Markdown already, or a URL for the link rule below.
    private func richMarkdown(from pasteboard: NSPasteboard) -> String? {
        guard !hasMarkedText(), var markdown = RichPaste.markdown(from: pasteboard) else { return nil }
        let ns = string as NSString
        let selection = selectedRange()
        let lineStart = ns.lineRange(for: NSRange(location: selection.location, length: 0)).location
        // Inside a line a heading or list mark would turn the line into something else.
        if selection.location > lineStart && !markdown.contains("\n") { markdown = RichPaste.withoutBlockMarker(markdown) }
        return markdown
    }

    /// Plain text, whatever else is on the pasteboard: the text is put in as it is.
    override func pasteAsPlainText(_ sender: Any?) {
        guard !hasMarkedText(), let text = pasteboard.string(forType: .string) else {
            super.pasteAsPlainText(sender)
            return
        }
        insertText(text)
    }

    private func insertText(_ text: String) {
        let selection = selectedRange()
        guard shouldChangeText(in: selection, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: selection, with: text)
        didChangeText()
        setSelectedRange(NSRange(location: selection.location + (text as NSString).length, length: 0))
    }

    /// Drop the reference on its own line — an image sitting mid-sentence
    /// reads as a mistake.
    private func insertAsParagraph(_ markdown: String) {
        let selection = selectedRange()
        let ns = string as NSString
        var prefix = ""
        if selection.location > 0, ns.character(at: selection.location - 1) != 0x0A {
            prefix = "\n"
        }
        let text = prefix + markdown + "\n"
        guard shouldChangeText(in: selection, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: selection, with: text)
        didChangeText()
        setSelectedRange(NSRange(location: selection.location + (text as NSString).length, length: 0))
    }

    private func isLinkLike(_ candidate: String) -> Bool {
        guard !candidate.contains(" "), !candidate.contains("\n") else { return false }
        guard let url = URL(string: candidate), let scheme = url.scheme else { return false }
        return !scheme.isEmpty && url.host != nil
    }

    // MARK: - Markdown shortcuts

    /// The keys in `EditorShortcuts`. Handled here rather than through the main menu so they
    /// only apply while this editor has focus: the key is offered to every view in the window,
    /// so the title field and the find bar must not have it act on the body.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText(), let command = EditorShortcuts.command(for: event) else {
            return super.performKeyEquivalent(with: event)
        }
        return perform(command)
    }

    @discardableResult
    func perform(_ command: EditorCommand) -> Bool {
        switch command {
        case .bold: return apply { MarkdownEditing.toggleWrap($0, selection: $1, marker: "**") }
        case .italic: return apply { MarkdownEditing.toggleWrap($0, selection: $1, marker: "*") }
        case .code: return apply { MarkdownEditing.toggleWrap($0, selection: $1, marker: "`") }
        case .strikethrough: return apply { MarkdownEditing.toggleWrap($0, selection: $1, marker: "~~") }
        case .toggleTask:
            return apply { MarkdownEditing.toggleCheckbox($0, selection: $1, allowsFrontmatter: allowsFrontmatter) }
        case .heading(let level):
            return apply { MarkdownEditing.toggleHeading($0, selection: $1, level: level, allowsFrontmatter: allowsFrontmatter) }
        case .link:
            let clipboard = pasteboard.string(forType: .string)
            return apply { MarkdownEditing.link($0, selection: $1, clipboardURL: clipboard) }
        }
    }

    /// Run a transform through the undo-aware editing path so ⌘Z still works.
    private func apply(_ transform: (String, NSRange) -> MarkdownEditing.Edit) -> Bool {
        perform(transform(string, selectedRange()))
    }

    /// Make `edit` the text and the selection. Only the range that differs is replaced,
    /// as one change, so ⌘Z takes back what the key did and nothing else, and only that
    /// text is restyled. `didChangeText()` drives the delegate's usual restyle-and-save
    /// path, so there is nothing extra to notify.
    @discardableResult
    func perform(_ edit: MarkdownEditing.Edit) -> Bool {
        let change = edit.change(from: string)
        guard change.range.length > 0 || !change.replacement.isEmpty else {
            setSelectedRange(edit.selection)
            return true
        }
        // The text view undoes a change by selecting what it changed, which for a key that moves
        // several lines is a span of text the next keystroke would replace. The selection the
        // key started with comes back on undo and the one it ended with on redo.
        undoManager?.beginUndoGrouping()
        defer { undoManager?.endUndoGrouping() }
        registerSelection(restoring: selectedRange(), then: nil)
        guard shouldChangeText(in: change.range, replacementString: change.replacement) else { return false }
        textStorage?.replaceCharacters(in: change.range, with: change.replacement)
        didChangeText()
        registerSelection(restoring: nil, then: edit.selection)
        setSelectedRange(edit.selection)
        return true
    }

    /// An undo step that sets `restore` when it runs and leaves the opposite step for the way
    /// back. Undo runs the steps of a group last to first: the one registered before the text
    /// change sets the selection after the text is back, and the one registered after it does
    /// so after the text is redone.
    private func registerSelection(restoring restore: NSRange?, then other: NSRange?) {
        undoManager?.registerUndo(withTarget: self) { view in
            MainActor.assumeIsolated {
                if let restore = restore {
                    let length = view.textStorage?.length ?? 0
                    let location = min(restore.location, length)
                    view.setSelectedRange(NSRange(location: location, length: min(restore.length, length - location)))
                }
                view.registerSelection(restoring: other, then: restore)
            }
        }
    }

    // MARK: - Accessibility

    /// A checkbox is painted over the text, so VoiceOver would only read the
    /// "- [ ]" under it. Each one is also offered as a check box that reports
    /// whether it is checked and can be pressed.
    override func accessibilityChildren() -> [Any]? {
        guard let storage = textStorage else { return super.accessibilityChildren() }
        var markers: [NSRange] = []
        storage.enumerateAttribute(.checkboxRange, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
            if value is NSValue { markers.append(range) }
        }
        // An element is kept for as long as its box stays where it is, so
        // VoiceOver's cursor does not jump when something else changes.
        var kept: [NSRange: CheckboxAccessibilityElement] = [:]
        let boxes = markers.map { marker -> CheckboxAccessibilityElement in
            let element = checkboxElements[marker] ?? CheckboxAccessibilityElement(textView: self, markerRange: marker)
            kept[marker] = element
            return element
        }
        checkboxElements = kept
        guard !boxes.isEmpty else { return super.accessibilityChildren() }
        return (super.accessibilityChildren() ?? []) + boxes
    }

    /// True when a painted checkbox marker still covers exactly `marker`: the
    /// text may have changed since an element was made.
    func hasCheckbox(at marker: NSRange) -> Bool {
        guard let storage = textStorage, marker.length > 0, NSMaxRange(marker) <= storage.length else { return false }
        var effective = NSRange()
        guard storage.attribute(
            .checkboxRange, at: marker.location, longestEffectiveRange: &effective,
            in: NSRange(location: 0, length: storage.length)
        ) is NSValue else {
            return false
        }
        return NSEqualRanges(effective, marker)
    }

    /// The box whose marker starts at `location`, as drawn now.
    func isCheckboxChecked(at location: Int) -> Bool {
        guard let storage = textStorage, location < storage.length else { return false }
        return (storage.attribute(.checkboxChecked, at: location, effectiveRange: nil) as? Bool) ?? false
    }

    /// What the line says after its marker, without the Markdown around words.
    func checkboxTitle(afterMarker marker: NSRange) -> String {
        let text = string as NSString
        guard marker.upperBound <= text.length else { return "" }
        let line = text.lineRange(for: NSRange(location: marker.location, length: 0))
        guard line.upperBound >= marker.upperBound else { return "" }
        let rest = text.substring(with: NSRange(location: marker.upperBound, length: line.upperBound - marker.upperBound))
        return ["**", "~~", "`"]
            .reduce(rest) { $0.replacingOccurrences(of: $1, with: "") }
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where the box is on screen.
    func checkboxScreenFrame(of marker: NSRange) -> NSRect {
        guard hasCheckbox(at: marker), let lm = layoutManager, let tc = textContainer, let window = window else { return .zero }
        let inView = boundingRectInView(for: marker, lm: lm, tc: tc)
        return window.convertToScreen(convert(inView, to: nil))
    }

    /// The system's text menu with the formatting commands in front, so that what the keys do is
    /// there for someone who does not know them. The keys shown are those of `EditorShortcuts`.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard menu.items.first?.title != "Format" else { return menu }
        let format = NSMenu(title: "Format")
        let order: [EditorCommand] = [.bold, .italic, .strikethrough, .code, .link]
            + (1...6).map { EditorCommand.heading($0) } + [.toggleTask]
        for command in order {
            if case .heading(1) = command { format.addItem(.separator()) }
            if case .toggleTask = command { format.addItem(.separator()) }
            let item = NSMenuItem(title: command.title, action: #selector(formatMenuItemChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command
            if let shortcut = EditorShortcuts.all.first(where: { $0.command == command }) {
                item.keyEquivalent = shortcut.key
                item.keyEquivalentModifierMask = shortcut.modifiers
            }
            format.addItem(item)
        }
        let entry = NSMenuItem(title: "Format", action: nil, keyEquivalent: "")
        entry.submenu = format
        menu.insertItem(entry, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func formatMenuItemChosen(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? EditorCommand, !hasMarkedText() else { return }
        _ = perform(command)
    }

    /// Where the pointer is not the text cursor: an arrow over a checkbox, which a click toggles
    /// rather than edits, and a pointing hand over a link.
    func cursorRegions() -> [(rect: NSRect, cursor: NSCursor)] {
        guard let storage = textStorage, let lm = layoutManager, let tc = textContainer else { return [] }
        var regions: [(rect: NSRect, cursor: NSCursor)] = []
        let visible = visibleRect
        let full = characterRange(in: visible)
        storage.enumerateAttribute(.checkboxRange, in: full, options: []) { value, range, _ in
            guard value is NSValue else { return }
            let rect = self.boundingRectInView(for: range, lm: lm, tc: tc)
            if !rect.isEmpty, rect.intersects(visible) { regions.append((rect, .arrow)) }
        }
        storage.enumerateAttribute(.link, in: full, options: []) { value, range, _ in
            guard value != nil else { return }
            let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { rect, _ in
                let placed = rect.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)
                if placed.width > 0, placed.intersects(visible) { regions.append((placed, .pointingHand)) }
            }
        }
        return regions
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for region in cursorRegions() { addCursorRect(region.rect.intersection(visibleRect), cursor: region.cursor) }
    }

    override func didChangeText() {
        super.didChangeText()
        window?.invalidateCursorRects(for: self)
    }

    private func checkboxStartIndex(at point: NSPoint) -> Int? {
        guard let storage = textStorage, let lm = layoutManager, let tc = textContainer else { return nil }
        let full = characterRange(in: NSRect(x: bounds.minX, y: point.y - 1, width: bounds.width, height: 2))
        var hit: Int?
        storage.enumerateAttribute(.checkboxRange, in: full, options: []) { value, range, stop in
            guard value is NSValue else { return }
            let markerRect = self.boundingRectInView(for: range, lm: lm, tc: tc)
            if markerRect.isEmpty { return }
            if markerRect.contains(point) {
                hit = range.location
                stop.pointee = true
            }
        }
        return hit
    }

    private func boundingRectInView(for charRange: NSRange,
                                    lm: NSLayoutManager,
                                    tc: NSTextContainer) -> NSRect {
        let glyphRange = lm.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return .zero }
        var rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return rect
    }
}

/// What a checkbox element reads and does, on the main actor. Held by the
/// element, whose accessibility methods are not main-actor isolated in the SDK.
/// Only the main thread ever touches `textView`: VoiceOver asks on the main
/// thread, and every use goes through `MainActor.assumeIsolated`.
private final class CheckboxTarget: @unchecked Sendable {
    private weak var textView: TodoTextView?
    private let markerRange: NSRange

    @MainActor
    init(textView: TodoTextView, markerRange: NSRange) {
        self.textView = textView
        self.markerRange = markerRange
    }

    @MainActor var parent: TodoTextView? { textView }

    /// The text view, when the box this element stands for is still in it.
    @MainActor private var live: TodoTextView? {
        guard let textView = textView, textView.hasCheckbox(at: markerRange) else { return nil }
        return textView
    }

    @MainActor var frame: NSRect { textView?.checkboxScreenFrame(of: markerRange) ?? .zero }

    @MainActor var title: String? {
        guard let textView = live else { return nil }
        let title = textView.checkboxTitle(afterMarker: markerRange)
        return title.isEmpty ? "Task" : title
    }

    /// 1 when checked, 0 when not, nil when the box has moved.
    @MainActor var state: Int? {
        guard let textView = live else { return nil }
        return textView.isCheckboxChecked(at: markerRange.location) ? 1 : 0
    }

    @MainActor func toggle() -> Bool {
        guard let textView = live, let delegate = textView.todoDelegate else { return false }
        delegate.textViewDidToggleCheckbox(at: markerRange.location)
        return true
    }
}

/// One painted checkbox of a note, as VoiceOver sees it. It holds no state of
/// its own: the text view is asked each time, so it is right after an edit.
final class CheckboxAccessibilityElement: NSAccessibilityElement {
    private let target: CheckboxTarget

    @MainActor
    init(textView: TodoTextView, markerRange: NSRange) {
        target = CheckboxTarget(textView: textView, markerRange: markerRange)
        super.init()
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }

    override func accessibilityParent() -> Any? {
        let target = target
        return MainActor.assumeIsolated { target.parent }
    }

    override func accessibilityFrame() -> NSRect {
        let target = target
        return MainActor.assumeIsolated { target.frame }
    }

    override func accessibilityLabel() -> String? {
        let target = target
        return MainActor.assumeIsolated { target.title }
    }

    override func accessibilityValue() -> Any? {
        let target = target
        return MainActor.assumeIsolated { target.state }.map { NSNumber(value: $0) }
    }

    override func accessibilityPerformPress() -> Bool {
        let target = target
        guard MainActor.assumeIsolated({ target.toggle() }) else { return false }
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }
}
