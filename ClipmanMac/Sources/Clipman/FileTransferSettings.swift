import ClipmanCore
import Foundation

extension ClipmanSettings {
    /// Maps the persisted settings onto the service configuration. The service clamps a few
    /// values again, but keeping the mapping here lets the preferences page show exactly what
    /// will run.
    var fileTransferFilterRules: FileTransferFilterRules {
        var rules = FileTransferFilterRules.default
        rules.autoCacheMode = FileTransferModes.normalize(fileTransferAutoCacheMode)
        rules.autoCacheMaxBytes = fileTransferAutoCacheMaxBytes
        rules.skipHidden = fileTransferSkipHiddenFiles
        rules.skipSystem = fileTransferSkipSystemFiles
        rules.blockedExtensions = fileTransferBlockedExtensions
        rules.excludedDirectories = fileTransferExcludedDirectories
        return rules
    }

    var fileTransferConfiguration: FileTransferServiceConfiguration {
        FileTransferServiceConfiguration(
            enabled: fileTransferEnabled,
            autoReceive: fileTransferAutoReceive,
            syncText: fileTransferSyncText,
            discoveryEnabled: fileTransferDiscoveryEnabled,
            broadcastToAll: fileTransferBroadcastToAll,
            cacheDirectory: fileTransferCacheDirectory,
            cacheMaxBytes: fileTransferCacheMaxBytes,
            retentionHours: fileTransferRetentionHours,
            maxConcurrentTransfers: fileTransferMaxConcurrentTransfers,
            listenPort: fileTransferListenPort,
            allowUnpairedOffers: fileTransferAllowUnpairedOffers,
            filterRules: fileTransferFilterRules,
            publishToClipboard: fileTransferPublishToClipboard
        )
    }
}

/// Thread-safe holder for the device name shown to paired peers. The transfer service reads it
/// while creating or refreshing its identity on its own queue, so it cannot read the main-thread
/// settings directly.
final class FileTransferDeviceNameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""

    func update(_ newValue: String) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    var current: String {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
