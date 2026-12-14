import XCTest
@testable import ClipmanCore

// MARK: - Shared fixtures

private final class CaptureBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?

    var value: T? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

private func control<T: Encodable>(_ type: UInt8, _ value: T) throws -> FileTransferFrame {
    try FileTransferControl.frame(type: type, value)
}

private func makeIdentity(_ seed: String) -> FTPairingEndpointIdentity {
    FTPairingEndpointIdentity(pin: FileTransferHashing.sha256Hex(Data(seed.utf8)), name: seed)
}

private func offerFrame(_ offer: FileTransferOffer) throws -> FileTransferFrame {
    FileTransferFrame(type: FileTransferFrameTypeV2.offer, payload: Data(try offer.toJSON().utf8))
}

private func manifestFrame(_ window: FileTransferManifestWindow) throws -> FileTransferFrame {
    FileTransferFrame(type: FileTransferFrameTypeV2.manifestPart, payload: Data(try window.toJSON().utf8))
}

private func endFrame(_ end: FileTransferManifestEnd) throws -> FileTransferFrame {
    FileTransferFrame(type: FileTransferFrameTypeV2.manifestEnd, payload: Data(try end.toJSON().utf8))
}

/// A small single-root tree scanned stat-only, exactly like a real direct send.
private final class TreeFixture {
    let base: URL
    let plan: FileTransferStreamPlan
    let payloads: [Int: Data]

    init(chunkSize: Int = 65_536) throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v2-tree-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("项目资料")
        let sub = root.appendingPathComponent("子目录")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let alpha = Data((0..<200_000).map { UInt8($0 % 251) })
        let beta = Data("beta".utf8)
        try alpha.write(to: root.appendingPathComponent("alpha.bin"))
        try beta.write(to: sub.appendingPathComponent("beta.txt"))
        try Data().write(to: root.appendingPathComponent("empty.dat"))

        let plan = try FileTransferStreamScanner.scan(
            paths: [root],
            chunkSize: chunkSize,
            limits: FileTransferLimits.limitsV2(),
            now: FileTransferProtocol.nowUnixMs()
        )
        var payloads: [Int: Data] = [:]
        for entry in plan.entries where !entry.isDirectory {
            guard let url = plan.sources[entry.index] else { continue }
            payloads[entry.index] = try Data(contentsOf: url)
        }
        self.base = base
        self.plan = plan
        self.payloads = payloads
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: base)
    }

    func chunkProvider() -> @Sendable (Int, Int) throws -> Data {
        let plan = self.plan
        return { index, chunk in
            guard let url = plan.sources[index] else { throw FileTransferProtocolError("source_missing") }
            let size = plan.offer.chunkSize
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(chunk) * UInt64(size))
            return try handle.read(upToCount: size) ?? Data()
        }
    }

    func sender(local: FTPairingEndpointIdentity) -> FileTransferOfferSenderSession {
        FileTransferOfferSenderSession(local: local, plan: plan, chunkProvider: chunkProvider())
    }
}

class OfferSessionTestCase: XCTestCase {
    private var fixtures: [TreeFixture] = []
    private var directories: [URL] = []

    override func tearDown() {
        for fixture in fixtures { fixture.cleanup() }
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        fixtures.removeAll()
        directories.removeAll()
        super.tearDown()
    }

    fileprivate func makeTree(chunkSize: Int = 65_536) throws -> TreeFixture {
        let fixture = try TreeFixture(chunkSize: chunkSize)
        fixtures.append(fixture)
        return fixture
    }

