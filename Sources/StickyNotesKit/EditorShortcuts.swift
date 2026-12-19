import AppKit

/// What a formatting key does to the note being edited.
enum EditorCommand: Equatable {
    case bold, italic, code, strikethrough, link, toggleTask
    case heading(Int)

    var title: String {
        switch self {
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .code: return "Code"
        case .strikethrough: return "Strikethrough"
        case .link: return "Link"
        case .toggleTask: return "Toggle Task"
        case .heading(let level): return "Heading \(level)"
        }
    }
}

struct EditorShortcut {
    /// The key without modifiers, in lower case; `"\r"` is Return.
    let key: String
    let modifiers: NSEvent.ModifierFlags
    let command: EditorCommand

    /// The same chord as the menu item that shows it would write it.
    var chord: String { "\(key)+\(modifiers.rawValue)" }
}

/// The keys the note editor answers while it has focus. They are answered by the text view and not
/// by the main menu, so that the title field and the find bar never see them. A test holds this
/// list against the menus and the global hotkeys: a chord that is in more than one place would
/// run twice or not at all.
enum EditorShortcuts {
    static let all: [EditorShortcut] = [
        EditorShortcut(key: "b", modifiers: .command, command: .bold),
        EditorShortcut(key: "i", modifiers: .command, command: .italic),
        EditorShortcut(key: "e", modifiers: .command, command: .code),
        EditorShortcut(key: "\r", modifiers: .command, command: .toggleTask),
        EditorShortcut(key: "x", modifiers: [.command, .shift], command: .strikethrough),
        // Command-K belongs to the app-wide action palette.
        EditorShortcut(key: "k", modifiers: [.command, .option], command: .link)
    ] + (1...6).map {
        EditorShortcut(key: String($0), modifiers: [.command, .option], command: .heading($0))
    }

    static func command(for event: NSEvent) -> EditorCommand? {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        let key = event.keyCode == 36 || event.keyCode == 76 ? "\r" : event.charactersIgnoringModifiers?.lowercased()
        guard let key = key else { return nil }
        return all.first { $0.key == key && $0.modifiers == modifiers }?.command
    }

    static func shortcut(for command: EditorCommand) -> EditorShortcut? {
        all.first { $0.command == command }
    }
}
