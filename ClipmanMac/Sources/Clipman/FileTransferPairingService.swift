import ClipmanCore
import Foundation
import Network

private final class DecisionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var decision: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Owns the pairing listener and drives both pairing varieties over real TLS
/// connections. Trust-store writes happen only after a proof verifies.
public final class FileTransferPairingService: @unchecked Sendable {
    private let identity: FileTransferIdentity
    private let trustStore: FileTransferTrustStore
    private let lock = NSLock()
    private var listener: FileTransferListener?
    private var window: FileTransferPairingWindow?
    private var requestState = FileTransferPairRequestState()
    private var pendingDecision: DecisionBox?
    private var pendingSignal: DispatchSemaphore?

    public var onPairRequest: (@Sendable (FileTransferPairRequest, @escaping @Sendable (Bool) -> Void) -> Void)?
    public var onPaired: (@Sendable (FTPairingResult) -> Void)?
    /// A verified file-transfer connection. The pin is already known from the TLS handshake and
    /// the greeting has already been read so the transfer layer can resume mid-handshake.
    public var onTransfer: (@Sendable (FileTransferConnection, String, FileTransferFrame) -> Void)?
    /// A `file-transfer/2` offer connection (`mode=offer`). Only reached when the greeting names
    /// the v2 protocol; the transfer service applies its own admission gate before the dialog.
    public var onOffer: (@Sendable (FileTransferConnection, String, FileTransferFrame) -> Void)?
    /// A `file-transfer/3` clip announcement (`mode=clip_meta`).
    public var onClipMeta: (@Sendable (FileTransferConnection, String, FileTransferFrame) -> Void)?
    /// A `file-transfer/3` pull download (`mode=pull`).
    public var onPull: (@Sendable (FileTransferConnection, String, FileTransferFrame) -> Void)?
    public var onLog: (@Sendable (String) -> Void)?

