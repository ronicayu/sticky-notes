import AppKit
import XCTest
@testable import StickyNotesKit

/// The Notes panel and Settings open above floating notes and on the active
/// Space, and stop floating over other apps when this app is in the background.
@MainActor final class AppWindowPlacementTests: XCTestCase {
    private var root: URL!
    private var isolated: IsolatedSettings!
    private var appIsActive = false

    @MainActor private final class NoCoordinator: SettingsCoordinator {
        func applyStorageMode(_ mode: SettingsWindowController.StorageMode) {}
        func applyDailyPattern(_ pattern: String?) {}
        func applyDailyTemplate(_ path: String?) {}
        func revealStorageFolder() {}
        func openTodaysDailyNote() {}
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Placement-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        isolated = IsolatedSettings()
        appIsActive = false
    }

    override func tearDown() async throws {
        isolated.tearDown()
        try? FileManager.default.removeItem(at: root)
    }

    private func makePanel() -> NotesPanelController {
        NotesPanelController(
            store: NoteStore(rootURL: root), onActivate: { _ in }, isAppActive: { [unowned self] in appIsActive })
    }

    private func makeSettings() -> SettingsWindowController {
        SettingsWindowController(
            coordinator: NoCoordinator(), settings: isolated.settings, isAppActive: { [unowned self] in appIsActive })
    }

    private func appWindows() -> [(name: String, controller: NSWindowController)] {
        [("Notes panel", makePanel()), ("Settings", makeSettings())]
    }

    private func activityChanges(to active: Bool) {
        appIsActive = active
        NotificationCenter.default.post(
            name: active ? NSApplication.didBecomeActiveNotification : NSApplication.didResignActiveNotification,
            object: NSApp)
    }

    func testAppWindowsSitAboveFloatingNotesWhileTheAppIsActive() throws {
        for (name, controller) in appWindows() {
            let window = try XCTUnwrap(controller.window)
            activityChanges(to: true)
            XCTAssertGreaterThan(window.level.rawValue, NSWindow.Level.floating.rawValue, name)
        }
    }

    func testAppWindowsDropBelowOtherAppsWhenTheAppIsInTheBackground() throws {
        for (name, controller) in appWindows() {
            let window = try XCTUnwrap(controller.window)
            activityChanges(to: true)
            activityChanges(to: false)
            XCTAssertEqual(window.level, .normal, "\(name) kept floating over other apps")
            activityChanges(to: true)
            XCTAssertGreaterThan(window.level.rawValue, NSWindow.Level.floating.rawValue, name)
        }
    }

    func testAppWindowsOpenOnTheActiveSpaceAndOverFullScreenApps() throws {
        for (name, controller) in appWindows() {
            let behavior = try XCTUnwrap(controller.window).collectionBehavior
            XCTAssertTrue(behavior.contains(.moveToActiveSpace), name)
            XCTAssertTrue(behavior.contains(.fullScreenAuxiliary), name)
            XCTAssertFalse(behavior.contains(.canJoinAllSpaces), "\(name) would follow the person to every Space")
        }
    }

    func testAWindowShownBeforeTheAppIsActiveIsRaisedWhenActivationArrives() throws {
        let panel = makePanel()
        let window = try XCTUnwrap(panel.window)
        defer { window.close() }

        panel.showWindow(nil)
        XCTAssertEqual(window.level, .normal, "raised before the app was active")

        activityChanges(to: true)

        XCTAssertGreaterThan(window.level.rawValue, NSWindow.Level.floating.rawValue)
    }

    func testShowingAWindowWhileTheAppIsActiveRaisesItEvenIfTheLevelWasReset() throws {
        let panel = makePanel()
        let window = try XCTUnwrap(panel.window)
        defer { window.close() }
        appIsActive = true
        window.level = .normal

        panel.showWindow(nil)

        XCTAssertGreaterThan(window.level.rawValue, NSWindow.Level.floating.rawValue)
    }

    func testTheQuickSwitcherOpensAboveTheRaisedAppWindows() throws {
        let switcher = QuickSwitcherController(store: NoteStore(rootURL: root), onChoose: { _ in })
        let level = try XCTUnwrap(switcher.window).level

        XCTAssertGreaterThan(level.rawValue, AppWindowPlacement.raisedLevel.rawValue)
    }
}
