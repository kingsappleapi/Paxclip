import CryptoKit
import Foundation

struct HistoryStorageDownload: Sendable {
    var revision: String
    var data: Data
}

struct HistoryStorageMetadata: Sendable {
    var revision: String
}

protocol HistoryStorageClient: Sendable {
    var isConfigured: Bool { get }
    var syncCacheIdentity: String { get }
    var databaseID: String { get }
    var storageName: String { get }
    var createOnlyWhenMissing: Bool { get }
    func metadata() async throws -> HistoryStorageMetadata
    func download() async throws -> HistoryStorageDownload
    func upload(data: Data, expectedRevision: String, createOnly: Bool) async throws -> String
}

enum HistoryStorageError: Error, LocalizedError, Sendable {
    case notConfigured
    case notFound
    case conflict
    case responseTooLarge

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            "Shared folder storage is not configured."
        case .notFound:
            "The shared clipboard history database does not exist yet."
        case .conflict:
            "The shared clipboard history changed concurrently."
        case .responseTooLarge:
            "The Paxclip database transfer exceeds Paxclip's 272 MiB container safety limit."
        }
    }
}

enum SharedFolderStorageError: Error, LocalizedError {
    case unavailable
    case staleBookmark
    case invalidPassword

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "The selected shared folder is unavailable. Paxclip will keep the change locally and retry."
        case .staleBookmark:
            "Permission for the shared folder has expired. Choose the folder again in Settings."
        case .invalidPassword:
            "Shared folder sync requires a nonblank history password."
        }
    }
}

/// Presents a coordinated file (`clipvault-history.clipdb` in a user-selected
/// local or LAN-mounted folder) as a revisioned storage contract.
final class SharedFolderStorageClient: @unchecked Sendable, HistoryStorageClient {
    static let canonicalFileName = "clipvault-history.clipdb"

    let isConfigured: Bool
    let syncCacheIdentity: String
    let databaseID: String
    let storageName = "shared folder"
    let createOnlyWhenMissing = true

    private let bookmark: Data?
    private let directDirectory: URL?
    private let password: String
    private let fileName: String

    init(bookmark: Data, password: String) {
        self.bookmark = bookmark
        self.directDirectory = nil
        self.password = password
        self.fileName = Self.canonicalFileName
        self.databaseID = fileName
        self.isConfigured = !bookmark.isEmpty && !password.isEmpty
        self.syncCacheIdentity = "shared-folder|\(Self.bookmarkIdentity(bookmark))|\(fileName)"
    }

    init(directory: URL, password: String, fileName: String = SharedFolderStorageClient.canonicalFileName) {
        self.bookmark = nil
        self.directDirectory = directory
        self.password = password
        self.fileName = fileName
        self.databaseID = fileName
        self.isConfigured = !password.isEmpty
        self.syncCacheIdentity = "shared-folder|\(directory.standardizedFileURL.path)|\(fileName)"
    }

    static func bookmark(for directory: URL) throws -> Data {
        let accessed = directory.startAccessingSecurityScopedResource()
        defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
        return try directory.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func metadata() async throws -> HistoryStorageMetadata {
        let candidates = try readCandidates()
        guard !candidates.isEmpty else { throw HistoryStorageError.notFound }
        return HistoryStorageMetadata(revision: Self.revision(for: candidates))
    }

    func download() async throws -> HistoryStorageDownload {
        let candidates = try readCandidates()
        guard let first = candidates.first else { throw HistoryStorageError.notFound }
        let revision = Self.revision(for: candidates)
        guard candidates.count > 1 else {
            return HistoryStorageDownload(revision: revision, data: first.data)
        }

        let merged = try await merge(candidates.map(\.data))
        return HistoryStorageDownload(revision: revision, data: merged)
    }

    func upload(data: Data, expectedRevision: String, createOnly: Bool = false) async throws -> String {
        guard isConfigured else {
            throw password.isEmpty ? SharedFolderStorageError.invalidPassword : SharedFolderStorageError.unavailable
        }
        guard data.count <= ClipDatabaseFile.maximumFileBytes else { throw HistoryStorageError.responseTooLarge }
        return try withDirectory { directory in
            let target = directory.appendingPathComponent(fileName, isDirectory: false)
            var coordinationError: NSError?
            var result: Result<String, Error>!
            var didWrite = false
            NSFileCoordinator().coordinate(writingItemAt: target, options: [], error: &coordinationError) { coordinatedURL in
                do {
                    let candidates = try Self.readCandidates(canonical: coordinatedURL)
                    if createOnly && !candidates.isEmpty { throw HistoryStorageError.conflict }
                    if !expectedRevision.isEmpty,
                       Self.revision(for: candidates) != expectedRevision {
                        throw HistoryStorageError.conflict
                    }
                    try data.write(to: coordinatedURL, options: [.atomic, .completeFileProtectionUnlessOpen])
                    didWrite = true
                    result = .success(Self.revision(for: [Candidate(url: coordinatedURL, data: data)]))
                } catch {
                    result = .failure(error)
                }
            }
            if let coordinationError { throw coordinationError }
            if didWrite { Self.resolveConflicts(canonical: target) }
            return try result.get()
        }
    }

    private func readCandidates() throws -> [Candidate] {
        guard isConfigured else {
            throw password.isEmpty ? SharedFolderStorageError.invalidPassword : SharedFolderStorageError.unavailable
        }
        return try withDirectory { directory in
            let target = directory.appendingPathComponent(fileName, isDirectory: false)
            var coordinationError: NSError?
            var result: Result<[Candidate], Error>!
            NSFileCoordinator().coordinate(readingItemAt: target, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
                do {
                    result = .success(try Self.readCandidates(canonical: coordinatedURL))
                } catch {
                    result = .failure(error)
                }
            }
            if let coordinationError { throw coordinationError }
            return try result.get()
        }
    }

    private func merge(_ payloads: [Data]) async throws -> Data {
        let password = password
        return try await Task.detached(priority: .userInitiated) {
            var merged = ClipDatabase()
            for data in payloads {
                merged = SyncConflictResolver.merge(
                    target: merged,
                    source: try ClipDatabaseFile.load(data, password: password)
                )
            }
            return try ClipDatabaseFile.save(
                merged,
                password: password,
                preferredSalt: payloads.compactMap(ClipDatabaseFile.encryptedSalt).first
            )
        }.value
    }

    private func withDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory: URL
        if let directDirectory {
            directory = directDirectory
        } else if let bookmark {
            var stale = false
            directory = try URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            guard !stale else { throw SharedFolderStorageError.staleBookmark }
        } else {
            throw SharedFolderStorageError.unavailable
        }
        let scoped = directDirectory == nil && directory.startAccessingSecurityScopedResource()
        guard directDirectory != nil || scoped else { throw SharedFolderStorageError.unavailable }
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try body(directory)
    }

