import CryptoKit
import Foundation

/// The receiving side of one pulled clip: part files under the cache, per-chunk digests, and one
/// whole-file check before a file is renamed into place. Its state file is the same one the cache
/// cleaner reads, so a finished pull is cleaned up on the normal schedule. Ported from
/// `src/FileTransferPullTarget.cs`.
public final class FileTransferPullTarget: @unchecked Sendable {
    private let cache: FileTransferCache
    private let meta: FileTransferClipMeta
    private let limits: FileTransferLimits
    private var record: FileTransferTaskRecord
    private let lock = NSLock()
    private var finalPaths: [Int: String] = [:]

    public private(set) var taskFolder: String = ""
    public private(set) var bytesReceived: Int64 = 0
    public let chunkSize: Int
    public private(set) var state: String

    public init(
        cache: FileTransferCache,
        meta: FileTransferClipMeta,
        limits: FileTransferLimits = FileTransferLimits(),
        peerDeviceID: String,
        peerName: String
    ) {
        self.cache = cache
        self.meta = meta
        self.limits = limits
        self.chunkSize = meta.chunkSize <= 0 ? FileTransferProtocol.defaultChunkSize : meta.chunkSize
        var record = FileTransferTaskRecord()
        record.transferID = meta.clipID
        record.direction = FileTransferTaskRecord.directionReceive
        record.state = FileTransferTaskState.created.wireValue
        record.manifestJSON = meta.toJSON()
        record.totalBytes = meta.totalBytes
        record.rootName = meta.files.first?.relativeName ?? ""
        record.peerDeviceID = peerDeviceID
        record.peerName = peerName
        self.record = record
        self.state = record.state
    }

    public func chunkCount(_ entryIndex: Int) -> Int {
        guard entryIndex >= 0, entryIndex < meta.files.count else { return 0 }
        let size = meta.files[entryIndex].size
        if size <= 0 { return 1 }
        return Int((size + Int64(chunkSize) - 1) / Int64(chunkSize))
    }

    public func prepare() -> FileTransferRefusal? {
        lock.lock()
        defer { lock.unlock() }
        if let refusal = meta.validate(limits: limits, nowUnixMs: FileTransferProtocol.nowUnixMs()) {
            return refusal
        }
        guard cache.hasSpaceFor(meta.totalBytes) else {
            return FileTransferRefusal(reason: "no_disk_space", message: "There is not enough disk space to download this clip.")
        }
        do {
            let folder = try cache.taskFolder(meta.clipID)
            if FileManager.default.fileExists(atPath: folder) {
                taskFolder = folder
            } else {
                taskFolder = try cache.createTaskFolder(meta.clipID)
            }
            record.state = FileTransferTaskState.accepted.wireValue
            state = record.state
            try FileTransferTaskStore.save(folder: taskFolder, record: record)
            return nil
        } catch {
            return FileTransferRefusal(reason: "cache_unavailable", message: "Paxclip could not prepare its receive folder: \(error.localizedDescription)")
        }
    }

