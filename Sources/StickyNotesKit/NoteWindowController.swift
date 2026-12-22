import AppKit

@MainActor
final class NoteWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NoteDragZoneDelegate {
    /// The note's text, labels and file. The window draws it and forwards
    /// every change to it; none of the save rules live here.
    let noteDocument: NoteDocument
    private var note: Note { noteDocument.buffer }
    private let store: NoteStore
    /// Where this Mac keeps the window: the note's file holds none of it.
    private let layoutStore: DeviceLayoutStore
    private var geometry: NoteLayout
    /// Set while the window shows somewhere other than where `geometry` puts it,
    /// because the screen that held the note is gone: the frame it shows, clamped
    /// onto a screen that exists. `geometry` and the layout keep the person's own
    /// frame, so the note goes back when the screen does. The person moving or
    /// resizing the note ends this and makes where it is now their choice.
    private var standInFrame: NSRect?
    /// True while the controller itself moves the window, so the move is not the
    /// person's.
    private var isPlacingItself = false
    /// How many of the person's own commands (arrange, resize by VoiceOver, snapping) are moving the window.
    private var personActionDepth = 0
    /// Whether the person is dragging or resizing the window now. A test replaces it.
    var isPersonDraggingOrResizing: (() -> Bool)?
    /// The visible frame of every screen. A test replaces it to add and remove screens.
    var visibleScreenFrames: () -> [NSRect] = { NSScreen.screens.map(\.visibleFrame) }
    private let clock: AppClock
    private let scheduler: Scheduler
    private let onClosed: (UUID) -> Void
    /// Called when the user archives this note, with everything needed to put
    /// it back exactly where it was.
    var onArchived: ((Note) -> Void)?
    /// Called when closing was refused because the text could not be saved.
    /// The argument runs the close again.
    var onCloseRefused: ((_ retry: @escaping () -> Void) -> Void)?
    /// Called when the note has just been collapsed.
    var onCollapsed: (() -> Void)?
    /// Called when a label was removed with its chip, with what puts it back.
    var onLabelRemoved: ((_ label: String, _ restore: @escaping () -> Void) -> Void)?
    /// Called when an untouched note was swept away because focus left it.
    var onEmptyNoteRemoved: ((Note) -> Void)?
    /// Called when the note left the active folder under typed text, and the text
    /// was written where the note went.
    var onTextKept: ((NoteDocument.KeptIn) -> Void)?

    /// How long a motion of the given nominal length lasts. Reduce Motion makes
    /// every one of them instant; a test replaces it to choose either case.
    var motionDuration: (TimeInterval) -> TimeInterval = { Appearance.animationDuration($0) }

    /// Where the menu-bar icon is, in screen coordinates, when it can be found.
    /// An archived note fades toward it.
    var archiveDestination: (() -> NSRect?)?

    /// The two motions of a note's life: it fades in when it is made, and fades
    /// out when it is archived.
    static let appearDuration: TimeInterval = 0.12
    static let archiveFadeDuration: TimeInterval = 0.12
    /// Hiding and showing a note fade it over the same time.
    static let visibilityDuration: TimeInterval = 0.12
    /// Collapse, expand and arrange ease the window to its new frame.
    static let moveDuration: TimeInterval = 0.18
    static let appearScale: CGFloat = 0.98
    static let appearAnimationKey = "noteAppear"

    /// True from the moment an archived note starts fading until its window is
    /// gone. The fade moves the window, which is not the person putting it
    /// somewhere, so none of it is recorded as the note's place.
    private(set) var isFadingOut = false

    /// Labels currently on this note. Read by the app delegate to decide
    /// whether the window belongs on screen under the label filter.
    var labels: [String] { note.labels }

    /// Identity of the note this window is showing.
    var noteId: UUID { note.id }

    /// The collapsed title bar is all you can see of a collapsed note, so a
    /// task list shows its remaining count there. Every path that changes the
    /// title or the body routes through here so the two can't drift apart.
    private func refreshCollapsedTitle() {
        // Most notes start in the body and have no title: the bar shows the first
        // line then, as the quick switcher does.
        let shown = NoteSearch.barSummary(of: note)
        let name = shown.isEmpty ? "Untitled" : shown
        guard let progress = MarkdownEditing.checkboxProgress(in: note.content) else {
            titleLabel.text = shown
            titleLabel.spokenTitle = name
            return
        }
        let count = "\(progress.done)/\(progress.total)"
        titleLabel.text = shown.isEmpty ? count : "\(shown)   \(count)"
        titleLabel.spokenTitle = "\(name), \(progress.done) of \(progress.total) tasks done"
    }

    private let dragZone: NoteDragZone
    private let expandButton: NSButton
    private let archiveButton: NSButton
    private let colorButton: NSButton
    private let pin = PinControl()
    private let pinButton: NSButton
    let titleField: FlushLeftTextField            // editable; visible expanded
    private let titleLabel: CenteredTitleLabel    // read-only; visible collapsed
    let dateLabel: NSTextField
    let footerView: NSView
    let labelButton: NSButton
    let versionsButton: NSButton
    /// Zero while the merge mark is hidden, so that it takes no room from the label chips.
    private let versionsWidth: NSLayoutConstraint
    let labelStack: NSStackView
    /// The gap between the chips and the date: none while there are no chips.
    private let dateAfterLabels: NSLayoutConstraint
    /// Container that holds titleField + scrollView + footer. We collapse the
    /// note by forcing this view's height to 0; otherwise its subviews'
    /// constraints would keep dictating the window's minimum content height.
    private let bodyContainer: NSView
    private var bodyHeightZeroConstraint: NSLayoutConstraint!

    /// The title is seven points above the body, so it follows the text size.
    static var titleExpandedFont: NSFont {
        NSFont.systemFont(ofSize: MarkdownStyler.baseFontSize + 7, weight: .bold)
    }
    private static let titleCollapsedFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    private var dragZoneHeightConstraint: NSLayoutConstraint!
    private var titleHeightConstraint: NSLayoutConstraint!

    /// The Markdown editor this window hosts.
    let editor: MarkdownEditorController
    var textView: TodoTextView { editor.textView }
    private let scrollView: NSScrollView
    private let backgroundView: HoverTrackingView
    private let resizeGrip = ResizeGripView()

    private var preCollapseHeight: CGFloat
    private var isHovering = false
    /// Whether the footer row is showing. It shows while the pointer is over the
    /// note or the note is key.
    private(set) var isFooterShown = false
    /// The pending fit of the height to the text. One is enough for any number of
    /// edits in the same run-loop turn.
    private var autoHeightTask: ScheduledWork?
    /// True while the person's own collapse or expand moves the window, which is
    /// not a resize by hand.
    private var isTogglingCollapse = false
    /// How many animations of the window's frame are running. Their frames on the
    /// way are not places the person chose; the end frame is recorded up front.
    private var frameAnimationDepth = 0
    /// An edit came while the window was moving; the fit waits for the end of it.
    private var fitWhenAnimationEnds = false
    /// True from the start of a fade-out for hiding until the window is ordered out.
    private var isHiding = false
    private var visibilityGeneration = 0

    /// True when this note was never touched and holds nothing: the shape a
    /// mis-pressed ⌘⇧S leaves behind.
    var isAbandonedCapture: Bool { noteDocument.isAbandonedCapture }

    /// True once a file exists for this note. A new note has none until it is
    /// typed into, and is not gone for lacking one.
    var hasFile: Bool { noteDocument.hasFile }

    /// Try to write the note again, after the debounce.
    func requestSave() { noteDocument.requestSave() }

    /// The note's file is gone and its text could not be written anywhere.
    var isStranded: Bool { noteDocument.isStranded }
    var fileCannotBeRead: Bool { noteDocument.fileCannotBeRead }
    var fileNotDownloaded: Bool { noteDocument.fileNotDownloaded }

    /// Discard without archiving. Used for abandoned captures, which should
    /// leave no trace at all. Text that arrived from outside since the window
    /// was opened is on screen now, and the note stays.
    func discardAbandonedCapture(offeringUndo: Bool = false) {
        closeThroughDocument(.discard, offeringUndo: offeringUndo)
    }

