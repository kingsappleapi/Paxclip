import Foundation

/// One finished or failed transfer, kept locally for the history window. It stores names and sizes
/// only, never clipboard text or file contents. The JSON spellings match the desktop client so the
/// same inspection tooling works everywhere; this file lives beside `paired-devices.json` in the
/// Paxclip data folder and is machine-local. Ported from `src/FileTransferHistory.cs`.
public struct FileTransferHistoryEntry: Codable, Sendable, Equatable {
    public var id: String
    public var direction: String
    public var peerDeviceID: String
    public var peerName: String
    public var summary: String
    public var fileCount: Int
    public var totalBytes: Int64
    public var state: String
    public var errorMessage: String
    public var peakBytesPerSecond: Int64
    public var startedUnixMs: Int64
    public var finishedUnixMs: Int64

    public init() {
        id = ""
        direction = FileTransferTaskRecord.directionSend
        peerDeviceID = ""
        peerName = ""
        summary = ""
        fileCount = 0
        totalBytes = 0
        state = FileTransferTaskState.completed.wireValue
        errorMessage = ""
        peakBytesPerSecond = 0
        startedUnixMs = 0
        finishedUnixMs = 0
    }

    /// A transfer counts as successful once every entry was checked and the result was published.
    public var succeeded: Bool {
        guard let state = FileTransferTaskState.parse(state) else { return false }
        return state == .completed || state == .clipboardReady
    }

    public var isSend: Bool {
        direction == FileTransferTaskRecord.directionSend
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case direction
        case peerDeviceID = "peer_device_id"
        case peerName = "peer_name"
        case summary
        case fileCount = "file_count"
        case totalBytes = "total_bytes"
        case state
        case errorMessage = "error_message"
        case peakBytesPerSecond = "peak_bytes_per_second"
        case startedUnixMs = "started_unix_ms"
        case finishedUnixMs = "finished_unix_ms"
    }
}

/// A small capped log of transfers for the File transfer windows. Write failures are absorbed:
/// history is diagnostic only and must never break a real transfer.
public final class FileTransferHistoryStore: @unchecked Sendable {
    public static let fileName = "file-transfer-history.json"
    public static let maximumEntries = 100
    public static let currentVersion = 1

    private let fileURL: URL
    private let lock = NSLock()
    private var entries: [FileTransferHistoryEntry] = []

    public var path: String { fileURL.path }
    public var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent(Self.fileName)
        load()
    }

    /// Reloads from disk, tolerating a missing or damaged file by starting empty.
    public func load() {
        lock.lock()
        defer { lock.unlock() }
        entries = []
        guard let data = try? Data(contentsOf: fileURL),
              let document = try? JSONDecoder().decode(Document.self, from: data) else { return }
        entries = document.transfers.filter { !$0.id.isEmpty }
    }

    /// Inserts (or replaces) an entry at the front and trims to the cap.
    public func add(_ entry: FileTransferHistoryEntry) {
        lock.lock()
        defer { lock.unlock() }
        var entry = entry
        if entry.id.isEmpty { entry.id = FileTransferManifest.newTransferID() }
        if entry.startedUnixMs <= 0 { entry.startedUnixMs = FileTransferProtocol.nowUnixMs() }
        if entry.finishedUnixMs <= 0 { entry.finishedUnixMs = FileTransferProtocol.nowUnixMs() }
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries.remove(at: index)
        }
        entries.insert(entry, at: 0)
        if entries.count > Self.maximumEntries {
            entries.removeLast(entries.count - Self.maximumEntries)
        }
        saveLocked()
    }

    public func recent(_ limit: Int) -> [FileTransferHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard limit > 0 else { return entries }
        return Array(entries.prefix(min(limit, entries.count)))
    }

    @discardableResult
    public func clear() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let count = entries.count
        entries.removeAll()
        saveLocked()
        return count
    }

    /// Records that the received items reached the clipboard; the cache protection follows it.
    public func markClipboardReady(id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].state = FileTransferTaskState.clipboardReady.wireValue
        saveLocked()
    }

    private struct Document: Codable {
        var version: Int
        var transfers: [FileTransferHistoryEntry]
    }

    private func saveLocked() {
        let document = Document(version: Self.currentVersion, transfers: entries)
        guard let data = try? JSONEncoder().encode(document) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporaryURL = URL(fileURLWithPath: fileURL.path + ".tmp")
        do {
            try data.write(to: temporaryURL, options: [.atomic])
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try? FileManager.default.removeItem(at: fileURL)
            }
            try FileManager.default.moveItem(at: temporaryURL, to: fileURL)
        } catch {
            // History persistence is best-effort; never surface it as a transfer failure.
        }
    }
}
