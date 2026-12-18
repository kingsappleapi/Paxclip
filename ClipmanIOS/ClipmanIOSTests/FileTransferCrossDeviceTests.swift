import XCTest
@testable import Paxclip

final class FileTransferCrossDeviceTests: XCTestCase {
    private func vectorDirectory() throws -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ClipmanIOSTests
            .deletingLastPathComponent() // ClipmanIOS
            .deletingLastPathComponent() // repository root
        let directory = repoRoot.appendingPathComponent("tools/file-transfer-vectors")
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw XCTSkip("the shared file-transfer vectors are not present")
        }
        return directory
    }

    private func loadVector(_ name: String) throws -> [String: Any] {
        let url = try vectorDirectory().appendingPathComponent(name)
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testMetadataVectorsMatchTheFrozenValidation() throws {
        let document = try loadVector("v3-meta-cases.json")
        let limitsNode = try XCTUnwrap(document["limits"] as? [String: Any])
        var limits = FileTransferLimits()
        limits.maximumEntries = FileTransferMetaJSON.int(limitsNode, "maximum_files", 20_000)
        limits.maximumFileBytes = FileTransferMetaJSON.int64(limitsNode, "maximum_file_bytes", limits.maximumFileBytes)
        limits.maximumTransferBytes = FileTransferMetaJSON.int64(limitsNode, "maximum_transfer_bytes", limits.maximumTransferBytes)
        let now = FileTransferMetaJSON.int64(document, "now_unix_ms", 0)
        let cases = try XCTUnwrap(document["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let name = FileTransferMetaJSON.string(item, "name", "")
            let expect = try XCTUnwrap(item["expect"] as? [String: Any])
            let expectOk = FileTransferMetaJSON.bool(expect, "ok", false)
            let expectedReason = FileTransferMetaJSON.string(expect, "reason", "")
            let metaNode = try XCTUnwrap(item["meta"] as? [String: Any])
            let payload = try JSONSerialization.data(withJSONObject: metaNode, options: [.sortedKeys])
            let payloadText = String(data: payload, encoding: .utf8) ?? ""
            if expectedReason == "meta_digest_mismatch" {
                XCTAssertThrowsError(try FileTransferClipMeta.parse(payloadText), name)
                continue
            }
            let meta = try FileTransferClipMeta.parse(payloadText)
            XCTAssertEqual(meta.computeDigest(), FileTransferMetaJSON.string(metaNode, "meta_digest", ""), name)
            let refusal = meta.validate(limits: limits, nowUnixMs: now)
            if expectOk {
                XCTAssertNil(refusal, "\(name): \(refusal?.reason ?? "")")
            } else {
                XCTAssertEqual(refusal?.reason, expectedReason, name)
            }
        }
    }

    func testSensitiveFilterVectorsAgreeWithTheFrozenOrder() throws {
        let document = try loadVector("filter-cases.json")
        let defaults = try XCTUnwrap(document["defaults"] as? [String: Any])
        let baseRules = FileTransferFilterRules(
            autoCacheMode: FileTransferMetaJSON.string(defaults, "auto_cache_mode", FileTransferModes.small),
            autoCacheMaxBytes: FileTransferMetaJSON.int64(defaults, "auto_cache_max_bytes", FileTransferFilterRules.defaultAutoCacheMaxBytes),
            skipHidden: FileTransferMetaJSON.bool(defaults, "skip_hidden", true),
            skipSystem: FileTransferMetaJSON.bool(defaults, "skip_system", true),
            blockedExtensions: defaults["blocked_extensions"] as? [String] ?? [],
            excludedDirectories: defaults["excluded_directories"] as? [String] ?? [],
            excludedApplications: defaults["excluded_applications"] as? [String] ?? [],
            autoCacheKinds: defaults["auto_cache_kinds"] as? [String] ?? []
        )
        for group in try XCTUnwrap(document["cases"] as? [[String: Any]]) {
            var rules = baseRules
            rules.autoCacheMode = FileTransferMetaJSON.string(group, "rules", "defaults")
            for item in try XCTUnwrap(group["cases"] as? [[String: Any]]) {
                let input = try XCTUnwrap(item["input"] as? [String: Any])
                let expect = try XCTUnwrap(item["expect"] as? [String: Any])
                let name = FileTransferMetaJSON.string(item, "name", "")
                let request = FileTransferFilterRequest(
                    path: FileTransferMetaJSON.string(input, "full_path", ""),
                    sourceApplication: FileTransferMetaJSON.string(input, "application", ""),
                    isDirectory: FileTransferMetaJSON.bool(input, "is_directory", false),
                    isReparsePoint: FileTransferMetaJSON.bool(input, "reparse_point", false),
                    isDevice: FileTransferMetaJSON.bool(input, "device_file", false),
                    isHidden: FileTransferMetaJSON.bool(input, "hidden", false),
                    isSystem: FileTransferMetaJSON.bool(input, "system", false),
                    size: FileTransferMetaJSON.int64(input, "size", 0)
                )
                let decision = FileTransferFilter.evaluate(request: request, rules: rules)
                XCTAssertEqual(decision.skipped, FileTransferMetaJSON.bool(expect, "skipped", false), name)
                XCTAssertEqual(decision.reason, FileTransferMetaJSON.string(expect, "reason", ""), name)
                XCTAssertEqual(decision.mode, FileTransferMetaJSON.string(expect, "mode", ""), name)
            }
        }
    }

    func testInboxStoreRoundTripsAndExpires() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ios-inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("file-clips.json").path
        let store = FileTransferClipStore(filePath: path, keepSourcePaths: false)
        let clipID = String(repeating: "a", count: 32)
        var record = FileTransferClipRecord()
        record.clipID = clipID
        record.sourceDeviceID = "did:clipman:cert:\(String(repeating: "b", count: 32))"
        record.sourceDeviceName = "Mac"
        record.totalFiles = 1
        record.totalBytes = 5
        record.createdUnixMs = 1_000
        record.expiresUnixMs = 2_000
        record.state = FileTransferClipRecord.stateWaitingDownload
        store.upsert(record)
        try store.save()

        let reopened = FileTransferClipStore(filePath: path, keepSourcePaths: false)
        XCTAssertEqual(reopened.find(clipID)?.state, FileTransferClipRecord.stateWaitingDownload)
        XCTAssertEqual(reopened.expire(nowUnixMs: 2_001), 1)
        XCTAssertEqual(reopened.find(clipID)?.state, FileTransferClipRecord.stateExpired)
        XCTAssertEqual(FileTransferClipStates.allStates.count, 7)
    }

    func testPullClientDownloadsThroughTheFrozenV3Frames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ios-pull-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("video.bin")
        let bytes = Data((0..<150_000).map { UInt8(($0 * 17 + 3) % 251) })
        try bytes.write(to: source)
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let modified = ((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000
        let clipID = String(repeating: "c", count: 32)
        let now = FileTransferProtocol.nowUnixMs()
        let meta = FileTransferClipMeta.fromSelection(
            clipID: clipID,
            sourceDeviceID: "did:clipman:cert:\(String(repeating: "d", count: 32))",
            mode: FileTransferClipMeta.modeOnDemand,
            files: [FileTransferClipFile(
                relativeName: "video.bin",
                fileExtension: ".bin",
                mimeType: FileTransferMime.typeOf(".bin"),
                size: Int64(bytes.count),
                modifiedUnixMs: Int64(modified),
                sha256: ""
            )],
            chunkSize: FileTransferProtocol.minimumChunkSize,
            createdUnixMs: now,
            expiresUnixMs: now + 3_600_000,
            operation: FileTransferClipMeta.operationCut
        )
        var record = FileTransferClipRecord.fromMeta(meta, sourceDeviceName: "Mac", state: FileTransferClipRecord.stateWaitingDownload)
        record.sourcePaths = [0: source.path]
        let outbox = FileTransferClipStore(filePath: root.appendingPathComponent("outgoing.json").path, keepSourcePaths: true)
        outbox.upsert(record)

        let cacheRoot = root.appendingPathComponent("cache", isDirectory: true)
        let target = FileTransferPullTarget(cacheRoot: cacheRoot, meta: meta)
        XCTAssertNil(target.prepare())
        let clientLocal = FTPairingEndpointIdentity(pin: String(repeating: "e", count: 64), name: "iPhone")
        let serverLocal = FTPairingEndpointIdentity(pin: String(repeating: "f", count: 64), name: "Mac")
        let hello = ftV3Hello(mode: FileTransferProtocol.modePull, local: clientLocal, transferID: clipID)
        let server = FileTransferPullServerSession(hello: hello, outbox: outbox)
        let client = FileTransferPullClientSession(local: clientLocal, meta: meta, target: target, peerName: "Mac")

        var toClient = server.start()
        let ack = ftV3HelloAckOK(mode: FileTransferProtocol.modePull, local: serverLocal)
        toClient.append(try FileTransferControl.frame(type: FileTransferFrameType.helloAck, ack))
        var toServer: [FileTransferFrame] = []
        var guardCount = 0
        var sawCutConfirm = false
        while !client.isComplete || !server.isComplete {
            guardCount += 1
            if guardCount >= 10_000 {
                XCTFail("The pull session did not converge.")
                break
            }
            if !toClient.isEmpty {
                let outgoing = client.feed(toClient.removeFirst())
                if outgoing.contains(where: { $0.type == FileTransferFrameType.clipCutConfirm }) {
                    sawCutConfirm = true
                }
                toServer.append(contentsOf: outgoing)
            } else if !toServer.isEmpty {
                toClient.append(contentsOf: server.feed(toServer.removeFirst()))
            } else {
                break
            }
        }
        XCTAssertTrue(sawCutConfirm, "A cut clip must send FILE_CLIP_CUT_CONFIRM only after every file is committed.")
        XCTAssertTrue(client.result.succeeded, "\(client.result.reason) \(client.result.message)")
        XCTAssertEqual(client.result.cachedPaths.count, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: client.result.cachedPaths[0])), bytes)
        XCTAssertTrue(server.result?.succeeded ?? false)
    }
}
