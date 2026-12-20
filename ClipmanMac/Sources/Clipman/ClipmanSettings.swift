import Foundation
import Carbon
import ClipmanCore

struct ClipmanSettings: Codable, Equatable {
    var machineName: String
    var deviceName: String
    var databasePath: String
    var storageMode: String
    var monitoringEnabled: Bool
    var soundsEnabled: Bool
    var clipMergeEnabled: Bool
    var clipMergeWindowMilliseconds: Int
    var clipMergeSeparatorMode: String
    var clipMergeCustomSeparator: String
    var multipleEntrySeparatorMode: String
    var multipleEntryCustomSeparator: String
    var showHistoryHotkey: HotkeyDescriptor
    var toggleMonitoringHotkey: HotkeyDescriptor
    var saveCurrentClipboardHotkey: HotkeyDescriptor?
    var quickClipHotkey: HotkeyDescriptor?
    var windowFrame: String
    var sortMode: String
    var sortDescending: Bool
    var fileHistorySortMode: String
    var fileHistorySortDescending: Bool
    var lastSelectedTab: Int
    var lastSelectedHistoryTab: String
    var historyTabOrder: [String]
    var linksHistoryEnabled: Bool
    var richTextHistoryEnabled: Bool
    var includeImagesInRichTextHistory: Bool
    var alsoAddCopiedImageFilesToRichTextHistory: Bool
    var groupFilter: String
    var historyFilterType: String
    var deviceFilter: String
    var confirmDeletions: Bool
    var confirmSingleModifierHotkeys: Bool
    var runAtStartup: Bool
    var captureClipboardOnStartup: Bool
    var captureUniversalClipboard: Bool
    var rememberDatabasePassword: Bool
    var autoCopyLatestRemoteText: Bool
    var pasteAfterEnter: Bool
    var dynamicHistoryMode: Bool
    var updateCheckFrequency: String
    var installUpdatesSilently: Bool
    var lastUpdateCheckUnixMs: Int64
    var quickCopyHotkeys: [String: HotkeyDescriptor]
    var quickPasteModes: [String: String]
    var ignoredApplications: [String]
    var sensitiveDataMode: String
    var sensitiveDataPresetIds: [String]
    var fileTransferEnabled: Bool
    var fileTransferAutoReceive: Bool
    var fileTransferSyncText: Bool
    var fileTransferDiscoveryEnabled: Bool
    var fileTransferBroadcastToAll: Bool
    var fileTransferCacheDirectory: String
    var fileTransferCacheMaxBytes: Int64
    var fileTransferRetentionHours: Int
    var fileTransferMaxConcurrentTransfers: Int
    var fileTransferListenPort: Int
    /// Whether a device that is not paired may ask for a direct-send confirmation (ADR-008).
    /// Off by default; accepting an offer never adds the device to the paired list.
    var fileTransferAllowUnpairedOffers: Bool
    /// One-shot flag for the first-launch direct-send guidance panel (ADR-012.1).
    var fileTransferUnpairedHintShown: Bool
    /// Put verified received files on the clipboard immediately instead of leaving them in the Inbox.
    var fileTransferPublishToClipboard: Bool
    /// "off", "small" (default) or "types"; decides auto-cache versus on-demand.
    var fileTransferAutoCacheMode: String
    var fileTransferAutoCacheMaxBytes: Int64
    var fileTransferSkipHiddenFiles: Bool
    var fileTransferSkipSystemFiles: Bool
    var fileTransferBlockedExtensions: [String]
    var fileTransferExcludedDirectories: [String]

