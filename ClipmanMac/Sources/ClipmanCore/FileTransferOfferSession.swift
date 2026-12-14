import CryptoKit
import Foundation

/// What the receiver's dialog shows and answers for one inbound offer.
public struct FileTransferOfferRequestContext: Sendable, Equatable {
    public var transferID: String
    public var deviceID: String
    public var deviceName: String
    public var address: String
    public var certificatePin: String
    public var isPaired: Bool
    public var offer: FileTransferOffer

    /// First eight characters of the pin; the dialog labels the full name as sender-reported.
    public var pinHint: String { String(certificatePin.prefix(8)) }

    public init(
        transferID: String,
        deviceID: String,
        deviceName: String,
        address: String,
        certificatePin: String,
        isPaired: Bool,
        offer: FileTransferOffer
    ) {
        self.transferID = transferID
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.address = address
        self.certificatePin = certificatePin
        self.isPaired = isPaired
        self.offer = offer
    }
}

public enum FileTransferOfferAnswer: Sendable, Equatable {
    case save(destinationDirectory: String, openFolder: Bool)
    case decline(reason: String)

    public static let userDeclined = FileTransferOfferAnswer.decline(reason: "user_declined")
}

/// Sender side of `file-transfer/2`: greet, offer, wait for Save, then stream the windows and the
/// chunks they declare. Nothing is read from the sources until the receiver answered `accepted`,
/// so the pre-Save byte counter stays at zero (ADR-002).
public final class FileTransferOfferSenderSession: @unchecked Sendable {
    private enum Phase {
        case awaitHelloAck
        case awaitOfferResult
        case windowManifest
        case awaitWindowAck
        case sending
        /// `MANIFEST_END` is out; only the receiver's terminal `TASK_STATE` remains.
        case awaitTaskState
        case done
    }

    private let local: FTPairingEndpointIdentity
    private let plan: FileTransferStreamPlan
    private let chunkProvider: @Sendable (Int, Int) throws -> Data
    private let now: @Sendable () -> Int64
    private let lock = NSLock()

    private var phase: Phase = .awaitHelloAck
    private var windowIndex = 0
    private var cursor = 0
    private var nextChunkIndex = 0
    private var awaitingEntryComplete = false
    private var alreadyPresent: [Int: Set<Int>] = [:]
    private var hashers: [Int: SHA256] = [:]

    public private(set) var state: FileTransferTaskState = .created
    public private(set) var result = FileTransferTransferResult()
    /// Bytes handed to the transport. Zero until the offer is accepted.
    public private(set) var bytesSent: Int64 = 0

    public init(
        local: FTPairingEndpointIdentity,
        plan: FileTransferStreamPlan,
        chunkProvider: @escaping @Sendable (Int, Int) throws -> Data,
        now: @escaping @Sendable () -> Int64 = FileTransferProtocol.nowUnixMs
    ) {
        self.local = local
        self.plan = plan
        self.chunkProvider = chunkProvider
        self.now = now
    }

    public var offer: FileTransferOffer { plan.offer }
    public var isComplete: Bool { phase == .done }

    /// True once the 120-second window for the receiver's answer has elapsed.
    public func offerWaitExpired(now nowUnixMs: Int64? = nil) -> Bool {
        let current = nowUnixMs ?? now()
        return current > plan.offer.createdUnixMs + FileTransferProtocol.offerWaitMilliseconds
    }

