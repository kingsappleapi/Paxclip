import Foundation

/// Wire contract for `file-transfer/1`. Every platform implements these rules; the
/// JSON names used by the other file-transfer files are the only spellings allowed
/// on the wire. Ported from `src/FileTransferProtocol.cs`.
public enum FileTransferProtocol {
    public static let protocolID = "file-transfer/1"
    /// `file-transfer/2` adds the offer/streaming direct-send mode. v1 keeps its own id so
    /// existing handshakes and discovery filters are untouched.
    public static let protocolIDV2 = "file-transfer/2"
    /// `file-transfer/3` adds metadata-first announcements and on-demand pull sessions.
    public static let protocolIDV3 = "file-transfer/3"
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

    // MARK: - file-transfer/2 modes, capabilities and discovery

    public static let modeTransfer = "transfer"
    public static let modeOffer = "offer"
    public static let modeClipMeta = "clip_meta"
    public static let modePull = "pull"
    public static let capabilityOffer = "offer"
    public static let capabilityDirectSave = "direct-save"
    public static let capabilityStreamManifest = "stream-manifest"
    public static let capabilityMetadataFirst = "metadata-first"
    public static let capabilityOnDemandPull = "on-demand-pull"
    public static let capabilityMultiFileClip = "multi-file-clip"
    public static let capabilityRollingDigest = "rolling-digest"
    /// Advertised in `HELLO_ACK.capabilities`; the sender treats a missing array as v1-only.
    public static let capabilitiesV2: [String] = [
        capabilityOffer, capabilityDirectSave, capabilityStreamManifest
    ]
    /// Advertised in `HELLO.caps` of a v3 session, in this fixed order.
    public static let capabilitiesV3: [String] = [
        capabilityMetadataFirst, capabilityOnDemandPull, capabilityMultiFileClip, capabilityRollingDigest
    ]
    /// mDNS TXT key added in v2; older clients ignore unknown keys.
    public static let txtCapabilityKey = "cap"
    /// mDNS TXT keys that advertise v3 without changing `v=file-transfer/1`.
    public static let txtV3Key = "v3"
    public static let txtPinKey = "pin"
    /// At most this many chunks can be requested in one `CHUNK_REQUEST` reply.
    public static let pullRequestMaximumChunks = 64

    // MARK: - file-transfer/2 limits, windows and timeouts (ADR §3.8)

    /// Memory-index ceiling for one direct send. There is deliberately no artificial byte cap.
    public static let maximumEntriesV2 = 200_000
    /// One manifest window is at most 512 entries and stays inside the 1 MiB control-frame
    /// budget. `06-direct-send-adr.md` §3.1 mentions 8 MiB, but `FileTransferFrames` rejects
    /// non-chunk payloads above `maximumControlBytes`; see docs/file-transfer/09 §5.2 (owner
    /// ruling pending). Until then the smaller of the two bounds applies.
    public static let maximumWindowEntries = 512
    public static let maximumWindowBytes = maximumControlBytes
    public static let offerTTLMilliseconds: Int64 = 60_000
    public static let offerWaitMilliseconds: Int64 = 120_000
    public static let offerKeepAliveMilliseconds: Int64 = 15_000
    public static let diskHeadroomBytes: Int64 = 256 * 1024 * 1024
    public static let diskRecheckIntervalBytes: Int64 = 64 * 1024 * 1024

    /// `*.clipman-part` appears throughout the v2 documents, but both existing implementations
    /// use `.clipvault-part` (`FileTransferReceiver.swift`, Windows `FileTransferReceiver.cs`).
    /// Reuse the existing suffix so cleanup and resume keep working; see docs/file-transfer/09 §5.3.
    public static let pendingPartSuffix = ".clipvault-part"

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

    /// A clip id is 32 lower-case hex characters, never dashed.
    public static func isClipID(_ value: String) -> Bool {
        guard value.utf8.count == 32 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    public static func newClipID() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255)
        }
        return hex(bytes)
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

    /// v2 keeps the v1 path limits intact and only raises the entry ceiling. Byte caps are
    /// deliberately absent on the direct-send path (ADR-005); this preset exists so callers do
    /// not accidentally apply the clipboard-cache caps to a direct write.
    public static func limitsV2() -> FileTransferLimits {
        var limits = FileTransferLimits()
        limits.maximumEntries = FileTransferProtocol.maximumEntriesV2
        return limits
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