    private struct Candidate {
        var url: URL
        var data: Data
    }

    private static func readCandidates(canonical: URL) throws -> [Candidate] {
        var urls: [URL] = []
        if FileManager.default.fileExists(atPath: canonical.path) { urls.append(canonical) }
        urls.append(contentsOf: conflictSiblings(for: canonical))
        urls.append(contentsOf: (NSFileVersion.unresolvedConflictVersionsOfItem(at: canonical) ?? []).compactMap(\.url))

        var seen = Set<String>()
        var result: [Candidate] = []
        for url in urls where seen.insert(url.standardizedFileURL.path).inserted {
            do {
                if (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                }
                let data = try ClipDatabaseFile.readBounded(from: url)
                result.append(Candidate(url: url, data: data))
            } catch ClipDatabaseError.databaseFileTooLarge {
                throw HistoryStorageError.responseTooLarge
            } catch {
                // A cloud placeholder can exist before its bytes are available.
                // Treat that as unavailable rather than missing so a local create
                // can never replace an unhydrated history or conflict version.
                throw error
            }
        }
        return result
    }

    private static func revision(for candidates: [Candidate]) -> String {
        let hashes = candidates.map { SHA256.hash(data: $0.data).map { String(format: "%02x", $0) }.joined() }.sorted()
        let digest = SHA256.hash(data: Data(hashes.joined(separator: "|").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func resolveConflicts(canonical: URL) {
        for sibling in conflictSiblings(for: canonical) {
            try? FileManager.default.removeItem(at: sibling)
        }
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: canonical) ?? [] {
            version.isResolved = true
        }
        try? NSFileVersion.removeOtherVersionsOfItem(at: canonical)
    }

    private static func conflictSiblings(for canonical: URL) -> [URL] {
        let directory = canonical.deletingLastPathComponent()
        let base = canonical.deletingPathExtension().lastPathComponent
        let ext = canonical.pathExtension
        guard let children = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return children.filter { url in
            guard url != canonical,
                  url.pathExtension.caseInsensitiveCompare(ext) == .orderedSame else { return false }
            let name = url.deletingPathExtension().lastPathComponent
            guard name.range(of: base, options: [.caseInsensitive, .anchored]) != nil else { return false }
            let suffix = name.dropFirst(base.count).lowercased()
            if suffix.contains("conflicted copy") || suffix.contains("[conflict]") || suffix.contains(" conflict") {
                return true
            }
            if suffix.hasPrefix("_conf(") || suffix.hasPrefix(" _conf(") { return true }
            return looksLikeProviderComputerSuffix(String(name.dropFirst(base.count)))
        }
    }

    private static func looksLikeProviderComputerSuffix(_ suffix: String) -> Bool {
        var value = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 3 && value.count <= 80 else { return false }
        guard value.hasPrefix("-") || value.hasPrefix("(") || value.hasPrefix(" ") else { return false }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: " -()"))
        guard value.count >= 2 && value.count <= 64 else { return false }
        return value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func bookmarkIdentity(_ bookmark: Data) -> String {
        SHA256.hash(data: bookmark).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
