import Foundation

public struct FileTransferEntry: Sendable, Equatable {
    public var index: Int
    public var entryID: String
    public var relativePath: String
    public var type: String
    /// Directories always carry 0. A file with no `size` on the wire stays -1
    /// so validation rejects it instead of silently treating it as empty.
    public var size: Int64
    public var sha256: String
    /// Unix seconds; omitted from JSON when <= 0.
    public var modifiedTime: Int64

    public init(
        index: Int = 0,
        entryID: String = "",
        relativePath: String = "",
        type: String = FileTransferProtocol.entryFile,
        size: Int64 = 0,
        sha256: String = "",
        modifiedTime: Int64 = 0
    ) {
        self.index = index
        self.entryID = entryID
        self.relativePath = relativePath
        self.type = type
        self.size = size
        self.sha256 = sha256
        self.modifiedTime = modifiedTime
    }

    public var isDirectory: Bool { type == FileTransferProtocol.entryDirectory }

    public func toJSONObject() -> [String: Any] {
        var map: [String: Any] = [
            "entry_id": entryID,
            "relative_path": relativePath,
            "type": type
        ]
        if !isDirectory {
            map["size"] = size
            map["sha256"] = sha256
            if modifiedTime > 0 { map["modified_time"] = modifiedTime }
        }
        return map
    }

    public static func parse(_ dict: [String: Any]) throws -> FileTransferEntry {
        var entry = FileTransferEntry()
        entry.entryID = try FileTransferJSON.requireString(dict, "entry_id", max: 128)
        entry.relativePath = try FileTransferJSON.requireString(dict, "relative_path", max: 4096)
        entry.type = try FileTransferJSON.requireString(dict, "type", max: 16)
        if entry.type == FileTransferProtocol.entryFile {
            entry.size = FileTransferJSON.number(dict, "size")?.int64Value ?? -1
            entry.sha256 = FileTransferJSON.string(dict, "sha256", "")
            entry.modifiedTime = FileTransferJSON.number(dict, "modified_time")?.int64Value ?? 0
        } else if entry.type != FileTransferProtocol.entryDirectory {
            throw FileTransferProtocolError("unknown_entry_type")
        }
        return entry
    }
}

/// Manifest of a `file-transfer/1` selection. Ported from
/// `FileTransferManifest.cs` and `FileTransferManifestRules.cs`.
public struct FileTransferManifest: Sendable, Equatable {
    public var protocolID: String
    public var transferID: String
    public var sourceDeviceID: String
    public var sourceDeviceName: String
    public var operation: String
    public var rootName: String
    public var layout: String
    public var payload: String
    public var totalFiles: Int
    public var totalDirectories: Int
    public var totalBytes: Int64
    public var chunkSize: Int
    public var createdUnixMs: Int64
    public var expiresUnixMs: Int64
    public var entries: [FileTransferEntry]

    public init(
        protocolID: String = FileTransferProtocol.protocolID,
        transferID: String = "",
        sourceDeviceID: String = "",
        sourceDeviceName: String = "",
        operation: String = FileTransferProtocol.operationCopy,
        rootName: String = "",
        layout: String = FileTransferProtocol.layoutFlat,
        payload: String = FileTransferProtocol.payloadFiles,
        totalFiles: Int = 0,
        totalDirectories: Int = 0,
        totalBytes: Int64 = 0,
        chunkSize: Int = FileTransferProtocol.defaultChunkSize,
        createdUnixMs: Int64 = 0,
        expiresUnixMs: Int64 = 0,
        entries: [FileTransferEntry] = []
    ) {
        self.protocolID = protocolID
        self.transferID = transferID
        self.sourceDeviceID = sourceDeviceID
        self.sourceDeviceName = sourceDeviceName
        self.operation = operation
        self.rootName = rootName
        self.layout = layout
        self.payload = payload
        self.totalFiles = totalFiles
        self.totalDirectories = totalDirectories
        self.totalBytes = totalBytes
        self.chunkSize = chunkSize
        self.createdUnixMs = createdUnixMs
        self.expiresUnixMs = expiresUnixMs
        self.entries = entries
    }

