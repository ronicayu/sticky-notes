import AppKit
import Sparkle

/// Keeps Sparkle's windows above the floating notes. Sparkle opens them at the
/// normal level, so a note in the middle of the screen would cover the question
/// it asks, its buttons included.
///
/// Unlike `AppWindowPlacement`, the level does not depend on whether this app is
/// active: a scheduled check opens its window while the person is in another app,
/// and the notes float over it there too.
@MainActor
final class UpdateWindowRaiser: NSObject {
    private let isUpdateWindow: @MainActor (NSWindow) -> Bool

    init(isUpdateWindow: @escaping @MainActor (NSWindow) -> Bool = UpdateWindowRaiser.belongsToSparkle) {
        self.isUpdateWindow = isUpdateWindow
        super.init()
        // Sparkle can hold a window back and show it later, so every window that
        // comes on screen is looked at, not only the ones the driver asks for.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowAppeared(_:)),
            name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    static func belongsToSparkle(_ window: NSWindow) -> Bool {
        guard let controller = window.windowController else { return false }
        return Bundle(for: type(of: controller)) == Bundle(for: SPUUpdater.self)
    }

    func raiseOpenWindows() {
        NSApp.windows.forEach(raise)
    }

    @objc private func windowAppeared(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        raise(window)
    }

    private func raise(_ window: NSWindow) {
        guard isUpdateWindow(window), window.level.rawValue < AppWindowPlacement.raisedLevel.rawValue else { return }
        window.level = AppWindowPlacement.raisedLevel
        window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
    }
}
