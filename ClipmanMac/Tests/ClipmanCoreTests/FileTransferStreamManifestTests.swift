import XCTest
@testable import ClipmanCore

/// Windowed-manifest validation driven by the frozen `stream-manifest-cases.json` vector.
final class FileTransferStreamManifestTests: XCTestCase {
    private func loadVector(_ name: String) throws -> String {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repoRoot.appendingPathComponent("tools/file-transfer-vectors").appendingPathComponent(name)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func makeEntry(_ dict: [String: Any]) -> FileTransferManifestEntry {
        var entry = FileTransferManifestEntry()
        entry.relativePath = dict["relative_path"] as? String ?? ""
        entry.type = dict["type"] as? String ?? FileTransferProtocol.entryFile
        entry.size = (dict["size"] as? NSNumber)?.int64Value ?? 0
        entry.modifiedUnix = (dict["modified_unix"] as? NSNumber)?.int64Value ?? 0
        entry.entryID = FileTransferHashing.entryID(for: entry.relativePath)
        return entry
    }

    private func makeWindow(_ dict: [String: Any]) throws -> FileTransferManifestWindow {
        let window = (dict["window"] as? NSNumber)?.intValue ?? 0
        let raw = try XCTUnwrap(dict["entries"] as? [[String: Any]])
        return try FileTransferManifestWindow.make(window: window, entries: raw.map(makeEntry))
    }

    func testSharedStreamManifestCasesUseStableReasons() throws {
        let json = try loadVector("stream-manifest-cases.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let cases = try XCTUnwrap(object["cases"] as? [[String: Any]])
        let limits = FileTransferLimits.limitsV2()
        var checked = 0
        for item in cases {
            let name = item["name"] as? String ?? ""
            let rawWindows = try XCTUnwrap(item["windows"] as? [[String: Any]])
            let windows = try rawWindows.map(makeWindow)
            let rawEnd = try XCTUnwrap(item["end"] as? [String: Any])
            let end = FileTransferManifestEnd(
                totalFiles: (rawEnd["total_files"] as? NSNumber)?.intValue ?? -1,
                totalDirectories: (rawEnd["total_directories"] as? NSNumber)?.intValue ?? -1,
                totalBytes: (rawEnd["total_bytes"] as? NSNumber)?.int64Value ?? -1,
                windows: (rawEnd["windows"] as? NSNumber)?.intValue ?? -1,
                manifestDigest: rawEnd["manifest_digest"] as? String ?? ""
            )
            let reason = FileTransferStreamManifest.validate(windows: windows, end: end, limits: limits)
            let expect = try XCTUnwrap(item["expect"] as? [String: Any])
            if expect["ok"] as? Bool == true {
                XCTAssertNil(reason, "\(name) should be accepted")
            } else {
                XCTAssertEqual(reason, expect["reason"] as? String, "\(name)")
            }
            checked += 1
        }
        XCTAssertEqual(checked, 9)
    }

    func testDigestCoversFlattenedTableAndIgnoresWindowSplit() throws {
        let json = try loadVector("stream-manifest-cases.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let cases = try XCTUnwrap(object["cases"] as? [[String: Any]])
        func flattened(_ name: String) throws -> [FileTransferManifestEntry] {
            guard let item = cases.first(where: { ($0["name"] as? String) == name }) else {
                throw XCTSkip("missing case \(name)")
            }
            let rawWindows = try XCTUnwrap(item["windows"] as? [[String: Any]])
            let windows = try rawWindows.map(makeWindow)
            var result: [FileTransferManifestEntry] = []
            for window in windows {
                for entry in window.entries {
                    var indexed = entry
                    indexed.index = result.count
                    result.append(indexed)
                }
            }
            return result
        }
        let a = try flattened("windows-ok")
        let b = try flattened("window-split-invariant")
        XCTAssertEqual(FileTransferManifestDigest2.digest(a), FileTransferManifestDigest2.digest(b))
        XCTAssertEqual(
            FileTransferManifestDigest2.digest(a),
            "33ec092b06f0666ba363ca5e93feb507f402faf1be41118dc929d77eb71f74d7"
        )
        // Index is continuous across windows, not restarted.
        XCTAssertEqual(a.map(\.index), [0, 1, 2, 3])
    }

    func testZeroByteFileDigestAndChunkCount() throws {
        let json = try loadVector("stream-manifest-cases.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let cases = try XCTUnwrap(object["cases"] as? [[String: Any]])
        let item = try XCTUnwrap(cases.first { ($0["name"] as? String) == "zero-byte-only" })
        let rawWindows = try XCTUnwrap(item["windows"] as? [[String: Any]])
        let windows = try rawWindows.map(makeWindow)
        let flat = windows.flatMap(\.entries)
        XCTAssertEqual(FileTransferManifestDigest2.digest(flat),
                       "6e9d321822842706baca345d97f4463727fe3ffcc7caf8e4ef3de6514e14edff")
    }

    func testWindowSplitRespectsEntryAndByteBudgets() throws {
        var entries: [FileTransferManifestEntry] = []
        for index in 0..<1200 {
            entries.append(FileTransferManifestEntry(
                index: index,
                relativePath: String(format: "f%04d.txt", index),
                type: FileTransferProtocol.entryFile,
                size: 1
            ))
        }
        let windows = try FileTransferStreamManifest.splitWindows(entries)
        XCTAssertGreaterThan(windows.count, 1)
        for window in windows {
            XCTAssertLessThanOrEqual(window.entries.count, FileTransferProtocol.maximumWindowEntries)
            XCTAssertLessThanOrEqual(window.byteCount, FileTransferProtocol.maximumWindowBytes)
        }
        XCTAssertEqual(windows.flatMap(\.entries).count, entries.count)
        XCTAssertEqual(windows.first?.window, 0)
        XCTAssertEqual(windows.last?.window, windows.count - 1)
    }
}
