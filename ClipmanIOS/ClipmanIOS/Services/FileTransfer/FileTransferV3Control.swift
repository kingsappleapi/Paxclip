import Foundation

/// `FILE_CLIP_META_ACK` (frame 27).
public struct FTClipMetaAck: Codable, Sendable, Equatable {
    public var protocolID: String
    public var clipID: String
    public var accepted: Bool
    public var alreadyCached: Bool
    public var reason: String?
    public var message: String?

    private enum CodingKeys: String, CodingKey {
        case protocolID = "protocol"
        case clipID = "clip_id"
        case accepted
        case alreadyCached = "already_cached"
        case reason
        case message
    }

    public init(
        clipID: String,
        accepted: Bool,
        alreadyCached: Bool = false,
        reason: String? = nil,
        message: String? = nil,
        protocolID: String = FileTransferProtocol.protocolIDV3
    ) {
        self.protocolID = protocolID
        self.clipID = clipID
        self.accepted = accepted
        self.alreadyCached = alreadyCached
        self.reason = reason
        self.message = message
    }
}

/// `CHUNK_REQUEST` load in a v3 `pull` session (frame 5, JSON instead of 8 binary bytes).
public struct FTPullChunkRequest: Codable, Sendable, Equatable {
    public var transferID: String
    public var entryIndex: Int
    public var fromChunk: Int
    public var count: Int

    private enum CodingKeys: String, CodingKey {
        case transferID = "transfer_id"
        case entryIndex = "entry_index"
        case fromChunk = "from_chunk"
        case count
    }

    public init(transferID: String, entryIndex: Int, fromChunk: Int, count: Int) {
        self.transferID = transferID
        self.entryIndex = entryIndex
        self.fromChunk = fromChunk
        self.count = count
    }
}

/// `ENTRY_COMPLETE` request from the puller asking the sender to verify one whole file.
public struct FTPullVerifyRequest: Codable, Sendable, Equatable {
    public var entry: Int
    public var verify: Bool

    public init(entry: Int, verify: Bool = true) {
        self.entry = entry
        self.verify = verify
    }
}

/// `ENTRY_COMPLETE` answer from the sender of a pulled clip.
public struct FTPullEntryAnswer: Codable, Sendable, Equatable {
    public var entry: Int
    public var ok: Bool
    public var sha256: String?
    public var size: Int64?
    public var reason: String?
    public var message: String?

    public init(
        entry: Int,
        ok: Bool,
        sha256: String? = nil,
        size: Int64? = nil,
        reason: String? = nil,
        message: String? = nil
    ) {
        self.entry = entry
        self.ok = ok
        self.sha256 = sha256
        self.size = size
        self.reason = reason
        self.message = message
    }
}

/// Builds a v3 greeting with the frozen capability order.
public func ftV3Hello(
    mode: String,
    local: FTPairingEndpointIdentity,
    transferID: String,
    listenPort: Int? = nil
) -> FTHello {
    FTHello(
        mode: mode,
        deviceID: local.deviceID,
        deviceName: local.name,
        transferID: transferID,
        listenPort: listenPort,
        caps: FileTransferProtocol.capabilitiesV3,
        protocolID: FileTransferProtocol.protocolIDV3
    )
}

public func ftV3HelloAckOK(
    mode: String,
    local: FTPairingEndpointIdentity
) -> FTHelloAck {
    FTHelloAck(
        mode: mode,
        ok: true,
        deviceID: local.deviceID,
        deviceName: local.name,
        protocolID: FileTransferProtocol.protocolIDV3
    )
}

public enum FileTransferV3JSON {
    public static func object(from frame: FileTransferFrame) -> [String: Any]? {
        guard let data = frame.payload.isEmpty ? Data("{}".utf8) : Optional(frame.payload),
              let value = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return value as? [String: Any]
    }

    public static func frame<T: Encodable>(type: UInt8, _ value: T) throws -> FileTransferFrame {
        let data = try JSONEncoder().encode(value)
        return FileTransferFrame(type: type, payload: data)
    }
}

/// One verified file reported back by the receiver in a Cut confirmation.
public struct FTCutConfirmEntry: Codable, Sendable, Equatable {
    public var entryIndex: Int
    public var sha256: String
    public var size: Int64

    private enum CodingKeys: String, CodingKey {
        case entryIndex = "entry_index"
        case sha256
        case size
    }

    public init(entryIndex: Int, sha256: String, size: Int64) {
        self.entryIndex = entryIndex
        self.sha256 = sha256
        self.size = size
    }
}

/// `FILE_CLIP_CUT_CONFIRM` (frame 28): a receiver's receipt that every file of a cut clip is safely
/// stored in its cache. The sender deletes its sources only after validating this receipt.
public struct FTClipCutConfirm: Codable, Sendable, Equatable {
    public var protocolID: String
    public var clipID: String
    public var confirmed: Bool
    public var entries: [FTCutConfirmEntry]
    public var reason: String?
    public var message: String?

    private enum CodingKeys: String, CodingKey {
        case protocolID = "protocol"
        case clipID = "clip_id"
        case confirmed
        case entries
        case reason
        case message
    }

    public init(
        clipID: String,
        confirmed: Bool,
        entries: [FTCutConfirmEntry] = [],
        reason: String? = nil,
        message: String? = nil,
        protocolID: String = FileTransferProtocol.protocolIDV3
    ) {
        self.protocolID = protocolID
        self.clipID = clipID
        self.confirmed = confirmed
        self.entries = entries
        self.reason = reason
        self.message = message
    }
}