    public func start() throws -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        let hello = FTHello(
            mode: FileTransferProtocol.modeOffer,
            deviceID: local.deviceID,
            deviceName: local.name,
            transferID: plan.offer.transferID,
            protocolID: FileTransferProtocol.protocolIDV2
        )
        return [try FileTransferControl.frame(type: FileTransferFrameType.hello, hello)]
    }

    public func feed(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        // Keep-alive must work in every phase, including the 120-second wait for the
        // receiver's answer (ADR-009).
        if frame.type == FileTransferFrameType.ping {
            return [try pong()]
        }
        // Keep-alive traffic from the peer never changes the phase machine.
        if frame.type == FileTransferFrameType.pong {
            return []
        }
        // A cancel from the peer terminates the session immediately, regardless of phase.
        if frame.type == FileTransferFrameType.cancel {
            state = .cancelled
            phase = .done
            result = FileTransferTransferResult(reason: "cancelled", message: "The transfer was cancelled.", state: .cancelled)
            return []
        }
        switch phase {
        case .awaitHelloAck:
            return try handleHelloAck(frame)
        case .awaitOfferResult:
            return try handleOfferResult(frame)
        case .awaitWindowAck:
            return try handleWindowAck(frame)
        case .sending, .awaitTaskState:
            return try handleTransferFrame(frame)
        case .windowManifest, .done:
            return []
        }
    }

    /// Produces the next outbound frame. Returns an empty array while waiting for a peer frame.
    public func pump() throws -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        return try pumpLocked()
    }

    /// `pump()` without taking the lock: every in-session caller already holds it (`NSLock`
    /// is not re-entrant, so routing through the public method would deadlock).
    private func pumpLocked() throws -> [FileTransferFrame] {
        switch phase {
        case .windowManifest:
            guard windowIndex < plan.windows.count else { return [] }
            let window = plan.windows[windowIndex]
            phase = .awaitWindowAck
            let json = try FileTransferManifestWindow.make(window: window.window, entries: window.entries).toJSON()
            return [FileTransferFrame(type: FileTransferFrameTypeV2.manifestPart, payload: Data(json.utf8))]
        case .sending:
            return try pumpSendingLocked()
        default:
            return []
        }
    }

    // MARK: - Handlers

    private func handleHelloAck(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameType.helloAck else {
            return fail("unexpected_frame", "The other device did not acknowledge the greeting.")
        }
        let ack = try FileTransferControl.decode(FTHelloAck.self, from: frame)
        guard ack.ok else {
            return fail(ack.reason ?? "pair_required", ack.message ?? "The other device refused the direct send.")
        }
        guard let capabilities = ack.capabilities,
              capabilities.contains(FileTransferProtocol.capabilityOffer) else {
            return fail("direct_send_unsupported", "The other device does not support direct send.")
        }
        state = .offered
        phase = .awaitOfferResult
        let payload = Data(try plan.offer.toJSON().utf8)
        guard payload.count <= FileTransferProtocol.maximumControlBytes else {
            return fail("control_too_large", "The offer exceeded the control-frame limit.")
        }
        return [FileTransferFrame(type: FileTransferFrameTypeV2.offer, payload: payload)]
    }

    private func handleOfferResult(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameTypeV2.offerResult else {
            return fail("unexpected_frame", "The other device did not answer the offer.")
        }
        let answer = try FileTransferControl.decode(FTOfferResult.self, from: frame)
        guard answer.accepted else {
            if (answer.reason ?? "") == "user_declined" {
                state = .declined
                phase = .done
                result = .failure("user_declined", answer.message ?? "The other device declined the offer.")
                return []
            }
            return fail(answer.reason ?? "offer_refused", answer.message ?? "The other device refused the offer.")
        }
        state = .accepted
        phase = .windowManifest
        return try pumpLocked()
    }

    private func handleWindowAck(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameTypeV2.manifestWindowAck else {
            return fail("unexpected_frame", "The other device did not acknowledge the manifest window.")
        }
        let ack = try FileTransferControl.decode(FTManifestWindowAck.self, from: frame)
        guard windowIndex < plan.windows.count, ack.window == plan.windows[windowIndex].window else {
            return fail("window_mismatch", "The other device acknowledged the wrong manifest window.")
        }
        for item in ack.received {
            guard item.entry >= 0, item.entry < plan.entries.count else { continue }
            alreadyPresent[item.entry] = Set(item.chunks.map(Int.init))
        }
        phase = .sending
        return try pumpLocked()
    }

    private func handleTransferFrame(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        switch frame.type {
        case FileTransferFrameType.chunkResult:
            let ack = try FileTransferControl.decode(FTChunkResult.self, from: frame)
            guard ack.ok else {
                return fail(ack.reason ?? "chunk_digest_mismatch", ack.message ?? "A file chunk was rejected.")
            }
            return try pumpLocked()
        case FileTransferFrameType.entryComplete:
            let notice = try FileTransferControl.decode(FTEntryComplete.self, from: frame)
            guard notice.ok else {
                return fail(notice.reason ?? "file_digest_mismatch", notice.message ?? "A file failed its integrity check.")
            }
            awaitingEntryComplete = false
            cursor += 1
            nextChunkIndex = 0
            return try pumpLocked()
        case FileTransferFrameType.taskState:
            let update = try FileTransferControl.decode(FTTaskState.self, from: frame)
            guard let next = FileTransferTaskState.parse(update.state) else { return [] }
            if next == .completed {
                state = .completed
                phase = .done
                result = FileTransferTransferResult(succeeded: true, state: .completed)
            } else if next == .failed || next == .cancelled || next == .expired || next == .declined {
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
        case FileTransferFrameType.ping:
            return [try pong()]
        default:
            return fail("unexpected_frame", "The other device sent an unexpected transfer frame.")
        }
    }

    // MARK: - Sending

    private func pumpSendingLocked() throws -> [FileTransferFrame] {
        // A repeated pump must not seal the same file twice: wait for `ENTRY_COMPLETE` to be
        // acknowledged before the next file can start.
        if awaitingEntryComplete { return [] }
        guard windowIndex < plan.windows.count else { return try finishStreamingLocked() }
        let window = plan.windows[windowIndex]
        while cursor < window.entries.count {
            let entry = window.entries[cursor]
            guard !entry.isDirectory else {
                cursor += 1
                continue
            }
            let total = Self.chunkCount(for: entry, chunkSize: plan.offer.chunkSize)
            while nextChunkIndex < total {
                if alreadyPresent[entry.index]?.contains(nextChunkIndex) == true {
                    nextChunkIndex += 1
                    continue
                }
                try checkSourceLocked(entry: entry)
                let data = try chunkProvider(entry.index, nextChunkIndex)
                let digest = FileTransferHashing.sha256(data)
                if hashers[entry.index] == nil { hashers[entry.index] = SHA256() }
                hashers[entry.index]?.update(data: data)
                let frame = try FileTransferFrames.makeChunk(
                    entryIndex: Int32(entry.index),
                    chunkIndex: Int32(nextChunkIndex),
                    digest: digest,
                    data: data,
                    length: data.count
                )
                bytesSent += Int64(data.count)
                nextChunkIndex += 1
                return [frame]
            }
            // Every chunk is out; seal the file with the rolling digest before moving on.
            guard let hasher = hashers[entry.index] else {
                return fail("chunks_missing", "A file finished before any of its data was sent.")
            }
            let hexDigest = FileTransferProtocol.hex(Array(hasher.finalize()))
            hashers.removeValue(forKey: entry.index)
            let complete = FTEntryComplete(
                entry: entry.index, ok: true,
                sha256: hexDigest, size: entry.size, modifiedUnix: entry.modifiedUnix
            )
            awaitingEntryComplete = true
            return [try FileTransferControl.frame(type: FileTransferFrameType.entryComplete, complete)]
        }
        windowIndex += 1
        cursor = 0
        nextChunkIndex = 0
        if windowIndex < plan.windows.count {
            phase = .windowManifest
            return try pumpLocked()
        }
        return try finishStreamingLocked()
    }

    private func finishStreamingLocked() throws -> [FileTransferFrame] {
        guard phase != .done, phase != .awaitTaskState else { return [] }
        phase = .awaitTaskState
        state = .verifying
        let end = plan.manifestEnd
        return [FileTransferFrame(type: FileTransferFrameTypeV2.manifestEnd, payload: Data(try end.toJSON().utf8))]
    }

    private func checkSourceLocked(entry: FileTransferManifestEntry) throws {
        guard let source = plan.sources[entry.index] else { return }
        let values = try? FileManager.default.attributesOfItem(atPath: source.path)
        if let size = (values?[.size] as? NSNumber)?.int64Value, size != entry.size {
            throw FileTransferProtocolError("source_changed")
        }
        if entry.modifiedUnix > 0,
           let date = values?[.modificationDate] as? Date,
           Int64(date.timeIntervalSince1970) != entry.modifiedUnix {
            throw FileTransferProtocolError("source_changed")
        }
    }

    private func pong() throws -> FileTransferFrame {
        try FileTransferControl.frame(type: FileTransferFrameType.pong, FTEmptyPayload())
    }

    private func fail(_ reason: String, _ message: String) -> [FileTransferFrame] {
        state = .failed
        phase = .done
        result = .failure(reason, message)
        return [try? FileTransferControl.frame(
            type: FileTransferFrameType.errorFrame, FTErrorFrame(reason: reason, message: message)
        )].compactMap { $0 }
    }

    private static func chunkCount(for entry: FileTransferManifestEntry, chunkSize: Int) -> Int {
        guard !entry.isDirectory else { return 0 }
        let size = max(Int64(0), entry.size)
        if size == 0 { return 1 }
        let width = Int64(max(1, chunkSize))
        return Int((size + width - 1) / width)
    }
}