    /// Side of a chrome button's hit area. The glyph inside stays small.
    static let chromeHitSize: CGFloat = 24
    /// Height of the chrome strip when expanded: tall enough that a chrome
    /// button's whole hit area is inside it.
    static let chromeHeight: CGFloat = chromeHitSize
    /// Space between the chrome strip's neighbours, as the constraints set them.
    private static let bodyTopGap: CGFloat = 2
    private static let bodyBottomGap: CGFloat = 2
    private static let footerHeight: CGFloat = chromeHitSize
    private static let footerBottomInset: CGFloat = 7
    /// Where the body's text starts: the scroll view's inset plus the 5 pt of padding a
    /// text container adds. The title and the footer line up with it.
    private static let textInset: CGFloat = 19
    /// Room kept between a note that grew with its text and the edge of the screen.
    static let autoHeightMargin: CGFloat = 40
    /// Lines of body text an expanded note always shows.
    private static let minimumBodyLines: CGFloat = 3

    /// Smallest height of an expanded note: every fixed part of the layout (chrome
    /// strip, title row, footer) plus room for three lines of body text at the
    /// current text size. It is also what keeps an open note clearly taller than
    /// a collapsed bar.
    static var minimumExpandedHeight: CGFloat {
        let body = minimumBodyLines * MarkdownStyler.bodyLineHeight()
            + 2 * MarkdownEditorController.Options.note.verticalInset
        return chromeHeight + titleRowHeight(for: titleExpandedFont) + bodyTopGap
            + body + bodyBottomGap + footerHeight + footerBottomInset
    }

    /// Height of the title row sitting below the chrome when expanded: 28 at the
    /// default text size, taller when a large title would not fit in it.
    static func titleRowHeight(for font: NSFont) -> CGFloat {
        max(28, ceil(font.ascender - font.descender + font.leading) + 4)
    }
    /// Window height when collapsed (matches the chrome strip exactly).
    static let collapsedHeight: CGFloat = chromeHitSize

    private static let humanDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let blurAlpha: CGFloat = 0.7
    private static let activeAlpha: CGFloat = 1.0
    private static var chromeColor: NSColor { Appearance.chromeInk }

    /// `layout` holds this Mac's window for every note. A note it has no entry
    /// for is placed by `placing`, given the size the note was saved at, which
    /// is where a note from another Mac or from Obsidian first appears.
    init(
        note: Note,
        store: NoteStore,
        layout layoutStore: DeviceLayoutStore = DeviceLayoutStore(),
        placing: ((CGSize) -> CGRect)? = nil,
        clock: AppClock = SystemClock(),
        scheduler: Scheduler = MainScheduler(),
        nonActivatingPanel: Bool = false,
        screens: @escaping () -> [NSRect] = { NSScreen.screens.map(\.visibleFrame) },
        onClosed: @escaping (UUID) -> Void
    ) {
        self.visibleScreenFrames = screens
        // Every caller hands over a note as just saved or as last read, so
        // the file watcher's echo of it is not an outside edit.
        let document = NoteDocument(note: note, repository: store, scheduler: scheduler, clock: clock)
        document.createsFileOnFirstEdit = true
        self.noteDocument = document
        self.store = store
        self.layoutStore = layoutStore
        self.clock = clock
        self.scheduler = scheduler
        self.onClosed = onClosed
        let hadLayout = layoutStore.layout(for: note.id) != nil
        var layout = NoteWindowController.resolveLayout(
            for: note, in: layoutStore, placing: placing ?? NoteWindowController.placeOnPointerScreen
        )
        if !layout.collapsed { layout.height = max(layout.height, Double(NoteWindowController.minimumExpandedHeight)) }
        layout.width = max(layout.width, Double(NoteWindow.minimumWidth))
        let level = layout.level ?? note.floatLevel
        if layout.level == nil {
            layout.level = level
            layoutStore.update(note.id) { $0.level = level }
        }
        self.floatLevel = level
        self.geometry = layout
        self.preCollapseHeight = max(CGFloat(layout.height), NoteWindowController.minimumExpandedHeight)

        let displayHeight: CGFloat = layout.collapsed
            ? NoteWindowController.collapsedHeight
            : max(CGFloat(layout.height), NoteWindowController.minimumExpandedHeight)
        let rawFrame = NSRect(x: layout.x, y: layout.y, width: layout.width, height: displayHeight)
        let frame = NoteWindow.fit(rawFrame, into: screens())
        let isOffScreen = frame.origin != rawFrame.origin || frame.size != rawFrame.size
        if isOffScreen && hadLayout {
            // The frame the person left is on a screen that is not here now. It
            // stays in the layout; only the window is brought onto a screen.
            standInFrame = frame
        } else if isOffScreen {
            layout.x = Double(frame.origin.x)
            layout.y = Double(frame.origin.y)
            layout.width = Double(frame.size.width)
            if !layout.collapsed { layout.height = Double(frame.size.height) }
            self.geometry = layout
            layoutStore.set(layout, for: note.id)
            if !layout.collapsed { self.preCollapseHeight = frame.size.height }
        }
        let window = NoteWindow(contentRect: frame, nonActivating: nonActivatingPanel)

        backgroundView = HoverTrackingView(frame: .zero)
        backgroundView.wantsLayer = true
        backgroundView.layer?.cornerRadius = layout.collapsed ? 5 : 12
        backgroundView.layer?.masksToBounds = true
        backgroundView.layer?.backgroundColor = NSColor(hex: note.color.bodyHex)?.cgColor

        // Drag zone — fills the top edge, handles drag + double-click.
        dragZone = NoteDragZone()
        dragZone.translatesAutoresizingMaskIntoConstraints = false

        expandButton = NoteWindowController.makeChromeButton(
            symbol: layout.collapsed ? "chevron.down" : "chevron.up",
            tooltip: "Collapse / expand"
        )
        archiveButton = NoteWindowController.makeChromeButton(
            symbol: "archivebox",
            tooltip: "Archive"
        )
        archiveButton.setAccessibilityLabel("Archive note")
        colorButton = NoteWindowController.makeChromeButton(
            symbol: "paintpalette",
            tooltip: "Color"
        )
        pinButton = pin.button
        pin.button.alphaValue = 0
        labelButton = NoteWindowController.makeChromeButton(
            symbol: "tag",
            tooltip: "Add or edit labels"
        )
        versionsButton = NoteWindowController.makeChromeButton(
            symbol: "arrow.triangle.merge",
            tooltip: "Another version of this note exists. Click to merge it in."
        )
        versionsWidth = versionsButton.widthAnchor.constraint(equalToConstant: 0)
        labelStack = NSStackView()
        labelStack.translatesAutoresizingMaskIntoConstraints = false
        labelStack.orientation = .horizontal
        labelStack.spacing = 4
        labelStack.alignment = .centerY
        labelStack.distribution = .gravityAreas
        labelStack.setHuggingPriority(.defaultLow, for: .horizontal)

        // Two title surfaces:
        // - titleField: editable NSTextField shown when the note is expanded
        // - titleLabel: read-only NSView with manually-centered text shown
        //   when collapsed (NSTextField doesn't reliably center in tight bars)
        titleField = FlushLeftTextField()
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.stringValue = note.title
        titleField.placeholderString = "Title"
        titleField.setAccessibilityLabel("Note title")
        titleField.font = NoteWindowController.titleExpandedFont
        titleField.textColor = MarkdownStyler.bodyTextColor
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.lineBreakMode = .byTruncatingTail
        titleField.usesSingleLineMode = true
        titleField.cell?.wraps = false
        titleField.cell?.isScrollable = true
        titleField.allowsDefaultTighteningForTruncation = true

        titleLabel = CenteredTitleLabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = note.title
        titleLabel.font = NoteWindowController.titleCollapsedFont
        titleLabel.textColor = MarkdownStyler.bodyTextColor
        titleLabel.placeholder = "Untitled"
        titleLabel.isHidden = !layout.collapsed
        titleLabel.spokenTitle = note.title.isEmpty ? "Untitled" : note.title
        dragZone.isCollapsed = layout.collapsed

        bodyContainer = NSView()
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.wantsLayer = true
        bodyContainer.layer?.masksToBounds = true

        editor = MarkdownEditorController(text: note.content, store: store, clock: clock, options: .note)

        scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.documentView = editor.textView

        // Footer: relative date only — color is now changed via the t-shirt
        // button in the chrome row.
        dateLabel = NSTextField(labelWithString: "")
        dateLabel.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        dateLabel.textColor = Appearance.secondaryInk
        dateLabel.lineBreakMode = .byTruncatingTail
        dateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dateAfterLabels = dateLabel.leadingAnchor.constraint(equalTo: labelStack.trailingAnchor)

        footerView = NSView()
        footerView.translatesAutoresizingMaskIntoConstraints = false
        footerView.addSubview(dateLabel)
        footerView.addSubview(labelStack)
        footerView.addSubview(labelButton)
        footerView.addSubview(versionsButton)

        backgroundView.addSubview(bodyContainer)
        backgroundView.addSubview(dragZone)
        bodyContainer.addSubview(titleField)
        bodyContainer.addSubview(scrollView)
        bodyContainer.addSubview(footerView)
        dragZone.addSubview(titleLabel)

        resizeGrip.translatesAutoresizingMaskIntoConstraints = false
        resizeGrip.alphaValue = 0
        backgroundView.addSubview(resizeGrip)
        dragZone.addSubview(colorButton)
        dragZone.addSubview(pinButton)
        dragZone.addSubview(expandButton)
        dragZone.addSubview(archiveButton)

        let initialChromeHeight: CGFloat = layout.collapsed
            ? NoteWindowController.collapsedHeight
            : NoteWindowController.chromeHeight
        dragZoneHeightConstraint = dragZone.heightAnchor.constraint(equalToConstant: initialChromeHeight)

        titleHeightConstraint = titleField.heightAnchor.constraint(
            equalToConstant: NoteWindowController.titleRowHeight(for: NoteWindowController.titleExpandedFont)
        )

        // 0-height constraint that we activate to collapse the body fully out
        // of the layout. Required priority so it wins over body internals.
        bodyHeightZeroConstraint = bodyContainer.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            // Drag zone fills the top edge.
            dragZone.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor),
            dragZone.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            dragZone.topAnchor.constraint(equalTo: backgroundView.topAnchor),
            dragZoneHeightConstraint,

