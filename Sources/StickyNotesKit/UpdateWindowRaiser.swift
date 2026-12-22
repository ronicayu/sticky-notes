import AppKit
import Sparkle

/// Keeps Sparkle's windows from opening under the floating notes. Sparkle opens
/// them at the normal level, so a note in the middle of the screen would cover
/// the question it asks, its buttons included.
///
/// They follow the same rule as the app's own windows (`AppWindowPlacement`):
/// above the notes while this app is in use, and not over other apps, where
/// Sparkle means a scheduled update to wait quietly. The one-time question about
/// automatic checks is the exception: it comes up at launch, when this app may
/// not be active and the notes are, so it is always raised.
@MainActor
final class UpdateWindowRaiser: NSObject {
    private let isUpdateWindow: @MainActor (NSWindow) -> Bool
    private let isAppActive: @MainActor () -> Bool
    private let adopted = NSMapTable<NSWindow, AppWindowPlacement>.weakToStrongObjects()
    private let alwaysRaised = NSHashTable<NSWindow>.weakObjects()

    init(
        isUpdateWindow: @escaping @MainActor (NSWindow) -> Bool = UpdateWindowRaiser.belongsToSparkle,
        isAppActive: @escaping @MainActor () -> Bool = { NSApp.isActive }
    ) {
        self.isUpdateWindow = isUpdateWindow
        self.isAppActive = isAppActive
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
        let bundle = Bundle(for: type(of: controller))
        return bundle != Bundle.main && bundle == Bundle(for: SPUUpdater.self)
    }

    func adoptOpenWindows(alwaysRaised: Bool = false) {
        for window in NSApp.windows { adopt(window, alwaysRaised: alwaysRaised) }
    }

    @objc private func windowAppeared(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        adopt(window, alwaysRaised: false)
    }

    func adopt(_ window: NSWindow, alwaysRaised raised: Bool) {
        guard !alwaysRaised.contains(window), isUpdateWindow(window) else { return }
        if raised {
            // The window may have been seen on screen first, and follow the usual rule by now.
            adopted.removeObject(forKey: window)
            alwaysRaised.add(window)
            window.level = AppWindowPlacement.raisedLevel
            window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
        } else if adopted.object(forKey: window) == nil {
            let isAppActive = isAppActive
            adopted.setObject(
                AppWindowPlacement(window: window, isAppActive: { MainActor.assumeIsolated { isAppActive() } }),
                forKey: window)
        }
    }
}
