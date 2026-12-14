import Foundation

/// One row of a `file-transfer/2` windowed manifest. Unlike the v1 `FileTransferEntry` it has
/// no content hash: integrity is carried by the rolling digest in `ENTRY_COMPLETE` (ADR-004).
public struct FileTransferManifestEntry: Sendable, Equatable {
    /// Position in the flattened table for the whole task; it never resets at a window boundary.
    public var index: Int
    public var entryID: String
    public var relativePath: String
    public var type: String
    public var size: Int64
    public var modifiedUnix: Int64

    public init(
        index: Int = 0,
        entryID: String = "",
        relativePath: String = "",
        type: String = FileTransferProtocol.entryFile,
        size: Int64 = 0,
        modifiedUnix: Int64 = 0
    ) {
        self.index = index
        self.entryID = entryID
        self.relativePath = relativePath
        self.type = type
        self.size = size
        self.modifiedUnix = modifiedUnix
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
            if modifiedUnix > 0 { map["modified_unix"] = modifiedUnix }
        }
        return map
    }

    public static func parse(_ dict: [String: Any]) throws -> FileTransferManifestEntry {
        var entry = FileTransferManifestEntry()
        entry.entryID = FileTransferJSON.string(dict, "entry_id", "")
        entry.relativePath = try FileTransferJSON.requireString(dict, "relative_path", max: 4096)
        entry.type = try FileTransferJSON.requireString(dict, "type", max: 16)
        switch entry.type {
        case FileTransferProtocol.entryDirectory:
            break
        case FileTransferProtocol.entryFile:
            entry.size = FileTransferJSON.number(dict, "size")?.int64Value ?? -1
            entry.modifiedUnix = FileTransferJSON.number(dict, "modified_unix")?.int64Value ?? 0
        default:
            throw FileTransferProtocolError("unknown_entry_type")
        }
        return entry
    }
}

/// Exact `manifest-digest/2` algorithm from the frozen contract: index is decimal, fields are
/// separated by U+001F, lines by U+000A, and directories print size `0` with an empty trailing
/// field. It deliberately differs from the v1 §5.2 digest, which used a content hash.
public enum FileTransferManifestDigest2 {
    public static func line(_ entry: FileTransferManifestEntry) -> String {
        let sizeField = entry.isDirectory ? "0" : String(entry.size)
        let modifiedField = entry.isDirectory ? "" : String(entry.modifiedUnix)
        return "\(entry.index)\u{1f}\(entry.relativePath)\u{1f}\(entry.type)\u{1f}\(sizeField)\u{1f}\(modifiedField)"
    }

    public static func digest(_ entries: [FileTransferManifestEntry]) -> String {
        let text = entries.map(line).joined(separator: "\n")
        return FileTransferHashing.sha256Hex(Data(text.utf8))
    }
}

/// The `MANIFEST_END` payload: exact counters plus the digest over every declared entry.
public struct FileTransferManifestEnd: Sendable, Equatable {
    public var totalFiles: Int
    public var totalDirectories: Int
    public var totalBytes: Int64
    public var windows: Int
    public var manifestDigest: String

    public init(totalFiles: Int = 0, totalDirectories: Int = 0, totalBytes: Int64 = 0, windows: Int = 0, manifestDigest: String = "") {
        self.totalFiles = totalFiles
        self.totalDirectories = totalDirectories
        self.totalBytes = totalBytes
        self.windows = windows
        self.manifestDigest = manifestDigest
    }

    public static func parse(_ json: String) throws -> FileTransferManifestEnd {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let source = object as? [String: Any] else {
            throw FileTransferProtocolError("manifest_invalid")
        }
        return FileTransferManifestEnd(
            totalFiles: FileTransferJSON.number(source, "total_files")?.intValue ?? -1,
            totalDirectories: FileTransferJSON.number(source, "total_directories")?.intValue ?? -1,
            totalBytes: FileTransferJSON.number(source, "total_bytes")?.int64Value ?? -1,
            windows: FileTransferJSON.number(source, "windows")?.intValue ?? -1,
            manifestDigest: FileTransferJSON.string(source, "manifest_digest", "")
        )
    }

