import Foundation

/// Result of one Cut transaction on the sending device.
public struct FileTransferCutOutcome: Sendable, Equatable {
    public var succeeded: Bool
    public var reason: String
    public var message: String
    public var trashedPaths: [String]

    public init(succeeded: Bool = false, reason: String = "", message: String = "", trashedPaths: [String] = []) {
        self.succeeded = succeeded
        self.reason = reason
        self.message = message
        self.trashedPaths = trashedPaths
    }
}

/// Two-phase Cut semantics for `file-transfer/3`: after the receiver's verified receipt the sender
/// moves every source into the system Trash, journaling each move first. Any failure rolls back the
/// files already trashed; nothing is ever permanently deleted by Paxclip.
public final class FileTransferCutJournal: @unchecked Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public var entryIndex: Int
        public var originalPath: String
        public var trashedPath: String
        public var sha256: String
        public var size: Int64
        public var state: String
        public var message: String

        public init(
            entryIndex: Int,
            originalPath: String,
            trashedPath: String = "",
            sha256: String = "",
            size: Int64 = 0,
            state: String = "pending",
            message: String = ""
        ) {
            self.entryIndex = entryIndex
            self.originalPath = originalPath
            self.trashedPath = trashedPath
            self.sha256 = sha256
            self.size = size
            self.state = state
            self.message = message
        }
    }

    public struct Cut: Codable, Sendable, Equatable {
        public var clipID: String
        public var state: String
        public var reason: String
        public var message: String
        public var createdUnixMs: Int64
        public var updatedUnixMs: Int64
        public var entries: [Entry]

        public init(
            clipID: String,
            state: String = "pending",
            reason: String = "",
            message: String = "",
            createdUnixMs: Int64 = FileTransferProtocol.nowUnixMs(),
            updatedUnixMs: Int64 = 0,
            entries: [Entry] = []
        ) {
            self.clipID = clipID
            self.state = state
            self.reason = reason
            self.message = message
            self.createdUnixMs = createdUnixMs
            self.updatedUnixMs = updatedUnixMs == 0 ? createdUnixMs : updatedUnixMs
            self.entries = entries
        }
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var cuts: [Cut] = []
    public static let maximumRecords = 200

    public init(fileURL: URL) {
        self.fileURL = fileURL
        load()
        reconcileInterrupted()
    }

    public func load() {
        lock.lock()
        defer { lock.unlock() }
        cuts = []
        guard let data = try? Data(contentsOf: fileURL),
              let document = try? JSONDecoder().decode(Document.self, from: data) else { return }
        cuts = document.cuts
    }

    public func save() {
        lock.lock()
        defer { lock.unlock() }
        saveLocked()
    }

    public func findByClipID(_ clipID: String) -> Cut? {
        lock.lock()
        defer { lock.unlock() }
        return cuts.last { $0.clipID == clipID }
    }

    public func allCuts() -> [Cut] {
        lock.lock()
        defer { lock.unlock() }
        return cuts
    }

    /// A crash between the OS trash move and the journal update leaves an entry marked `trashing`.
    /// On startup it becomes `unknown` so the UI can tell the person where to look, without ever
    /// deleting or guessing.
    private func reconcileInterrupted() {
        lock.lock()
        defer { lock.unlock() }
        var changed = false
        for cutIndex in cuts.indices where cuts[cutIndex].state == "trashing" {
            for entryIndex in cuts[cutIndex].entries.indices where cuts[cutIndex].entries[entryIndex].state == "trashing" {
                let path = cuts[cutIndex].entries[entryIndex].originalPath
                if FileManager.default.fileExists(atPath: path) {
                    cuts[cutIndex].entries[entryIndex].state = "pending"
                } else {
                    cuts[cutIndex].entries[entryIndex].state = "unknown"
                    cuts[cutIndex].entries[entryIndex].message = "Paxclip stopped while moving this file to the Trash; check the Trash for it."
                }
                changed = true
            }
            cuts[cutIndex].state = "interrupted"
            changed = true
        }
        if changed { saveLocked() }
    }

    /// Validates the receiver's receipt, verifies every source file is unchanged, then moves each
    /// source into the Trash. Any failure restores the files already moved. Returns the outcome.
    public func performCut(
        clipID: String,
        meta: FileTransferClipMeta,
        sources: [Int: String],
        confirmation: FTClipCutConfirm,
        trash: ((URL) throws -> URL)? = nil,
        restore: ((URL, URL) throws -> Void)? = nil,
        nowUnixMs: Int64 = FileTransferProtocol.nowUnixMs()
    ) -> FileTransferCutOutcome {
        guard confirmation.protocolID == FileTransferProtocol.protocolIDV3 else {
            return FileTransferCutOutcome(reason: "wrong_protocol", message: "The Cut receipt used an unknown protocol.")
        }
        guard confirmation.clipID == clipID, meta.clipID == clipID else {
            return FileTransferCutOutcome(reason: "clip_mismatch", message: "The Cut receipt named a different clip.")
        }
        guard meta.operation == FileTransferClipMeta.operationCut else {
            return FileTransferCutOutcome(reason: "cut_entries_mismatch", message: "This clip was not announced as a Cut.")
        }
        guard confirmation.confirmed else {
            let detail = confirmation.message ?? confirmation.reason ?? ""
            return recordImmediateFailure(
                clipID: clipID,
                meta: meta,
                sources: sources,
                reason: "cut_not_confirmed",
                message: detail.isEmpty ? "The receiver did not confirm this Cut." : "The receiver did not confirm this Cut: \(detail)",
                nowUnixMs: nowUnixMs
            )
        }
        guard confirmation.entries.count == meta.files.count else {
            return FileTransferCutOutcome(reason: "cut_entries_mismatch", message: "The Cut receipt did not list every file.")
        }

        // Phase 1: verify every source file still matches what the receiver confirmed before any
        // file is touched. A mismatch aborts the whole Cut and leaves every source in place.
        var verified: [Entry] = []
        for (index, file) in meta.files.enumerated() {
            let receipt = confirmation.entries[index]
            guard receipt.entryIndex == index,
                  FileTransferProtocol.isSha256Hex(receipt.sha256),
                  receipt.size == file.size,
                  let path = sources[index], !path.isEmpty else {
                return recordImmediateFailure(
                    clipID: clipID,
                    meta: meta,
                    sources: sources,
                    reason: "cut_entries_mismatch",
                    message: "The Cut receipt did not match the announced file list.",
                    nowUnixMs: nowUnixMs
                )
            }
            let url = URL(fileURLWithPath: path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  (attributes[.size] as? NSNumber)?.int64Value == file.size,
                  let hashed = try? FileTransferHashing.hashFileHex(url),
                  hashed.bytesRead == file.size else {
                return recordImmediateFailure(
                    clipID: clipID,
                    meta: meta,
                    sources: sources,
                    reason: "cut_source_changed",
                    message: "A source file changed or disappeared before this Cut completed. Nothing was deleted.",
                    nowUnixMs: nowUnixMs
                )
            }
            if hashed.digest != receipt.sha256 || (file.hasHash && hashed.digest != file.sha256) {
                return recordImmediateFailure(
                    clipID: clipID,
                    meta: meta,
                    sources: sources,
                    reason: "cut_digest_mismatch",
                    message: "The receiver's verified copy did not match the source file, so nothing was deleted.",
                    nowUnixMs: nowUnixMs
                )
            }
            verified.append(Entry(
                entryIndex: index,
                originalPath: path,
                sha256: hashed.digest,
                size: file.size,
                state: "pending"
            ))
        }

        // Phase 2: move each file to the Trash, journalling before and after every move.
        var cut = Cut(clipID: clipID, state: "trashing", createdUnixMs: nowUnixMs, entries: verified)
        store(cut)

        let trashItem: (URL) throws -> URL = trash ?? { url in
            var resulting: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
            return (resulting as URL?) ?? url
        }
        let restoreItem: (URL, URL) throws -> Void = restore ?? { trashed, original in
            if FileManager.default.fileExists(atPath: original.path) {
                throw FileTransferProtocolError("destination_exists")
            }
            try FileManager.default.moveItem(at: trashed, to: original)
        }
        var trashed: [Entry] = []
        for index in cut.entries.indices {
            cut.entries[index].state = "trashing"
            cut.updatedUnixMs = FileTransferProtocol.nowUnixMs()
            store(cut)
            let originalURL = URL(fileURLWithPath: cut.entries[index].originalPath)
            do {
                let resulting = try trashItem(originalURL)
                cut.entries[index].trashedPath = resulting.path
                cut.entries[index].state = "trashed"
                cut.updatedUnixMs = FileTransferProtocol.nowUnixMs()
                trashed.append(cut.entries[index])
                store(cut)
            } catch {
                cut.entries[index].state = "failed"
                cut.entries[index].message = error.localizedDescription
                cut.reason = "cut_trash_failed"
                cut.message = "Paxclip could not move a source file to the Trash."
                cut.updatedUnixMs = FileTransferProtocol.nowUnixMs()
                let rollbackFailed = rollbackLocked(&cut, restore: restoreItem)
                if rollbackFailed {
                    cut.reason = "cut_rollback_failed"
                    cut.message = "Paxclip could not move a source file to the Trash and could not restore every file it had already moved. Check the journal."
                    cut.state = "failed"
                } else {
                    cut.state = "rolled_back"
                }
                store(cut)
                return FileTransferCutOutcome(
                    succeeded: false,
                    reason: cut.reason,
                    message: cut.message,
                    trashedPaths: []
                )
            }
        }
        cut.state = "completed"
        cut.reason = ""
        cut.message = ""
        cut.updatedUnixMs = FileTransferProtocol.nowUnixMs()
        store(cut)
        return FileTransferCutOutcome(
            succeeded: true,
            reason: "",
            message: "",
            trashedPaths: cut.entries.map(\.trashedPath)
        )
    }

    /// Restores every entry already marked `trashed` in reverse order. Returns true if any restore
    /// failed (leaving the journal with the exact remaining locations).
    @discardableResult
    private func rollbackLocked(
        _ cut: inout Cut,
        restore: (URL, URL) throws -> Void
    ) -> Bool {
        var failed = false
        for index in cut.entries.indices.reversed() where cut.entries[index].state == "trashed" {
            let entry = cut.entries[index]
            do {
                try restore(URL(fileURLWithPath: entry.trashedPath), URL(fileURLWithPath: entry.originalPath))
                cut.entries[index].state = "restored"
                cut.entries[index].message = ""
            } catch {
                cut.entries[index].state = "rollback_failed"
                cut.entries[index].message = error.localizedDescription
                failed = true
            }
            cut.updatedUnixMs = FileTransferProtocol.nowUnixMs()
            store(cut)
        }
        return failed
    }

    private func recordImmediateFailure(
        clipID: String,
        meta: FileTransferClipMeta,
        sources: [Int: String],
        reason: String,
        message: String,
        nowUnixMs: Int64
    ) -> FileTransferCutOutcome {
        let entries = meta.files.enumerated().map { index, file in
            Entry(
                entryIndex: index,
                originalPath: sources[index] ?? "",
                sha256: file.sha256,
                size: file.size,
                state: "failed",
                message: message
            )
        }
        var cut = Cut(clipID: clipID, state: "failed", reason: reason, message: message, createdUnixMs: nowUnixMs, entries: entries)
        cut.updatedUnixMs = nowUnixMs
        store(cut)
        return FileTransferCutOutcome(succeeded: false, reason: reason, message: message)
    }

    private func store(_ cut: Cut) {
        lock.lock()
        defer { lock.unlock() }
        cuts.removeAll { $0.clipID == cut.clipID }
        cuts.append(cut)
        if cuts.count > Self.maximumRecords {
            cuts.removeFirst(cuts.count - Self.maximumRecords)
        }
        saveLocked()
    }

    private struct Document: Codable {
        var version: Int
        var cuts: [Cut]
    }

    private func saveLocked() {
        let document = Document(version: 1, cuts: cuts)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(document) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = URL(fileURLWithPath: fileURL.path + ".tmp")
        do {
            try data.write(to: temporary, options: [.atomic])
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try? FileManager.default.removeItem(at: fileURL)
            }
            try FileManager.default.moveItem(at: temporary, to: fileURL)
        } catch {
            // The journal is diagnostic and recovery state; a write failure must not take the app down.
        }
    }
}