            // Body container fills the rest of the window.
            bodyContainer.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor),
            bodyContainer.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            bodyContainer.topAnchor.constraint(equalTo: dragZone.bottomAnchor),
            bodyContainer.bottomAnchor.constraint(equalTo: backgroundView.bottomAnchor),

            // Top-right buttons in the drag zone (visible only when focused).
            // Order from right to left: archive, color, expand, pin.
            archiveButton.trailingAnchor.constraint(equalTo: dragZone.trailingAnchor, constant: -2),
            archiveButton.centerYAnchor.constraint(equalTo: dragZone.centerYAnchor),
            archiveButton.widthAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),
            archiveButton.heightAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),

            colorButton.trailingAnchor.constraint(equalTo: archiveButton.leadingAnchor),
            colorButton.centerYAnchor.constraint(equalTo: dragZone.centerYAnchor),
            colorButton.widthAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),
            colorButton.heightAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),

            expandButton.trailingAnchor.constraint(equalTo: colorButton.leadingAnchor),
            expandButton.centerYAnchor.constraint(equalTo: dragZone.centerYAnchor),
            expandButton.widthAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),
            expandButton.heightAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),

            pinButton.trailingAnchor.constraint(equalTo: expandButton.leadingAnchor),
            pinButton.centerYAnchor.constraint(equalTo: dragZone.centerYAnchor),
            pinButton.widthAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),
            pinButton.heightAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),

            // Collapsed title label fills the drag zone.
            resizeGrip.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            resizeGrip.bottomAnchor.constraint(equalTo: backgroundView.bottomAnchor),
            resizeGrip.widthAnchor.constraint(equalToConstant: 18),
            resizeGrip.heightAnchor.constraint(equalToConstant: 18),

            titleLabel.leadingAnchor.constraint(equalTo: dragZone.leadingAnchor, constant: NoteWindowController.textInset),
            titleLabel.trailingAnchor.constraint(equalTo: dragZone.trailingAnchor, constant: -14),
            titleLabel.topAnchor.constraint(equalTo: dragZone.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: dragZone.bottomAnchor),

            // Expanded title field sits at the top of the body container.
            titleField.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: NoteWindowController.textInset),
            titleField.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -14),
            titleField.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            titleHeightConstraint,

            // Editor.
            scrollView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: 14),
            scrollView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -14),
            scrollView.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: NoteWindowController.bodyTopGap),
            scrollView.bottomAnchor.constraint(equalTo: footerView.topAnchor, constant: -NoteWindowController.bodyBottomGap),

            // Footer at the bottom of the body container.
            footerView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: NoteWindowController.textInset),
            footerView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -14),
            footerView.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -NoteWindowController.footerBottomInset),
            footerView.heightAnchor.constraint(equalToConstant: NoteWindowController.footerHeight),

            dateAfterLabels,
            dateLabel.trailingAnchor.constraint(lessThanOrEqualTo: versionsButton.leadingAnchor, constant: -6),
            dateLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            labelButton.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            labelButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            labelButton.widthAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),
            labelButton.heightAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),

            // The chips stay when the date fades out, so they come first: nothing moves and
            // no gap is left.
            labelStack.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            versionsButton.trailingAnchor.constraint(equalTo: labelButton.leadingAnchor),
            versionsButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            versionsWidth,
            versionsButton.heightAnchor.constraint(equalToConstant: NoteWindowController.chromeHitSize),

            labelStack.trailingAnchor.constraint(lessThanOrEqualTo: versionsButton.leadingAnchor, constant: -6),
            labelStack.centerYAnchor.constraint(equalTo: footerView.centerYAnchor)
        ])

        window.contentView = backgroundView
        if layout.collapsed {
            bodyContainer.isHidden = true
            bodyHeightZeroConstraint.isActive = true
        }

        super.init(window: window)
        window.delegate = self
        window.alphaValue = NoteWindowController.blurAlpha
        // A collapsed note hides its body: focus must not start in text nobody can see.
        window.initialFirstResponder = layout.collapsed ? nil : textView
        applyMinimumHeight(collapsed: layout.collapsed)
        editor.onTextChange = { [weak self] text in
            guard let self = self else { return }
            self.noteDocument.setBody(text)
            self.refreshCollapsedTitle()
            self.updateDateLabel()
            self.scheduleAutoHeight()
        }
        editor.onLayoutChange = { [weak self] in self?.scheduleAutoHeight(growOnly: true) }
        editor.setShowsMarkersAtCaret(window.isKeyWindow)
        editor.onMoveUpFromFirstLine = { [weak self] in self?.focusTitle() }
        editor.labelProvider = { [weak store] in store?.allLabels() ?? [] }
        editor.onLabelTyped = { [weak self] name in self?.addLabel(name) }
        textView.onCommandDragEnded = { [weak self] in
            self?.dragZoneDidEndDrag(suppressSnapping: false)
        }
        applyWindowPlacement()
        window.onOrderFront = { [weak self] in self?.cancelPendingHide() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applyAppearanceColors),
            name: Appearance.didChange,
            object: nil
        )
        titleField.delegate = self
        dragZone.delegate = self

        noteDocument.isEditing = { [weak self] in
            guard let self = self, let window = self.window, window.isKeyWindow else { return false }
            return window.firstResponder === self.textView || self.titleField.currentEditor() != nil
        }
        noteDocument.isEditingTitle = { [weak self] in
            self?.titleField.currentEditor() != nil
        }
        noteDocument.didApplyExternal = { [weak self] applied in
            self?.showExternalChange(applied)
        }
        noteDocument.didKeepText = { [weak self] place in
            self?.onTextKept?(place)
        }

        titleLabel.onPress = { [weak self] in self?.expandIfCollapsed() }
        resizeGrip.onResize = { [weak self] dx, dy in self?.resizeByAccessibilityAction(dx: dx, dy: dy) }
        updateButtonAccessibility()

        expandButton.target = self
        expandButton.action = #selector(toggleCollapse)
        archiveButton.target = self
        archiveButton.action = #selector(closeNote)
        colorButton.target = self
        colorButton.action = #selector(showColorMenu)
        pin.onToggleFloat = { [weak self] in self?.togglePin() }
        pin.onToggleTranslucent = { [weak self] in self.map { $0.setTranslucent(!$0.geometry.translucent) } }
        updatePinButton()
        labelButton.target = self
        labelButton.action = #selector(showLabelMenu)
        versionsButton.target = self
        versionsButton.action = #selector(mergeOtherVersions)
        versionsButton.setAccessibilityLabel("Another version of this note exists. Merge it in.")
        updateVersionsMarker()

        backgroundView.onHoverChange = { [weak self] hovering in
            self?.isHovering = hovering
            self?.updateAlpha()
            self?.updateChromeVisibility()
        }

        updateDateLabel(editedNow: false)
        updateChromeVisibility(animated: false)
        rebuildLabelChips()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(storeDidChange(_:)),
            name: NoteStore.didChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The layout this Mac has for `note`. Without one, a note whose file still
    /// has the keys an older build wrote takes its window from them, once; any
    /// other note is placed by `placing` at the size it was saved at. Either way
    /// the result is kept, so the note stays where it was put.
    static func resolveLayout(
        for note: Note, in store: DeviceLayoutStore, placing: (CGSize) -> CGRect
    ) -> NoteLayout {
        if let known = store.layout(for: note.id) { return known }
        let layout: NoteLayout
        if let legacy = note.legacyPlacement {
            layout = NoteLayout(
                x: legacy.x, y: legacy.y, width: note.width, height: note.height, collapsed: legacy.collapsed,
                sizedByHand: true
            )
        } else {
            layout = NoteLayout(frame: placing(CGSize(width: note.width, height: note.height)))
        }
        store.set(layout, for: note.id)
        return layout
    }

    /// A first placement for a window made without a desk: on the screen the
    /// pointer is on.
    static func placeOnPointerScreen(size: CGSize) -> CGRect {
        let screen = NotePlacement.screenUnderPointer(
            mouse: NSEvent.mouseLocation,
            screens: NSScreen.screens.map(\.visibleFrame),
            main: NSScreen.main?.visibleFrame
        ) ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NotePlacement.next(previous: nil, screen: screen, size: size)
    }

    /// Record where the window is now, and the size as the hint the next save
    /// of the note writes. The note file is not touched.
    private func recordFrame(_ frame: NSRect, resized: Bool) {
        guard !isFadingOut, !isPlacingItself, frameAnimationDepth == 0 else { return }
        let resizedByCaller = resized
        var resized = resized
        if standInFrame != nil || !layoutFitsScreens {
            if let shown = standInFrame, NoteWindowController.isSame(frame, shown) { return }
            // Without a screen for the layout, only the person's own move or
            // resize is a choice. Any other change is the system fitting the
            // window to the screens that are left.
            guard isPlacedByPerson else {
                standInFrame = frame
                return
            }
            // Where the person has put it now is their frame, size included.
            standInFrame = nil
            resized = true
        }
        geometry.x = Double(frame.origin.x)
        geometry.y = Double(frame.origin.y)
        if resized {
            geometry.width = Double(frame.size.width)
            if resizedByCaller, !geometry.collapsed, !isTogglingCollapse, isResizedByHand {
                geometry.sizedByHand = true
            }
            if !geometry.collapsed {
                geometry.height = Double(frame.size.height)
                preCollapseHeight = frame.size.height
            }
            let width = geometry.width, height = geometry.height
            noteDocument.adjust(save: false) { $0.width = width; $0.height = height }
        }
        layoutStore.set(geometry, for: note.id)
    }

    /// Replace part of the body as the person's own edit: it goes through the
    /// text view, so it is saved and restyled like typing. It is undone with its
    /// own ⌘Z step, apart from whatever the person was typing. It opens no slash
    /// menu or label list, and closes a label list that is open, whose position
    /// the edit may have moved.
    func replaceBody(range: NSRange, with text: String) {
        guard NSMaxRange(range) <= textView.textStorage?.length ?? 0,
              textView.shouldChangeText(in: range, replacementString: text) else { return }
        editor.dismissLabelCompletion()
        editor.isEditingProgrammatically = true
        defer { editor.isEditingProgrammatically = false }
        textView.breakUndoCoalescing()
        textView.textStorage?.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        textView.breakUndoCoalescing()
    }

    func focusEditor() {
        guard let window = window else { return }
        window.makeFirstResponder(textView)
        let end = NSRange(location: textView.string.utf16.count, length: 0)
        textView.setSelectedRange(end)
    }

    /// Put the caret at the end of the body. Used when a note arrives with
    /// text already in it, so the user can keep typing after it.
    func focusBodyEnd() {
        guard let window = window else { return }
        window.makeFirstResponder(textView)
        let end = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: end, length: 0))
        textView.scrollRangeToVisible(NSRange(location: end, length: 0))
    }

    /// Focus the title field, placing the caret after any existing text.
    func focusTitle() {
        guard let window = window else { return }
        window.makeFirstResponder(titleField)
        if let editor = titleField.currentEditor() {
            let end = (titleField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }

    static let chromeSymbolConfig = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)

    private static func makeChromeButton(symbol: String, tooltip: String) -> NSButton {
        let button = NSButton()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .inline
        button.isBordered = false
        button.imagePosition = .imageOnly
        // Mark the symbol as a template so contentTintColor always wins over
        // any default multicolor / hierarchical rendering the symbol ships
        // with — otherwise icons like `paintpalette` render in their built-in
        // colors and effectively disappear against pastel note backgrounds.
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(chromeSymbolConfig)
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = NoteWindowController.chromeColor
        button.toolTip = tooltip
        // Icon-only buttons have no title for VoiceOver to read.
        button.setAccessibilityLabel(tooltip)
        button.setAccessibilityRole(.button)
        button.alphaValue = 0
        return button
    }

    /// What VoiceOver says for the chrome buttons that change with the note.
    private func updateButtonAccessibility() {
        expandButton.setAccessibilityLabel(geometry.collapsed ? "Expand note" : "Collapse note")
        colorButton.setAccessibilityRole(.menuButton)
        colorButton.setAccessibilityLabel("Color")
        colorButton.setAccessibilityValue(note.color.displayName)
        labelButton.setAccessibilityRole(.menuButton)
        labelButton.setAccessibilityLabel("Labels")
        resizeGrip.isResizable = !geometry.collapsed
    }

    /// Change the size as the corner drag would, for VoiceOver. The top-left
    /// corner stays where it is.
    private func resizeByAccessibilityAction(dx: CGFloat, dy: CGFloat) {
        guard let window = window, !geometry.collapsed else { return }
        var frame = window.frame
        var size = NSSize(
            width: max(window.minSize.width, frame.width + dx),
            height: max(window.minSize.height, frame.height + dy)
        )
        // Never move the note to make room: a corner that does not fit stops growing.
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            size.width = min(size.width, max(window.minSize.width, visible.maxX - frame.minX))
            size.height = min(size.height, max(window.minSize.height, frame.maxY - visible.minY))
        }
        frame.origin.y += frame.height - size.height
        frame.size = size
        asPerson { window.setFrame(frame, display: true, animate: false) }
    }

    private func updateExpandButtonIcon() {
        let symbol = geometry.collapsed ? "chevron.down" : "chevron.up"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Collapse / expand")?
            .withSymbolConfiguration(NoteWindowController.chromeSymbolConfig)
        image?.isTemplate = true
        expandButton.image = image
    }

    /// Chrome buttons appear only when the note is expanded AND focused (or
    /// hovered) — like TickTick. Hidden the rest of the time so the unfocused
    /// note is just paper + content.
    private func updateChromeVisibility(animated: Bool = true) {
        guard !isFadingOut else { return }
        let isKey = window?.isKeyWindow ?? false
        let shouldShow = !geometry.collapsed && (isKey || isHovering)
        let target: CGFloat = shouldShow ? 1.0 : 0
        // A transparent button still takes clicks; on the collapsed bar they
        // would expand, recolor or archive the note instead of moving it.
        for button in [archiveButton, expandButton, colorButton, pinButton] {
            button.isHidden = geometry.collapsed
        }
        setFooter(shown: shouldShow, animated: animated)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Appearance.animationDuration(0.16)
                archiveButton.animator().alphaValue = target
                expandButton.animator().alphaValue = target
                colorButton.animator().alphaValue = target
                pinButton.animator().alphaValue = target
                resizeGrip.animator().alphaValue = target
            }
        } else {
            archiveButton.alphaValue = target
            expandButton.alphaValue = target
            colorButton.alphaValue = target
            pinButton.alphaValue = target
            resizeGrip.alphaValue = target
        }
    }

    /// The date and the tag button fade in and out in the space the footer always
    /// has, so the text above it never moves; while they are out they take no
    /// clicks. The label chips stay for a note that has labels.
    private func setFooter(shown: Bool, animated: Bool) {
        isFooterShown = shown
        let faded: [NSView] = [dateLabel, labelButton]
        let visible = shown && !geometry.collapsed
        let duration = animated ? motionDuration(0.16) : 0
        if visible { faded.forEach { $0.isHidden = false } }
        guard duration > 0 else {
            faded.forEach { $0.alphaValue = visible ? 1 : 0; $0.isHidden = !visible }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            faded.forEach { $0.animator().alphaValue = visible ? 1 : 0 }
        }
        _ = scheduler.schedule(after: duration) { [weak self] in
            guard let self = self, !(self.isFooterShown && !self.geometry.collapsed) else { return }
            faded.forEach { $0.isHidden = true }
        }
    }

    // MARK: - Height that follows the text

    /// Whether the note still grows and shrinks with its text: until the person
    /// resizes it by hand.
    var followsText: Bool { !geometry.sizedByHand }

    /// The least a note that follows its text shrinks to: the height a new note opens at.
    static var autoHeightFloor: CGFloat {
        max(minimumExpandedHeight, NotePlacement.defaultSize.height)
    }

    /// The most of the visible screen height a note may grow to.
    static let autoHeightShare: CGFloat = 0.6

    /// The height at which the whole text shows, between the floor and the cap: the
    /// fixed parts of the layout plus the text, its insets and the find bar.
    var heightFittingText: CGFloat {
        window?.contentView?.layoutSubtreeIfNeeded()
        var text = 3 * MarkdownStyler.bodyLineHeight()
        if let manager = textView.layoutManager, let container = textView.textContainer {
            manager.ensureLayout(for: container)
            text = manager.usedRect(for: container).height
        }
        let body = text + 2 * MarkdownEditorController.Options.note.verticalInset
        let findBar = scrollView.isFindBarVisible ? (scrollView.findBarView?.frame.height ?? 0) : 0
        let wanted = NoteWindowController.chromeHeight + NoteWindowController.titleRowHeight(for: NoteWindowController.titleExpandedFont)
            + NoteWindowController.bodyTopGap + body + findBar + NoteWindowController.bodyBottomGap
            + NoteWindowController.footerHeight + NoteWindowController.footerBottomInset
        return min(max(wanted, NoteWindowController.autoHeightFloor), autoHeightCap)
    }

    /// The tallest the note may grow: a share of the visible height of its screen,
    /// and no further than its top edge leaves room for.
    private var autoHeightCap: CGFloat {
        let floor = NoteWindowController.autoHeightFloor
        let frame = standInFrame ?? layoutFrame
        let screen = visibleScreenFrames().max { overlap($0, frame) < overlap($1, frame) }
        guard let visible = screen else { return floor }
        return max(floor, min(visible.height * NoteWindowController.autoHeightShare, frame.maxY - visible.minY))
    }

    private func overlap(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let shared = a.intersection(b)
        return shared.isNull ? 0 : shared.width * shared.height
    }

    /// Ask for the height to be fitted to the text. Any number of edits within a
    /// run-loop turn make one resize.
    private func scheduleAutoHeight(growOnly: Bool = false) {
        guard followsText, !geometry.collapsed else { return }
        if !growOnly { autoHeightGrowsOnly = false }
        guard autoHeightTask == nil else { return }
        autoHeightGrowsOnly = growOnly
        autoHeightTask = scheduler.schedule(after: 0) { [weak self] in
            guard let self = self else { return }
            self.autoHeightTask = nil
            self.fitHeightToText(growOnly: self.autoHeightGrowsOnly)
        }
    }

    /// True while the only reason for the pending fit is a marker that the caret showed: the
    /// note then grows to keep the revealed text in view, but does not shrink again until the
    /// next edit or until it loses focus, so that moving the caret does not make it jump.
    private var autoHeightGrowsOnly = false

    /// Resize now so the text fits, keeping the top edge where it is. The layout
    /// is told; the note file is not. While the window is moving, the fit waits.
    func fitHeightToText(growOnly: Bool = false) {
        guard followsText, !geometry.collapsed else { return }
        guard frameAnimationDepth == 0 else {
            fitWhenAnimationEnds = true
            return
        }
        guard let window = window, standInFrame == nil,
              !isFadingOut, !noteDocument.isClosed, layoutFitsScreens else { return }
        let height = ceil(heightFittingText)
        var frame = window.frame
        guard abs(frame.height - height) >= 0.5, !growOnly || height > frame.height else { return }
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        isPlacingItself = true
        window.setFrame(frame, display: true, animate: false)
        isPlacingItself = false
        geometry.y = Double(window.frame.origin.y)
        geometry.height = Double(window.frame.height)
        preCollapseHeight = window.frame.height
        layoutStore.set(geometry, for: note.id)
    }

    /// Follow the text again after a resize by hand, and fit to it now.
    func fitToText() {
        guard !geometry.collapsed else { return }
        geometry.sizedByHand = false
        layoutStore.set(geometry, for: note.id)
        fitHeightToText()
    }

    // MARK: - Actions

    @objc func toggleCollapse() {
        performToggleCollapse()
    }

    var isCollapsed: Bool { geometry.collapsed }

    /// Open the find bar over the body, for ⌘F. A collapsed note shows no body.
    func showFindBar() {
        guard !geometry.collapsed, let window = window else { return }
        window.makeFirstResponder(textView)
        let show = NSMenuItem()
        show.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView.performTextFinderAction(show)
    }

    @objc func closeNote() {
        // Capture the frame first: the window is about to close, and undo
        // should restore the note where it actually sat.
        if let frame = window?.frame { recordFrame(frame, resized: false) }
        closeThroughDocument(.archive)
    }

    private func closeThroughDocument(_ reason: NoteDocument.CloseReason, offeringUndo: Bool = false) {
        // Closing the window resigns key, which asks to discard the note again.
        guard !noteDocument.isClosed else { return }
        editor.endComposition()
        switch noteDocument.close(reason) {
        case .refused:
            // A note to be discarded that turned out to hold text just stays.
            guard reason == .archive else { return }
            NSSound.beep()
            onCloseRefused?({ [weak self] in self?.closeNote() })
            return
        case let .closed(archived):
            if let archived = archived { onArchived?(archived) }
            if offeringUndo, archived == nil { onEmptyNoteRemoved?(note) }
            // The note is saved and gone from the desk's books by now; only the
            // picture of it is still on screen for the length of the fade. A note
            // that was only discarded leaves at once.
            let id = note.id
            closeWindow(fading: archived != nil)
            onClosed(id)
        }
    }

    /// Close the window. An archived note that is on screen fades toward the
    /// menu-bar icon first, unless the person asked for less motion.
    private func closeWindow(fading: Bool) {
        guard let window = window else { return }
        let duration = fading && window.isVisible
            ? motionDuration(NoteWindowController.archiveFadeDuration) : 0
        guard duration > 0 else {
            window.close()
            return
        }
        isFadingOut = true
        window.ignoresMouseEvents = true
        // Typing during the fade would go into a note that is already archived.
        window.makeFirstResponder(nil)
        var target = window.frame
        if let icon = archiveDestination?() {
            target.origin.x += (icon.midX - target.midX) * 0.2
            target.origin.y += (icon.midY - target.midY) * 0.2
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            window.animator().alphaValue = 0
            window.animator().setFrame(target, display: true)
        }
        _ = scheduler.schedule(after: duration) { [self] in
            self.window?.close()
        }
    }

    /// A new note comes in: it fades up from 98 % of its size, growing from its
    /// top-left corner, the corner the cascade of new notes is anchored to.
    func animateIn() {
        let duration = motionDuration(NoteWindowController.appearDuration)
        guard duration > 0, let layer = backgroundView.layer else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        let size = layer.bounds.size
        let scale = NoteWindowController.appearScale
        let anchor = CGPoint(x: layer.anchorPoint.x * size.width, y: layer.anchorPoint.y * size.height)
        let corner = CGPoint(x: 0, y: size.height)
        let shift = CATransform3DMakeTranslation(
            (corner.x - anchor.x) * (1 - scale), (corner.y - anchor.y) * (1 - scale), 0
        )

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let grow = CABasicAnimation(keyPath: "transform")
        grow.fromValue = NSValue(caTransform3D: CATransform3DScale(shift, scale, scale, 1))
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let group = CAAnimationGroup()
        group.animations = [fade, grow]
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: NoteWindowController.appearAnimationKey)
    }

    // MARK: - NoteDragZoneDelegate

    func dragZoneDidDoubleClick() {
        performToggleCollapse()
    }

    private func expandIfCollapsed() {
        guard geometry.collapsed else { return }
        performToggleCollapse()
    }

    // MARK: - Color picker

    @objc private func showColorMenu() {
        let menu = makeColorMenu()
        let p = NSPoint(x: colorButton.bounds.minX, y: colorButton.bounds.maxY + 4)
        menu.popUp(positioning: nil, at: p, in: colorButton)
    }

    /// The colour palette: the colours and nothing else.
    func makeColorMenu() -> NSMenu {
        let menu = NSMenu()
        for color in NoteColor.allCases {
            let item = NSMenuItem(
                title: color.displayName,
                action: #selector(pickColor(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = color.rawValue
            item.image = NoteWindowController.colorSwatch(for: color)
            if color == note.color { item.state = .on }
            menu.addItem(item)
        }
        return menu
    }

    /// Float or Desk on this Mac. It lives in the device layout; the note file is
    /// not touched.
    private(set) var floatLevel: NoteFloatLevel

    func setFloatLevel(_ level: NoteFloatLevel) {
        guard level != floatLevel else { return }
        floatLevel = level
        geometry.level = level
        layoutStore.update(note.id) { $0.level = level }
        applyWindowPlacement()
    }

    var isTranslucent: Bool { geometry.translucent }

    func setTranslucent(_ translucent: Bool) {
        guard translucent != geometry.translucent else { return }
        geometry.translucent = translucent
        layoutStore.update(note.id) { $0.translucent = translucent }
        updatePinButton()
        updateAlpha()
    }

    /// The menu bar switches and the key state that go with the level.
    var placement = WindowPlacement() {
        didSet { if placement != oldValue { applyWindowPlacement() } }
    }

    private func togglePin() {
        setFloatLevel(floatLevel == .floating ? .desktop : .floating)
    }

    private func updatePinButton() {
        pin.update(level: floatLevel, translucent: geometry.translucent, symbolConfiguration: NoteWindowController.chromeSymbolConfig)
    }

    private func applyWindowPlacement() {
        (window as? NoteWindow)?.place(level: floatLevel, placement)
        updatePinButton()
    }

    @objc private func pickColor(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let color = NoteColor(rawValue: raw) else { return }
        setColor(color)
    }

    var color: NoteColor { note.color }

    func setColor(_ color: NoteColor) {
        guard color != note.color else { return }
        noteDocument.edit { $0.color = color }
        colorButton.setAccessibilityValue(color.displayName)
        applyAppearanceColors()
    }

    /// Repaint everything whose color depends on the note's color or the
    /// system appearance. Note windows are borderless and paint their own
    /// paper, so AppKit's automatic appearance handling never reaches them.
    @objc func applyAppearanceColors() {
        backgroundView.layer?.backgroundColor = NSColor(hex: note.color.bodyHex)?.cgColor
        titleField.textColor = MarkdownStyler.bodyTextColor
        titleLabel.textColor = MarkdownStyler.bodyTextColor

        // Chrome paints itself on the note's paper, so nothing here follows
        // the system appearance on its own.
        for button in [expandButton, archiveButton, colorButton, pinButton, labelButton] {
            button.contentTintColor = NoteWindowController.chromeColor
        }
        dateLabel.textColor = Appearance.secondaryInk
        rebuildLabelChips()
        resizeGrip.needsDisplay = true

        editor.applyColors()
    }

    /// Re-apply styling after the Show Markdown Source setting changes.
    func restyleForSource() {
        editor.restyle()
    }

    /// Re-apply styling after the shared text size changes.
    func restyleForTextSize() {
        let font = NoteWindowController.titleExpandedFont
        titleField.font = font
        titleField.currentEditor()?.font = font
        titleHeightConstraint.constant = NoteWindowController.titleRowHeight(for: font)
        editor.applyTextSize()
        applyMinimumHeight(collapsed: geometry.collapsed)
        scheduleAutoHeight()
    }

    static func colorSwatch(for color: NoteColor) -> NSImage {
        return NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let path = NSBezierPath(
                roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                xRadius: 3,
                yRadius: 3
            )
            // The light paper colour in both appearances: the menu stays light
            // or dark with the system, and the dark papers are all near black.
            NSColor(hex: color.lightBodyHex)?.setFill()
            path.fill()
            NSColor.black.withAlphaComponent(0.18).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            return true
        }
    }

    // MARK: - NSWindowDelegate

    func dragZoneDidEndDrag(suppressSnapping: Bool) {
        guard !suppressSnapping, let window = window else { return }
        let others = NSApp.windows
            .filter { $0 !== window && $0 is NoteWindow && $0.isVisible }
            .map { $0.frame }
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        guard !screen.isEmpty else { return }

        let snapped = WindowArrangement.snap(window.frame, toScreen: screen, others: others)
        guard snapped != window.frame else { return }
        asPerson { window.setFrameOrigin(snapped.origin) }
        flashSnapFeedback()
    }

    /// Snapping teleports the note on drop with no acknowledgement, which
    /// reads as a glitch the first time. A brief pulse of the border shows
    /// what happened and teaches the feature by demonstrating it.
    private func flashSnapFeedback() {
        guard !Appearance.reduceMotion, let layer = backgroundView.layer else { return }
        layer.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
        layer.borderWidth = 2
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            guard let layer = self?.backgroundView.layer else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                layer.borderWidth = 0
            }
        }
    }

    /// Move this note to `frame`, animated. Used by the Arrange command.
    func setArrangedFrame(_ frame: NSRect, animated: Bool = true) {
        guard window != nil else { return }
        asPerson {
            recordFrame(frame, resized: false)
            moveWindow(to: frame, length: animated ? NoteWindowController.moveDuration : 0)
        }
    }

    /// Ease the window to `frame` over `length`, unless the person asked for less
    /// motion or the window is not on screen. It does not block, so the note stays
    /// responsive. The caller records where the window ends up.
    private func moveWindow(to frame: NSRect, length: TimeInterval) {
        guard let window = window else { return }
        let duration = window.isVisible ? motionDuration(length) : 0
        guard duration > 0 else {
            window.setFrame(frame, display: true, animate: false)
            return
        }
        frameAnimationDepth += 1
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.frameAnimationDidEnd() }
        })
    }

    private func frameAnimationDidEnd() {
        frameAnimationDepth = max(0, frameAnimationDepth - 1)
        guard frameAnimationDepth == 0, fitWhenAnimationEnds else { return }
        fitWhenAnimationEnds = false
        scheduleAutoHeight()
    }

    /// True while the window eases to a new frame.
    var isMoving: Bool { frameAnimationDepth > 0 }

    /// Current frame and whether the note is collapsed — the Arrange command
    /// needs both to lay notes out without resizing them.
    var arrangementSize: NSSize { standInFrame?.size ?? layoutFrame.size }

    func windowDidMove(_ notification: Notification) {
        guard let frame = window?.frame else { return }
        recordFrame(frame, resized: false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        placement.raisedWhileKey = true
        editor.setShowsMarkersAtCaret(true)
        updateAlpha()
        updateChromeVisibility()
    }

    func windowDidResignKey(_ notification: Notification) {
        placement.raisedWhileKey = false
        // A hotkey misfire leaves an untouched empty note on the desk forever.
        // Sweep it up when focus moves on, but only if nothing was ever typed.
        // The action palette takes focus for a moment and gives it back.
        if isAbandonedCapture {
            if !keepsFocusForPalette() { sweepIfAbandoned() }
            return
        }
        updateAlpha()
        updateChromeVisibility()
        scheduleAutoHeight()
        editor.dismissLabelCompletion()
        editor.endComposition()
        editor.setShowsMarkersAtCaret(false)
        noteDocument.blur()
    }

    /// Something else ordered the window in while it was fading out: it stays.
    private func cancelPendingHide() {
        guard isHiding else { return }
        isHiding = false
        visibilityGeneration += 1
        updateAlpha()
    }

    /// Put the note on screen or take it off. A note that is on screen fades out
    /// before it is ordered out, and one that comes back fades up, unless the
    /// person asked for less motion. A later call settles an earlier one that has
    /// not finished.
    func setShown(_ shown: Bool) {
        guard let window = window else { return }
        visibilityGeneration += 1
        let generation = visibilityGeneration
        let duration = motionDuration(NoteWindowController.visibilityDuration)
        if shown {
            if isHiding {
                cancelPendingHide()
                return
            }
            guard !window.isVisible else { return }
            if duration > 0 { window.alphaValue = 0 }
            window.orderFront(nil)
            updateAlpha()
            return
        }
        guard window.isVisible, !isHiding else { return }
        guard duration > 0 else {
            window.orderOut(nil)
            return
        }
        isHiding = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 0
        }
        _ = scheduler.schedule(after: duration) { [weak self] in
            guard let self = self, self.isHiding, self.visibilityGeneration == generation else { return }
            self.isHiding = false
            self.window?.orderOut(nil)
            self.updateAlpha()
        }
    }

    /// True while the action palette is open over this note, so losing key to it
    /// is not the person moving on.
    var keepsFocusForPalette: () -> Bool = { false }

    /// Discard the note after this run-loop turn if it is still untouched.
    func sweepIfAbandoned() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isAbandonedCapture else { return }
            self.discardAbandonedCapture(offeringUndo: true)
        }
    }

    /// Refresh the window's opacity from the outside, for a window that was
    /// ordered in without ever becoming key.
    func refreshAlpha() {
        updateAlpha()
    }

    private func updateAlpha() {
        guard let window = window, !isFadingOut, !isHiding else { return }
        let isKey = window.isKeyWindow
        let active = !geometry.collapsed || isKey || isHovering
        let faded = !active && Appearance.allowsFadedNotes
        let target: CGFloat = faded
            ? NoteWindowController.blurAlpha
            : min(NoteWindowController.activeAlpha, NoteWindow.translucencyAlpha(
                translucent: geometry.translucent, engaged: isKey || isHovering))
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Appearance.animationDuration(0.18)
            window.animator().alphaValue = target
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard let frame = window?.frame else { return }
        recordFrame(frame, resized: true)
    }

    /// macOS sometimes resizes borderless+resizable windows when the display
    /// configuration changes (e.g. an external monitor is plugged in). Snap
    /// the frame back to the persisted dimensions so a collapsed note never
    /// blows up to the full screen width.
    func windowDidChangeScreen(_ notification: Notification) {
        guard let window = window, !isPlacingItself else { return }
        let storedWidth = standInFrame?.width ?? CGFloat(geometry.width)
        let storedHeight = standInFrame?.height ?? layoutFrame.height
        var frame = window.frame
        if abs(frame.size.width - storedWidth) < 0.5 &&
           abs(frame.size.height - storedHeight) < 0.5 { return }
        frame.origin.y += frame.size.height - storedHeight
        frame.size.width = storedWidth
        frame.size.height = storedHeight
        // The display arrangement just changed, so the stored geometry can
        // easily describe a spot that no longer exists — a monitor that was
        // unplugged. Clamping only at launch stranded the note until relaunch.
        let shown = NoteWindow.fit(frame, into: visibleScreenFrames())
        guard NoteWindowController.isSame(shown, frame) else {
            place(shown)
            return
        }
        window.setFrame(frame, display: true, animate: false)
        recordFrame(frame, resized: false)
    }

    /// The screens changed: a note whose frame no screen holds any more is shown
    /// on one that exists, and one shown that way goes back to its own frame once
    /// a screen holds it again. The layout is not touched either way.
    @objc func screensDidChange() {
        guard !isFadingOut else { return }
        let wanted = layoutFrame
        let shown = NoteWindow.fit(wanted, into: visibleScreenFrames())
        let fits = NoteWindowController.isSame(shown, wanted)
        if fits && standInFrame == nil { return }
        place(shown)
    }

    /// Where the layout puts the window.
    private var layoutFrame: NSRect {
        NSRect(
            x: geometry.x, y: geometry.y, width: geometry.width,
            height: geometry.collapsed ? NoteWindowController.collapsedHeight : expandedHeight
        )
    }

    /// The layout's height as shown when expanded: never below the minimum.
    private var expandedHeight: CGFloat {
        max(CGFloat(geometry.height), NoteWindowController.minimumExpandedHeight)
    }

    /// A collapsed note may be as short as its bar; an expanded one may not.
    private func applyMinimumHeight(collapsed: Bool) {
        guard let window = window else { return }
        let height = collapsed ? NoteWindowController.collapsedHeight : NoteWindowController.minimumExpandedHeight
        window.minSize = NSSize(width: NoteWindow.minimumWidth, height: height)
        window.contentMinSize = NSSize(width: NoteWindow.minimumWidth, height: height)
    }

    /// Show the window at `frame` without recording it as the person's choice.
    /// A frame other than the layout's is a stand-in for it.
    private func place(_ frame: NSRect) {
        guard let window = window else { return }
        let isStandIn = !NoteWindowController.isSame(frame, layoutFrame)
        isPlacingItself = true
        window.setFrame(frame, display: true, animate: false)
        isPlacingItself = false
        standInFrame = isStandIn ? window.frame : nil
    }

    /// The frame a collapse or expand ends in. On a stand-in it is a stand-in
    /// too. Otherwise it is the person's own choice, even when the layout has no
    /// screen: the person asked for the toggle, the system did not move the note.
    private func setFrameAsToggled(_ frame: NSRect) {
        guard window != nil else { return }
        isTogglingCollapse = true
        defer { isTogglingCollapse = false }
        if standInFrame != nil {
            isPlacingItself = true
            moveWindow(to: frame, length: NoteWindowController.moveDuration)
            isPlacingItself = false
            standInFrame = frame
        } else {
            asPerson {
                recordFrame(frame, resized: true)
                moveWindow(to: frame, length: NoteWindowController.moveDuration)
            }
        }
    }

    private var layoutFitsScreens: Bool {
        NoteWindow.isGrabbable(layoutFrame, on: visibleScreenFrames())
    }

    /// A move or resize that comes from the person, not from the system.
    private var isPlacedByPerson: Bool {
        personActionDepth > 0
            || isPersonDraggingOrResizing?() ?? (NSEvent.pressedMouseButtons != 0 || window?.inLiveResize == true)
    }

    /// A resize that the person is making: dragging an edge or corner, or the
    /// VoiceOver resize action. Another button held down is not one.
    private var isResizedByHand: Bool {
        personActionDepth > 0 || isPersonDraggingOrResizing?() ?? (window?.inLiveResize == true)
    }

    private func asPerson(_ move: () -> Void) {
        personActionDepth += 1
        defer { personActionDepth -= 1 }
        move()
    }

    private static func isSame(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
            && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    // MARK: - NSTextFieldDelegate (title)

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === titleField else { return }
        noteDocument.setTitle(titleField.stringValue)
        refreshCollapsedTitle()
        updateDateLabel()
    }

    /// Title field key handling. Down arrow / Enter → jump to body editor.
    func control(_ control: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === titleField else { return false }
        if selector == #selector(NSResponder.moveDown(_:)) ||
           selector == #selector(NSResponder.insertNewline(_:)) {
            window?.makeFirstResponder(self.textView)
            self.textView.setSelectedRange(NSRange(location: 0, length: 0))
            return true
        }
        return false
    }

    /// Shows when the note was last changed: now while it is being edited,
    /// otherwise its saved date.
    private func updateDateLabel(editedNow: Bool = true) {
        dateLabel.stringValue = relativeDateString(for: editedNow ? clock.now() : note.updatedAt)
    }

    private func relativeDateString(for date: Date) -> String {
        let cal = Calendar.current
        let formatted = NoteWindowController.humanDateFormatter.string(from: date)
        if cal.isDateInToday(date) {
            return "Today, \(formatted)"
        } else if cal.isDateInYesterday(date) {
            return "Yesterday, \(formatted)"
        } else {
            return formatted
        }
    }

    // MARK: - Collapse

    private func performToggleCollapse() {
        guard let window = window else { return }
        // The bar and the note share their top edge, and the layout's origin is
        // the bottom edge: it moves by the height the body adds or takes away.
        let heightBefore = expandedHeight
        let bodyHeight = heightBefore - NoteWindowController.collapsedHeight
        geometry.collapsed.toggle()
        geometry.y += Double(geometry.collapsed ? bodyHeight : -bodyHeight)
        layoutStore.set(geometry, for: note.id)
        // The window may be on its way from an earlier toggle: the layout says where
        // it is going.
        var frame = standInFrame != nil ? window.frame : layoutFrame
        applyMinimumHeight(collapsed: geometry.collapsed)
        if geometry.collapsed {
            // Commit any in-flight title edit, and take focus out of the hidden
            // body so typing and paste cannot reach text nobody can see.
            editor.endComposition()
            if let responder = window.firstResponder as? NSView, responder.isDescendant(of: bodyContainer) {
                window.makeFirstResponder(nil)
            }
            window.initialFirstResponder = nil
            preCollapseHeight = heightBefore
            // Focus has left the body: an outside edit held back while the
            // person typed is folded in now, as it is when the window loses key.
            noteDocument.blur()

            refreshCollapsedTitle()
            titleLabel.isHidden = false
            dragZone.isCollapsed = true
            bodyContainer.isHidden = true
            bodyHeightZeroConstraint.isActive = true

            backgroundView.layer?.cornerRadius = 5
            dragZoneHeightConstraint.constant = NoteWindowController.collapsedHeight

            let newHeight = NoteWindowController.collapsedHeight
            frame.origin.y += frame.size.height - newHeight
            frame.size.height = newHeight
            setFrameAsToggled(frame)
        } else {
            titleLabel.isHidden = true
            dragZone.isCollapsed = false
            bodyContainer.isHidden = false
            bodyHeightZeroConstraint.isActive = false

            backgroundView.layer?.cornerRadius = 12
            dragZoneHeightConstraint.constant = NoteWindowController.chromeHeight

            // A note that follows its text opens at the height of its text now, so the
            // window makes one move and the layout records the frame it ends in.
            let newHeight = followsText
                ? ceil(heightFittingText)
                : max(preCollapseHeight, NoteWindowController.minimumExpandedHeight)
            if standInFrame != nil {
                frame.origin.y -= newHeight - frame.size.height
            } else {
                geometry.y += Double(heightBefore - newHeight)
                geometry.height = Double(newHeight)
                frame = layoutFrame
            }
            frame.size.height = newHeight
            // A collapsed note dragged near the bottom edge would otherwise
            // expand straight off the screen, leaving only its title bar.
            frame = NoteWindow.clamp(frame, into: visibleScreenFrames())
            setFrameAsToggled(frame)
            window.initialFirstResponder = textView
            window.makeFirstResponder(textView)
        }
        updateExpandButtonIcon()
        updateButtonAccessibility()
        updateChromeVisibility()
        updateAlpha()
        if geometry.collapsed { onCollapsed?() }
    }

    // MARK: - External change sync

    @objc private func storeDidChange(_ notification: Notification) {
        updateVersionsMarker()
        // A save by this store is already in memory, and another note's save
        // is not about this file: neither is worth a disk read.
        if case let .saved(id) = NoteStore.change(in: notification) {
            if id == note.id, notification.object as AnyObject !== store,
               let written = store.snapshot(id: id) {
                // Another store wrote this note. This store's cache cannot
                // hold that write, so the file itself is the only place to look.
                noteDocument.externalChange(written.note, fingerprint: written.fingerprint)
            }
            return
        }
        // A change that names the notes it touched is not about this file unless
        // this note is one of them.
        if case let .external(ids) = NoteStore.change(in: notification), !ids.contains(note.id) { return }
        handleStoreChange()
    }

    /// A small merge mark in the footer while the note has other versions that this Mac
    /// may not merge on its own; it goes when they are gone.
    private func updateVersionsMarker() {
        let show = store.hasOtherVersions(id: note.id)
        versionsButton.isHidden = !show
        versionsButton.alphaValue = show ? 1 : 0
        versionsWidth.constant = show ? NoteWindowController.chromeHitSize : 0
    }

    var isShowingOtherVersions: Bool { !versionsButton.isHidden }
    /// The room the merge mark takes in the footer: none while it is hidden.
    var versionsMarkerWidth: CGFloat { versionsWidth.constant }
    var hasOtherVersions: Bool { store.hasOtherVersions(id: note.id) }

    /// The person's command (the footer mark, or Note > Merge Other Versions): their action
    /// is the authority to write the merge.
    @objc func mergeOtherVersions() {
        store.mergeOtherVersions(id: note.id)
        updateVersionsMarker()
    }

    @objc func handleStoreChange() {
        noteDocument.storeDidChange()
    }

    /// Draw the parts of the buffer that an outside version just replaced.
    /// Setting the field and the storage directly does not call back into the
    /// delegate methods, so this never counts as an edit.
    private func showExternalChange(_ applied: NoteDocument.Applied) {
        if applied.title {
            titleField.stringValue = note.title
            refreshCollapsedTitle()
        }
        if applied.labels {
            rebuildLabelChips()
        }
        if applied.content {
            // The collapsed bar shows a checkbox count drawn from the body,
            // so a content-only edit has to refresh it too.
            refreshCollapsedTitle()
            editor.replaceText(note.content)
            updateDateLabel(editedNow: false)
            scheduleAutoHeight()
        }
    }

    // MARK: - Labels

    private func rebuildLabelChips() {
        for view in labelStack.arrangedSubviews {
            labelStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for label in note.labels {
            let chip = LabelChipView(labelName: label)
            chip.onRemove = { [weak self] in
                self?.removeLabelOfferingUndo(label)
            }
            labelStack.addArrangedSubview(chip)
        }
        dateAfterLabels.constant = note.labels.isEmpty ? 0 : 6
    }

    private func addLabel(_ raw: String) {
        let normalized = NoteLabel.normalize(raw)
        guard !normalized.isEmpty, !note.labels.contains(normalized) else { return }
        noteDocument.edit { $0.labels.append(normalized) }
        rebuildLabelChips()
    }

    private func removeLabel(_ name: String) {
        guard let idx = note.labels.firstIndex(of: name) else { return }
        noteDocument.adjust { $0.labels.remove(at: idx) }
        rebuildLabelChips()
    }

    /// A chip is one click or key press, so removing a label that way can be
    /// taken back: the label returns to the place it had.
    func removeLabelOfferingUndo(_ name: String) {
        guard let idx = note.labels.firstIndex(of: name) else { return }
        removeLabel(name)
        onLabelRemoved?(name) { [weak self] in
            guard let self = self, !self.note.labels.contains(name) else { return }
            self.noteDocument.adjust { $0.labels.insert(name, at: min(idx, $0.labels.count)) }
            self.rebuildLabelChips()
        }
    }

    @objc func showLabelMenu() {
        guard !geometry.collapsed else { return }
        let menu = makeLabelMenu()
        let p = NSPoint(x: labelButton.bounds.minX, y: labelButton.bounds.maxY + 4)
        menu.popUp(positioning: nil, at: p, in: labelButton)
    }

    /// The labels to toggle on this note. A new one is made by typing `#name`
    /// in the body, so the menu offers no way to type one.
    func makeLabelMenu() -> NSMenu {
        let menu = NSMenu()
        menu.font = NSFont.systemFont(ofSize: 12)

        let known = store.allLabels()
        let union = Array(Set(known).union(note.labels)).sorted()

        if union.isEmpty {
            let empty = NSMenuItem(title: "No labels yet. Type #name in the note.", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for label in union {
                let item = NSMenuItem(
                    title: "#\(label)",
                    action: #selector(toggleLabelFromMenu(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = label
                if note.labels.contains(label) { item.state = .on }
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func toggleLabelFromMenu(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if note.labels.contains(name) {
            removeLabel(name)
        } else {
            addLabel(name)
        }
    }

    // MARK: - Persistence

    /// Write any debounced edit immediately. Quitting (or archiving) mid-sentence
    /// would otherwise drop everything typed since the last pause.
    ///
    /// Returns false when the text did not reach disk, so a caller that is
    /// about to end the process can save it somewhere else.
    @discardableResult
    func flushPendingSave() -> Bool {
        editor.endComposition()
        return noteDocument.flush()
    }

    /// The note as the window shows it now, which may be ahead of the file.
    var bufferedNote: Note { note }

    /// Tear down without persisting anything else. Used when the underlying
    /// file disappeared externally (e.g. an agent processed and removed the
    /// note) — without this guard, an in-flight debounced save would
    /// resurrect the file right after `reconcileOpenWindows` closed the
    /// window.
    ///
    /// Text typed since the last save is written where the note went first. When
    /// that cannot be done the window stays open, a retry is armed, and this
    /// returns false. `textKeptElsewhere` is for a caller that has put the text
    /// in a recovery file itself.
    @discardableResult
    func closeAfterExternalDeletion(textKeptElsewhere: Bool = false) -> Bool {
        guard case .closed = noteDocument.close(textKeptElsewhere ? .externalDeletionTextKept : .externalDeletion) else {
            return false
        }
        window?.close()
        return true
    }
}
