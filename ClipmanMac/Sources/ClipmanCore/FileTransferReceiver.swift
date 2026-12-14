import Foundation

/// Receives one manifest into the cache. Chunks are written at their protocol offset into a
/// `.clipvault-part` file, each chunk is checked against the sender's SHA-256 before it is
/// accepted, and a file only becomes visible under its real name after the whole-file hash
/// matches. That ordering keeps a half-written file out of the clipboard. Ported from
/// `src/FileTransferReceiver.cs`.
public final class FileTransferReceiver: @unchecked Sendable {
    public static let partSuffix = ".clipvault-part"
    private static let persistEveryChunks = 32

    private let cache: FileTransferCache
    private let limits: FileTransferLimits
    private let manifest: FileTransferManifest
    private let lock = NSLock()
    private var record: FileTransferTaskRecord
    private var taskFolder = ""
    private var chunksSincePersist = 0

    public private(set) var state: FileTransferTaskState = .created
    public private(set) var result = FileTransferTransferResult()
    public private(set) var bytesReceived: Int64 = 0
    public private(set) var errorReason = ""
    public private(set) var errorMessage = ""

    public init(
        cache: FileTransferCache,
        manifest: FileTransferManifest,
        limits: FileTransferLimits = FileTransferLimits(),
        peerDeviceID: String,
        peerName: String
    ) {
        self.cache = cache
        self.limits = limits
        self.manifest = manifest
        var record = FileTransferTaskRecord()
        record.transferID = manifest.transferID
        record.direction = FileTransferTaskRecord.directionReceive
        record.state = FileTransferTaskState.created.wireValue
        record.manifestJSON = (try? manifest.toJSON()) ?? ""
        record.totalBytes = manifest.totalBytes
        record.rootName = manifest.rootName
        record.peerDeviceID = peerDeviceID
        record.peerName = peerName
        self.record = record
    }

    public var taskFolderURL: String { taskFolder }

    /// Reserves the task folder, checks disk space, creates folders and loads any previous partial
    /// state so the sender only resends missing chunks. Returns the chunks already on disk.
    @discardableResult
    public func prepare() throws -> [Int: Set<Int>] {
        lock.lock()
        defer { lock.unlock() }
        if let failure = manifest.validate(limits: limits) {
            throw FileTransferProtocolError(failure.reason)
        }
        guard cache.hasSpaceFor(manifest.totalBytes) else {
            throw protocolError("no_disk_space", "There is not enough free disk space to receive this selection.")
        }

        let existingFolder: String?
        do { existingFolder = try cache.taskFolder(manifest.transferID) } catch { existingFolder = nil }
        if let existingFolder, FileManager.default.fileExists(atPath: existingFolder) {
            guard let saved = FileTransferTaskStore.load(folder: existingFolder),
                  saved.transferID == manifest.transferID else {
                throw protocolError("resume_state_missing", "The partial transfer could not be resumed.")
            }
            taskFolder = existingFolder
            // Bytes on disk decide what still has to be sent; the state file is only a hint.
            var fromDisk: [Int: Set<Int>] = [:]
            for (index, entry) in manifest.entries.enumerated() where !entry.isDirectory {
                let part = try partPath(for: entry)
                guard FileManager.default.fileExists(atPath: part) else { continue }
                let length = Self.fileSize(part)
                if length > entry.size {
                    try? FileManager.default.removeItem(atPath: part)
                    continue
                }
                let total = manifest.chunkCount(for: entry)
                let chunkSize = manifest.chunkSize > 0 ? manifest.chunkSize : FileTransferProtocol.defaultChunkSize
                let complete = length >= entry.size ? total : min(total, Int(length / Int64(chunkSize)))
                if complete > 0 { fromDisk[index] = Set(0..<complete) }
            }
            record.received = fromDisk.mapValues { Array($0) }
            bytesReceived = Self.sumChunkBytes(manifest: manifest, received: fromDisk)
            record.bytesReceived = bytesReceived
            state = .accepted
            record.state = state.wireValue
            record.errorReason = ""
            record.errorMessage = ""
            try saveRecordLocked()
            return fromDisk
        }

        do {
            taskFolder = try cache.createTaskFolder(manifest.transferID)
        } catch {
            throw protocolError("cache_unavailable", "Paxclip could not create its receive folder.")
        }
        let destination = manifest.destination(for: taskFolder)
        do {
            try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
            for entry in manifest.entries where entry.isDirectory {
                if entry.relativePath == manifest.rootName { continue }
                let path = try manifest.resolveDestination(destinationRoot: destination, entry: entry)
                if let guardReason = FileTransferPathPolicy.guardExistingPath(destinationRoot: destination, fullPath: path) {
                    throw protocolError(guardReason, "A received folder would have left the cache folder.")
                }
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            }
        } catch let error as FileTransferProtocolError {
            throw error
        } catch {
            throw protocolError("cache_unavailable", "Paxclip could not create its receive folder: \(error.localizedDescription)")
        }
        state = .accepted
        record.state = state.wireValue
        try? saveRecordLocked()
        return [:]
    }

