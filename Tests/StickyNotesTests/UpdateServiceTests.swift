import Sparkle
import XCTest
@testable import StickyNotesKit

final class UpdateServiceTests: XCTestCase {
    private let key = Data(repeating: 7, count: 32).base64EncodedString()

    func test_isConfigured_whenFeedIsHttpsAndKeyIsAnEd25519PublicKey() {
        XCTAssertTrue(UpdateService.isConfigured(infoDictionary: [
            "SUFeedURL": "https://example.com/appcast.xml",
            "SUPublicEDKey": key,
        ]))
    }

    func test_isNotConfigured_withoutAFeedOrKey() {
        XCTAssertFalse(UpdateService.isConfigured(infoDictionary: nil))
        XCTAssertFalse(UpdateService.isConfigured(infoDictionary: [:]))
        XCTAssertFalse(UpdateService.isConfigured(infoDictionary: ["SUFeedURL": "https://example.com/a.xml"]))
        XCTAssertFalse(UpdateService.isConfigured(infoDictionary: ["SUPublicEDKey": key]))
    }

    func test_isNotConfigured_forAPlainHttpFeed() {
        XCTAssertFalse(UpdateService.isConfigured(infoDictionary: [
            "SUFeedURL": "http://example.com/appcast.xml",
            "SUPublicEDKey": key,
        ]))
    }

    func test_isNotConfigured_forAKeyThatIsNotThirtyTwoBytes() {
        XCTAssertFalse(UpdateService.isConfigured(infoDictionary: [
            "SUFeedURL": "https://example.com/appcast.xml",
            "SUPublicEDKey": Data(repeating: 7, count: 16).base64EncodedString(),
        ]))
        XCTAssertFalse(UpdateService.isConfigured(infoDictionary: [
            "SUFeedURL": "https://example.com/appcast.xml",
            "SUPublicEDKey": "not base64",
        ]))
    }

    @MainActor
    func test_aBundleWithoutAFeed_offersNoUpdateCheck() {
        let isolated = IsolatedSettings()
        defer { isolated.tearDown() }
        let service = UpdateService(bundle: Bundle(for: UpdateServiceTests.self), settings: isolated.settings)

        XCTAssertFalse(service.isAvailable)
        XCTAssertFalse(service.canCheckForUpdates)
    }

    func test_betaUpdates_areOffByDefault() {
        let isolated = IsolatedSettings()
        defer { isolated.tearDown() }
        XCTAssertFalse(isolated.settings.receiveBetaUpdates)
    }

    func test_betaUpdates_persistInTheSettingsStore() {
        let isolated = IsolatedSettings()
        defer { isolated.tearDown() }
        isolated.settings.receiveBetaUpdates = true
        let reopened = Settings(defaults: isolated.settings.defaults, localRootURL: isolated.localRoot,
                                iCloudRootURL: isolated.iCloudRoot)
        XCTAssertTrue(reopened.receiveBetaUpdates)
        reopened.receiveBetaUpdates = false
        XCTAssertFalse(isolated.settings.receiveBetaUpdates)
    }

    func test_allowedChannels_followTheSetting() {
        XCTAssertEqual(UpdateService.allowedChannels(receiveBetaUpdates: true), ["beta"])
        XCTAssertEqual(UpdateService.allowedChannels(receiveBetaUpdates: false), [])
    }

    @MainActor
    func test_theUpdaterDelegate_readsTheSettingAtEachCheck() {
        let isolated = IsolatedSettings()
        defer { isolated.tearDown() }
        let bundle = Bundle(for: UpdateServiceTests.self)
        let service = UpdateService(bundle: bundle, settings: isolated.settings)
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle,
                                 userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: nil),
                                 delegate: nil)

        XCTAssertEqual(service.allowedChannels(for: updater), [])
        isolated.settings.receiveBetaUpdates = true
        XCTAssertEqual(service.allowedChannels(for: updater), ["beta"])
        isolated.settings.receiveBetaUpdates = false
        XCTAssertEqual(service.allowedChannels(for: updater), [])
    }
}