    public func toJSON() throws -> String {
        let map: [String: Any] = [
            "total_files": totalFiles,
            "total_directories": totalDirectories,
            "total_bytes": totalBytes,
            "windows": windows,
            "manifest_digest": manifestDigest
        ]
        let data = try JSONSerialization.data(withJSONObject: map, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// A parsed `MANIFEST_PART` frame together with its serialized size, so the sender can apply
/// the same window budget as the receiver.
public struct FileTransferManifestWindow: Sendable, Equatable {
    public var window: Int
    public var entries: [FileTransferManifestEntry]
    public var byteCount: Int

    public init(window: Int, entries: [FileTransferManifestEntry], byteCount: Int) {
        self.window = window
        self.entries = entries
        self.byteCount = byteCount
    }

    public static func make(window: Int, entries: [FileTransferManifestEntry]) throws -> FileTransferManifestWindow {
        let map: [String: Any] = [
            "window": window,
            "entries": entries.map { $0.toJSONObject() }
        ]
        let data = try JSONSerialization.data(withJSONObject: map, options: [.sortedKeys, .withoutEscapingSlashes])
        guard let json = String(data: data, encoding: .utf8) else {
            throw FileTransferProtocolError("manifest_invalid")
        }
        return FileTransferManifestWindow(window: window, entries: entries, byteCount: json.utf8.count)
    }

    public func toJSON() throws -> String {
        let map: [String: Any] = [
            "window": window,
            "entries": entries.map { $0.toJSONObject() }
        ]
        let data = try JSONSerialization.data(withJSONObject: map, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func parse(_ json: String) throws -> FileTransferManifestWindow {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let source = object as? [String: Any] else {
            throw FileTransferProtocolError("manifest_invalid")
        }
        let window = FileTransferJSON.number(source, "window")?.intValue ?? -1
        guard let rawEntries = source["entries"] as? [Any] else {
            throw FileTransferProtocolError("manifest_invalid")
        }
        var entries: [FileTransferManifestEntry] = []
        for item in rawEntries {
            guard let dict = item as? [String: Any] else {
                throw FileTransferProtocolError("entry_not_an_object")
            }
            do {
                entries.append(try FileTransferManifestEntry.parse(dict))
            } catch let error as FileTransferProtocolError {
                throw FileTransferProtocolError("entry_invalid: \(error.reason)")
            }
        }
        return FileTransferManifestWindow(window: window, entries: entries, byteCount: json.utf8.count)
    }
}

/// Splits the flattened entry table into windows of at most 512 rows and at most 1 MiB of JSON
/// (the smaller bound required by `docs/file-transfer/09` §5.2 until the owner rules). Index is
/// assigned globally before splitting so it survives the window boundaries.
public enum FileTransferStreamManifest {
    public static func assignIndexes(_ entries: [FileTransferManifestEntry]) -> [FileTransferManifestEntry] {
        var result = entries
        for index in result.indices { result[index].index = index }
        return result
    }

    public static func splitWindows(
        _ entries: [FileTransferManifestEntry],
        maximumEntries: Int = FileTransferProtocol.maximumWindowEntries,
        maximumBytes: Int = FileTransferProtocol.maximumWindowBytes
    ) throws -> [FileTransferManifestWindow] {
        var windows: [FileTransferManifestWindow] = []
        var current: [FileTransferManifestEntry] = []
        var windowNumber = 0
        for entry in entries {
            let candidate = current + [entry]
            let candidateWindow = try FileTransferManifestWindow.make(window: windowNumber, entries: candidate)
            let overEntries = candidate.count > maximumEntries
            let overBytes = candidateWindow.byteCount > maximumBytes
            if !current.isEmpty, overEntries || overBytes {
                windows.append(try FileTransferManifestWindow.make(window: windowNumber, entries: current))
                windowNumber += 1
                current = [entry]
            } else {
                current = candidate
            }
        }
        if !current.isEmpty || windows.isEmpty {
            windows.append(try FileTransferManifestWindow.make(window: windowNumber, entries: current))
        }
        return windows
    }

    /// Receiver-side validation over the concatenation of every window. Returns the stable
    /// reason on refusal, in the order the vectors expect: path, duplicate, parent, counters,
    /// digest. Index is reassigned across windows so a re-split table still matches.
    public static func validate(
        windows: [FileTransferManifestWindow],
        end: FileTransferManifestEnd,
        limits: FileTransferLimits = FileTransferLimits()
    ) -> String? {
        var flattened: [FileTransferManifestEntry] = []
        for window in windows {
            for var entry in window.entries {
                entry.index = flattened.count
                flattened.append(entry)
            }
        }
        guard flattened.count <= limits.maximumEntries else { return "too_many_entries" }

        var seenPaths = Set<String>()
        for entry in flattened {
            if let reason = FileTransferPathPolicy.validateRelativePath(entry.relativePath, limits: limits) {
                return reason
            }
            if !seenPaths.insert(entry.relativePath.lowercased()).inserted {
                return "duplicate_path"
            }
            if let slash = entry.relativePath.lastIndex(of: "/") {
                let parent = String(entry.relativePath[..<slash])
                if !seenPaths.contains(parent.lowercased()) {
                    return "parent_directory_missing"
                }
            }
        }

        var files = 0
        var directories = 0
        var bytes: Int64 = 0
        for entry in flattened {
            if entry.isDirectory {
                directories += 1
            } else {
                files += 1
                bytes += entry.size
            }
        }
        if files != end.totalFiles || directories != end.totalDirectories || bytes != end.totalBytes {
            return "counters_mismatch"
        }
        if windows.count != end.windows {
            return "counters_mismatch"
        }
        if !end.manifestDigest.isEmpty,
           FileTransferManifestDigest2.digest(flattened) != end.manifestDigest {
            return "manifest_digest_mismatch"
        }
        return nil
    }
}
