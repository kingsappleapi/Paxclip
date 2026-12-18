import Foundation

/// Outcome of serving one `file-transfer/3` pull session.
public struct FileTransferPullServerResult: Sendable, Equatable {
    public var succeeded = false
    public var cancelled = false
    public var state = "FAILED"
    public var reason = ""
    public var message = ""
    public var bytesSent: Int64 = 0
    public var entriesVerified = 0
    public var peerDeviceID = ""
    public var peerName = ""
    public var clipID = ""

    public init(
        succeeded: Bool = false,
        cancelled: Bool = false,
        state: String = "FAILED",
        reason: String = "",
        message: String = "",
        bytesSent: Int64 = 0,
        entriesVerified: Int = 0,
        peerDeviceID: String = "",
        peerName: String = "",
        clipID: String = ""
    ) {
        self.succeeded = succeeded
        self.cancelled = cancelled
        self.state = state
        self.reason = reason
        self.message = message
        self.bytesSent = bytesSent
        self.entriesVerified = entriesVerified
        self.peerDeviceID = peerDeviceID
        self.peerName = peerName
        self.clipID = clipID
    }
}

/// Serves a clip this device announced earlier, so a paired device can download it on demand
/// (`file-transfer/3` pull session, see `docs/file-transfer/12-file-transfer-3-contract-freeze.md`).
/// Only the ranges the receiver asks for are read, the source is re-checked before every range, and
/// the whole-file digest is reported once the receiver says it has every chunk. Ported from
/// `src/FileTransferPullServer.cs`.
public final class FileTransferPullServerSession: @unchecked Sendable {
    public static let stateTransferring = "TRANSFERRING"
    public static let stateCompleted = "COMPLETED"
    public static let stateFailed = "FAILED"
    public static let stateCancelled = "CANCELLED"
    public static let stateExpired = "EXPIRED"

    private static let modifiedTimeToleranceMs: Int64 = 2_000

    private let hello: FTHello
    private let outbox: FileTransferClipStore?
    private let onProgress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var meta: FileTransferClipMeta?
    private var record: FileTransferClipRecord?
    private var verified = Set<Int>()
    private var bytesSent: Int64 = 0
    public private(set) var result: FileTransferPullServerResult?

    public init(
        hello: FTHello,
        outbox: FileTransferClipStore?,
        onProgress: @escaping @Sendable (Int64) -> Void = { _ in }
    ) {
        self.hello = hello
        self.outbox = outbox
        self.onProgress = onProgress
    }

    public var isComplete: Bool {
        lock.lock()
        defer { lock.unlock() }
        return result != nil
    }

