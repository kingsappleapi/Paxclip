import Foundation

/// Frame numbers are part of the wire contract and mirror `src/FileTransferFrames.cs`.
/// Do not renumber these to match the Go backend: that implementation uses a
/// different table (see docs/file-transfer/01-protocol.md).
public enum FileTransferFrameType {
    public static let hello: UInt8 = 1
    public static let helloAck: UInt8 = 2
    public static let manifest: UInt8 = 3
    public static let manifestResult: UInt8 = 4
    /// Reserved pull request; this version answers `pull_unsupported`.
    public static let chunkRequest: UInt8 = 5
    public static let chunkData: UInt8 = 6
    public static let chunkResult: UInt8 = 7
    public static let entryComplete: UInt8 = 8
    public static let taskState: UInt8 = 9
    public static let cancel: UInt8 = 10
    public static let errorFrame: UInt8 = 11
    public static let ping: UInt8 = 12
    public static let pong: UInt8 = 13
    public static let pairProof: UInt8 = 14
    public static let pairResult: UInt8 = 15
    /// The other person approved a request-to-pair; proof exchange may start.
    public static let pairAccepted: UInt8 = 16
    /// `file-transfer/3` metadata announcement and its answer.
    public static let clipMeta: UInt8 = 26
    public static let clipMetaAck: UInt8 = 27
    /// `file-transfer/3` Cut receipt: the receiver committed every file to its cache.
    public static let clipCutConfirm: UInt8 = 28

    public static let chunkHeaderBytes = 44
}

/// Frame types introduced by `file-transfer/2`.
///
/// **Provisional numbers — do not rely on them until the contract owner rules.**
/// `docs/file-transfer/08-contract-freeze.md` §2 and `06-direct-send-adr.md` §3.1 assign
/// OFFER/OFFER_RESULT/MANIFEST_PART/MANIFEST_WINDOW_ACK/MANIFEST_END to types 16–20, but
/// type 16 is already `PAIR_ACCEPTED` in this package (asserted by
/// `FileTransferProtocolTests.testFrameNumbersMatchWindowsNotGo`) and in the Windows client.
/// `docs/file-transfer/09-macos-implementation-prompt.md` §5.1 forbids reusing 16–20 before
/// the owner decides between renumbering to 21–25 (option A) or mode-scoped sharing (option B).
/// This implementation keeps v1 untouched and uses 21–25 so that no two meanings share a
/// type byte; the conclusion report flags the conflict and asks for the ruling.
public enum FileTransferFrameTypeV2 {
    public static let offer: UInt8 = 21
    public static let offerResult: UInt8 = 22
    public static let manifestPart: UInt8 = 23
    public static let manifestWindowAck: UInt8 = 24
    public static let manifestEnd: UInt8 = 25
}

public struct FileTransferFrame: Sendable, Equatable {
    public let type: UInt8
    public let payload: Data

    public init(type: UInt8, payload: Data = Data()) {
        self.type = type
        self.payload = payload
    }

    public var payloadText: String {
        String(data: payload, encoding: .utf8) ?? ""
    }
}

public enum FileTransferFrameError: Error, Sendable, Equatable, CustomStringConvertible {
    case frameTooLarge
    case invalidLength
    case truncated
    case controlTooLarge
    case malformedChunk
    case malformedChunkRequest
    case invalidDigest

    public var description: String {
        switch self {
        case .frameTooLarge: return "A transfer frame exceeded the maximum frame size."
        case .invalidLength: return "A transfer frame declared an invalid length."
        case .truncated: return "The connection closed part way through a transfer frame."
        case .controlTooLarge: return "A control message exceeded the 1 MiB limit."
        case .malformedChunk: return "A chunk frame was malformed."
        case .malformedChunkRequest: return "A chunk request frame was malformed."
        case .invalidDigest: return "A chunk digest is required."
        }
    }
}

/// Length-prefixed framing: `uint32_be length` (type byte included), one type
/// byte, then the payload. Control messages are UTF-8 JSON; only `CHUNK_DATA`
/// carries bulk bytes. Ported from `src/FileTransferFrames.cs`.
public enum FileTransferFrames {
    public static func write(type: UInt8, payload: Data = Data()) throws -> Data {
        let total = payload.count + 1
        guard total <= FileTransferProtocol.maximumFrameBytes else {
            throw FileTransferFrameError.frameTooLarge
        }
        var output = Data()
        output.append(contentsOf: bigEndian(Int32(total)))
        output.append(type)
        output.append(payload)
        return output
    }

    public static func writeJSON(type: UInt8, json: String) throws -> Data {
        let payload = Data((json.isEmpty ? "{}" : json).utf8)
        guard payload.count <= FileTransferProtocol.maximumControlBytes else {
            throw FileTransferFrameError.controlTooLarge
        }
        return try write(type: type, payload: payload)
    }

    /// Reads one frame from the front of `buffer`, consuming its bytes.
    /// Returns nil only at a clean end of stream (no header bytes buffered).
    public static func readOne(from buffer: inout Data, allowCleanEnd: Bool) throws -> FileTransferFrame? {
        if buffer.count < 4 {
            if buffer.isEmpty && allowCleanEnd { return nil }
            throw FileTransferFrameError.truncated
        }
        // Network.framework can hand back Data slices with a non-zero startIndex,
        // so all offsets must be relative to buffer.startIndex.
        let start = buffer.startIndex
        let length = Int(readInt32(Array(buffer.prefix(4)), at: 0))
        guard length >= 1, length <= FileTransferProtocol.maximumFrameBytes else {
            throw FileTransferFrameError.invalidLength
        }
        guard buffer.count >= 4 + length else {
            throw FileTransferFrameError.truncated
        }
        let typeIndex = buffer.index(start, offsetBy: 4)
        let type = buffer[typeIndex]
        let payload = Data(buffer[buffer.index(typeIndex, offsetBy: 1) ..< buffer.index(typeIndex, offsetBy: length)])
        buffer.removeFirst(4 + length)
        if type != FileTransferFrameType.chunkData,
           payload.count > FileTransferProtocol.maximumControlBytes {
            throw FileTransferFrameError.controlTooLarge
        }
        return FileTransferFrame(type: type, payload: payload)
    }

