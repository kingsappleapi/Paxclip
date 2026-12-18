import Foundation

/// One announced clip, as stored by the sending or the receiving device.
public struct FileTransferClipRecord: Codable, Sendable, Equatable {
    public static let stateWaitingDownload = "WAITING_DOWNLOAD"
    public static let stateTransferring = "TRANSFERRING"
    public static let stateCached = "CACHED"
    public static let stateFailed = "FAILED"
    public static let stateExpired = "EXPIRED"
    public static let stateCleaned = "CLEANED"
    public static let transportLAN = "lan"

    public var version: Int
    public var clipID: String
    public var sourceDeviceID: String
    public var sourceDeviceName: String
    public var transferMode: String
    public var operation: String
    public var chunkSize: Int
    public var totalFiles: Int
    public var totalBytes: Int64
    public var createdUnixMs: Int64
    public var expiresUnixMs: Int64
    public var state: String
    public var errorMessage: String
    public var updatedUnixMs: Int64
    public var metaJSON: String
    /// Sending side only: the local file behind each entry index. Never sent to a peer.
    public var sourcePaths: [Int: String]
    /// Receiving side only: where the verified files ended up in the cache.
    public var cachedPaths: [String]
    public var transport: String

    public init() {
        version = 1
        clipID = ""
        sourceDeviceID = ""
        sourceDeviceName = ""
        transferMode = FileTransferClipMeta.modeOnDemand
        operation = FileTransferClipMeta.operationCopy
        chunkSize = FileTransferProtocol.defaultChunkSize
        totalFiles = 0
        totalBytes = 0
        createdUnixMs = 0
        expiresUnixMs = 0
        state = Self.stateWaitingDownload
        errorMessage = ""
        updatedUnixMs = 0
        metaJSON = ""
        sourcePaths = [:]
        cachedPaths = []
        transport = Self.transportLAN
    }

    public func meta() -> FileTransferClipMeta? {
        guard !metaJSON.isEmpty else { return nil }
        return try? FileTransferClipMeta.parse(metaJSON)
    }

    public func sourcePath(for entryIndex: Int) -> String? {
        sourcePaths[entryIndex]
    }

    public func isExpired(_ nowUnixMs: Int64 = FileTransferProtocol.nowUnixMs()) -> Bool {
        expiresUnixMs > 0 && nowUnixMs >= expiresUnixMs
    }

    public static func fromMeta(
        _ meta: FileTransferClipMeta,
        sourceDeviceName: String,
        state: String
    ) -> FileTransferClipRecord {
        var record = FileTransferClipRecord()
        record.clipID = meta.clipID
        record.sourceDeviceID = meta.sourceDeviceID
        record.sourceDeviceName = sourceDeviceName
        record.transferMode = meta.transferMode
        record.operation = meta.operation
        record.chunkSize = meta.chunkSize
        record.totalFiles = meta.totalFiles
        record.totalBytes = meta.totalBytes
        record.createdUnixMs = meta.createdUnixMs
        record.expiresUnixMs = meta.expiresUnixMs
        record.state = state
        record.metaJSON = meta.toJSON()
        return record
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case clipID = "clip_id"
        case sourceDeviceID = "source_device_id"
        case sourceDeviceName = "source_device_name"
        case transferMode = "transfer_mode"
        case operation
        case chunkSize = "chunk_size"
        case totalFiles = "total_files"
        case totalBytes = "total_bytes"
        case createdUnixMs = "created_unix_ms"
        case expiresUnixMs = "expires_unix_ms"
        case state
        case error
        case updatedUnixMs = "updated_unix_ms"
        case meta
        case sources
        case cachedPaths = "cached_paths"
        case transport
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var record = FileTransferClipRecord()
        record.version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
        record.clipID = try values.decodeIfPresent(String.self, forKey: .clipID) ?? ""
        record.sourceDeviceID = try values.decodeIfPresent(String.self, forKey: .sourceDeviceID) ?? ""
        record.sourceDeviceName = try values.decodeIfPresent(String.self, forKey: .sourceDeviceName) ?? ""
        record.transferMode = try values.decodeIfPresent(String.self, forKey: .transferMode) ?? FileTransferClipMeta.modeOnDemand
        record.operation = try values.decodeIfPresent(String.self, forKey: .operation) ?? FileTransferClipMeta.operationCopy
        record.chunkSize = try values.decodeIfPresent(Int.self, forKey: .chunkSize) ?? FileTransferProtocol.defaultChunkSize
        record.totalFiles = try values.decodeIfPresent(Int.self, forKey: .totalFiles) ?? 0
        record.totalBytes = try values.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
        record.createdUnixMs = try values.decodeIfPresent(Int64.self, forKey: .createdUnixMs) ?? 0
        record.expiresUnixMs = try values.decodeIfPresent(Int64.self, forKey: .expiresUnixMs) ?? 0
        record.state = try values.decodeIfPresent(String.self, forKey: .state) ?? Self.stateWaitingDownload
        record.errorMessage = try values.decodeIfPresent(String.self, forKey: .error) ?? ""
        record.updatedUnixMs = try values.decodeIfPresent(Int64.self, forKey: .updatedUnixMs) ?? 0
        record.metaJSON = try values.decodeIfPresent(String.self, forKey: .meta) ?? ""
        if let sources = try values.decodeIfPresent([String: String].self, forKey: .sources) {
            for (key, value) in sources {
                if let index = Int(key), !value.isEmpty {
                    record.sourcePaths[index] = value
                }
            }
        }
        record.cachedPaths = try values.decodeIfPresent([String].self, forKey: .cachedPaths) ?? []
        record.transport = try values.decodeIfPresent(String.self, forKey: .transport) ?? Self.transportLAN
        self = record
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(clipID, forKey: .clipID)
        try values.encode(sourceDeviceID, forKey: .sourceDeviceID)
        try values.encode(sourceDeviceName, forKey: .sourceDeviceName)
        try values.encode(transferMode, forKey: .transferMode)
        try values.encode(operation, forKey: .operation)
        try values.encode(chunkSize, forKey: .chunkSize)
        try values.encode(totalFiles, forKey: .totalFiles)
        try values.encode(totalBytes, forKey: .totalBytes)
        try values.encode(createdUnixMs, forKey: .createdUnixMs)
        try values.encode(expiresUnixMs, forKey: .expiresUnixMs)
        try values.encode(state, forKey: .state)
        try values.encode(errorMessage, forKey: .error)
        try values.encode(updatedUnixMs, forKey: .updatedUnixMs)
        try values.encode(metaJSON, forKey: .meta)
        var sources: [String: String] = [:]
        for (index, path) in sourcePaths {
            sources[String(index)] = path
        }
        try values.encode(sources, forKey: .sources)
        try values.encode(cachedPaths, forKey: .cachedPaths)
        try values.encode(transport, forKey: .transport)
    }
}

