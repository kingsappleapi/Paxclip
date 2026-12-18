import Foundation

/// Encodes/decodes the JSON payloads of control frames. Key spellings are the
/// cross-client contract from `docs/file-transfer/01-protocol.md`; optional
/// fields are omitted rather than emitted as null.
public enum FileTransferControl {
    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    public static let decoder = JSONDecoder()

    public static func json<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func decode<T: Decodable>(_ type: T.Type, from frame: FileTransferFrame) throws -> T {
        try decoder.decode(type, from: frame.payload)
    }

    public static func frame<T: Encodable>(type: UInt8, _ value: T) throws -> FileTransferFrame {
        FileTransferFrame(type: type, payload: Data(try json(value).utf8))
    }

    public static let empty: String = "{}"
}

public struct FTHello: Codable, Sendable, Equatable {
    public var protocolID: String
    public var mode: String
    public var deviceID: String
    public var deviceName: String
    public var transferID: String?
    public var eph: String?
    public var listenPort: Int?
    /// v3 capability tokens; absent on v1/v2 greetings.
    public var caps: [String]?

    private enum CodingKeys: String, CodingKey {
        case protocolID = "protocol"
        case mode
        case deviceID = "device_id"
        case deviceName = "device_name"
        case transferID = "transfer_id"
        case eph
        case listenPort = "listen_port"
        case caps
    }

    public init(
        mode: String,
        deviceID: String,
        deviceName: String,
        transferID: String? = nil,
        eph: String? = nil,
        listenPort: Int? = nil,
        caps: [String]? = nil,
        protocolID: String = FileTransferProtocol.protocolID
    ) {
        self.protocolID = protocolID
        self.mode = mode
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.transferID = transferID
        self.eph = eph
        self.listenPort = listenPort
        self.caps = caps
    }
}

public struct FTHelloAck: Codable, Sendable, Equatable {
    public var protocolID: String
    public var mode: String
    public var ok: Bool
    public var reason: String?
    public var message: String?
    public var deviceID: String?
    public var deviceName: String?
    public var eph: String?
    public var alreadyPaired: Bool?
    public var state: String?
    /// `HELLO_ACK.capabilities` of `file-transfer/2`. A missing array means the peer only
    /// speaks v1, so direct send must stop with `direct_send_unsupported`.
    public var capabilities: [String]?

    private enum CodingKeys: String, CodingKey {
        case protocolID = "protocol"
        case mode
        case ok
        case reason
        case message
        case deviceID = "device_id"
        case deviceName = "device_name"
        case eph
        case alreadyPaired = "already_paired"
        case state
        case capabilities
    }

    public init(
        mode: String,
        ok: Bool,
        reason: String? = nil,
        message: String? = nil,
        deviceID: String? = nil,
        deviceName: String? = nil,
        eph: String? = nil,
        alreadyPaired: Bool? = nil,
        state: String? = nil,
        capabilities: [String]? = nil,
        protocolID: String = FileTransferProtocol.protocolID
    ) {
        self.protocolID = protocolID
        self.mode = mode
        self.ok = ok
        self.reason = reason
        self.message = message
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.eph = eph
        self.alreadyPaired = alreadyPaired
        self.state = state
        self.capabilities = capabilities
    }

    public static func refusal(mode: String, reason: String, message: String) -> FTHelloAck {
        FTHelloAck(mode: mode, ok: false, reason: reason, message: message)
    }
}

public struct FTPairProof: Codable, Sendable, Equatable {
    public var proof: String
    public init(proof: String) { self.proof = proof }
}

public struct FTPairResult: Codable, Sendable, Equatable {
    public var ok: Bool
    public var deviceID: String?
    public var deviceName: String?
    public var reason: String?
    public var message: String?

    private enum CodingKeys: String, CodingKey {
        case ok
        case deviceID = "device_id"
        case deviceName = "device_name"
        case reason
        case message
    }

    public init(ok: Bool, deviceID: String? = nil, deviceName: String? = nil, reason: String? = nil, message: String? = nil) {
        self.ok = ok
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.reason = reason
        self.message = message
    }

    public static func refusal(reason: String, message: String) -> FTPairResult {
        FTPairResult(ok: false, reason: reason, message: message)
    }
}

