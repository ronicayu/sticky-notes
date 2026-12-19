import AppKit

/// One thing the palette can run: a menu item of the app, with the title and
/// shortcut the palette shows for it.
struct PaletteCommand {
    let title: String
    let shortcut: String
    let isEnabled: Bool
    let item: NSMenuItem

    /// A switch that is on, as its menu item shows it with a check mark.
    var isOn: Bool { item.state == .on }

    /// Send the item's action to its target, as choosing it in its menu does.
    @MainActor func run() {
        guard let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }
}

/// The commands of the app's own menus, gathered for the ⌘K palette. Nothing is
/// listed twice or defined here: a command is a menu item, so it runs the code the
/// menu runs, and a new menu item shows up without touching the palette.
@MainActor enum ActionPalette {
    /// Marks a menu item the palette must not list, such as the one that opens it.
    static let excludedIdentifier = NSUserInterfaceItemIdentifier("actionPaletteExcluded")

    /// A title for the palette that differs from the menu's, such as "Color: Pink"
    /// for the item named "Pink".
    final class Title {
        let text: String
        init(_ text: String) { self.text = text }
    }

    /// Every visible command of `menus`, enabled or not, in menu order. A submenu's
    /// items are named after it ("Arrange: Grid"), except for the submenus named in
    /// `flattening`, whose items stand alone. An action offered by two menus is
    /// listed once.
    static func commands(from menus: [NSMenu], flattening: Set<String> = []) -> [PaletteCommand] {
        var commands: [PaletteCommand] = []
        var seen: Set<String> = []

        func walk(_ menu: NSMenu, path: [String]) {
            menu.update()
            for item in menu.items where !item.isSeparatorItem && !item.isHidden && item.identifier != excludedIdentifier {
                if let submenu = item.submenu {
                    walk(submenu, path: flattening.contains(item.title) ? path : path + [item.title])
                    continue
                }
                guard let action = item.action else { continue }
                let name = (item.representedObject as? Title)?.text ?? item.title
                let title = (path + [name]).joined(separator: ": ")
                let target = item.target.map { "\(ObjectIdentifier($0))" } ?? "nil"
                guard seen.insert("\(NSStringFromSelector(action))|\(target)|\(item.tag)|\(title)").inserted else { continue }
                commands.append(PaletteCommand(
                    title: title, shortcut: shortcut(of: item), isEnabled: item.isEnabled, item: item
                ))
            }
        }
        for menu in menus { walk(menu, path: []) }
        return commands
    }

    /// The commands that match `query`, best first. Every word of the query must
    /// match the title, as a run of letters or in order. An empty query keeps menu order.
    static func rank(_ commands: [PaletteCommand], query: String) -> [PaletteCommand] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return commands }
        let scored: [(command: PaletteCommand, score: Int, order: Int)] = commands.enumerated().compactMap { index, command in
            var total = 0
            for word in words {
                guard let score = NoteSearch.fuzzyScore(query: word, in: command.title) else { return nil }
                total += score
            }
            return (command, command.isEnabled ? total : total - 1000, index)
        }
        return scored.sorted { ($0.score, -$0.order) > ($1.score, -$1.order) }.map(\.command)
    }

    /// The item's key equivalent as it is drawn in a menu: modifiers, then the key.
    static func shortcut(of item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        var text = ""
        if mask.contains(.control) { text += "⌃" }
        if mask.contains(.option) { text += "⌥" }
        if mask.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased() { text += "⇧" }
        if mask.contains(.command) { text += "⌘" }
        return text + item.keyEquivalent.uppercased()
    }
}