/// The announced-clip ledger. One file per role: the sender records what it offered from which
/// local file, the receiver records what it was told and where the bytes landed. It is separate
/// from `.clipdb` and from the transfer task folders, so nothing about the existing formats changes.
public final class FileTransferClipStore: @unchecked Sendable {
    public static let maximumRecords = 500
    private let path: String
    private let keepSourcePaths: Bool
    private let lock = NSLock()
    private var records: [String: FileTransferClipRecord] = [:]

    public var filePath: String { path }

    public init(filePath: String, keepSourcePaths: Bool) {
        self.path = filePath
        self.keepSourcePaths = keepSourcePaths
        load()
    }

    public func load() {
        lock.lock()
        defer { lock.unlock() }
        records = [:]
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clips = object["clips"] as? [Any] else { return }
        let decoder = JSONDecoder()
        for item in clips {
            guard let dict = item as? [String: Any],
                  let raw = try? JSONSerialization.data(withJSONObject: dict),
                  let record = try? decoder.decode(FileTransferClipRecord.self, from: raw),
                  !record.clipID.isEmpty else { continue }
            records[record.clipID.lowercased()] = record
        }
    }

    public func save() throws {
        lock.lock()
        defer { lock.unlock() }
        try saveLocked()
    }

    private func saveLocked() throws {
        let list = orderedLocked().map { record -> [String: Any] in
            var map: [String: Any] = [
                "version": record.version,
                "clip_id": record.clipID,
                "source_device_id": record.sourceDeviceID,
                "source_device_name": record.sourceDeviceName,
                "transfer_mode": record.transferMode,
                "operation": record.operation,
                "chunk_size": record.chunkSize,
                "total_files": record.totalFiles,
                "total_bytes": record.totalBytes,
                "created_unix_ms": record.createdUnixMs,
                "expires_unix_ms": record.expiresUnixMs,
                "state": record.state,
                "error": record.errorMessage,
                "updated_unix_ms": record.updatedUnixMs,
                "meta": record.metaJSON,
                "cached_paths": record.cachedPaths,
                "transport": record.transport.isEmpty ? FileTransferClipRecord.transportLAN : record.transport
            ]
            if keepSourcePaths {
                var sources: [String: String] = [:]
                for (index, source) in record.sourcePaths {
                    sources[String(index)] = source
                }
                map["sources"] = sources
            }
            return map
        }
        let document: [String: Any] = ["version": 1, "clips": list]
        let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys, .withoutEscapingSlashes])
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = URL(fileURLWithPath: path + ".tmp")
        try data.write(to: temporary, options: [.atomic])
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: temporary, to: url)
    }

    private func orderedLocked() -> [FileTransferClipRecord] {
        records.values.sorted { $0.createdUnixMs > $1.createdUnixMs }
    }

    public func find(_ clipID: String) -> FileTransferClipRecord? {
        guard !clipID.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return records[clipID.lowercased()]
    }

    public func snapshot() -> [FileTransferClipRecord] {
        lock.lock()
        defer { lock.unlock() }
        return orderedLocked()
    }

    public func upsert(_ record: FileTransferClipRecord) {
        guard !record.clipID.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var stored = record
        if !keepSourcePaths { stored.sourcePaths = [:] }
        stored.updatedUnixMs = FileTransferProtocol.nowUnixMs()
        records[stored.clipID.lowercased()] = stored
        if records.count > Self.maximumRecords {
            let oldest = orderedLocked().dropFirst(Self.maximumRecords)
            for item in oldest {
                records.removeValue(forKey: item.clipID.lowercased())
            }
        }
    }

    @discardableResult
    public func remove(_ clipID: String) -> Bool {
        guard !clipID.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return records.removeValue(forKey: clipID.lowercased()) != nil
    }

    /// Marks every clip past its lifetime as expired and forgets the source paths.
    @discardableResult
    public func expire(nowUnixMs: Int64 = FileTransferProtocol.nowUnixMs()) -> Int {
        lock.lock()
        defer { lock.unlock() }
        var changed = 0
        for (key, var record) in records {
            if record.isExpired(nowUnixMs), record.state != FileTransferClipRecord.stateExpired {
                record.state = FileTransferClipRecord.stateExpired
                record.sourcePaths = [:]
                record.updatedUnixMs = nowUnixMs
                records[key] = record
                changed += 1
            }
        }
        return changed
    }
}
