import XCTest
@testable import ClipmanCore

final class FileTransferLocalNetworkPolicyTests: XCTestCase {
    func testAllowedLocalNetworkLiterals() {
        for allowed in [
            "127.0.0.1",
            "127.1.2.3",
            "169.254.1.2",
            "10.0.0.1",
            "172.16.0.1",
            "172.31.255.254",
            "192.168.1.42",
            "100.64.0.1",
            "100.127.255.254",
            "::1",
            "[::1]",
            "fe80::1",
            "fe80::1%en0",
            "[fe80::1%en0]",
            "fc00::1",
            "fd12:3456:789a::1",
            "::ffff:192.168.1.10",
            "::ffff:10.0.0.5"
        ] {
            XCTAssertTrue(
                FileTransferLocalNetworkPolicy.isAllowedLiteral(allowed),
                "Expected local-network literal to be allowed: \(allowed)"
            )
        }
    }

    func testDisallowedLiterals() {
        for rejected in [
            "",
            "0.0.0.0",
            "8.8.8.8",
            "1.1.1.1",
            "172.15.255.255",
            "172.32.0.1",
            "100.63.255.255",
            "100.128.0.1",
            "192.0.2.1",
            "224.0.0.1",
            "255.255.255.255",
            "::",
            "2606:4700:4700::1111",
            "2001:4860:4860::8888",
            "ff02::1",
            "::ffff:8.8.8.8",
            "example.com"
        ] {
            XCTAssertFalse(
                FileTransferLocalNetworkPolicy.isAllowedLiteral(rejected),
                "Expected non-local literal to be rejected: \(rejected)"
            )
        }
    }

    func testDNSResolutionValidatesAllReturnedAddresses() throws {
        let resolved = try FileTransferLocalNetworkPolicy.resolveLocalHost(
            "macbook.local",
            port: 45871,
            resolver: { _, _ in ["192.168.1.20", "fd00::20"] }
        )
        XCTAssertEqual(resolved.numericIP, "192.168.1.20")
        XCTAssertFalse(resolved.isIPv6)

        XCTAssertThrowsError(
            try FileTransferLocalNetworkPolicy.resolveLocalHost(
                "mixed.example",
                port: 45871,
                resolver: { _, _ in ["192.168.1.20", "93.184.216.34"] }
            )
        )
    }

    func testTrustStoreIgnoresLegacyRelayFieldsAndStripsNonLocalAddresses() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrustStoreLocalNet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pin = String(repeating: "a", count: 64)
        let legacyJSON = """
        {
          "version": 1,
          "devices": [
            {
              "device_id": "dev-1",
              "name": "Peer Mac",
              "certificate_pin": "\(pin)",
              "address": "93.184.216.34",
              "port": 45871,
              "paired_unix_ms": 1000,
              "last_seen_unix_ms": 2000,
              "preferred": true,
              "relay_pub": "legacy-relay-pub",
              "receive_allowed": false
            }
          ]
        }
        """
        let storeURL = dir.appendingPathComponent(FileTransferTrustStore.fileName)
        try Data(legacyJSON.utf8).write(to: storeURL)

        let store = FileTransferTrustStore(directory: dir)
        let loaded = store.snapshot()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].deviceID, "dev-1")
        XCTAssertEqual(loaded[0].certificatePin, pin)
        XCTAssertEqual(loaded[0].address, "")
        XCTAssertEqual(loaded[0].port, 0)

        try store.noteAddress(deviceID: "dev-1", address: "8.8.8.8", port: 45871)
        XCTAssertEqual(store.snapshot()[0].address, "")

        try store.noteAddress(deviceID: "dev-1", address: "192.168.1.55", port: 45871)
        XCTAssertEqual(store.snapshot()[0].address, "192.168.1.55")
    }
}
