import Foundation
import Network
import Security

public enum FileTransferTransportError: Error, LocalizedError {
    case peerRejected
    case connectionClosed
    case notReady
    case nonLocalNetworkAddress(String)

    public var errorDescription: String? {
        switch self {
        case .peerRejected: return "The other device's certificate did not match its pinned identity."
        case .connectionClosed: return "The connection closed before the transfer finished."
        case .notReady: return "The connection is not ready."
        case .nonLocalNetworkAddress(let host):
            return "Connections to \"\(host)\" are blocked because Paxclip only allows local-network addresses."
        }
    }
}

/// TLS policy for one direct connection. Pin verification replaces system
/// trust: the leaf certificate DER is hashed and compared to the device pin.
public struct FileTransferTLSPolicy {
    public let localIdentity: SecIdentity
    /// Nil accepts any peer with a well-formed pin (numeric-code pairing),
    /// recording it through `onPeerPin` for the handshake to use.
    public let pinnedPeer: String?
    public let requireClientCertificate: Bool
    public let onPeerPin: (@Sendable (String) -> Void)?

    public init(
        localIdentity: SecIdentity,
        pinnedPeer: String? = nil,
        requireClientCertificate: Bool = false,
        onPeerPin: (@Sendable (String) -> Void)? = nil
    ) {
        self.localIdentity = localIdentity
        self.pinnedPeer = pinnedPeer
        self.requireClientCertificate = requireClientCertificate
        self.onPeerPin = onPeerPin
    }
}

private func fileTransferTLSParameters(_ policy: FileTransferTLSPolicy, queue: DispatchQueue) throws -> NWParameters {
    let tls = NWProtocolTLS.Options()
    guard let identity = sec_identity_create(policy.localIdentity) else {
        throw FileTransferTransportError.notReady
    }
    sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
    sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
    if policy.requireClientCertificate {
        sec_protocol_options_set_peer_authentication_required(tls.securityProtocolOptions, true)
    }

    let expected = policy.pinnedPeer
    let onPin = policy.onPeerPin
    sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
        let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
        guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
              let leaf = chain.first,
              let der = SecCertificateCopyData(leaf) as Data? else {
            complete(false)
            return
        }
        let pin = FileTransferCertificate.pin(certificateDER: der)
        guard pin.count == 64 else {
            complete(false)
            return
        }
        onPin?(pin)
        if let expected, !expected.isEmpty {
            complete(pin.caseInsensitiveCompare(expected) == .orderedSame)
            return
        }
        complete(true)
    }, queue)

    return NWParameters(tls: tls)
}