    init(identity: FileTransferIdentity, trustStore: FileTransferTrustStore) {
        self.identity = identity
        self.trustStore = trustStore
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private var localIdentity: FTPairingEndpointIdentity {
        FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
    }

    public func startListening(port: UInt16 = 0, onReady: @escaping @Sendable (UInt16?) -> Void) throws {
        if let listener {
            onReady(listener.port)
            return
        }
        guard let secIdentity = identity.secIdentity else { throw FileTransferTransportError.notReady }
        let policy = FileTransferTLSPolicy(
            localIdentity: secIdentity,
            pinnedPeer: nil,
            requireClientCertificate: true
        )
        let listener = try FileTransferListener(port: port, policy: policy)
        listener.onConnection = { [weak self] connection in
            self?.handleInbound(connection)
        }
        listener.onReady = onReady
        listener.start()
        self.listener = listener
    }

    /// Starts the listener on demand so a device can be paired even while automatic file transfer
    /// is off. Returns the bound port, or nil when the listener could not start yet.
    @discardableResult
    public func ensureRunningForPairing() -> UInt16? {
        if let listener { return listener.port }
        do {
            try startListening(port: 0) { _ in }
            return listener?.port
        } catch {
            onLog?("The file-transfer listener could not start: \(error.localizedDescription)")
            return nil
        }
    }

    public func stopListening() {
        listener?.cancel()
        listener = nil
    }

    @discardableResult
    public func beginPairing() -> String {
        lock.lock()
        let window = FileTransferPairingWindow()
        self.window = window
        lock.unlock()
        return window.code
    }

    public func endPairing() {
        lock.lock()
        window = nil
        lock.unlock()
    }

    /// Resolves the approval prompt shown by `onPairRequest`.
    public func approve(_ approved: Bool) {
        lock.lock()
        let box = pendingDecision
        let signal = pendingSignal
        pendingDecision = nil
        pendingSignal = nil
        lock.unlock()
        box?.decision = approved
        signal?.signal()
    }

    // MARK: - Outbound

    public func pairWith(address: String, port: UInt16, code: String, listenPort: Int = 0) async -> FTPairingResult {
        guard let secIdentity = identity.secIdentity else {
            return .failure("server_certificate_missing", "The local file-transfer identity is unavailable.")
        }
        let policy = FileTransferTLSPolicy(
            localIdentity: secIdentity, pinnedPeer: nil
        )
        do {
            let connection = try FileTransferConnector.connect(host: address, port: port, policy: policy)
            try await start(connection)
            let peerPin = connection.peerPin
            guard peerPin.count == 64 else {
                connection.cancel()
                return .failure("peer_certificate_missing", "The other device did not present a valid certificate.")
            }
            let initiator = FTPairingInitiator(flow: .code, local: localIdentity, code: code, listenPort: listenPort)
            var outgoing: FileTransferFrame? = try initiator.start()
            while initiator.result == nil {
                if let outgoing { try await send(outgoing, on: connection) }
                guard let reply = try await read(from: connection) else { break }
                outgoing = try initiator.handle(reply, peerPin: peerPin).first
            }
            let result = initiator.result ?? .failure("pairing_cancelled", "The other device closed the pairing request.")
            return try finish(result, address: address)
        } catch {
            return .failure("pairing_connection_failed", "Paxclip could not reach the other device: \(error.localizedDescription)")
        }
    }

    public func requestPair(address: String, port: UInt16, expectedPin: String? = nil) async -> FTPairingResult {
        guard let secIdentity = identity.secIdentity else {
            return .failure("server_certificate_missing", "The local file-transfer identity is unavailable.")
        }
        let policy = FileTransferTLSPolicy(
            localIdentity: secIdentity, pinnedPeer: expectedPin
        )
        do {
            let connection = try FileTransferConnector.connect(host: address, port: port, policy: policy)
            try await start(connection)
            let peerPin = connection.peerPin
            guard peerPin.count == 64 else {
                connection.cancel()
                return .failure("peer_certificate_missing", "The other device did not present a valid certificate.")
            }
            let initiator = FTPairingInitiator(
                flow: .request, local: localIdentity, listenPort: Int(listener?.port ?? 0),
                expectedPin: expectedPin
            )
            var outgoing: FileTransferFrame? = try initiator.start()
            while initiator.result == nil {
                if let outgoing { try await send(outgoing, on: connection) }
                guard let reply = try await read(from: connection) else { break }
                outgoing = try initiator.handle(reply, peerPin: peerPin).first
            }
            let result = initiator.result ?? .failure("pairing_cancelled", "The other device closed the pairing request.")
            return try finish(result, address: address)
        } catch {
            return .failure("pairing_connection_failed", "Paxclip could not reach the other device: \(error.localizedDescription)")
        }
    }

    private func finish(_ result: FTPairingResult, address: String = "") throws -> FTPairingResult {
        guard result.succeeded else { return result }
        try trustStore.upsert(
            pin: result.peerPin,
            deviceID: result.peerDeviceID,
            name: result.peerName,
            address: address,
            port: result.peerPort
        )
        onPaired?(result)
        return result
    }

    // MARK: - Inbound

    private func handleInbound(_ connection: FileTransferConnection) {
        let remote = connection.remoteAddress
        if !remote.isEmpty && !FileTransferLocalNetworkPolicy.isAllowedLiteral(remote) {
            connection.cancel()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.start(connection)
                // Pairing flows finish inside this scope, so the connection belongs to them.
                // A transfer is handed off to the transfer service, which owns it from here on.
                var ownsConnection = true
                defer { if ownsConnection { connection.cancel() } }
                let peerPin = connection.peerPin
                guard peerPin.count == 64 else {
                    try? await self.send(FTHelloAck.refusal(
                        mode: "transfer", reason: "peer_certificate_missing",
                        message: "The connecting device did not present a valid certificate."
                    ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
                    return
                }
                guard let first = try await self.read(from: connection),
                      first.type == FileTransferFrameType.hello else {
                    try? await self.send(FTHelloAck.refusal(
                        mode: "transfer", reason: "hello_missing",
                        message: "The connecting device did not identify itself."
                    ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
                    return
                }
                let hello = try FileTransferControl.decode(FTHello.self, from: first)
                switch hello.mode {
                case "pair":
                    try await self.acceptCodePairing(connection, hello: hello, peerPin: peerPin)
                case "pair_request":
                    try await self.acceptRequestPairing(connection, hello: hello, peerPin: peerPin)
                case "transfer":
                    ownsConnection = false
                    self.onTransfer?(connection, peerPin, first)
                case FileTransferProtocol.modeOffer:
                    // The v2 offer path has its own admission gate and dialog in the transfer
                    // service, so the pairing layer only hands the verified connection over.
                    ownsConnection = false
                    self.onOffer?(connection, peerPin, first)
                case FileTransferProtocol.modeClipMeta:
                    ownsConnection = false
                    self.onClipMeta?(connection, peerPin, first)
                case FileTransferProtocol.modePull:
                    ownsConnection = false
                    self.onPull?(connection, peerPin, first)
                default:
                    try await self.send(FTHelloAck.refusal(
                        mode: "transfer", reason: "pair_required",
                        message: "This device is not paired with Paxclip here."
                    ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
                }
            } catch {
                self.onLog?("Inbound pairing connection failed: \(error.localizedDescription)")
            }
        }
    }

    private func acceptCodePairing(
        _ connection: FileTransferConnection,
        hello: FTHello,
        peerPin: String
    ) async throws {
        let (open, code) = withLock { (window?.isOpen() ?? false, window?.code ?? "") }
        guard open else {
            try await send(FTHelloAck.refusal(
                mode: "pair", reason: "pairing_closed",
                message: "Start pairing on this device first, then enter the code it shows."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }

        let acceptor = FTPairingAcceptor(flow: .code, local: localIdentity, code: code)
        var current: FileTransferFrame = try FileTransferControl.frame(type: FileTransferFrameType.hello, hello)
        while acceptor.result == nil {
            for reply in try acceptor.handle(current, peerPin: peerPin, peerAddress: connection.remoteAddress) {
                try await send(reply, on: connection)
            }
            if acceptor.result != nil { break }
            guard let next = try await read(from: connection) else { break }
            current = next
        }

        withLock {
            if let result = acceptor.result, result.succeeded { window = nil }
            else if window != nil { window?.noteFailure() }
        }
        if let result = acceptor.result { _ = try? finish(result, address: connection.remoteAddress) }
    }

    private func acceptRequestPairing(
        _ connection: FileTransferConnection,
        hello: FTHello,
        peerPin: String
    ) async throws {
        let request = FileTransferPairRequest(
            deviceID: FileTransferCertificate.deviceID(forPin: peerPin),
            deviceName: hello.deviceName,
            address: connection.remoteAddress,
            certificatePin: peerPin
        )
        let canBegin = withLock { requestState.begin(request) }
        guard canBegin else {
            try await send(FTHelloAck.refusal(
                mode: "pair_request", reason: "pairing_busy",
                message: "Another pairing request is already waiting on this device."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }
        defer {
            withLock { requestState.clear() }
        }

        let decision = DecisionBox()
        let signal = DispatchSemaphore(value: 0)
        withLock {
            pendingDecision = decision
            pendingSignal = signal
        }
        let acceptor = FTPairingAcceptor(flow: .request, local: localIdentity, approve: { _ in
            if signal.wait(timeout: .now() + FileTransferPairRequestState.approvalSeconds) == .timedOut {
                return false
            }
            return decision.decision
        })
        onPairRequest?(request) { approved in
            decision.decision = approved
            signal.signal()
        }

        var current: FileTransferFrame = try FileTransferControl.frame(type: FileTransferFrameType.hello, hello)
        while acceptor.result == nil {
            for reply in try acceptor.handle(current, peerPin: peerPin, peerAddress: connection.remoteAddress) {
                try await send(reply, on: connection)
            }
            if acceptor.result != nil { break }
            guard let next = try await read(from: connection) else { break }
            current = next
        }
        if let result = acceptor.result { _ = try? finish(result, address: connection.remoteAddress) }
    }

    // MARK: - Async wrappers

    private func start(_ connection: FileTransferConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.start { continuation.resume(with: $0) }
        }
    }

    private func send(_ frame: FileTransferFrame, on connection: FileTransferConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(frame) { continuation.resume(with: $0) }
        }
    }

    private func read(from connection: FileTransferConnection) async throws -> FileTransferFrame? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<FileTransferFrame?, Error>) in
            connection.readFrame { continuation.resume(with: $0) }
        }
    }
}

extension FTHelloAck {
    func frame(ofType type: UInt8) throws -> FileTransferFrame {
        try FileTransferControl.frame(type: type, self)
    }
}
