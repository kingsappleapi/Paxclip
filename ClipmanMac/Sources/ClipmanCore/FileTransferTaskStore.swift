import Foundation

/// Durable per-transfer state. It keeps the manifest and the set of verified chunks so an
/// interrupted transfer resumes instead of starting over, and it records the paths that were
/// published to the clipboard so retention never deletes something still in use. Ported from
/// `src/FileTransferTaskStore.cs`; the JSON spellings are shared with the other platforms.
public struct FileTransferTaskRecord: Sendable {
    public static let directionSend = "send"
    public static let directionReceive = "receive"
    public static let currentVersion = 1

    public var version: Int
    public var transferID: String
    public var direction: String
    public var state: String
    public var manifestJSON: String
    /// Entry index -> verified chunk indexes. Persisted as an array of `{entry, chunks}`.
    public var received: [Int: [Int]]
    public var completedEntries: [String]
    public var publishPaths: [String]
    public var bytesReceived: Int64
    public var totalBytes: Int64
    public var peerDeviceID: String
    public var peerName: String
    public var rootName: String
    public var createdUnixMs: Int64
    public var updatedUnixMs: Int64
    public var errorReason: String
    public var errorMessage: String

    public init() {
        version = Self.currentVersion
        transferID = ""
        direction = Self.directionReceive
        state = FileTransferTaskState.created.wireValue
        manifestJSON = ""
        received = [:]
        completedEntries = []
        publishPaths = []
        bytesReceived = 0
        totalBytes = 0
        peerDeviceID = ""
        peerName = ""
        rootName = ""
        let now = FileTransferProtocol.nowUnixMs()
        createdUnixMs = now
        updatedUnixMs = now
        errorReason = ""
        errorMessage = ""
    }

    public var isFinished: Bool {
        guard let parsed = FileTransferTaskState.parse(state) else { return false }
        return parsed.isTerminal
    }

    public func receivedChunks(_ entryIndex: Int) -> [Int] {
        received[entryIndex] ?? []
    }

    public mutating func markChunk(entryIndex: Int, chunkIndex: Int) {
        var chunks = received[entryIndex] ?? []
        if !chunks.contains(chunkIndex) {
            chunks.append(chunkIndex)
            received[entryIndex] = chunks
        }
    }

    public mutating func resetEntry(_ entryIndex: Int) {
        received.removeValue(forKey: entryIndex)
    }

    public mutating func touch() {
        updatedUnixMs = FileTransferProtocol.nowUnixMs()
    }
}

public enum FileTransferTaskStore {
    public static let stateFileName = "transfer-state.json"

    public static func statePath(folder: String) -> String {
        (folder as NSString).appendingPathComponent(stateFileName)
    }

    public static func load(folder: String) -> FileTransferTaskRecord? {
        guard !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let path = statePath(folder: folder)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return try? decode(data)
    }

    public static func save(folder: String, record: FileTransferTaskRecord) throws {
        guard !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FileTransferProtocolError("task_folder_required")
        }
        var record = record
        record.touch()
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let data = try encode(record)
        let finalURL = URL(fileURLWithPath: statePath(folder: folder))
        let temporaryURL = URL(fileURLWithPath: statePath(folder: folder) + ".tmp")
        try data.write(to: temporaryURL, options: [.atomic])
        if FileManager.default.fileExists(atPath: finalURL.path) {
            try? FileManager.default.removeItem(at: finalURL)
        }
        try FileManager.default.moveItem(at: temporaryURL, to: finalURL)
    }

    /// Every task folder under the incoming root, newest first by name.
    public static func listFolders(incomingRoot: String) -> [String] {
        guard !incomingRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let contents = try? FileManager.default.contentsOfDirectory(atPath: incomingRoot) else {
            return []
        }
        return contents
            .map { (incomingRoot as NSString).appendingPathComponent($0) }
            .filter { isDirectory($0) }
            .sorted { lhs, rhs in
                (lhs as NSString).lastPathComponent > (rhs as NSString).lastPathComponent
            }
    }

    private static func isDirectory(_ path: String) -> Bool {
        var value: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &value) else { return false }
        return value.boolValue
    }

    // MARK: - JSON

    private struct Document: Codable {
        var version: Int
        var transferID: String
        var direction: String
        var state: String
        var manifest: String
        var bytesReceived: Int64
        var totalBytes: Int64
        var peerDeviceID: String
        var peerName: String
        var rootName: String
        var createdUnixMs: Int64
        var updatedUnixMs: Int64
        var errorReason: String
        var errorMessage: String
        var received: [ReceivedEntryDocument]
        var completedEntries: [String]
        var publishPaths: [String]

        enum CodingKeys: String, CodingKey {
            case version
            case transferID = "transfer_id"
            case direction
            case state
            case manifest
            case bytesReceived = "bytes_received"
            case totalBytes = "total_bytes"
            case peerDeviceID = "peer_device_id"
            case peerName = "peer_name"
            case rootName = "root_name"
            case createdUnixMs = "created_unix_ms"
            case updatedUnixMs = "updated_unix_ms"
            case errorReason = "error_reason"
            case errorMessage = "error_message"
            case received
            case completedEntries = "completed_entries"
            case publishPaths = "publish_paths"
        }

        init(record: FileTransferTaskRecord) {
            version = record.version
            transferID = record.transferID
            direction = record.direction
            state = record.state
            manifest = record.manifestJSON
            bytesReceived = record.bytesReceived
            totalBytes = record.totalBytes
            peerDeviceID = record.peerDeviceID
            peerName = record.peerName
            rootName = record.rootName
            createdUnixMs = record.createdUnixMs
            updatedUnixMs = record.updatedUnixMs
            errorReason = record.errorReason
            errorMessage = record.errorMessage
            received = record.received.keys.sorted().map { entry in
                ReceivedEntryDocument(
                    entry: entry,
                    chunks: (record.received[entry] ?? []).sorted()
                )
            }
            completedEntries = record.completedEntries
            publishPaths = record.publishPaths
        }

        var record: FileTransferTaskRecord {
            var record = FileTransferTaskRecord()
            record.version = version
            record.transferID = transferID
            record.direction = direction
            record.state = state
            record.manifestJSON = manifest
            record.bytesReceived = bytesReceived
            record.totalBytes = totalBytes
            record.peerDeviceID = peerDeviceID
            record.peerName = peerName
            record.rootName = rootName
            record.createdUnixMs = createdUnixMs
            record.updatedUnixMs = updatedUnixMs
            record.errorReason = errorReason
            record.errorMessage = errorMessage
            record.completedEntries = completedEntries
            record.publishPaths = publishPaths
            for item in received where item.entry >= 0 {
                record.received[item.entry] = item.chunks
            }
            if record.createdUnixMs <= 0 { record.createdUnixMs = FileTransferProtocol.nowUnixMs() }
            if record.updatedUnixMs <= 0 { record.updatedUnixMs = record.createdUnixMs }
            return record
        }
    }

    private struct ReceivedEntryDocument: Codable {
        var entry: Int
        var chunks: [Int]
    }

    private static func encode(_ record: FileTransferTaskRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Document(record: record))
    }

    private static func decode(_ data: Data) throws -> FileTransferTaskRecord {
        try JSONDecoder().decode(Document.self, from: data).record
    }
}
