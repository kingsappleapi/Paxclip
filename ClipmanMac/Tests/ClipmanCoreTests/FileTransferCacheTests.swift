import XCTest
@testable import ClipmanCore

/// Disk cache and receive-pipeline coverage: chunk-at-offset writes, whole-file
/// verification before publication, resume accounting, retention/quota eviction and
/// clipboard-reference protection.
final class FileTransferCacheTests: XCTestCase {
    private func temporaryDirectory(_ label: String) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-cache-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeManifest(
        transferID: String,
        files: [String: Data],
        chunkSize: Int = FileTransferProtocol.minimumChunkSize,
        layout: String = FileTransferProtocol.layoutFlat,
        rootName: String = "files"
    ) -> FileTransferManifest {
        var manifest = FileTransferManifest(
            transferID: transferID,
            sourceDeviceID: "did:clipman:cert:test",
            sourceDeviceName: "Sender",
            rootName: rootName,
            layout: layout,
            chunkSize: chunkSize
        )
        for (index, name) in files.keys.sorted().enumerated() {
            let data = files[name]!
            manifest.entries.append(FileTransferEntry(
                index: index,
                entryID: FileTransferHashing.entryID(for: name),
                relativePath: name,
                type: FileTransferProtocol.entryFile,
                size: Int64(data.count),
                sha256: FileTransferHashing.sha256Hex(data)
            ))
        }
        manifest.totalFiles = manifest.entries.count
        manifest.totalBytes = files.values.reduce(0) { $0 + Int64($1.count) }
        return manifest
    }

    private func chunkData(_ data: Data, manifest: FileTransferManifest, entryIndex: Int, chunkIndex: Int) -> Data {
        let entry = manifest.entries[entryIndex]
        let start = Int64(chunkIndex) * Int64(manifest.chunkSize)
        let length = manifest.chunkLength(for: entry, chunkIndex: chunkIndex)
        guard length > 0 else { return Data() }
        let lower = Int(start)
        let upper = lower + Int(length)
        return Data(data[lower ..< upper])
    }

    /// `FileTransferTaskStore.save` stamps `updated_unix_ms`, so tests that need an old
    /// task rewrite that one field in the stored JSON document.
    private func ageTask(folder: String, bySeconds: Int64) throws {
        let url = URL(fileURLWithPath: (folder as NSString)
            .appendingPathComponent(FileTransferTaskStore.stateFileName))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let now = FileTransferProtocol.nowUnixMs()
        object["updated_unix_ms"] = now - bySeconds * 1000
        try JSONSerialization.data(withJSONObject: object).write(to: url, options: [.atomic])
    }

    // MARK: - Cache housekeeping

    func testSafeTransferIDSanitizesUnsafeCharacters() throws {
        XCTAssertEqual(try FileTransferCache.safeTransferID("../../etc/passwd"), "______etc_passwd")
        XCTAssertEqual(try FileTransferCache.safeTransferID("a" + String(repeating: "b", count: 100)).count, 64)
        XCTAssertThrowsError(try FileTransferCache.safeTransferID(""))
        XCTAssertThrowsError(try FileTransferCache.safeTransferID("---"))
    }

