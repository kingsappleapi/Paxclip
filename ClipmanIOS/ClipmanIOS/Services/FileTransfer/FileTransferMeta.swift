import Foundation

/// One file announced by `FILE_CLIP_META` (frame 26) in `file-transfer/3`.
public struct FileTransferClipFile: Sendable, Equatable {
    public var entryIndex: Int
    public var relativeName: String
    public var fileExtension: String
    public var mimeType: String
    public var size: Int64
    public var modifiedUnixMs: Int64
    /// Filled in for a small file; empty when the size policy deferred the read (ADR-0004).
    public var sha256: String

    public init(
        entryIndex: Int = 0,
        relativeName: String = "",
        fileExtension: String = "",
        mimeType: String = "",
        size: Int64 = 0,
        modifiedUnixMs: Int64 = 0,
        sha256: String = ""
    ) {
        self.entryIndex = entryIndex
        self.relativeName = relativeName
        self.fileExtension = fileExtension
        self.mimeType = mimeType
        self.size = size
        self.modifiedUnixMs = modifiedUnixMs
        self.sha256 = sha256
    }

    public var hasHash: Bool { !sha256.isEmpty }

    public func toJSONObject() -> [String: Any] {
        [
            "entry_index": entryIndex,
            "relative_name": relativeName,
            "extension": fileExtension,
            "mime_type": mimeType,
            "size": size,
            "modified_unix_ms": modifiedUnixMs,
            "sha256": sha256
        ]
    }

    public static func parse(_ dict: [String: Any]) throws -> FileTransferClipFile {
        let name = try FileTransferMetaJSON.requireString(dict, "relative_name", max: 1024)
        return FileTransferClipFile(
            entryIndex: FileTransferMetaJSON.int(dict, "entry_index", -1),
            relativeName: name,
            fileExtension: FileTransferMetaJSON.string(dict, "extension", ""),
            mimeType: FileTransferMetaJSON.string(dict, "mime_type", ""),
            size: FileTransferMetaJSON.int64(dict, "size", -1),
            modifiedUnixMs: FileTransferMetaJSON.int64(dict, "modified_unix_ms", 0),
            sha256: FileTransferMetaJSON.string(dict, "sha256", "")
        )
    }
}

/// The reason a clip or a file was refused, plus a sentence a person can read.
public struct FileTransferRefusal: Error, Sendable, Equatable {
    public let reason: String
    public let message: String

    public init(reason: String, message: String = "") {
        self.reason = reason
        self.message = message
    }
}

/// The metadata-first announcement of a cross-device file clip (`file-transfer/3`, frame 26).
/// It carries names and sizes only, never a local absolute path. The validation order below is
/// frozen in `docs/file-transfer/12-file-transfer-3-contract-freeze.md` and is checked against
/// `tools/file-transfer-vectors/v3-meta-cases.json`.
public struct FileTransferClipMeta: Sendable, Equatable {
    public static let modeAutoCache = "auto_cache"
    public static let modeOnDemand = "on_demand"
    public static let modeManual = "manual"
    public static let operationCopy = FileTransferProtocol.operationCopy
    public static let operationCut = "cut"

    public static let maximumEntries = 20_000
    public static let maximumNameLength = 1024
    public static let maximumExtensionLength = 32
    public static let maximumMimeTypeLength = 128

    public var protocolID: String
    public var clipID: String
    public var sourceDeviceID: String
    public var createdUnixMs: Int64
    public var expiresUnixMs: Int64
    public var transferMode: String
    /// Optional since v3.1: `copy` (default when absent) or `cut`. A cut clip deletes its sources
    /// on the sending device only after the receiver's verified `FILE_CLIP_CUT_CONFIRM`.
    public var operation: String
    public var totalFiles: Int
    public var totalBytes: Int64
    public var chunkSize: Int
    public var files: [FileTransferClipFile]

    public init(
        protocolID: String = FileTransferProtocol.protocolIDV3,
        clipID: String = "",
        sourceDeviceID: String = "",
        createdUnixMs: Int64 = 0,
        expiresUnixMs: Int64 = 0,
        transferMode: String = FileTransferClipMeta.modeOnDemand,
        operation: String = FileTransferClipMeta.operationCopy,
        totalFiles: Int = 0,
        totalBytes: Int64 = 0,
        chunkSize: Int = FileTransferProtocol.defaultChunkSize,
        files: [FileTransferClipFile] = []
    ) {
        self.protocolID = protocolID
        self.clipID = clipID
        self.sourceDeviceID = sourceDeviceID
        self.createdUnixMs = createdUnixMs
        self.expiresUnixMs = expiresUnixMs
        self.transferMode = transferMode
        self.operation = operation
        self.totalFiles = totalFiles
        self.totalBytes = totalBytes
        self.chunkSize = chunkSize
        self.files = files
    }

    public static func isKnownMode(_ mode: String) -> Bool {
        mode == modeAutoCache || mode == modeOnDemand || mode == modeManual
    }

