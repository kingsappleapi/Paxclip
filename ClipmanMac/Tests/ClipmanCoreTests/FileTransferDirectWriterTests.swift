import CryptoKit
import XCTest
@testable import ClipmanCore

/// Direct-write behaviour: collision suffixes, rolling-digest verification before rename,
/// disk-first resume, the three-stage space check and the refusal-path zero-disk invariant.
final class FileTransferDirectWriterTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for url in temporaryDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipman-direct-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        temporaryDirectories.append(url)
        return url
    }

    private func makeEntries(root: String, fileName: String, size: Int64, modified: Int64) -> [FileTransferManifestEntry] {
        [
            FileTransferManifestEntry(
                index: 0,
                relativePath: root,
                type: FileTransferProtocol.entryDirectory
            ),
            FileTransferManifestEntry(
                index: 1,
                relativePath: "\(root)/\(fileName)",
                type: FileTransferProtocol.entryFile,
                size: size,
                modifiedUnix: modified
            )
        ]
    }

    private func writeAllChunks(
        _ writer: FileTransferDirectWriter,
        entryIndex: Int,
        data: Data,
        chunkSize: Int
    ) throws {
        var offset = 0
        var chunkIndex = 0
        while offset < data.count {
            let length = min(chunkSize, data.count - offset)
            let slice = data.subdata(in: offset..<offset + length)
            try writer.writeChunk(entryIndex: entryIndex, chunkIndex: chunkIndex, data: slice)
            offset += length
            chunkIndex += 1
        }
    }

    func testWritesIntoChosenFolderAndRenamesAfterDigestCheck() throws {
        let directory = try makeTemporaryDirectory()
        let data = Data((0..<200_000).map { UInt8($0 % 251) })
        let entries = makeEntries(root: "资料", fileName: "a.bin", size: Int64(data.count), modified: 1_765_000_000)
        let offer = FileTransferOffer(
            transferID: "t1",
            layout: FileTransferProtocol.layoutSingleRoot,
            rootName: "资料",
            topLevel: ["资料"],
            chunkSize: 65_536
        )
        let writer = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: directory.path,
            chunkSize: 65_536,
            limits: FileTransferLimits.limitsV2(),
            diskAvailable: { Int64.max }
        )
        XCTAssertEqual(try writer.resolveDestination(), directory.appendingPathComponent("资料").path)

        try writer.begin(entries: entries, estimatedBytes: Int64(data.count))
        try writeAllChunks(writer, entryIndex: 1, data: data, chunkSize: 65_536)
        let digest = FileTransferHashing.sha256Hex(data)
        let finalPath = try writer.completeEntry(
            entryIndex: 1, sha256: digest, size: Int64(data.count), modifiedUnix: 1_765_000_000
        )
        XCTAssertEqual(finalPath, directory.appendingPathComponent("资料/a.bin").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalPath + FileTransferDirectWriter.partSuffix))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: finalPath)), data)
        XCTAssertEqual(try writer.finish(), [directory.appendingPathComponent("资料").path])
        XCTAssertEqual(writer.state, .completed)
    }

    func testResumeKeepsOnlyCompleteChunksAndRebuildsRollingDigest() throws {
        let directory = try makeTemporaryDirectory()
        let data = Data((0..<200_000).map { UInt8($0 % 251) })
        let entries = makeEntries(root: "资料", fileName: "a.bin", size: Int64(data.count), modified: 1_765_000_000)
        let offer = FileTransferOffer(transferID: "t2", rootName: "资料", chunkSize: 65_536)
        let writer = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: directory.path,
            chunkSize: 65_536,
            limits: FileTransferLimits.limitsV2(),
            diskAvailable: { Int64.max }
        )
        try writer.resolveDestination()
        try writer.begin(entries: entries, estimatedBytes: nil)

        // Simulate an interrupted run: one full chunk plus a partial tail on disk.
        let root = directory.appendingPathComponent("资料").path
        let part = (root as NSString).appendingPathComponent("a.bin") + FileTransferDirectWriter.partSuffix
        let partial = data.prefix(65_536 + 1_000)
        try partial.write(to: URL(fileURLWithPath: part))

        let received = try writer.prepareResume()
        XCTAssertEqual(received[1], Set([0]))
        XCTAssertEqual(
            (try FileManager.default.attributesOfItem(atPath: part)[.size] as? NSNumber)?.int64Value,
            65_536
        )

        // Only the missing chunks are written; the local rolling value still covers the prefix.
        var offset = 65_536
        var chunkIndex = 1
        while offset < data.count {
            let length = min(65_536, data.count - offset)
            let slice = data.subdata(in: offset..<offset + length)
            try writer.writeChunk(entryIndex: 1, chunkIndex: chunkIndex, data: slice)
            offset += length
            chunkIndex += 1
        }
        let finalPath = try writer.completeEntry(
            entryIndex: 1,
            sha256: FileTransferHashing.sha256Hex(data),
            size: Int64(data.count),
            modifiedUnix: 1_765_000_000
        )
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: finalPath)), data)
    }

    func testCollisionSuffixNeverOverwritesAnExistingFolder() throws {
        let directory = try makeTemporaryDirectory()
        let existing = directory.appendingPathComponent("资料", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: existing.appendingPathComponent("marker.txt"))

        let offer = FileTransferOffer(transferID: "t3", rootName: "资料", chunkSize: 65_536)
        let writer = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: directory.path,
            chunkSize: 65_536,
            diskAvailable: { Int64.max }
        )
        XCTAssertEqual(try writer.resolveDestination(), directory.appendingPathComponent("资料 (2)").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.appendingPathComponent("marker.txt").path))
    }

    func testRefusalPathChangesNothingOnDisk() throws {
        let directory = try makeTemporaryDirectory()
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let offer = FileTransferOffer(transferID: "t4", rootName: "资料", chunkSize: 65_536)
        let writer = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: directory.path,
            chunkSize: 65_536,
            diskAvailable: { Int64.max }
        )
        _ = try writer.resolveDestination()
        let after = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(before, after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("资料").path))
    }

    func testDiskSpaceIsCheckedBeforeWriting() throws {
        let directory = try makeTemporaryDirectory()
        let entries = makeEntries(root: "资料", fileName: "a.bin", size: 1_000, modified: 0)
        let offer = FileTransferOffer(transferID: "t5", rootName: "资料", chunkSize: 65_536)
        let writer = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: directory.path,
            chunkSize: 65_536,
            diskAvailable: { 1 }
        )
        try writer.resolveDestination()
        XCTAssertThrowsError(try writer.begin(entries: entries, estimatedBytes: 1_000)) { error in
            XCTAssertEqual((error as? FileTransferProtocolError)?.reason, "no_disk_space")
        }
    }

    func testDigestMismatchDeletesPartAndFails() throws {
        let directory = try makeTemporaryDirectory()
        let data = Data("hello world".utf8)
        let entries = makeEntries(root: "资料", fileName: "a.bin", size: Int64(data.count), modified: 0)
        let offer = FileTransferOffer(transferID: "t6", rootName: "资料", chunkSize: 65_536)
        let writer = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: directory.path,
            chunkSize: 65_536,
            diskAvailable: { Int64.max }
        )
        try writer.resolveDestination()
        try writer.begin(entries: entries, estimatedBytes: nil)
        try writer.writeChunk(entryIndex: 1, chunkIndex: 0, data: data)
        XCTAssertThrowsError(try writer.completeEntry(
            entryIndex: 1, sha256: FileTransferHashing.sha256Hex(Data("other".utf8)),
            size: Int64(data.count), modifiedUnix: 0
        )) { error in
            XCTAssertEqual((error as? FileTransferProtocolError)?.reason, "file_digest_mismatch")
        }
        let part = directory.appendingPathComponent("资料/a.bin").path + FileTransferDirectWriter.partSuffix
        XCTAssertFalse(FileManager.default.fileExists(atPath: part))
        XCTAssertEqual(stateOf(writer), .failed)
    }

    func testUndeclaredEntryIsAProtocolError() throws {
        let directory = try makeTemporaryDirectory()
        let entries = makeEntries(root: "资料", fileName: "a.bin", size: 4, modified: 0)
        let offer = FileTransferOffer(transferID: "t7", rootName: "资料", chunkSize: 65_536)
        let writer = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: directory.path,
            chunkSize: 65_536,
            diskAvailable: { Int64.max }
        )
        try writer.resolveDestination()
        try writer.begin(entries: entries, estimatedBytes: nil)
        XCTAssertThrowsError(try writer.writeChunk(entryIndex: 9, chunkIndex: 0, data: Data())) { error in
            XCTAssertEqual((error as? FileTransferProtocolError)?.reason, "chunk_before_declaration")
        }
    }

    private func stateOf(_ writer: FileTransferDirectWriter) -> FileTransferTaskState {
        writer.state
    }
}
