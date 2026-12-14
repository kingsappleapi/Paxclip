import XCTest
@testable import ClipmanCore

final class FileTransferTransferSessionTests: XCTestCase {
    private func identity(_ seed: String) -> FTPairingEndpointIdentity {
        FTPairingEndpointIdentity(pin: FileTransferHashing.sha256Hex(Data(seed.utf8)), name: seed)
    }

    func testScannerBuildsAValidManifestFromATemporaryTree() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-scan-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("资料")
        let empty = folder.appendingPathComponent("empty folder")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: folder.appendingPathComponent("alpha.txt"))
        try Data().write(to: folder.appendingPathComponent("中文 名称.txt"))
        defer { try? FileManager.default.removeItem(at: root) }

        let scan = try FileTransferScanner.scan(paths: [folder], now: 1_790_000_000_000)
        XCTAssertEqual(scan.manifest.layout, FileTransferProtocol.layoutSingleRoot)
        XCTAssertEqual(scan.manifest.rootName, "资料")
        XCTAssertEqual(scan.manifest.totalFiles, 2)
        XCTAssertEqual(scan.manifest.totalDirectories, 2)
        XCTAssertEqual(scan.manifest.totalBytes, 3)
        XCTAssertEqual(scan.manifest.entries.count, 4)
        XCTAssertNil(scan.manifest.validate(allowExpired: false, now: 1_790_000_001_000))
        XCTAssertEqual(scan.sources.count, 2)
        XCTAssertEqual(
            scan.manifest.entries.first(where: { $0.relativePath.hasSuffix("alpha.txt") })?.sha256,
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testSenderReceiverRoundTripWithChunkVerification() throws {
        let senderID = identity("sender")
        let receiverID = identity("receiver")
        let chunkSize = FileTransferProtocol.minimumChunkSize
        let payloads: [Int: Data] = [
            0: Data(repeating: 0x61, count: chunkSize + 10),
            1: Data()
        ]
        var manifest = FileTransferManifest(
            transferID: "transfer-1",
            sourceDeviceID: senderID.deviceID,
            sourceDeviceName: senderID.name,
            rootName: "files",
            layout: FileTransferProtocol.layoutFlat,
            chunkSize: chunkSize
        )
        // Entries are addressed by their position in the manifest table, so the
        // table must be built in ascending index order rather than depending on
        // dictionary iteration order.
        manifest.entries = payloads.keys.sorted().map { index in
            let data = payloads[index] ?? Data()
            return FileTransferEntry(
                index: index,
                entryID: FileTransferHashing.entryID(for: "file\(index).txt"),
                relativePath: "file\(index).txt",
                type: FileTransferProtocol.entryFile,
                size: Int64(data.count),
                sha256: FileTransferHashing.sha256Hex(data)
            )
        }
        manifest.totalFiles = payloads.count
        manifest.totalBytes = payloads.values.reduce(0) { $0 + Int64($1.count) }

        let sender = FileTransferSenderSession(local: senderID, manifest: manifest) { entry, chunk in
            guard let data = payloads[entry] else { throw FileTransferProtocolError("source_missing") }
            let entryRef = manifest.entries[entry]
            let length = Int(manifest.chunkLength(for: entryRef, chunkIndex: chunk))
            let start = chunk * chunkSize
            guard start <= data.count, start + length <= data.count else {
                throw FileTransferProtocolError("source_changed")
            }
            return Data(data[start ..< (start + length)])
        }

        var written: [Int: [Int: Data]] = [:]
        let receiver = FileTransferReceiverSession(
            local: receiverID,
            prepare: { _ in [:] },
            writeChunk: { entry, chunk, data in
                written[entry, default: [:]][chunk] = data
            },
            verifyEntry: { entry in
                let parts = written[entry]?.sorted { $0.key < $1.key }.map(\.value) ?? []
                return FileTransferHashing.sha256Hex(Data(parts.joined())) == manifest.entries[entry].sha256
            },
            commit: { _ in ["/cache/files/file0.txt", "/cache/files/file1.txt"] }
        )

        var toReceiver: [FileTransferFrame] = try sender.start()
        var toSender: [FileTransferFrame] = []
        var steps = 0
        while !sender.isComplete || !receiver.isComplete, steps < 200 {
            steps += 1
            if let frame = toReceiver.isEmpty ? nil : toReceiver.removeFirst() {
                toSender.append(contentsOf: try receiver.feed(frame, peerPin: senderID.pin))
            } else if let frame = toSender.isEmpty ? nil : toSender.removeFirst() {
                toReceiver.append(contentsOf: try sender.feed(frame))
            } else if !sender.isComplete {
                toReceiver.append(contentsOf: try sender.pump())
            } else {
                break
            }
        }

        XCTAssertLessThan(steps, 200, "The transfer must terminate")
        XCTAssertEqual(sender.result.succeeded, true, "sender: \(sender.result.reason)")
        XCTAssertEqual(receiver.result.succeeded, true, "receiver: \(receiver.result.reason)")
        XCTAssertEqual(receiver.result.state, .clipboardReady)
        XCTAssertEqual(receiver.result.publishedPaths.count, 2)
        XCTAssertEqual(written[0]?.count, 2, "A 3-byte file with 2-byte chunks needs two chunks")
        XCTAssertEqual(written[1]?.count, 1, "A 0-byte file still carries one empty chunk")
        XCTAssertEqual(Data((written[0]?.sorted { $0.key < $1.key }.map(\.value) ?? []).joined()), payloads[0])
    }

    func testReceiverRejectsTamperedChunk() throws {
        var manifest = FileTransferManifest(
            transferID: "t", rootName: "f.txt", layout: FileTransferProtocol.layoutFlat,
            totalFiles: 1, totalBytes: 3, chunkSize: FileTransferProtocol.defaultChunkSize
        )
        manifest.entries = [FileTransferEntry(
            entryID: "e", relativePath: "f.txt", type: FileTransferProtocol.entryFile,
            size: 3, sha256: FileTransferHashing.sha256Hex(Data("abc".utf8))
        )]
        let receiver = FileTransferReceiverSession(
            local: identity("receiver"),
            writeChunk: { _, _, _ in }, verifyEntry: { _ in true }, commit: { _ in [] }
        )

        _ = try receiver.feed(FileTransferFrame(
            type: FileTransferFrameType.manifest, payload: Data(try manifest.toJSON().utf8)
        ))
        let tampered = try FileTransferFrames.makeChunk(
            entryIndex: 0, chunkIndex: 0,
            digest: FileTransferHashing.sha256(Data("abc".utf8)),
            data: Data("abd".utf8), length: 3
        )
        let replies = try receiver.feed(tampered)
        XCTAssertTrue(replies.contains { $0.type == FileTransferFrameType.chunkResult })
        XCTAssertEqual(receiver.result.reason, "chunk_digest_mismatch")
    }
}