    public static func isKnownOperation(_ operation: String) -> Bool {
        operation == operationCopy || operation == operationCut
    }

    /// Builds the announcement from files the policy already accepted.
    public static func fromSelection(
        clipID: String,
        sourceDeviceID: String,
        mode: String,
        files: [FileTransferClipFile],
        chunkSize: Int = FileTransferProtocol.defaultChunkSize,
        createdUnixMs: Int64,
        expiresUnixMs: Int64,
        operation: String = FileTransferClipMeta.operationCopy
    ) -> FileTransferClipMeta {
        var indexed: [FileTransferClipFile] = []
        for (index, file) in files.enumerated() {
            var copy = file
            copy.entryIndex = index
            indexed.append(copy)
        }
        return FileTransferClipMeta(
            clipID: clipID,
            sourceDeviceID: sourceDeviceID,
            createdUnixMs: createdUnixMs,
            expiresUnixMs: expiresUnixMs,
            transferMode: isKnownMode(mode) ? mode : modeOnDemand,
            operation: operation == operationCut ? operationCut : operationCopy,
            totalFiles: indexed.count,
            totalBytes: indexed.reduce(0) { $0 + $1.size },
            chunkSize: chunkSize <= 0 ? FileTransferProtocol.defaultChunkSize : chunkSize,
            files: indexed
        )
    }

    public func isExpired(nowUnixMs: Int64 = FileTransferProtocol.nowUnixMs()) -> Bool {
        expiresUnixMs > 0 && nowUnixMs >= expiresUnixMs
    }

    /// Canonical digest over the announced files. The receiver compares it with the value in the
    /// frame, so a modified table is rejected before any bytes move.
    public func computeDigest() -> String {
        var builder = ""
        for (index, file) in files.enumerated() {
            if index > 0 { builder += "\n" }
            builder += String(index) + "\u{1f}"
            builder += file.relativeName + "\u{1f}"
            builder += file.fileExtension + "\u{1f}"
            builder += file.mimeType + "\u{1f}"
            builder += String(file.size) + "\u{1f}"
            builder += String(file.modifiedUnixMs) + "\u{1f}"
            builder += file.sha256
        }
        return FileTransferHashing.sha256Hex(builder)
    }

