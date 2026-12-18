import XCTest
@testable import ClipmanCore

/// Runtime rules for `file-transfer/3`: the clip ledger, content-addressed cache, seven display
/// states, and a complete pull session over an in-memory frame loop.
final class FileTransferV3RuntimeTests: XCTestCase {
    private func temporaryDirectory(_ label: String) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-v3-test-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeMeta(
        clipID: String,
        files: [(String, URL)],
        chunkSize: Int = FileTransferProtocol.minimumChunkSize,
        mode: String = FileTransferClipMeta.modeOnDemand,
        sourceDeviceID: String = "did:clipman:cert:0123456789abcdef0123456789abcdef"
    ) throws -> FileTransferClipMeta {
        var clipFiles: [FileTransferClipFile] = []
        for (name, url) in files {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let ext = FileTransferFilter.extensionOf(name)
            clipFiles.append(FileTransferClipFile(
                relativeName: name,
                fileExtension: ext,
                mimeType: FileTransferMime.typeOf(ext),
                size: size,
                modifiedUnixMs: Int64(modified * 1000),
                sha256: ""
            ))
        }
        let now = FileTransferProtocol.nowUnixMs()
        return FileTransferClipMeta.fromSelection(
            clipID: clipID,
            sourceDeviceID: sourceDeviceID,
            mode: mode,
            files: clipFiles,
            chunkSize: chunkSize,
            createdUnixMs: now,
            expiresUnixMs: now + 3_600_000
        )
    }

    // MARK: - Clip states

    func testTheClipListHasExactlySevenStatesWithDocumentedActions() {
        XCTAssertEqual(FileTransferClipStates.allStates, [
            "waiting_transfer", "transferring", "waiting_download",
            "cached", "failed", "expired", "cleaned"
        ])
        var record = FileTransferClipRecord()
        record.state = FileTransferClipRecord.stateWaitingDownload
        XCTAssertEqual(FileTransferClipStates.displayState(for: record), "waiting_download")
        XCTAssertTrue(FileTransferClipStates.canDownload("waiting_download"))
        XCTAssertFalse(FileTransferClipStates.canCopy("waiting_download"))
        XCTAssertFalse(FileTransferClipStates.canRemove("waiting_download"))

        record.state = FileTransferClipRecord.stateCached
        record.cachedPaths = ["/tmp/a"]
        XCTAssertEqual(FileTransferClipStates.displayState(for: record), "cached")
        XCTAssertTrue(FileTransferClipStates.canCopy("cached"))
        XCTAssertTrue(FileTransferClipStates.canOpen("cached"))
        XCTAssertTrue(FileTransferClipStates.canRemove("cached"))
        XCTAssertFalse(FileTransferClipStates.canDownload("cached"))

        XCTAssertTrue(FileTransferClipStates.canRetry("failed"))
        XCTAssertTrue(FileTransferClipStates.canRemove("expired"))
        XCTAssertFalse(FileTransferClipStates.canRemove("cleaned"))
        XCTAssertNil(FileTransferClipStates.displayState(for: nil) == "cleaned" ? nil : FileTransferClipRecord())
    }

    // MARK: - Clip ledger

