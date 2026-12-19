import AppKit

/// The pin in a note's chrome: shows whether the note floats or rests on the
/// desk, toggles it, and offers Translucent from its context menu. The note
/// window and the daily note window share it.
@MainActor final class PinControl: NSObject {
    let button: NSButton
    var onToggleFloat: () -> Void = {}
    var onToggleTranslucent: () -> Void = {}

    private static let name = "Float on Top"

    override init() {
        button = NSButton()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .inline
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = Appearance.chromeInk
        button.setAccessibilityLabel(PinControl.name)
        button.setAccessibilityRole(.button)
        super.init()
        button.target = self
        button.action = #selector(toggleFloat)
    }

    /// Redraw for the note's current state. The label stays the control's name;
    /// the state is its value, as the colour button does it.
    func update(level: NoteFloatLevel, translucent: Bool, symbolConfiguration: NSImage.SymbolConfiguration) {
        let floating = level == .floating
        let state = floating ? "Floating above all windows" : "On the desk"
        let action = floating ? "Click to put it on the desk" : "Click to float it above all windows"
        let image = NSImage(systemSymbolName: floating ? "pin.fill" : "pin", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfiguration)
        image?.isTemplate = true
        button.image = image
        button.toolTip = "\(state). \(action) (\u{2325}\u{2318}F)"
        button.setAccessibilityValue(floating ? "on" : "off")
        button.setAccessibilityHelp(action)

        let menu = NSMenu()
        let float = menu.addItem(withTitle: PinControl.name, action: #selector(toggleFloat), keyEquivalent: "f")
        float.keyEquivalentModifierMask = [.command, .option]
        float.target = self
        float.state = floating ? .on : .off
        let clear = menu.addItem(withTitle: "Translucent", action: #selector(toggleTranslucent), keyEquivalent: "t")
        clear.keyEquivalentModifierMask = [.command, .option]
        clear.target = self
        clear.state = translucent ? .on : .off
        button.menu = menu
    }

    @objc private func toggleFloat() { onToggleFloat() }
    @objc private func toggleTranslucent() { onToggleTranslucent() }
}

/// What the menu bar switches and the key state add to a window's float level.
struct WindowPlacement: Equatable {
    var overFullScreen = true
    var hiddenFromScreenSharing = false
    /// A Desk window the person has summoned sits at the floating level while it
    /// is key, so it is not opened under the app in front. The stored level is
    /// not touched.
    var raisedWhileKey = false
}
