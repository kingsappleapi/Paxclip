import CryptoKit
import Darwin
import Foundation

/// Writes a direct send straight into the folder the receiver chose. There is no cache step:
/// chunks land in `<final path>.clipvault-part`, a per-file rolling SHA-256 runs while bytes are
/// written, and the part is renamed only after `ENTRY_COMPLETE` proves the digest, size and
/// modification time. Ported from the v2 plan in `docs/file-transfer/06-direct-send-adr.md`.
public final class FileTransferDirectWriter: @unchecked Sendable {
    public static let partSuffix = FileTransferProtocol.pendingPartSuffix

    private let offer: FileTransferOffer
    private let destinationDirectory: String
    private let chunkSize: Int
    private let limits: FileTransferLimits
    /// Injectable free-space probe so tests can simulate a full volume without touching a real one.
    private let diskAvailable: @Sendable () -> Int64?
    private let lock = NSLock()

    private var entries: [FileTransferManifestEntry] = []
    private var hashers: [Int: SHA256] = [:]
    private var receivedChunks: [Int: Set<Int>] = [:]
    private var finishedEntries: Set<Int> = []
    private var resolvedRoot = ""
    private var bytesSinceDiskCheck: Int64 = 0
    private var createdDirectories = Set<String>()
    /// Entries whose part prefix has already been re-hashed, so a later window ACK cannot
    /// count the same resume bytes twice.
    private var resumedIndexes: Set<Int> = []

    public private(set) var state: FileTransferTaskState = .created
    public private(set) var errorReason = ""
    public private(set) var errorMessage = ""
    public private(set) var bytesWritten: Int64 = 0

    public init(
        offer: FileTransferOffer,
        destinationDirectory: String,
        chunkSize: Int = FileTransferProtocol.defaultChunkSize,
        limits: FileTransferLimits = FileTransferLimits(),
        diskAvailable: (@Sendable () -> Int64?)? = nil
    ) {
        self.offer = offer
        self.destinationDirectory = destinationDirectory
        self.chunkSize = chunkSize > 0 ? chunkSize : FileTransferProtocol.defaultChunkSize
        self.limits = limits
        self.diskAvailable = diskAvailable ?? {
            FileTransferDirectWriter.volumeAvailableBytes(directory: destinationDirectory)
        }
    }

    public var rootPath: String { resolvedRoot }