    /// Chunks that are still missing, taken from the part file on disk.
    public func missingChunks(_ entryIndex: Int) -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        let total = chunkCountLocked(entryIndex)
        var present = Set(record.receivedChunks(entryIndex))
        if let part = try? partPathLocked(entryIndex), FileManager.default.fileExists(atPath: part),
           let attributes = try? FileManager.default.attributesOfItem(atPath: part),
           let length = (attributes[.size] as? NSNumber)?.int64Value {
            let complete = min(total, Int(length / Int64(chunkSize)))
            for chunk in 0..<complete { present.insert(chunk) }
        }
        return (0..<total).filter { !present.contains($0) }
    }

    public func tryWrite(
        entryIndex: Int,
        chunkIndex: Int,
        data: Data,
        digest: Data
    ) -> FileTransferRefusal? {
        lock.lock()
        defer { lock.unlock() }
        guard entryIndex >= 0, entryIndex < meta.files.count else {
            return FileTransferRefusal(reason: "entry_out_of_range")
        }
        let file = meta.files[entryIndex]
        let total = chunkCountLocked(entryIndex)
        guard chunkIndex >= 0, chunkIndex < total else {
            return FileTransferRefusal(reason: "chunk_out_of_range")
        }
        let expected: Int
        if file.size <= 0 {
            expected = 0
        } else {
            expected = Int(min(Int64(chunkSize), file.size - Int64(chunkIndex) * Int64(chunkSize)))
        }
        guard data.count == expected else {
            return FileTransferRefusal(reason: "chunk_length_mismatch")
        }
        let actual = FileTransferHashing.sha256(data)
        guard digest.count == 32, FileTransferHashing.constantTimeEquals(actual, digest) else {
            return FileTransferRefusal(reason: "chunk_digest_mismatch")
        }
        do {
            let part = try partPathLocked(entryIndex)
            let folder = (part as NSString).deletingLastPathComponent
            if !folder.isEmpty {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            }
            if !FileManager.default.fileExists(atPath: part) {
                FileManager.default.createFile(atPath: part, contents: nil)
            }
            let offset = UInt64(chunkIndex) * UInt64(chunkSize)
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: part))
            defer { try? handle.close() }
            let currentLength = (try? handle.seekToEnd()) ?? 0
            if currentLength < offset {
                try handle.truncate(atOffset: offset)
            }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            if !record.receivedChunks(entryIndex).contains(chunkIndex) {
                record.markChunk(entryIndex: entryIndex, chunkIndex: chunkIndex)
                bytesReceived += Int64(data.count)
                record.bytesReceived = bytesReceived
            }
            record.state = FileTransferTaskState.transferring.wireValue
            state = record.state
            try FileTransferTaskStore.save(folder: taskFolder, record: record)
            return nil
        } catch {
            return FileTransferRefusal(reason: "cache_write_failed", message: "Paxclip could not write a downloaded file: \(error.localizedDescription)")
        }
    }

    /// Compares the whole file with the digest the sender reported, then renames it. The rename is
    /// the only step that makes the bytes visible under their real name.
    public func tryCommit(entryIndex: Int, senderDigest: String) -> FileTransferRefusal? {
        lock.lock()
        defer { lock.unlock() }
        guard entryIndex >= 0, entryIndex < meta.files.count else {
            return FileTransferRefusal(reason: "entry_out_of_range")
        }
        let file = meta.files[entryIndex]
        do {
            let part = try partPathLocked(entryIndex)
            guard FileManager.default.fileExists(atPath: part) else {
                return FileTransferRefusal(reason: "part_missing")
            }
            let hashed = try FileTransferHashing.hashFileHex(URL(fileURLWithPath: part))
            let digest = hashed.digest
            guard hashed.bytesRead == file.size else {
                try? FileManager.default.removeItem(atPath: part)
                return FileTransferRefusal(reason: "file_digest_mismatch")
            }
            guard !senderDigest.isEmpty, digest == senderDigest else {
                try? FileManager.default.removeItem(atPath: part)
                return FileTransferRefusal(reason: "file_digest_mismatch")
            }
            if file.hasHash && digest != file.sha256 {
                try? FileManager.default.removeItem(atPath: part)
                return FileTransferRefusal(reason: "file_digest_mismatch")
            }
            let final = try finalPathLocked(entryIndex)
            if FileManager.default.fileExists(atPath: final) {
                try? FileManager.default.removeItem(atPath: final)
            }
            let adopted = cache.blobs.tryAdopt(
                sha256Hex: digest,
                size: file.size,
                verifiedPath: part,
                clipID: meta.clipID
            )
            if !adopted.adopted && !FileManager.default.fileExists(atPath: part) {
                return FileTransferRefusal(reason: adopted.reason)
            }
            if FileManager.default.fileExists(atPath: part) {
                try FileManager.default.moveItem(atPath: part, toPath: final)
            }
            Self.applyModifiedTime(final, unixMs: file.modifiedUnixMs)
            finalPaths[entryIndex] = final
            let key = String(file.entryIndex)
            if !record.completedEntries.contains(key) {
                record.completedEntries.append(key)
            }
            record.resetEntry(entryIndex)
            try FileTransferTaskStore.save(folder: taskFolder, record: record)
            return nil
        } catch {
            return FileTransferRefusal(reason: "commit_failed", message: "Paxclip could not finish a downloaded file: \(error.localizedDescription)")
        }
    }

    /// Verifies every file landed and records the published paths. Returns the paths, or a refusal.
    public func tryFinish() -> Result<[String], FileTransferRefusal> {
        lock.lock()
        defer { lock.unlock() }
        var paths: [String] = []
        for index in meta.files.indices {
            guard let final = try? finalPathLocked(index), FileManager.default.fileExists(atPath: final) else {
                return .failure(FileTransferRefusal(reason: "entry_not_verified"))
            }
            paths.append(final)
        }
        record.publishPaths = paths
        record.state = FileTransferTaskState.completed.wireValue
        state = record.state
        try? FileTransferTaskStore.save(folder: taskFolder, record: record)
        return .success(paths)
    }

    public func fail(_ reason: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }
        record.state = FileTransferTaskState.failed.wireValue
        record.errorReason = reason
        record.errorMessage = message
        state = record.state
        saveQuietlyLocked()
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        record.state = FileTransferTaskState.cancelled.wireValue
        state = record.state
        saveQuietlyLocked()
    }

    /// Marks the cached clip as the one the clipboard currently points at.
    public func markClipboardReady(paths: [String]) {
        lock.lock()
        defer { lock.unlock() }
        record.state = FileTransferTaskState.clipboardReady.wireValue
        record.publishPaths = paths
        state = record.state
        saveQuietlyLocked()
    }

    public func abandonedPartPaths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var paths: [String] = []
        for index in meta.files.indices {
            if let part = try? partPathLocked(index), FileManager.default.fileExists(atPath: part) {
                paths.append(part)
            }
        }
        return paths
    }

    private func saveQuietlyLocked() {
        guard !taskFolder.isEmpty else { return }
        try? FileTransferTaskStore.save(folder: taskFolder, record: record)
    }

    private func chunkCountLocked(_ entryIndex: Int) -> Int {
        guard entryIndex >= 0, entryIndex < meta.files.count else { return 0 }
        let size = meta.files[entryIndex].size
        if size <= 0 { return 1 }
        return Int((size + Int64(chunkSize) - 1) / Int64(chunkSize))
    }

    private func partPathLocked(_ entryIndex: Int) throws -> String {
        try finalPathLocked(entryIndex) + FileTransferProtocol.pendingPartSuffix
    }

    private func finalPathLocked(_ entryIndex: Int) throws -> String {
        if let existing = finalPaths[entryIndex] { return existing }
        let file = meta.files[entryIndex]
        if let reason = FileTransferPathPolicy.validateRelativePath(file.relativeName) {
            throw FileTransferProtocolError(reason)
        }
        let full = try FileTransferPathPolicy.combine(root: taskFolder, relativePath: file.relativeName)
        if let guardReason = FileTransferPathPolicy.guardExistingPath(destinationRoot: taskFolder, fullPath: full) {
            throw FileTransferProtocolError(guardReason)
        }
        return full
    }

    private static func applyModifiedTime(_ path: String, unixMs: Int64) {
        guard unixMs > 0 else { return }
        let date = Date(timeIntervalSince1970: TimeInterval(unixMs) / 1000)
        if date > Date().addingTimeInterval(2 * 24 * 60 * 60) { return }
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }
}
