import Foundation

struct MobileSyncResult: Sendable {
    var database: ClipDatabase
    var revision: String
    var uploaded: Bool
}

struct MobileMutationError: Error, LocalizedError, Sendable {
    var localSaved: Bool
    var message: String

    var errorDescription: String? { message }
}

private struct MobileSyncState: Codable {
    var identity: String
    var revision: String
}

protocol MobileHistoryRepositoryProtocol: Sendable {
    func loadLocal(password: String) async throws -> ClipDatabase?
    func saveLocal(_ database: ClipDatabase, password: String) async throws
    func synchronize(
        settings: ClipmanSettings,
        current: ClipDatabase,
        localAlreadySaved: Bool
    ) async throws -> MobileSyncResult
    func persistMutation(
        settings: ClipmanSettings,
        current: ClipDatabase,
        expectedRevision: String
    ) async throws -> MobileSyncResult
}

actor MobileHistoryRepository: MobileHistoryRepositoryProtocol {
    static let shared = MobileHistoryRepository()

    private let fileManager = FileManager.default
    private var localEncryptedSalt: [UInt8]?

    // MARK: - Local history

    func loadLocal(password: String) async throws -> ClipDatabase? {
        let url = try localDatabaseURL(createDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try ClipDatabaseFile.readBounded(from: url)
        localEncryptedSalt = ClipDatabaseFile.encryptedSalt(from: data)
        publishSharedHistorySalt()
        return try await DatabaseWorker.load(data: data, password: password)
    }

    func saveLocal(_ database: ClipDatabase, password: String) async throws {
        let data = try await DatabaseWorker.save(
            database,
            password: password,
            preferredSalt: localEncryptedSalt
        )
        try persistEncodedLocal(data)
    }

    // MARK: - Mutations

    func persistMutation(
        settings: ClipmanSettings,
        current: ClipDatabase,
        expectedRevision: String
    ) async throws -> MobileSyncResult {
        let client = storageClient(settings: settings)
        let previousState = loadSyncState()
        let data: Data
        do {
            data = try await DatabaseWorker.save(
                current,
                password: settings.historyPassword,
                preferredSalt: localEncryptedSalt
            )
            try persistEncodedLocal(data)
        } catch {
            throw MobileMutationError(localSaved: false, message: error.localizedDescription)
        }

        let knownRevision: String = {
            if !expectedRevision.isEmpty { return expectedRevision }
            if previousState?.identity == client.syncCacheIdentity {
                return previousState?.revision ?? ""
            }
            return ""
        }()

        if !knownRevision.isEmpty {
            do {
                let newRevision = try await client.upload(
                    data: data,
                    expectedRevision: knownRevision,
                    createOnly: false
                )
                saveSyncState(identity: client.syncCacheIdentity, revision: newRevision)
                return MobileSyncResult(
                    database: current,
                    revision: newRevision,
                    uploaded: true
                )
            } catch HistoryStorageError.conflict {
                // Another client changed the database. Fall through to a full merge.
            } catch HistoryStorageError.notFound {
                // The shared file was removed. Fall through to the normal create path.
            } catch {
                throw MobileMutationError(localSaved: true, message: error.localizedDescription)
            }
        }

        do {
            return try await synchronize(
                settings: settings,
                current: current,
                localAlreadySaved: true
            )
        } catch {
            throw MobileMutationError(localSaved: true, message: error.localizedDescription)
        }
    }

    private func persistEncodedLocal(_ data: Data) throws {
        let url = try localDatabaseURL(createDirectory: true)
        clearSyncState()
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        localEncryptedSalt = ClipDatabaseFile.encryptedSalt(from: data)
        publishSharedHistorySalt()
    }

    // MARK: - Synchronization

    func synchronize(
        settings: ClipmanSettings,
        current: ClipDatabase,
        localAlreadySaved: Bool = false
    ) async throws -> MobileSyncResult {
        let cached: ClipDatabase?
        if localAlreadySaved {
            cached = current
        } else {
            cached = try await loadLocal(password: settings.historyPassword)
        }
        let local = if localAlreadySaved {
            current
        } else if let cached {
            SyncConflictResolver.merge(target: current, source: cached)
        } else {
            current
        }
        let client = storageClient(settings: settings)
        if localAlreadySaved,
           let state = loadSyncState(),
           state.identity == client.syncCacheIdentity,
           !state.revision.isEmpty {
            do {
                let metadata = try await client.metadata()
                if metadata.revision == state.revision {
                    return MobileSyncResult(database: local, revision: state.revision, uploaded: false)
                }
            } catch HistoryStorageError.notFound {
                // Continue through the normal create path below.
            } catch {
                throw error
            }
        }
        let download: HistoryStorageDownload
        do {
            download = try await client.download()
        } catch HistoryStorageError.notFound {
            let data = try await DatabaseWorker.save(
                local,
                password: settings.historyPassword,
                preferredSalt: localEncryptedSalt
            )
            let revision = try await client.upload(
                data: data,
                expectedRevision: "",
                createOnly: client.createOnlyWhenMissing
            )
            if cached.map({ !SyncConflictResolver.hasSameContent(local, $0) }) ?? true {
                try await saveLocal(local, password: settings.historyPassword)
            }
            saveSyncState(identity: client.syncCacheIdentity, revision: revision)
            return MobileSyncResult(database: local, revision: revision, uploaded: true)
        }

        let remote = try await DatabaseWorker.load(data: download.data, password: settings.historyPassword)
        let merged = SyncConflictResolver.merge(target: local, source: remote)
        let mergedMatchesRemote = SyncConflictResolver.hasSameContent(merged, remote)
        guard !mergedMatchesRemote else {
            if cached.map({ !SyncConflictResolver.hasSameContent(merged, $0) }) ?? true {
                try await saveLocal(merged, password: settings.historyPassword)
            }
            saveSyncState(identity: client.syncCacheIdentity, revision: download.revision)
            return MobileSyncResult(database: merged, revision: download.revision, uploaded: false)
        }
        let data = try await DatabaseWorker.save(
            merged,
            password: settings.historyPassword,
            preferredSalt: localEncryptedSalt
        )
        let revision = try await client.upload(
            data: data,
            expectedRevision: download.revision,
            createOnly: false
        )
        if cached.map({ !SyncConflictResolver.hasSameContent(merged, $0) }) ?? true {
            try await saveLocal(merged, password: settings.historyPassword)
        }
        saveSyncState(identity: client.syncCacheIdentity, revision: revision)
        return MobileSyncResult(database: merged, revision: revision, uploaded: true)
    }

    // MARK: - Local files

    private func publishSharedHistorySalt() {
        guard let salt = localEncryptedSalt, salt.count == 16 else { return }
        ShareSyncConfigurationStore.publishHistorySalt(Data(salt))
    }

    private func clipmanDirectoryURL(createDirectory: Bool) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: createDirectory
        )
        let directory = base.appendingPathComponent("Paxclip", isDirectory: true)
        if createDirectory {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    private func clipmanFileURL(named name: String, createDirectory: Bool) throws -> URL {
        try clipmanDirectoryURL(createDirectory: createDirectory)
            .appendingPathComponent(name, isDirectory: false)
    }

    private func localDatabaseURL(createDirectory: Bool) throws -> URL {
        try clipmanFileURL(named: "clipvault-history.clipdb", createDirectory: createDirectory)
    }

    private func syncStateURL(createDirectory: Bool) throws -> URL {
        try clipmanFileURL(named: "server-sync-state.json", createDirectory: createDirectory)
    }

    private func loadSyncState() -> MobileSyncState? {
        guard let url = try? syncStateURL(createDirectory: false),
              let data = try? Data(contentsOf: url),
              data.count <= 262_144 else { return nil }
        return try? JSONDecoder().decode(MobileSyncState.self, from: data)
    }

    private func saveSyncState(identity: String, revision: String) {
        guard !identity.isEmpty, !revision.isEmpty,
              let data = try? JSONEncoder().encode(MobileSyncState(identity: identity, revision: revision)),
              let url = try? syncStateURL(createDirectory: true) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    private func clearSyncState() {
        guard let url = try? syncStateURL(createDirectory: false) else { return }
        try? fileManager.removeItem(at: url)
    }

    private func storageClient(settings: ClipmanSettings) -> any HistoryStorageClient {
        switch settings.storageMode {
        case .sharedFolder:
            SharedFolderStorageClient(
                bookmark: settings.sharedFolderBookmark,
                password: settings.historyPassword
            )
        case .local:
            SharedFolderStorageClient(
                bookmark: Data(),
                password: settings.historyPassword
            )
        }
    }
}