    /// True when `buffer` already holds a complete frame (or an invalid header
    /// that `readOne` should reject). Lets a streaming transport wait for more
    /// bytes instead of mistaking a partial header for a truncated frame.
    public static func isFrameAvailable(_ buffer: Data) -> Bool {
        guard buffer.count >= 4 else { return false }
        let bytes = [UInt8](buffer.prefix(4))
        let length = Int(readInt32(bytes, at: 0))
        guard length >= 1, length <= FileTransferProtocol.maximumFrameBytes else { return true }
        return buffer.count >= 4 + length
    }

    public static func readAll(_ data: Data) throws -> [FileTransferFrame] {
        var buffer = data
        var frames: [FileTransferFrame] = []
        while let frame = try readOne(from: &buffer, allowCleanEnd: true) {
            frames.append(frame)
        }
        return frames
    }

    public struct Chunk: Sendable, Equatable {
        public let entryIndex: Int32
        public let chunkIndex: Int32
        public let digest: Data
        public let data: Data
        public let length: Int

        public init(entryIndex: Int32, chunkIndex: Int32, digest: Data, data: Data, length: Int) {
            self.entryIndex = entryIndex
            self.chunkIndex = chunkIndex
            self.digest = digest
            self.data = data
            self.length = length
        }
    }

    /// `uint32_be entry_index | uint32_be chunk_index | uint32_be data_length | sha256[32] | data`.
    public static func makeChunk(
        entryIndex: Int32,
        chunkIndex: Int32,
        digest: Data,
        data: Data,
        length: Int
    ) throws -> FileTransferFrame {
        guard digest.count == 32 else { throw FileTransferFrameError.invalidDigest }
        guard length >= 0, length <= data.count else { throw FileTransferFrameError.malformedChunk }
        var payload = Data()
        payload.append(contentsOf: bigEndian(entryIndex))
        payload.append(contentsOf: bigEndian(chunkIndex))
        payload.append(contentsOf: bigEndian(Int32(length)))
        payload.append(digest)
        if length > 0 { payload.append(data.prefix(length)) }
        guard payload.count + 1 <= FileTransferProtocol.maximumFrameBytes else {
            throw FileTransferFrameError.frameTooLarge
        }
        return FileTransferFrame(type: FileTransferFrameType.chunkData, payload: payload)
    }

    public static func parseChunk(_ frame: FileTransferFrame) throws -> Chunk {
        guard frame.type == FileTransferFrameType.chunkData,
              frame.payload.count >= FileTransferFrameType.chunkHeaderBytes else {
            throw FileTransferFrameError.malformedChunk
        }
        let bytes = [UInt8](frame.payload)
        let entryIndex = readInt32(bytes, at: 0)
        let chunkIndex = readInt32(bytes, at: 4)
        let length = Int(readInt32(bytes, at: 8))
        guard entryIndex >= 0, chunkIndex >= 0, length >= 0,
              length <= frame.payload.count - FileTransferFrameType.chunkHeaderBytes else {
            throw FileTransferFrameError.malformedChunk
        }
        let digest = Data(bytes[12 ..< 44])
        let data = Data(bytes[44 ..< (44 + length)])
        return Chunk(entryIndex: entryIndex, chunkIndex: chunkIndex, digest: digest, data: data, length: length)
    }

    public static func makeChunkRequest(entryIndex: Int32, chunkIndex: Int32) throws -> FileTransferFrame {
        var payload = Data()
        payload.append(contentsOf: bigEndian(entryIndex))
        payload.append(contentsOf: bigEndian(chunkIndex))
        return FileTransferFrame(type: FileTransferFrameType.chunkRequest, payload: payload)
    }

    public static func parseChunkRequest(_ frame: FileTransferFrame) throws -> (entryIndex: Int32, chunkIndex: Int32) {
        guard frame.type == FileTransferFrameType.chunkRequest, frame.payload.count == 8 else {
            throw FileTransferFrameError.malformedChunkRequest
        }
        let bytes = [UInt8](frame.payload)
        let entryIndex = readInt32(bytes, at: 0)
        let chunkIndex = readInt32(bytes, at: 4)
        guard entryIndex >= 0, chunkIndex >= 0 else {
            throw FileTransferFrameError.malformedChunkRequest
        }
        return (entryIndex, chunkIndex)
    }

    private static func bigEndian(_ value: Int32) -> [UInt8] {
        let unsigned = UInt32(bitPattern: value)
        return [
            UInt8((unsigned >> 24) & 0xFF),
            UInt8((unsigned >> 16) & 0xFF),
            UInt8((unsigned >> 8) & 0xFF),
            UInt8(unsigned & 0xFF)
        ]
    }

    private static func readInt32(_ bytes: [UInt8], at offset: Int) -> Int32 {
        Int32(bitPattern:
            (UInt32(bytes[offset]) << 24) |
            (UInt32(bytes[offset + 1]) << 16) |
            (UInt32(bytes[offset + 2]) << 8) |
            UInt32(bytes[offset + 3])
        )
    }
}
