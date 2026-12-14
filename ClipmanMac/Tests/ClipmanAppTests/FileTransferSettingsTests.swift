import ClipmanCore
import Foundation
import XCTest
@testable import Paxclip

final class FileTransferSettingsTests: XCTestCase {
    private let supportURL = URL(fileURLWithPath: "/tmp/Paxclip-Tests/ClipVault", isDirectory: true)

    func testDefaultsMapToServiceConfiguration() {
        let settings = ClipmanSettings.defaults(applicationSupport: supportURL)
        XCTAssertFalse(settings.fileTransferEnabled)
        XCTAssertTrue(settings.fileTransferAutoReceive)
        XCTAssertTrue(settings.fileTransferSyncText)
        XCTAssertFalse(settings.fileTransferBroadcastToAll)
        XCTAssertEqual(settings.fileTransferCacheDirectory, "")
        XCTAssertEqual(settings.fileTransferCacheMaxBytes, 5 * 1024 * 1024 * 1024)
        XCTAssertEqual(settings.fileTransferRetentionHours, 24)
        XCTAssertEqual(settings.fileTransferMaxConcurrentTransfers, 2)
        XCTAssertEqual(settings.fileTransferListenPort, 0)
        // ADR-008/ADR-012.1: the unpaired delivery surface and its one-shot hint stay off.
        XCTAssertFalse(settings.fileTransferAllowUnpairedOffers)
        XCTAssertFalse(settings.fileTransferUnpairedHintShown)

        let configuration = settings.fileTransferConfiguration
        XCTAssertFalse(configuration.enabled)
        XCTAssertTrue(configuration.autoReceive)
        XCTAssertTrue(configuration.syncText)
        XCTAssertFalse(configuration.broadcastToAll)
        XCTAssertEqual(configuration.cacheMaxBytes, 5 * 1024 * 1024 * 1024)
        XCTAssertEqual(configuration.retentionHours, 24)
        XCTAssertEqual(configuration.maxConcurrentTransfers, 2)
        XCTAssertFalse(configuration.allowUnpairedOffers)
    }

    func testOldSettingsWithoutFileTransferKeysDecodeWithDefaults() throws {
        let json = """
        {"machineName":"Old Mac","deviceName":"Old Mac","databasePath":"/tmp/history.clipdb"}
        """
        let settings = try JSONDecoder().decode(ClipmanSettings.self, from: Data(json.utf8))
        XCTAssertFalse(settings.fileTransferEnabled)
        XCTAssertTrue(settings.fileTransferAutoReceive)
        XCTAssertTrue(settings.fileTransferSyncText)
        XCTAssertEqual(settings.fileTransferRetentionHours, 24)
        XCTAssertEqual(settings.fileTransferMaxConcurrentTransfers, 2)
        XCTAssertFalse(settings.fileTransferAllowUnpairedOffers)
        XCTAssertFalse(settings.fileTransferUnpairedHintShown)
    }

    func testPersistedValuesRoundTripAndClamp() throws {
        var settings = ClipmanSettings.defaults(applicationSupport: supportURL)
        settings.fileTransferEnabled = true
        settings.fileTransferAutoReceive = false
        settings.fileTransferSyncText = false
        settings.fileTransferBroadcastToAll = true
        settings.fileTransferCacheDirectory = "  /tmp/received  "
        settings.fileTransferCacheMaxBytes = 1
        settings.fileTransferRetentionHours = -5
        settings.fileTransferMaxConcurrentTransfers = 99
        settings.fileTransferListenPort = 100_000
        settings.fileTransferAllowUnpairedOffers = true
        settings.fileTransferUnpairedHintShown = true

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ClipmanSettings.self, from: data)
        XCTAssertTrue(decoded.fileTransferEnabled)
        XCTAssertFalse(decoded.fileTransferAutoReceive)
        XCTAssertFalse(decoded.fileTransferSyncText)
        XCTAssertTrue(decoded.fileTransferBroadcastToAll)
        XCTAssertEqual(decoded.fileTransferCacheDirectory, "/tmp/received")
        XCTAssertEqual(decoded.fileTransferCacheMaxBytes, 64 * 1024 * 1024)
        XCTAssertEqual(decoded.fileTransferRetentionHours, 1)
        XCTAssertEqual(decoded.fileTransferMaxConcurrentTransfers, 4)
        XCTAssertEqual(decoded.fileTransferListenPort, 65_535)
        XCTAssertTrue(decoded.fileTransferAllowUnpairedOffers)
        XCTAssertTrue(decoded.fileTransferUnpairedHintShown)

        let configuration = decoded.fileTransferConfiguration
        XCTAssertTrue(configuration.enabled)
        XCTAssertFalse(configuration.autoReceive)
        XCTAssertTrue(configuration.broadcastToAll)
        XCTAssertTrue(configuration.allowUnpairedOffers)
    }

    /// Acceptance #9: marking the one-shot hint as seen never changes the unpaired switch.
    func testHintShownFlagNeverTogglesTheUnpairedSwitch() throws {
        var settings = ClipmanSettings.defaults(applicationSupport: supportURL)
        let before = settings.fileTransferAllowUnpairedOffers
        settings.fileTransferUnpairedHintShown = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ClipmanSettings.self, from: data)
        XCTAssertTrue(decoded.fileTransferUnpairedHintShown)
        XCTAssertEqual(decoded.fileTransferAllowUnpairedOffers, before)
    }
}
