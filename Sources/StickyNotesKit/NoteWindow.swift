import AppKit

final class NoteWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Smallest width of any note window: the four chrome buttons and at least 62 pt
    /// of bar to drag by.
    static let minimumWidth: CGFloat = 160

    /// Called when something orders the window in, whoever it is.
    var onOrderFront: (() -> Void)?

    override func orderFront(_ sender: Any?) {
        onOrderFront?()
        super.orderFront(sender)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        onOrderFront?()
        super.makeKeyAndOrderFront(sender)
    }

    /// Don't let AppKit auto-fit the window when the display configuration
    /// changes (e.g. an external monitor is plugged in). The default
    /// implementation can resize a borderless+resizable window — including
    /// snapping it to the new screen's full width — which trashes the
    /// user-chosen size of a collapsed sticky note.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        return frameRect
    }

    /// Bring a saved frame onto a screen when no screen lets the person take hold
    /// of it: a note left next to an external display that is gone must have its
    /// drag zone reachable when the app reopens. A frame the person can still
    /// grab stays as it is, even when it hangs over the edge of a screen or lies
    /// across two of them.
    static func clampToVisibleScreen(_ rect: NSRect) -> NSRect {
        fit(rect, into: NSScreen.screens.map(\.visibleFrame))
    }

    /// `clampToVisibleScreen` for the given visible frames, one per screen.
    static func fit(_ rect: NSRect, into screens: [NSRect]) -> NSRect {
        isGrabbable(rect, on: screens) ? rect : clamp(rect, into: screens)
    }

    /// Whether the top strip of a note, the part that drags it, lies on a screen
    /// in full height and wide enough to take hold of, and the note is not larger
    /// than that screen, whose edge would hide its far corner.
    static func isGrabbable(_ rect: NSRect, on screens: [NSRect]) -> Bool {
        let strip = min(rect.height, NoteWindowController.collapsedHeight)
        let drag = NSRect(x: rect.minX, y: rect.maxY - strip, width: rect.width, height: strip)
        let wide = min(rect.width, minimumGrabWidth)
        return screens.contains { screen in
            let shown = screen.intersection(drag)
            return shown.height >= strip - 0.5 && shown.width >= wide - 0.5
                && rect.width <= screen.width + 0.5 && rect.height <= screen.height + 0.5
        }
    }

    private static let minimumGrabWidth: CGFloat = 80

    /// Move a frame wholly onto the screen it overlaps most, shrinking it to fit.
    static func clamp(_ rect: NSRect, into screens: [NSRect]) -> NSRect {
        func area(_ r: NSRect) -> CGFloat { max(0, r.width) * max(0, r.height) }
        guard let v = screens.max(by: { area($0.intersection(rect)) < area($1.intersection(rect)) }) else { return rect }
        var r = rect
        r.size.width = min(r.size.width, v.size.width)
        r.size.height = min(r.size.height, v.size.height)
        r.origin.x = min(max(r.origin.x, v.minX), v.maxX - r.size.width)
        r.origin.y = min(max(r.origin.y, v.minY), v.maxY - r.size.height)
        return r
    }

    /// How a note joins Spaces and full-screen apps. A floating note follows you
    /// to every Space and shows over a full-screen app, as the quick switcher does.
    /// A desktop note belongs to the desk it is on, so it does neither. With
    /// `overFullScreen` off, a floating note still follows you across Spaces but
    /// stays out of full-screen apps.
    static func collectionBehavior(for level: NoteFloatLevel, overFullScreen: Bool = true) -> NSWindow.CollectionBehavior {
        switch level {
        case .floating:
            var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary]
            if overFullScreen { behavior.insert(.fullScreenAuxiliary) }
            return behavior
        case .desktop: return [.stationary]
        }
    }

    /// A desktop note sits above the wallpaper and its icons, below every window.
    static func windowLevel(for level: NoteFloatLevel) -> NSWindow.Level {
        switch level {
        case .floating: return .floating
        case .desktop: return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        }
    }

    /// What the window was last asked to share as. Reading `sharingType` back is
    /// no proof of it: a session without a live screen reports `.none` for every
    /// write.
    private(set) var requestedSharingType: NSWindow.SharingType = .readOnly

    /// Put the window where a float level and its placement options say it belongs.
    func place(level: NoteFloatLevel, _ placement: WindowPlacement) {
        let raised = placement.raisedWhileKey && level == .desktop
        self.level = NoteWindow.windowLevel(for: raised ? .floating : level)
        collectionBehavior = NoteWindow.collectionBehavior(for: level, overFullScreen: placement.overFullScreen)
        requestedSharingType = placement.hiddenFromScreenSharing ? .none : .readOnly
        sharingType = requestedSharingType
    }

    static let translucentAlpha: CGFloat = 0.75

    /// How see-through a translucent note is: opaque while the pointer or the
    /// keyboard is on it, and always under Reduce Transparency.
    static func translucencyAlpha(translucent: Bool, engaged: Bool) -> CGFloat {
        translucent && !engaged && Appearance.allowsFadedNotes ? translucentAlpha : 1
    }

    /// A panel that does not activate the app lets a note take typing without
    /// pulling the app you were in to the background. Whether IME, Services and
    /// the find bar keep working there is not settled, so it is a prototype that
    /// `Settings.nonActivatingNotePanels` turns on, and nothing ships with it on.
    init(contentRect: NSRect, nonActivating: Bool = false) {
        var mask: NSWindow.StyleMask = [.borderless, .resizable]
        if nonActivating { mask.insert(.nonactivatingPanel) }
        super.init(
            contentRect: contentRect,
            styleMask: mask,
            backing: .buffered,
            defer: false
        )
        // A panel hides when the app is not active and floats by default; a note
        // does neither on its own.
        hidesOnDeactivate = false
        isFloatingPanel = false
        becomesKeyOnlyIfNeeded = false
        isMovableByWindowBackground = false
        level = .floating
        collectionBehavior = NoteWindow.collectionBehavior(for: .floating)
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
    }

    /// A borderless window may not offer key equivalents to `NSApp.mainMenu`
    /// itself, so offer them here. The Edit, Note and View menus carry every
    /// shortcut a note answers; the text view's own ⌘B / ⌘I / ⌘E / ⌘↩ are tried
    /// first, through `super`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }
}