/// A single TLS connection with length-prefixed frame IO. The frame buffer is
/// owned by the connection's serial queue, so callers never parse partial data.
public final class FileTransferConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let stateLock = NSLock()
    private var _peerPin = ""
    private var buffer = Data()
    private var startFinished = false
    private var startResult: Result<Void, Error>?
    private var startCompletion: (@Sendable (Result<Void, Error>) -> Void)?

    public var peerPin: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _peerPin
    }

    private func setPeerPin(_ value: String) {
        stateLock.lock()
        _peerPin = value
        stateLock.unlock()
    }

    private func extractPeerPin() -> String {
        guard let tlsMetadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return ""
        }
        var leafDER: Data?
        let accessed = sec_protocol_metadata_access_peer_certificate_chain(tlsMetadata.securityProtocolMetadata) { certificate in
            guard leafDER == nil else { return }
            let secCert = sec_certificate_copy_ref(certificate).takeRetainedValue()
            leafDER = SecCertificateCopyData(secCert) as Data?
        }
        guard accessed, let der = leafDER else { return "" }
        let pin = FileTransferCertificate.pin(certificateDER: der)
        return pin.count == 64 ? pin : ""
    }

    private var onCancel: (@Sendable () -> Void)?

    init(connection: NWConnection, queue: DispatchQueue, onCancel: (@Sendable () -> Void)? = nil) {
        self.connection = connection
        self.queue = queue
        self.onCancel = onCancel
    }

    /// Idempotent: the pairing listener starts an inbound connection before handing it to the
    /// transfer layer, so a second call must report the already-known outcome instead of waiting
    /// for a state update that will never arrive.
    func start(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        if startFinished {
            completion(startResult ?? .failure(FileTransferTransportError.notReady))
            return
        }
        startCompletion = completion
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.startFinished else { return }
            switch state {
            case .ready:
                let pin = self.extractPeerPin()
                guard pin.count == 64 else {
                    self.connection.cancel()
                    self.finishStart(.failure(FileTransferTransportError.peerRejected))
                    return
                }
                self.setPeerPin(pin)
                self.finishStart(.success(()))
            case .failed(let error):
                self.finishStart(.failure(error))
            case .cancelled:
                self.finishStart(.failure(FileTransferTransportError.connectionClosed))
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func finishStart(_ result: Result<Void, Error>) {
        guard !startFinished else { return }
        startFinished = true
        startResult = result
        startCompletion?(result)
    }

    func send(_ frame: FileTransferFrame, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        let data: Data
        do {
            data = try FileTransferFrames.write(type: frame.type, payload: frame.payload)
        } catch {
            completion(.failure(error))
            return
        }
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { completion(.failure(error)) } else { completion(.success(())) }
        })
    }

    func readFrame(completion: @escaping @Sendable (Result<FileTransferFrame?, Error>) -> Void) {
        pump(completion: completion)
    }

    deinit {
        let callback: (@Sendable () -> Void)?
        stateLock.lock()
        callback = onCancel
        onCancel = nil
        stateLock.unlock()
        callback?()
    }

    private func pump(completion: @escaping @Sendable (Result<FileTransferFrame?, Error>) -> Void) {
        let maxBufferedBytes = FileTransferProtocol.maximumFrameBytes + 4
        if buffer.count > maxBufferedBytes {
            connection.cancel()
            completion(.failure(FileTransferTransportError.connectionClosed))
            return
        }
        if FileTransferFrames.isFrameAvailable(buffer) {
            do {
                let frame = try FileTransferFrames.readOne(from: &buffer, allowCleanEnd: false)
                completion(.success(frame))
            } catch {
                completion(.failure(error))
            }
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if let error {
                completion(.failure(error))
                return
            }
            if let content {
                if buffer.count + content.count > maxBufferedBytes {
                    connection.cancel()
                    completion(.failure(FileTransferTransportError.connectionClosed))
                    return
                }
                buffer.append(content)
            }
            if isComplete {
                if buffer.isEmpty {
                    completion(.success(nil))
                } else {
                    completion(.failure(FileTransferTransportError.connectionClosed))
                }
                return
            }
            pump(completion: completion)
        }
    }

    var remoteAddress: String {
        if case .hostPort(let host, _) = connection.endpoint {
            return String(describing: host)
        }
        return ""
    }

    func cancel() {
        let callback: (@Sendable () -> Void)?
        stateLock.lock()
        callback = onCancel
        onCancel = nil
        stateLock.unlock()
        connection.cancel()
        callback?()
    }
}

extension FileTransferConnection {
    func startAsync() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            start { continuation.resume(with: $0) }
        }
    }

    func sendAsync(_ frame: FileTransferFrame) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(frame) { continuation.resume(with: $0) }
        }
    }

    func readFrameAsync() async throws -> FileTransferFrame? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<FileTransferFrame?, Error>) in
            readFrame { continuation.resume(with: $0) }
        }
    }
}

/// TLS listener for inbound pairing and (later) inbound transfers.
public final class FileTransferListener: @unchecked Sendable {
    public static let maxConcurrentConnections = 16
    public static let maxConnectionsPerHost = 4

    private let listener: NWListener
    private let queue: DispatchQueue
    private let connectionLock = NSLock()
    private var activeConnections = 0
    private var activeByHost: [String: Int] = [:]

