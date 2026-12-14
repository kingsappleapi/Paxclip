import Foundation

public struct FileTransferTransferResult: Sendable, Equatable {
    public var succeeded: Bool
    public var reason: String
    public var message: String
    public var state: FileTransferTaskState
    public var publishedPaths: [String]

    public init(
        succeeded: Bool = false,
        reason: String = "",
        message: String = "",
        state: FileTransferTaskState = .created,
        publishedPaths: [String] = []
    ) {
        self.succeeded = succeeded
        self.reason = reason
        self.message = message
        self.state = state
        self.publishedPaths = publishedPaths
    }

    public static func failure(_ reason: String, _ message: String) -> FileTransferTransferResult {
        FileTransferTransferResult(reason: reason, message: message, state: .failed)
    }
}

/// Sender side of a `file-transfer/1` push. Chunk bytes are supplied by a
/// closure so the protocol state machine can be tested without touching disk.
public final class FileTransferSenderSession {
    private enum Phase { case awaitHelloAck, awaitManifestResult, sending, done }

    private let local: FTPairingEndpointIdentity
    private let manifest: FileTransferManifest
    private let chunkProvider: (Int, Int) throws -> Data
    private var phase: Phase = .awaitHelloAck
    private var received: [Int: Set<Int>] = [:]
    private var entryIndex = 0
    private var chunkIndex = 0
    private var awaitingEntryComplete = false

    public private(set) var state: FileTransferTaskState = .created
    public private(set) var result = FileTransferTransferResult()

    public init(
        local: FTPairingEndpointIdentity,
        manifest: FileTransferManifest,
        chunkProvider: @escaping (Int, Int) throws -> Data
    ) {
        self.local = local
        self.manifest = manifest
        self.chunkProvider = chunkProvider
    }

    public var isComplete: Bool { phase == .done }

    public func start() throws -> [FileTransferFrame] {
        let hello = FTHello(
            mode: "transfer",
            deviceID: local.deviceID,
            deviceName: local.name,
            transferID: manifest.transferID
        )
        return [try FileTransferControl.frame(type: FileTransferFrameType.hello, hello)]
    }

    /// Produces the next outbound frame while the sender is pushing chunks.
    /// Returns an empty array when it is waiting for a peer acknowledgement.
    public func pump() throws -> [FileTransferFrame] {
        guard phase == .sending, !awaitingEntryComplete else { return [] }
        while entryIndex < manifest.entries.count {
            let entry = manifest.entries[entryIndex]
            let count = manifest.chunkCount(for: entry)
            while chunkIndex < count, received[entryIndex]?.contains(chunkIndex) == true {
                chunkIndex += 1
            }
            if chunkIndex < count {
                let data = try chunkProvider(entryIndex, chunkIndex)
                let digest = FileTransferHashing.sha256(data)
                let frame = try FileTransferFrames.makeChunk(
                    entryIndex: Int32(entryIndex), chunkIndex: Int32(chunkIndex),
                    digest: digest, data: data, length: data.count
                )
                chunkIndex += 1
                return [frame]
            }
            awaitingEntryComplete = true
            let complete = FTEntryComplete(entry: entryIndex, ok: true)
            return [try FileTransferControl.frame(type: FileTransferFrameType.entryComplete, complete)]
        }
        return []
    }

    public func feed(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        switch phase {
        case .awaitHelloAck:
            return try handleHelloAck(frame)
        case .awaitManifestResult:
            return try handleManifestResult(frame)
        case .sending:
            return try handleTransferFrame(frame)
        case .done:
            return []
        }
    }

    private func handleHelloAck(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameType.helloAck else {
            return fail("unexpected_frame", "The other device did not acknowledge the greeting.")
        }
        let ack = try FileTransferControl.decode(FTHelloAck.self, from: frame)
        guard ack.ok else {
            return fail(ack.reason ?? "pair_required", ack.message ?? "The other device refused the transfer.")
        }
        guard ack.mode == "transfer" else {
            return fail("pairing_unsupported", "The other device is not ready to receive files.")
        }
        state = .manifestSent
        phase = .awaitManifestResult
        return [FileTransferFrame(
            type: FileTransferFrameType.manifest,
            payload: Data(try manifest.toJSON().utf8)
        )]
    }

    private func handleManifestResult(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameType.manifestResult else {
            return fail("unexpected_frame", "The other device did not answer the manifest.")
        }
        let answer = try FileTransferControl.decode(FTManifestResult.self, from: frame)
        guard answer.accepted else {
            return fail(answer.reason ?? "manifest_invalid", answer.message ?? "The file list was refused.")
        }
        for item in answer.received {
            guard item.entry >= 0, item.entry < manifest.entries.count else { continue }
            received[item.entry] = Set(item.chunks.map { Int($0) })
        }
        state = .accepted
        phase = .sending
        return try pump()
    }