    @discardableResult
    func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v2-case-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }

    /// Replays a scripted receiver so the sender state machine can run unattended.
    func runSenderWithScriptedPeer(_ sender: FileTransferOfferSenderSession) throws {
        let ack = try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer,
                ok: true,
                deviceID: makeIdentity("receiver").deviceID,
                capabilities: FileTransferProtocol.capabilitiesV2,
                protocolID: FileTransferProtocol.protocolIDV2
            )
        )
        var responses: [FileTransferFrame] = [ack]
        var outbound: [FileTransferFrame] = try sender.start()
        var steps = 0
        while !sender.isComplete, steps < 100_000 {
            steps += 1
            if let frame = responses.first {
                responses.removeFirst()
                outbound += try sender.feed(frame)
            } else if let frame = outbound.first {
                outbound.removeFirst()
                switch frame.type {
                case FileTransferFrameTypeV2.offer:
                    responses.append(try control(FileTransferFrameTypeV2.offerResult, FTOfferResult(accepted: true)))
                case FileTransferFrameTypeV2.manifestPart:
                    let window = try FileTransferManifestWindow.parse(frame.payloadText)
                    responses.append(try control(
                        FileTransferFrameTypeV2.manifestWindowAck,
                        FTManifestWindowAck(window: window.window)
                    ))
                case FileTransferFrameType.chunkData:
                    let chunk = try FileTransferFrames.parseChunk(frame)
                    responses.append(try control(
                        FileTransferFrameType.chunkResult,
                        FTChunkResult(entry: Int(chunk.entryIndex), chunk: Int(chunk.chunkIndex), ok: true)
                    ))
                case FileTransferFrameType.entryComplete:
                    let notice = try FileTransferControl.decode(FTEntryComplete.self, from: frame)
                    responses.append(try control(
                        FileTransferFrameType.entryComplete,
                        FTEntryComplete(entry: notice.entry, ok: true)
                    ))
                case FileTransferFrameTypeV2.manifestEnd:
                    responses.append(try control(
                        FileTransferFrameType.taskState,
                        FTTaskState(transferID: sender.offer.transferID, state: .completed)
                    ))
                default:
                    break
                }
            } else {
                outbound += try sender.pump()
            }
        }
        XCTAssertLessThan(steps, 100_000, "The scripted v2 exchange must terminate")
        XCTAssertTrue(sender.result.succeeded, "sender reason: \(sender.result.reason)")
        XCTAssertEqual(sender.state, .completed)
    }

    /// Runs a real sender against a real receiver, answering the offer through `answer`.
    func runPair(
        sender: FileTransferOfferSenderSession,
        receiver: FileTransferOfferReceiverSession,
        pin: String,
        answer: @escaping (FileTransferOfferRequestContext) -> FileTransferOfferAnswer
    ) throws {
        let presented = CaptureBox<FileTransferOfferRequestContext>()
        receiver.onPresentOffer = { context, _ in presented.value = context }
        var toReceiver: [FileTransferFrame] = try sender.start()
        var toSender: [FileTransferFrame] = []
        var answered = false
        var steps = 0
        while (!sender.isComplete || !receiver.isComplete), steps < 100_000 {
            steps += 1
            if let frame = toReceiver.first {
                toReceiver.removeFirst()
                toSender += try receiver.feed(frame, peerPin: pin)
            } else if let frame = toSender.first {
                toSender.removeFirst()
                toReceiver += try sender.feed(frame)
            } else if !answered, let context = presented.value {
                answered = true
                toSender += try receiver.resolveOffer(answer(context), peerPin: pin)
            } else if !sender.isComplete {
                toReceiver += try sender.pump()
            } else {
                break
            }
        }
        XCTAssertLessThan(steps, 100_000, "The paired v2 exchange must terminate")
    }

    func feedGreeting(
        to receiver: FileTransferOfferReceiverSession,
        pin: String,
        deviceID: String? = nil,
        protocolID: String = FileTransferProtocol.protocolIDV2,
        mode: String = FileTransferProtocol.modeOffer
    ) throws -> [FileTransferFrame] {
        let hello = FTHello(
            mode: mode,
            deviceID: deviceID ?? FileTransferCertificate.deviceID(forPin: pin),
            deviceName: "Sender Mac",
            transferID: "transfer-1",
            protocolID: protocolID
        )
        return try receiver.feed(control(FileTransferFrameType.hello, hello), peerPin: pin)
    }

    func flatOffer(transferID: String = "flat-1", chunkSize: Int = 65_536) -> FileTransferOffer {
        FileTransferOffer(
            transferID: transferID,
            layout: FileTransferProtocol.layoutFlat,
            rootName: "files",
            topLevel: ["f.bin"],
            chunkSize: chunkSize
        )
    }
}

// MARK: - Offer queue and session grant

final class FileTransferOfferAdmissionTests: OfferSessionTestCase {
    private func offer(_ id: String, created: Int64) -> FileTransferOffer {
        FileTransferOffer(
            transferID: id,
            rootName: "R",
            createdUnixMs: created,
            expiresUnixMs: FileTransferOffer.expiration(createdUnixMs: created)
        )
    }

    func testPendingLimitAdmitsTwoAndThenReportsBusy() {
        let queue = FileTransferOfferQueue()
        let base: Int64 = 1_000_000
        let first = queue.enqueue(
            transferID: "a", deviceID: "dev-a", deviceName: "A", address: "10.0.0.1",
            certificatePin: "pin-a", offer: offer("a", created: base), now: base
        )
        let second = queue.enqueue(
            transferID: "b", deviceID: "dev-b", deviceName: "B", address: "10.0.0.2",
            certificatePin: "pin-b", offer: offer("b", created: base), now: base
        )
        let third = queue.enqueue(
            transferID: "c", deviceID: "dev-c", deviceName: "C", address: "10.0.0.3",
            certificatePin: "pin-c", offer: offer("c", created: base), now: base
        )
        XCTAssertEqual(queue.pendingCount(), 2)
        guard case .present = first, case .present = second else {
            return XCTFail("The first two offers must be presented")
        }
        XCTAssertEqual(third, .busy)
        queue.markResolved("a")
        XCTAssertEqual(queue.pendingCount(), 1)
        let fourth = queue.enqueue(
            transferID: "d", deviceID: "dev-d", deviceName: "D", address: "10.0.0.4",
            certificatePin: "pin-d", offer: offer("d", created: base), now: base
        )
        guard case .present(let record) = fourth else {
            return XCTFail("A freed slot must admit the next offer")
        }
        XCTAssertEqual(record.transferID, "d")
    }

    func testFourthOfferFromSameDeviceInSixtySecondsIsRejectedSilently() {
        let queue = FileTransferOfferQueue()
        let base: Int64 = 2_000_000
        var presentedIDs: [String] = []
        var fourth: FileTransferOfferQueueDecision = .busy
        for index in 1...4 {
            let decision = queue.enqueue(
                transferID: "t\(index)", deviceID: "dev-a", deviceName: "A", address: "10.0.0.1",
                certificatePin: "pin-a", offer: offer("t\(index)", created: base + Int64(index)),
                now: base + Int64(index)
            )
            if case .present(let record) = decision { presentedIDs.append(record.transferID) }
            if index == 4 { fourth = decision }
            queue.markResolved("t\(index)")
        }
        XCTAssertEqual(presentedIDs, ["t1", "t2", "t3"])
        XCTAssertEqual(fourth, .tooManyOffers)
        XCTAssertEqual(queue.pendingCount(), 0)
    }