    public var onConnection: (@Sendable (FileTransferConnection) -> Void)?

    private func tryAcquire(host: String) -> Bool {
        connectionLock.lock()
        defer { connectionLock.unlock() }
        guard activeConnections < Self.maxConcurrentConnections,
              (activeByHost[host] ?? 0) < Self.maxConnectionsPerHost else {
            return false
        }
        activeConnections += 1
        activeByHost[host, default: 0] += 1
        return true
    }

    private func release(host: String) {
        connectionLock.lock()
        activeConnections = max(0, activeConnections - 1)
        let next = (activeByHost[host] ?? 1) - 1
        if next <= 0 {
            activeByHost.removeValue(forKey: host)
        } else {
            activeByHost[host] = next
        }
        connectionLock.unlock()
    }

    public init(
        port: UInt16,
        policy: FileTransferTLSPolicy,
        bonjourName: String? = nil,
        bonjourTXT: [String: String] = [:],
        queue: DispatchQueue = DispatchQueue(label: "app.paxclip.ft.listener")
    ) throws {
        let parameters = try fileTransferTLSParameters(policy, queue: queue)
        let endpoint: NWEndpoint.Port
        if port == 0 {
            endpoint = .any
        } else if let fixed = NWEndpoint.Port(rawValue: port) {
            endpoint = fixed
        } else {
            throw FileTransferTransportError.notReady
        }
        listener = try NWListener(using: parameters, on: endpoint)
        self.queue = queue
        if let bonjourName, !bonjourName.isEmpty {
            var txt = Data()
            for key in bonjourTXT.keys.sorted() {
                var entry = Array("\(key)=\(bonjourTXT[key] ?? "")".utf8)
                if entry.count > 255 { entry = Array(entry.prefix(255)) }
                txt.append(UInt8(entry.count))
                txt.append(contentsOf: entry)
            }
            listener.service = NWListener.Service(
                name: bonjourName,
                type: "_clipman-file._tcp",
                domain: "local.",
                txtRecord: txt.isEmpty ? nil : txt
            )
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            guard case .hostPort(let host, _) = connection.endpoint else {
                connection.cancel()
                return
            }
            let remoteHost = String(describing: host)
            guard FileTransferLocalNetworkPolicy.isAllowedLiteral(remoteHost),
                  self.tryAcquire(host: remoteHost) else {
                connection.cancel()
                return
            }
            let wrapped = FileTransferConnection(connection: connection, queue: self.queue) { [weak self] in
                self?.release(host: remoteHost)
            }
            self.onConnection?(wrapped)
        }
    }

    public var onReady: (@Sendable (UInt16?) -> Void)?

    public func start() {
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.onReady?(self?.port)
            }
        }
        listener.start(queue: queue)
    }

    public func cancel() {
        listener.cancel()
    }

    public var port: UInt16? { listener.port?.rawValue }
}

public enum FileTransferNetworkAddresses {
    /// The first usable IPv4 address, preferring the primary interface.
    public static func primaryIPv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var fallback: String?
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            guard let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(cString: hostname)
            guard FileTransferLocalNetworkPolicy.isAllowedNonLoopbackIPv4(ip) else { continue }
            if fallback == nil { fallback = ip }
            if String(cString: interface.ifa_name) == "en0" { return ip }
        }
        return fallback
    }
}

public enum FileTransferConnector {
    public static func connect(
        host: String,
        port: UInt16,
        policy: FileTransferTLSPolicy,
        queue: DispatchQueue = DispatchQueue(label: "app.paxclip.ft.client")
    ) throws -> FileTransferConnection {
        let resolved = try FileTransferLocalNetworkPolicy.resolveLocalHost(host, port: port)
        let parameters = try fileTransferTLSParameters(policy, queue: queue)
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw FileTransferTransportError.notReady
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(resolved.numericIP), port: endpointPort)
        return FileTransferConnection(connection: NWConnection(to: endpoint, using: parameters), queue: queue)
    }
}