    func testCreateTaskFolderRejectsReuse() throws {
        let root = temporaryDirectory("create")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FileTransferCache(rootDirectory: root.path, maximumBytes: 1024, retention: 3600)

        let first = try cache.createTaskFolder("transfer-1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first))
        XCTAssertThrowsError(try cache.createTaskFolder("transfer-1"))
        XCTAssertTrue(cache.taskExists("transfer-1"))
        XCTAssertFalse(cache.taskExists("does-not-exist"))
    }

    func testCleanupHonorsRetentionAndClipboardProtection() throws {
        let root = temporaryDirectory("cleanup")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FileTransferCache(rootDirectory: root.path, maximumBytes: 1 << 20, retention: 3600)

        let expiredID = "expired"
        let protectedID = "protected"
        for (id, protectedPath) in [(expiredID, false), (protectedID, true)] {
            let folder = try cache.createTaskFolder(id)
            var record = FileTransferTaskRecord()
            record.transferID = id
            record.state = FileTransferTaskState.clipboardReady.wireValue
            try FileTransferTaskStore.save(folder: folder, record: record)
            // Saving touches the record, so age the stored document directly.
            try ageTask(folder: folder, bySeconds: 7200)
            if protectedPath {
                cache.protect(folder, until: Date().addingTimeInterval(3600))
            }
        }

        let removed = cache.cleanupExpired(activeTransferIDs: [])
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(cache.taskExists(expiredID))
        XCTAssertTrue(cache.taskExists(protectedID))
    }

    func testQuotaEvictsOldestFinishedTaskFirst() throws {
        let root = temporaryDirectory("quota")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FileTransferCache(rootDirectory: root.path, maximumBytes: 1, retention: 3600)

        for id in ["old", "new"] {
            let folder = try cache.createTaskFolder(id)
            try Data("x".utf8).write(to: URL(fileURLWithPath: folder).appendingPathComponent("file.txt"))
            var record = FileTransferTaskRecord()
            record.transferID = id
            record.state = FileTransferTaskState.failed.wireValue
            record.updatedUnixMs = FileTransferProtocol.nowUnixMs() - (id == "old" ? 7200_000 : 1000)
            try FileTransferTaskStore.save(folder: folder, record: record)
        }

        let removed = cache.enforceQuota(activeTransferIDs: [])
        XCTAssertEqual(removed, 2)
        XCTAssertFalse(cache.taskExists("old"))
        XCTAssertFalse(cache.taskExists("new"))
    }

    // MARK: - Receiver pipeline

    func testReceiverWritesChunksAtOffsetsThenPublishesVerifiedFiles() throws {
        let root = temporaryDirectory("roundtrip")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FileTransferCache(rootDirectory: root.path, maximumBytes: 1 << 20, retention: 3600)
        let chunkSize = FileTransferProtocol.minimumChunkSize
        let first = Data(repeating: 0x61, count: chunkSize + 128)
        let second = Data("second-file".utf8)
        let manifest = makeManifest(
            transferID: "roundtrip",
            files: ["alpha.bin": first, "beta.txt": second],
            chunkSize: chunkSize
        )

        let receiver = FileTransferReceiver(
            cache: cache, manifest: manifest, peerDeviceID: "peer", peerName: "Peer"
        )
        XCTAssertEqual(try receiver.prepare(), [:])

        // Write chunks out of order on purpose: each chunk must land at its offset.
        for entryIndex in manifest.entries.indices {
            let data = entryIndex == 0 ? first : second
            let count = manifest.chunkCount(for: manifest.entries[entryIndex])
            let indexes = Array(0..<count).reversed()
            for chunkIndex in indexes {
                try receiver.writeChunk(
                    entryIndex: entryIndex,
                    chunkIndex: chunkIndex,
                    data: chunkData(data, manifest: manifest, entryIndex: entryIndex, chunkIndex: chunkIndex)
                )
            }
        }

        let betaFinal = (receiver.taskFolderURL as NSString).appendingPathComponent("beta.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: betaFinal + FileTransferReceiver.partSuffix))
        XCTAssertFalse(FileManager.default.fileExists(atPath: betaFinal))

        for entryIndex in manifest.entries.indices {
            XCTAssertTrue(try receiver.verifyEntry(entryIndex))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: betaFinal + FileTransferReceiver.partSuffix))

        let published = try receiver.commit()
        XCTAssertEqual(published.count, 2)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: betaFinal)), second)
        XCTAssertEqual(receiver.state, .completed)

        let record = try XCTUnwrap(FileTransferTaskStore.load(folder: receiver.taskFolderURL))
        XCTAssertEqual(record.publishPaths.sorted(), published.sorted())
        XCTAssertEqual(record.bytesReceived, manifest.totalBytes)
    }

    func testReceiverSupportsSingleRootFoldersAndEmptyFiles() throws {
        let root = temporaryDirectory("single-root")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FileTransferCache(rootDirectory: root.path, maximumBytes: 1 << 20, retention: 3600)
        var manifest = FileTransferManifest(
            transferID: "tree",
            sourceDeviceID: "did:clipman:cert:test",
            sourceDeviceName: "Sender",
            rootName: "Folder",
            layout: FileTransferProtocol.layoutSingleRoot,
            chunkSize: FileTransferProtocol.minimumChunkSize
        )
        let contents = Data("hello".utf8)
        manifest.entries = [
            FileTransferEntry(index: 0, entryID: FileTransferHashing.entryID(for: "Folder"),
                             relativePath: "Folder", type: FileTransferProtocol.entryDirectory),
            FileTransferEntry(index: 1, entryID: FileTransferHashing.entryID(for: "Folder/nested"),
                             relativePath: "Folder/nested", type: FileTransferProtocol.entryDirectory),
            FileTransferEntry(index: 2, entryID: FileTransferHashing.entryID(for: "Folder/nested/a.txt"),
                             relativePath: "Folder/nested/a.txt", type: FileTransferProtocol.entryFile,
                             size: Int64(contents.count), sha256: FileTransferHashing.sha256Hex(contents)),
            FileTransferEntry(index: 3, entryID: FileTransferHashing.entryID(for: "Folder/empty.txt"),
                             relativePath: "Folder/empty.txt", type: FileTransferProtocol.entryFile,
                             size: 0, sha256: FileTransferHashing.sha256Hex(Data()))
        ]
        manifest.totalFiles = 2
        manifest.totalDirectories = 2
        manifest.totalBytes = Int64(contents.count)

        let receiver = FileTransferReceiver(
            cache: cache, manifest: manifest, peerDeviceID: "peer", peerName: "Peer"
        )
        _ = try receiver.prepare()
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: (receiver.taskFolderURL as NSString).appendingPathComponent("Folder/nested")
        ))

        try receiver.writeChunk(entryIndex: 2, chunkIndex: 0, data: contents)
        try receiver.writeChunk(entryIndex: 3, chunkIndex: 0, data: Data())
        XCTAssertTrue(try receiver.verifyEntry(0))
        XCTAssertTrue(try receiver.verifyEntry(1))
        XCTAssertTrue(try receiver.verifyEntry(2))
        XCTAssertTrue(try receiver.verifyEntry(3))

        let published = try receiver.commit()
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual((published[0] as NSString).lastPathComponent, "Folder")
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: published[0]).appendingPathComponent("nested/a.txt")),
            contents
        )
    }

    func testReceiverRejectsCorruptFileDataAndRefusesToPublish() throws {
        let root = temporaryDirectory("corrupt")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FileTransferCache(rootDirectory: root.path, maximumBytes: 1 << 20, retention: 3600)
        let expected = Data("expected bytes".utf8)
        let manifest = makeManifest(transferID: "corrupt", files: ["file.txt": expected])

        let receiver = FileTransferReceiver(
            cache: cache, manifest: manifest, peerDeviceID: "peer", peerName: "Peer"
        )
        _ = try receiver.prepare()
        try receiver.writeChunk(entryIndex: 0, chunkIndex: 0, data: Data("tampered bytes".utf8))

        XCTAssertFalse(try receiver.verifyEntry(0))
        XCTAssertEqual(receiver.state, .failed)
        XCTAssertEqual(receiver.errorReason, "file_digest_mismatch")
        XCTAssertThrowsError(try receiver.commit())
    }

    func testReceiverResumeReportsChunksAlreadyOnDisk() throws {
        let root = temporaryDirectory("resume")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = FileTransferCache(rootDirectory: root.path, maximumBytes: 1 << 20, retention: 3600)
        let chunkSize = FileTransferProtocol.minimumChunkSize
        let payload = Data(repeating: 0x42, count: chunkSize * 2 + 7)
        let manifest = makeManifest(transferID: "resume", files: ["big.bin": payload], chunkSize: chunkSize)

        let firstReceiver = FileTransferReceiver(
            cache: cache, manifest: manifest, peerDeviceID: "peer", peerName: "Peer"
        )
        _ = try firstReceiver.prepare()
        try firstReceiver.writeChunk(
            entryIndex: 0, chunkIndex: 0,
            data: chunkData(payload, manifest: manifest, entryIndex: 0, chunkIndex: 0)
        )

        let resumed = FileTransferReceiver(
            cache: cache, manifest: manifest, peerDeviceID: "peer", peerName: "Peer"
        )
        let already = try resumed.prepare()
        XCTAssertEqual(already[0], Set([0]))
        XCTAssertEqual(resumed.bytesReceived, Int64(chunkSize))
    }
}
