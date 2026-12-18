import Darwin
import Foundation

/// Content-addressed storage for received files (ADR §3.6). One verified copy of a digest lives in
/// `blobs/<sha256>`; every clip entry that contains the same bytes is a hard link to it. A link is a
/// real file, so Finder can paste it and deleting one clip never removes another clip's copy; the
/// blob itself is only deleted once no clip refers to it.
public final class FileTransferBlobIndex: @unchecked Sendable {
    private static let indexFileName = "blob-index.json"
    private static let blobFolderName = "blobs"
    private static let currentVersion = 1

    private struct BlobRecord {
        var sha = ""
        var size: Int64 = 0
        var refs: [String] = []
    }

    private let root: String
    private let blobFolder: String
    private let indexPath: String
    private let lock = NSLock()
    private var blobs: [String: BlobRecord] = [:]

    public init(cacheRoot: String) {
        self.root = URL(fileURLWithPath: cacheRoot).standardizedFileURL.path
        self.blobFolder = (self.root as NSString).appendingPathComponent(Self.blobFolderName)
        self.indexPath = (self.root as NSString).appendingPathComponent(Self.indexFileName)
        load()
    }

    public var blobDirectory: String { blobFolder }

    public func load() {
        lock.lock()
        defer { lock.unlock() }
        blobs = [:]
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: indexPath)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["blobs"] as? [[String: Any]] else { return }
        for item in items {
            let sha = FileTransferMetaJSON.string(item, "sha256", "").lowercased()
            guard FileTransferProtocol.isSha256Hex(sha) else { continue }
            var record = BlobRecord()
            record.sha = sha
            record.size = FileTransferMetaJSON.int64(item, "size", 0)
            record.refs = (item["refs"] as? [String] ?? []).filter { !$0.isEmpty }
            blobs[sha] = record
        }
    }

    public func save() throws {
        lock.lock()
        defer { lock.unlock() }
        try saveLocked()
    }

    private func saveLocked() throws {
        let list = blobs.values.sorted { $0.sha < $1.sha }.map { record -> [String: Any] in
            ["sha256": record.sha, "size": record.size, "refs": record.refs]
        }
        let document: [String: Any] = ["version": Self.currentVersion, "blobs": list]
        let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let temporary = URL(fileURLWithPath: indexPath + ".tmp")
        try data.write(to: temporary, options: [.atomic])
        if FileManager.default.fileExists(atPath: indexPath) {
            try? FileManager.default.removeItem(atPath: indexPath)
        }
        try FileManager.default.moveItem(atPath: temporary.path, toPath: indexPath)
    }

    public func blobPath(for sha256Hex: String) -> String {
        (blobFolder as NSString).appendingPathComponent(sha256Hex.lowercased())
    }

    /// Places a verified file in the cache. The first copy for a digest becomes the blob; every
    /// later copy with the same digest is a hard link to it, so only one physical copy exists.
    public func tryAdopt(
        sha256Hex: String,
        size: Int64,
        verifiedPath: String,
        clipID: String
    ) -> (adopted: Bool, reason: String) {
        let sha = sha256Hex.lowercased()
        guard FileTransferProtocol.isSha256Hex(sha) else { return (false, "blob_digest_invalid") }
        let owner = clipID.isEmpty ? "unattributed" : clipID
        lock.lock()
        defer { lock.unlock() }
        do {
            try FileManager.default.createDirectory(atPath: blobFolder, withIntermediateDirectories: true)
            let blobPath = self.blobPath(for: sha)
            var record = blobs[sha]
            var known = record != nil && FileManager.default.fileExists(atPath: blobPath)
            if known, let attributes = try? FileManager.default.attributesOfItem(atPath: blobPath),
               (attributes[.size] as? NSNumber)?.int64Value != size {
                // The index disagrees with the file on disk: trust the verified copy and start over.
                blobs.removeValue(forKey: sha)
                record = nil
                try? FileManager.default.removeItem(atPath: blobPath)
                known = false
            }
            if !known {
                let verifiedStd = URL(fileURLWithPath: verifiedPath).standardizedFileURL.path
                if verifiedStd == blobPath {
                    record = BlobRecord(sha: sha, size: size, refs: [])
                } else {
                    try? FileManager.default.removeItem(atPath: blobPath)
                    try FileManager.default.moveItem(atPath: verifiedPath, toPath: blobPath)
                    record = BlobRecord(sha: sha, size: size, refs: [])
                    if !Self.tryLink(blobPath, verifiedPath) {
                        // Hard links are unavailable on this volume; keep a plain copy so the
                        // entry still works, but do not promise deduplication for it.
                        try? FileManager.default.removeItem(atPath: verifiedPath)
                        try FileManager.default.copyItem(atPath: blobPath, toPath: verifiedPath)
                    }
                }
            } else {
                if FileManager.default.fileExists(atPath: verifiedPath) {
                    try FileManager.default.removeItem(atPath: verifiedPath)
                }
                if !Self.tryLink(blobPath, verifiedPath) {
                    try FileManager.default.copyItem(atPath: blobPath, toPath: verifiedPath)
                }
            }
            var stored = record ?? BlobRecord(sha: sha, size: size, refs: [])
            if !stored.refs.contains(owner) { stored.refs.append(owner) }
            blobs[sha] = stored
            return (true, "")
        } catch {
            return (false, "blob_failed")
        }
    }

    /// Drops a clip from every blob's reference list; the bytes stay until a sweep runs.
    public func releaseClip(_ clipID: String) {
        guard !clipID.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var changed = false
        for (sha, var record) in blobs {
            if let index = record.refs.firstIndex(of: clipID) {
                record.refs.remove(at: index)
                blobs[sha] = record
                changed = true
            }
        }
        if changed { try? saveLocked() }
    }

    /// Repairs the index: forgets blobs whose file vanished, and deletes blobs nothing refers to.
    @discardableResult
    public func collectOrphans() -> Int {
        lock.lock()
        defer { lock.unlock() }
        var removed = 0
        for (sha, record) in blobs {
            let blobPath = self.blobPath(for: sha)
            if !FileManager.default.fileExists(atPath: blobPath) {
                blobs.removeValue(forKey: sha)
                continue
            }
            if !record.refs.isEmpty { continue }
            try? FileManager.default.removeItem(atPath: blobPath)
            blobs.removeValue(forKey: sha)
            removed += 1
        }
        if removed > 0 { try? saveLocked() }
        return removed
    }

    /// Startup/periodic consistency check. Entries pointing at a missing blob are dropped, and a
    /// blob with an unusable length is deleted so the next transfer recreates it.
    @discardableResult
    public func verify() -> Int {
        lock.lock()
        defer { lock.unlock() }
        var repaired = 0
        for (sha, record) in blobs {
            let blobPath = self.blobPath(for: sha)
            guard FileManager.default.fileExists(atPath: blobPath),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: blobPath),
                  (attributes[.size] as? NSNumber)?.int64Value == record.size else {
                blobs.removeValue(forKey: sha)
                try? FileManager.default.removeItem(atPath: blobPath)
                repaired += 1
                continue
            }
        }
        if repaired > 0 { try? saveLocked() }
        return repaired
    }

    public func physicalBytes() -> Int64 {
        FileTransferCache.measureBytes(blobFolder)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return blobs.count
    }

    public func refCount(for sha256Hex: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return blobs[sha256Hex.lowercased()]?.refs.count ?? 0
    }

    private static func tryLink(_ source: String, _ destination: String) -> Bool {
        let result = source.withCString { sourcePath in
            destination.withCString { destinationPath in
                link(sourcePath, destinationPath)
            }
        }
        return result == 0
    }
}