    func testClipStorePersistsAndExpiresFromTheSourceSide() throws {
        let folder = temporaryDirectory("ledger")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("file-clips-outgoing.json").path
        let store = FileTransferClipStore(filePath: path, keepSourcePaths: true)
        let meta = FileTransferClipMeta(
            clipID: String(repeating: "a", count: 32),
            sourceDeviceID: "did:clipman:cert:\(String(repeating: "b", count: 32))",
            createdUnixMs: 1_000,
            expiresUnixMs: 2_000_000,
            transferMode: FileTransferClipMeta.modeOnDemand,
            totalFiles: 1,
            totalBytes: 4
        )
        var record = FileTransferClipRecord.fromMeta(meta, sourceDeviceName: "MacA", state: FileTransferClipRecord.stateWaitingDownload)
        record.sourcePaths[0] = "/tmp/source.bin"
        store.upsert(record)
        try store.save()

        let reopened = FileTransferClipStore(filePath: path, keepSourcePaths: true)
        let loaded = try XCTUnwrap(reopened.find(meta.clipID))
        XCTAssertEqual(loaded.sourcePath(for: 0), "/tmp/source.bin")
        XCTAssertEqual(loaded.meta()?.clipID, meta.clipID)
        XCTAssertEqual(reopened.expire(nowUnixMs: 2_000_001), 1)
        XCTAssertNil(reopened.find(meta.clipID)?.sourcePath(for: 0))
        XCTAssertEqual(reopened.find(meta.clipID)?.state, FileTransferClipRecord.stateExpired)

        let inboxPath = folder.appendingPathComponent("file-clips.json").path
        let inbox = FileTransferClipStore(filePath: inboxPath, keepSourcePaths: false)
        inbox.upsert(record)
        try inbox.save()
        XCTAssertNil(inbox.find(meta.clipID)?.sourcePath(for: 0))
    }

    // MARK: - Blob cache

    func testBlobIndexStoresIdenticalBytesOnceAndReclaimsOrphans() throws {
        let folder = temporaryDirectory("blobs")
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data("same bytes in two clips".utf8)
        let digest = FileTransferHashing.sha256Hex(bytes)
        let first = folder.appendingPathComponent("one")
        let second = folder.appendingPathComponent("two")
        try bytes.write(to: first)
        try bytes.write(to: second)

        let index = FileTransferBlobIndex(cacheRoot: folder.appendingPathComponent("cache").path)
        XCTAssertTrue(index.tryAdopt(sha256Hex: digest, size: Int64(bytes.count), verifiedPath: first.path, clipID: "clip-a").adopted)
        XCTAssertTrue(index.tryAdopt(sha256Hex: digest, size: Int64(bytes.count), verifiedPath: second.path, clipID: "clip-b").adopted)
        XCTAssertEqual(index.count, 1)
        XCTAssertEqual(index.refCount(for: digest), 2)
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        XCTAssertEqual(try Data(contentsOf: second), bytes)

        index.releaseClip("clip-a")
        XCTAssertEqual(index.refCount(for: digest), 1)
        XCTAssertEqual(index.collectOrphans(), 0)
        index.releaseClip("clip-b")
        XCTAssertEqual(index.collectOrphans(), 1)
        XCTAssertEqual(index.count, 0)
    }

    // MARK: - Pull session

