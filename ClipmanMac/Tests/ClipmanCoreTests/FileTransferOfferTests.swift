import XCTest
@testable import ClipmanCore

/// Receiver-side offer validation driven by the frozen `offer-cases.json` vector.
final class FileTransferOfferTests: XCTestCase {
    private func loadVector(_ name: String) throws -> String {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repoRoot.appendingPathComponent("tools/file-transfer-vectors").appendingPathComponent(name)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testSharedOfferCasesUseStableReasons() throws {
        let json = try loadVector("offer-cases.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let cases = try XCTUnwrap(object["cases"] as? [[String: Any]])
        let limits = FileTransferLimits.limitsV2()
        // Fixed clock: after every "ok" offer's creation, before its 2100 expiry, and after the
        // deliberately expired case.
        let now: Int64 = 1_790_000_000_001
        var checked = 0
        for item in cases {
            let name = item["name"] as? String ?? ""
            let offerObject = try XCTUnwrap(item["offer"] as? [String: Any])
            let data = try JSONSerialization.data(withJSONObject: offerObject)
            let offer = try FileTransferOffer.parse(String(data: data, encoding: .utf8)!)
            let failure = offer.validate(limits: limits, now: now, availableBytes: Int64.max)
            let expect = try XCTUnwrap(item["expect"] as? [String: Any])
            if expect["ok"] as? Bool == true {
                XCTAssertNil(failure, "\(name) should be accepted")
            } else {
                XCTAssertEqual(failure?.reason, expect["reason"] as? String, "\(name)")
            }
            checked += 1
        }
        XCTAssertEqual(checked, 15)
    }

    func testDefaultsMatchFrozenVector() throws {
        let json = try loadVector("offer-cases.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let defaults = try XCTUnwrap(object["defaults"] as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: defaults)
        let offer = try FileTransferOffer.parse(String(data: data, encoding: .utf8)!)
        XCTAssertEqual(offer.payload, FileTransferProtocol.payloadFiles)
        XCTAssertEqual(offer.layout, FileTransferProtocol.layoutSingleRoot)
        XCTAssertEqual(offer.rootName, "资料")
        XCTAssertEqual(offer.topLevel, ["资料"])
        XCTAssertEqual(offer.entriesEstimate, 12)
        XCTAssertEqual(offer.bytesEstimate, 1_288_490_188)
        XCTAssertEqual(offer.chunkSize, 4 * 1024 * 1024)
        // The frozen defaults use a far-future expiry (2100) so the fixed-clock cases are valid.
        XCTAssertEqual(offer.expiresUnixMs, 4_102_444_800_000)
        XCTAssertTrue(offer.topLevel.contains(offer.rootName))
    }

    func testMissingExpiryFallsBackToSixtySecondRule() throws {
        let json = "{\"transfer_id\":\"a\",\"root_name\":\"r\",\"created_unix_ms\":1790000000000}"
        let offer = try FileTransferOffer.parse(json)
        XCTAssertEqual(offer.expiresUnixMs, 1_790_000_000_000 + 60_000)
    }

    func testExpiryRuleIsSixtySeconds() {
        XCTAssertEqual(FileTransferOffer.expiration(createdUnixMs: 1_000), 1_000 + 60_000)
        let offer = FileTransferOffer(createdUnixMs: 1_000, expiresUnixMs: 61_000)
        XCTAssertFalse(offer.isExpired(now: 61_000))
        XCTAssertTrue(offer.isExpired(now: 61_001))
    }

    func testRoundTripKeepsNullableEstimates() throws {
        let offer = FileTransferOffer(
            transferID: "abc",
            rootName: "资料",
            entriesEstimate: nil,
            bytesEstimate: nil,
            createdUnixMs: 1,
            expiresUnixMs: 61_000
        )
        let encoded = try offer.toJSON()
        XCTAssertTrue(encoded.contains("entries_estimate"), encoded)
        let decoded = try FileTransferOffer.parse(encoded)
        XCTAssertEqual(decoded, offer)
        XCTAssertNil(decoded.entriesEstimate)
        XCTAssertNil(decoded.bytesEstimate)
    }

    /// ADR-012.4 / acceptance #10: the entry-count refusal must explain the item limit and offer
    /// both workarounds (compress into one archive, or send per subfolder in batches), and it must
    /// never claim a file-size limit.
    func testTooManyEntriesCopyOffersBothWorkaroundsAndNeverSaysFileTooLarge() {
        let limits = FileTransferLimits.limitsV2()
        let offer = FileTransferOffer(
            rootName: "r",
            entriesEstimate: Int64(limits.maximumEntries + 1),
            createdUnixMs: 1,
            expiresUnixMs: 61_000
        )
        let failure = offer.validate(limits: limits, now: 1)
        XCTAssertEqual(failure?.reason, "too_many_entries")
        let message = try? XCTUnwrap(failure?.message)
        XCTAssertTrue(message?.contains("Compress") == true, message ?? "")
        XCTAssertTrue(message?.contains("batches by subfolder") == true, message ?? "")
        XCTAssertFalse(message?.lowercased().contains("file too large") == true, message ?? "")
    }

    func testSpaceCheckUsesHeadroomAndSkipsUnknownEstimate() {
        let offer = FileTransferOffer(rootName: "r", bytesEstimate: 1_000, createdUnixMs: 1, expiresUnixMs: 61_000)
        XCTAssertNil(offer.validate(limits: FileTransferLimits.limitsV2(), now: 1, availableBytes: 1_000 + FileTransferProtocol.diskHeadroomBytes))
        XCTAssertEqual(
            offer.validate(limits: FileTransferLimits.limitsV2(), now: 1, availableBytes: 1_000 + FileTransferProtocol.diskHeadroomBytes - 1)?.reason,
            "no_disk_space"
        )
        let unknown = FileTransferOffer(rootName: "r", bytesEstimate: nil, createdUnixMs: 1, expiresUnixMs: 61_000)
        XCTAssertNil(unknown.validate(limits: FileTransferLimits.limitsV2(), now: 1, availableBytes: 0))
    }
}