    /// Accepts one chunk. Bounds and digest were verified by the session; this writes the bytes at
    /// the protocol offset and records progress.
    public func writeChunk(entryIndex: Int, chunkIndex: Int, data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard entryIndex >= 0, entryIndex < manifest.entries.count else {
            throw protocolError("entry_out_of_range", "The sending device asked for a file that is not in its list.")
        }
        let entry = manifest.entries[entryIndex]
        guard !entry.isDirectory else {
            throw protocolError("chunk_for_directory", "The sending device sent data for a folder.")
        }
        let chunkCount = manifest.chunkCount(for: entry)
        guard chunkIndex >= 0, chunkIndex < chunkCount else {
            throw protocolError("chunk_out_of_range", "The sending device sent an unusable chunk number.")
        }
        guard Int64(data.count) == manifest.chunkLength(for: entry, chunkIndex: chunkIndex) else {
            throw protocolError("chunk_length_mismatch", "A file chunk did not match the size in the file list.")
        }
        guard !record.completedEntries.contains(entry.entryID) else { return }

        do {
            let part = try partPath(for: entry)
            try FileManager.default.createDirectory(
                atPath: (part as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
            // The part file may not exist yet (first chunk of an entry); create it so the
            // write handle can be opened at the protocol offset.
            if !FileManager.default.fileExists(atPath: part) {
                guard FileManager.default.createFile(atPath: part, contents: nil) else {
                    throw protocolError("cache_write_failed", "Paxclip could not create a received file.")
                }
            }
            let offset = UInt64(chunkIndex) * UInt64(manifest.chunkSize)
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: part))
            defer { try? handle.close() }
            let current = try handle.seekToEnd()
            if current < offset { try handle.truncate(atOffset: offset) }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: data)
            try handle.synchronize()

            record.markChunk(entryIndex: entryIndex, chunkIndex: chunkIndex)
            bytesReceived += Int64(data.count)
            record.bytesReceived = bytesReceived
            chunksSincePersist += 1
            if chunksSincePersist >= Self.persistEveryChunks {
                chunksSincePersist = 0
                try saveRecordLocked()
            }
        } catch let error as FileTransferProtocolError {
            throw error
        } catch {
            throw protocolError("cache_write_failed", "Paxclip could not write a received file: \(error.localizedDescription)")
        }
    }

    /// Verifies the whole file and only then renames it to its final name.
    @discardableResult
    public func verifyEntry(_ entryIndex: Int) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard entryIndex >= 0, entryIndex < manifest.entries.count else {
            failLocked("entry_out_of_range", "The sending device finished a file that is not in its list.")
            return false
        }
        let entry = manifest.entries[entryIndex]
        if entry.isDirectory { return true }
        if record.completedEntries.contains(entry.entryID) { return true }

        let expectedChunks = manifest.chunkCount(for: entry)
        if record.receivedChunks(entryIndex).count < expectedChunks {
            failLocked("chunks_missing", "A file finished before all of its chunks arrived.")
            return false
        }
        do {
            let part = try partPath(for: entry)
            guard FileManager.default.fileExists(atPath: part) else {
                failLocked("part_missing", "A received file disappeared from the cache.")
                return false
            }
            let hashed = try FileTransferHashing.hashFileHex(URL(fileURLWithPath: part))
            guard hashed.bytesRead == entry.size, hashed.digest.caseInsensitiveCompare(entry.sha256) == .orderedSame else {
                try? FileManager.default.removeItem(atPath: part)
                record.resetEntry(entryIndex)
                failLocked(
                    "file_digest_mismatch",
                    "A received file failed its integrity check and was not placed on the clipboard."
                )
                return false
            }
            let destination = manifest.destination(for: taskFolder)
            let finalPath = try manifest.resolveDestination(destinationRoot: destination, entry: entry)
            if let guardReason = FileTransferPathPolicy.guardExistingPath(destinationRoot: destination, fullPath: finalPath) {
                failLocked(guardReason, "A received path would have left the cache folder.")
                return false
            }
            try FileManager.default.createDirectory(
                atPath: (finalPath as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: finalPath) {
                failLocked("destination_exists", "A received file already existed in the cache.")
                return false
            }
            try FileManager.default.moveItem(atPath: part, toPath: finalPath)
            Self.applyModifiedTime(finalPath, unixSeconds: entry.modifiedTime)
            if !record.completedEntries.contains(entry.entryID) {
                record.completedEntries.append(entry.entryID)
            }
            record.resetEntry(entryIndex)
            try saveRecordLocked()
            return true
        } catch let error as FileTransferProtocolError {
            failLocked(error.reason, error.reason)
            return false
        } catch {
            failLocked("commit_failed", "Paxclip could not finish a received file: \(error.localizedDescription)")
            return false
        }
    }

    /// Final all-files check and publication list; called before COMPLETED.
    @discardableResult
    public func commit() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        for entry in manifest.entries where !entry.isDirectory {
            guard record.completedEntries.contains(entry.entryID) else {
                throw protocolError("entry_not_verified", "Not every received file passed its integrity check.")
            }
        }
        let destination = manifest.destination(for: taskFolder)
        var publishPaths: [String] = []
        if manifest.layout == FileTransferProtocol.layoutSingleRoot {
            if FileManager.default.fileExists(atPath: destination) { publishPaths.append(destination) }
        } else {
            var names = Set<String>()
            for entry in manifest.entries {
                guard let top = entry.relativePath.split(separator: "/").first else { continue }
                let name = String(top)
                guard names.insert(name.lowercased()).inserted else { continue }
                let candidate = (destination as NSString).appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate) { publishPaths.append(candidate) }
            }
        }
        guard !publishPaths.isEmpty else {
            throw protocolError("nothing_to_publish", "The received files could not be found in the cache.")
        }
        record.publishPaths = publishPaths
        state = .completed
        record.state = state.wireValue
        try saveRecordLocked()
        result = FileTransferTransferResult(succeeded: true, state: .completed, publishedPaths: publishPaths)
        return publishPaths
    }

    public func markClipboardReady() {
        lock.lock()
        defer { lock.unlock() }
        state = .clipboardReady
        record.state = state.wireValue
        result = FileTransferTransferResult(
            succeeded: true,
            state: .clipboardReady,
            publishedPaths: record.publishPaths
        )
        try? saveRecordLocked()
    }

    public func noteClipboardFailure(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        record.errorMessage = message
        try? saveRecordLocked()
    }

    public func fail(_ reason: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }
        failLocked(reason, message)
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard state != .completed, state != .clipboardReady else { return }
        state = .cancelled
        record.state = state.wireValue
        try? saveRecordLocked()
    }

    // MARK: - Internals

    private func failLocked(_ reason: String, _ message: String) {
        state = .failed
        errorReason = reason
        errorMessage = message
        record.state = state.wireValue
        record.errorReason = reason
        record.errorMessage = message
        if !taskFolder.isEmpty {
            try? saveRecordLocked()
        }
    }

    private func saveRecordLocked() throws {
        guard !taskFolder.isEmpty else { return }
        try FileTransferTaskStore.save(folder: taskFolder, record: record)
    }

    private func partPath(for entry: FileTransferEntry) throws -> String {
        let destination = manifest.destination(for: taskFolder)
        let finalPath = try manifest.resolveDestination(destinationRoot: destination, entry: entry)
        return finalPath + Self.partSuffix
    }

    private static func sumChunkBytes(manifest: FileTransferManifest, received: [Int: Set<Int>]) -> Int64 {
        var total: Int64 = 0
        for (entryIndex, chunks) in received where entryIndex >= 0 && entryIndex < manifest.entries.count {
            let entry = manifest.entries[entryIndex]
            for chunk in chunks {
                total += manifest.chunkLength(for: entry, chunkIndex: chunk)
            }
        }
        return total
    }

    private static func fileSize(_ path: String) -> Int64 {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private static func applyModifiedTime(_ path: String, unixSeconds: Int64) {
        guard unixSeconds > 0 else { return }
        let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        guard date <= Date().addingTimeInterval(2 * 24 * 60 * 60) else { return }
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }
}

private func protocolError(_ reason: String, _ message: String) -> FileTransferProtocolError {
    FileTransferProtocolError(reason)
}
