import Foundation

/// One unfinished direct-send landing spot. The record is local-only (`file-transfer-pending.json`)
/// and never crosses the wire; it exists so an interrupted save can be resumed from the same
/// folder and, once the retention window passes, cleaned up (ADR-006 / ADR-010).
public struct FileTransferPendingPartRecord: Codable, Equatable, Sendable {
    public var transferID: String
    public var rootPath: String
    /// Absolute paths of the `*.clipvault-part` files that survived the interruption.
    public var parts: [String]
    public var createdAtUnixMs: Int64

    public init(
        transferID: String,
        rootPath: String,
        parts: [String],
        createdAtUnixMs: Int64
    ) {
        self.transferID = transferID
        self.rootPath = rootPath
        self.parts = parts
        self.createdAtUnixMs = createdAtUnixMs
    }

    public func isExpired(retentionMilliseconds: Int64, now: Int64) -> Bool {
        now - createdAtUnixMs >= retentionMilliseconds
    }
}

/// Stores abandoned direct-send parts and sweeps them once they outlive the retention window.
/// The ledger deliberately keys everything by destination: choosing another folder starts a fresh
/// task and never reuses these bytes.
public final class FileTransferPendingPartsStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var records: [FileTransferPendingPartRecord] = []

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            records = []
            return
        }
        let data = try Data(contentsOf: fileURL)
        records = try JSONDecoder().decode([FileTransferPendingPartRecord].self, from: data)
    }

    /// Records the parts left by one interrupted transfer, replacing any earlier record with the
    /// same id so a retry cannot accumulate duplicates.
    public func add(_ record: FileTransferPendingPartRecord) {
        guard !record.parts.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        records.removeAll { $0.transferID == record.transferID }
        records.append(record)
        try? saveLocked()
    }

    public func allRecords() -> [FileTransferPendingPartRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    /// Deletes every recorded part file and empties the ledger. Returns how many files were removed.
    @discardableResult
    public func removeAll() -> Int {
        lock.lock()
        defer { lock.unlock() }
        var removed = 0
        for record in records {
            for part in record.parts where FileManager.default.fileExists(atPath: part) {
                do {
                    try FileManager.default.removeItem(atPath: part)
                    removed += 1
                } catch {
                    // A part that vanished or cannot be removed does not keep the others.
                }
            }
        }
        records.removeAll()
        try? saveLocked()
        return removed
    }

    /// Deletes the parts of every record older than the retention window and forgets those
    /// records. Returns the removed records so callers can log what happened.
    @discardableResult
    public func sweep(retentionMilliseconds: Int64, now: Int64 = FileTransferProtocol.nowUnixMs()) -> [FileTransferPendingPartRecord] {
        lock.lock()
        defer { lock.unlock() }
        let expired = records.filter { $0.isExpired(retentionMilliseconds: retentionMilliseconds, now: now) }
        guard !expired.isEmpty else { return [] }
        let expiredIDs = Set(expired.map(\.transferID))
        records.removeAll { expiredIDs.contains($0.transferID) }
        for record in expired {
            for part in record.parts {
                try? FileManager.default.removeItem(atPath: part)
            }
        }
        try? saveLocked()
        return expired
    }

    private func saveLocked() throws {
        let data = try JSONEncoder().encode(records)
        try data.write(to: fileURL, options: .atomic)
    }
}
