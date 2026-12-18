import CryptoKit
import Foundation

/// The receiving side of one pulled clip on iOS: part files under the app's cache, per-chunk
/// digests, and one whole-file check before a file is renamed into place. The same frame state
/// machine (`FileTransferPullClientSession`) drives it as on macOS.
final class FileTransferPullTarget: @unchecked Sendable {
    private let cacheRoot: String
    private let meta: FileTransferClipMeta
    private let limits: FileTransferLimits
    private let lock = NSLock()
    private var finalPaths: [Int: String] = [:]
    private var bytes: Int64 = 0

    let chunkSize: Int
    let taskFolder: String

    init(cacheRoot: URL, meta: FileTransferClipMeta, limits: FileTransferLimits = FileTransferLimits()) {
        self.cacheRoot = cacheRoot.standardizedFileURL.path
        self.meta = meta
        self.limits = limits
        self.chunkSize = meta.chunkSize <= 0 ? FileTransferProtocol.defaultChunkSize : meta.chunkSize
        self.taskFolder = (self.cacheRoot as NSString).appendingPathComponent("clips/\(meta.clipID)")
    }

    var bytesReceived: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return bytes
    }

    func chunkCount(_ entryIndex: Int) -> Int {
        guard entryIndex >= 0, entryIndex < meta.files.count else { return 0 }
        let size = meta.files[entryIndex].size
        if size <= 0 { return 1 }
        return Int((size + Int64(chunkSize) - 1) / Int64(chunkSize))
    }

    func prepare() -> FileTransferRefusal? {
        if let refusal = meta.validate(limits: limits, nowUnixMs: FileTransferProtocol.nowUnixMs()) {
            return refusal
        }
        if let available = availableBytes(), available != Int64.max, meta.totalBytes + 64 * 1024 * 1024 > available {
            return FileTransferRefusal(reason: "no_disk_space", message: "There is not enough space to download this clip.")
        }
        do {
            try FileManager.default.createDirectory(atPath: taskFolder, withIntermediateDirectories: true)
            return nil
        } catch {
            return FileTransferRefusal(reason: "cache_unavailable", message: "Paxclip could not prepare its receive folder: \(error.localizedDescription)")
        }
    }

    func missingChunks(_ entryIndex: Int) -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        let total = chunkCount(entryIndex)
        var present = Set<Int>()
        let fileSize = meta.files[entryIndex].size
        if let part = try? partPathLocked(entryIndex),
           let attributes = try? FileManager.default.attributesOfItem(atPath: part),
           let length = (attributes[.size] as? NSNumber)?.int64Value {
            for chunk in 0..<total {
                let end = min(Int64(chunk + 1) * Int64(chunkSize), fileSize)
                if length >= end { present.insert(chunk) }
            }
        }
        return (0..<total).filter { !present.contains($0) }
    }

    func tryWrite(entryIndex: Int, chunkIndex: Int, data: Data, digest: Data) -> FileTransferRefusal? {
        lock.lock()
        defer { lock.unlock() }
        guard entryIndex >= 0, entryIndex < meta.files.count else {
            return FileTransferRefusal(reason: "entry_out_of_range")
        }
        let file = meta.files[entryIndex]
        let total = chunkCount(entryIndex)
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
            if !FileManager.default.fileExists(atPath: part) {
                FileManager.default.createFile(atPath: part, contents: nil)
            }
            let offset = UInt64(chunkIndex) * UInt64(chunkSize)
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: part))
            defer { try? handle.close() }
            let current = (try? handle.seekToEnd()) ?? 0
            if current < offset {
                try handle.truncate(atOffset: offset)
            }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            bytes += Int64(data.count)
            return nil
        } catch {
            return FileTransferRefusal(reason: "cache_write_failed", message: "Paxclip could not write a downloaded file: \(error.localizedDescription)")
        }
    }

    func tryCommit(entryIndex: Int, senderDigest: String) -> FileTransferRefusal? {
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
            guard hashed.bytesRead == file.size, !senderDigest.isEmpty, hashed.digest == senderDigest else {
                try? FileManager.default.removeItem(atPath: part)
                return FileTransferRefusal(reason: "file_digest_mismatch")
            }
            if file.hasHash && hashed.digest != file.sha256 {
                try? FileManager.default.removeItem(atPath: part)
                return FileTransferRefusal(reason: "file_digest_mismatch")
            }
            let final = try finalPathLocked(entryIndex)
            if FileManager.default.fileExists(atPath: final) {
                try FileManager.default.removeItem(atPath: final)
            }
            try FileManager.default.moveItem(atPath: part, toPath: final)
            Self.applyModifiedTime(final, unixMs: file.modifiedUnixMs)
            finalPaths[entryIndex] = final
            return nil
        } catch {
            return FileTransferRefusal(reason: "commit_failed", message: "Paxclip could not finish a downloaded file: \(error.localizedDescription)")
        }
    }

    func tryFinish() -> Result<[String], FileTransferRefusal> {
        lock.lock()
        defer { lock.unlock() }
        var paths: [String] = []
        for index in meta.files.indices {
            guard let final = try? finalPathLocked(index), FileManager.default.fileExists(atPath: final) else {
                return .failure(FileTransferRefusal(reason: "entry_not_verified"))
            }
            paths.append(final)
        }
        return .success(paths)
    }

    func fail(_ reason: String, _ message: String) {}
    func cancel() {}

    private func partPathLocked(_ entryIndex: Int) throws -> String {
        try finalPathLocked(entryIndex) + ".clipvault-part"
    }

    private func finalPathLocked(_ entryIndex: Int) throws -> String {
        if let existing = finalPaths[entryIndex] { return existing }
        let file = meta.files[entryIndex]
        if let reason = FileTransferPathPolicy.validateRelativePath(file.relativeName) {
            throw FileTransferProtocolError(reason)
        }
        return (taskFolder as NSString).appendingPathComponent("\(entryIndex)-\(file.relativeName)")
    }

    private func availableBytes() -> Int64? {
        let url = URL(fileURLWithPath: cacheRoot)
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return Int64(capacity)
        }
        return nil
    }

    private static func applyModifiedTime(_ path: String, unixMs: Int64) {
        guard unixMs > 0 else { return }
        let date = Date(timeIntervalSince1970: TimeInterval(unixMs) / 1000)
        if date > Date().addingTimeInterval(2 * 24 * 60 * 60) { return }
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }
}