    func testExpiryFollowsOfferLifetimeAndFiresCallback() {
        let queue = FileTransferOfferQueue()
        let base: Int64 = 3_000_000
        let expired = CaptureBox<FileTransferPendingOffer>()
        queue.onExpired = { expired.value = $0 }
        _ = queue.enqueue(
            transferID: "x", deviceID: "dev-x", deviceName: "X", address: "10.0.0.9",
            certificatePin: "pin-x", offer: offer("x", created: base), now: base
        )
        XCTAssertTrue(queue.expireOffers(now: base + 59_999).isEmpty)
        let removed = queue.expireOffers(now: base + 60_001)
        XCTAssertEqual(removed.map(\.transferID), ["x"])
        XCTAssertEqual(expired.value?.transferID, "x")
        XCTAssertEqual(queue.pendingCount(), 0)
    }

    func testKeepAliveIsDueEveryFifteenSeconds() {
        let queue = FileTransferOfferQueue()
        XCTAssertFalse(queue.isKeepAliveDue(openedUnixMs: 0, lastPingUnixMs: 1, now: 15_000))
        XCTAssertTrue(queue.isKeepAliveDue(openedUnixMs: 0, lastPingUnixMs: 0, now: 15_000))
    }

    func testGrantIsMemoryOnlyExpiresAndRevokes() {
        let clock = CaptureBox<Date>()
        clock.value = Date(timeIntervalSince1970: 1_000)
        let grant = FileTransferSessionGrant(now: { clock.value ?? Date() }, duration: 900)
        XCTAssertFalse(grant.isGranted(pin: ""))
        grant.grant(pin: "pin-1")
        XCTAssertTrue(grant.isGranted(pin: "pin-1"))
        clock.value = Date(timeIntervalSince1970: 1_899)
        XCTAssertTrue(grant.isGranted(pin: "pin-1"))
        clock.value = Date(timeIntervalSince1970: 1_901)
        XCTAssertFalse(grant.isGranted(pin: "pin-1"))
        XCTAssertEqual(grant.revokeExpired(), 1)

        grant.grant(pin: "pin-2")
        grant.revoke(pin: "pin-2")
        XCTAssertFalse(grant.isGranted(pin: "pin-2"))
        grant.grant(pin: "pin-3")
        grant.removeAll()
        XCTAssertFalse(grant.isGranted(pin: "pin-3"))
    }

    func testPeerGateHasThreeBranches() {
        XCTAssertEqual(
            FileTransferPeerGate.decide(
                isPaired: true, allowUnpairedOffers: false,
                mode: FileTransferProtocol.modeTransfer,
                protocolID: FileTransferProtocol.protocolID
            ),
            .paired
        )
        XCTAssertEqual(
            FileTransferPeerGate.decide(
                isPaired: false, allowUnpairedOffers: true,
                mode: FileTransferProtocol.modeOffer,
                protocolID: FileTransferProtocol.protocolIDV2
            ),
            .allowedUnpaired
        )
        XCTAssertEqual(
            FileTransferPeerGate.decide(
                isPaired: false, allowUnpairedOffers: false,
                mode: FileTransferProtocol.modeOffer,
                protocolID: FileTransferProtocol.protocolIDV2
            ),
            .denied
        )
        XCTAssertEqual(
            FileTransferPeerGate.decide(
                isPaired: false, allowUnpairedOffers: true,
                mode: FileTransferProtocol.modeTransfer,
                protocolID: FileTransferProtocol.protocolIDV2
            ),
            .denied
        )
        XCTAssertEqual(
            FileTransferPeerGate.decide(
                isPaired: false, allowUnpairedOffers: true,
                mode: FileTransferProtocol.modeOffer,
                protocolID: FileTransferProtocol.protocolID
            ),
            .denied
        )
    }
}

// MARK: - Sender session

