import Foundation

/// Everything the sender needs to stream a direct send: an ordered, stat-only entry table, the
/// window slices to emit as `MANIFEST_PART`, the source URLs for each file and the matching
/// `OFFER`/`MANIFEST_END` payloads. No file content is read here (ADR-003).
public struct FileTransferStreamPlan: Sendable {
    public var offer: FileTransferOffer
    public var entries: [FileTransferManifestEntry]
    public var windows: [FileTransferManifestWindow]
    public var sources: [Int: URL]
    public var manifestEnd: FileTransferManifestEnd

    public init(
        offer: FileTransferOffer,
        entries: [FileTransferManifestEntry],
        windows: [FileTransferManifestWindow],
        sources: [Int: URL],
        manifestEnd: FileTransferManifestEnd
    ) {
        self.offer = offer
        self.entries = entries
        self.windows = windows
        self.sources = sources
        self.manifestEnd = manifestEnd
    }

    public var totalFiles: Int { manifestEnd.totalFiles }
    public var totalDirectories: Int { manifestEnd.totalDirectories }
    public var totalBytes: Int64 { manifestEnd.totalBytes }
}

/// Stat-only traversal for `file-transfer/2`. Mirrors the layout rules of the v1 scanner but
/// never reads file content; per-file integrity is added later as a rolling digest while the
/// chunks are sent. Ported from `src/FileTransferScanner.cs` and shaped by ADR-003.
public enum FileTransferStreamScanner {
    public static func scan(
        paths: [URL],
        chunkSize: Int = FileTransferProtocol.defaultChunkSize,
        limits: FileTransferLimits = FileTransferLimits(),
        now: Int64 = FileTransferProtocol.nowUnixMs()
    ) throws -> FileTransferStreamPlan {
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
        var entries: [FileTransferManifestEntry] = []
        var sources: [Int: URL] = [:]

        if singleRoot {
            let root = cleaned[0]
            let rootName = root.lastPathComponent
            appendDirectory(rootName, relative: rootName, entries: &entries)
            try walk(root, relative: rootName, entries: &entries, sources: &sources, limits: limits)
        } else {
            for url in cleaned {
                let name = url.lastPathComponent
                if isDirectory(url) {
                    appendDirectory(name, relative: name, entries: &entries)
                    try walk(url, relative: name, entries: &entries, sources: &sources, limits: limits)
                } else {
                    try appendFile(url, relative: name, entries: &entries, sources: &sources, limits: limits)
                }
            }
        }

        let indexed = FileTransferStreamManifest.assignIndexes(entries)
        guard indexed.count <= limits.maximumEntries else {
            throw FileTransferProtocolError("too_many_entries")
        }
        let windows = try FileTransferStreamManifest.splitWindows(indexed)

        var files = 0
        var directories = 0
        var bytes: Int64 = 0
        for entry in indexed {
            if entry.isDirectory {
                directories += 1
            } else {
                files += 1
                bytes += entry.size
            }
        }

        let rootName = singleRoot ? cleaned[0].lastPathComponent : (indexed.first?.relativePath ?? "")
        var topLevel: [String] = []
        if singleRoot {
            topLevel = [rootName]
        } else {
            var seenTopLevel = Set<String>()
            for entry in indexed {
                guard let top = entry.relativePath.split(separator: "/").first.map(String.init),
                      !top.isEmpty else { continue }
                if seenTopLevel.insert(top.lowercased()).inserted { topLevel.append(top) }
            }
        }

        let offer = FileTransferOffer(
            transferID: FileTransferManifest.newTransferID(),
            operation: FileTransferProtocol.operationCopy,
            payload: FileTransferProtocol.payloadFiles,
            layout: singleRoot ? FileTransferProtocol.layoutSingleRoot : FileTransferProtocol.layoutFlat,
            rootName: rootName,
            topLevel: topLevel,
            entriesEstimate: Int64(indexed.count),
            bytesEstimate: bytes,
            chunkSize: chunkSize,
            createdUnixMs: now,
            expiresUnixMs: FileTransferOffer.expiration(createdUnixMs: now)
        )
        let end = FileTransferManifestEnd(
            totalFiles: files,
            totalDirectories: directories,
            totalBytes: bytes,
            windows: windows.count,
            manifestDigest: FileTransferManifestDigest2.digest(indexed)
        )
        return FileTransferStreamPlan(
            offer: offer,
            entries: indexed,
            windows: windows,
            sources: sources,
            manifestEnd: end
        )
    }

    // MARK: - Traversal

    private static func appendDirectory(
        _ entryIDSeed: String,
        relative: String,
        entries: inout [FileTransferManifestEntry]
    ) {
        entries.append(FileTransferManifestEntry(
            entryID: FileTransferHashing.entryID(for: relative),
            relativePath: relative,
            type: FileTransferProtocol.entryDirectory
        ))
    }

    private static func appendFile(
        _ url: URL,
        relative: String,
        entries: inout [FileTransferManifestEntry],
        sources: inout [Int: URL],
        limits: FileTransferLimits
    ) throws {
        if let reason = FileTransferPathPolicy.validateRelativePath(relative, limits: limits) {
            throw FileTransferProtocolError(reason)
        }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        let size = Int64(values?.fileSize ?? 0)
        var modified: Int64 = 0
        if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            modified = Int64(date.timeIntervalSince1970)
        }
        entries.append(FileTransferManifestEntry(
            entryID: FileTransferHashing.entryID(for: relative),
            relativePath: relative,
            type: FileTransferProtocol.entryFile,
            size: size,
            modifiedUnix: modified
        ))
        sources[entries.count - 1] = url
    }

    private static func walk(
        _ root: URL,
        relative: String,
        entries: inout [FileTransferManifestEntry],
        sources: inout [Int: URL],
        limits: FileTransferLimits
    ) throws {
        let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [
            .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey
        ])) ?? []
        let sorted = contents.sorted { lhs, rhs in
            lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
        }
        for url in sorted {
            if FileTransferPathPolicy.isSymbolicLink(url.path) { continue }
            let name = url.lastPathComponent
            let childRelative = relative + "/" + name
            if isDirectory(url) {
                appendDirectory(childRelative, relative: childRelative, entries: &entries)
                try walk(url, relative: childRelative, entries: &entries, sources: &sources, limits: limits)
            } else {
                try appendFile(url, relative: childRelative, entries: &entries, sources: &sources, limits: limits)
            }
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }
}