    private func handleTransferFrame(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        switch frame.type {
        case FileTransferFrameType.chunkResult:
            let ack = try FileTransferControl.decode(FTChunkResult.self, from: frame)
            guard ack.ok else {
                return fail(ack.reason ?? "chunk_digest_mismatch", ack.message ?? "A file chunk was rejected.")
            }
            return try pump()
        case FileTransferFrameType.entryComplete:
            let ack = try FileTransferControl.decode(FTEntryComplete.self, from: frame)
            guard ack.ok else {
                return fail(ack.reason ?? "file_digest_mismatch", ack.message ?? "A file failed its checksum.")
            }
            awaitingEntryComplete = false
            entryIndex += 1
            chunkIndex = 0
            return try pump()
        case FileTransferFrameType.taskState:
            let update = try FileTransferControl.decode(FTTaskState.self, from: frame)
            guard let next = FileTransferTaskState.parse(update.state) else { return [] }
            if next == .completed || next == .clipboardReady {
                state = next
                phase = .done
                result = FileTransferTransferResult(succeeded: true, state: next)
            } else if next == .failed || next == .cancelled || next == .expired {
                return fail(update.reason ?? "transfer_failed", update.message ?? "The transfer did not finish.")
            }
            return []
        case FileTransferFrameType.errorFrame:
            let error = try FileTransferControl.decode(FTErrorFrame.self, from: frame)
            return fail(error.reason, error.message)
        case FileTransferFrameType.cancel:
            state = .cancelled
            phase = .done
            result = FileTransferTransferResult(reason: "cancelled", message: "The transfer was cancelled.", state: .cancelled)
            return []
        default:
            return fail("unexpected_frame", "The other device sent an unexpected transfer frame.")
        }
    }

    private func fail(_ reason: String, _ message: String) -> [FileTransferFrame] {
        state = .failed
        phase = .done
        result = .failure(reason, message)
        return [try? FileTransferControl.frame(
            type: FileTransferFrameType.errorFrame, FTErrorFrame(reason: reason, message: message)
        )].compactMap { $0 }
    }
}

/// Receiver side of a `file-transfer/1` push. All filesystem effects are
/// injected as closures so the handshake can be exercised in memory.
public final class FileTransferReceiverSession {
    private enum Phase { case awaitManifest, receiving, done }

    private let local: FTPairingEndpointIdentity
    private let limits: FileTransferLimits
    private let prepare: (FileTransferManifest) throws -> [Int: Set<Int>]
    private let writeChunk: (Int, Int, Data) throws -> Void
    private let verifyEntry: (Int) throws -> Bool
    private let commit: (FileTransferManifest) throws -> [String]

    private var phase: Phase = .awaitManifest
    public private(set) var manifest: FileTransferManifest?
    private var completedEntries: Set<Int> = []
    private var receivedChunks: [Int: Set<Int>] = [:]

    public private(set) var state: FileTransferTaskState = .created
    public private(set) var result = FileTransferTransferResult()

    public init(
        local: FTPairingEndpointIdentity,
        limits: FileTransferLimits = FileTransferLimits(),
        prepare: @escaping (FileTransferManifest) throws -> [Int: Set<Int>] = { _ in [:] },
        writeChunk: @escaping (Int, Int, Data) throws -> Void,
        verifyEntry: @escaping (Int) throws -> Bool,
        commit: @escaping (FileTransferManifest) throws -> [String]
    ) {
        self.local = local
        self.limits = limits
        self.prepare = prepare
        self.writeChunk = writeChunk
        self.verifyEntry = verifyEntry
        self.commit = commit
    }

    public var isComplete: Bool { phase == .done }

    public func feed(_ frame: FileTransferFrame, peerPin: String? = nil) throws -> [FileTransferFrame] {
        switch phase {
        case .awaitManifest:
            if frame.type == FileTransferFrameType.hello {
                return try handleHello(frame, peerPin: peerPin)
            }
            return try handleManifest(frame)
        case .receiving:
            return try handleTransferFrame(frame)
        case .done:
            return []
        }
    }

    private func handleHello(_ frame: FileTransferFrame, peerPin: String?) throws -> [FileTransferFrame] {
        let hello = try FileTransferControl.decode(FTHello.self, from: frame)
        guard hello.mode == "transfer" else {
            return refuse("pairing_unsupported", "The connecting device requested an unsupported mode.")
        }
        if let peerPin, !hello.deviceID.isEmpty,
           hello.deviceID.caseInsensitiveCompare(FileTransferCertificate.deviceID(forPin: peerPin)) != .orderedSame {
            return refuse("device_mismatch", "The sender's identity does not match its certificate.")
        }
        let ack = FTHelloAck(mode: "transfer", ok: true, deviceID: local.deviceID, deviceName: local.name)
        return [try FileTransferControl.frame(type: FileTransferFrameType.helloAck, ack)]
    }