final class FileTransferOfferSenderSessionTests: OfferSessionTestCase {
    func testStartGreetsV2AndSourceStaysUntouchedBeforeAcceptance() throws {
        let fixture = try makeTree()
        let readFlag = CaptureBox<Int>()
        let sender = FileTransferOfferSenderSession(local: makeIdentity("sender"), plan: fixture.plan) { _, _ in
            readFlag.value = (readFlag.value ?? 0) + 1
            return Data()
        }
        XCTAssertEqual(sender.bytesSent, 0)
        let hello = try sender.start()
        XCTAssertEqual(hello.count, 1)
        XCTAssertEqual(hello.first?.type, FileTransferFrameType.hello)
        let decoded = try FileTransferControl.decode(FTHello.self, from: hello[0])
        XCTAssertEqual(decoded.protocolID, FileTransferProtocol.protocolIDV2)
        XCTAssertEqual(decoded.mode, FileTransferProtocol.modeOffer)
        XCTAssertEqual(decoded.deviceID, makeIdentity("sender").deviceID)
        XCTAssertEqual(decoded.transferID, fixture.plan.offer.transferID)
        XCTAssertNil(readFlag.value, "No file byte may be read before the receiver saves")

        let ack = try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer, ok: true,
                deviceID: makeIdentity("receiver").deviceID,
                capabilities: FileTransferProtocol.capabilitiesV2,
                protocolID: FileTransferProtocol.protocolIDV2
            )
        )
        let offerFrames = try sender.feed(ack)
        XCTAssertEqual(offerFrames.count, 1)
        XCTAssertEqual(offerFrames.first?.type, FileTransferFrameTypeV2.offer)
        let parsed = try FileTransferOffer.parse(offerFrames[0].payloadText)
        XCTAssertEqual(parsed.transferID, fixture.plan.offer.transferID)
        XCTAssertEqual(sender.state, .offered)
        XCTAssertEqual(sender.bytesSent, 0)
        XCTAssertNil(readFlag.value)
    }

    func testMissingCapabilitiesMeansDirectSendUnsupported() throws {
        let fixture = try makeTree()
        let sender = fixture.sender(local: makeIdentity("sender"))
        _ = try sender.start()
        let ack = try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer, ok: true,
                deviceID: makeIdentity("old").deviceID, capabilities: nil
            )
        )
        let out = try sender.feed(ack)
        XCTAssertEqual(sender.state, .failed)
        XCTAssertEqual(sender.result.reason, "direct_send_unsupported")
        XCTAssertEqual(out.first?.type, FileTransferFrameType.errorFrame)
    }

    func testOfferRefusalsMapOntoDistinctTerminalStates() throws {
        let fixture = try makeTree()
        let declined = fixture.sender(local: makeIdentity("sender"))
        _ = try declined.start()
        _ = try declined.feed(try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer, ok: true,
                capabilities: FileTransferProtocol.capabilitiesV2, protocolID: FileTransferProtocol.protocolIDV2
            )
        ))
        _ = try declined.feed(try control(FileTransferFrameTypeV2.offerResult, FTOfferResult(accepted: false, reason: "user_declined")))
        XCTAssertEqual(declined.state, .declined)
        XCTAssertEqual(declined.result.reason, "user_declined")

        let busy = fixture.sender(local: makeIdentity("sender"))
        _ = try busy.start()
        _ = try busy.feed(try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer, ok: true,
                capabilities: FileTransferProtocol.capabilitiesV2, protocolID: FileTransferProtocol.protocolIDV2
            )
        ))
        _ = try busy.feed(try control(FileTransferFrameTypeV2.offerResult, FTOfferResult(accepted: false, reason: "busy")))
        XCTAssertEqual(busy.state, .failed)
        XCTAssertEqual(busy.result.reason, "busy")
    }

    func testScriptedTransferStreamsEveryByteExactlyOnce() throws {
        let fixture = try makeTree()
        let sender = fixture.sender(local: makeIdentity("sender"))
        try runSenderWithScriptedPeer(sender)
        XCTAssertEqual(sender.bytesSent, fixture.plan.totalBytes)
        let payloadSum: Int64 = fixture.payloads.values.reduce(Int64(0)) { acc, data in acc + Int64(data.count) }
        XCTAssertEqual(sender.bytesSent, payloadSum)
    }

    func testWindowAckCanDeclareAlreadyReceivedChunksAndSenderSkipsThem() throws {
        let fixture = try makeTree()
        let sender = fixture.sender(local: makeIdentity("sender"))
        _ = try sender.start()
        _ = try sender.feed(try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer, ok: true,
                capabilities: FileTransferProtocol.capabilitiesV2, protocolID: FileTransferProtocol.protocolIDV2
            )
        ))
        _ = try sender.feed(try control(FileTransferFrameTypeV2.offerResult, FTOfferResult(accepted: true)))
        let alpha = fixture.plan.entries.first { $0.relativePath.hasSuffix("alpha.bin") }!
        let chunks = (alpha.size + Int64(fixture.plan.offer.chunkSize) - 1) / Int64(fixture.plan.offer.chunkSize)
        let skip = max(0, chunks - 2)
        let ack = FTManifestWindowAck(
            window: 0,
            received: [FTReceivedEntry(entry: alpha.index, chunks: Array(0..<skip))]
        )
        // Drain every chunk the sender emits before alpha, acknowledging them so the
        // state machine advances past earlier entries.
        var pending = try sender.feed(try control(FileTransferFrameTypeV2.manifestWindowAck, ack))
        var alphaChunk: FileTransferFrames.Chunk?
        while !pending.isEmpty {
            let frame = pending.removeFirst()
            if frame.type == FileTransferFrameType.chunkData {
                let chunk = try FileTransferFrames.parseChunk(frame)
                if Int(chunk.entryIndex) == alpha.index {
                    alphaChunk = chunk
                    break
                }
                pending += try sender.feed(try control(
                    FileTransferFrameType.chunkResult,
                    FTChunkResult(entry: Int(chunk.entryIndex), chunk: Int(chunk.chunkIndex), ok: true)
                ))
            } else if frame.type == FileTransferFrameType.entryComplete {
                let notice = try FileTransferControl.decode(FTEntryComplete.self, from: frame)
                pending += try sender.feed(try control(
                    FileTransferFrameType.entryComplete,
                    FTEntryComplete(entry: notice.entry, ok: true)
                ))
            }
        }
        if alphaChunk == nil {
            while alphaChunk == nil, !sender.isComplete {
                let pumped = try sender.pump()
                if pumped.isEmpty { break }
                for frame in pumped {
                    if frame.type == FileTransferFrameType.chunkData {
                        let chunk = try FileTransferFrames.parseChunk(frame)
                        if Int(chunk.entryIndex) == alpha.index {
                            alphaChunk = chunk
                            break
                        }
                        pending += try sender.feed(try control(
                            FileTransferFrameType.chunkResult,
                            FTChunkResult(entry: Int(chunk.entryIndex), chunk: Int(chunk.chunkIndex), ok: true)
                        ))
                    } else if frame.type == FileTransferFrameType.entryComplete {
                        let notice = try FileTransferControl.decode(FTEntryComplete.self, from: frame)
                        pending += try sender.feed(try control(
                            FileTransferFrameType.entryComplete,
                            FTEntryComplete(entry: notice.entry, ok: true)
                        ))
                    }
                }
            }
        }
        let chunk = try XCTUnwrap(alphaChunk, "The sender must reach alpha and respect the skip")
        XCTAssertEqual(Int(chunk.chunkIndex), Int(skip))
    }

    func testWrongWindowAcknowledgementFailsInsteadOfGuessing() throws {
        let fixture = try makeTree()
        let sender = fixture.sender(local: makeIdentity("sender"))
        _ = try sender.start()
        _ = try sender.feed(try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer, ok: true,
                capabilities: FileTransferProtocol.capabilitiesV2, protocolID: FileTransferProtocol.protocolIDV2
            )
        ))
        _ = try sender.feed(try control(FileTransferFrameTypeV2.offerResult, FTOfferResult(accepted: true)))
        let out = try sender.feed(try control(
            FileTransferFrameTypeV2.manifestWindowAck,
            FTManifestWindowAck(window: 7)
        ))
        XCTAssertEqual(sender.state, .failed)
        XCTAssertEqual(sender.result.reason, "window_mismatch")
        XCTAssertEqual(out.first?.type, FileTransferFrameType.errorFrame)
    }

    func testChunkRejectionFailsTheSession() throws {
        let fixture = try makeTree()
        let sender = fixture.sender(local: makeIdentity("sender"))
        _ = try sender.start()
        _ = try sender.feed(try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer, ok: true,
                capabilities: FileTransferProtocol.capabilitiesV2, protocolID: FileTransferProtocol.protocolIDV2
            )
        ))
        _ = try sender.feed(try control(FileTransferFrameTypeV2.offerResult, FTOfferResult(accepted: true)))
        _ = try sender.feed(try control(
            FileTransferFrameTypeV2.manifestWindowAck,
            FTManifestWindowAck(window: 0)
        ))
        XCTAssertEqual(sender.state, .accepted)
        let out = try sender.feed(try control(
            FileTransferFrameType.chunkResult,
            FTChunkResult(entry: 0, chunk: 0, ok: false, reason: "chunk_digest_mismatch")
        ))
        XCTAssertEqual(sender.state, .failed)
        XCTAssertEqual(sender.result.reason, "chunk_digest_mismatch")
        XCTAssertEqual(out.first?.type, FileTransferFrameType.errorFrame)
    }

    func testRepeatedPumpWhileAwaitingEntryCompleteDoesNotResealTheFile() throws {
        let fixture = try makeTree()
        let sender = fixture.sender(local: makeIdentity("sender"))
        _ = try sender.start()
        _ = try sender.feed(try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer, ok: true,
                capabilities: FileTransferProtocol.capabilitiesV2, protocolID: FileTransferProtocol.protocolIDV2
            )
        ))
        _ = try sender.feed(try control(FileTransferFrameTypeV2.offerResult, FTOfferResult(accepted: true)))
        _ = try sender.feed(try control(
            FileTransferFrameTypeV2.manifestWindowAck,
            FTManifestWindowAck(window: 0)
        ))
        var sawEntryComplete = false
        var steps = 0
        while !sawEntryComplete, steps < 10_000 {
            steps += 1
            guard let frame = try sender.pump().first else {
                if sender.isComplete { break }
                continue
            }
            if frame.type == FileTransferFrameType.entryComplete {
                sawEntryComplete = true
                break
            }
            if frame.type == FileTransferFrameType.chunkData {
                let chunk = try FileTransferFrames.parseChunk(frame)
                _ = try sender.feed(try control(
                    FileTransferFrameType.chunkResult,
                    FTChunkResult(entry: Int(chunk.entryIndex), chunk: Int(chunk.chunkIndex), ok: true)
                ))
            }
        }
        XCTAssertTrue(sawEntryComplete)
        XCTAssertTrue(try sender.pump().isEmpty)
        XCTAssertTrue(try sender.pump().isEmpty)
        XCTAssertNotEqual(sender.state, .failed)
        let notice = try control(FileTransferFrameType.entryComplete, FTEntryComplete(entry: 0, ok: true))
        _ = try sender.feed(notice)
        XCTAssertNotEqual(sender.result.reason, "chunks_missing")
    }

    func testCancelAndPingHaveDedicatedReplies() throws {
        let fixture = try makeTree()
        let sender = fixture.sender(local: makeIdentity("sender"))
        _ = try sender.start()
        let pong = try sender.feed(FileTransferFrame(type: FileTransferFrameType.ping))
        XCTAssertEqual(pong.first?.type, FileTransferFrameType.pong)
        let cancelled = fixture.sender(local: makeIdentity("sender"))
        _ = try cancelled.start()
        _ = try cancelled.feed(FileTransferFrame(type: FileTransferFrameType.cancel))
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertTrue(cancelled.isComplete)
    }
}

