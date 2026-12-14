import XCTest
@testable import ClipmanCore

/// The v2 scanner must stay stat-only, keep parents ahead of children and emit a window plan whose
/// digest is independent of how the table is sliced.
final class FileTransferStreamScannerTests: XCTestCase {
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
            .appendingPathComponent("clipman-stream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        temporaryDirectories.append(url)
        return url
    }

    func testSingleRootScanKeepsParentsBeforeChildren() throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("资料", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("空目录"), withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: root.appendingPathComponent("alpha.txt"))
        try Data().write(to: root.appendingPathComponent("中文 名称.txt"))

        let plan = try FileTransferStreamScanner.scan(
            paths: [root],
            chunkSize: 65_536,
            limits: FileTransferLimits.limitsV2(),
            now: 1_790_000_000_000
        )
        XCTAssertEqual(plan.offer.layout, FileTransferProtocol.layoutSingleRoot)
        XCTAssertEqual(plan.offer.rootName, "资料")
        XCTAssertEqual(plan.offer.topLevel, ["资料"])
        XCTAssertEqual(plan.entries.count, 4)
        XCTAssertEqual(plan.manifestEnd.totalFiles, 2)
        XCTAssertEqual(plan.manifestEnd.totalDirectories, 2)
        XCTAssertEqual(plan.manifestEnd.totalBytes, 3)
        XCTAssertEqual(plan.manifestEnd.windows, plan.windows.count)

        // Parent folder precedes every child in the flattened table.
        let rootIndex = plan.entries.firstIndex { $0.relativePath == "资料" }!
        for entry in plan.entries where entry.relativePath.contains("/") {
            let parent = String(entry.relativePath.split(separator: "/").dropLast().joined(separator: "/"))
            let parentIndex = plan.entries.firstIndex { $0.relativePath == parent }!
            XCTAssertLessThan(parentIndex, plan.entries.firstIndex(of: entry)!)
            _ = rootIndex
        }
        XCTAssertEqual(FileTransferManifestDigest2.digest(plan.entries), plan.manifestEnd.manifestDigest)
        XCTAssertEqual(plan.offer.expiresUnixMs - plan.offer.createdUnixMs, 60_000)
        XCTAssertEqual(plan.sources.count, 2)
    }

    func testFlatScanWithMultipleTopLevelItems() throws {
        let directory = try makeTemporaryDirectory()
        let first = directory.appendingPathComponent("one.txt")
        let second = directory.appendingPathComponent("two.txt")
        try Data("1".utf8).write(to: first)
        try Data("22".utf8).write(to: second)

        let plan = try FileTransferStreamScanner.scan(paths: [first, second], now: 1_790_000_000_000)
        XCTAssertEqual(plan.offer.layout, FileTransferProtocol.layoutFlat)
        XCTAssertEqual(Set(plan.offer.topLevel), ["one.txt", "two.txt"])
        XCTAssertEqual(plan.manifestEnd.totalFiles, 2)
        XCTAssertEqual(plan.manifestEnd.totalBytes, 3)
    }

    func testWindowsAreStableRegardlessOfSplit() throws {
        let root = try makeTemporaryDirectory().appendingPathComponent("blob", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for index in 0..<600 {
            try Data("x".utf8).write(to: root.appendingPathComponent(String(format: "f%03d.txt", index)))
        }
        let plan = try FileTransferStreamScanner.scan(paths: [root], now: 1_790_000_000_000)
        XCTAssertGreaterThan(plan.windows.count, 1)
        let flat = plan.windows.flatMap(\.entries)
        XCTAssertEqual(flat.count, plan.entries.count)
        XCTAssertEqual(FileTransferManifestDigest2.digest(flat), plan.manifestEnd.manifestDigest)
        // A different split of the same table produces the same digest.
        let reindexed = FileTransferStreamManifest.assignIndexes(flat)
        XCTAssertEqual(FileTransferManifestDigest2.digest(reindexed), plan.manifestEnd.manifestDigest)
    }

    /// Acceptance #2: a sparse 3 GiB file is scanned stat-only with Int64 totals, and an offer
    /// whose size estimate is unknown passes validation without any free-space prerequisite.
    func testThreeGibibyteSparseFileUsesInt64TotalsAndSkipsSpaceEstimate() throws {
        let directory = try makeTemporaryDirectory()
        let big = directory.appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 3 * 1024 * 1024 * 1024)
        try handle.close()

        let now: Int64 = 1_790_000_000_000
        let plan = try FileTransferStreamScanner.scan(
            paths: [big],
            chunkSize: 4 * 1024 * 1024,
            limits: FileTransferLimits.limitsV2(),
            now: now
        )
        XCTAssertEqual(plan.totalBytes, 3 * 1024 * 1024 * 1024)
        XCTAssertEqual(plan.manifestEnd.totalBytes, 3 * 1024 * 1024 * 1024)
        XCTAssertEqual(plan.manifestEnd.totalFiles, 1)

        var offer = plan.offer
        offer.bytesEstimate = nil
        XCTAssertNil(offer.validate(limits: FileTransferLimits.limitsV2(), now: now, availableBytes: 0))
    }
}