/// Receiver side of `file-transfer/2`. The dialog runs outside this type through
/// `onPresentOffer`; the app answers with `resolveOffer`. Disk writes start only after an
/// accepted answer, and a `MANIFEST_WINDOW_ACK` reports the chunks already on disk so a resumed
/// transfer skips them.
public final class FileTransferOfferReceiverSession: @unchecked Sendable {
    private enum Phase {
        case awaitHello
        case awaitOffer
        case awaitDecision
        case receiving
        case done
    }

    private let local: FTPairingEndpointIdentity
    private let limits: FileTransferLimits
    private let peerAddress: String
    private let trustLookup: @Sendable (String) -> Bool
    private let lock = NSLock()

    private var phase: Phase = .awaitHello
    private var expectedWindow = 0
    private var expectedWindowEntriesCount = 0
    private var seenPaths = Set<String>()
    private var writer: FileTransferDirectWriter?
    private var openFolderAfterCompletion = false
    private var destinationDirectory = ""

    public private(set) var state: FileTransferTaskState = .created
    public private(set) var result = FileTransferTransferResult()
    public private(set) var offer: FileTransferOffer?

    /// Presents a valid offer and stores the app's answer. The queue/dialog layer owns expiry;
    /// `expireOffer()` is the synchronous fallback.
    public var onPresentOffer: (@Sendable (FileTransferOfferRequestContext, @escaping @Sendable (FileTransferOfferAnswer?) -> Void) -> Void)?
    /// Called once with the terminal result so the service can close its activity row.
    public var onFinished: (@Sendable (FileTransferTransferResult) -> Void)?
    /// Set after a successful save-and-open answer, so the app reveals the folder exactly once.
    public private(set) var shouldOpenFolder = false
    public var publishedRoot: String { writer?.rootPath ?? "" }
    /// Parts left behind by a failed or cancelled save; the service records these so they can be
    /// swept after the retention window (ADR-006).
    public var abandonedPartPaths: [String] { writer?.abandonedPartPaths() ?? [] }