// MARK: - Receiver session

final class FileTransferOfferReceiverSessionTests: OfferSessionTestCase {
    private func accept(
        _ receiver: FileTransferOfferReceiverSession,
        offer: FileTransferOffer,
        destination: URL,
        openFolder: Bool = false,
        pin: String
    ) throws -> [FileTransferFrame] {
        let greeting = try feedGreeting(to: receiver, pin: pin)
        XCTAssertEqual(greeting.first?.type, FileTransferFrameType.helloAck)
        let presented = CaptureBox<FileTransferOfferRequestContext>()
        receiver.onPresentOffer = { context, _ in presented.value = context }
        _ = try receiver.feed(offerFrame(offer), peerPin: pin)
        XCTAssertNotNil(presented.value)
        return try receiver.resolveOffer(
            .save(destinationDirectory: destination.path, openFolder: openFolder),
            peerPin: pin
        )
    }

    func testHelloBindingRejectsMismatchedDeviceIdAndWrongProtocol() throws {
        let pin = makeIdentity("sender").pin

        let v1Receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let v1 = try feedGreeting(to: v1Receiver, pin: pin, protocolID: FileTransferProtocol.protocolID)
        XCTAssertEqual(try FileTransferControl.decode(FTErrorFrame.self, from: v1[0]).reason, "unsupported_protocol")
        XCTAssertEqual(v1Receiver.state, .failed)

        let modeReceiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let wrongMode = try feedGreeting(to: modeReceiver, pin: pin, mode: FileTransferProtocol.modeTransfer)
        XCTAssertEqual(try FileTransferControl.decode(FTErrorFrame.self, from: wrongMode[0]).reason, "pairing_unsupported")
        XCTAssertEqual(modeReceiver.state, .failed)

        let mismatchReceiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let mismatch = try feedGreeting(
            to: mismatchReceiver, pin: pin,
            deviceID: FileTransferCertificate.deviceID(forPin: makeIdentity("other").pin)
        )
        XCTAssertEqual(try FileTransferControl.decode(FTErrorFrame.self, from: mismatch[0]).reason, "device_id_mismatch")
        XCTAssertEqual(mismatchReceiver.state, .failed)
    }

