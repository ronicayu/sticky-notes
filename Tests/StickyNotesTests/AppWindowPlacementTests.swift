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
        AppWindowPlacement.isAppActive = { [unowned self] in appIsActive }
    }

    override func tearDown() async throws {
        AppWindowPlacement.isAppActive = { NSApp.isActive }
        isolated.tearDown()
        try? FileManager.default.removeItem(at: root)
    }

    private func appWindows() -> [(name: String, controller: NSWindowController)] {
        let panel = NotesPanelController(store: NoteStore(rootURL: root), onActivate: { _ in })
        let settings = SettingsWindowController(coordinator: NoCoordinator(), settings: isolated.settings)
        return [("Notes panel", panel), ("Settings", settings)]
    }

    private func becomeActive(_ active: Bool) {
        appIsActive = active
        NotificationCenter.default.post(
            name: active ? NSApplication.didBecomeActiveNotification : NSApplication.didResignActiveNotification,
            object: NSApp)
    }

    func testAppWindowsSitAboveFloatingNotesWhileTheAppIsActive() throws {
        let noteLevel = NSWindow.Level.floating
        for (name, controller) in appWindows() {
            let window = try XCTUnwrap(controller.window)
            becomeActive(true)
            XCTAssertGreaterThan(window.level.rawValue, noteLevel.rawValue, name)
        }
    }

    func testAppWindowsDropBelowOtherAppsWhenTheAppIsInTheBackground() throws {
        for (name, controller) in appWindows() {
            let window = try XCTUnwrap(controller.window)
            becomeActive(true)
            becomeActive(false)
            XCTAssertEqual(window.level, .normal, "\(name) kept floating over other apps")
            becomeActive(true)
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

    func testShowingAWindowRaisesItEvenWhenActivationArrivesLater() throws {
        appIsActive = true
        let panel = NotesPanelController(store: NoteStore(rootURL: root), onActivate: { _ in })
        let window = try XCTUnwrap(panel.window)
        window.level = .normal

        panel.showWindow(nil)
        defer { window.close() }

        XCTAssertGreaterThan(window.level.rawValue, NSWindow.Level.floating.rawValue)
    }
}
