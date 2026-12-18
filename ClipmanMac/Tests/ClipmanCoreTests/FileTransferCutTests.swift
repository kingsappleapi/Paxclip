import XCTest
@testable import ClipmanCore

/// Cut semantics for `file-transfer/3`: a receiver receipt is required, sources are verified before
/// any move, files go to the Trash through a journal, and failures roll back.
final class FileTransferCutTests: XCTestCase {
    private func temporaryDirectory(_ label: String) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-cut-test-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func vectorDirectory() throws -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = repoRoot.appendingPathComponent("tools/file-transfer-vectors")
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw XCTSkip("the shared file-transfer vectors are not present")
        }
        return directory
    }

    private func cutFixture() throws -> (meta: FileTransferClipMeta, sources: [Int: String], digests: [String], root: URL) {
        let root = temporaryDirectory("fixture")
        let dataA = Data("first cut file".utf8)
        let dataB = Data("second cut file".utf8)
        let urlA = root.appendingPathComponent("a.txt")
        let urlB = root.appendingPathComponent("b.txt")
        try dataA.write(to: urlA)
        try dataB.write(to: urlB)
        let now = FileTransferProtocol.nowUnixMs()
        func entry(_ name: String, _ url: URL, _ data: Data) throws -> FileTransferClipFile {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return FileTransferClipFile(
                relativeName: name,
                fileExtension: FileTransferFilter.extensionOf(name),
                mimeType: FileTransferMime.typeOf(FileTransferFilter.extensionOf(name)),
                size: Int64(data.count),
                modifiedUnixMs: Int64(((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000),
                sha256: ""
            )
        }
        let meta = FileTransferClipMeta.fromSelection(
            clipID: String(repeating: "e", count: 32),
            sourceDeviceID: "did:clipman:cert:\(String(repeating: "f", count: 32))",
            mode: FileTransferClipMeta.modeOnDemand,
            files: [try entry("a.txt", urlA, dataA), try entry("b.txt", urlB, dataB)],
            chunkSize: FileTransferProtocol.defaultChunkSize,
            createdUnixMs: now,
            expiresUnixMs: now + 3_600_000,
            operation: FileTransferClipMeta.operationCut
        )
        return (
            meta,
            [0: urlA.path, 1: urlB.path],
            [FileTransferHashing.sha256Hex(dataA), FileTransferHashing.sha256Hex(dataB)],
            root
        )
    }

    private func confirmation(_ meta: FileTransferClipMeta, _ digests: [String]) -> FTClipCutConfirm {
        FTClipCutConfirm(
            clipID: meta.clipID,
            confirmed: true,
            entries: meta.files.enumerated().map { index, file in
                FTCutConfirmEntry(entryIndex: index, sha256: digests[index], size: file.size)
            }
        )
    }

    /// Moves files into a temporary "trash" directory without touching the user's real Trash.
    private func testTrash(_ root: URL) -> ((URL) throws -> URL, (URL, URL) throws -> Void) {
        let trash = root.appendingPathComponent("trash", isDirectory: true)
        try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let move: (URL) throws -> URL = { url in
            let target = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        let restore: (URL, URL) throws -> Void = { trashed, original in
            try FileManager.default.moveItem(at: trashed, to: original)
        }
        return (move, restore)
    }

    func testSharedCutVectorMatchesTheFrozenContract() throws {
        let directory = try vectorDirectory()
        let url = directory.appendingPathComponent("cut-confirm-cases.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap(object["cases"] as? [[String: Any]])
        for item in cases {
            let name = FileTransferMetaJSON.string(item, "name", "")
            guard let metaNode = item["meta"] as? [String: Any] else { continue }
            let payload = try JSONSerialization.data(withJSONObject: metaNode, options: [.sortedKeys])
            let expect = try XCTUnwrap(item["expect"] as? [String: Any])
            if FileTransferMetaJSON.bool(expect, "ok", false) {
                let meta = try FileTransferClipMeta.parse(String(data: payload, encoding: .utf8) ?? "")
                XCTAssertEqual(meta.operation, "cut", name)
                XCTAssertEqual(meta.computeDigest(), FileTransferMetaJSON.string(expect, "digest", ""), name)
                XCTAssertNil(meta.validate(nowUnixMs: 1_790_000_100_000), name)
            } else {
                let expectedReason = FileTransferMetaJSON.string(expect, "reason", "")
                if expectedReason == "operation_not_supported" {
                    var adjusted = metaNode
                    adjusted["operation"] = "move"
                    let data = try JSONSerialization.data(withJSONObject: adjusted, options: [.sortedKeys])
                    let meta = try FileTransferClipMeta.parse(String(data: data, encoding: .utf8) ?? "")
                    XCTAssertEqual(meta.validate(nowUnixMs: 1_790_000_100_000)?.reason, "operation_not_supported", name)
                }
            }
        }
        let confirmationNode = try XCTUnwrap(object["confirmation"] as? [String: Any])
        let confirmationData = try JSONSerialization.data(withJSONObject: confirmationNode)
        let confirmation = try JSONDecoder().decode(FTClipCutConfirm.self, from: confirmationData)
        XCTAssertTrue(confirmation.confirmed)
        XCTAssertEqual(confirmation.entries.count, 2)
        XCTAssertEqual(FileTransferFrameType.clipCutConfirm, 28)
    }

    func testConfirmedCutTrashesEverySourceAndJournalsCompletion() throws {
        let fixture = try cutFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let journal = FileTransferCutJournal(fileURL: fixture.root.appendingPathComponent("journal.json"))
        let (trash, restore) = testTrash(fixture.root)
        let outcome = journal.performCut(
            clipID: fixture.meta.clipID,
            meta: fixture.meta,
            sources: fixture.sources,
            confirmation: confirmation(fixture.meta, fixture.digests),
            trash: trash,
            restore: restore
        )
        XCTAssertTrue(outcome.succeeded, "\(outcome.reason) — \(outcome.message)")
        XCTAssertEqual(outcome.trashedPaths.count, 2)
        for (index, path) in fixture.sources {
            XCTAssertFalse(FileManager.default.fileExists(atPath: path), "source \(index) must be moved")
            XCTAssertTrue(FileManager.default.fileExists(atPath: outcome.trashedPaths[index]))
        }
        let stored = try XCTUnwrap(journal.findByClipID(fixture.meta.clipID))
        XCTAssertEqual(stored.state, "completed")
        XCTAssertTrue(stored.entries.allSatisfy { $0.state == "trashed" && !$0.trashedPath.isEmpty })
        let reopened = FileTransferCutJournal(fileURL: fixture.root.appendingPathComponent("journal.json"))
        XCTAssertEqual(reopened.findByClipID(fixture.meta.clipID)?.state, "completed")
    }

    func testCutWithoutReceiptOrWithMismatchNeverTouchesSources() throws {
        let fixture = try cutFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let journal = FileTransferCutJournal(fileURL: fixture.root.appendingPathComponent("journal.json"))
        let (trash, restore) = testTrash(fixture.root)

        let unconfirmed = FTClipCutConfirm(clipID: fixture.meta.clipID, confirmed: false, reason: "commit_failed")
        let refused = journal.performCut(clipID: fixture.meta.clipID, meta: fixture.meta, sources: fixture.sources, confirmation: unconfirmed, trash: trash, restore: restore)
        XCTAssertFalse(refused.succeeded)
        XCTAssertEqual(refused.reason, "cut_not_confirmed")
        for path in fixture.sources.values {
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        }

        var mismatched = confirmation(fixture.meta, fixture.digests)
        mismatched.entries[1].sha256 = String(repeating: "0", count: 64)
        let outcome = journal.performCut(clipID: fixture.meta.clipID, meta: fixture.meta, sources: fixture.sources, confirmation: mismatched, trash: trash, restore: restore)
        XCTAssertFalse(outcome.succeeded)
        XCTAssertEqual(outcome.reason, "cut_digest_mismatch")
        for path in fixture.sources.values {
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        }
    }

    func testTrashFailureRollsBackAlreadyTrashedFiles() throws {
        let fixture = try cutFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let journal = FileTransferCutJournal(fileURL: fixture.root.appendingPathComponent("journal.json"))
        let (move, restore) = testTrash(fixture.root)
        var moves = 0
        let failingTrash: (URL) throws -> URL = { url in
            moves += 1
            if moves == 2 { throw FileTransferProtocolError("trash_denied") }
            return try move(url)
        }
        let outcome = journal.performCut(
            clipID: fixture.meta.clipID,
            meta: fixture.meta,
            sources: fixture.sources,
            confirmation: confirmation(fixture.meta, fixture.digests),
            trash: failingTrash,
            restore: restore
        )
        XCTAssertFalse(outcome.succeeded)
        XCTAssertEqual(outcome.reason, "cut_trash_failed")
        for path in fixture.sources.values {
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), "rolled back source must be back at \(path)")
        }
        let stored = try XCTUnwrap(journal.findByClipID(fixture.meta.clipID))
        XCTAssertEqual(stored.state, "rolled_back")
        XCTAssertEqual(stored.entries[0].state, "restored")
        XCTAssertEqual(stored.entries[1].state, "failed")
    }

    func testFailedRollbackIsRecordedForManualRecovery() throws {
        let fixture = try cutFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let journal = FileTransferCutJournal(fileURL: fixture.root.appendingPathComponent("journal.json"))
        let (move, _) = testTrash(fixture.root)
        var moves = 0
        let failingTrash: (URL) throws -> URL = { url in
            moves += 1
            if moves == 2 { throw FileTransferProtocolError("trash_denied") }
            return try move(url)
        }
        let outcome = journal.performCut(
            clipID: fixture.meta.clipID,
            meta: fixture.meta,
            sources: fixture.sources,
            confirmation: confirmation(fixture.meta, fixture.digests),
            trash: failingTrash,
            restore: { _, _ in throw FileTransferProtocolError("restore_denied") }
        )
        XCTAssertFalse(outcome.succeeded)
        XCTAssertEqual(outcome.reason, "cut_rollback_failed")
        let stored = try XCTUnwrap(journal.findByClipID(fixture.meta.clipID))
        XCTAssertEqual(stored.state, "failed")
        XCTAssertEqual(stored.entries[0].state, "rollback_failed")
        XCTAssertFalse(stored.entries[0].trashedPath.isEmpty)
    }
}
