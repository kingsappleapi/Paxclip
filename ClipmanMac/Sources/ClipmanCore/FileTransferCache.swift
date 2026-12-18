import Foundation

public enum FileTransferCacheError: Error, LocalizedError {
    case taskExists
    case taskIDRequired
    case rootRequired

    public var errorDescription: String? {
        switch self {
        case .taskExists: return "A transfer with this id already exists in the cache."
        case .taskIDRequired: return "A transfer id is required."
        case .rootRequired: return "A transfer cache folder is required."
        }
    }
}

/// Owns the on-disk receive area. Files only ever appear here, never in a user folder, and the
/// clipboard is pointed at this area after verification. Retention, quota and clipboard-reference
/// protection all live here so one place decides when bytes may be deleted. Ported from
/// `src/FileTransferCache.cs`.
public final class FileTransferCache: @unchecked Sendable {
    public static let incomingFolderName = "incoming"
    public static let defaultMaximumBytes: Int64 = 5 * 1024 * 1024 * 1024
    public static let defaultRetention: TimeInterval = 24 * 60 * 60
    private static let reserveBytes: Int64 = 64 * 1024 * 1024

    public let rootDirectory: String
    public var maximumBytes: Int64
    public var retention: TimeInterval
    /// Content-addressed storage inside this cache root; identical received bytes share one blob.
    public lazy var blobs: FileTransferBlobIndex = FileTransferBlobIndex(cacheRoot: rootDirectory)

    private let lock = NSLock()
    private var references: [String: Date] = [:]

    public init(rootDirectory: String, maximumBytes: Int64, retention: TimeInterval) {
        self.rootDirectory = URL(fileURLWithPath: rootDirectory).standardizedFileURL.path
        self.maximumBytes = maximumBytes > 0 ? maximumBytes : Self.defaultMaximumBytes
        self.retention = retention > 0 ? retention : Self.defaultRetention
    }

    public var incomingRoot: String {
        (rootDirectory as NSString).appendingPathComponent(Self.incomingFolderName)
    }

    public func taskFolder(_ transferID: String) throws -> String {
        let safe = try Self.safeTransferID(transferID)
        return (incomingRoot as NSString).appendingPathComponent(safe)
    }

    public func statePath(_ transferID: String) throws -> String {
        (try taskFolder(transferID) as NSString).appendingPathComponent(FileTransferTaskStore.stateFileName)
    }

