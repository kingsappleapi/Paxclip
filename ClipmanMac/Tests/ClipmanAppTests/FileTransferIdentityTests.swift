import ClipmanCore
import Security
import XCTest
@testable import Paxclip

/// Exercises the real certificate/signing path with a fake storage backend so
/// the tests never add or delete items in the user's Keychain.
private final class MemoryIdentityStore: FileTransferIdentityKeyStoring {
    var keys: [Data: SecKey] = [:]
    var certificates: [String: Data] = [:]

    func privateKey(tag: Data) throws -> SecKey? { keys[tag] }

    func createPrivateKey(tag: Data, label: String) throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrIsPermanent as String: false
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            XCTFail("test key generation failed")
            throw FileTransferIdentityError.keyUnavailable
        }
        keys[tag] = key
        return key
    }

    func deletePrivateKey(tag: Data) throws { keys.removeValue(forKey: tag) }
    func certificateDER(account: String) throws -> Data? { certificates[account] }
    func saveCertificateDER(_ der: Data, account: String) throws { certificates[account] = der }
    func deleteCertificateDER(account: String) throws { certificates.removeValue(forKey: account) }
}

final class FileTransferIdentityTests: XCTestCase {
    private func temporaryDirectory() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-identity-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testLoadOrCreateIsStableAndYieldsASecIdentity() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MemoryIdentityStore()

        let identity = try FileTransferIdentity.loadOrCreate(
            directory: directory, deviceName: "Office Mac", machine: "Office-Mac", store: store
        )
        XCTAssertEqual(identity.pin.count, 64)
        XCTAssertTrue(FileTransferProtocol.isSha256Hex(identity.pin))
        XCTAssertEqual(identity.deviceID, "did:clipman:cert:" + identity.pin.prefix(32))
        XCTAssertEqual(identity.name, "Office Mac")
        XCTAssertNotNil(identity.secIdentity)
        XCTAssertEqual(
            identity.pin,
            FileTransferCertificate.pin(certificateDER: identity.certificateDER)
        )
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(FileTransferIdentity.metadataFileName).path
        ))

        let reloaded = try FileTransferIdentity.loadOrCreate(
            directory: directory, deviceName: "Office Mac", machine: "Office-Mac", store: store
        )
        XCTAssertEqual(reloaded.pin, identity.pin)
        XCTAssertEqual(reloaded.deviceID, identity.deviceID)
    }

    func testLostKeyRegeneratesIdentityAndUpdatesMetadata() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MemoryIdentityStore()
        let original = try FileTransferIdentity.loadOrCreate(
            directory: directory, deviceName: "Office Mac", machine: "Office-Mac", store: store
        )

        let emptyStore = MemoryIdentityStore()
        let regenerated = try FileTransferIdentity.loadOrCreate(
            directory: directory, deviceName: "Office Mac", machine: "Office-Mac", store: emptyStore
        )
        XCTAssertNotEqual(regenerated.pin, original.pin)

        let metadataURL = directory.appendingPathComponent(FileTransferIdentity.metadataFileName)
        let data = try Data(contentsOf: metadataURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["certificate_pin"] as? String, regenerated.pin)
        XCTAssertEqual(object["device_id"] as? String, regenerated.deviceID)
    }

    func testUpdateNameKeepsTheCertificatePin() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MemoryIdentityStore()
        let identity = try FileTransferIdentity.loadOrCreate(
            directory: directory, deviceName: "Old Name", machine: "Office-Mac", store: store
        )
        let pin = identity.pin
        identity.updateName("  New Name  ")
        XCTAssertEqual(identity.name, "New Name")
        XCTAssertEqual(identity.pin, pin)

        let reloaded = try FileTransferIdentity.loadOrCreate(
            directory: directory, deviceName: "New Name", machine: "Office-Mac", store: store
        )
        XCTAssertEqual(reloaded.name, "New Name")
        XCTAssertEqual(reloaded.pin, pin)
    }

    func testTamperedMetadataIsReplaced() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MemoryIdentityStore()
        let identity = try FileTransferIdentity.loadOrCreate(
            directory: directory, deviceName: "Office Mac", machine: "Office-Mac", store: store
        )

        let metadataURL = directory.appendingPathComponent(FileTransferIdentity.metadataFileName)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadataURL)) as? [String: Any])
        object["certificate_pin"] = String(repeating: "0", count: 64)
        try JSONSerialization.data(withJSONObject: object).write(to: metadataURL, options: [.atomic])

        let repaired = try FileTransferIdentity.loadOrCreate(
            directory: directory, deviceName: "Office Mac", machine: "Office-Mac", store: store
        )
        XCTAssertNotEqual(repaired.pin, identity.pin)
        XCTAssertNotEqual(repaired.deviceID, identity.deviceID)
    }
}
