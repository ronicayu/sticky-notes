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

    /// One step above the raised level, for the quick switcher: it opens over the
    /// Notes panel and Settings.
    static let switcherLevel = NSWindow.Level(rawValue: raisedLevel.rawValue + 1)

    private weak var window: NSWindow?
    private let isAppActive: () -> Bool

    /// `isAppActive` is a parameter so a test host, which is never active, can
    /// stand in for one.
    init(window: NSWindow, isAppActive: @escaping () -> Bool = { NSApp.isActive }) {
        self.window = window
        self.isAppActive = isAppActive
        super.init()
        window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(activityChanged),
                           name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(activityChanged),
                           name: NSApplication.didResignActiveNotification, object: nil)
        // The system may refuse to activate the app. A window that is key is the one
        // the person is working in, so it must not sit under the notes then.
        center.addObserver(self, selector: #selector(activityChanged),
                           name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(activityChanged),
                           name: NSWindow.didResignKeyNotification, object: window)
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
        guard let window = window else { return }
        window.level = isAppActive() || window.isKeyWindow ? AppWindowPlacement.raisedLevel : .normal
    }
}