    /// A transfer id reduced to characters that cannot escape or collide on disk.
    public static func safeTransferID(_ transferID: String) throws -> String {
        let trimmed = transferID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FileTransferCacheError.taskIDRequired }
        var builder = ""
        for character in trimmed {
            let allowed = character.isASCIILetter || character.isASCIIDigit || character == "-" || character == "_"
            builder.append(allowed ? character : "_")
        }
        if builder.count > 64 { builder = String(builder.prefix(64)) }
        let meaningful = builder.filter { $0 != "_" && $0 != "-" }
        guard !meaningful.isEmpty else { throw FileTransferCacheError.taskIDRequired }
        return builder
    }

    /// Creates the task folder and refuses to reuse an existing one.
    @discardableResult
    public func createTaskFolder(_ transferID: String) throws -> String {
        let folder = try taskFolder(transferID)
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(atPath: incomingRoot, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: folder) {
            throw FileTransferCacheError.taskExists
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        return folder
    }

    public func taskExists(_ transferID: String) -> Bool {
        guard let folder = try? taskFolder(transferID) else { return false }
        return FileManager.default.fileExists(atPath: folder)
    }

    public func availableFreeBytes(for path: String) -> Int64 {
        let url = URL(fileURLWithPath: path)
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return Int64(capacity)
        }
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let capacity = values.volumeAvailableCapacity {
            return Int64(capacity)
        }
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value ?? Int64.max
    }

    /// Refuses a transfer that cannot fit. A small reserve keeps room for the state file and for
    /// the file manager operations that follow a paste.
    public func hasSpaceFor(_ bytesNeeded: Int64) -> Bool {
        let free = availableFreeBytes(for: incomingRoot)
        guard free != Int64.max else { return true }
        return bytesNeeded + Self.reserveBytes <= free
    }

    // MARK: - Clipboard reference protection

    public func protect(_ path: String, until date: Date) {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        lock.lock()
        references[standardized] = date
        lock.unlock()
    }

    public func protectAll<S: Sequence>(_ paths: S, until date: Date) where S.Element == String {
        for path in paths {
            protect(path, until: date)
        }
    }

    public func isProtected(_ path: String) -> Bool {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let expired = references.filter { $0.value <= now }.map(\.key)
        for key in expired { references.removeValue(forKey: key) }
        // A reference protects the folder itself and everything below it, so a single
        // clipboard entry can keep a whole received tree alive.
        for candidate in references.keys {
            if candidate.caseInsensitiveCompare(full) == .orderedSame {
                return true
            }
            if full.hasPrefix(candidate + "/") || candidate.hasPrefix(full + "/") {
                return true
            }
        }
        return false
    }

    // MARK: - Cleanup and quota

    /// Deletes finished task folders older than the retention window that are not referenced by
    /// the clipboard or a running task.
    @discardableResult
    public func cleanupExpired(activeTransferIDs: Set<String>) -> Int {
        var removed = 0
        let cutoff = Date().addingTimeInterval(-retention)
        let folders = FileTransferTaskStore.listFolders(incomingRoot: incomingRoot)
        for folder in folders {
            let name = (folder as NSString).lastPathComponent
            let safeActive = (try? FileTransferCache.safeTransferID(name)) ?? name
            if activeTransferIDs.contains(name) || activeTransferIDs.contains(safeActive) { continue }
            let state = FileTransferTaskStore.load(folder: folder)
            let last = state?.updatedUnixMs.dateValue ?? folderModificationDate(folder) ?? Date()
            let finished = Self.isFinishedForCleanup(state)
            guard finished, last < cutoff else { continue }
            if isProtected(folder) || isProtectedByTopLevel(folder) { continue }
            do {
                try FileManager.default.removeItem(atPath: folder)
                removed += 1
            } catch {
                logCleanupFailure(error)
            }
        }
        return removed
    }

    /// Enforces the cache cap by deleting the least recently finished, unprotected task folders
    /// first.
    @discardableResult
    public func enforceQuota(activeTransferIDs: Set<String>) -> Int {
        let folders = FileTransferTaskStore.listFolders(incomingRoot: incomingRoot)
        guard !folders.isEmpty else { return 0 }
        var total = totalBytes()
        guard total > maximumBytes else { return 0 }

        struct Candidate {
            let folder: String
            let updated: Date
        }
        var candidates: [Candidate] = []
        for folder in folders {
            let name = (folder as NSString).lastPathComponent
            let safeActive = (try? FileTransferCache.safeTransferID(name)) ?? name
            if activeTransferIDs.contains(name) || activeTransferIDs.contains(safeActive) { continue }
            if isProtected(folder) { continue }
            guard let state = FileTransferTaskStore.load(folder: folder) else {
                candidates.append(Candidate(folder: folder, updated: folderModificationDate(folder) ?? Date()))
                continue
            }
            guard Self.isFinishedForCleanup(state) else { continue }
            candidates.append(Candidate(folder: folder, updated: state.updatedUnixMs.dateValue))
        }
        candidates.sort { $0.updated < $1.updated }

        var removed = 0
        for candidate in candidates where total > maximumBytes {
            let bytes = Self.measureBytes(candidate.folder)
            do {
                try FileManager.default.removeItem(atPath: candidate.folder)
                total -= bytes
                removed += 1
            } catch {
                logCleanupFailure(error)
            }
        }
        return removed
    }

    /// Removes every finished, unprotected transfer. Used by an explicit clear-cache command.
    @discardableResult
    public func clearFinished(activeTransferIDs: Set<String>) -> Int {
        var removed = 0
        for folder in FileTransferTaskStore.listFolders(incomingRoot: incomingRoot) {
            let name = (folder as NSString).lastPathComponent
            let safeActive = (try? FileTransferCache.safeTransferID(name)) ?? name
            if activeTransferIDs.contains(name) || activeTransferIDs.contains(safeActive) { continue }
            if let state = FileTransferTaskStore.load(folder: folder), !Self.isFinishedForCleanup(state) { continue }
            if isProtected(folder) || isProtectedByTopLevel(folder) { continue }
            do {
                try FileManager.default.removeItem(atPath: folder)
                removed += 1
            } catch {
                logCleanupFailure(error)
            }
        }
        return removed
    }

    @discardableResult
    public func clear() -> Int {
        var removed = 0
        for folder in FileTransferTaskStore.listFolders(incomingRoot: incomingRoot) {
            if isProtected(folder) || isProtectedByTopLevel(folder) { continue }
            do {
                try FileManager.default.removeItem(atPath: folder)
                removed += 1
            } catch {
                logCleanupFailure(error)
            }
        }
        return removed
    }

    /// The paths to place on the clipboard for a finished task.
    public func topLevelPaths(of taskFolder: String) -> [String] {
        guard FileManager.default.fileExists(atPath: taskFolder) else { return [] }
        if let state = FileTransferTaskStore.load(folder: taskFolder), !state.publishPaths.isEmpty {
            return state.publishPaths.filter { FileManager.default.fileExists(atPath: $0) }
        }
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: taskFolder) else { return [] }
        return entries
            .filter { $0.caseInsensitiveCompare(FileTransferTaskStore.stateFileName) != .orderedSame }
            .map { (taskFolder as NSString).appendingPathComponent($0) }
    }

    // MARK: - Measurement

    public static func measureBytes(_ folder: String) -> Int64 {
        guard FileManager.default.fileExists(atPath: folder) else { return 0 }
        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: folder),
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    public func totalBytes() -> Int64 {
        Self.measureBytes(rootDirectory)
    }

    // MARK: - Internals

    /// A finished v3 pull lands at `COMPLETED` (cached, not yet on the clipboard), which is a
    /// terminal state for cache retention even though the clipboard delivery keeps it non-terminal.
    private static func isFinishedForCleanup(_ state: FileTransferTaskRecord?) -> Bool {
        guard let state else { return true }
        if state.isFinished { return true }
        return FileTransferTaskState.parse(state.state) == .completed
    }

    private func isProtectedByTopLevel(_ folder: String) -> Bool {
        topLevelPaths(of: folder).contains { isProtected($0) }
    }

    private func folderModificationDate(_ folder: String) -> Date? {
        let values = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    private func logCleanupFailure(_ error: Error) {
        // Cache housekeeping must never take the transfer down; the next maintenance pass retries.
        RuntimeLogFallback.shared.log("Paxclip could not remove a file-transfer cache folder: \(error.localizedDescription)")
    }
}

private extension Int64 {
    var dateValue: Date {
        Date(timeIntervalSince1970: TimeInterval(self) / 1000)
    }
}

private extension Character {
    var isASCIILetter: Bool {
        ("a"..."z").contains(self) || ("A"..."Z").contains(self)
    }
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

/// Minimal sink used by the core cache so it does not depend on the app target's logger.
final class RuntimeLogFallback: @unchecked Sendable {
    static let shared = RuntimeLogFallback()
    private let lock = NSLock()
    func log(_ message: String) {
        lock.lock()
        print(message)
        lock.unlock()
    }
}
