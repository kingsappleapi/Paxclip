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

        let configuration = settings.fileTransferConfiguration
        XCTAssertFalse(configuration.enabled)
        XCTAssertTrue(configuration.autoReceive)
        XCTAssertTrue(configuration.syncText)
        XCTAssertFalse(configuration.broadcastToAll)
        XCTAssertEqual(configuration.cacheMaxBytes, 5 * 1024 * 1024 * 1024)
        XCTAssertEqual(configuration.retentionHours, 24)
        XCTAssertEqual(configuration.maxConcurrentTransfers, 2)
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

        let configuration = decoded.fileTransferConfiguration
        XCTAssertTrue(configuration.enabled)
        XCTAssertFalse(configuration.autoReceive)
        XCTAssertTrue(configuration.broadcastToAll)
    }
}