    enum CodingKeys: String, CodingKey {
        case machineName, deviceName, databasePath, storageMode = "StorageMode", monitoringEnabled, soundsEnabled, clipMergeEnabled, clipMergeWindowMilliseconds, clipMergeSeparatorMode, clipMergeCustomSeparator, multipleEntrySeparatorMode, multipleEntryCustomSeparator, showHistoryHotkey, toggleMonitoringHotkey, saveCurrentClipboardHotkey, quickClipHotkey, windowFrame
        case sortMode, sortDescending, fileHistorySortMode, fileHistorySortDescending, lastSelectedTab, lastSelectedHistoryTab, historyTabOrder, linksHistoryEnabled, richTextHistoryEnabled, includeImagesInRichTextHistory, alsoAddCopiedImageFilesToRichTextHistory, groupFilter, historyFilterType, deviceFilter, confirmDeletions, confirmSingleModifierHotkeys, runAtStartup
        case captureClipboardOnStartup, captureUniversalClipboard
        case rememberDatabasePassword
        case autoCopyLatestRemoteText, pasteAfterEnter, dynamicHistoryMode, updateCheckFrequency, installUpdatesSilently, lastUpdateCheckUnixMs, quickCopyHotkeys, quickPasteModes
        case ignoredApplications
        case sensitiveDataMode = "SensitiveDataMode"
        case sensitiveDataPresetIds = "SensitiveDataPresetIds"
        case ignoredProcesses = "IgnoredProcesses"
        case legacyQuickCopyHotkey = "quickCopyHotkey"
        case legacyQuickCopyEntryID = "quickCopyEntryID"
        case fileTransferEnabled = "FileTransferEnabled"
        case fileTransferAutoReceive = "FileTransferAutoReceive"
        case fileTransferSyncText = "FileTransferSyncText"
        case fileTransferDiscoveryEnabled = "FileTransferDiscoveryEnabled"
        case fileTransferBroadcastToAll = "FileTransferBroadcastToAll"
        case fileTransferCacheDirectory = "FileTransferCacheDirectory"
        case fileTransferCacheMaxBytes = "FileTransferCacheMaxBytes"
        case fileTransferRetentionHours = "FileTransferRetentionHours"
        case fileTransferMaxConcurrentTransfers = "FileTransferMaxConcurrentTransfers"
        case fileTransferListenPort = "FileTransferListenPort"
        case fileTransferAllowUnpairedOffers = "FileTransferAllowUnpairedOffers"
        case fileTransferUnpairedHintShown = "FileTransferUnpairedHintShown"
        case fileTransferPublishToClipboard = "FileTransferPublishToClipboard"
        case fileTransferAutoCacheMode = "FileTransferAutoCacheMode"
        case fileTransferAutoCacheMaxBytes = "FileTransferAutoCacheMaxBytes"
        case fileTransferSkipHiddenFiles = "FileTransferSkipHiddenFiles"
        case fileTransferSkipSystemFiles = "FileTransferSkipSystemFiles"
        case fileTransferBlockedExtensions = "FileTransferBlockedExtensions"
        case fileTransferExcludedDirectories = "FileTransferExcludedDirectories"
    }

