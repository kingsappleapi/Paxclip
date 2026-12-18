import Foundation

/// Snapshot handed to the progress closure while a pulled clip downloads.
public struct FileTransferPullProgress: Sendable, Equatable {
    public var bytesReceived: Int64 = 0
    public var totalBytes: Int64 = 0
    public var entriesCompleted: Int = 0
    public var totalEntries: Int = 0
    public var currentEntry: String = ""

    public init() {}
}

/// Outcome of pulling one announced clip from the device that offered it.
public struct FileTransferPullResult: Sendable, Equatable {
    public var succeeded = false
    public var cancelled = false
    public var reason = ""
    public var message = ""
    public var bytesReceived: Int64 = 0
    public var cachedPaths: [String] = []
    public var peerName = ""
    public var taskFolder = ""

    public init() {}
}

/// Pulls an announced clip on the receiving device. Each range is requested explicitly, so a
/// paused download resumes by asking for the chunks the part file still lacks, and nothing is
/// placed under its real name until the whole-file digest matches what the sender reports.
/// Ported from `src/FileTransferPullClient.cs` as a transport-agnostic frame state machine.
public final class FileTransferPullClientSession: @unchecked Sendable {
    private enum Phase {
        case awaitHelloAck
        case receivingChunks
        case awaitEntryConfirmation
        case done
    }

    private let local: FTPairingEndpointIdentity
    private let meta: FileTransferClipMeta
    private let target: FileTransferPullTarget
    private let peerName: String
    private let onProgress: @Sendable (FileTransferPullProgress) -> Void
    private let lock = NSLock()

