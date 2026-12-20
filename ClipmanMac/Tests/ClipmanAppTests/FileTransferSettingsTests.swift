import ClipmanCore
import Foundation
import XCTest
@testable import Paxclip

final class FileTransferSettingsTests: XCTestCase {
    private let supportURL = URL(fileURLWithPath: "/tmp/Paxclip-Tests/Paxclip", isDirectory: true)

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
        XCTAssertFalse(settings.fileTransferPublishToClipboard)
        XCTAssertEqual(settings.fileTransferAutoCacheMode, FileTransferModes.small)
        XCTAssertEqual(settings.fileTransferAutoCacheMaxBytes, FileTransferFilterRules.defaultAutoCacheMaxBytes)
        XCTAssertTrue(settings.fileTransferSkipHiddenFiles)
        XCTAssertTrue(settings.fileTransferSkipSystemFiles)
        XCTAssertEqual(settings.fileTransferBlockedExtensions, FileTransferFilterRules.defaultBlockedExtensions)
        XCTAssertEqual(settings.fileTransferExcludedDirectories, [])

        let configuration = settings.fileTransferConfiguration
        XCTAssertFalse(configuration.enabled)
        XCTAssertTrue(configuration.autoReceive)
        XCTAssertTrue(configuration.syncText)
        XCTAssertFalse(configuration.broadcastToAll)
        XCTAssertEqual(configuration.cacheMaxBytes, 5 * 1024 * 1024 * 1024)
        XCTAssertEqual(configuration.retentionHours, 24)
        XCTAssertEqual(configuration.maxConcurrentTransfers, 2)
        XCTAssertFalse(configuration.allowUnpairedOffers)
        XCTAssertFalse(configuration.publishToClipboard)
        XCTAssertEqual(configuration.filterRules.autoCacheMode, FileTransferModes.small)
        XCTAssertEqual(configuration.filterRules.autoCacheMaxBytes, FileTransferFilterRules.defaultAutoCacheMaxBytes)
        XCTAssertTrue(configuration.filterRules.skipHidden)
        XCTAssertTrue(configuration.filterRules.skipSystem)
        XCTAssertEqual(configuration.filterRules.blockedExtensions, FileTransferFilterRules.defaultBlockedExtensions)
        XCTAssertEqual(configuration.filterRules.excludedDirectories, [])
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
        XCTAssertFalse(settings.fileTransferPublishToClipboard)
        XCTAssertEqual(settings.fileTransferAutoCacheMode, FileTransferModes.small)
        XCTAssertEqual(settings.fileTransferAutoCacheMaxBytes, FileTransferFilterRules.defaultAutoCacheMaxBytes)
        XCTAssertTrue(settings.fileTransferSkipHiddenFiles)
        XCTAssertTrue(settings.fileTransferSkipSystemFiles)
        XCTAssertEqual(settings.fileTransferBlockedExtensions, FileTransferFilterRules.defaultBlockedExtensions)
        XCTAssertEqual(settings.fileTransferExcludedDirectories, [])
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
        settings.fileTransferPublishToClipboard = true
        settings.fileTransferAutoCacheMode = "TYPES"
        settings.fileTransferAutoCacheMaxBytes = 5 * 1024 * 1024 * 1024
        settings.fileTransferSkipHiddenFiles = false
        settings.fileTransferSkipSystemFiles = false
        settings.fileTransferBlockedExtensions = [" .pem ", "", ".key", ".PEM"]
        settings.fileTransferExcludedDirectories = [" /tmp/private ", "/tmp/private", ""]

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
        XCTAssertTrue(decoded.fileTransferPublishToClipboard)
        XCTAssertEqual(decoded.fileTransferAutoCacheMode, FileTransferModes.types)
        XCTAssertEqual(decoded.fileTransferAutoCacheMaxBytes, 4 * 1024 * 1024 * 1024)
        XCTAssertFalse(decoded.fileTransferSkipHiddenFiles)
        XCTAssertFalse(decoded.fileTransferSkipSystemFiles)
        XCTAssertEqual(decoded.fileTransferBlockedExtensions, [".pem", ".key"])
        XCTAssertEqual(decoded.fileTransferExcludedDirectories, ["/tmp/private"])

        let configuration = decoded.fileTransferConfiguration
        XCTAssertTrue(configuration.enabled)
        XCTAssertFalse(configuration.autoReceive)
        XCTAssertTrue(configuration.broadcastToAll)
        XCTAssertTrue(configuration.allowUnpairedOffers)
        XCTAssertTrue(configuration.publishToClipboard)
        XCTAssertEqual(configuration.filterRules.autoCacheMode, FileTransferModes.types)
        XCTAssertEqual(configuration.filterRules.autoCacheMaxBytes, 4 * 1024 * 1024 * 1024)
        XCTAssertFalse(configuration.filterRules.skipHidden)
        XCTAssertFalse(configuration.filterRules.skipSystem)
        XCTAssertEqual(configuration.filterRules.blockedExtensions, [".pem", ".key"])
        XCTAssertEqual(configuration.filterRules.excludedDirectories, ["/tmp/private"])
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
