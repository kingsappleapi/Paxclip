import XCTest
@testable import ClipmanCore

/// Retention ledger for interrupted direct sends: records survive a reload, and sweeping removes
/// only records whose retention window elapsed (ADR-006 / ADR-010).
final class FileTransferPendingPartsTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for url in directories {
            try? FileManager.default.removeItem(at: url)
        }
        directories.removeAll()
        super.tearDown()
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipman-pending-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }

    private func writePart(_ directory: URL, name: String) throws -> String {
        let path = directory.appendingPathComponent(name).path
        try Data("partial".utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    func testRecordsRoundTripThroughDisk() throws {
        let directory = try makeDirectory()
        let storeURL = directory.appendingPathComponent("file-transfer-pending.json")
        let part = try writePart(directory, name: "a.bin.clipvault-part")

        let store = FileTransferPendingPartsStore(fileURL: storeURL)
        store.add(FileTransferPendingPartRecord(
            transferID: "t1", rootPath: directory.path, parts: [part], createdAtUnixMs: 1_000
        ))

        let reloaded = FileTransferPendingPartsStore(fileURL: storeURL)
        try reloaded.load()
        XCTAssertEqual(reloaded.allRecords().count, 1)
        XCTAssertEqual(reloaded.allRecords()[0].transferID, "t1")
        XCTAssertEqual(reloaded.allRecords()[0].parts, [part])
    }

    func testSweepRemovesOnlyExpiredRecordsAndTheirParts() throws {
        let directory = try makeDirectory()
        let storeURL = directory.appendingPathComponent("file-transfer-pending.json")
        let recentPart = try writePart(directory, name: "recent.clipvault-part")
        let expiredPart = try writePart(directory, name: "expired.clipvault-part")
        let now: Int64 = 10_000_000
        let retention: Int64 = 3_600_000

        let store = FileTransferPendingPartsStore(fileURL: storeURL)
        store.add(FileTransferPendingPartRecord(
            transferID: "recent", rootPath: directory.path, parts: [recentPart], createdAtUnixMs: now - 1_000
        ))
        store.add(FileTransferPendingPartRecord(
            transferID: "expired", rootPath: directory.path, parts: [expiredPart],
            createdAtUnixMs: now - retention - 1
        ))

        let removed = store.sweep(retentionMilliseconds: retention, now: now)
        XCTAssertEqual(removed.map(\.transferID), ["expired"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: expiredPart))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentPart))
        XCTAssertEqual(store.allRecords().map(\.transferID), ["recent"])
    }

    /// Acceptance #4: picking a different folder never resumes the old part, and an expired
    /// record's part is cleaned up.
    func testDifferentDestinationStartsFreshAndExpiredPartsAreSwept() throws {
        let base = try makeDirectory()
        let firstDestination = base.appendingPathComponent("first", isDirectory: true)
        let secondDestination = base.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: firstDestination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDestination, withIntermediateDirectories: true)

        let entries = [
            FileTransferManifestEntry(index: 0, relativePath: "资料", type: FileTransferProtocol.entryDirectory),
            FileTransferManifestEntry(
                index: 1, relativePath: "资料/a.bin",
                type: FileTransferProtocol.entryFile, size: 200_000, modifiedUnix: 1_765_000_000
            )
        ]
        let offer = FileTransferOffer(transferID: "t4", rootName: "资料", chunkSize: 65_536)
        let firstWriter = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: firstDestination.path,
            chunkSize: 65_536,
            diskAvailable: { Int64.max }
        )
        try firstWriter.resolveDestination()
        try firstWriter.begin(entries: entries, estimatedBytes: nil)
        try firstWriter.writeChunk(entryIndex: 1, chunkIndex: 0, data: Data((0..<65_536).map { UInt8($0 % 251) }))
        let abandoned = firstWriter.abandonedPartPaths()
        XCTAssertEqual(abandoned.count, 1)

        let secondWriter = FileTransferDirectWriter(
            offer: offer,
            destinationDirectory: secondDestination.path,
            chunkSize: 65_536,
            diskAvailable: { Int64.max }
        )
        try secondWriter.resolveDestination()
        try secondWriter.begin(entries: entries, estimatedBytes: nil)
        XCTAssertTrue(try secondWriter.prepareResume().isEmpty, "Another destination must not reuse the old part")

        let store = FileTransferPendingPartsStore(
            fileURL: base.appendingPathComponent("file-transfer-pending.json")
        )
        store.add(FileTransferPendingPartRecord(
            transferID: offer.transferID,
            rootPath: firstWriter.rootPath,
            parts: abandoned,
            createdAtUnixMs: 1
        ))
        let removed = store.sweep(retentionMilliseconds: 60_000, now: 120_000)
        XCTAssertEqual(removed.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned[0]))
    }
}
