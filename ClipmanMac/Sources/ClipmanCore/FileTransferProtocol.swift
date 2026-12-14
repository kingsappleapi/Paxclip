import Foundation

/// Wire contract for `file-transfer/1`. Every platform implements these rules; the
/// JSON names used by the other file-transfer files are the only spellings allowed
/// on the wire. Ported from `src/FileTransferProtocol.cs`.
public enum FileTransferProtocol {
    public static let protocolID = "file-transfer/1"
    public static let defaultChunkSize = 4 * 1024 * 1024
    public static let minimumChunkSize = 64 * 1024
    public static let maximumChunkSize = 4 * 1024 * 1024
    public static let maximumControlBytes = 1024 * 1024
    /// A chunk frame carries a 44-byte header on top of the chunk bytes.
    public static let maximumFrameBytes = maximumChunkSize + 64 * 1024

    public static let operationCopy = "copy"
    public static let layoutSingleRoot = "single_root"
    public static let layoutFlat = "flat"
    public static let entryFile = "file"
    public static let entryDirectory = "directory"
    public static let payloadText = "text"
    public static let payloadFiles = "files"

    public static let serviceType = "_clipman-file._tcp"
    public static let serviceDomain = "local"
    public static let mdnsPort = 5353
    public static let discoveryFallbackPort = 5399
    public static let mdnsGroupAddress = "224.0.0.251"
    public static let defaultPort = 0

    public static func nowUnixMs() -> Int64 {
        TimeUtil.nowUnixMs()
    }

    public static func hex(_ value: [UInt8]) -> String {
        value.map { String(format: "%02x", $0) }.joined()
    }

    public static func hex(_ value: Data) -> String {
        hex([UInt8](value))
    }

    /// SHA-256 hex spellings on the wire are always lowercase ASCII.
    public static func isSha256Hex(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }
}

/// Configurable limits; these are the defaults listed in `01-protocol.md`.
public struct FileTransferLimits: Sendable {
    public var maximumFiles: Int
    public var maximumEntries: Int
    public var maximumFileBytes: Int64
    public var maximumTransferBytes: Int64
    public var maximumPathDepth: Int
    public var maximumPathLength: Int
    public var maximumSegmentBytes: Int
    public var chunkSize: Int

    public init(
        maximumFiles: Int = 10_000,
        maximumEntries: Int = 20_000,
        maximumFileBytes: Int64 = 20 * 1024 * 1024 * 1024,
        maximumTransferBytes: Int64 = 50 * 1024 * 1024 * 1024,
        maximumPathDepth: Int = 64,
        maximumPathLength: Int = 4096,
        maximumSegmentBytes: Int = 255,
        chunkSize: Int = FileTransferProtocol.defaultChunkSize
    ) {
        self.maximumFiles = maximumFiles
        self.maximumEntries = maximumEntries
        self.maximumFileBytes = maximumFileBytes
        self.maximumTransferBytes = maximumTransferBytes
        self.maximumPathDepth = maximumPathDepth
        self.maximumPathLength = maximumPathLength
        self.maximumSegmentBytes = maximumSegmentBytes
        self.chunkSize = chunkSize
    }
}

/// Stable machine-readable reason for a protocol failure. The `reason` string is
/// part of the cross-client contract; user-facing text is added by the platform UI.
public struct FileTransferProtocolError: Error, Sendable, CustomStringConvertible, Equatable {
    public let reason: String

    public init(_ reason: String) {
        self.reason = reason
    }

    public var description: String { reason }
}
