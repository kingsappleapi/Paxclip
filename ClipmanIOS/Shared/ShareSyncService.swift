import Foundation

enum ShareSyncResult: Equatable, Sendable {
    case added
    case alreadyExists
}

enum ShareSyncError: Error, LocalizedError {
    case databaseTooLargeForExtension
    case imageHistoryDisabled
    case imageBudgetExceeded
    case repeatedConflict

    var errorDescription: String? {
        switch self {
        case .databaseTooLargeForExtension:
            Localization.t("The history is too large to merge safely in the Share sheet. Open Paxclip to finish adding it.")
        case .imageHistoryDisabled:
            Localization.t("Enable Rich Text history and Include images in Paxclip before sharing a photo.")
        case .imageBudgetExceeded:
            Localization.t("The photo was not added because embedded images have reached Paxclip's 8 MiB history limit.")
        case .repeatedConflict:
            Localization.t("Another device kept changing history. Open Paxclip to finish adding the shared item.")
        }
    }
}

/// One synchronized-history bucket the Share extension writes to (`clipvault-history.clipdb`
/// in Shared Folder storage).
protocol ShareSyncBucket {
    var databaseID: String { get }
    var createOnlyWhenMissing: Bool { get }
    func download() async throws -> HistoryStorageDownload
    func upload(data: Data, expectedRevision: String, createOnly: Bool) async throws -> String
}

extension SharedFolderStorageClient: ShareSyncBucket {}

struct ShareSyncService {
    /// The Share extension has a much smaller memory budget than the app, so it
    /// refuses to merge a blob larger than this. With sync rules in effect the
    /// limit applies to the single channel blob the shared item routes to, not to
    /// the whole history.
    static let maximumExtensionDatabaseBytes = 32 * 1024 * 1024
    private static let maximumConflictAttempts = 3

    func synchronize(text: String, html: String) async throws -> ShareSyncResult {
        let settings = try ShareSyncConfigurationStore.loadSettings()
        let richText = settings.richTextEnabled && !html.isEmpty
            ? MobileRichTextClipboard.normalize(RichTextPayload(
                HtmlFragment: html,
                PreferredFormat: "Html"
            ))
            : nil
        return try await synchronize(
            payload: MobileClipboardPayload(text: text, richText: richText, importError: nil),
            settings: settings
        )
    }

    func synchronize(imageData: Data, suggestedFilename: String?) async throws -> ShareSyncResult {
        let settings = try ShareSyncConfigurationStore.loadSettings()
        guard settings.richTextEnabled && settings.includeImagesInRichText else {
            throw ShareSyncError.imageHistoryDisabled
        }
        let payload = try await Task.detached(priority: .userInitiated) {
            try EmbeddedImageCodec.makePayload(
                data: imageData,
                suggestedFilename: suggestedFilename
            )
        }.value
        return try await synchronize(payload: payload, settings: settings)
    }

    private func synchronize(
        payload: MobileClipboardPayload,
        settings: ShareSyncSettings
    ) async throws -> ShareSyncResult {
        try await synchronize(
            payload: payload,
            settings: settings,
            bucket: try Self.storageBucket(settings: settings)
        )
    }

    func synchronize(
        payload: MobileClipboardPayload,
        settings: ShareSyncSettings,
        bucket: any ShareSyncBucket
    ) async throws -> ShareSyncResult {
        let text = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw PendingSharedTextError.emptyText }

        for _ in 0..<Self.maximumConflictAttempts {
            let remoteData: Data?
            let revision: String
            do {
                let download = try await bucket.download()
                remoteData = download.data
                revision = download.revision
            } catch HistoryStorageError.notFound {
                remoteData = nil
                revision = ""
            } catch HistoryStorageError.responseTooLarge {
                throw ShareSyncError.databaseTooLargeForExtension
            }

            let remote: ClipDatabase
            if let remoteData {
                remote = try await DatabaseWorker.load(
                    data: remoteData,
                    password: settings.historyPassword
                )
            } else {
                remote = ClipDatabase()
            }

            let mutation = try ShareSyncDatabaseMutation.applying(
                payload: payload,
                to: remote,
                settings: settings
            )
            let encoded = try await DatabaseWorker.save(
                mutation.database,
                password: settings.historyPassword,
                preferredSalt: remoteData.flatMap(ClipDatabaseFile.encryptedSalt)
                    ?? ShareSyncConfigurationStore.loadHistorySalt()
            )
            do {
                _ = try await bucket.upload(
                    data: encoded,
                    expectedRevision: revision,
                    createOnly: bucket.createOnlyWhenMissing && revision.isEmpty
                )
                return mutation.alreadyExists ? .alreadyExists : .added
            } catch HistoryStorageError.conflict {
                continue
            } catch HistoryStorageError.responseTooLarge {
                throw ShareSyncError.databaseTooLargeForExtension
            }
        }
        throw ShareSyncError.repeatedConflict
    }

    static func storageBucket(settings: ShareSyncSettings) throws -> any ShareSyncBucket {
        guard settings.storageMode == "sharedFolder" else {
            throw ShareSyncConfigurationError.invalidConfiguration
        }
        let client = SharedFolderStorageClient(
            bookmark: settings.sharedFolderBookmark,
            password: settings.historyPassword
        )
        guard client.isConfigured else { throw ShareSyncConfigurationError.invalidConfiguration }
        return client
    }
}

extension ShareSyncBucket {
    var createOnlyWhenMissing: Bool { false }
}

enum ShareSyncDatabaseMutation {
    static func applying(
        payload: MobileClipboardPayload,
        to database: ClipDatabase,
        settings: ShareSyncSettings
    ) throws -> (database: ClipDatabase, alreadyExists: Bool) {
        let text = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw PendingSharedTextError.emptyText }
        if let image = payload.embeddedImage {
            let existingBytes = database.Entries.first(where: { $0.Text == text })
                .flatMap { EmbeddedImageCodec.recognize($0.RichText)?.data.count } ?? 0
            let projectedBytes = EmbeddedImageCodec.totalStoredBytes(in: database)
                - existingBytes
                + image.data.count
            guard projectedBytes <= EmbeddedImageCodec.totalDatabaseBudget else {
                throw ShareSyncError.imageBudgetExceeded
            }
        }
        return (
            SyncConflictResolver.addText(
                database: database,
                text: text,
                machineName: settings.deviceName,
                richText: settings.richTextEnabled ? payload.richText : nil
            ),
            database.Entries.contains { $0.Text == text }
        )
    }
}
