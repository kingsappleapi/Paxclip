import Foundation

public struct FileTransferScanResult: Sendable {
    public var manifest: FileTransferManifest
    /// Entry index -> source file URL. Directories have no source.
    public var sources: [Int: URL]

    public init(manifest: FileTransferManifest, sources: [Int: URL]) {
        self.manifest = manifest
        self.sources = sources
    }
}

/// Builds a manifest from a clipboard file selection. A single selected folder
/// becomes a `single_root` layout; anything else is `flat`. Symlinks and
/// special files are skipped, empty folders are preserved, and every file is
/// hashed while scanning. Ported from `src/FileTransferScanner.cs`.
public enum FileTransferScanner {
    public static func scan(
        paths: [URL],
        chunkSize: Int = FileTransferProtocol.defaultChunkSize,
        limits: FileTransferLimits = FileTransferLimits(),
        now: Int64 = FileTransferProtocol.nowUnixMs()
    ) throws -> FileTransferScanResult {
        var cleaned: [URL] = []
        var seen = Set<String>()
        for path in paths {
            let standardized = path.standardizedFileURL
            let key = standardized.path.lowercased()
            guard seen.insert(key).inserted else { continue }
            guard FileManager.default.fileExists(atPath: standardized.path) else { continue }
            if FileTransferPathPolicy.isSymbolicLink(standardized.path) { continue }
            cleaned.append(standardized)
        }
        guard !cleaned.isEmpty else { throw FileTransferProtocolError("no_selection") }

        let singleRoot = cleaned.count == 1 && isDirectory(cleaned[0])
        var entries: [FileTransferEntry] = []
        var sources: [Int: URL] = [:]

        if singleRoot {
            let root = cleaned[0]
            let rootName = root.lastPathComponent
            entries.append(FileTransferEntry(
                entryID: FileTransferHashing.entryID(for: rootName),
                relativePath: rootName,
                type: FileTransferProtocol.entryDirectory
            ))
            try walk(root, relative: rootName, entries: &entries, sources: &sources, limits: limits)
        } else {
            for url in cleaned {
                let name = url.lastPathComponent
                if isDirectory(url) {
                    entries.append(FileTransferEntry(
                        entryID: FileTransferHashing.entryID(for: name),
                        relativePath: name,
                        type: FileTransferProtocol.entryDirectory
                    ))
                    try walk(url, relative: name, entries: &entries, sources: &sources, limits: limits)
                } else {
                    try appendFile(url, relative: name, entries: &entries, sources: &sources, limits: limits)
                }
            }
        }

        var totalFiles = 0
        var totalDirectories = 0
        var totalBytes: Int64 = 0
        for entry in entries {
            if entry.isDirectory { totalDirectories += 1 }
            else {
                totalFiles += 1
                totalBytes += entry.size
            }
        }
        guard totalFiles <= limits.maximumFiles else { throw FileTransferProtocolError("too_many_files") }
        guard totalBytes <= limits.maximumTransferBytes else { throw FileTransferProtocolError("transfer_too_large") }

        var manifest = FileTransferManifest(
            transferID: FileTransferManifest.newTransferID(),
            operation: FileTransferProtocol.operationCopy,
            rootName: singleRoot ? cleaned[0].lastPathComponent : (entries.first?.relativePath ?? ""),
            layout: singleRoot ? FileTransferProtocol.layoutSingleRoot : FileTransferProtocol.layoutFlat,
            totalFiles: totalFiles,
            totalDirectories: totalDirectories,
            totalBytes: totalBytes,
            chunkSize: chunkSize,
            createdUnixMs: now,
            expiresUnixMs: now + 24 * 60 * 60 * 1000
        )
        for index in entries.indices { entries[index].index = index }
        manifest.entries = entries
        return FileTransferScanResult(manifest: manifest, sources: sources)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    private static func walk(
        _ root: URL,
        relative: String,
        entries: inout [FileTransferEntry],
        sources: inout [Int: URL],
        limits: FileTransferLimits
    ) throws {
        let subpaths = (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []
        var directories: [String] = []
        var files: [String] = []
        for subpath in subpaths {
            let full = root.appendingPathComponent(subpath)
            if FileTransferPathPolicy.isSymbolicLink(full.path) { continue }
            if isDirectory(full) { directories.append(subpath) } else { files.append(subpath) }
        }
        // Parent directories must be listed before their children.
        for subpath in directories.sorted() {
            let relativePath = relative + "/" + subpath.replacingOccurrences(of: "\\", with: "/")
            entries.append(FileTransferEntry(
                entryID: FileTransferHashing.entryID(for: relativePath),
                relativePath: relativePath,
                type: FileTransferProtocol.entryDirectory
            ))
        }
        for subpath in files.sorted() {
            let relativePath = relative + "/" + subpath.replacingOccurrences(of: "\\", with: "/")
            try appendFile(root.appendingPathComponent(subpath), relative: relativePath,
                           entries: &entries, sources: &sources, limits: limits)
        }
    }

    private static func appendFile(
        _ url: URL,
        relative: String,
        entries: inout [FileTransferEntry],
        sources: inout [Int: URL],
        limits: FileTransferLimits
    ) throws {
        if let reason = FileTransferPathPolicy.validateRelativePath(relative, limits: limits) {
            throw FileTransferProtocolError(reason)
        }
        let hashed = try FileTransferHashing.hashFileHex(url)
        guard hashed.bytesRead <= limits.maximumFileBytes else {
            throw FileTransferProtocolError("file_too_large")
        }
        var modified: Int64 = 0
        if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
           let date = values.contentModificationDate {
            modified = Int64(date.timeIntervalSince1970)
        }
        let entry = FileTransferEntry(
            entryID: FileTransferHashing.entryID(for: relative),
            relativePath: relative,
            type: FileTransferProtocol.entryFile,
            size: hashed.bytesRead,
            sha256: hashed.digest,
            modifiedTime: modified
        )
        entries.append(entry)
        sources[entries.count - 1] = url
        guard entries.count <= limits.maximumEntries else {
            throw FileTransferProtocolError("too_many_entries")
        }
    }
}