    /// Emits the initial state notice, or the refusal frames when the clip cannot be served.
    public func start() -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        let peerDeviceID = hello.deviceID
        let peerName = hello.deviceName
        let transferID = hello.transferID ?? ""
        if hello.mode != FileTransferProtocol.modePull {
            return failLocked(
                reason: "mode_not_supported",
                message: "This device only serves announced clips in pull mode.",
                peerDeviceID: peerDeviceID,
                peerName: peerName,
                clipID: transferID,
                includeState: true
            )
        }
        guard let record = outbox?.find(transferID) else {
            return failLocked(
                reason: "clip_unknown",
                message: "This device no longer offers that clip.",
                peerDeviceID: peerDeviceID,
                peerName: peerName,
                clipID: transferID,
                includeState: true
            )
        }
        if record.isExpired() {
            return failLocked(
                reason: "clip_expired",
                message: "That clip is past its lifetime.",
                peerDeviceID: peerDeviceID,
                peerName: peerName,
                clipID: transferID,
                includeState: true,
                state: Self.stateExpired
            )
        }
        guard let meta = record.meta() else {
            return failLocked(
                reason: "clip_unreadable",
                message: "This device cannot read the announcement it stored.",
                peerDeviceID: peerDeviceID,
                peerName: peerName,
                clipID: transferID,
                includeState: true
            )
        }
        self.record = record
        self.meta = meta
        let notice = Self.taskStateFrame(clipID: meta.clipID, state: Self.stateTransferring)
        return [notice]
    }

    /// Handles one inbound frame; `nil` means the peer closed the connection.
    public func feed(_ frame: FileTransferFrame?) -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        guard result == nil, let meta, let record else { return [] }
        guard let frame else {
            result = FileTransferPullServerResult(
                succeeded: false,
                cancelled: false,
                state: "PAUSED",
                reason: "peer_closed",
                message: "The other device closed the connection before the clip finished.",
                bytesSent: bytesSent,
                entriesVerified: verified.count,
                peerDeviceID: hello.deviceID,
                peerName: hello.deviceName,
                clipID: meta.clipID
            )
            return []
        }
        switch frame.type {
        case FileTransferFrameType.ping:
            return [(try? FileTransferControl.frame(type: FileTransferFrameType.pong, FTEmptyPayload()))].compactMap { $0 }
        case FileTransferFrameType.pong, FileTransferFrameType.taskState:
            return []
        case FileTransferFrameType.cancel:
            let message = "The other device stopped the download."
            result = FileTransferPullServerResult(
                succeeded: false,
                cancelled: true,
                state: Self.stateCancelled,
                reason: "cancelled_by_peer",
                message: message,
                bytesSent: bytesSent,
                entriesVerified: verified.count,
                peerDeviceID: hello.deviceID,
                peerName: hello.deviceName,
                clipID: meta.clipID
            )
            return [
                Self.taskStateFrame(clipID: meta.clipID, state: Self.stateCancelled, reason: "cancelled_by_peer", message: message)
            ]
        case FileTransferFrameType.chunkRequest:
            let request: FTPullChunkRequest
            do {
                request = try JSONDecoder().decode(FTPullChunkRequest.self, from: frame.payload)
            } catch {
                return refuseLocked("chunk_request_malformed", "A download request could not be read.", clipID: meta.clipID)
            }
            if let problem = validateRequest(request, meta: meta) {
                return refuseLocked(problem.reason, problem.message, clipID: meta.clipID)
            }
            let count = min(max(request.count, 1), FileTransferProtocol.pullRequestMaximumChunks)
            let served = serveRange(
                meta: meta,
                record: record,
                entryIndex: request.entryIndex,
                fromChunk: request.fromChunk,
                count: count
            )
            if let refusal = served.refusal {
                return refuseLocked(refusal.reason, refusal.message, clipID: meta.clipID)
            }
            bytesSent += served.bytes
            onProgress(bytesSent)
            return served.frames
        case FileTransferFrameType.entryComplete:
            guard let verify = try? JSONDecoder().decode(FTPullVerifyRequest.self, from: frame.payload) else {
                return failLocked(
                    reason: "entry_malformed",
                    message: "A file completion message could not be read.",
                    peerDeviceID: hello.deviceID,
                    peerName: hello.deviceName,
                    clipID: meta.clipID,
                    includeState: false,
                    includeError: true
                )
            }
            let entryIndex = verify.entry
            guard entryIndex >= 0, entryIndex < meta.files.count else {
                let message = "The other device finished a file that is not in the clip."
                let answer = FTPullEntryAnswer(entry: entryIndex, ok: false, reason: "entry_out_of_range", message: message)
                var frames: [FileTransferFrame] = []
                if let frame = try? FileTransferV3JSON.frame(type: FileTransferFrameType.entryComplete, answer) {
                    frames.append(frame)
                }
                frames.append(contentsOf: failLocked(
                    reason: "entry_out_of_range",
                    message: message,
                    peerDeviceID: hello.deviceID,
                    peerName: hello.deviceName,
                    clipID: meta.clipID,
                    includeState: true,
                    includeError: false
                ))
                return frames
            }
            let sourcePath = record.sourcePath(for: entryIndex)
            let checked = verifySource(meta: meta, entryIndex: entryIndex, sourcePath: sourcePath)
            if let refusal = checked.refusal {
                let answer = FTPullEntryAnswer(entry: entryIndex, ok: false, reason: refusal.reason, message: refusal.message)
                var frames: [FileTransferFrame] = []
                if let frame = try? FileTransferV3JSON.frame(type: FileTransferFrameType.entryComplete, answer) {
                    frames.append(frame)
                }
                frames.append(contentsOf: failLocked(
                    reason: refusal.reason,
                    message: refusal.message,
                    peerDeviceID: hello.deviceID,
                    peerName: hello.deviceName,
                    clipID: meta.clipID,
                    includeState: true,
                    includeError: false
                ))
                return frames
            }
            let answer = FTPullEntryAnswer(
                entry: entryIndex,
                ok: true,
                sha256: checked.sha256,
                size: meta.files[entryIndex].size
            )
            var frames: [FileTransferFrame] = []
            if let frame = try? FileTransferV3JSON.frame(type: FileTransferFrameType.entryComplete, answer) {
                frames.append(frame)
            }
            verified.insert(entryIndex)
            if verified.count >= meta.files.count {
                result = FileTransferPullServerResult(
                    succeeded: true,
                    cancelled: false,
                    state: Self.stateCompleted,
                    reason: "",
                    message: "",
                    bytesSent: bytesSent,
                    entriesVerified: verified.count,
                    peerDeviceID: hello.deviceID,
                    peerName: hello.deviceName,
                    clipID: meta.clipID
                )
                frames.append(Self.taskStateFrame(clipID: meta.clipID, state: Self.stateCompleted))
            }
            return frames
        default:
            return failLocked(
                reason: "unexpected_frame",
                message: "The other device sent an unexpected message.",
                peerDeviceID: hello.deviceID,
                peerName: hello.deviceName,
                clipID: meta.clipID,
                includeState: true
            )
        }
    }

    // MARK: - Request validation and serving

    private func validateRequest(
        _ request: FTPullChunkRequest,
        meta: FileTransferClipMeta
    ) -> (reason: String, message: String)? {
        if request.transferID != meta.clipID {
            return ("clip_mismatch", "A download request named a different clip.")
        }
        let entryIndex = request.entryIndex
        guard entryIndex >= 0, entryIndex < meta.files.count else {
            return ("entry_out_of_range", "A download request named a file that is not in the clip.")
        }
        if request.fromChunk < 0 || request.count <= 0 ||
            request.count > FileTransferProtocol.pullRequestMaximumChunks {
            return ("chunk_request_invalid", "A download request asked for an unusable range.")
        }
        return nil
    }

    private struct ServedRange {
        var frames: [FileTransferFrame] = []
        var bytes: Int64 = 0
        var refusal: FileTransferRefusal?
    }

    private func serveRange(
        meta: FileTransferClipMeta,
        record: FileTransferClipRecord,
        entryIndex: Int,
        fromChunk: Int,
        count: Int
    ) -> ServedRange {
        let file = meta.files[entryIndex]
        let chunkSize = meta.chunkSize > 0 ? meta.chunkSize : FileTransferProtocol.defaultChunkSize
        let chunkCount = file.size <= 0 ? 1 : Int((file.size + Int64(chunkSize) - 1) / Int64(chunkSize))
        if fromChunk >= chunkCount {
            return ServedRange(refusal: FileTransferRefusal(reason: "chunk_out_of_range", message: "A download request asked for a chunk past the end of the file."))
        }
        guard let sourcePath = record.sourcePath(for: entryIndex), !sourcePath.isEmpty else {
            return ServedRange(refusal: FileTransferRefusal(reason: "source_missing", message: "The file this clip offered is no longer on the sending device."))
        }
        guard Self.isRegularFile(sourcePath) else {
            return ServedRange(refusal: FileTransferRefusal(reason: "source_missing", message: "The file this clip offered is no longer on the sending device."))
        }
        if sourceChanged(path: sourcePath, announcedSize: file.size, announcedModifiedMs: file.modifiedUnixMs) {
            return ServedRange(refusal: FileTransferRefusal(reason: "source_changed", message: "The file changed after this clip was announced, so the download was stopped."))
        }
        let last = min(chunkCount - 1, fromChunk + count - 1)
        var output = ServedRange()
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: sourcePath))
            defer { try? handle.close() }
            for chunk in fromChunk...last {
                let offset = Int64(chunk) * Int64(chunkSize)
                let length = Int(min(Int64(chunkSize), file.size - offset))
                try handle.seek(toOffset: UInt64(offset))
                var data = Data()
                while data.count < length {
                    let piece = try handle.read(upToCount: length - data.count) ?? Data()
                    if piece.isEmpty {
                        return ServedRange(refusal: FileTransferRefusal(reason: "source_changed", message: "The file changed after this clip was announced, so the download was stopped."))
                    }
                    data.append(piece)
                }
                let digest = FileTransferHashing.sha256(data)
                let frame = try FileTransferFrames.makeChunk(
                    entryIndex: Int32(entryIndex),
                    chunkIndex: Int32(chunk),
                    digest: digest,
                    data: data,
                    length: length
                )
                output.frames.append(frame)
                output.bytes += Int64(length)
            }
        } catch {
            return ServedRange(refusal: FileTransferRefusal(reason: "connection_failed", message: "Serving the clip failed: \(error.localizedDescription)"))
        }
        return output
    }

    private func verifySource(
        meta: FileTransferClipMeta,
        entryIndex: Int,
        sourcePath: String?
    ) -> (sha256: String, refusal: FileTransferRefusal?) {
        let file = meta.files[entryIndex]
        guard let sourcePath, !sourcePath.isEmpty, Self.isRegularFile(sourcePath) else {
            return ("", FileTransferRefusal(reason: "source_missing", message: "The file this clip offered is no longer on the sending device."))
        }
        if sourceChanged(path: sourcePath, announcedSize: file.size, announcedModifiedMs: file.modifiedUnixMs) {
            return ("", FileTransferRefusal(reason: "source_changed", message: "The file changed after this clip was announced, so the download was stopped."))
        }
        guard let hashed = try? FileTransferHashing.hashFileHex(URL(fileURLWithPath: sourcePath)) else {
            return ("", FileTransferRefusal(reason: "source_missing", message: "The file this clip offered is no longer on the sending device."))
        }
        if hashed.bytesRead != file.size {
            return ("", FileTransferRefusal(reason: "source_changed", message: "The file changed while it was being read, so the download was stopped."))
        }
        if file.hasHash, hashed.digest.caseInsensitiveCompare(file.sha256) != .orderedSame {
            return ("", FileTransferRefusal(reason: "source_changed", message: "The file no longer matches the digest in the clip."))
        }
        return (hashed.digest, nil)
    }

    private func sourceChanged(path: String, announcedSize: Int64, announcedModifiedMs: Int64) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return true }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        if size != announcedSize { return true }
        if announcedModifiedMs > 0, let modified = attributes[.modificationDate] as? Date, modified.timeIntervalSince1970 > 0 {
            let actualMs = Int64(modified.timeIntervalSince1970 * 1000)
            if abs(actualMs - announcedModifiedMs) > Self.modifiedTimeToleranceMs { return true }
        }
        return false
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return true
    }

    // MARK: - Frame helpers

    private func refuseLocked(_ reason: String, _ message: String, clipID: String) -> [FileTransferFrame] {
        failLocked(
            reason: reason,
            message: message,
            peerDeviceID: hello.deviceID,
            peerName: hello.deviceName,
            clipID: clipID,
            includeState: true,
            includeError: true
        )
    }

    private func failLocked(
        reason: String,
        message: String,
        peerDeviceID: String,
        peerName: String,
        clipID: String,
        includeState: Bool,
        state: String = FileTransferPullServerSession.stateFailed,
        includeError: Bool = true
    ) -> [FileTransferFrame] {
        result = FileTransferPullServerResult(
            succeeded: false,
            cancelled: false,
            state: state,
            reason: reason,
            message: message,
            bytesSent: bytesSent,
            entriesVerified: verified.count,
            peerDeviceID: peerDeviceID,
            peerName: peerName,
            clipID: clipID
        )
        var frames: [FileTransferFrame] = []
        if includeError, let frame = try? FileTransferV3JSON.frame(
            type: FileTransferFrameType.errorFrame,
            FTErrorFrame(reason: reason, message: message)
        ) {
            frames.append(frame)
        }
        if includeState {
            frames.append(Self.taskStateFrame(clipID: clipID, state: state, reason: reason, message: message))
        }
        return frames
    }

    private static func taskStateFrame(
        clipID: String,
        state: String,
        reason: String = "",
        message: String = ""
    ) -> FileTransferFrame {
        let payload: [String: Any] = [
            "transfer_id": clipID,
            "state": state,
            "bytes_received": 0,
            "reason": reason,
            "message": message
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
        return FileTransferFrame(type: FileTransferFrameType.taskState, payload: data)
    }
}