public struct FTEmptyPayload: Codable, Sendable, Equatable {
    public init() {}
}

public struct FTErrorFrame: Codable, Sendable, Equatable {
    public var reason: String
    public var message: String
    public init(reason: String, message: String) {
        self.reason = reason
        self.message = message
    }
}

public struct FTTaskState: Codable, Sendable, Equatable {
    public var transferID: String
    public var state: String
    public var bytesReceived: Int64
    public var reason: String?
    public var message: String?

    private enum CodingKeys: String, CodingKey {
        case transferID = "transfer_id"
        case state
        case bytesReceived = "bytes_received"
        case reason
        case message
    }

    public init(transferID: String, state: FileTransferTaskState, bytesReceived: Int64 = 0, reason: String? = nil, message: String? = nil) {
        self.transferID = transferID
        self.state = state.wireValue
        self.bytesReceived = bytesReceived
        self.reason = reason
        self.message = message
    }
}

public struct FTReceivedEntry: Codable, Sendable, Equatable {
    public var entry: Int
    public var chunks: [Int64]
    public init(entry: Int, chunks: [Int64]) {
        self.entry = entry
        self.chunks = chunks
    }
}

public struct FTManifestResult: Codable, Sendable, Equatable {
    public var accepted: Bool
    public var transferID: String
    public var protocolID: String
    public var reason: String?
    public var message: String?
    public var received: [FTReceivedEntry]

    private enum CodingKeys: String, CodingKey {
        case accepted
        case transferID = "transfer_id"
        case protocolID = "protocol"
        case reason
        case message
        case received
    }

    public init(accepted: Bool, transferID: String, reason: String? = nil, message: String? = nil, received: [FTReceivedEntry] = []) {
        self.accepted = accepted
        self.transferID = transferID
        self.protocolID = FileTransferProtocol.protocolID
        self.reason = reason
        self.message = message
        self.received = received
    }
}

public struct FTChunkResult: Codable, Sendable, Equatable {
    public var entry: Int
    public var chunk: Int
    public var ok: Bool
    public var reason: String?
    public var message: String?

    public init(entry: Int, chunk: Int, ok: Bool, reason: String? = nil, message: String? = nil) {
        self.entry = entry
        self.chunk = chunk
        self.ok = ok
        self.reason = reason
        self.message = message
    }
}

public struct FTEntryComplete: Codable, Sendable, Equatable {
    public var entry: Int
    public var ok: Bool
    public var reason: String?
    public var message: String?
    /// v2 rolling digest over the bytes the sender actually read. Absent on v1, whose
    /// integrity came from the pre-hashed manifest instead.
    public var sha256: String?
    public var size: Int64?
    public var modifiedUnix: Int64?

    private enum CodingKeys: String, CodingKey {
        case entry
        case ok
        case reason
        case message
        case sha256
        case size
        case modifiedUnix = "modified_unix"
    }

    public init(
        entry: Int,
        ok: Bool,
        reason: String? = nil,
        message: String? = nil,
        sha256: String? = nil,
        size: Int64? = nil,
        modifiedUnix: Int64? = nil
    ) {
        self.entry = entry
        self.ok = ok
        self.reason = reason
        self.message = message
        self.sha256 = sha256
        self.size = size
        self.modifiedUnix = modifiedUnix
    }
}

/// `OFFER_RESULT` of `file-transfer/2`: the receiver's answer. Only `accepted: true`
/// unlocks the manifest and chunk frames.
public struct FTOfferResult: Codable, Sendable, Equatable {
    public var accepted: Bool
    public var reason: String?
    public var message: String?

    public init(accepted: Bool, reason: String? = nil, message: String? = nil) {
        self.accepted = accepted
        self.reason = reason
        self.message = message
    }
}

/// `MANIFEST_WINDOW_ACK`: the chunk indexes the receiver already holds for this window.
/// The sender uses it to skip resume blocks without waiting for the whole table.
public struct FTManifestWindowAck: Codable, Sendable, Equatable {
    public var window: Int
    public var received: [FTReceivedEntry]

    public init(window: Int, received: [FTReceivedEntry] = []) {
        self.window = window
        self.received = received
    }
}