    public static func newTransferID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Canonical digest over the entry table only; ids, counters and times are
    /// deliberately excluded. Verified on parse so an in-flight edit is refused.
    public func computeDigest() -> String {
        let lines = entries.enumerated().map { index, entry -> String in
            let payloadField = entry.isDirectory ? "0" : String(entry.size)
            let hashField = entry.isDirectory ? "" : entry.sha256
            return "\(index)\u{1f}\(entry.relativePath)\u{1f}\(entry.type)\u{1f}\(payloadField)\u{1f}\(hashField)"
        }
        return FileTransferHashing.sha256Hex(Data(lines.joined(separator: "\n").utf8))
    }

    public func toJSON() throws -> String {
        var map: [String: Any] = [
            "protocol": protocolID,
            "transfer_id": transferID,
            "source_device_id": sourceDeviceID,
            "source_device_name": sourceDeviceName,
            "operation": operation,
            "root_name": rootName,
            "layout": layout,
            "total_files": totalFiles,
            "total_directories": totalDirectories,
            "total_bytes": totalBytes,
            "chunk_size": chunkSize,
            "created_unix_ms": createdUnixMs,
            "expires_unix_ms": expiresUnixMs,
            "manifest_digest": computeDigest(),
            "entries": entries.map { $0.toJSONObject() }
        ]
        if !payload.isEmpty, payload != FileTransferProtocol.payloadFiles {
            map["payload"] = payload
        }
        let data = try JSONSerialization.data(withJSONObject: map, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func parse(_ json: String) throws -> FileTransferManifest {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let source = object as? [String: Any] else {
            throw FileTransferProtocolError("manifest_invalid")
        }

        var manifest = FileTransferManifest()
        manifest.protocolID = try FileTransferJSON.requireString(source,"protocol", max: 32)
        guard manifest.protocolID == FileTransferProtocol.protocolID else {
            throw FileTransferProtocolError("unsupported_protocol")
        }
        manifest.transferID = try FileTransferJSON.requireString(source,"transfer_id", max: 64)
        manifest.sourceDeviceID = try FileTransferJSON.requireString(source,"source_device_id", max: 200)
        manifest.sourceDeviceName = FileTransferJSON.string(source,"source_device_name", "")
        manifest.operation = FileTransferJSON.string(source,"operation", FileTransferProtocol.operationCopy)
        manifest.rootName = try FileTransferJSON.requireString(source,"root_name", max: 4096)
        manifest.layout = FileTransferJSON.string(source,"layout", FileTransferProtocol.layoutFlat)
        manifest.payload = FileTransferJSON.string(source,"payload", FileTransferProtocol.payloadFiles)
        guard manifest.payload == FileTransferProtocol.payloadFiles ||
              manifest.payload == FileTransferProtocol.payloadText else {
            throw FileTransferProtocolError("unknown_payload_kind")
        }
        manifest.totalFiles = FileTransferJSON.number(source,"total_files")?.intValue ?? -1
        manifest.totalDirectories = FileTransferJSON.number(source,"total_directories")?.intValue ?? -1
        manifest.totalBytes = FileTransferJSON.number(source,"total_bytes")?.int64Value ?? -1
        manifest.chunkSize = FileTransferJSON.number(source,"chunk_size")?.intValue ?? FileTransferProtocol.defaultChunkSize
        manifest.createdUnixMs = FileTransferJSON.number(source,"created_unix_ms")?.int64Value ?? 0
        manifest.expiresUnixMs = FileTransferJSON.number(source,"expires_unix_ms")?.int64Value ?? 0

        guard let rawEntries = source["entries"] as? [Any] else {
            throw FileTransferProtocolError("manifest_invalid")
        }
        var entries: [FileTransferEntry] = []
        for (index, item) in rawEntries.enumerated() {
            guard let dict = item as? [String: Any] else {
                throw FileTransferProtocolError("entry_not_an_object")
            }
            var entry: FileTransferEntry
            do {
                entry = try FileTransferEntry.parse(dict)
            } catch let error as FileTransferProtocolError {
                throw FileTransferProtocolError("entry_invalid: \(error.reason)")
            }
            entry.index = index
            entries.append(entry)
        }
        manifest.entries = entries

        let expected = FileTransferJSON.string(source,"manifest_digest", "")
        if !expected.isEmpty, expected != manifest.computeDigest() {
            throw FileTransferProtocolError("manifest_digest_mismatch")
        }
        return manifest
    }

    /// The shared refusal copy for the two entry-count limits (ADR-012.4): it names the real
    /// constraint (item count, not size) and offers both workarounds — compress into one archive,
    /// or send per subfolder in batches.
    private static func tooManyAdvice(count: Int, limit: Int, noun: String) -> String {
        "This selection has \(count) \(noun), over the \(limit)-\(noun) limit for one direct send. Compress them into a single archive first, or send them in batches by subfolder."
    }

    /// Mirrors `TryValidate`: returns nil on success, otherwise the stable
    /// reason and a user-facing message, in that order.
    public func validate(
        limits: FileTransferLimits = FileTransferLimits(),
        allowExpired: Bool = false,
        now: Int64 = FileTransferProtocol.nowUnixMs()
    ) -> (reason: String, message: String)? {
        if operation != FileTransferProtocol.operationCopy {
            return ("operation_not_supported", "Only copying is supported between devices. Cut stays on this computer.")
        }
        if layout != FileTransferProtocol.layoutFlat && layout != FileTransferProtocol.layoutSingleRoot {
            return ("layout_not_supported", "The sending device used a folder layout this version does not understand.")
        }
        if chunkSize < FileTransferProtocol.minimumChunkSize || chunkSize > FileTransferProtocol.maximumChunkSize {
            return ("chunk_size_out_of_range", "The sending device proposed an unsupported chunk size.")
        }
        if totalFiles < 0 || totalDirectories < 0 || totalBytes < 0 {
            return ("counters_invalid", "The file list was incomplete.")
        }
        if entries.isEmpty {
            return ("empty_manifest", "There was nothing to copy.")
        }
        if entries.count > limits.maximumEntries {
            return ("too_many_entries", Self.tooManyAdvice(count: entries.count, limit: limits.maximumEntries, noun: "items"))
        }
        if totalFiles > limits.maximumFiles {
            return ("too_many_files", Self.tooManyAdvice(count: totalFiles, limit: limits.maximumFiles, noun: "files"))
        }
        if totalBytes > limits.maximumTransferBytes {
            return ("transfer_too_large", "This selection is larger than the configured transfer limit.")
        }
        if !allowExpired, expiresUnixMs > 0, now > expiresUnixMs {
            return ("expired", "This transfer expired before it finished.")
        }
        if let reason = FileTransferPathPolicy.validateRootName(rootName, limits: limits) {
            return (reason, "The sending device used an unusable top-level name.")
        }

        var seenPaths = Set<String>()
        var files = 0
        var directories = 0
        var bytes: Int64 = 0
        for entry in entries {
            if let reason = FileTransferPathPolicy.validateRelativePath(entry.relativePath, limits: limits) {
                return (reason, "The sending device proposed a file name Paxclip will not create.")
            }
            if !seenPaths.insert(entry.relativePath.lowercased()).inserted {
                return ("duplicate_path", "The file list repeated the same name.")
            }
            if entry.isDirectory {
                directories += 1
                if entry.size != 0 {
                    return ("directory_has_size", "The file list described a folder as a file.")
                }
            } else {
                files += 1
                if entry.size < 0 || entry.size > limits.maximumFileBytes {
                    return ("file_too_large", "A file in this selection is larger than the configured limit.")
                }
                if !FileTransferProtocol.isSha256Hex(entry.sha256) {
                    return ("entry_hash_invalid", "The file list did not include a usable checksum.")
                }
                bytes += entry.size
            }
        }

        if files != totalFiles || directories != totalDirectories {
            return ("counters_mismatch", "The file list did not match its own item counts.")
        }
        if bytes != totalBytes {
            return ("byte_count_mismatch", "The file list did not match its own size.")
        }

        // Every parent folder must be listed so empty folders survive the round trip.
        for entry in entries {
            guard let slash = entry.relativePath.lastIndex(of: "/") else { continue }
            let parent = String(entry.relativePath[..<slash])
            if !seenPaths.contains(parent.lowercased()) {
                return ("parent_directory_missing", "The file list skipped a required folder.")
            }
        }
        return nil
    }

    public func chunkCount(for entry: FileTransferEntry) -> Int {
        if entry.isDirectory { return 0 }
        if entry.size <= 0 { return 1 }
        let size = chunkSize > 0 ? chunkSize : FileTransferProtocol.defaultChunkSize
        return Int((entry.size + Int64(size) - 1) / Int64(size))
    }

    public func chunkLength(for entry: FileTransferEntry, chunkIndex: Int) -> Int64 {
        if entry.isDirectory { return 0 }
        let size = chunkSize > 0 ? chunkSize : FileTransferProtocol.defaultChunkSize
        let start = Int64(chunkIndex) * Int64(size)
        let remaining = entry.size - start
        if remaining <= 0 { return 0 }
        return min(Int64(size), remaining)
    }

    public var totalChunks: Int {
        entries.reduce(0) { $0 + chunkCount(for: $1) }
    }

    public var hasAnyFile: Bool {
        entries.contains { !$0.isDirectory && $0.size >= 0 }
    }

    public func relativeInsideRoot(_ relativePath: String) -> String {
        let prefix = rootName + "/"
        if relativePath.hasPrefix(prefix) { return String(relativePath.dropFirst(prefix.count)) }
        if relativePath == rootName { return "" }
        return relativePath
    }

    public func resolveDestination(destinationRoot: String, entry: FileTransferEntry) throws -> String {
        var relative = entry.relativePath
        if layout == FileTransferProtocol.layoutSingleRoot {
            relative = relativeInsideRoot(relative)
            if relative.isEmpty { throw FileTransferProtocolError("entry_is_root") }
        }
        return try FileTransferPathPolicy.combine(root: destinationRoot, relativePath: relative)
    }

    public func destination(for taskRoot: String) -> String {
        if layout == FileTransferProtocol.layoutSingleRoot {
            return URL(fileURLWithPath: taskRoot).appendingPathComponent(rootName).path
        }
        return taskRoot
    }

    public func describeSummary() -> String {
        var result = rootName
        result += totalFiles == 1 ? " (1 file" : " (\(totalFiles) files"
        if totalDirectories > 0 { result += ", \(totalDirectories) folders" }
        result += ", \(Self.formatBytes(totalBytes)))"
        return result
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unit = -1
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let formatted = value >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value)
        return "\(formatted) \(units[unit])"
    }
}

/// Typed readers for the control-frame dictionaries. Keeping them in one place
/// makes the field limits identical for entries and the manifest itself.
enum FileTransferJSON {
    static func requireString(_ dict: [String: Any], _ key: String, max: Int) throws -> String {
        guard let value = dict[key] as? String, value.utf8.count <= max else {
            throw FileTransferProtocolError("invalid_\(key)")
        }
        return value
    }

    static func string(_ dict: [String: Any], _ key: String, _ fallback: String) -> String {
        dict[key] as? String ?? fallback
    }

    static func number(_ dict: [String: Any], _ key: String) -> NSNumber? {
        dict[key] as? NSNumber
    }
}