    init(
        machineName: String,
        deviceName: String,
        databasePath: String,
        storageMode: String,
        monitoringEnabled: Bool,
        soundsEnabled: Bool,
        clipMergeEnabled: Bool,
        clipMergeWindowMilliseconds: Int,
        clipMergeSeparatorMode: String,
        clipMergeCustomSeparator: String,
        multipleEntrySeparatorMode: String,
        multipleEntryCustomSeparator: String,
        showHistoryHotkey: HotkeyDescriptor,
        toggleMonitoringHotkey: HotkeyDescriptor,
        saveCurrentClipboardHotkey: HotkeyDescriptor?,
        quickClipHotkey: HotkeyDescriptor?,
        windowFrame: String,
        sortMode: String,
        sortDescending: Bool,
        fileHistorySortMode: String,
        fileHistorySortDescending: Bool,
        lastSelectedTab: Int,
        lastSelectedHistoryTab: String,
        historyTabOrder: [String],
        linksHistoryEnabled: Bool,
        richTextHistoryEnabled: Bool,
        includeImagesInRichTextHistory: Bool,
        alsoAddCopiedImageFilesToRichTextHistory: Bool,
        groupFilter: String,
        historyFilterType: String,
        deviceFilter: String,
        confirmDeletions: Bool,
        confirmSingleModifierHotkeys: Bool,
        runAtStartup: Bool,
        captureClipboardOnStartup: Bool,
        captureUniversalClipboard: Bool,
        rememberDatabasePassword: Bool,
        autoCopyLatestRemoteText: Bool,
        pasteAfterEnter: Bool,
        dynamicHistoryMode: Bool,
        updateCheckFrequency: String,
        installUpdatesSilently: Bool,
        lastUpdateCheckUnixMs: Int64,
        quickCopyHotkeys: [String: HotkeyDescriptor],
        quickPasteModes: [String: String],
        ignoredApplications: [String],
        sensitiveDataMode: String,
        sensitiveDataPresetIds: [String],
        fileTransferEnabled: Bool = false,
        fileTransferAutoReceive: Bool = true,
        fileTransferSyncText: Bool = true,
        fileTransferDiscoveryEnabled: Bool = true,
        fileTransferBroadcastToAll: Bool = false,
        fileTransferCacheDirectory: String = "",
        fileTransferCacheMaxBytes: Int64 = FileTransferCache.defaultMaximumBytes,
        fileTransferRetentionHours: Int = 24,
        fileTransferMaxConcurrentTransfers: Int = 2,
        fileTransferListenPort: Int = 0,
        fileTransferAllowUnpairedOffers: Bool = false,
        fileTransferUnpairedHintShown: Bool = false,
        fileTransferPublishToClipboard: Bool = false,
        fileTransferAutoCacheMode: String = FileTransferModes.small,
        fileTransferAutoCacheMaxBytes: Int64 = FileTransferFilterRules.defaultAutoCacheMaxBytes,
        fileTransferSkipHiddenFiles: Bool = true,
        fileTransferSkipSystemFiles: Bool = true,
        fileTransferBlockedExtensions: [String] = FileTransferFilterRules.defaultBlockedExtensions,
        fileTransferExcludedDirectories: [String] = []
    ) {
        self.machineName = machineName
        self.deviceName = deviceName
        self.databasePath = databasePath
        self.storageMode = ClipmanSettings.normalizeStorageMode(storageMode)
        self.monitoringEnabled = monitoringEnabled
        self.soundsEnabled = soundsEnabled
        self.clipMergeEnabled = clipMergeEnabled
        self.clipMergeWindowMilliseconds = ClipMergeDetector.normalizeWindow(clipMergeWindowMilliseconds)
        self.clipMergeSeparatorMode = ClipmanSettings.normalizeClipMergeSeparatorMode(clipMergeSeparatorMode)
        self.clipMergeCustomSeparator = clipMergeCustomSeparator
        self.multipleEntrySeparatorMode = ClipmanSettings.normalizeMultipleEntrySeparatorMode(multipleEntrySeparatorMode)
        self.multipleEntryCustomSeparator = multipleEntryCustomSeparator
        self.showHistoryHotkey = showHistoryHotkey
        self.toggleMonitoringHotkey = toggleMonitoringHotkey
        self.saveCurrentClipboardHotkey = saveCurrentClipboardHotkey
        self.quickClipHotkey = quickClipHotkey
        self.windowFrame = windowFrame
        self.sortMode = sortMode
        self.sortDescending = sortDescending
        self.fileHistorySortMode = fileHistorySortMode
        self.fileHistorySortDescending = fileHistorySortDescending
        self.lastSelectedTab = lastSelectedTab
        self.lastSelectedHistoryTab = lastSelectedHistoryTab
        self.historyTabOrder = HistoryTabID.normalizeOrder(historyTabOrder)
        self.linksHistoryEnabled = linksHistoryEnabled
        self.richTextHistoryEnabled = richTextHistoryEnabled
        self.includeImagesInRichTextHistory = includeImagesInRichTextHistory
        self.alsoAddCopiedImageFilesToRichTextHistory = EmbeddedImageFileImport.automaticCaptureEnabled(
            richTextHistoryEnabled: richTextHistoryEnabled,
            includeImagesEnabled: includeImagesInRichTextHistory,
            alsoAddCopiedImageFilesEnabled: alsoAddCopiedImageFilesToRichTextHistory
        )
        self.groupFilter = groupFilter
        self.historyFilterType = historyFilterType
        self.deviceFilter = deviceFilter
        self.confirmDeletions = confirmDeletions
        self.confirmSingleModifierHotkeys = confirmSingleModifierHotkeys
        self.runAtStartup = runAtStartup
        self.captureClipboardOnStartup = captureClipboardOnStartup
        self.captureUniversalClipboard = captureUniversalClipboard
        self.rememberDatabasePassword = rememberDatabasePassword
        self.autoCopyLatestRemoteText = autoCopyLatestRemoteText
        self.pasteAfterEnter = pasteAfterEnter
        self.dynamicHistoryMode = dynamicHistoryMode
        self.updateCheckFrequency = updateCheckFrequency
        self.installUpdatesSilently = installUpdatesSilently
        self.lastUpdateCheckUnixMs = lastUpdateCheckUnixMs
        self.quickCopyHotkeys = quickCopyHotkeys
        self.quickPasteModes = quickPasteModes
        self.ignoredApplications = ignoredApplications
        self.sensitiveDataMode = sensitiveDataMode
        self.sensitiveDataPresetIds = sensitiveDataPresetIds
        self.fileTransferEnabled = fileTransferEnabled
        self.fileTransferAutoReceive = fileTransferAutoReceive
        self.fileTransferSyncText = fileTransferSyncText
        self.fileTransferDiscoveryEnabled = fileTransferDiscoveryEnabled
        self.fileTransferBroadcastToAll = fileTransferBroadcastToAll
        self.fileTransferCacheDirectory = ClipmanSettings.normalizeFileTransferCacheDirectory(fileTransferCacheDirectory)
        self.fileTransferCacheMaxBytes = ClipmanSettings.normalizeFileTransferCacheMaxBytes(fileTransferCacheMaxBytes)
        self.fileTransferRetentionHours = ClipmanSettings.normalizeFileTransferRetentionHours(fileTransferRetentionHours)
        self.fileTransferMaxConcurrentTransfers = ClipmanSettings.normalizeFileTransferMaxConcurrentTransfers(fileTransferMaxConcurrentTransfers)
        self.fileTransferListenPort = ClipmanSettings.normalizeFileTransferListenPort(fileTransferListenPort)
        self.fileTransferAllowUnpairedOffers = fileTransferAllowUnpairedOffers
        self.fileTransferUnpairedHintShown = fileTransferUnpairedHintShown
        self.fileTransferPublishToClipboard = fileTransferPublishToClipboard
        self.fileTransferAutoCacheMode = FileTransferModes.normalize(fileTransferAutoCacheMode)
        self.fileTransferAutoCacheMaxBytes = ClipmanSettings.normalizeFileTransferAutoCacheMaxBytes(fileTransferAutoCacheMaxBytes)
        self.fileTransferSkipHiddenFiles = fileTransferSkipHiddenFiles
        self.fileTransferSkipSystemFiles = fileTransferSkipSystemFiles
        self.fileTransferBlockedExtensions = ClipmanSettings.normalizeFileTransferList(fileTransferBlockedExtensions)
        self.fileTransferExcludedDirectories = ClipmanSettings.normalizeFileTransferList(fileTransferExcludedDirectories)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = ClipmanSettings.defaults(applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("Paxclip", isDirectory: true))
        machineName = try container.decodeIfPresent(String.self, forKey: .machineName) ?? fallback.machineName
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName) ?? machineName
        databasePath = try container.decodeIfPresent(String.self, forKey: .databasePath) ?? fallback.databasePath
        storageMode = ClipmanSettings.normalizeStorageMode(try container.decodeIfPresent(String.self, forKey: .storageMode))
        monitoringEnabled = try container.decodeIfPresent(Bool.self, forKey: .monitoringEnabled) ?? fallback.monitoringEnabled
        soundsEnabled = try container.decodeIfPresent(Bool.self, forKey: .soundsEnabled) ?? true
        clipMergeEnabled = try container.decodeIfPresent(Bool.self, forKey: .clipMergeEnabled) ?? false
        clipMergeWindowMilliseconds = ClipMergeDetector.normalizeWindow(try container.decodeIfPresent(Int.self, forKey: .clipMergeWindowMilliseconds) ?? ClipMergeDetector.defaultWindowMilliseconds)
        clipMergeSeparatorMode = ClipmanSettings.normalizeClipMergeSeparatorMode(try container.decodeIfPresent(String.self, forKey: .clipMergeSeparatorMode) ?? "NewLine")
        clipMergeCustomSeparator = try container.decodeIfPresent(String.self, forKey: .clipMergeCustomSeparator) ?? ""
        multipleEntrySeparatorMode = ClipmanSettings.normalizeMultipleEntrySeparatorMode(try container.decodeIfPresent(String.self, forKey: .multipleEntrySeparatorMode) ?? "BlankLine")
        multipleEntryCustomSeparator = try container.decodeIfPresent(String.self, forKey: .multipleEntryCustomSeparator) ?? ""
        showHistoryHotkey = try container.decodeIfPresent(HotkeyDescriptor.self, forKey: .showHistoryHotkey) ?? fallback.showHistoryHotkey
        toggleMonitoringHotkey = try container.decodeIfPresent(HotkeyDescriptor.self, forKey: .toggleMonitoringHotkey) ?? fallback.toggleMonitoringHotkey
        saveCurrentClipboardHotkey = try container.decodeIfPresent(HotkeyDescriptor.self, forKey: .saveCurrentClipboardHotkey)
        quickClipHotkey = try container.decodeIfPresent(HotkeyDescriptor.self, forKey: .quickClipHotkey)
        windowFrame = try container.decodeIfPresent(String.self, forKey: .windowFrame) ?? ""
        sortMode = try container.decodeIfPresent(String.self, forKey: .sortMode) ?? "LastUsed"
        sortDescending = try container.decodeIfPresent(Bool.self, forKey: .sortDescending) ?? true
        fileHistorySortMode = try container.decodeIfPresent(String.self, forKey: .fileHistorySortMode) ?? "Manual"
        fileHistorySortDescending = try container.decodeIfPresent(Bool.self, forKey: .fileHistorySortDescending) ?? false
        lastSelectedTab = try container.decodeIfPresent(Int.self, forKey: .lastSelectedTab) ?? 0
        linksHistoryEnabled = try container.decodeIfPresent(Bool.self, forKey: .linksHistoryEnabled) ?? false
        richTextHistoryEnabled = try container.decodeIfPresent(Bool.self, forKey: .richTextHistoryEnabled) ?? false
        let decodedIncludeImages = try container.decodeIfPresent(Bool.self, forKey: .includeImagesInRichTextHistory) ?? false
        includeImagesInRichTextHistory = richTextHistoryEnabled && decodedIncludeImages
        let decodedAddCopiedImageFiles = try container.decodeIfPresent(Bool.self, forKey: .alsoAddCopiedImageFilesToRichTextHistory) ?? false
        alsoAddCopiedImageFilesToRichTextHistory = EmbeddedImageFileImport.automaticCaptureEnabled(
            richTextHistoryEnabled: richTextHistoryEnabled,
            includeImagesEnabled: includeImagesInRichTextHistory,
            alsoAddCopiedImageFilesEnabled: decodedAddCopiedImageFiles
        )
        lastSelectedHistoryTab = try container.decodeIfPresent(String.self, forKey: .lastSelectedHistoryTab) ?? (lastSelectedTab == 1 ? HistoryTabID.files : HistoryTabID.text)
        historyTabOrder = HistoryTabID.normalizeOrder(try container.decodeIfPresent([String].self, forKey: .historyTabOrder))
        groupFilter = try container.decodeIfPresent(String.self, forKey: .groupFilter) ?? "All"
        historyFilterType = (try container.decodeIfPresent(String.self, forKey: .historyFilterType) ?? "Group").caseInsensitiveCompare("Device") == .orderedSame ? "Device" : "Group"
        deviceFilter = try container.decodeIfPresent(String.self, forKey: .deviceFilter) ?? "All"
        confirmDeletions = try container.decodeIfPresent(Bool.self, forKey: .confirmDeletions) ?? true
        confirmSingleModifierHotkeys = try container.decodeIfPresent(Bool.self, forKey: .confirmSingleModifierHotkeys) ?? true
        runAtStartup = try container.decodeIfPresent(Bool.self, forKey: .runAtStartup) ?? false
        captureClipboardOnStartup = try container.decodeIfPresent(Bool.self, forKey: .captureClipboardOnStartup) ?? false
        captureUniversalClipboard = try container.decodeIfPresent(Bool.self, forKey: .captureUniversalClipboard) ?? true
        rememberDatabasePassword = try container.decodeIfPresent(Bool.self, forKey: .rememberDatabasePassword) ?? false
        autoCopyLatestRemoteText = try container.decodeIfPresent(Bool.self, forKey: .autoCopyLatestRemoteText) ?? false
        pasteAfterEnter = try container.decodeIfPresent(Bool.self, forKey: .pasteAfterEnter) ?? false
        dynamicHistoryMode = try container.decodeIfPresent(Bool.self, forKey: .dynamicHistoryMode) ?? false
        updateCheckFrequency = try container.decodeIfPresent(String.self, forKey: .updateCheckFrequency) ?? "Never"
        installUpdatesSilently = try container.decodeIfPresent(Bool.self, forKey: .installUpdatesSilently) ?? false
        lastUpdateCheckUnixMs = try container.decodeIfPresent(Int64.self, forKey: .lastUpdateCheckUnixMs) ?? 0
        ignoredApplications = try container.decodeIfPresent([String].self, forKey: .ignoredApplications)
            ?? container.decodeIfPresent([String].self, forKey: .ignoredProcesses)
            ?? []
        sensitiveDataMode = SensitiveDataExclusion.normalizeMode(try container.decodeIfPresent(String.self, forKey: .sensitiveDataMode))
        let knownSensitiveIds = Set(SensitiveDataExclusion.builtInPresets.map(\.id))
        sensitiveDataPresetIds = (try container.decodeIfPresent([String].self, forKey: .sensitiveDataPresetIds) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && knownSensitiveIds.contains($0) }
        fileTransferEnabled = try container.decodeIfPresent(Bool.self, forKey: .fileTransferEnabled) ?? false
        fileTransferAutoReceive = try container.decodeIfPresent(Bool.self, forKey: .fileTransferAutoReceive) ?? true
        fileTransferSyncText = try container.decodeIfPresent(Bool.self, forKey: .fileTransferSyncText) ?? true
        fileTransferDiscoveryEnabled = try container.decodeIfPresent(Bool.self, forKey: .fileTransferDiscoveryEnabled) ?? true
        fileTransferBroadcastToAll = try container.decodeIfPresent(Bool.self, forKey: .fileTransferBroadcastToAll) ?? false
        fileTransferCacheDirectory = ClipmanSettings.normalizeFileTransferCacheDirectory(
            try container.decodeIfPresent(String.self, forKey: .fileTransferCacheDirectory) ?? ""
        )
        fileTransferCacheMaxBytes = ClipmanSettings.normalizeFileTransferCacheMaxBytes(
            try container.decodeIfPresent(Int64.self, forKey: .fileTransferCacheMaxBytes) ?? FileTransferCache.defaultMaximumBytes
        )
        fileTransferRetentionHours = ClipmanSettings.normalizeFileTransferRetentionHours(
            try container.decodeIfPresent(Int.self, forKey: .fileTransferRetentionHours) ?? 24
        )
        fileTransferMaxConcurrentTransfers = ClipmanSettings.normalizeFileTransferMaxConcurrentTransfers(
            try container.decodeIfPresent(Int.self, forKey: .fileTransferMaxConcurrentTransfers) ?? 2
        )
        fileTransferListenPort = ClipmanSettings.normalizeFileTransferListenPort(
            try container.decodeIfPresent(Int.self, forKey: .fileTransferListenPort) ?? 0
        )
        // Older settings files predate the v2 direct-send switch; keep both flags off so an
        // upgrade cannot silently open the unpaired delivery surface or re-show the hint.
        fileTransferAllowUnpairedOffers = try container.decodeIfPresent(Bool.self, forKey: .fileTransferAllowUnpairedOffers) ?? false
        fileTransferUnpairedHintShown = try container.decodeIfPresent(Bool.self, forKey: .fileTransferUnpairedHintShown) ?? false
        fileTransferPublishToClipboard = try container.decodeIfPresent(Bool.self, forKey: .fileTransferPublishToClipboard) ?? false
        fileTransferAutoCacheMode = FileTransferModes.normalize(
            try container.decodeIfPresent(String.self, forKey: .fileTransferAutoCacheMode) ?? FileTransferModes.small
        )
        fileTransferAutoCacheMaxBytes = ClipmanSettings.normalizeFileTransferAutoCacheMaxBytes(
            try container.decodeIfPresent(Int64.self, forKey: .fileTransferAutoCacheMaxBytes) ?? FileTransferFilterRules.defaultAutoCacheMaxBytes
        )
        fileTransferSkipHiddenFiles = try container.decodeIfPresent(Bool.self, forKey: .fileTransferSkipHiddenFiles) ?? true
        fileTransferSkipSystemFiles = try container.decodeIfPresent(Bool.self, forKey: .fileTransferSkipSystemFiles) ?? true
        fileTransferBlockedExtensions = ClipmanSettings.normalizeFileTransferList(
            try container.decodeIfPresent([String].self, forKey: .fileTransferBlockedExtensions)
                ?? FileTransferFilterRules.defaultBlockedExtensions
        )
        fileTransferExcludedDirectories = ClipmanSettings.normalizeFileTransferList(
            try container.decodeIfPresent([String].self, forKey: .fileTransferExcludedDirectories) ?? []
        )
        let legacyQuickCopyHotkey = try container.decodeIfPresent(HotkeyDescriptor.self, forKey: .legacyQuickCopyHotkey)
            ?? HotkeyDescriptor(keyCode: UInt32(kVK_F2), modifiers: [.option, .shift])
        let legacyQuickCopyEntryID = try container.decodeIfPresent(String.self, forKey: .legacyQuickCopyEntryID) ?? ""
        quickCopyHotkeys = try container.decodeIfPresent([String: HotkeyDescriptor].self, forKey: .quickCopyHotkeys) ?? [:]
        quickPasteModes = try container.decodeIfPresent([String: String].self, forKey: .quickPasteModes) ?? [:]
        if quickCopyHotkeys.isEmpty, !legacyQuickCopyEntryID.isEmpty, legacyQuickCopyHotkey.isValid {
            quickCopyHotkeys[legacyQuickCopyEntryID] = legacyQuickCopyHotkey
            quickPasteModes[legacyQuickCopyEntryID] = QuickPasteMode.pasteRestore.rawValue
        }
        quickPasteModes = Dictionary(uniqueKeysWithValues: quickPasteModes.map { key, value in
            (key, QuickPasteMode.normalize(value).rawValue)
        })
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(machineName, forKey: .machineName)
        try container.encode(deviceName, forKey: .deviceName)
        try container.encode(databasePath, forKey: .databasePath)
        try container.encode(storageMode, forKey: .storageMode)
        try container.encode(monitoringEnabled, forKey: .monitoringEnabled)
        try container.encode(soundsEnabled, forKey: .soundsEnabled)
        try container.encode(clipMergeEnabled, forKey: .clipMergeEnabled)
        try container.encode(ClipMergeDetector.normalizeWindow(clipMergeWindowMilliseconds), forKey: .clipMergeWindowMilliseconds)
        try container.encode(ClipmanSettings.normalizeClipMergeSeparatorMode(clipMergeSeparatorMode), forKey: .clipMergeSeparatorMode)
        try container.encode(clipMergeCustomSeparator, forKey: .clipMergeCustomSeparator)
        try container.encode(ClipmanSettings.normalizeMultipleEntrySeparatorMode(multipleEntrySeparatorMode), forKey: .multipleEntrySeparatorMode)
        try container.encode(multipleEntryCustomSeparator, forKey: .multipleEntryCustomSeparator)
        try container.encode(showHistoryHotkey, forKey: .showHistoryHotkey)
        try container.encode(toggleMonitoringHotkey, forKey: .toggleMonitoringHotkey)
        try container.encodeIfPresent(saveCurrentClipboardHotkey, forKey: .saveCurrentClipboardHotkey)
        try container.encodeIfPresent(quickClipHotkey, forKey: .quickClipHotkey)
        try container.encode(windowFrame, forKey: .windowFrame)
        try container.encode(sortMode, forKey: .sortMode)
        try container.encode(sortDescending, forKey: .sortDescending)
        try container.encode(fileHistorySortMode, forKey: .fileHistorySortMode)
        try container.encode(fileHistorySortDescending, forKey: .fileHistorySortDescending)
        try container.encode(lastSelectedTab, forKey: .lastSelectedTab)
        try container.encode(lastSelectedHistoryTab, forKey: .lastSelectedHistoryTab)
        try container.encode(HistoryTabID.normalizeOrder(historyTabOrder), forKey: .historyTabOrder)
        try container.encode(linksHistoryEnabled, forKey: .linksHistoryEnabled)
        try container.encode(richTextHistoryEnabled, forKey: .richTextHistoryEnabled)
        try container.encode(richTextHistoryEnabled && includeImagesInRichTextHistory, forKey: .includeImagesInRichTextHistory)
        try container.encode(
            EmbeddedImageFileImport.automaticCaptureEnabled(
                richTextHistoryEnabled: richTextHistoryEnabled,
                includeImagesEnabled: includeImagesInRichTextHistory,
                alsoAddCopiedImageFilesEnabled: alsoAddCopiedImageFilesToRichTextHistory
            ),
            forKey: .alsoAddCopiedImageFilesToRichTextHistory
        )
        try container.encode(groupFilter, forKey: .groupFilter)
        try container.encode(historyFilterType, forKey: .historyFilterType)
        try container.encode(deviceFilter, forKey: .deviceFilter)
        try container.encode(confirmDeletions, forKey: .confirmDeletions)
        try container.encode(confirmSingleModifierHotkeys, forKey: .confirmSingleModifierHotkeys)
        try container.encode(runAtStartup, forKey: .runAtStartup)
        try container.encode(captureClipboardOnStartup, forKey: .captureClipboardOnStartup)
        try container.encode(captureUniversalClipboard, forKey: .captureUniversalClipboard)
        try container.encode(rememberDatabasePassword, forKey: .rememberDatabasePassword)
        try container.encode(autoCopyLatestRemoteText, forKey: .autoCopyLatestRemoteText)
        try container.encode(pasteAfterEnter, forKey: .pasteAfterEnter)
        try container.encode(dynamicHistoryMode, forKey: .dynamicHistoryMode)
        try container.encode(updateCheckFrequency, forKey: .updateCheckFrequency)
        try container.encode(installUpdatesSilently, forKey: .installUpdatesSilently)
        try container.encode(lastUpdateCheckUnixMs, forKey: .lastUpdateCheckUnixMs)
        try container.encode(quickCopyHotkeys, forKey: .quickCopyHotkeys)
        try container.encode(quickPasteModes, forKey: .quickPasteModes)
        try container.encode(ignoredApplications, forKey: .ignoredApplications)
        try container.encode(sensitiveDataMode, forKey: .sensitiveDataMode)
        try container.encode(sensitiveDataPresetIds, forKey: .sensitiveDataPresetIds)
        try container.encode(fileTransferEnabled, forKey: .fileTransferEnabled)
        try container.encode(fileTransferAutoReceive, forKey: .fileTransferAutoReceive)
        try container.encode(fileTransferSyncText, forKey: .fileTransferSyncText)
        try container.encode(fileTransferDiscoveryEnabled, forKey: .fileTransferDiscoveryEnabled)
        try container.encode(fileTransferBroadcastToAll, forKey: .fileTransferBroadcastToAll)
        try container.encode(ClipmanSettings.normalizeFileTransferCacheDirectory(fileTransferCacheDirectory), forKey: .fileTransferCacheDirectory)
        try container.encode(ClipmanSettings.normalizeFileTransferCacheMaxBytes(fileTransferCacheMaxBytes), forKey: .fileTransferCacheMaxBytes)
        try container.encode(ClipmanSettings.normalizeFileTransferRetentionHours(fileTransferRetentionHours), forKey: .fileTransferRetentionHours)
        try container.encode(ClipmanSettings.normalizeFileTransferMaxConcurrentTransfers(fileTransferMaxConcurrentTransfers), forKey: .fileTransferMaxConcurrentTransfers)
        try container.encode(ClipmanSettings.normalizeFileTransferListenPort(fileTransferListenPort), forKey: .fileTransferListenPort)
        try container.encode(fileTransferAllowUnpairedOffers, forKey: .fileTransferAllowUnpairedOffers)
        try container.encode(fileTransferUnpairedHintShown, forKey: .fileTransferUnpairedHintShown)
        try container.encode(fileTransferPublishToClipboard, forKey: .fileTransferPublishToClipboard)
        try container.encode(FileTransferModes.normalize(fileTransferAutoCacheMode), forKey: .fileTransferAutoCacheMode)
        try container.encode(ClipmanSettings.normalizeFileTransferAutoCacheMaxBytes(fileTransferAutoCacheMaxBytes), forKey: .fileTransferAutoCacheMaxBytes)
        try container.encode(fileTransferSkipHiddenFiles, forKey: .fileTransferSkipHiddenFiles)
        try container.encode(fileTransferSkipSystemFiles, forKey: .fileTransferSkipSystemFiles)
        try container.encode(ClipmanSettings.normalizeFileTransferList(fileTransferBlockedExtensions), forKey: .fileTransferBlockedExtensions)
        try container.encode(ClipmanSettings.normalizeFileTransferList(fileTransferExcludedDirectories), forKey: .fileTransferExcludedDirectories)
    }

    static func defaults(applicationSupport: URL) -> ClipmanSettings {
        let machineName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        return ClipmanSettings(
            machineName: machineName,
            deviceName: machineName,
            databasePath: applicationSupport.appendingPathComponent("clipvault-history.clipdb").path,
            storageMode: "File",
            monitoringEnabled: true,
            soundsEnabled: true,
            clipMergeEnabled: false,
            clipMergeWindowMilliseconds: ClipMergeDetector.defaultWindowMilliseconds,
            clipMergeSeparatorMode: "NewLine",
            clipMergeCustomSeparator: "",
            multipleEntrySeparatorMode: "BlankLine",
            multipleEntryCustomSeparator: "",
            showHistoryHotkey: HotkeyDescriptor(keyCode: UInt32(kVK_ANSI_Grave), modifiers: [.option, .shift]),
            toggleMonitoringHotkey: HotkeyDescriptor(keyCode: UInt32(kVK_ISO_Section), modifiers: [.option, .shift]),
            saveCurrentClipboardHotkey: nil,
            quickClipHotkey: nil,
            windowFrame: "",
            sortMode: "LastUsed",
            sortDescending: true,
            fileHistorySortMode: "Manual",
            fileHistorySortDescending: false,
            lastSelectedTab: 0,
            lastSelectedHistoryTab: HistoryTabID.text,
            historyTabOrder: HistoryTabID.defaultOrder,
            linksHistoryEnabled: false,
            richTextHistoryEnabled: false,
            includeImagesInRichTextHistory: false,
            alsoAddCopiedImageFilesToRichTextHistory: false,
            groupFilter: "All",
            historyFilterType: "Group",
            deviceFilter: "All",
            confirmDeletions: true,
            confirmSingleModifierHotkeys: true,
            runAtStartup: false,
            captureClipboardOnStartup: false,
            captureUniversalClipboard: true,
            rememberDatabasePassword: false,
            autoCopyLatestRemoteText: false,
            pasteAfterEnter: false,
            dynamicHistoryMode: false,
            updateCheckFrequency: "Never",
            installUpdatesSilently: false,
            lastUpdateCheckUnixMs: 0,
            quickCopyHotkeys: [:],
            quickPasteModes: [:],
            ignoredApplications: [],
            sensitiveDataMode: SensitiveDataExclusion.modeOff,
            sensitiveDataPresetIds: [],
            fileTransferEnabled: false,
            fileTransferAutoReceive: true,
            fileTransferSyncText: true,
            fileTransferDiscoveryEnabled: true,
            fileTransferBroadcastToAll: false,
            fileTransferCacheDirectory: "",
            fileTransferCacheMaxBytes: FileTransferCache.defaultMaximumBytes,
            fileTransferRetentionHours: 24,
            fileTransferMaxConcurrentTransfers: 2,
            fileTransferListenPort: 0,
            fileTransferAllowUnpairedOffers: false,
            fileTransferUnpairedHintShown: false,
            fileTransferPublishToClipboard: false,
            fileTransferAutoCacheMode: FileTransferModes.small,
            fileTransferAutoCacheMaxBytes: FileTransferFilterRules.defaultAutoCacheMaxBytes,
            fileTransferSkipHiddenFiles: true,
            fileTransferSkipSystemFiles: true,
            fileTransferBlockedExtensions: FileTransferFilterRules.defaultBlockedExtensions,
            fileTransferExcludedDirectories: []
        )
    }

    static func normalizeStorageMode(_ value: String?) -> String {
        _ = value
        return "File"
    }

    static func normalizeClipMergeSeparatorMode(_ value: String?) -> String {
        switch (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "blankline": return "BlankLine"
        case "space": return "Space"
        case "commaspace": return "CommaSpace"
        case "custom": return "Custom"
        default: return "NewLine"
        }
    }

    static func normalizeMultipleEntrySeparatorMode(_ value: String?) -> String {
        MultipleEntrySeparator.normalize(value)
    }

    static func multipleEntrySeparator(mode: String, custom: String) -> String {
        MultipleEntrySeparator.resolve(mode: mode, custom: custom)
    }

    static func normalizeFileTransferAutoCacheMaxBytes(_ value: Int64) -> Int64 {
        let fallback = FileTransferFilterRules.defaultAutoCacheMaxBytes
        let minimum: Int64 = 64 * 1024
        let maximum: Int64 = 4 * 1024 * 1024 * 1024
        if value < minimum { return fallback }
        return min(value, maximum)
    }

    static func normalizeFileTransferList(_ values: [String]) -> [String] {
        var result: [String] = []
        for raw in values {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if !result.contains(where: { $0.caseInsensitiveCompare(line) == .orderedSame }) {
                result.append(line)
            }
        }
        return result
    }

    static func normalizeFileTransferCacheDirectory(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizeFileTransferCacheMaxBytes(_ value: Int64) -> Int64 {
        guard value > 0 else { return FileTransferCache.defaultMaximumBytes }
        return min(max(value, 64 * 1024 * 1024), 1024 * 1024 * 1024 * 1024)
    }

    static func normalizeFileTransferRetentionHours(_ value: Int) -> Int {
        min(max(value, 1), 8760)
    }

    static func normalizeFileTransferMaxConcurrentTransfers(_ value: Int) -> Int {
        min(max(value, 1), 4)
    }

    static func normalizeFileTransferListenPort(_ value: Int) -> Int {
        min(max(value, 0), 65535)
    }
}

enum QuickPasteMode: String, Codable, CaseIterable {
    case pasteRestore = "PasteRestore"
    case pasteKeep = "PasteKeep"
    case copyOnly = "CopyOnly"

    static func normalize(_ value: String?) -> QuickPasteMode {
        guard let value else { return .pasteRestore }
        if value.caseInsensitiveCompare(pasteKeep.rawValue) == .orderedSame { return .pasteKeep }
        if value.caseInsensitiveCompare(copyOnly.rawValue) == .orderedSame { return .copyOnly }
        return .pasteRestore
    }

    var displayText: String {
        switch self {
        case .pasteRestore:
            return "paste and restore clipboard"
        case .pasteKeep:
            return "paste and keep target on clipboard"
        case .copyOnly:
            return "copy to clipboard only"
        }
    }
}