    func testValidOfferPresentsSenderReportedContext() throws {
        let fixture = try makeTree()
        let destination = try temporaryDirectory()
        let sender = makeIdentity("sender")
        let receiver = FileTransferOfferReceiverSession(
            local: makeIdentity("receiver"),
            peerAddress: "10.0.0.5",
            trustLookup: { $0 == sender.pin }
        )
        let presented = CaptureBox<FileTransferOfferRequestContext>()
        receiver.onPresentOffer = { context, _ in presented.value = context }
        _ = try feedGreeting(to: receiver, pin: sender.pin)
        let out = try receiver.feed(offerFrame(fixture.plan.offer), peerPin: sender.pin)
        XCTAssertTrue(out.isEmpty)
        let context = try XCTUnwrap(presented.value)
        XCTAssertEqual(context.transferID, fixture.plan.offer.transferID)
        XCTAssertEqual(context.deviceID, sender.deviceID)
        XCTAssertEqual(context.deviceName, "Sender Mac")
        XCTAssertEqual(context.address, "10.0.0.5")
        XCTAssertEqual(context.certificatePin, sender.pin)
        XCTAssertEqual(context.pinHint, String(sender.pin.prefix(8)))
        XCTAssertTrue(context.isPaired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("项目资料").path))
    }

    func testPayloadTextOfferIsRefusedWithoutPresentingOrTouchingDisk() throws {
        let fixture = try makeTree()
        let destination = try temporaryDirectory()
        var offer = fixture.plan.offer
        offer.payload = FileTransferProtocol.payloadText
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let presented = CaptureBox<FileTransferOfferRequestContext>()
        receiver.onPresentOffer = { context, _ in presented.value = context }
        _ = try feedGreeting(to: receiver, pin: makeIdentity("sender").pin)
        let before = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        let out = try receiver.feed(offerFrame(offer), peerPin: makeIdentity("sender").pin)
        XCTAssertNil(presented.value)
        XCTAssertEqual(out.first?.type, FileTransferFrameTypeV2.offerResult)
        let refusal = try FileTransferControl.decode(FTOfferResult.self, from: out[0])
        XCTAssertFalse(refusal.accepted)
        XCTAssertEqual(refusal.reason, "payload_not_supported")
        let after = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertEqual(before, after)
    }

    func testExpiredOfferIsRefusedWithOfferExpiredReason() throws {
        let fixture = try makeTree()
        var offer = fixture.plan.offer
        offer.createdUnixMs = FileTransferProtocol.nowUnixMs() - 120_000
        offer.expiresUnixMs = FileTransferOffer.expiration(createdUnixMs: offer.createdUnixMs)
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try feedGreeting(to: receiver, pin: makeIdentity("sender").pin)
        let out = try receiver.feed(offerFrame(offer), peerPin: makeIdentity("sender").pin)
        XCTAssertEqual(out.first?.type, FileTransferFrameTypeV2.offerResult)
        let refusal = try FileTransferControl.decode(FTOfferResult.self, from: out[0])
        XCTAssertEqual(refusal.reason, "offer_expired")
    }

    func testDeclineAndExpiryLeaveDestinationCompletelyUntouched() throws {
        let fixture = try makeTree()
        let destination = try temporaryDirectory()
        let pin = makeIdentity("sender").pin
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try feedGreeting(to: receiver, pin: pin)
        let finished = CaptureBox<FileTransferTransferResult>()
        receiver.onFinished = { finished.value = $0 }
        _ = try receiver.feed(offerFrame(fixture.plan.offer), peerPin: pin)
        let before = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        let out = try receiver.resolveOffer(.decline(reason: "user_declined"), peerPin: pin)
        XCTAssertEqual(out.first?.type, FileTransferFrameTypeV2.offerResult)
        XCTAssertEqual(try FileTransferControl.decode(FTOfferResult.self, from: out[0]).reason, "user_declined")
        XCTAssertEqual(receiver.state, .declined)
        XCTAssertEqual(receiver.result.reason, "user_declined")
        XCTAssertEqual(finished.value?.reason, "user_declined")
        let after = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        XCTAssertEqual(before, after)

        let expiredReceiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try feedGreeting(to: expiredReceiver, pin: pin)
        _ = try expiredReceiver.feed(offerFrame(fixture.plan.offer), peerPin: pin)
        _ = try expiredReceiver.expireOffer()
        XCTAssertEqual(expiredReceiver.state, .expired)
    }

    func testAcceptedSaveCreatesLandingFolderAndRoundTripWritesEveryFile() throws {
        let fixture = try makeTree()
        let destination = try temporaryDirectory()
        let senderIdentity = makeIdentity("sender")
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let sender = fixture.sender(local: senderIdentity)

        try runPair(sender: sender, receiver: receiver, pin: senderIdentity.pin) { _ in
            .save(destinationDirectory: destination.path, openFolder: false)
        }

        XCTAssertTrue(sender.result.succeeded, sender.result.reason)
        XCTAssertTrue(receiver.result.succeeded, receiver.result.reason)
        XCTAssertEqual(receiver.state, .completed)
        XCTAssertFalse(receiver.shouldOpenFolder)
        XCTAssertEqual(receiver.publishedRoot, destination.appendingPathComponent("项目资料").path)
        XCTAssertEqual(receiver.result.publishedPaths, [destination.appendingPathComponent("项目资料").path])

        let rootPrefix = "项目资料/"
        for entry in fixture.plan.entries {
            let relative = entry.relativePath.hasPrefix(rootPrefix)
                ? String(entry.relativePath.dropFirst(rootPrefix.count))
                : entry.relativePath
            let path = destination.appendingPathComponent("项目资料")
                .appendingPathComponent(relative).path
            if entry.isDirectory {
                XCTAssertTrue(FileManager.default.fileExists(atPath: path), "missing folder \(relative)")
            } else {
                let expected = try XCTUnwrap(fixture.payloads[entry.index])
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), expected, "content mismatch for \(relative)")
            }
        }
    }

    /// Acceptance #2 (end to end): an offer whose size estimate is unknown still completes and
    /// writes every file.
    func testUnknownSizeEstimateOfferCompletesEndToEnd() throws {
        let fixture = try makeTree()
        var plan = fixture.plan
        plan.offer.bytesEstimate = nil
        let destination = try temporaryDirectory()
        let identity = makeIdentity("sender")
        let sender = FileTransferOfferSenderSession(
            local: identity, plan: plan, chunkProvider: fixture.chunkProvider()
        )
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        try runPair(sender: sender, receiver: receiver, pin: identity.pin) { _ in
            .save(destinationDirectory: destination.path, openFolder: false)
        }
        XCTAssertTrue(sender.result.succeeded, sender.result.reason)
        XCTAssertTrue(receiver.result.succeeded, receiver.result.reason)
        XCTAssertEqual(receiver.state, .completed)
    }

    /// Keep-alive PONG must never be mistaken for an unexpected frame in either offer phase
    /// machine (the receiver pings every 15 seconds while its dialog waits, ADR-009).
    func testKeepAlivePongNeverDisturbsTheOfferPhases() throws {
        let fixture = try makeTree()
        let identity = makeIdentity("sender")
        let pong = try control(FileTransferFrameType.pong, FTEmptyPayload())

        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try feedGreeting(to: receiver, pin: identity.pin)
        _ = try receiver.feed(offerFrame(fixture.plan.offer), peerPin: identity.pin)
        let pingOut = try receiver.feed(
            control(FileTransferFrameType.ping, FTEmptyPayload()), peerPin: identity.pin
        )
        XCTAssertEqual(pingOut.first?.type, FileTransferFrameType.pong)
        XCTAssertTrue(try receiver.feed(pong, peerPin: identity.pin).isEmpty)
        XCTAssertFalse(receiver.isComplete, "Keep-alive must not end the pending offer")

        let sender = fixture.sender(local: identity)
        _ = try sender.start()
        let ack = try control(
            FileTransferFrameType.helloAck,
            FTHelloAck(
                mode: FileTransferProtocol.modeTransfer,
                ok: true,
                deviceID: makeIdentity("receiver").deviceID,
                capabilities: FileTransferProtocol.capabilitiesV2,
                protocolID: FileTransferProtocol.protocolIDV2
            )
        )
        _ = try sender.feed(ack)
        XCTAssertTrue(try sender.feed(pong).isEmpty)
        XCTAssertEqual(sender.state, .offered)
    }

    func testSaveAndOpenFolderFlagFlipsOnlyAtCompletion() throws {
        let fixture = try makeTree()
        let destination = try temporaryDirectory()
        let identity = makeIdentity("sender")
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try accept(receiver, offer: fixture.plan.offer, destination: destination, openFolder: true, pin: identity.pin)
        XCTAssertEqual(receiver.state, .accepted)
        XCTAssertFalse(receiver.shouldOpenFolder, "The folder must not be revealed before COMPLETED")
        receiver.cancel()

        let reopened = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let sender = fixture.sender(local: identity)
        try runPair(sender: sender, receiver: reopened, pin: identity.pin) { _ in
            .save(destinationDirectory: destination.path, openFolder: true)
        }
        XCTAssertEqual(reopened.state, .completed)
        XCTAssertTrue(reopened.shouldOpenFolder)
    }

    func testChunkForUndeclaredEntryFailsHard() throws {
        let destination = try temporaryDirectory()
        let pin = makeIdentity("sender").pin
        let offer = flatOffer()
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let data = Data("hello".utf8)
        _ = try accept(receiver, offer: offer, destination: destination, pin: pin)
        let chunk = try FileTransferFrames.makeChunk(
            entryIndex: 4, chunkIndex: 0,
            digest: FileTransferHashing.sha256(data), data: data, length: data.count
        )
        let out = try receiver.feed(chunk, peerPin: pin)
        XCTAssertEqual(receiver.state, .failed)
        XCTAssertEqual(receiver.result.reason, "chunk_before_declaration")
        XCTAssertEqual(out.first?.type, FileTransferFrameType.taskState)
        let state = try FileTransferControl.decode(FTTaskState.self, from: out[0])
        XCTAssertEqual(state.state, FileTransferTaskState.failed.rawValue)
        XCTAssertEqual(state.reason, "chunk_before_declaration")
    }

    func testManifestWindowsMustArriveInOrderAndDeclareParentsFirst() throws {
        let destination = try temporaryDirectory()
        let pin = makeIdentity("sender").pin
        let offer = flatOffer()

        let outOfOrder = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try accept(outOfOrder, offer: offer, destination: destination, pin: pin)
        let window = try FileTransferManifestWindow.make(window: 1, entries: [
            FileTransferManifestEntry(index: 0, entryID: "d", relativePath: "f.bin", type: FileTransferProtocol.entryFile, size: 1)
        ])
        let out = try outOfOrder.feed(manifestFrame(window), peerPin: pin)
        XCTAssertEqual(out.first?.type, FileTransferFrameType.errorFrame)
        XCTAssertEqual(try FileTransferControl.decode(FTErrorFrame.self, from: out[0]).reason, "window_mismatch")

        let missingParent = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try accept(missingParent, offer: offer, destination: destination, pin: pin)
        let parentless = try FileTransferManifestWindow.make(window: 0, entries: [
            FileTransferManifestEntry(index: 0, entryID: "d", relativePath: "sub/f.bin", type: FileTransferProtocol.entryFile, size: 1)
        ])
        let parentOut = try missingParent.feed(manifestFrame(parentless), peerPin: pin)
        XCTAssertEqual(try FileTransferControl.decode(FTErrorFrame.self, from: parentOut[0]).reason, "parent_directory_missing")

        let duplicate = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try accept(duplicate, offer: offer, destination: destination, pin: pin)
        let repeated = try FileTransferManifestWindow.make(window: 0, entries: [
            FileTransferManifestEntry(index: 0, entryID: "a", relativePath: "f.bin", type: FileTransferProtocol.entryFile, size: 1),
            FileTransferManifestEntry(index: 1, entryID: "b", relativePath: "f.bin", type: FileTransferProtocol.entryFile, size: 1)
        ])
        let duplicateOut = try duplicate.feed(manifestFrame(repeated), peerPin: pin)
        XCTAssertEqual(try FileTransferControl.decode(FTErrorFrame.self, from: duplicateOut[0]).reason, "duplicate_path")
    }

    func testManifestDigestMismatchIsReportedAsATerminalFailure() throws {
        let destination = try temporaryDirectory()
        let pin = makeIdentity("sender").pin
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let data = Data((0..<200_000).map { UInt8($0 % 251) })
        let modified: Int64 = 1_790_000_000
        let entry = FileTransferManifestEntry(
            index: 0, entryID: "f", relativePath: "f.bin",
            type: FileTransferProtocol.entryFile, size: Int64(data.count), modifiedUnix: modified
        )
        let offer = flatOffer()
        _ = try accept(receiver, offer: offer, destination: destination, pin: pin)

        let window = try FileTransferManifestWindow.make(window: 0, entries: [entry])
        _ = try receiver.feed(manifestFrame(window), peerPin: pin)

        let chunkSize = offer.chunkSize
        var offset = 0
        var chunkIndex = 0
        while offset < data.count {
            let length = min(chunkSize, data.count - offset)
            let slice = data.subdata(in: offset..<offset + length)
            let chunk = try FileTransferFrames.makeChunk(
                entryIndex: 0, chunkIndex: Int32(chunkIndex),
                digest: FileTransferHashing.sha256(slice), data: slice, length: slice.count
            )
            _ = try receiver.feed(chunk, peerPin: pin)
            offset += length
            chunkIndex += 1
        }
        _ = try receiver.feed(try control(
            FileTransferFrameType.entryComplete,
            FTEntryComplete(entry: 0, ok: true, sha256: FileTransferHashing.sha256Hex(data),
                            size: Int64(data.count), modifiedUnix: modified)
        ), peerPin: pin)

        let badEnd = FileTransferManifestEnd(
            totalFiles: 1, totalDirectories: 0, totalBytes: Int64(data.count),
            windows: 1, manifestDigest: String(repeating: "0", count: 64)
        )
        let out = try receiver.feed(endFrame(badEnd), peerPin: pin)
        XCTAssertEqual(receiver.state, .failed)
        XCTAssertEqual(receiver.result.reason, "manifest_digest_mismatch")
        XCTAssertEqual(out.first?.type, FileTransferFrameType.taskState)
    }

    func testResumeAcknowledgementReportsChunksAlreadyOnDisk() throws {
        let destination = try temporaryDirectory()
        let pin = makeIdentity("sender").pin
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        let data = Data((0..<200_000).map { UInt8($0 % 251) })
        let entry = FileTransferManifestEntry(
            index: 0, entryID: "f", relativePath: "f.bin",
            type: FileTransferProtocol.entryFile, size: Int64(data.count), modifiedUnix: 1_790_000_000
        )
        _ = try accept(receiver, offer: flatOffer(), destination: destination, pin: pin)

        let part = destination.appendingPathComponent("f.bin").path + FileTransferDirectWriter.partSuffix
        let chunkSize = FileTransferProtocol.minimumChunkSize
        try data.prefix(chunkSize + 1_000).write(to: URL(fileURLWithPath: part))

        let window = try FileTransferManifestWindow.make(window: 0, entries: [entry])
        let out = try receiver.feed(manifestFrame(window), peerPin: pin)
        let ack = try FileTransferControl.decode(FTManifestWindowAck.self, from: out[0])
        XCTAssertEqual(ack.window, 0)
        XCTAssertEqual(ack.received, [FTReceivedEntry(entry: 0, chunks: [0])])
        XCTAssertEqual(
            (try FileManager.default.attributesOfItem(atPath: part)[.size] as? NSNumber)?.int64Value,
            Int64(chunkSize)
        )
    }

    func testCancelDuringReceptionMarksBothSidesCancelled() throws {
        let destination = try temporaryDirectory()
        let pin = makeIdentity("sender").pin
        let receiver = FileTransferOfferReceiverSession(local: makeIdentity("receiver"))
        _ = try accept(receiver, offer: flatOffer(), destination: destination, pin: pin)
        receiver.cancel()
        XCTAssertEqual(receiver.state, .cancelled)
        XCTAssertTrue(receiver.isComplete)
        let out = try receiver.feed(FileTransferFrame(type: FileTransferFrameType.ping), peerPin: pin)
        XCTAssertTrue(out.isEmpty, "A finished session ignores further traffic")
    }
}