    private var phase: Phase = .awaitHelloAck
    private var currentEntry = 0
    private var expectedChunk = 0
    private var remainingChunks = 0
    private var completedEntries = 0
    private var totalBytes: Int64 = 0
    public private(set) var result = FileTransferPullResult()
    public var bytesReceived: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return target.bytesReceived
    }

    public init(
        local: FTPairingEndpointIdentity,
        meta: FileTransferClipMeta,
        target: FileTransferPullTarget,
        peerName: String,
        onProgress: @escaping @Sendable (FileTransferPullProgress) -> Void = { _ in }
    ) {
        self.local = local
        self.meta = meta
        self.target = target
        self.peerName = peerName
        self.onProgress = onProgress
        self.totalBytes = meta.totalBytes
    }

    public var isComplete: Bool {
        lock.lock()
        defer { lock.unlock() }
        return phase == .done
    }

    public var taskFolder: String { target.taskFolder }

    public func start() -> [FileTransferFrame] {
        let hello = ftV3Hello(mode: FileTransferProtocol.modePull, local: local, transferID: meta.clipID)
        guard let frame = try? FileTransferControl.frame(type: FileTransferFrameType.hello, hello) else {
            return []
        }
        return [frame]
    }

    /// Asks the sender to stop and finishes the session as cancelled.
    public func requestCancel() -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        guard phase != .done else { return [] }
        phase = .done
        target.cancel()
        result.cancelled = true
        result.reason = "cancelled"
        result.message = "The download was cancelled."
        result.peerName = peerName
        result.taskFolder = target.taskFolder
        result.bytesReceived = target.bytesReceived
        return [(try? FileTransferControl.frame(type: FileTransferFrameType.cancel, FTEmptyPayload()))].compactMap { $0 }
    }

    /// Handles one frame from the sender; `nil` means the connection closed.
    public func feed(_ frame: FileTransferFrame?) -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        guard phase != .done else { return [] }
        guard let frame else {
            return failLocked("sender_disconnected", "The other device disconnected part way through the download.")
        }
        if frame.type == FileTransferFrameType.ping {
            return [(try? FileTransferControl.frame(type: FileTransferFrameType.pong, FTEmptyPayload()))].compactMap { $0 }
        }
        if frame.type == FileTransferFrameType.pong || frame.type == FileTransferFrameType.taskState {
            return []
        }
        if frame.type == FileTransferFrameType.cancel {
            target.cancel()
            phase = .done
            result.cancelled = true
            result.reason = "cancelled_by_peer"
            result.message = "The other device cancelled the download."
            result.peerName = peerName
            result.taskFolder = target.taskFolder
            result.bytesReceived = target.bytesReceived
            return []
        }
        if frame.type == FileTransferFrameType.errorFrame {
            let object = FileTransferV3JSON.object(from: frame) ?? [:]
            let reason = FileTransferMetaJSON.string(object, "reason", "peer_error")
            let message = FileTransferMetaJSON.string(object, "message", "The other device stopped the download.")
            return failLocked(reason, message)
        }

        switch phase {
        case .awaitHelloAck:
            return handleHelloAck(frame)
        case .receivingChunks:
            return handleChunkFrame(frame)
        case .awaitEntryConfirmation:
            return handleEntryAnswer(frame)
        case .done:
            return []
        }
    }

    // MARK: - Phases

    private func handleHelloAck(_ frame: FileTransferFrame) -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameType.helloAck else {
            return failLocked("unexpected_frame", "The other device sent a message this version did not expect.")
        }
        let object = FileTransferV3JSON.object(from: frame) ?? [:]
        guard FileTransferMetaJSON.bool(object, "ok", false) else {
            let reason = FileTransferMetaJSON.string(object, "reason", "hello_rejected")
            let message = FileTransferMetaJSON.string(object, "message", "The other device refused the download.")
            return failLocked(reason, message)
        }
        currentEntry = 0
        return requestNext()
    }

    private func handleChunkFrame(_ frame: FileTransferFrame) -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameType.chunkData else {
            return failLocked("unexpected_frame", "The other device sent a message this version did not expect.")
        }
        guard let chunk = try? FileTransferFrames.parseChunk(frame),
              Int(chunk.entryIndex) == currentEntry,
              Int(chunk.chunkIndex) == expectedChunk else {
            return failLocked("chunk_malformed", "A downloaded chunk could not be read.")
        }
        if let refusal = target.tryWrite(
            entryIndex: currentEntry,
            chunkIndex: Int(chunk.chunkIndex),
            data: chunk.data,
            digest: chunk.digest
        ) {
            return failLocked(refusal.reason, refusal.message)
        }
        reportProgress(currentEntry: currentEntry)
        expectedChunk += 1
        remainingChunks -= 1
        if remainingChunks > 0 {
            return []
        }
        return requestNext()
    }

    private func handleEntryAnswer(_ frame: FileTransferFrame) -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameType.entryComplete else {
            return failLocked("unexpected_frame", "The other device sent a message this version did not expect.")
        }
        let object = FileTransferV3JSON.object(from: frame) ?? [:]
        guard FileTransferMetaJSON.bool(object, "ok", false) else {
            let reason = FileTransferMetaJSON.string(object, "reason", "entry_rejected")
            let message = FileTransferMetaJSON.string(object, "message", "The other device could not confirm this file.")
            return failLocked(reason, message)
        }
        let senderDigest = FileTransferMetaJSON.string(object, "sha256", "")
        if let refusal = target.tryCommit(entryIndex: currentEntry, senderDigest: senderDigest) {
            return failLocked(refusal.reason, refusal.message)
        }
        completedEntries += 1
        reportProgress(currentEntry: currentEntry)
        currentEntry += 1
        if currentEntry >= meta.files.count {
            return finish()
        }
        return requestNext()
    }

    /// Asks for the next missing range, or for whole-file verification when this entry has all chunks.
    private func requestNext() -> [FileTransferFrame] {
        guard currentEntry < meta.files.count else {
            return finish()
        }
        let missing = target.missingChunks(currentEntry)
        if missing.isEmpty {
            phase = .awaitEntryConfirmation
            let request = FTPullVerifyRequest(entry: currentEntry, verify: true)
            guard let frame = try? FileTransferV3JSON.frame(type: FileTransferFrameType.entryComplete, request) else {
                return failLocked("request_failed", "Paxclip could not ask the sender to confirm the file.")
            }
            return [frame]
        }
        let from = missing[0]
        var count = 0
        while count < missing.count, count < FileTransferProtocol.pullRequestMaximumChunks, missing[count] == from + count {
            count += 1
        }
        expectedChunk = from
        remainingChunks = count
        phase = .receivingChunks
        let request = FTPullChunkRequest(
            transferID: meta.clipID,
            entryIndex: currentEntry,
            fromChunk: from,
            count: count
        )
        guard let frame = try? FileTransferV3JSON.frame(type: FileTransferFrameType.chunkRequest, request) else {
            return failLocked("request_failed", "Paxclip could not request the next part of the file.")
        }
        return [frame]
    }

    private func finish() -> [FileTransferFrame] {
        switch target.tryFinish() {
        case .success(let paths):
            phase = .done
            result.succeeded = true
            result.cachedPaths = paths
            result.bytesReceived = target.bytesReceived
            result.peerName = peerName
            result.taskFolder = target.taskFolder
            reportProgress(currentEntry: meta.files.count - 1)
            if meta.operation == FileTransferClipMeta.operationCut {
                var entries: [FTCutConfirmEntry] = []
                for index in meta.files.indices {
                    guard index < paths.count,
                          let hashed = try? FileTransferHashing.hashFileHex(URL(fileURLWithPath: paths[index])) else {
                        let refusal = FTClipCutConfirm(
                            clipID: meta.clipID,
                            confirmed: false,
                            reason: "commit_failed",
                            message: "Paxclip could not verify the stored file for the Cut receipt."
                        )
                        return (try? FileTransferV3JSON.frame(type: FileTransferFrameType.clipCutConfirm, refusal)).map { [$0] } ?? []
                    }
                    entries.append(FTCutConfirmEntry(entryIndex: index, sha256: hashed.digest, size: hashed.bytesRead))
                }
                let confirmation = FTClipCutConfirm(clipID: meta.clipID, confirmed: true, entries: entries)
                if let frame = try? FileTransferV3JSON.frame(type: FileTransferFrameType.clipCutConfirm, confirmation) {
                    return [frame]
                }
            }
            return []
        case .failure(let refusal):
            return failLocked(refusal.reason, refusal.message)
        }
    }

    private func failLocked(_ reason: String, _ message: String) -> [FileTransferFrame] {
        phase = .done
        target.fail(reason, message)
        result.succeeded = false
        result.cancelled = false
        result.reason = reason
        result.message = message
        result.bytesReceived = target.bytesReceived
        result.peerName = peerName
        result.taskFolder = target.taskFolder
        return []
    }

    private func reportProgress(currentEntry: Int) {
        var progress = FileTransferPullProgress()
        progress.totalBytes = totalBytes
        progress.totalEntries = meta.totalFiles
        progress.bytesReceived = target.bytesReceived
        progress.entriesCompleted = completedEntries
        if currentEntry >= 0, currentEntry < meta.files.count {
            progress.currentEntry = meta.files[currentEntry].relativeName
        }
        onProgress(progress)
    }
}