/// The ⌘K panel: a search field over the list of commands. ↑↓ move, Return runs,
/// Esc closes. It floats above the notes and the Notes panel, like the quick switcher.
@MainActor
final class ActionPaletteController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    enum Dismissal {
        /// Esc or ⌘K again: the person is still working where they were.
        case cancelled
        /// Another window took focus.
        case lostFocus
    }

    private let menus: () -> [NSMenu]
    private let flattening: Set<String>
    private let gather: ([NSMenu], Set<String>) -> [PaletteCommand]
    private let onRun: (PaletteCommand) -> Void
    private let onDismiss: (Dismissal) -> Void

    private let searchField = NSTextField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var all: [PaletteCommand] = []
    private var results: [PaletteCommand] = []
    private var isClosing = false

    /// `menus` is asked each time the palette opens, so it lists the menus as they are
    /// now. `onRun` is given the command after the palette has gone.
    init(
        menus: @escaping () -> [NSMenu], flattening: Set<String> = [],
        gather: (([NSMenu], Set<String>) -> [PaletteCommand])? = nil,
        onRun: @escaping (PaletteCommand) -> Void, onDismiss: @escaping (Dismissal) -> Void
    ) {
        self.menus = menus
        self.flattening = flattening
        self.gather = gather ?? { ActionPalette.commands(from: $0, flattening: $1) }
        self.onRun = onRun
        self.onDismiss = onDismiss

        let panel = ActionPalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.level = AppWindowPlacement.switcherLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityLabel("Actions")

        super.init(window: panel)
        panel.onCancel = { [weak self] in self?.dismiss(.cancelled) }
        panel.onResignKey = { [weak self] in self?.dismiss(.lostFocus) }
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Presentation

    func show() {
        prepare()
        positionOnActiveScreen()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(searchField)
    }

    /// Load the commands and reset the query, without presenting.
    func prepare() {
        isClosing = false
        all = gather(menus(), flattening)
        searchField.stringValue = ""
        runQuery("")
    }

    var isVisible: Bool { window?.isVisible ?? false }

    /// Close without running anything.
    func dismiss(_ reason: Dismissal = .cancelled) {
        guard !isClosing else { return }
        isClosing = true
        window?.orderOut(nil)
        onDismiss(reason)
    }

    private func positionOnActiveScreen() {
        guard let window = window else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { window.center(); return }
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.minY + visible.height * 0.62 - size.height / 2
        ))
    }

    // MARK: - UI

    private func setupUI() {
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Type a command…"
        searchField.font = NSFont.systemFont(ofSize: 18)
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search commands")

        let divider = NSBox()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowSizeStyle = .custom
        tableView.rowHeight = 30
        tableView.intercellSpacing = .zero
        tableView.style = .inset
        tableView.gridStyleMask = []
        tableView.backgroundColor = .clear
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.setAccessibilityLabel("Commands")

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = .tertiaryLabelColor
        statusLabel.alignment = .center

        let container = NSView()
        container.addSubview(searchField)
        container.addSubview(divider)
        container.addSubview(scrollView)
        container.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
            searchField.topAnchor.constraint(equalTo: container.topAnchor, constant: 16),

            divider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            divider.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 12),

            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -4),

            statusLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            statusLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
        ])
        window?.contentView = container
    }

    // MARK: - Query

    func controlTextDidChange(_ obj: Notification) {
        runQuery(searchField.stringValue)
    }

    /// Type `query` as the person would.
    func search(_ query: String) {
        searchField.stringValue = query
        runQuery(query)
    }

    /// The titles of the commands now listed, in order.
    var titles: [String] { results.map(\.title) }

    /// The commands now listed, in order.
    var commands: [PaletteCommand] { results }

    /// Which row is highlighted, or -1 for none.
    var selectedRow: Int { tableView.selectedRow }

    private func runQuery(_ query: String) {
        results = ActionPalette.rank(all, query: query)
        tableView.reloadData()
        if !results.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
        statusLabel.stringValue = results.isEmpty
            ? "No matching command"
            : "↑↓ to move  ·  ↩ to run  ·  esc to close"
    }

    // MARK: - Keys

    /// While the search field is being edited the field editor owns the keys, so the
    /// arrows, Return and Esc arrive here as command selectors.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        perform(selector)
    }

    /// What a key does. False for a key the field handles itself.
    @discardableResult
    func perform(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)): activateSelection()
        case #selector(NSResponder.cancelOperation(_:)): dismiss(.cancelled)
        default: return false
        }
        return true
    }

    private func moveSelection(by delta: Int) {
        guard !results.isEmpty else { return }
        let current = tableView.selectedRow
        let next = max(0, min(results.count - 1, (current < 0 ? 0 : current) + delta))
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
        announce(results[next])
    }

    /// Focus stays in the search field, so VoiceOver is told which command is
    /// highlighted.
    private func announce(_ command: PaletteCommand) {
        var text = command.title
        if command.isOn { text += ", on" }
        if !command.isEnabled { text += ", unavailable" }
        NSAccessibility.post(
            element: searchField, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    /// The row's view, once the table has made it.
    func rowView(_ row: Int) -> ActionPaletteCell? {
        tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? ActionPaletteCell
    }

    @objc private func rowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < results.count else { return }
        run(results[row])
    }

    /// What Return does: run the highlighted command. A command that does not apply
    /// right now beeps and the palette stays.
    func activateSelection() {
        let row = tableView.selectedRow
        guard row >= 0, row < results.count else { NSSound.beep(); return }
        run(results[row])
    }

    private func run(_ command: PaletteCommand) {
        guard command.isEnabled else { NSSound.beep(); return }
        guard !isClosing else { return }
        isClosing = true
        window?.orderOut(nil)
        onRun(command)
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ActionPaletteCell.reuseIdentifier, owner: self) as? ActionPaletteCell
            ?? ActionPaletteCell()
        cell.configure(with: results[row])
        return cell
    }
}

// MARK: - Panel

private final class ActionPalettePanel: NSPanel {
    var onCancel: (() -> Void)?
    var onResignKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}

// MARK: - Row

final class ActionPaletteCell: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("actionPaletteCell")

    private let checkLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")

    /// Whether the check mark of a switch that is on is showing.
    var showsCheck: Bool { checkLabel.stringValue == "✓" }

    init() {
        super.init(frame: .zero)
        identifier = ActionPaletteCell.reuseIdentifier
        checkLabel.translatesAutoresizingMaskIntoConstraints = false
        checkLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        checkLabel.alignment = .center
        checkLabel.setAccessibilityElement(false)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13)
        titleLabel.lineBreakMode = .byTruncatingTail
        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutLabel.font = NSFont.systemFont(ofSize: 12)
        shortcutLabel.textColor = .secondaryLabelColor
        shortcutLabel.alignment = .right
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(checkLabel)
        addSubview(titleLabel)
        addSubview(shortcutLabel)
        NSLayoutConstraint.activate([
            checkLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            checkLabel.widthAnchor.constraint(equalToConstant: 16),
            checkLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: checkLabel.trailingAnchor, constant: 4),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -8),
            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(with command: PaletteCommand) {
        titleLabel.stringValue = command.title
        titleLabel.textColor = command.isEnabled ? .labelColor : .tertiaryLabelColor
        checkLabel.stringValue = command.isOn ? "✓" : ""
        shortcutLabel.stringValue = command.shortcut
        setAccessibilityLabel(command.shortcut.isEmpty ? command.title : "\(command.title), \(command.shortcut)")
        setAccessibilityValue(command.isOn ? "on" : nil)
        setAccessibilityEnabled(command.isEnabled)
    }
}
