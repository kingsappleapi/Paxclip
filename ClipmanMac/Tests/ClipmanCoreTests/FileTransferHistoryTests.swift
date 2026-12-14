import ClipmanCore
import Foundation
import XCTest

/// The history store keeps a capped, restart-surviving log with the same JSON spellings as the
/// desktop client. It must never throw into a transfer and must tolerate a damaged file.
final class FileTransferHistoryTests: XCTestCase {
    private func temporaryDirectory(_ label: String) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-history-test-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeEntry(id: String, direction: String = "send", state: String = FileTransferTaskState.completed.wireValue) -> FileTransferHistoryEntry {
        var entry = FileTransferHistoryEntry()
        entry.id = id
        entry.direction = direction
        entry.peerDeviceID = "did:clipman:cert:" + id
        entry.peerName = "Mac " + id
        entry.summary = "\(id).txt (1 file, 12 B)"
        entry.fileCount = 1
        entry.totalBytes = 12
        entry.state = state
        entry.startedUnixMs = 1_765_000_000_000
        entry.finishedUnixMs = 1_765_000_001_000
        return entry
    }

    func testAddRecentAndClearRoundTrip() {
        let folder = temporaryDirectory("roundtrip")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileTransferHistoryStore(directory: folder)
        XCTAssertEqual(store.count, 0)

        store.add(makeEntry(id: "first"))
        store.add(makeEntry(id: "second"))
        XCTAssertEqual(store.recent(10).map(\.id), ["second", "first"])
        XCTAssertEqual(store.recent(1).count, 1)
        XCTAssertEqual(store.recent(0).count, 2)

        // Re-adding an id replaces in place instead of duplicating.
        var updated = makeEntry(id: "first", state: FileTransferTaskState.failed.wireValue)
        updated.errorMessage = "connection_failed"
        store.add(updated)
        XCTAssertEqual(store.count, 2)
        XCTAssertEqual(store.recent(10).first?.id, "first")
        XCTAssertEqual(store.recent(10).first?.state, FileTransferTaskState.failed.wireValue)

        XCTAssertEqual(store.clear(), 2)
        XCTAssertEqual(store.count, 0)
    }

    func testHistorySurvivesReloadFromDisk() throws {
        let folder = temporaryDirectory("reload")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileTransferHistoryStore(directory: folder)
        var sent = makeEntry(id: "sent")
        sent.totalBytes = 2_147_483_648
        store.add(sent)
        store.add(makeEntry(id: "received", direction: "receive", state: FileTransferTaskState.clipboardReady.wireValue))

        let reloaded = FileTransferHistoryStore(directory: folder)
        XCTAssertEqual(reloaded.count, 2)
        let received = try XCTUnwrap(reloaded.recent(10).first { $0.id == "received" })
        XCTAssertTrue(received.succeeded)
        XCTAssertFalse(received.isSend)
        XCTAssertEqual(received.state, FileTransferTaskState.clipboardReady.wireValue)
        XCTAssertEqual(received.totalBytes, 12)

        // JSON keys match the shared desktop spellings.
        let data = try Data(contentsOf: folder.appendingPathComponent(FileTransferHistoryStore.fileName))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        let transfers = try XCTUnwrap(json["transfers"] as? [[String: Any]])
        XCTAssertEqual(transfers.count, 2)
        let first = try XCTUnwrap(transfers.first)
        XCTAssertNotNil(first["peer_device_id"])
        XCTAssertNotNil(first["peer_name"])
        XCTAssertNotNil(first["total_bytes"])
        XCTAssertNotNil(first["peak_bytes_per_second"])
        XCTAssertNotNil(first["started_unix_ms"])
        XCTAssertNotNil(first["finished_unix_ms"])
        XCTAssertNil(first["clipboard_text"])
    }

    func testDamagedFileLoadsAsEmpty() {
        let folder = temporaryDirectory("damaged")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(FileTransferHistoryStore.fileName)
        try? Data("{ not json".utf8).write(to: file)
        let store = FileTransferHistoryStore(directory: folder)
        XCTAssertEqual(store.count, 0)
    }

    func testMarkClipboardReadyUpdatesTheRow() throws {
        let folder = temporaryDirectory("ready")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileTransferHistoryStore(directory: folder)
        store.add(makeEntry(id: "recv", direction: "receive", state: FileTransferTaskState.completed.wireValue))
        store.markClipboardReady(id: "recv")
        let entry = try XCTUnwrap(store.recent(10).first)
        XCTAssertEqual(entry.state, FileTransferTaskState.clipboardReady.wireValue)
    }

    func testListIsCappedAtMaximumEntries() {
        let folder = temporaryDirectory("capped")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileTransferHistoryStore(directory: folder)
        for index in 0..<(FileTransferHistoryStore.maximumEntries + 5) {
            store.add(makeEntry(id: String(format: "%03d", index)))
        }
        XCTAssertEqual(store.count, FileTransferHistoryStore.maximumEntries)
        let ids = store.recent(FileTransferHistoryStore.maximumEntries).map(\.id)
        XCTAssertEqual(ids.first, String(format: "%03d", FileTransferHistoryStore.maximumEntries + 4))
    }
}