    public func toJSON() -> String {
        var map: [String: Any] = [
            "protocol": protocolID,
            "clip_id": clipID,
            "source_device_id": sourceDeviceID,
            "created_unix_ms": createdUnixMs,
            "expires_unix_ms": expiresUnixMs,
            "transfer_mode": transferMode,
            "total_files": totalFiles,
            "total_bytes": totalBytes,
            "chunk_size": chunkSize,
            "files": files.map { $0.toJSONObject() },
            "meta_digest": computeDigest()
        ]
        if operation != Self.operationCopy {
            map["operation"] = operation
        }
        let data = (try? JSONSerialization.data(withJSONObject: map, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Parses an announcement and rejects one whose digest does not match its own file table.
    public static func parse(_ json: String) throws -> FileTransferClipMeta {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let source = object as? [String: Any] else {
            throw FileTransferProtocolError("meta_invalid")
        }
        var meta = FileTransferClipMeta()
        meta.protocolID = try FileTransferMetaJSON.requireString(source, "protocol", max: 32)
        guard meta.protocolID == FileTransferProtocol.protocolIDV3 else {
            throw FileTransferProtocolError("unsupported_protocol")
        }
        meta.clipID = try FileTransferMetaJSON.requireString(source, "clip_id", max: 64)
        meta.sourceDeviceID = try FileTransferMetaJSON.requireString(source, "source_device_id", max: 200)
        meta.createdUnixMs = FileTransferMetaJSON.int64(source, "created_unix_ms", 0)
        meta.expiresUnixMs = FileTransferMetaJSON.int64(source, "expires_unix_ms", 0)
        meta.transferMode = FileTransferMetaJSON.string(source, "transfer_mode", "")
        meta.operation = FileTransferMetaJSON.string(source, "operation", FileTransferClipMeta.operationCopy)
        meta.totalFiles = FileTransferMetaJSON.int(source, "total_files", -1)
        meta.totalBytes = FileTransferMetaJSON.int64(source, "total_bytes", -1)
        meta.chunkSize = FileTransferMetaJSON.int(source, "chunk_size", FileTransferProtocol.defaultChunkSize)
        guard let rawFiles = source["files"] as? [Any] else {
            throw FileTransferProtocolError("files_invalid")
        }
        for item in rawFiles {
            guard let dict = item as? [String: Any] else {
                throw FileTransferProtocolError("file_not_an_object")
            }
            meta.files.append(try FileTransferClipFile.parse(dict))
        }
        let expected = FileTransferMetaJSON.string(source, "meta_digest", "")
        if !expected.isEmpty, expected != meta.computeDigest() {
            throw FileTransferProtocolError("meta_digest_mismatch")
        }
        return meta
    }

    /// Validates this announcement in the frozen order; nil when it is acceptable.
    public func validate(
        limits: FileTransferLimits = FileTransferLimits(),
        nowUnixMs: Int64 = FileTransferProtocol.nowUnixMs()
    ) -> FileTransferRefusal? {
        if protocolID != FileTransferProtocol.protocolIDV3 {
            return FileTransferRefusal(reason: "wrong_protocol")
        }
        if !FileTransferProtocol.isClipID(clipID) {
            return FileTransferRefusal(reason: "clip_id_invalid")
        }
        if !Self.isKnownMode(transferMode) {
            return FileTransferRefusal(reason: "mode_unknown")
        }
        if !Self.isKnownOperation(operation) {
            return FileTransferRefusal(reason: "operation_not_supported")
        }
        if isExpired(nowUnixMs: nowUnixMs) {
            return FileTransferRefusal(reason: "clip_expired")
        }
        if files.isEmpty {
            return FileTransferRefusal(reason: "files_empty")
        }
        if files.count > min(Self.maximumEntries, limits.maximumEntries) {
            return FileTransferRefusal(reason: "too_many_files")
        }
        if totalFiles != files.count {
            return FileTransferRefusal(reason: "files_mismatch")
        }
        if totalBytes < 0 {
            return FileTransferRefusal(reason: "bytes_invalid")
        }
        if chunkSize < FileTransferProtocol.minimumChunkSize || chunkSize > FileTransferProtocol.maximumChunkSize {
            return FileTransferRefusal(reason: "chunk_size_invalid")
        }
        if limits.maximumTransferBytes > 0 && totalBytes > limits.maximumTransferBytes {
            return FileTransferRefusal(reason: "clip_too_large")
        }

        var sum: Int64 = 0
        for (index, file) in files.enumerated() {
            if file.entryIndex != index {
                return FileTransferRefusal(reason: "duplicate_entry_index")
            }
            if let reason = Self.validateName(file.relativeName, limits: limits) {
                return FileTransferRefusal(reason: reason)
            }
            let expectedExtension = FileTransferFilter.extensionOf(file.relativeName)
            if file.fileExtension != expectedExtension {
                return FileTransferRefusal(reason: "extension_mismatch")
            }
            if file.fileExtension.count > Self.maximumExtensionLength {
                return FileTransferRefusal(reason: "extension_invalid")
            }
            if !file.mimeType.isEmpty,
               file.mimeType.count > Self.maximumMimeTypeLength || file.mimeType.firstIndex(of: "/") == nil ||
               file.mimeType.firstIndex(of: "/") == file.mimeType.startIndex {
                return FileTransferRefusal(reason: "mime_invalid")
            }
            if file.size < 0 {
                return FileTransferRefusal(reason: "size_invalid")
            }
            if limits.maximumFileBytes > 0 && file.size > limits.maximumFileBytes {
                return FileTransferRefusal(reason: "file_too_large")
            }
            if file.hasHash && !FileTransferProtocol.isSha256Hex(file.sha256) {
                return FileTransferRefusal(reason: "sha_invalid")
            }
            if transferMode == Self.modeAutoCache && !file.hasHash {
                return FileTransferRefusal(reason: "sha_missing")
            }
            sum += file.size
        }
        if sum != totalBytes {
            return FileTransferRefusal(reason: "bytes_mismatch")
        }
        return nil
    }

    private static func validateName(_ name: String, limits: FileTransferLimits) -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > maximumNameLength {
            return "name_invalid"
        }
        // A v3 announcement never carries a folder or a path: folders travel through Direct send.
        if name.contains("/") || name.contains("\\") || name.contains(":") {
            return "name_not_flat"
        }
        if let reason = FileTransferPathPolicy.validateRelativePath(name, limits: limits) {
            return reason
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines) != name {
            return "name_not_trimmed"
        }
        return nil
    }
}

enum FileTransferMetaJSON {
    static func string(_ dict: [String: Any], _ key: String, _ fallback: String) -> String {
        dict[key] as? String ?? fallback
    }

    static func requireString(_ dict: [String: Any], _ key: String, max: Int) throws -> String {
        guard let value = dict[key] as? String, value.utf8.count <= max else {
            throw FileTransferProtocolError("invalid_\(key)")
        }
        return value
    }

    static func number(_ dict: [String: Any], _ key: String) -> NSNumber? {
        guard let value = dict[key] as? NSNumber else { return nil }
        if CFGetTypeID(value) == CFBooleanGetTypeID() { return nil }
        return value
    }

    static func int(_ dict: [String: Any], _ key: String, _ fallback: Int) -> Int {
        guard let value = number(dict, key) else { return fallback }
        return value.intValue
    }

    static func int64(_ dict: [String: Any], _ key: String, _ fallback: Int64) -> Int64 {
        guard let value = number(dict, key) else { return fallback }
        return value.int64Value
    }

    static func bool(_ dict: [String: Any], _ key: String, _ fallback: Bool) -> Bool {
        guard let value = dict[key] as? NSNumber else { return fallback }
        return value.boolValue
    }
}
