import XCTest
@testable import ClipmanCore

/// Phase 0 gate for the macOS file-transfer engine. These tests port the
/// assertions used by the Windows regression suite and the Go reference tests,
/// and read the same shared vectors under `tools/file-transfer-vectors/`.
final class FileTransferProtocolTests: XCTestCase {
    private func vectorDirectory() throws -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // ClipmanCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // ClipmanMac
            .deletingLastPathComponent()  // repository root
        let directory = repoRoot.appendingPathComponent("tools/file-transfer-vectors")
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw XCTSkip("the shared file-transfer vectors are not present")
        }
        return directory
    }

    private func loadVector(_ name: String) throws -> String {
        let url = try vectorDirectory().appendingPathComponent(name)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testSharedPathCasesMatchDesktopClient() throws {
        let json = try loadVector("path-cases.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let valid = try XCTUnwrap(object["valid"] as? [String])
        for path in valid {
            XCTAssertNil(
                FileTransferPathPolicy.validateRelativePath(path),
                "The shared vector says this name is acceptable: \(path)"
            )
        }
        let invalid = try XCTUnwrap(object["invalid"] as? [[String: Any]])
        for item in invalid {
            let path = item["path"] as? String ?? ""
            let expected = item["reason"] as? String ?? ""
            XCTAssertEqual(
                FileTransferPathPolicy.validateRelativePath(path), expected,
                "Path \"\(path)\" should be refused as \(expected)"
            )
        }
    }

    func testSharedManifestVectorParsesAndValidates() throws {
        let json = try loadVector("manifest-basic.json")
        let manifest = try FileTransferManifest.parse(json)
        XCTAssertEqual(manifest.protocolID, FileTransferProtocol.protocolID)
        XCTAssertEqual(manifest.entries.count, 4)
        XCTAssertEqual(manifest.totalFiles, 2)
        XCTAssertEqual(manifest.totalDirectories, 2)
        XCTAssertEqual(manifest.totalBytes, 3)
        XCTAssertNil(manifest.validate(limits: FileTransferLimits(), allowExpired: true))
        XCTAssertTrue(manifest.entries[0].relativePath.hasPrefix(manifest.rootName))
        XCTAssertEqual(manifest.computeDigest(), "4e62bcb326a3a1c9cc54bf89a73dca53556d9dbb21628071bd1ef110ac2b024f")
    }

    func testManifestRoundTripKeepsDigestAndZeroByteSize() throws {
        var manifest = FileTransferManifest(
            transferID: "t1",
            sourceDeviceID: "did:clipman:cert:0123456789abcdef0123456789abcdef",
            sourceDeviceName: "TEST",
            rootName: "empty.txt",
            layout: FileTransferProtocol.layoutFlat,
            totalFiles: 1,
            totalBytes: 0
        )
        manifest.entries = [FileTransferEntry(
            entryID: FileTransferHashing.entryID(for: "empty.txt"),
            relativePath: "empty.txt",
            type: FileTransferProtocol.entryFile,
            size: 0,
            sha256: FileTransferHashing.sha256Hex(Data())
        )]
        let json = try manifest.toJSON()
        XCTAssertTrue(json.contains("\"size\":0"), "Zero-byte files need an explicit size: \(json)")
        let decoded = try FileTransferManifest.parse(json)
        XCTAssertEqual(decoded, manifest)
        XCTAssertNil(decoded.validate(allowExpired: true))
    }

    func testManifestDigestDetectsEdits() throws {
        let json = try loadVector("manifest-basic.json")
        let manifest = try FileTransferManifest.parse(json)
        let original = manifest.computeDigest()

        var edited = manifest
        edited.entries[2].relativePath = "资料/renamed.txt"
        XCTAssertNotEqual(edited.computeDigest(), original)

        let tampered = json.replacingOccurrences(of: "资料/alpha.txt", with: "资料/alpha2.txt")
        XCTAssertThrowsError(try FileTransferManifest.parse(tampered)) { error in
            XCTAssertEqual((error as? FileTransferProtocolError)?.reason, "manifest_digest_mismatch")
        }
    }

    func testManifestValidationRejectsBadCountersAndMissingParents() throws {
        let json = try loadVector("manifest-basic.json")
        var manifest = try FileTransferManifest.parse(json)
        manifest.totalBytes += 1
        XCTAssertEqual(manifest.validate(allowExpired: true)?.reason, "byte_count_mismatch")

        manifest = try FileTransferManifest.parse(json)
        manifest.entries = manifest.entries.filter { $0.relativePath != "资料" }
        manifest.totalDirectories = 1
        XCTAssertEqual(manifest.validate(allowExpired: true)?.reason, "parent_directory_missing")
    }

    func testChunkMath() {
        let manifest = FileTransferManifest(rootName: "big.bin", chunkSize: 4 * 1024 * 1024)
        let entry = FileTransferEntry(type: FileTransferProtocol.entryFile, size: 4 * 1024 * 1024 + 10)
        XCTAssertEqual(manifest.chunkCount(for: entry), 2)
        XCTAssertEqual(manifest.chunkLength(for: entry, chunkIndex: 0), 4 * 1024 * 1024)
        XCTAssertEqual(manifest.chunkLength(for: entry, chunkIndex: 1), 10)

        let empty = FileTransferEntry(type: FileTransferProtocol.entryFile, size: 0)
        XCTAssertEqual(manifest.chunkCount(for: empty), 1)
        XCTAssertEqual(manifest.chunkLength(for: empty, chunkIndex: 0), 0)

        XCTAssertEqual(manifest.chunkCount(for: FileTransferEntry(type: FileTransferProtocol.entryDirectory)), 0)
    }

    func testTaskStatesUseWindowsWireContract() {
        XCTAssertEqual(FileTransferTaskState.created.wireValue, "CREATED")
        XCTAssertEqual(FileTransferTaskState.clipboardReady.wireValue, "CLIPBOARD_READY")
        XCTAssertEqual(FileTransferTaskState.parse(" transferring "), .transferring)
        XCTAssertNil(FileTransferTaskState.parse("DONE"))
        XCTAssertTrue(FileTransferTaskState.transferring.canTransition(to: .verifying))
        XCTAssertFalse(FileTransferTaskState.transferring.canTransition(to: .completed))
        XCTAssertTrue(FileTransferTaskState.verifying.canTransition(to: .completed))
        XCTAssertTrue(FileTransferTaskState.completed.canTransition(to: .clipboardReady))
        XCTAssertFalse(FileTransferTaskState.clipboardReady.canTransition(to: .completed))
        XCTAssertTrue(FileTransferTaskState.expired.isTerminal)
        XCTAssertFalse(FileTransferTaskState.verifying.isTerminal)
    }

    func testFrameNumbersMatchWindowsNotGo() {
        XCTAssertEqual(FileTransferFrameType.hello, 1)
        XCTAssertEqual(FileTransferFrameType.manifest, 3)
        XCTAssertEqual(FileTransferFrameType.chunkRequest, 5)
        XCTAssertEqual(FileTransferFrameType.chunkData, 6)
        XCTAssertEqual(FileTransferFrameType.chunkResult, 7)
        XCTAssertEqual(FileTransferFrameType.entryComplete, 8)
        XCTAssertEqual(FileTransferFrameType.taskState, 9)
        XCTAssertEqual(FileTransferFrameType.errorFrame, 11)
        XCTAssertEqual(FileTransferFrameType.pairProof, 14)
        XCTAssertEqual(FileTransferFrameType.pairAccepted, 16)
    }

    func testControlFrameRoundTrip() throws {
        let json = #"{"protocol":"file-transfer/1","ok":true}"#
        let encoded = try FileTransferFrames.writeJSON(type: FileTransferFrameType.helloAck, json: json)
        let frames = try FileTransferFrames.readAll(encoded)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].type, FileTransferFrameType.helloAck)
        XCTAssertEqual(frames[0].payloadText, json)

        // The four-byte big-endian length includes the type byte.
        let declaredLength = (Int(encoded[0]) << 24) | (Int(encoded[1]) << 16) |
            (Int(encoded[2]) << 8) | Int(encoded[3])
        XCTAssertEqual(declaredLength, encoded.count - 4)
    }

    func testChunkPayloadRoundTrip() throws {
        let digest = Data(repeating: 0xAB, count: 32)
        let bytes = Data("payload-bytes".utf8)
        let frame = try FileTransferFrames.makeChunk(
            entryIndex: 3, chunkIndex: 7, digest: digest, data: bytes, length: bytes.count
        )
        let parsed = try FileTransferFrames.parseChunk(frame)
        XCTAssertEqual(parsed.entryIndex, 3)
        XCTAssertEqual(parsed.chunkIndex, 7)
        XCTAssertEqual(parsed.digest, digest)
        XCTAssertEqual(parsed.data, bytes)

        let request = try FileTransferFrames.makeChunkRequest(entryIndex: 1, chunkIndex: 2)
        let pair = try FileTransferFrames.parseChunkRequest(request)
        XCTAssertEqual(pair.entryIndex, 1)
        XCTAssertEqual(pair.chunkIndex, 2)
    }

    func testFrameReaderRejectsInvalidLengthsAndTruncation() throws {
        XCTAssertThrowsError(try FileTransferFrames.readAll(Data([0, 0, 0, 0]))) { error in
            XCTAssertEqual(error as? FileTransferFrameError, .invalidLength)
        }
        XCTAssertThrowsError(try FileTransferFrames.readAll(Data([0, 0, 0, 9, 1]))) { error in
            XCTAssertEqual(error as? FileTransferFrameError, .truncated)
        }
        var buffer = Data()
        XCTAssertNil(try FileTransferFrames.readOne(from: &buffer, allowCleanEnd: true))
        XCTAssertThrowsError(try FileTransferFrames.readOne(from: &buffer, allowCleanEnd: false))
    }

    func testHashingAndPairingProofHelpers() {
        XCTAssertEqual(
            FileTransferHashing.sha256Hex(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            FileTransferHashing.sha256Hex(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertTrue(FileTransferProtocol.isSha256Hex(FileTransferHashing.sha256Hex(Data("x".utf8))))
        XCTAssertFalse(FileTransferProtocol.isSha256Hex("ABCDEF"))

        let key = Data("shared".utf8)
        let message = Data("clipman-pair/1|c2s|123456|a|b".utf8)
        let proof = FileTransferHashing.hmacSHA256(key: key, data: message)
        XCTAssertEqual(proof.count, 32)
        XCTAssertTrue(FileTransferHashing.constantTimeEquals(proof, proof))
        XCTAssertFalse(FileTransferHashing.constantTimeEquals(proof, Data(repeating: 0, count: 32)))
    }
}
