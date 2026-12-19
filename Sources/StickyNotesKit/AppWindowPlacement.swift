import AppKit

/// Keeps one of the app's own windows (the Notes panel, Settings) above the
/// floating notes and on the Space the person is looking at.
///
/// A note floats at `.floating` on every Space, so a window at `.normal` opens
/// underneath any note in the middle of the screen. A window one step above
/// `.floating` cannot be covered by a note, but that level also stays over other
/// apps' windows. So the window takes the raised level only while this app is
/// active and drops back to `.normal` when the person switches away.
/// `.moveToActiveSpace` makes it open on the current Space, and
/// `.fullScreenAuxiliary` lets it open over a full-screen app without switching
/// Space. Neither changes where the window sits while the app is in the background.
@MainActor
final class AppWindowPlacement: NSObject {
    static let raisedLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    /// Whether the app is active. Replaced in tests, where the host never is.
    static var isAppActive: () -> Bool = { NSApp.isActive }

    private weak var window: NSWindow?

    init(window: NSWindow) {
        self.window = window
        super.init()
        window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(activityChanged),
                           name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(activityChanged),
                           name: NSApplication.didResignActiveNotification, object: nil)
        refresh()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func activityChanged() {
        refresh()
    }

    /// Sets the level for the app's current activity. Call before ordering the
    /// window in, because activation can finish after the window is already up.
    func refresh() {
        window?.level = AppWindowPlacement.isAppActive() ? AppWindowPlacement.raisedLevel : .normal
    }
}