    private func handleManifest(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameType.manifest else {
            return refuse("manifest_missing", "The sender did not provide a file list.")
        }
        let parsed: FileTransferManifest
        do {
            parsed = try FileTransferManifest.parse(frame.payloadText)
        } catch let error as FileTransferProtocolError {
            return refuse("manifest_invalid", "The file list was unreadable: \(error.reason)")
        }
        if let failure = parsed.validate(limits: limits, allowExpired: false) {
            return refuse(failure.reason, failure.message)
        }
        self.manifest = parsed
        let already: [Int: Set<Int>]
        do {
            already = try prepare(parsed)
        } catch let error as FileTransferProtocolError {
            return refuse(error.reason, "The receiving cache could not be prepared.")
        }
        receivedChunks = already
        state = .accepted
        phase = .receiving

        let resume = already.map { FTReceivedEntry(entry: $0.key, chunks: $0.value.sorted().map(Int64.init)) }
            .sorted { $0.entry < $1.entry }
        let answer = FTManifestResult(accepted: true, transferID: parsed.transferID, received: resume)
        let acceptedState = FTTaskState(transferID: parsed.transferID, state: .accepted)
        return [
            try FileTransferControl.frame(type: FileTransferFrameType.manifestResult, answer),
            try FileTransferControl.frame(type: FileTransferFrameType.taskState, acceptedState)
        ]
    }

    private func handleTransferFrame(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        guard let manifest else { return refuse("manifest_missing", "No file list was received.") }
        switch frame.type {
        case FileTransferFrameType.chunkData:
            let chunk = try FileTransferFrames.parseChunk(frame)
            guard chunk.entryIndex >= 0, chunk.entryIndex < Int32(manifest.entries.count),
                  chunk.chunkIndex >= 0, chunk.data.count == chunk.length else {
                return chunkFailure("chunk_malformed", "A file chunk was malformed.", transferID: manifest.transferID)
            }
            guard FileTransferHashing.constantTimeEquals(
                FileTransferHashing.sha256(chunk.data), chunk.digest
            ) else {
                return chunkFailure("chunk_digest_mismatch", "A file chunk failed its integrity check.", transferID: manifest.transferID)
            }
            do {
                try writeChunk(Int(chunk.entryIndex), Int(chunk.chunkIndex), chunk.data)
            } catch {
                return chunkFailure("cache_write_failed", "The received chunk could not be written.", transferID: manifest.transferID)
            }
            receivedChunks[Int(chunk.entryIndex), default: []].insert(Int(chunk.chunkIndex))
            let ack = FTChunkResult(entry: Int(chunk.entryIndex), chunk: Int(chunk.chunkIndex), ok: true)
            return [try FileTransferControl.frame(type: FileTransferFrameType.chunkResult, ack)]

        case FileTransferFrameType.entryComplete:
            let notice = try FileTransferControl.decode(FTEntryComplete.self, from: frame)
            guard notice.entry >= 0, notice.entry < manifest.entries.count else {
                return refuse("entry_malformed", "The sender ended an unknown file.")
            }
            let verified = (try? verifyEntry(notice.entry)) ?? false
            guard verified else {
                let failed = FTEntryComplete(entry: notice.entry, ok: false, reason: "file_digest_mismatch")
                let state = FTTaskState(transferID: manifest.transferID, state: .failed, reason: "file_digest_mismatch")
                return [
                    try FileTransferControl.frame(type: FileTransferFrameType.entryComplete, failed),
                    try FileTransferControl.frame(type: FileTransferFrameType.taskState, state)
                ]
            }
            completedEntries.insert(notice.entry)
            let ok = FTEntryComplete(entry: notice.entry, ok: true)
            var frames: [FileTransferFrame] = [try FileTransferControl.frame(type: FileTransferFrameType.entryComplete, ok)]
            if completedEntries.count == manifest.entries.count {
                frames.append(try FileTransferControl.frame(
                    type: FileTransferFrameType.taskState,
                    FTTaskState(transferID: manifest.transferID, state: .verifying)
                ))
                let paths = (try? commit(manifest)) ?? []
                state = .clipboardReady
                phase = .done
                result = FileTransferTransferResult(succeeded: true, state: .clipboardReady, publishedPaths: paths)
                frames.append(try FileTransferControl.frame(
                    type: FileTransferFrameType.taskState,
                    FTTaskState(transferID: manifest.transferID, state: .completed)
                ))
            }
            return frames

        case FileTransferFrameType.cancel:
            state = .cancelled
            phase = .done
            result = FileTransferTransferResult(reason: "cancelled", message: "The transfer was cancelled.", state: .cancelled)
            return []

        default:
            return refuse("unexpected_frame", "The sender sent an unexpected transfer frame.")
        }
    }

    private func chunkFailure(_ reason: String, _ message: String, transferID: String) -> [FileTransferFrame] {
        state = .failed
        phase = .done
        result = .failure(reason, message)
        let ack = FTChunkResult(entry: 0, chunk: 0, ok: false, reason: reason, message: message)
        let failed = FTTaskState(transferID: transferID, state: .failed, reason: reason, message: message)
        return [try? FileTransferControl.frame(type: FileTransferFrameType.chunkResult, ack),
                try? FileTransferControl.frame(type: FileTransferFrameType.taskState, failed)].compactMap { $0 }
    }

    private func refuse(_ reason: String, _ message: String) -> [FileTransferFrame] {
        state = .failed
        phase = .done
        result = .failure(reason, message)
        return [try? FileTransferControl.frame(
            type: FileTransferFrameType.errorFrame, FTErrorFrame(reason: reason, message: message)
        )].compactMap { $0 }
    }
}