    /// Part files still on disk for this landing spot. A successful run renames every part, so
    /// this is empty; the caller records whatever remains after a failure or cancellation.
    public func abandonedPartPaths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var paths: [String] = []
        for entry in entries where !entry.isDirectory {
            guard let path = try? partPathLocked(for: entry),
                  FileManager.default.fileExists(atPath: path) else { continue }
            paths.append(path)
        }
        return paths
    }

    // MARK: - Destination

    /// Resolves the final landing folder without creating anything: `<chosen dir>/<root_name>`
    /// for a single-root offer, the chosen directory for a flat one. A name that already exists
    /// is never merged or overwritten; ` (2)`, ` (3)`, … is appended instead (ADR-006).
    @discardableResult
    public func resolveDestination() throws -> String {
        lock.lock()
        defer { lock.unlock() }
        let root: String
        if offer.layout == FileTransferProtocol.layoutSingleRoot, !offer.rootName.isEmpty {
            root = try Self.resolveCollision(directory: destinationDirectory, name: offer.rootName)
        } else {
            root = URL(fileURLWithPath: destinationDirectory).standardizedFileURL.path
        }
        resolvedRoot = root
        return root
    }

    /// Caller confirms acceptance. Creates the root directory and applies the first of the three
    /// disk-space checks (estimate known). Nothing is written before this point.
    public func begin(entries: [FileTransferManifestEntry], estimatedBytes: Int64?) throws {
        lock.lock()
        defer { lock.unlock() }
        if !resolvedRoot.isEmpty {
            try FileManager.default.createDirectory(atPath: resolvedRoot, withIntermediateDirectories: true)
        }
        self.entries = entries
        if let estimate = estimatedBytes {
            try checkDiskLocked(required: estimate)
        }
        state = .accepted
    }

    /// Declares the entry table. Called as soon as the first window arrives; directories are
    /// created lazily so a refused transfer leaves no tree behind.
    public func declare(entries: [FileTransferManifestEntry]) {
        lock.lock()
        defer { lock.unlock() }
        if self.entries.isEmpty { self.entries = entries }
    }

    /// Appends one manifest window, assigning continuous global entry indexes as it goes.
    public func appendEntries(_ newEntries: [FileTransferManifestEntry]) {
        lock.lock()
        defer { lock.unlock() }
        let start = entries.count
        for (offset, var entry) in newEntries.enumerated() {
            entry.index = start + offset
            entries.append(entry)
        }
    }

    // MARK: - Resume

    /// Disk-first resume: keeps only whole-chunk bytes, truncates the rest and rebuilds the
    /// rolling digest by reading the surviving prefix once. Returns the chunks already present.
    public func prepareResume() throws -> [Int: Set<Int>] {
        let indexes = entries.indices.filter { !entries[$0].isDirectory }
        return try prepareResume(indexes: indexes)
    }

    /// Resume for a subset of entries, used as each manifest window arrives so the matching
    /// `MANIFEST_WINDOW_ACK` can carry real progress. Each index is processed at most once.
    public func prepareResume(indexes: [Int]) throws -> [Int: Set<Int>] {
        lock.lock()
        defer { lock.unlock() }
        var result: [Int: Set<Int>] = [:]
        let size = chunkSize
        for index in indexes {
            guard !resumedIndexes.contains(index), entries.indices.contains(index),
                  !entries[index].isDirectory else { continue }
            resumedIndexes.insert(index)
            let entry = entries[index]
            let part = try partPathLocked(for: entry)
            try guardNoSymlinkBelowLocked(part)
            guard FileManager.default.fileExists(atPath: part) else { continue }
            let handle = try openNoFollowLocked(part, flags: O_RDONLY, create: false)
            var length: UInt64 = 0
            do {
                length = try handle.seekToEnd()
                try handle.close()
            } catch {
                try? handle.close()
                throw FileTransferProtocolError("direct_write_failed")
            }
            if Int64(length) > entry.size {
                try FileManager.default.removeItem(atPath: part)
                continue
            }
            let complete = Int64(length) >= entry.size ? entryChunkCount(entry) : Int(length / UInt64(size))
            let keep = Int64(complete) * Int64(size)
            if keep < length {
                let write = try openNoFollowLocked(part, flags: O_RDWR, create: false)
                defer { try? write.close() }
                try write.truncate(atOffset: UInt64(keep))
            }
            guard complete > 0 else { continue }
            var hasher = SHA256()
            let readHandle = try openNoFollowLocked(part, flags: O_RDONLY, create: false)
            defer { try? readHandle.close() }
            var remaining = keep
            while remaining > 0 {
                let batch = try readHandle.read(upToCount: Int(min(Int64(FileTransferHashing.bufferBytes), remaining))) ?? Data()
                if batch.isEmpty { break }
                hasher.update(data: batch)
                remaining -= Int64(batch.count)
            }
            hashers[index] = hasher
            receivedChunks[index] = Set(0..<complete)
            result[index] = Set(0..<complete)
            bytesWritten += keep
        }
        return result
    }

    // MARK: - Chunks

    /// Writes one chunk at its protocol offset and feeds the local rolling digest. A chunk for an
    /// entry the sender never declared is a hard protocol error (`chunk_before_declaration`).
    public func writeChunk(entryIndex: Int, chunkIndex: Int, data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard entryIndex >= 0, entryIndex < entries.count else {
            throw failure("chunk_before_declaration", "A chunk arrived for an entry that was never declared.")
        }
        let entry = entries[entryIndex]
        guard !entry.isDirectory else {
            throw failure("chunk_for_directory", "The sender sent data for a folder.")
        }
        let expected = chunkLength(entry, chunkIndex: chunkIndex)
        guard Int64(data.count) == expected else {
            throw failure("chunk_length_mismatch", "A chunk did not match the declared file size.")
        }
        guard !finishedEntries.contains(entryIndex) else { return }

        do {
            let part = try partPathLocked(for: entry)
            try createParentDirectoryLocked(for: part)
            try guardNoSymlinkBelowLocked(part)
            let handle = try openNoFollowLocked(part, flags: O_RDWR | O_CREAT, create: true)
            defer { try? handle.close() }
            let offset = UInt64(chunkIndex) * UInt64(chunkSize)
            let current = try handle.seekToEnd()
            if current < offset { try handle.truncate(atOffset: offset) }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: data)

            if hashers[entryIndex] == nil { hashers[entryIndex] = SHA256() }
            hashers[entryIndex]?.update(data: data)
            receivedChunks[entryIndex, default: []].insert(chunkIndex)
            bytesWritten += Int64(data.count)
            bytesSinceDiskCheck += Int64(data.count)
            if bytesSinceDiskCheck >= FileTransferProtocol.diskRecheckIntervalBytes {
                bytesSinceDiskCheck = 0
                try checkDiskLocked(required: nil)
            }
        } catch let error as FileTransferProtocolError {
            throw failure(error.reason, error.reason)
        } catch {
            throw failure("direct_write_failed", "The received data could not be written: \(error.localizedDescription)")
        }
    }

    /// Verifies the sender's rolling digest against the locally computed one, then renames the
    /// part to its final name. Order matters: compare only after the bytes are on disk and never
    /// rename a half-verified file.
    @discardableResult
    public func completeEntry(entryIndex: Int, sha256: String, size: Int64, modifiedUnix: Int64) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard entryIndex >= 0, entryIndex < entries.count else {
            throw failure("entry_out_of_range", "The sender finished an unknown file.")
        }
        let entry = entries[entryIndex]
        if entry.isDirectory { return try finalPathLocked(for: entry) }
        guard !finishedEntries.contains(entryIndex) else { return try finalPathLocked(for: entry) }

        guard let hasher = hashers[entryIndex] else {
            throw failure("chunks_missing", "A file finished before any of its data arrived.")
        }
        let localDigest = FileTransferProtocol.hex(Array(hasher.finalize()))
        guard localDigest.caseInsensitiveCompare(sha256) == .orderedSame else {
            try? FileManager.default.removeItem(atPath: try partPathLocked(for: entry))
            hashers.removeValue(forKey: entryIndex)
            throw failure("file_digest_mismatch", "A received file failed its integrity check.")
        }
        guard size == entry.size else {
            try? FileManager.default.removeItem(atPath: try partPathLocked(for: entry))
            hashers.removeValue(forKey: entryIndex)
            throw failure("source_changed", "The file changed on the sending device while it was being sent.")
        }
        if entry.modifiedUnix > 0, modifiedUnix > 0, modifiedUnix != entry.modifiedUnix {
            try? FileManager.default.removeItem(atPath: try partPathLocked(for: entry))
            hashers.removeValue(forKey: entryIndex)
            throw failure("source_changed", "The file changed on the sending device while it was being sent.")
        }

        let part = try partPathLocked(for: entry)
        try guardNoSymlinkBelowLocked(part)
        guard FileManager.default.fileExists(atPath: part) else {
            throw failure("part_missing", "A received file disappeared before it could be finalized.")
        }
        let finalPath = try finalPathLocked(for: entry)
        try createParentDirectoryLocked(for: finalPath)
        try guardNoSymlinkBelowLocked(finalPath)
        if FileManager.default.fileExists(atPath: finalPath) {
            try? FileManager.default.removeItem(atPath: part)
            throw failure("destination_exists", "A file with the same name already existed at the destination.")
        }
        do {
            try FileManager.default.moveItem(atPath: part, toPath: finalPath)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteNoPermissionError {
            throw failure("direct_write_failed", "The destination refused the rename.")
        } catch {
            // Same-volume rename is required; an EXDEV cross-volume move is not silently copied.
            throw failure("direct_write_failed", "The destination could not be renamed into place: \(error.localizedDescription)")
        }
        Self.applyModifiedTime(finalPath, unixSeconds: modifiedUnix > 0 ? modifiedUnix : entry.modifiedUnix)
        finishedEntries.insert(entryIndex)
        hashers.removeValue(forKey: entryIndex)
        receivedChunks.removeValue(forKey: entryIndex)
        return finalPath
    }

    /// Final counters/digest check. Called when `MANIFEST_END` arrives, after the last window
    /// has been acknowledged and before the task is marked complete.
    public func verifyManifestEnd(_ end: FileTransferManifestEnd, windowsReceived: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard windowsReceived == end.windows else { return "counters_mismatch" }
        var files = 0
        var directories = 0
        var bytes: Int64 = 0
        for entry in entries {
            if entry.isDirectory {
                directories += 1
            } else {
                files += 1
                bytes += entry.size
            }
        }
        if files != end.totalFiles || directories != end.totalDirectories || bytes != end.totalBytes {
            return "counters_mismatch"
        }
        let indexed = FileTransferStreamManifest.assignIndexes(entries)
        if !end.manifestDigest.isEmpty,
           FileTransferManifestDigest2.digest(indexed) != end.manifestDigest {
            return "manifest_digest_mismatch"
        }
        return nil
    }

    /// Creates empty folders that had no file inside them and returns the published top-level paths.
    public func finish() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        for entry in entries where entry.isDirectory {
            let path = try finalPathLocked(for: entry)
            try createParentDirectoryLocked(for: path)
            try guardNoSymlinkBelowLocked(path)
            if !FileManager.default.fileExists(atPath: path) {
                do {
                    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                } catch {
                    throw failure("direct_write_failed", "A received folder could not be created: \(error.localizedDescription)")
                }
            }
        }
        state = .completed
        return publishedPathsLocked()
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard state != .completed else { return }
        state = .cancelled
    }

    public func fail(_ reason: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }
        state = .failed
        errorReason = reason
        errorMessage = message
    }

    // MARK: - Disk

    public static func volumeAvailableBytes(directory: String) -> Int64? {
        let values = try? URL(fileURLWithPath: directory)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values?.volumeAvailableCapacityForImportantUsage else { return nil }
        return Int64(capacity)
    }

    private func checkDiskLocked(required: Int64?) throws {
        guard let available = diskAvailable() else { return }
        let need = (required ?? 0) + FileTransferProtocol.diskHeadroomBytes
        if available < need {
            throw failure("no_disk_space", "There is not enough free disk space to save this selection.")
        }
    }

    // MARK: - Paths

    private func partPathLocked(for entry: FileTransferManifestEntry) throws -> String {
        try finalPathLocked(for: entry) + Self.partSuffix
    }

    private func finalPathLocked(for entry: FileTransferManifestEntry) throws -> String {
        guard !resolvedRoot.isEmpty else { throw FileTransferProtocolError("destination_not_resolved") }
        if offer.layout == FileTransferProtocol.layoutSingleRoot {
            let prefix = offer.rootName + "/"
            var relative = entry.relativePath
            if relative.hasPrefix(prefix) {
                relative = String(relative.dropFirst(prefix.count))
            }
            if relative.isEmpty { return resolvedRoot }
            return try FileTransferPathPolicy.combine(root: resolvedRoot, relativePath: relative)
        }
        return try FileTransferPathPolicy.combine(root: resolvedRoot, relativePath: entry.relativePath)
    }

    private func publishedPathsLocked() -> [String] {
        if offer.layout == FileTransferProtocol.layoutSingleRoot {
            return FileManager.default.fileExists(atPath: resolvedRoot) ? [resolvedRoot] : []
        }
        var names = Set<String>()
        var paths: [String] = []
        for entry in entries {
            guard let top = entry.relativePath.split(separator: "/").first.map(String.init),
                  !top.isEmpty, names.insert(top.lowercased()).inserted else { continue }
            let candidate = (resolvedRoot as NSString).appendingPathComponent(top)
            if FileManager.default.fileExists(atPath: candidate) { paths.append(candidate) }
        }
        return paths
    }

    private func guardNoSymlinkBelowLocked(_ fullPath: String) throws {
        guard !resolvedRoot.isEmpty else { throw FileTransferProtocolError("destination_not_resolved") }
        let rootURL = URL(fileURLWithPath: resolvedRoot).standardizedFileURL
        let targetURL = URL(fileURLWithPath: fullPath).standardizedFileURL
        let rootPath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        guard targetURL.path == rootURL.path || targetURL.path.hasPrefix(rootPath) else {
            throw FileTransferProtocolError("destination_path_invalid")
        }
        guard targetURL.path != rootURL.path else { return }
        let relative = String(targetURL.path.dropFirst(rootPath.count))
        var current = rootURL.path
        for component in relative.split(separator: "/") {
            current = (current as NSString).appendingPathComponent(String(component))
            var info = stat()
            if lstat(current, &info) != 0 {
                if errno == ENOENT { break }
                throw FileTransferProtocolError("destination_path_invalid")
            }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                throw FileTransferProtocolError("destination_path_invalid")
            }
        }
    }

    private func openNoFollowLocked(_ path: String, flags: Int32, create: Bool) throws -> FileHandle {
        try guardNoSymlinkBelowLocked(path)
        let mode: mode_t = create ? 0o600 : 0
        let fd = open(path, flags | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw FileTransferProtocolError("direct_write_failed")
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw FileTransferProtocolError("destination_path_invalid")
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func createParentDirectoryLocked(for path: String) throws {
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return }
        try guardNoSymlinkBelowLocked(parent)
        guard !createdDirectories.contains(parent) else { return }
        if FileManager.default.fileExists(atPath: parent) {
            createdDirectories.insert(parent)
            return
        }
        do {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            createdDirectories.insert(parent)
        } catch {
            throw FileTransferProtocolError("direct_write_failed")
        }
    }

    private func entryChunkCount(_ entry: FileTransferManifestEntry) -> Int {
        if entry.isDirectory { return 0 }
        if entry.size <= 0 { return 1 }
        return Int((entry.size + Int64(chunkSize) - 1) / Int64(chunkSize))
    }

    private func chunkLength(_ entry: FileTransferManifestEntry, chunkIndex: Int) -> Int64 {
        if entry.isDirectory { return 0 }
        let start = Int64(chunkIndex) * Int64(chunkSize)
        let remaining = entry.size - start
        if remaining <= 0 { return 0 }
        return min(Int64(chunkSize), remaining)
    }

    private static func resolveCollision(directory: String, name: String) throws -> String {
        let base = URL(fileURLWithPath: directory).standardizedFileURL.path
        var candidate = (base as NSString).appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: candidate) { return candidate }
        for suffix in 2...10_000 {
            candidate = (base as NSString).appendingPathComponent("\(name) (\(suffix))")
            if !FileManager.default.fileExists(atPath: candidate) { return candidate }
        }
        throw FileTransferProtocolError("destination_exists")
    }

    private static func applyModifiedTime(_ path: String, unixSeconds: Int64) {
        guard unixSeconds > 0 else { return }
        let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }

    @discardableResult
    private func failure(_ reason: String, _ message: String) -> FileTransferProtocolError {
        state = .failed
        errorReason = reason
        errorMessage = message
        return FileTransferProtocolError(reason)
    }
}