    public init(
        local: FTPairingEndpointIdentity,
        limits: FileTransferLimits = FileTransferLimits.limitsV2(),
        peerAddress: String = "",
        trustLookup: @escaping @Sendable (String) -> Bool = { _ in false }
    ) {
        self.local = local
        self.limits = limits
        self.peerAddress = peerAddress
        self.trustLookup = trustLookup
    }

    public var isComplete: Bool { phase == .done }

    public func feed(_ frame: FileTransferFrame, peerPin: String? = nil) throws -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        if frame.type == FileTransferFrameType.ping {
            guard phase != .done else { return [] }
            return [try pong()]
        }
        // A peer's keep-alive answer is not part of the offer state machine.
        if frame.type == FileTransferFrameType.pong {
            return []
        }
        switch phase {
        case .awaitHello:
            return try handleHello(frame, peerPin: peerPin)
        case .awaitOffer:
            return try handleOffer(frame, peerPin: peerPin)
        case .awaitDecision:
            return []
        case .receiving:
            return try handleTransferFrame(frame)
        case .done:
            return []
        }
    }

    /// Answers the pending offer. A decline leaves the disk untouched; a save creates the writer
    /// and the landing folder before any manifest arrives.
    public func resolveOffer(_ answer: FileTransferOfferAnswer?, peerPin: String? = nil) throws -> [FileTransferFrame] {
        lock.lock()
        defer { lock.unlock() }
        guard phase == .awaitDecision else { return [] }

        switch answer {
        case .save(let destination, let open):
            do {
                try prepareWriter(destination: destination, open: open)
            } catch let error as FileTransferProtocolError {
                state = .failed
                phase = .done
                result = .failure(error.reason, error.reason)
                let refusal = FTOfferResult(accepted: false, reason: error.reason, message: error.reason)
                let frame = try FileTransferControl.frame(type: FileTransferFrameTypeV2.offerResult, refusal)
                onFinished?(self.result)
                return [frame]
            }
            state = .accepted
            phase = .receiving
            let accepted = FTOfferResult(accepted: true)
            return [try FileTransferControl.frame(type: FileTransferFrameTypeV2.offerResult, accepted)]
        case .decline, nil:
            let declineReason: String
            if case .decline(let reason) = answer {
                declineReason = reason
            } else {
                declineReason = "user_declined"
            }
            let terminal: FileTransferTaskState
            switch declineReason {
            case "user_declined": terminal = .declined
            case "offer_expired": terminal = .expired
            default: terminal = .failed
            }
            state = terminal
            phase = .done
            result = FileTransferTransferResult(
                reason: declineReason, message: "The offer was not accepted.", state: terminal
            )
            let refusal = FTOfferResult(accepted: false, reason: declineReason, message: result.message)
            let frame = try FileTransferControl.frame(type: FileTransferFrameTypeV2.offerResult, refusal)
            onFinished?(self.result)
            return [frame]
        }
    }

    /// Queue-driven expiry: close the dialog and answer `offer_expired`.
    public func expireOffer() throws -> [FileTransferFrame] {
        try resolveOffer(.decline(reason: "offer_expired"))
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelLocked()
    }

    /// `cancel()` without taking the lock; `feed` already holds it.
    private func cancelLocked() {
        guard phase != .done else { return }
        phase = .done
        state = .cancelled
        writer?.cancel()
        result = FileTransferTransferResult(reason: "cancelled", message: "The transfer was cancelled.", state: .cancelled)
        onFinished?(result)
    }

    // MARK: - Handlers

    private func handleHello(_ frame: FileTransferFrame, peerPin: String?) throws -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameType.hello else {
            return refuse("hello_missing", "The connecting device did not identify itself.")
        }
        let hello = try FileTransferControl.decode(FTHello.self, from: frame)
        frameDeviceID = hello.deviceID
        pendingDeviceName = hello.deviceName
        guard hello.protocolID == FileTransferProtocol.protocolIDV2 else {
            return refuse("unsupported_protocol", "The connecting device used an unsupported protocol version.")
        }
        guard hello.mode == FileTransferProtocol.modeOffer else {
            return refuse("pairing_unsupported", "The connecting device requested an unsupported mode.")
        }
        if let peerPin, !hello.deviceID.isEmpty,
           hello.deviceID.caseInsensitiveCompare(FileTransferCertificate.deviceID(forPin: peerPin)) != .orderedSame {
            return refuse("device_id_mismatch", "The sender's identity does not match its certificate.")
        }
        let ack = FTHelloAck(
            mode: "transfer",
            ok: true,
            deviceID: local.deviceID,
            deviceName: local.name,
            capabilities: FileTransferProtocol.capabilitiesV2,
            protocolID: FileTransferProtocol.protocolIDV2
        )
        phase = .awaitOffer
        return [try FileTransferControl.frame(type: FileTransferFrameType.helloAck, ack)]
    }

    private func handleOffer(_ frame: FileTransferFrame, peerPin: String?) throws -> [FileTransferFrame] {
        guard frame.type == FileTransferFrameTypeV2.offer else {
            return refuse("offer_missing", "The sender did not send an offer.")
        }
        let parsed: FileTransferOffer
        do {
            parsed = try FileTransferOffer.parse(frame.payloadText)
        } catch let error as FileTransferProtocolError {
            return refuseOffer(error.reason, "The offer could not be read.")
        }
        // Space is checked after the destination is known (the writer's first disk stage); the
        // remaining ADR §3.3 order is enforced here.
        if let failure = parsed.validate(limits: limits, now: FileTransferProtocol.nowUnixMs(), availableBytes: nil) {
            return refuseOffer(failure.reason, failure.message)
        }
        offer = parsed
        let context = FileTransferOfferRequestContext(
            transferID: parsed.transferID,
            deviceID: frameDeviceID ?? "",
            deviceName: pendingDeviceName ?? "",
            address: peerAddress,
            certificatePin: peerPin ?? "",
            isPaired: trustLookup(peerPin ?? ""),
            offer: parsed
        )
        phase = .awaitDecision
        if let onPresentOffer {
            // The app answers through `resolveOffer`; this callback only carries the question.
            onPresentOffer(context) { _ in }
        }
        return []
    }

    // The greeting and offer arrive on separate frames, so remember the sender's identity here.
    private var frameDeviceID: String?
    private var pendingDeviceName: String?

    private func handleTransferFrame(_ frame: FileTransferFrame) throws -> [FileTransferFrame] {
        guard let writer else { return refuse("not_accepted", "No file list was accepted.") }
        switch frame.type {
        case FileTransferFrameTypeV2.manifestPart:
            return try handleManifestPart(frame, writer: writer)
        case FileTransferFrameType.chunkData:
            return try handleChunk(frame, writer: writer)
        case FileTransferFrameType.entryComplete:
            return try handleEntryComplete(frame, writer: writer)
        case FileTransferFrameTypeV2.manifestEnd:
            return try handleManifestEnd(frame, writer: writer)
        case FileTransferFrameType.cancel:
            cancelLocked()
            return []
        case FileTransferFrameType.errorFrame:
            let error = try FileTransferControl.decode(FTErrorFrame.self, from: frame)
            fail(error.reason, error.message)
            return []
        default:
            return refuse("unexpected_frame", "The sender sent an unexpected transfer frame.")
        }
    }

    private func handleManifestPart(_ frame: FileTransferFrame, writer: FileTransferDirectWriter) throws -> [FileTransferFrame] {
        let window = try FileTransferManifestWindow.parse(frame.payloadText)
        guard window.window == expectedWindow else {
            return refuse("window_mismatch", "A manifest window arrived out of order.")
        }
        for entry in window.entries {
            if let reason = FileTransferPathPolicy.validateRelativePath(entry.relativePath, limits: limits) {
                return refuse(reason, "The sender declared an unusable path.")
            }
            let key = entry.relativePath.lowercased()
            guard seenPaths.insert(key).inserted else {
                return refuse("duplicate_path", "The sender declared the same path twice.")
            }
            if let slash = entry.relativePath.lastIndex(of: "/") {
                let parent = String(entry.relativePath[..<slash])
                guard seenPaths.contains(parent.lowercased()) else {
                    return refuse("parent_directory_missing", "A file arrived before its folder was declared.")
                }
            }
        }
        let windowStart = expectedWindowEntriesCount
        writer.appendEntries(window.entries)
        let resume = try writer.prepareResume(indexes: window.entries.indices.map { windowStart + $0 })
        expectedWindow += 1
        expectedWindowEntriesCount += window.entries.count
        let received = window.entries.enumerated().compactMap { offset, entry -> FTReceivedEntry? in
            guard !entry.isDirectory, let chunks = resume[windowStart + offset], !chunks.isEmpty else { return nil }
            return FTReceivedEntry(entry: windowStart + offset, chunks: chunks.sorted().map(Int64.init))
        }
        let ack = FTManifestWindowAck(window: window.window, received: received)
        return [try FileTransferControl.frame(type: FileTransferFrameTypeV2.manifestWindowAck, ack)]
    }

    private func handleChunk(_ frame: FileTransferFrame, writer: FileTransferDirectWriter) throws -> [FileTransferFrame] {
        let chunk = try FileTransferFrames.parseChunk(frame)
        guard FileTransferHashing.constantTimeEquals(FileTransferHashing.sha256(chunk.data), chunk.digest) else {
            return chunkFailure("chunk_digest_mismatch", "A file chunk failed its integrity check.", writer: writer)
        }
        do {
            try writer.writeChunk(entryIndex: Int(chunk.entryIndex), chunkIndex: Int(chunk.chunkIndex), data: chunk.data)
        } catch let error as FileTransferProtocolError {
            return chunkFailure(error.reason, error.reason, writer: writer)
        } catch {
            return chunkFailure("direct_write_failed", "The received data could not be written.", writer: writer)
        }
        let ack = FTChunkResult(entry: Int(chunk.entryIndex), chunk: Int(chunk.chunkIndex), ok: true)
        return [try FileTransferControl.frame(type: FileTransferFrameType.chunkResult, ack)]
    }

    private func handleEntryComplete(_ frame: FileTransferFrame, writer: FileTransferDirectWriter) throws -> [FileTransferFrame] {
        let notice = try FileTransferControl.decode(FTEntryComplete.self, from: frame)
        guard notice.entry >= 0 else {
            return refuse("entry_malformed", "The sender ended an unknown file.")
        }
        let digest = notice.sha256 ?? ""
        let size = notice.size ?? -1
        let modified = notice.modifiedUnix ?? 0
        do {
            try writer.completeEntry(entryIndex: notice.entry, sha256: digest, size: size, modifiedUnix: modified)
        } catch let error as FileTransferProtocolError {
            let failed = FTEntryComplete(entry: notice.entry, ok: false, reason: error.reason, message: error.reason)
            let taskState = FTTaskState(transferID: offer?.transferID ?? "", state: .failed, reason: error.reason, message: error.reason)
            fail(error.reason, error.reason)
            return [
                try FileTransferControl.frame(type: FileTransferFrameType.entryComplete, failed),
                try FileTransferControl.frame(type: FileTransferFrameType.taskState, taskState)
            ]
        }
        return [try FileTransferControl.frame(
            type: FileTransferFrameType.entryComplete,
            FTEntryComplete(entry: notice.entry, ok: true)
        )]
    }

    private func handleManifestEnd(_ frame: FileTransferFrame, writer: FileTransferDirectWriter) throws -> [FileTransferFrame] {
        let end = try FileTransferManifestEnd.parse(frame.payloadText)
        if let reason = writer.verifyManifestEnd(end, windowsReceived: expectedWindow) {
            fail(reason, "The manifest did not match the received file list.")
            let taskState = FTTaskState(transferID: endManifestTransferID, state: .failed, reason: reason, message: reason)
            return [try FileTransferControl.frame(type: FileTransferFrameType.taskState, taskState)]
        }
        let paths: [String]
        do {
            paths = try writer.finish()
        } catch let error as FileTransferProtocolError {
            fail(error.reason, error.reason)
            return [try FileTransferControl.frame(
                type: FileTransferFrameType.taskState,
                FTTaskState(transferID: endManifestTransferID, state: .failed, reason: error.reason)
            )]
        }
        state = .completed
        phase = .done
        shouldOpenFolder = openFolderAfterCompletion
        result = FileTransferTransferResult(succeeded: true, state: .completed, publishedPaths: paths)
        onFinished?(result)
        return [try FileTransferControl.frame(
            type: FileTransferFrameType.taskState,
            FTTaskState(transferID: endManifestTransferID, state: .completed)
        )]
    }

    private var endManifestTransferID: String { offer?.transferID ?? "" }

    // MARK: - Destination

    private func prepareWriter(destination: String, open: Bool) throws {
        guard let offer else { throw FileTransferProtocolError("offer_missing") }
        destinationDirectory = destination
        openFolderAfterCompletion = open
        let writer = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: destination,
            chunkSize: offer.chunkSize,
            limits: limits
        )
        try writer.resolveDestination()
        if let estimate = offer.bytesEstimate,
           let available = FileTransferDirectWriter.volumeAvailableBytes(directory: destination),
           available < estimate + FileTransferProtocol.diskHeadroomBytes {
            throw FileTransferProtocolError("no_disk_space")
        }
        try writer.begin(entries: [], estimatedBytes: nil)
        self.writer = writer
    }

    private func chunkFailure(_ reason: String, _ message: String, writer: FileTransferDirectWriter) -> [FileTransferFrame] {
        fail(reason, message)
        return [try? FileTransferControl.frame(
            type: FileTransferFrameType.taskState,
            FTTaskState(transferID: offer?.transferID ?? "", state: .failed, reason: reason, message: message)
        )].compactMap { $0 }
    }

    private func refuseOffer(_ reason: String, _ message: String) -> [FileTransferFrame] {
        state = .failed
        phase = .done
        result = .failure(reason, message)
        let refusal = FTOfferResult(accepted: false, reason: reason, message: message)
        let frame = try? FileTransferControl.frame(type: FileTransferFrameTypeV2.offerResult, refusal)
        onFinished?(result)
        return [frame].compactMap { $0 }
    }

    private func refuse(_ reason: String, _ message: String) -> [FileTransferFrame] {
        state = .failed
        phase = .done
        result = .failure(reason, message)
        return [try? FileTransferControl.frame(
            type: FileTransferFrameType.errorFrame, FTErrorFrame(reason: reason, message: message)
        )].compactMap { $0 }
    }

    private func fail(_ reason: String, _ message: String) {
        state = .failed
        phase = .done
        writer?.fail(reason, message)
        result = .failure(reason, message)
        onFinished?(result)
    }

    private func pong() throws -> FileTransferFrame {
        try FileTransferControl.frame(type: FileTransferFrameType.pong, FTEmptyPayload())
    }
}