    func testPullSessionDownloadsVerifiesAndPublishesEveryFile() throws {
        let root = temporaryDirectory("pull")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(atPath: sourceFolder.path, withIntermediateDirectories: true)
        let sourceA = sourceFolder.appendingPathComponent("first.bin")
        let sourceB = sourceFolder.appendingPathComponent("notes.txt")
        let dataA = Data((0..<150_000).map { UInt8(($0 * 31 + 7) % 251) })
        let dataB = Data("hello pull".utf8)
        try dataA.write(to: sourceA)
        try dataB.write(to: sourceB)

        let clipID = String(repeating: "c", count: 32)
        let meta = try makeMeta(clipID: clipID, files: [("first.bin", sourceA), ("notes.txt", sourceB)])
        var record = FileTransferClipRecord.fromMeta(meta, sourceDeviceName: "Phone", state: FileTransferClipRecord.stateWaitingDownload)
        record.sourcePaths = [0: sourceA.path, 1: sourceB.path]
        let outbox = FileTransferClipStore(
            filePath: root.appendingPathComponent("outgoing.json").path,
            keepSourcePaths: true
        )
        outbox.upsert(record)
        try outbox.save()

        let cache = FileTransferCache(
            rootDirectory: root.appendingPathComponent("cache").path,
            maximumBytes: 100 * 1024 * 1024,
            retention: 3_600
        )
        let target = FileTransferPullTarget(
            cache: cache,
            meta: meta,
            peerDeviceID: meta.sourceDeviceID,
            peerName: "Phone"
        )
        XCTAssertNil(target.prepare())
        let clientLocal = FTPairingEndpointIdentity(pin: String(repeating: "d", count: 64), name: "Mac")
        let serverLocal = FTPairingEndpointIdentity(pin: String(repeating: "e", count: 64), name: "Phone")
        let hello = ftV3Hello(mode: FileTransferProtocol.modePull, local: clientLocal, transferID: clipID)
        let server = FileTransferPullServerSession(hello: hello, outbox: outbox)
        let client = FileTransferPullClientSession(local: clientLocal, meta: meta, target: target, peerName: "Phone")

        var toClient = server.start()
        XCTAssertEqual(toClient.first?.type, FileTransferFrameType.taskState)
        let ack = ftV3HelloAckOK(mode: FileTransferProtocol.modePull, local: serverLocal)
        let greeting = try XCTUnwrap(client.start().first)
        let decodedHello = try FileTransferControl.decode(FTHello.self, from: greeting)
        XCTAssertEqual(decodedHello.protocolID, FileTransferProtocol.protocolIDV3)
        XCTAssertEqual(decodedHello.mode, FileTransferProtocol.modePull)
        XCTAssertEqual(decodedHello.caps, FileTransferProtocol.capabilitiesV3)
        XCTAssertEqual(decodedHello.transferID, clipID)

        toClient.append(try FileTransferControl.frame(type: FileTransferFrameType.helloAck, ack))
        var toServer: [FileTransferFrame] = []
        var guardCount = 0
        while !client.isComplete || !server.isComplete {
            guardCount += 1
            XCTAssertLessThan(guardCount, 10_000, "The pull session did not converge.")
            if !toClient.isEmpty {
                let frame = toClient.removeFirst()
                toServer.append(contentsOf: client.feed(frame))
            } else if !toServer.isEmpty {
                let frame = toServer.removeFirst()
                toClient.append(contentsOf: server.feed(frame))
            } else {
                break
            }
        }
        XCTAssertTrue(client.isComplete, "client did not finish: \(client.result.reason) \(client.result.message)")
        XCTAssertTrue(server.isComplete)
        XCTAssertTrue(client.result.succeeded, "pull failed: \(client.result.reason) \(client.result.message)")
        XCTAssertTrue(server.result?.succeeded ?? false, "serve failed: \(server.result?.reason ?? "")")
        XCTAssertEqual(server.result?.state, "COMPLETED")
        XCTAssertEqual(client.result.cachedPaths.count, 2)
        let firstURL = URL(fileURLWithPath: client.result.cachedPaths[0])
        let secondURL = URL(fileURLWithPath: client.result.cachedPaths[1])
        XCTAssertEqual(try Data(contentsOf: firstURL), dataA)
        XCTAssertEqual(try Data(contentsOf: secondURL), dataB)
        XCTAssertEqual(cache.blobs.count, 2)
        XCTAssertEqual(server.result?.bytesSent, Int64(dataA.count + dataB.count))
    }

    func testPullTargetRejectsBadChunkDigestAndOutOfRangeRanges() throws {
        let root = temporaryDirectory("target")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("sample.txt")
        try Data("0123456789".utf8).write(to: source)
        let meta = try makeMeta(clipID: String(repeating: "f", count: 32), files: [("sample.txt", source)], chunkSize: FileTransferProtocol.minimumChunkSize)
        let cache = FileTransferCache(rootDirectory: root.appendingPathComponent("cache").path, maximumBytes: 1 << 20, retention: 3600)
        let target = FileTransferPullTarget(cache: cache, meta: meta, peerDeviceID: "peer", peerName: "Peer")
        XCTAssertNil(target.prepare())
        let data = Data("0123456789".utf8)
        let short = Data("012345678".utf8)
        let wrongDigest = Data(repeating: 0, count: 32)
        XCTAssertEqual(target.missingChunks(0), [0])
        XCTAssertEqual(target.tryWrite(entryIndex: 0, chunkIndex: 0, data: data, digest: wrongDigest)?.reason, "chunk_digest_mismatch")
        XCTAssertEqual(target.tryWrite(entryIndex: 0, chunkIndex: 0, data: short, digest: FileTransferHashing.sha256(short))?.reason, "chunk_length_mismatch")
        XCTAssertEqual(target.tryWrite(entryIndex: 0, chunkIndex: 0, data: data, digest: FileTransferHashing.sha256(data)), nil)
        XCTAssertTrue(target.missingChunks(0).isEmpty)
        XCTAssertEqual(target.tryWrite(entryIndex: 1, chunkIndex: 0, data: data, digest: FileTransferHashing.sha256(data))?.reason, "entry_out_of_range")
        XCTAssertEqual(target.tryWrite(entryIndex: 0, chunkIndex: 5, data: Data(), digest: FileTransferHashing.sha256(Data()))?.reason, "chunk_out_of_range")
    }

    func testPullServerRefusesBadRequestsByReason() throws {
        let root = temporaryDirectory("server")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("a.txt")
        try Data("abcdef".utf8).write(to: source)
        let clipID = String(repeating: "1", count: 32)
        let meta = try makeMeta(clipID: clipID, files: [("a.txt", source)], chunkSize: FileTransferProtocol.minimumChunkSize)
        var record = FileTransferClipRecord.fromMeta(meta, sourceDeviceName: "Sender", state: FileTransferClipRecord.stateWaitingDownload)
        record.sourcePaths = [0: source.path]
        let outbox = FileTransferClipStore(filePath: root.appendingPathComponent("out.json").path, keepSourcePaths: true)
        outbox.upsert(record)
        let local = FTPairingEndpointIdentity(pin: String(repeating: "a", count: 64), name: "Sender")
        let hello = ftV3Hello(mode: FileTransferProtocol.modePull, local: local, transferID: clipID)
        let server = FileTransferPullServerSession(hello: hello, outbox: outbox)
        XCTAssertEqual(server.start().first?.type, FileTransferFrameType.taskState)

        func chunkRequest(_ request: FTPullChunkRequest) throws -> FileTransferFrame {
            try FileTransferV3JSON.frame(type: FileTransferFrameType.chunkRequest, request)
        }
        let mismatch = try chunkRequest(FTPullChunkRequest(transferID: String(repeating: "2", count: 32), entryIndex: 0, fromChunk: 0, count: 1))
        var frames = server.feed(mismatch)
        XCTAssertEqual(try XCTUnwrap(FileTransferV3JSON.object(from: frames[0]))["reason"] as? String, "clip_mismatch")

        let server2 = FileTransferPullServerSession(hello: hello, outbox: outbox)
        _ = server2.start()
        let invalid = try chunkRequest(FTPullChunkRequest(transferID: clipID, entryIndex: 0, fromChunk: 0, count: 0))
        frames = server2.feed(invalid)
        XCTAssertEqual(try XCTUnwrap(FileTransferV3JSON.object(from: frames[0]))["reason"] as? String, "chunk_request_invalid")

        let server3 = FileTransferPullServerSession(hello: hello, outbox: outbox)
        _ = server3.start()
        let outOfRange = try chunkRequest(FTPullChunkRequest(transferID: clipID, entryIndex: 0, fromChunk: 5, count: 1))
        frames = server3.feed(outOfRange)
        XCTAssertEqual(try XCTUnwrap(FileTransferV3JSON.object(from: frames[0]))["reason"] as? String, "chunk_out_of_range")

        // Source changed after the announcement: the range is refused before reading.
        let later = Date().addingTimeInterval(120)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: source.path)
        let server4 = FileTransferPullServerSession(hello: hello, outbox: outbox)
        _ = server4.start()
        let okRequest = try chunkRequest(FTPullChunkRequest(transferID: clipID, entryIndex: 0, fromChunk: 0, count: 1))
        frames = server4.feed(okRequest)
        XCTAssertEqual(try XCTUnwrap(FileTransferV3JSON.object(from: frames[0]))["reason"] as? String, "source_changed")
    }
}
